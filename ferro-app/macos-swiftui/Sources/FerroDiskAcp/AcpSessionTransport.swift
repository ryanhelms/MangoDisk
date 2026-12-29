import Darwin
import Foundation

// MARK: - Session Handle Contract

public protocol AcpSessionHandle: Sendable {
    var provider: AcpProviderDescriptor { get }
    var events: AsyncStream<AgentUiEventEnvelope> { get }

    func start(config: AcpSessionConfig) async throws
    func sendPrompt(_ prompt: String, systemContext: String, allowProposals: Bool) async
    func cancelRun() async
    func resolvePermission(requestId: UInt64, resolution: AcpPermissionResolution) async
    func close() async
}

// MARK: - Factory Method

public enum AcpSessionFactory {
    public static func makeSession(
        for probed: AcpProbedProvider,
        searchPaths: [String]? = nil
    ) -> any AcpSessionHandle {
        switch probed.descriptor.transport {
        case .stdioAcp:
            return StdioAcpSession(
                provider: probed.descriptor,
                resolvedBinaryPath: probed.resolvedBinaryPath,
                searchPaths: searchPaths
            )
        case .streamingCli:
            return StreamingCliSession(
                provider: probed.descriptor,
                resolvedBinaryPath: probed.resolvedBinaryPath,
                searchPaths: searchPaths
            )
        case .ollamaHttp:
            return OllamaStreamSession(provider: probed.descriptor)
        case .localTelemetry:
            return LocalTelemetryPlaceholderSession(provider: probed.descriptor)
        }
    }
}

// MARK: - Shared Event Emitter Box

private final class AcpEventChannel: @unchecked Sendable {
    let stream: AsyncStream<AgentUiEventEnvelope>
    private let continuation: AsyncStream<AgentUiEventEnvelope>.Continuation
    private let lock = NSLock()
    private var seq: UInt64 = 0
    private var finished = false

    init() {
        var captured: AsyncStream<AgentUiEventEnvelope>.Continuation!
        self.stream = AsyncStream<AgentUiEventEnvelope> { cont in
            captured = cont
        }
        self.continuation = captured
    }

    func emit(_ event: AgentUiEvent) {
        lock.lock()
        guard !finished else {
            lock.unlock()
            return
        }
        seq &+= 1
        let envelope = AgentUiEventEnvelope(seq: seq, event: event)
        lock.unlock()
        continuation.yield(envelope)
    }

    func emitAll(_ events: [AgentUiEvent]) {
        for event in events {
            emit(event)
        }
    }

    func finish() {
        lock.lock()
        guard !finished else {
            lock.unlock()
            return
        }
        finished = true
        lock.unlock()
        continuation.finish()
    }
}

// MARK: - Process Group Helpers

private func terminateProcessGroup(_ process: Process, graceMicroseconds: useconds_t = 150_000) {
    guard process.isRunning else { return }
    let pid = process.processIdentifier
    guard pid > 1 else { return }
    // Kill the process group created by setpgid so wrapper launchers (npx) never orphan children.
    if kill(-pid, SIGTERM) != 0 {
        kill(pid, SIGTERM)
    }
    usleep(graceMicroseconds)
    if process.isRunning {
        if kill(-pid, SIGKILL) != 0 {
            kill(pid, SIGKILL)
        }
    }
}

private func buildEnvironment(
    launch: AcpCommandSpec,
    searchPaths: [String]
) -> [String: String] {
    var env = ProcessInfo.processInfo.environment
    for key in launch.clearedEnvKeys {
        env.removeValue(forKey: key)
    }
    env["PATH"] = searchPaths.joined(separator: ":")
    for entry in launch.env {
        env[entry.name] = entry.value
    }
    return env
}

// MARK: - 1. True JSON-RPC 2.0 ACP Stdio Session

public actor StdioAcpSession: AcpSessionHandle {
    public nonisolated let provider: AcpProviderDescriptor
    public nonisolated let events: AsyncStream<AgentUiEventEnvelope>

    private let resolvedBinaryPath: String?
    private let searchPaths: [String]
    private let channel = AcpEventChannel()

    private var translator = AcpEventTranslator()
    private var process: Process?
    private var stdinHandle: FileHandle?
    private var readerTask: Task<Void, Never>?
    private var sessionId: String?
    private var config = AcpSessionConfig()
    private var nextRpcId: UInt64 = 1
    private var nextPermissionId: UInt64 = 1
    private var pendingRpc: [UInt64: CheckedContinuation<Data, Error>] = [:]
    private var pendingPermissions: [UInt64: CheckedContinuation<AcpPermissionResolution, Never>] = [:]
    private var permissionTimers: [UInt64: Task<Void, Never>] = [:]
    private var activePromptRpcId: UInt64?
    private var isStarted = false
    private var isClosed = false

    public init(
        provider: AcpProviderDescriptor,
        resolvedBinaryPath: String? = nil,
        searchPaths: [String]? = nil
    ) {
        self.provider = provider
        self.resolvedBinaryPath = resolvedBinaryPath
        self.searchPaths = searchPaths ?? AcpProviderCatalog.defaultSearchPaths()
        self.events = channel.stream
    }

    public func start(config: AcpSessionConfig) async throws {
        if isStarted { return }
        guard !isClosed else {
            throw AcpError(code: .sessionLost, message: "Session is already closed")
        }
        self.config = config

        let executable = resolvedBinaryPath
            ?? AcpProviderCatalog.resolveExecutable(named: provider.launch.program, searchPaths: searchPaths)
        guard let executable else {
            throw AcpError(code: .providerUnavailable, message: "\(provider.displayName) executable not found")
        }

        let proc = Process()
        let inPipe = Pipe()
        let outPipe = Pipe()
        proc.executableURL = URL(fileURLWithPath: executable)
        proc.arguments = provider.launch.args
        proc.currentDirectoryURL = URL(fileURLWithPath: config.cwd)
        proc.standardInput = inPipe
        proc.standardOutput = outPipe
        // Discard stderr for privacy parity with mangodisk-acp.
        proc.standardError = FileHandle.nullDevice
        proc.environment = buildEnvironment(launch: provider.launch, searchPaths: searchPaths)

        do {
            try proc.run()
        } catch {
            throw AcpError(code: .spawnFailed, message: "Could not start \(provider.displayName)")
        }

        // Move child into its own process group so close() reaps wrapper trees cleanly.
        _ = setpgid(proc.processIdentifier, proc.processIdentifier)

        self.process = proc
        self.stdinHandle = inPipe.fileHandleForWriting

        let stdoutHandle = outPipe.fileHandleForReading
        self.readerTask = Task.detached(priority: .utility) { [weak self] in
            do {
                for try await line in stdoutHandle.bytes.lines {
                    if Task.isCancelled { break }
                    guard let self else { break }
                    await self.handleIncomingLine(line)
                }
            } catch {
                // Pipe closed or terminated.
            }
            if let self {
                await self.handleStreamEnded()
            }
        }

        do {
            let initParams: [String: Any] = [
                "protocolVersion": 1,
                "clientCapabilities": [
                    "fs": [
                        "readTextFile": false,
                        "writeTextFile": false,
                    ],
                ],
                "clientInfo": [
                    "name": "FerroDisk",
                    "version": "0.2.0",
                ],
            ]
            let initResultData = try await sendRpcRequest(
                method: "initialize",
                params: initParams,
                timeoutSeconds: config.handshakeTimeoutSeconds
            )
            _ = initResultData

            let mcpServersPayload: [[String: Any]] = config.mcpServers.map { server in
                [
                    "name": server.name,
                    "command": server.command,
                    "args": server.args,
                    "env": server.env.map { ["name": $0.name, "value": $0.value] },
                ]
            }
            let newSessionParams: [String: Any] = [
                "cwd": config.cwd,
                "mcpServers": mcpServersPayload,
            ]
            let newSessionData = try await sendRpcRequest(
                method: "session/new",
                params: newSessionParams,
                timeoutSeconds: config.handshakeTimeoutSeconds
            )
            let newSessionResult = (try? JSONSerialization.jsonObject(with: newSessionData) as? [String: Any]) ?? [:]

            guard let sid = newSessionResult["sessionId"] as? String, !sid.isEmpty else {
                throw AcpError(code: .handshakeFailed, message: "Agent did not return a sessionId")
            }

            self.sessionId = sid
            self.isStarted = true
            channel.emit(
                .sessionReady(
                    providerId: provider.id,
                    sessionId: sid,
                    transportLabel: provider.transport.displayBadge
                )
            )
        } catch {
            await close()
            if let acpError = error as? AcpError {
                throw acpError
            }
            throw AcpError(code: .handshakeFailed, message: error.localizedDescription)
        }
    }

    public func sendPrompt(_ prompt: String, systemContext: String, allowProposals: Bool) async {
        guard isStarted, let sid = sessionId, !isClosed else {
            let (_, startEvents) = translator.beginRun()
            channel.emitAll(startEvents)
            channel.emitAll(translator.failRun(code: .sessionLost, message: "ACP session is not connected"))
            return
        }

        let (_, startEvents) = translator.beginRun()
        channel.emitAll(startEvents)

        let combinedText: String
        if systemContext.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            combinedText = prompt
        } else {
            let modeHint = allowProposals
                ? "Mode: Approval-gated Propose (you may suggest safe cleanup proposals using FERRO_PROPOSAL:{...})."
                : "Mode: Read-only (do not execute or propose destructive deletions)."
            combinedText = """
            \(systemContext)
            \(modeHint)

            User: \(prompt)
            """
        }

        let rpcId = allocateRpcId()
        activePromptRpcId = rpcId
        let params: [String: Any] = [
            "sessionId": sid,
            "prompt": [
                ["type": "text", "text": combinedText],
            ],
        ]

        do {
            let resultData = try await sendRpcRequest(
                id: rpcId,
                method: "session/prompt",
                params: params,
                timeoutSeconds: nil
            )
            let result = (try? JSONSerialization.jsonObject(with: resultData) as? [String: Any]) ?? [:]
            if activePromptRpcId == rpcId {
                activePromptRpcId = nil
                let stopReason = AcpRunStopReason.fromWire(result["stopReason"] as? String)
                channel.emitAll(translator.finishRun(stopReason))
            }
        } catch {
            if activePromptRpcId == rpcId {
                activePromptRpcId = nil
                let acpErr = (error as? AcpError) ?? AcpError(code: .requestFailed, message: error.localizedDescription)
                channel.emitAll(translator.failRun(code: acpErr.code, message: acpErr.message))
            }
        }
    }

    public func cancelRun() async {
        guard let sid = sessionId, !isClosed else { return }
        writeJsonLine([
            "jsonrpc": "2.0",
            "method": "session/cancel",
            "params": ["sessionId": sid],
        ])
    }

    public func resolvePermission(requestId: UInt64, resolution: AcpPermissionResolution) async {
        permissionTimers.removeValue(forKey: requestId)?.cancel()
        if let cont = pendingPermissions.removeValue(forKey: requestId) {
            cont.resume(returning: resolution)
        }
    }

    public func close() async {
        guard !isClosed else { return }
        isClosed = true
        isStarted = false

        readerTask?.cancel()
        readerTask = nil

        for (_, timer) in permissionTimers {
            timer.cancel()
        }
        permissionTimers.removeAll()

        let parkedPerms = pendingPermissions
        pendingPermissions.removeAll()
        for (_, cont) in parkedPerms {
            cont.resume(returning: .declined)
        }

        let parkedRpcs = pendingRpc
        pendingRpc.removeAll()
        for (_, cont) in parkedRpcs {
            cont.resume(throwing: AcpError(code: .sessionLost, message: "Session closed"))
        }

        if let handle = stdinHandle {
            try? handle.close()
            stdinHandle = nil
        }

        if let proc = process {
            terminateProcessGroup(proc)
            process = nil
        }

        channel.emitAll(translator.failRun(code: .sessionLost, message: "Session closed"))
        channel.finish()
    }

    // MARK: - JSON-RPC Internals

    private func allocateRpcId() -> UInt64 {
        let id = nextRpcId
        nextRpcId &+= 1
        return id
    }

    private func sendRpcRequest(
        id explicitId: UInt64? = nil,
        method: String,
        params: [String: Any],
        timeoutSeconds: Double?
    ) async throws -> Data {
        let rpcId = explicitId ?? allocateRpcId()
        let timeoutTask: Task<Void, Never>?
        if let timeoutSeconds {
            timeoutTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(max(0.1, timeoutSeconds) * 1_000_000_000))
                guard !Task.isCancelled, let self else { return }
                await self.failPendingRpc(id: rpcId, code: .handshakeTimeout, message: "\(method) timed out")
            }
        } else {
            timeoutTask = nil
        }
        defer { timeoutTask?.cancel() }

        return try await withCheckedThrowingContinuation { continuation in
            pendingRpc[rpcId] = continuation
            let payload: [String: Any] = [
                "jsonrpc": "2.0",
                "id": rpcId,
                "method": method,
                "params": params,
            ]
            if !writeJsonLine(payload) {
                pendingRpc.removeValue(forKey: rpcId)
                continuation.resume(throwing: AcpError(code: .sessionLost, message: "Failed to write to agent stdin"))
            }
        }
    }

    private func failPendingRpc(id: UInt64, code: AcpErrorCode, message: String) {
        if let cont = pendingRpc.removeValue(forKey: id) {
            cont.resume(throwing: AcpError(code: code, message: message))
        }
    }

    @discardableResult
    private func writeJsonLine(_ object: [String: Any]) -> Bool {
        guard let handle = stdinHandle,
              JSONSerialization.isValidJSONObject(object),
              var data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) else {
            return false
        }
        data.append(0x0A)
        do {
            try handle.write(contentsOf: data)
            return true
        } catch {
            return false
        }
    }

    private func handleIncomingLine(_ line: String) async {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let data = trimmed.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return
        }

        // Response to one of our outgoing JSON-RPC requests.
        if json["method"] == nil, let idNum = parseRpcId(json["id"]) {
            guard let cont = pendingRpc.removeValue(forKey: idNum) else { return }
            if let errorObj = json["error"] as? [String: Any] {
                let msg = (errorObj["message"] as? String) ?? "Agent request failed"
                cont.resume(throwing: AcpError(code: .requestFailed, message: msg))
            } else {
                let resultObj = json["result"] ?? [String: Any]()
                let resultData = (JSONSerialization.isValidJSONObject(resultObj)
                    ? (try? JSONSerialization.data(withJSONObject: resultObj))
                    : nil) ?? Data("{}".utf8)
                cont.resume(returning: resultData)
            }
            return
        }

        let method = (json["method"] as? String) ?? ""
        let params = (json["params"] as? [String: Any]) ?? [:]

        switch method {
        case "session/update":
            if let update = params["update"] as? [String: Any] {
                channel.emitAll(translator.translateAcpSessionUpdate(update))
            }
        case "session/request_permission":
            let rpcIdNum = parseRpcId(json["id"])
            let rpcIdStr = json["id"] as? String
            let req = parsePermissionRequest(params: params)
            Task { [weak self] in
                await self?.handlePermissionRequest(rpcIdNum: rpcIdNum, rpcIdStr: rpcIdStr, request: req)
            }
        default:
            break
        }
    }

    private func parsePermissionRequest(params: [String: Any]) -> AcpPermissionRequest {
        let reqId = nextPermissionId
        nextPermissionId &+= 1

        let toolCall = (params["toolCall"] as? [String: Any]) ?? [:]
        let toolCallId = (toolCall["toolCallId"] as? String) ?? UUID().uuidString
        let title = (toolCall["title"] as? String) ?? "Permission requested"
        let toolKind = AcpToolCallKind.fromWire(toolCall["kind"] as? String)
        let rawOptions = (params["options"] as? [[String: Any]]) ?? []
        let options: [AcpPermissionOption] = rawOptions.compactMap { dict in
            guard let optId = dict["optionId"] as? String,
                  let name = dict["name"] as? String else { return nil }
            return AcpPermissionOption(
                optionId: optId,
                label: name,
                kind: AcpPermissionOptionKind.fromWire(dict["kind"] as? String)
            )
        }

        return AcpPermissionRequest(
            requestId: reqId,
            toolCallId: toolCallId,
            title: title,
            toolKind: toolKind,
            options: options
        )
    }

    private func handlePermissionRequest(
        rpcIdNum: UInt64?,
        rpcIdStr: String?,
        request: AcpPermissionRequest
    ) async {
        let reqId = request.requestId
        channel.emit(.permissionRequested(request: request))

        let timeoutSeconds = config.permissionTimeoutSeconds
        let resolution = await withCheckedContinuation { (cont: CheckedContinuation<AcpPermissionResolution, Never>) in
            pendingPermissions[reqId] = cont
            permissionTimers[reqId] = Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(max(0.5, timeoutSeconds) * 1_000_000_000))
                guard !Task.isCancelled, let self else { return }
                await self.resolvePermission(requestId: reqId, resolution: .declined)
            }
        }

        guard rpcIdNum != nil || rpcIdStr != nil else { return }
        let outcome: [String: Any]
        switch resolution {
        case .selected(let optionId):
            outcome = [
                "outcome": "selected",
                "optionId": optionId,
            ]
        case .declined:
            outcome = ["outcome": "cancelled"]
        }

        var responseObj: [String: Any] = [
            "jsonrpc": "2.0",
            "result": ["outcome": outcome],
        ]
        if let rpcIdNum {
            responseObj["id"] = rpcIdNum
        } else if let rpcIdStr {
            responseObj["id"] = rpcIdStr
        }
        writeJsonLine(responseObj)
    }

    private func handleStreamEnded() {
        let parkedRpcs = pendingRpc
        pendingRpc.removeAll()
        for (_, cont) in parkedRpcs {
            cont.resume(throwing: AcpError(code: .sessionLost, message: "Agent process exited"))
        }
        if !isClosed {
            isClosed = true
            isStarted = false
            channel.emitAll(translator.failRun(code: .sessionLost, message: "Agent process disconnected"))
            channel.finish()
        }
    }

    private func parseRpcId(_ raw: Any?) -> UInt64? {
        if let n = raw as? UInt64 { return n }
        if let n = raw as? Int, n >= 0 { return UInt64(n) }
        if let n = raw as? NSNumber { return n.uint64Value }
        return nil
    }
}

// MARK: - 2. Real-Time Streaming CLI Session (`claude stream-json` & `codex exec --json`)

public actor StreamingCliSession: AcpSessionHandle {
    public nonisolated let provider: AcpProviderDescriptor
    public nonisolated let events: AsyncStream<AgentUiEventEnvelope>

    private let resolvedBinaryPath: String?
    private let searchPaths: [String]
    private let channel = AcpEventChannel()

    private var translator = AcpEventTranslator()
    private var cliSessionId: String?
    private var conversationHistory: [(role: String, text: String)] = []
    private var activeProcess: Process?
    private var activeTask: Task<Void, Never>?
    private var isCancelledRun = false
    private var isClosed = false

    public init(
        provider: AcpProviderDescriptor,
        resolvedBinaryPath: String? = nil,
        searchPaths: [String]? = nil
    ) {
        self.provider = provider
        self.resolvedBinaryPath = resolvedBinaryPath
        self.searchPaths = searchPaths ?? AcpProviderCatalog.defaultSearchPaths()
        self.events = channel.stream
    }

    public func start(config: AcpSessionConfig) async throws {
        guard !isClosed else {
            throw AcpError(code: .sessionLost, message: "Session closed")
        }
        let executable = resolvedBinaryPath
            ?? AcpProviderCatalog.resolveExecutable(named: provider.launch.program, searchPaths: searchPaths)
        guard executable != nil else {
            throw AcpError(code: .providerUnavailable, message: "\(provider.displayName) executable not found")
        }
        channel.emit(
            .sessionReady(
                providerId: provider.id,
                sessionId: "\(provider.id)-stream",
                transportLabel: provider.transport.displayBadge
            )
        )
    }

    public func sendPrompt(_ prompt: String, systemContext: String, allowProposals: Bool) async {
        guard !isClosed else { return }
        await cancelRun()
        isCancelledRun = false

        let (_, startEvents) = translator.beginRun()
        channel.emitAll(startEvents)

        let executable = resolvedBinaryPath
            ?? AcpProviderCatalog.resolveExecutable(named: provider.launch.program, searchPaths: searchPaths)
        guard let executable else {
            channel.emitAll(translator.failRun(code: .providerUnavailable, message: "\(provider.displayName) not found"))
            return
        }

        let fullPrompt = buildPrompt(prompt: prompt, systemContext: systemContext, allowProposals: allowProposals)
        var args = provider.launch.args
        if provider.id == "claude", let sid = cliSessionId, !sid.isEmpty {
            args.append(contentsOf: ["--resume", sid])
        }
        args.append(fullPrompt)

        let proc = Process()
        let outPipe = Pipe()
        proc.executableURL = URL(fileURLWithPath: executable)
        proc.arguments = args
        proc.standardInput = FileHandle.nullDevice
        proc.standardOutput = outPipe
        proc.standardError = FileHandle.nullDevice
        proc.environment = buildEnvironment(launch: provider.launch, searchPaths: searchPaths)

        do {
            try proc.run()
        } catch {
            channel.emitAll(translator.failRun(code: .spawnFailed, message: "Failed to launch \(provider.displayName)"))
            return
        }

        activeProcess = proc
        let stdoutHandle = outPipe.fileHandleForReading
        var sawStreamText = false
        var collectedText = ""

        do {
            for try await line in stdoutHandle.bytes.lines {
                if Task.isCancelled || isCancelledRun { break }
                let parsed = Self.parseStreamingCliLine(line, providerId: provider.id)
                if let sid = parsed.sessionId, !sid.isEmpty {
                    cliSessionId = sid
                }
                if let thinking = parsed.thinkingDelta, !thinking.isEmpty {
                    channel.emitAll(translator.translateThinkingDelta(thinking))
                }
                if let tool = parsed.toolEvent {
                    channel.emit(tool)
                }
                if let delta = parsed.textDelta, !delta.isEmpty {
                    sawStreamText = true
                    collectedText += delta
                    channel.emitAll(translator.translateTextDelta(delta))
                } else if !sawStreamText, let fallbackFull = parsed.fullAssistantText, !fallbackFull.isEmpty {
                    sawStreamText = true
                    collectedText += fallbackFull
                    channel.emitAll(translator.translateTextDelta(fallbackFull))
                }
            }
        } catch {
            // Stream closed.
        }

        if isCancelledRun {
            terminateProcessGroup(proc)
            activeProcess = nil
            channel.emitAll(translator.finishRun(.cancelled))
            return
        }

        proc.waitUntilExit()
        activeProcess = nil

        if !collectedText.isEmpty {
            conversationHistory.append((role: "user", text: prompt))
            conversationHistory.append((role: "assistant", text: String(collectedText.prefix(1200))))
            if conversationHistory.count > 12 {
                conversationHistory.removeFirst(conversationHistory.count - 12)
            }
        }

        if proc.terminationStatus == 0 || sawStreamText {
            channel.emitAll(translator.finishRun(.endTurn))
        } else {
            channel.emitAll(translator.failRun(code: .requestFailed, message: "\(provider.displayName) exited with status \(proc.terminationStatus)"))
        }
    }

    public func cancelRun() async {
        isCancelledRun = true
        activeTask?.cancel()
        activeTask = nil
        if let proc = activeProcess {
            terminateProcessGroup(proc)
            activeProcess = nil
        }
    }

    public func resolvePermission(requestId: UInt64, resolution: AcpPermissionResolution) async {
        // Streaming CLI sessions run in read-only sandbox; destructive actions use proposal cards.
    }

    public func close() async {
        guard !isClosed else { return }
        isClosed = true
        await cancelRun()
        channel.finish()
    }

    private func buildPrompt(prompt: String, systemContext: String, allowProposals: Bool) -> String {
        var sections: [String] = []
        if !systemContext.isEmpty {
            sections.append(systemContext)
        }
        sections.append(
            allowProposals
                ? "You may emit safe cleanup proposals using FERRO_PROPOSAL:{...}."
                : "Read-only mode is active. Do not propose or request destructive deletions."
        )
        // Codex CLI does not accept --resume on exec, so carry concise recent turns inline.
        if provider.id == "codex", !conversationHistory.isEmpty {
            let recent = conversationHistory.suffix(6).map { "\($0.role.capitalized): \($0.text)" }.joined(separator: "\n")
            sections.append("Recent conversation:\n\(recent)")
        }
        sections.append("User question: \(prompt)")
        return sections.joined(separator: "\n\n")
    }

    // MARK: - Pure NDJSON Line Parser (Unit-Testable)

    public struct ParsedCliLine: Sendable, Equatable {
        public let sessionId: String?
        public let textDelta: String?
        public let thinkingDelta: String?
        public let fullAssistantText: String?
        public let toolEvent: AgentUiEvent?

        public init(
            sessionId: String? = nil,
            textDelta: String? = nil,
            thinkingDelta: String? = nil,
            fullAssistantText: String? = nil,
            toolEvent: AgentUiEvent? = nil
        ) {
            self.sessionId = sessionId
            self.textDelta = textDelta
            self.thinkingDelta = thinkingDelta
            self.fullAssistantText = fullAssistantText
            self.toolEvent = toolEvent
        }
    }

    public static func parseStreamingCliLine(_ line: String, providerId: String) -> ParsedCliLine {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let data = trimmed.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return ParsedCliLine()
        }

        let sid = json["session_id"] as? String
        if providerId == "codex" {
            return parseCodexLine(json, sessionId: sid)
        }
        return parseClaudeLine(json, sessionId: sid)
    }

    private static func parseClaudeLine(_ json: [String: Any], sessionId: String?) -> ParsedCliLine {
        let type = (json["type"] as? String) ?? ""
        switch type {
        case "system":
            return ParsedCliLine(sessionId: sessionId)
        case "stream_event":
            guard let event = json["event"] as? [String: Any] else {
                return ParsedCliLine(sessionId: sessionId)
            }
            let eventType = (event["type"] as? String) ?? ""
            if eventType == "content_block_delta", let delta = event["delta"] as? [String: Any] {
                let deltaType = (delta["type"] as? String) ?? ""
                if deltaType == "text_delta", let text = delta["text"] as? String {
                    return ParsedCliLine(sessionId: sessionId, textDelta: text)
                }
                if deltaType == "thinking_delta", let thinking = delta["thinking"] as? String {
                    return ParsedCliLine(sessionId: sessionId, thinkingDelta: thinking)
                }
            }
            if eventType == "content_block_start", let block = event["content_block"] as? [String: Any] {
                if (block["type"] as? String) == "tool_use" {
                    let callId = (block["id"] as? String) ?? UUID().uuidString
                    let name = (block["name"] as? String) ?? "Tool"
                    return ParsedCliLine(
                        sessionId: sessionId,
                        toolEvent: .toolCallStart(
                            toolCallId: callId,
                            name: name,
                            kind: AcpToolCallKind.fromWire(name),
                            status: .inProgress
                        )
                    )
                }
            }
            return ParsedCliLine(sessionId: sessionId)
        case "assistant":
            guard let message = json["message"] as? [String: Any],
                  let contents = message["content"] as? [[String: Any]] else {
                return ParsedCliLine(sessionId: sessionId)
            }
            var text = ""
            for block in contents where (block["type"] as? String) == "text" {
                text += (block["text"] as? String) ?? ""
            }
            return ParsedCliLine(sessionId: sessionId, fullAssistantText: text.isEmpty ? nil : text)
        case "result":
            let resultText = json["result"] as? String
            return ParsedCliLine(sessionId: sessionId, fullAssistantText: (resultText?.isEmpty == false) ? resultText : nil)
        default:
            return ParsedCliLine(sessionId: sessionId)
        }
    }

    private static func parseCodexLine(_ json: [String: Any], sessionId: String?) -> ParsedCliLine {
        let type = (json["type"] as? String) ?? ""
        let item = json["item"] as? [String: Any]
        let itemType = (item?["type"] as? String) ?? ""
        let threadId = (json["thread_id"] as? String) ?? sessionId

        if type == "item.started" && itemType == "command_execution" {
            let callId = (item?["id"] as? String) ?? UUID().uuidString
            let command = (item?["command"] as? String) ?? "Command"
            return ParsedCliLine(
                sessionId: threadId,
                toolEvent: .toolCallStart(toolCallId: callId, name: command, kind: .execute, status: .inProgress)
            )
        }
        if type == "item.completed" {
            if itemType == "command_execution" {
                let callId = (item?["id"] as? String) ?? UUID().uuidString
                let exitCode = (item?["exit_code"] as? Int) ?? 0
                return ParsedCliLine(
                    sessionId: threadId,
                    toolEvent: .toolCallEnd(toolCallId: callId, status: exitCode == 0 ? .completed : .failed)
                )
            }
            if itemType == "reasoning", let text = item?["text"] as? String, !text.isEmpty {
                return ParsedCliLine(sessionId: threadId, thinkingDelta: text)
            }
            if itemType == "agent_message", let text = item?["text"] as? String, !text.isEmpty {
                return ParsedCliLine(sessionId: threadId, textDelta: text)
            }
        }
        return ParsedCliLine(sessionId: threadId)
    }
}

// MARK: - 3. Persistent Multi-Turn Ollama HTTP Streaming Session

public actor OllamaStreamSession: AcpSessionHandle {
    public nonisolated let provider: AcpProviderDescriptor
    public nonisolated let events: AsyncStream<AgentUiEventEnvelope>

    private let baseURL: URL
    private let channel = AcpEventChannel()
    private var translator = AcpEventTranslator()
    private var modelName: String?
    private var messages: [[String: String]] = []
    private var activeTask: Task<Void, Never>?
    private var isClosed = false

    public init(
        provider: AcpProviderDescriptor,
        baseURL: URL = URL(string: "http://127.0.0.1:11434")!
    ) {
        self.provider = provider
        self.baseURL = baseURL
        self.events = channel.stream
    }

    public func start(config: AcpSessionConfig) async throws {
        guard !isClosed else {
            throw AcpError(code: .sessionLost, message: "Session closed")
        }
        let tagsURL = baseURL.appendingPathComponent("api/tags")
        var req = URLRequest(url: tagsURL)
        req.timeoutInterval = 3.0
        do {
            let (data, response) = try await URLSession.shared.data(for: req)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                throw AcpError(code: .providerUnavailable, message: "Ollama daemon is not responding")
            }
            guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let models = json["models"] as? [[String: Any]],
                  let first = models.first?["name"] as? String,
                  !first.isEmpty else {
                throw AcpError(code: .providerUnavailable, message: "No Ollama models are installed")
            }
            self.modelName = first
            channel.emit(
                .sessionReady(
                    providerId: provider.id,
                    sessionId: "ollama-\(first)",
                    transportLabel: provider.transport.displayBadge
                )
            )
        } catch let err as AcpError {
            throw err
        } catch {
            throw AcpError(code: .providerUnavailable, message: "Ollama is offline")
        }
    }

    public func sendPrompt(_ prompt: String, systemContext: String, allowProposals: Bool) async {
        guard !isClosed, let modelName else {
            let (_, startEvents) = translator.beginRun()
            channel.emitAll(startEvents)
            channel.emitAll(translator.failRun(code: .providerUnavailable, message: "Ollama session is not ready"))
            return
        }

        await cancelRun()
        let (_, startEvents) = translator.beginRun()
        channel.emitAll(startEvents)

        let modeRule = allowProposals
            ? "You may emit safe cleanup proposals using FERRO_PROPOSAL:{...}."
            : "Read-only mode is active. Do not propose or request destructive deletions."
        var payloadMessages: [[String: String]] = [
            ["role": "system", "content": "\(systemContext)\n\(modeRule)"],
        ]
        payloadMessages.append(contentsOf: messages.suffix(12))
        payloadMessages.append(["role": "user", "content": prompt])

        let bodyObj: [String: Any] = [
            "model": modelName,
            "messages": payloadMessages,
            "stream": true,
        ]
        guard let bodyData = try? JSONSerialization.data(withJSONObject: bodyObj) else {
            channel.emitAll(translator.failRun(code: .protocolError, message: "Could not encode Ollama request"))
            return
        }

        var req = URLRequest(url: baseURL.appendingPathComponent("api/chat"))
        req.httpMethod = "POST"
        req.httpBody = bodyData
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.timeoutInterval = 45.0

        var assistantText = ""
        do {
            let (bytes, response) = try await URLSession.shared.bytes(for: req)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                channel.emitAll(translator.failRun(code: .requestFailed, message: "Ollama rejected request"))
                return
            }
            for try await line in bytes.lines {
                if Task.isCancelled {
                    channel.emitAll(translator.finishRun(.cancelled))
                    return
                }
                let parsed = Self.parseOllamaLine(line)
                if let thinking = parsed.thinkingDelta, !thinking.isEmpty {
                    channel.emitAll(translator.translateThinkingDelta(thinking))
                }
                if let text = parsed.textDelta, !text.isEmpty {
                    assistantText += text
                    channel.emitAll(translator.translateTextDelta(text))
                }
                if parsed.isDone { break }
            }
            if !assistantText.isEmpty {
                messages.append(["role": "user", "content": prompt])
                messages.append(["role": "assistant", "content": assistantText])
            }
            channel.emitAll(translator.finishRun(.endTurn))
        } catch {
            if Task.isCancelled {
                channel.emitAll(translator.finishRun(.cancelled))
            } else {
                channel.emitAll(translator.failRun(code: .requestFailed, message: "Ollama stream interrupted"))
            }
        }
    }

    public func cancelRun() async {
        activeTask?.cancel()
        activeTask = nil
    }

    public func resolvePermission(requestId: UInt64, resolution: AcpPermissionResolution) async {}

    public func close() async {
        guard !isClosed else { return }
        isClosed = true
        await cancelRun()
        channel.finish()
    }

    public struct ParsedOllamaLine: Sendable, Equatable {
        public let textDelta: String?
        public let thinkingDelta: String?
        public let isDone: Bool

        public init(textDelta: String? = nil, thinkingDelta: String? = nil, isDone: Bool = false) {
            self.textDelta = textDelta
            self.thinkingDelta = thinkingDelta
            self.isDone = isDone
        }
    }

    public static func parseOllamaLine(_ line: String) -> ParsedOllamaLine {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let data = trimmed.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return ParsedOllamaLine()
        }
        let message = json["message"] as? [String: Any]
        let content = message?["content"] as? String
        let thinking = message?["thinking"] as? String
        let done = (json["done"] as? Bool) ?? false
        return ParsedOllamaLine(
            textDelta: (content?.isEmpty == false) ? content : nil,
            thinkingDelta: (thinking?.isEmpty == false) ? thinking : nil,
            isDone: done
        )
    }
}

// MARK: - 4. Offline Local Telemetry Placeholder Session

public actor LocalTelemetryPlaceholderSession: AcpSessionHandle {
    public nonisolated let provider: AcpProviderDescriptor
    public nonisolated let events: AsyncStream<AgentUiEventEnvelope>
    private let channel = AcpEventChannel()

    public init(provider: AcpProviderDescriptor) {
        self.provider = provider
        self.events = channel.stream
    }

    public func start(config: AcpSessionConfig) async throws {
        channel.emit(
            .sessionReady(
                providerId: provider.id,
                sessionId: "local-telemetry",
                transportLabel: provider.transport.displayBadge
            )
        )
    }

    public func sendPrompt(_ prompt: String, systemContext: String, allowProposals: Bool) async {}
    public func cancelRun() async {}
    public func resolvePermission(requestId: UInt64, resolution: AcpPermissionResolution) async {}
    public func close() async {
        channel.finish()
    }
}

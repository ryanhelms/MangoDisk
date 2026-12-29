import Foundation
import XCTest
@testable import FerroDiskAcp
@testable import FerroDiskScanner

final class FerroDiskAcpTests: XCTestCase {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ferrodisk-acp-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func writeExecutableScript(at url: URL, contents: String) throws {
        try contents.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
    }

    // MARK: - 1. EventTranslator Ordering & Error Capping

    func testEventTranslatorOrderingSupersededRunAndErrorCap() {
        var translator = AcpEventTranslator()

        let (run1, start1) = translator.beginRun()
        XCTAssertEqual(run1, "run-1")
        XCTAssertEqual(start1, [.runStarted(runId: "run-1")])

        let thoughtEvents = translator.translateAcpSessionUpdate([
            "sessionUpdate": "agent_thought_chunk",
            "messageId": "t-1",
            "content": ["type": "text", "text": "Checking caches..."],
        ])
        XCTAssertEqual(
            thoughtEvents,
            [
                .thinkingMessageStart(messageId: "t-1"),
                .thinkingMessageContent(messageId: "t-1", delta: "Checking caches..."),
            ]
        )

        let textEvents = translator.translateAcpSessionUpdate([
            "sessionUpdate": "agent_message_chunk",
            "messageId": "m-1",
            "content": ["type": "text", "text": "Found 26 GB."],
        ])
        XCTAssertEqual(
            textEvents,
            [
                .textMessageStart(messageId: "m-1"),
                .textMessageContent(messageId: "m-1", delta: "Found 26 GB."),
            ]
        )

        let toolEvents = translator.translateAcpSessionUpdate([
            "sessionUpdate": "tool_call",
            "toolCallId": "tc-1",
            "title": "Scan caches",
            "kind": "search",
            "status": "in_progress",
            "rawInput": ["root": "/tmp"],
        ])
        XCTAssertEqual(toolEvents.count, 2)
        if case .toolCallStart(let id, let name, let kind, let status) = toolEvents[0] {
            XCTAssertEqual(id, "tc-1")
            XCTAssertEqual(name, "Scan caches")
            XCTAssertEqual(kind, .search)
            XCTAssertEqual(status, .inProgress)
        } else {
            XCTFail("Expected toolCallStart")
        }

        let toolEnd = translator.translateAcpSessionUpdate([
            "sessionUpdate": "tool_call_update",
            "toolCallId": "tc-1",
            "status": "completed",
        ])
        XCTAssertEqual(toolEnd, [.toolCallEnd(toolCallId: "tc-1", status: .completed)])

        let planEvents = translator.translateAcpSessionUpdate([
            "sessionUpdate": "plan",
            "entries": [
                ["content": "Inspect DerivedData", "priority": "high", "status": "completed"],
                ["content": "Summarize totals", "priority": "low", "status": "in_progress"],
            ],
        ])
        XCTAssertEqual(planEvents.count, 1)
        if case .planUpdated(let entries) = planEvents[0] {
            XCTAssertEqual(entries.count, 2)
            XCTAssertEqual(entries[0].priority, .high)
            XCTAssertEqual(entries[0].status, .completed)
            XCTAssertEqual(entries[1].status, .inProgress)
        } else {
            XCTFail("Expected planUpdated")
        }

        // Superseding an open run must close thinking/text and emit sessionLost for run-1.
        let (run2, start2) = translator.beginRun()
        XCTAssertEqual(run2, "run-2")
        XCTAssertEqual(start2.count, 4)
        XCTAssertEqual(start2[0], .thinkingMessageEnd(messageId: "t-1"))
        XCTAssertEqual(start2[1], .textMessageEnd(messageId: "m-1"))
        if case .runError(let errRunId, let code, _) = start2[2] {
            XCTAssertEqual(errRunId, "run-1")
            XCTAssertEqual(code, .sessionLost)
        } else {
            XCTFail("Expected runError closing superseded run-1")
        }
        XCTAssertEqual(start2[3], .runStarted(runId: "run-2"))

        // Error message is capped at 500 characters.
        let longError = String(repeating: "x", count: 800)
        let failEvents = translator.failRun(code: .requestFailed, message: longError)
        XCTAssertEqual(failEvents.count, 1)
        if case .runError(let errRunId, let code, let msg) = failEvents[0] {
            XCTAssertEqual(errRunId, "run-2")
            XCTAssertEqual(code, .requestFailed)
            XCTAssertEqual(msg.count, AcpEventTranslator.maxRunErrorMessageLength)
        } else {
            XCTFail("Expected capped runError")
        }
    }

    // MARK: - 2. End-to-End Live StdioAcpSession JSON-RPC 2.0 Wire Test

    func testStdioAcpSessionHandshakeStreamingPermissionsCancelAndClose() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let mockScript = dir.appendingPathComponent("mock-acp-agent.py")
        let logFile = dir.appendingPathComponent("wire-log.jsonl")
        try writeExecutableScript(
            at: mockScript,
            contents: """
            #!/usr/bin/env python3
            import json, sys

            log_path = \(String(reflecting: logFile.path))
            def log(obj):
                with open(log_path, "a") as f:
                    f.write(json.dumps(obj) + "\\n")

            def send(obj):
                sys.stdout.write(json.dumps(obj) + "\\n")
                sys.stdout.flush()

            for line in sys.stdin:
                line = line.strip()
                if not line:
                    continue
                msg = json.loads(line)
                log(msg)
                method = msg.get("method")
                rid = msg.get("id")
                if method == "initialize":
                    send({"jsonrpc": "2.0", "id": rid, "result": {"protocolVersion": 1, "agentCapabilities": {}}})
                elif method == "session/new":
                    send({"jsonrpc": "2.0", "id": rid, "result": {"sessionId": "sess-test-42"}})
                elif method == "session/prompt":
                    sid = msg["params"]["sessionId"]
                    send({"jsonrpc": "2.0", "method": "session/update", "params": {"sessionId": sid, "update": {"sessionUpdate": "agent_thought_chunk", "messageId": "th1", "content": {"type": "text", "text": "Inspecting disk."}}}})
                    send({"jsonrpc": "2.0", "method": "session/update", "params": {"sessionId": sid, "update": {"sessionUpdate": "tool_call", "toolCallId": "tc1", "title": "Trash cache", "kind": "delete", "status": "in_progress"}}})
                    send({"jsonrpc": "2.0", "method": "session/update", "params": {"sessionId": sid, "update": {"sessionUpdate": "plan", "entries": [{"content": "Verify target", "priority": "high", "status": "completed"}]}}})
                    send({"jsonrpc": "2.0", "id": 99, "method": "session/request_permission", "params": {"sessionId": sid, "toolCall": {"toolCallId": "tc1", "title": "Allow cache cleanup?", "kind": "delete"}, "options": [{"optionId": "allow_once", "name": "Allow Once", "kind": "allow_once"}, {"optionId": "reject_once", "name": "Reject", "kind": "reject_once"}]}})
                    perm_resp_line = sys.stdin.readline().strip()
                    perm_resp = json.loads(perm_resp_line)
                    log(perm_resp)
                    outcome = perm_resp["result"]["outcome"]["outcome"]
                    send({"jsonrpc": "2.0", "method": "session/update", "params": {"sessionId": sid, "update": {"sessionUpdate": "tool_call_update", "toolCallId": "tc1", "status": "completed"}}})
                    send({"jsonrpc": "2.0", "method": "session/update", "params": {"sessionId": sid, "update": {"sessionUpdate": "agent_message_chunk", "messageId": "m1", "content": {"type": "text", "text": f"Permission={outcome}"}}}})
                    send({"jsonrpc": "2.0", "id": rid, "result": {"stopReason": "end_turn"}})
                elif method == "session/cancel":
                    pass
            """
        )

        let descriptor = AcpProviderDescriptor(
            id: "mock-acp",
            displayName: "Mock ACP",
            transport: .stdioAcp,
            launch: AcpCommandSpec(program: mockScript.path),
            probe: AcpProbeSpec(binary: mockScript.path)
        )
        let session = StdioAcpSession(provider: descriptor, resolvedBinaryPath: mockScript.path)

        let collected = EventCollector()
        let consumer = Task {
            for await env in session.events {
                await collected.append(env)
                if case .permissionRequested(let req) = env.event {
                    await session.resolvePermission(
                        requestId: req.requestId,
                        resolution: .selected(optionId: "allow_once")
                    )
                }
            }
        }

        let mcpSpec = AcpMcpServerSpec(name: "mangodisk-mcp", command: "/usr/bin/true", args: ["--stdio"])
        try await session.start(config: AcpSessionConfig(cwd: dir.path, mcpServers: [mcpSpec], handshakeTimeoutSeconds: 5.0))
        await session.sendPrompt("Clean caches", systemContext: "Test ctx", allowProposals: true)
        await session.cancelRun()
        try? await Task.sleep(for: .milliseconds(150))
        await session.close()
        await consumer.value

        let envs = await collected.all()
        XCTAssertTrue(envs.allSatisfy { $0.schemaVersion == 1 })
        // Monotonic sequence numbers.
        for idx in 1..<envs.count {
            XCTAssertGreaterThan(envs[idx].seq, envs[idx - 1].seq)
        }

        XCTAssertTrue(envs.contains {
            if case .sessionReady("mock-acp", "sess-test-42", "ACP") = $0.event { return true }
            return false
        })
        XCTAssertTrue(envs.contains {
            if case .textMessageContent(_, let delta) = $0.event { return delta == "Permission=selected" }
            return false
        })
        XCTAssertTrue(envs.contains {
            if case .toolCallEnd("tc1", .completed) = $0.event { return true }
            return false
        })

        // Verify mcpServers, permission resolution, and session/cancel were transmitted on the wire.
        let wireObjects: [[String: Any]] = try String(contentsOf: logFile, encoding: .utf8)
            .split(whereSeparator: \.isNewline)
            .compactMap { line in
                guard let data = line.data(using: .utf8) else { return nil }
                return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            }
        XCTAssertTrue(wireObjects.contains { obj in
            guard obj["method"] as? String == "session/new",
                  let params = obj["params"] as? [String: Any],
                  let servers = params["mcpServers"] as? [[String: Any]] else { return false }
            return servers.contains { $0["name"] as? String == "mangodisk-mcp" }
        })
        XCTAssertTrue(wireObjects.contains { $0["method"] as? String == "session/cancel" })
        XCTAssertTrue(wireObjects.contains { obj in
            guard let result = obj["result"] as? [String: Any],
                  let outcome = result["outcome"] as? [String: Any] else { return false }
            return (outcome["optionId"] as? String) == "allow_once"
        })
    }

    // MARK: - 3. Streaming CLI & Ollama NDJSON Parsers

    func testClaudeAndCodexAndOllamaStreamingParsers() {
        let claudeSys = StreamingCliSession.parseStreamingCliLine(
            #"{"type":"system","subtype":"init","session_id":"cl-99"}"#,
            providerId: "claude"
        )
        XCTAssertEqual(claudeSys.sessionId, "cl-99")

        let claudeText = StreamingCliSession.parseStreamingCliLine(
            #"{"type":"stream_event","event":{"type":"content_block_delta","delta":{"type":"text_delta","text":"Hello "}}}"#,
            providerId: "claude"
        )
        XCTAssertEqual(claudeText.textDelta, "Hello ")

        let claudeThink = StreamingCliSession.parseStreamingCliLine(
            #"{"type":"stream_event","event":{"type":"content_block_delta","delta":{"type":"thinking_delta","thinking":"Checking..."}}}"#,
            providerId: "claude"
        )
        XCTAssertEqual(claudeThink.thinkingDelta, "Checking...")

        let claudeTool = StreamingCliSession.parseStreamingCliLine(
            #"{"type":"stream_event","event":{"type":"content_block_start","content_block":{"type":"tool_use","id":"tu-1","name":"search"}}}"#,
            providerId: "claude"
        )
        XCTAssertEqual(claudeTool.toolEvent, .toolCallStart(toolCallId: "tu-1", name: "search", kind: .search, status: .inProgress))

        let codexMsg = StreamingCliSession.parseStreamingCliLine(
            #"{"type":"item.completed","thread_id":"th-7","item":{"type":"agent_message","text":"Done analyzing."}}"#,
            providerId: "codex"
        )
        XCTAssertEqual(codexMsg.sessionId, "th-7")
        XCTAssertEqual(codexMsg.textDelta, "Done analyzing.")

        let codexCmd = StreamingCliSession.parseStreamingCliLine(
            #"{"type":"item.started","item":{"id":"cmd-1","type":"command_execution","command":"du -sh"}}"#,
            providerId: "codex"
        )
        XCTAssertEqual(codexCmd.toolEvent, .toolCallStart(toolCallId: "cmd-1", name: "du -sh", kind: .execute, status: .inProgress))

        let ollamaChunk = OllamaStreamSession.parseOllamaLine(
            #"{"message":{"role":"assistant","content":"26 GB","thinking":"Summing caches"},"done":false}"#
        )
        XCTAssertEqual(ollamaChunk.textDelta, "26 GB")
        XCTAssertEqual(ollamaChunk.thinkingDelta, "Summing caches")
        XCTAssertFalse(ollamaChunk.isDone)
    }

    // MARK: - 4. Concurrent Provider Probing & Timeout Reaping

    func testProviderCatalogProbesStubAndRejectsMissingFailingAndHungBinaries() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let okStub = dir.appendingPathComponent("stub-ok")
        let failStub = dir.appendingPathComponent("stub-fail")
        let hangStub = dir.appendingPathComponent("stub-hang")
        try writeExecutableScript(at: okStub, contents: "#!/bin/sh\necho 'stub-ok 2.4.1'\n")
        try writeExecutableScript(at: failStub, contents: "#!/bin/sh\nexit 1\n")
        try writeExecutableScript(at: hangStub, contents: "#!/bin/sh\nsleep 10\n")

        let catalog: [AcpProviderDescriptor] = [
            AcpProviderDescriptor(id: "ok", displayName: "OK", transport: .streamingCli, launch: AcpCommandSpec(program: "stub-ok"), probe: AcpProbeSpec(binary: "stub-ok")),
            AcpProviderDescriptor(id: "missing", displayName: "Missing", transport: .streamingCli, launch: AcpCommandSpec(program: "does-not-exist"), probe: AcpProbeSpec(binary: "does-not-exist")),
            AcpProviderDescriptor(id: "fail", displayName: "Fail", transport: .streamingCli, launch: AcpCommandSpec(program: "stub-fail"), probe: AcpProbeSpec(binary: "stub-fail")),
            AcpProviderDescriptor(id: "hang", displayName: "Hang", transport: .streamingCli, launch: AcpCommandSpec(program: "stub-hang"), probe: AcpProbeSpec(binary: "stub-hang")),
            AcpProviderDescriptor(id: "local", displayName: "Local", transport: .localTelemetry, launch: AcpCommandSpec(program: "local"), probe: AcpProbeSpec(binary: "local")),
        ]

        let results = await AcpProviderCatalog.probeProviders(
            catalog,
            searchPaths: [dir.path],
            timeoutSeconds: 0.4
        )
        XCTAssertEqual(results.map(\.id), ["ok", "missing", "fail", "hang", "local"])
        XCTAssertTrue(results[0].isAvailable)
        XCTAssertEqual(results[0].version, "stub-ok 2.4.1")
        XCTAssertFalse(results[1].isAvailable)
        XCTAssertFalse(results[2].isAvailable)
        XCTAssertFalse(results[3].isAvailable)
        XCTAssertTrue(results[4].isAvailable)
    }

    // MARK: - 5. Cleanup Proposal Parsing & SafetyGuard Enforcement

    func testProposalParserExtractsSafePathsStripsDirectiveAndBlocksProtectedRoots() {
        let raw = """
        Developer caches are your largest safe win.
        FERRO_PROPOSAL:{"title":"Clear Xcode DerivedData","scope":"cleanup","paths":["/Users/example/Library/Developer/Xcode/DerivedData","/System/Library/CoreServices","/private/var/db/receipts","/var/db/lock"],"estimated_bytes":2050000000,"risk":"Recoverable","reason":"Rebuilt on demand."}
        You can review before moving to Trash.
        """

        let blockedGuard: (String) -> Bool = { path in
            path.hasPrefix("/System") || path.hasPrefix("/var/db") || path.hasPrefix("/private/var/db")
        }

        // Propose mode ON: safe path kept, protected paths stripped, directive removed from prose.
        let result = AcpProposalParser.extractProposals(
            from: raw,
            allowProposals: true,
            isProtectedPath: blockedGuard
        )
        XCTAssertFalse(result.cleanedText.contains("FERRO_PROPOSAL:"))
        XCTAssertTrue(result.cleanedText.contains("Developer caches are your largest safe win."))
        XCTAssertTrue(result.cleanedText.contains("You can review before moving to Trash."))
        XCTAssertEqual(result.proposals.count, 1)
        XCTAssertEqual(result.proposals[0].title, "Clear Xcode DerivedData")
        XCTAssertEqual(result.proposals[0].targetPaths, ["/Users/example/Library/Developer/Xcode/DerivedData"])
        XCTAssertEqual(result.proposals[0].estimatedBytes, 2_050_000_000)

        // Read-only mode: directives stripped and zero proposals emitted.
        let readOnly = AcpProposalParser.extractProposals(
            from: raw,
            allowProposals: false,
            isProtectedPath: blockedGuard
        )
        XCTAssertFalse(readOnly.cleanedText.contains("FERRO_PROPOSAL:"))
        XCTAssertTrue(readOnly.proposals.isEmpty)
    }
}

private actor EventCollector {
    private var items: [AgentUiEventEnvelope] = []
    func append(_ env: AgentUiEventEnvelope) { items.append(env) }
    func all() -> [AgentUiEventEnvelope] { items }
}

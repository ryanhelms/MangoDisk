import Darwin
import Foundation

public enum AcpTransportKind: String, Sendable, Codable, Equatable, Hashable {
    case stdioAcp = "stdio_acp"
    case streamingCli = "streaming_cli"
    case ollamaHttp = "ollama_http"
    case localTelemetry = "local_telemetry"

    public var displayBadge: String {
        switch self {
        case .stdioAcp: return "ACP"
        case .streamingCli: return "Stream"
        case .ollamaHttp: return "Ollama"
        case .localTelemetry: return "Local"
        }
    }
}

public struct AcpProviderDescriptor: Identifiable, Sendable, Codable, Equatable, Hashable {
    public let id: String
    public let displayName: String
    public let transport: AcpTransportKind
    public let launch: AcpCommandSpec
    public let probe: AcpProbeSpec

    public init(
        id: String,
        displayName: String,
        transport: AcpTransportKind,
        launch: AcpCommandSpec,
        probe: AcpProbeSpec
    ) {
        self.id = id
        self.displayName = displayName
        self.transport = transport
        self.launch = launch
        self.probe = probe
    }
}

public struct AcpProbedProvider: Identifiable, Sendable, Equatable, Hashable {
    public var id: String { descriptor.id }
    public let descriptor: AcpProviderDescriptor
    public let isAvailable: Bool
    public let version: String?
    public let resolvedBinaryPath: String?

    public init(
        descriptor: AcpProviderDescriptor,
        isAvailable: Bool,
        version: String? = nil,
        resolvedBinaryPath: String? = nil
    ) {
        self.descriptor = descriptor
        self.isAvailable = isAvailable
        self.version = version
        self.resolvedBinaryPath = resolvedBinaryPath
    }
}

public enum AcpProviderCatalog {
    public static let defaultProbeTimeoutSeconds: Double = 3.0
    private static let maxVersionTextLength: Int = 64

    /// Default provider catalog combining zero-install streaming CLIs,
    /// full JSON-RPC 2.0 ACP stdio adapters, local Ollama HTTP streaming,
    /// and an always-available offline telemetry fallback.
    public static func defaultProviders(searchPaths: [String]? = nil) -> [AcpProviderDescriptor] {
        let claudeAcpLaunch: AcpCommandSpec
        let claudeAcpProbe: AcpProbeSpec
        if resolveExecutable(named: "claude-code-acp", searchPaths: searchPaths) != nil {
            claudeAcpLaunch = AcpCommandSpec(
                program: "claude-code-acp",
                clearedEnvKeys: ["CLAUDECODE"]
            )
            claudeAcpProbe = AcpProbeSpec(binary: "claude-code-acp", companionBinaries: ["claude"])
        } else {
            claudeAcpLaunch = AcpCommandSpec(
                program: "npx",
                args: ["-y", "@zed-industries/claude-code-acp@latest"],
                clearedEnvKeys: ["CLAUDECODE"]
            )
            claudeAcpProbe = AcpProbeSpec(binary: "npx", companionBinaries: ["claude"])
        }

        let codexAcpLaunch: AcpCommandSpec
        let codexAcpProbe: AcpProbeSpec
        if resolveExecutable(named: "codex-acp", searchPaths: searchPaths) != nil {
            codexAcpLaunch = AcpCommandSpec(program: "codex-acp")
            codexAcpProbe = AcpProbeSpec(binary: "codex-acp", companionBinaries: ["codex"])
        } else {
            codexAcpLaunch = AcpCommandSpec(
                program: "npx",
                args: ["-y", "@zed-industries/codex-acp@latest"]
            )
            codexAcpProbe = AcpProbeSpec(binary: "npx", companionBinaries: ["codex"])
        }

        return [
            AcpProviderDescriptor(
                id: "claude",
                displayName: "Claude Code",
                transport: .streamingCli,
                launch: AcpCommandSpec(
                    program: "claude",
                    args: [
                        "-p",
                        "--verbose",
                        "--output-format", "stream-json",
                        "--include-partial-messages",
                    ],
                    clearedEnvKeys: ["CLAUDECODE"]
                ),
                probe: AcpProbeSpec(binary: "claude")
            ),
            AcpProviderDescriptor(
                id: "claude-acp",
                displayName: "Claude Code (ACP)",
                transport: .stdioAcp,
                launch: claudeAcpLaunch,
                probe: claudeAcpProbe
            ),
            AcpProviderDescriptor(
                id: "codex",
                displayName: "OpenAI Codex",
                transport: .streamingCli,
                launch: AcpCommandSpec(
                    program: "codex",
                    args: ["exec", "--json", "--sandbox", "read-only", "--skip-git-repo-check"]
                ),
                probe: AcpProbeSpec(binary: "codex")
            ),
            AcpProviderDescriptor(
                id: "codex-acp",
                displayName: "Codex (ACP)",
                transport: .stdioAcp,
                launch: codexAcpLaunch,
                probe: codexAcpProbe
            ),
            AcpProviderDescriptor(
                id: "ollama",
                displayName: "Ollama Local",
                transport: .ollamaHttp,
                launch: AcpCommandSpec(program: "ollama"),
                probe: AcpProbeSpec(binary: "ollama")
            ),
            AcpProviderDescriptor(
                id: "kimi-acp",
                displayName: "Kimi (ACP)",
                transport: .stdioAcp,
                launch: AcpCommandSpec(program: "kimi", args: ["acp"]),
                probe: AcpProbeSpec(binary: "kimi")
            ),
            AcpProviderDescriptor(
                id: "local",
                displayName: "Local Telemetry",
                transport: .localTelemetry,
                launch: AcpCommandSpec(program: "local"),
                probe: AcpProbeSpec(binary: "local")
            ),
        ]
    }

    /// Standard macOS executable search directories supplementing `PATH`.
    public static func defaultSearchPaths() -> [String] {
        var dirs: [String] = []
        if let pathEnv = ProcessInfo.processInfo.environment["PATH"], !pathEnv.isEmpty {
            dirs.append(contentsOf: pathEnv.split(separator: ":").map(String.init))
        }
        let home = NSHomeDirectory()
        dirs.append(contentsOf: [
            "\(home)/.local/bin",
            "\(home)/.local/share/mise/shims",
            "/opt/homebrew/bin",
            "/usr/local/bin",
            "/usr/bin",
            "/bin",
        ])
        var seen = Set<String>()
        return dirs.filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    /// Resolve a bare executable name or explicit path against search paths.
    public static func resolveExecutable(named name: String, searchPaths: [String]? = nil) -> String? {
        guard !name.isEmpty else { return nil }
        let fm = FileManager.default
        if name.contains("/") {
            return fm.isExecutableFile(atPath: name) ? name : nil
        }
        let dirs = searchPaths ?? defaultSearchPaths()
        for dir in dirs {
            let candidate = dir.hasSuffix("/") ? "\(dir)\(name)" : "\(dir)/\(name)"
            if fm.isExecutableFile(atPath: candidate) {
                return candidate
            }
        }
        return nil
    }

    /// Probe providers concurrently while preserving catalog order. Absent,
    /// non-zero, or hung binaries fail closed without blocking UI startup.
    public static func probeProviders(
        _ descriptors: [AcpProviderDescriptor]? = nil,
        searchPaths: [String]? = nil,
        timeoutSeconds: Double = defaultProbeTimeoutSeconds
    ) async -> [AcpProbedProvider] {
        let catalog = descriptors ?? defaultProviders(searchPaths: searchPaths)
        let dirs = searchPaths ?? defaultSearchPaths()

        let indexedResults = await withTaskGroup(of: (Int, AcpProbedProvider).self) { group in
            for (index, descriptor) in catalog.enumerated() {
                group.addTask {
                    let probed = await probeOne(
                        descriptor,
                        searchPaths: dirs,
                        timeoutSeconds: timeoutSeconds
                    )
                    return (index, probed)
                }
            }
            var collected: [(Int, AcpProbedProvider)] = []
            for await entry in group {
                collected.append(entry)
            }
            return collected
        }

        return indexedResults
            .sorted { $0.0 < $1.0 }
            .map(\.1)
    }

    private static func probeOne(
        _ descriptor: AcpProviderDescriptor,
        searchPaths: [String],
        timeoutSeconds: Double
    ) async -> AcpProbedProvider {
        if descriptor.transport == .localTelemetry {
            return AcpProbedProvider(
                descriptor: descriptor,
                isAvailable: true,
                version: "Built-in",
                resolvedBinaryPath: nil
            )
        }

        guard let binaryPath = resolveExecutable(named: descriptor.probe.binary, searchPaths: searchPaths) else {
            return AcpProbedProvider(descriptor: descriptor, isAvailable: false)
        }

        for companion in descriptor.probe.companionBinaries {
            guard resolveExecutable(named: companion, searchPaths: searchPaths) != nil else {
                return AcpProbedProvider(descriptor: descriptor, isAvailable: false)
            }
        }

        let launchResolved = resolveExecutable(named: descriptor.launch.program, searchPaths: searchPaths) ?? binaryPath
        guard let version = await readVersion(
            binaryPath: binaryPath,
            args: descriptor.probe.versionArgs,
            searchPaths: searchPaths,
            timeoutSeconds: timeoutSeconds
        ) else {
            return AcpProbedProvider(descriptor: descriptor, isAvailable: false)
        }

        let compactVersion = sanitizeVersion(version)
        return AcpProbedProvider(
            descriptor: descriptor,
            isAvailable: true,
            version: compactVersion,
            resolvedBinaryPath: launchResolved
        )
    }

    private static func sanitizeVersion(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleaned = trimmed
            .replacingOccurrences(of: "ollama version is ", with: "")
            .replacingOccurrences(of: "codex-cli ", with: "")
            .replacingOccurrences(of: " (Claude Code)", with: "")
        return String(cleaned.prefix(maxVersionTextLength))
    }

    private static func readVersion(
        binaryPath: String,
        args: [String],
        searchPaths: [String],
        timeoutSeconds: Double
    ) async -> String? {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                let proc = Process()
                let outPipe = Pipe()
                proc.executableURL = URL(fileURLWithPath: binaryPath)
                proc.arguments = args
                proc.standardInput = FileHandle.nullDevice
                proc.standardOutput = outPipe
                proc.standardError = FileHandle.nullDevice

                var env = ProcessInfo.processInfo.environment
                env["PATH"] = searchPaths.joined(separator: ":")
                proc.environment = env

                let state = ProbeTerminationBox()
                let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
                timer.schedule(deadline: .now() + max(0.2, timeoutSeconds))
                timer.setEventHandler {
                    state.markTimedOut()
                    if proc.isRunning {
                        let pid = proc.processIdentifier
                        kill(pid, SIGTERM)
                        usleep(120_000)
                        if proc.isRunning {
                            kill(pid, SIGKILL)
                        }
                    }
                }

                do {
                    try proc.run()
                } catch {
                    timer.cancel()
                    continuation.resume(returning: nil)
                    return
                }

                timer.resume()
                let data = outPipe.fileHandleForReading.readDataToEndOfFile()
                proc.waitUntilExit()
                timer.cancel()

                guard !state.timedOut, proc.terminationStatus == 0 else {
                    continuation.resume(returning: nil)
                    return
                }
                guard let text = String(data: data, encoding: .utf8),
                      let firstLine = text.split(whereSeparator: \.isNewline).first else {
                    continuation.resume(returning: nil)
                    return
                }
                let line = firstLine.trimmingCharacters(in: .whitespacesAndNewlines)
                continuation.resume(returning: line.isEmpty ? nil : line)
            }
        }
    }
}

private final class ProbeTerminationBox: @unchecked Sendable {
    private let lock = NSLock()
    private var _timedOut: Bool = false

    var timedOut: Bool {
        lock.lock()
        defer { lock.unlock() }
        return _timedOut
    }

    func markTimedOut() {
        lock.lock()
        _timedOut = true
        lock.unlock()
    }
}

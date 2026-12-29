import Foundation

// MARK: - ACP Error Contracts

public enum AcpErrorCode: String, Sendable, Codable, Equatable, Hashable {
    case providerUnknown = "provider_unknown"
    case providerUnavailable = "provider_unavailable"
    case spawnFailed = "spawn_failed"
    case handshakeFailed = "handshake_failed"
    case handshakeTimeout = "handshake_timeout"
    case sessionLost = "session_lost"
    case protocolError = "protocol_error"
    case requestFailed = "request_failed"
    case permissionTimeout = "permission_timeout"
    case cancelled = "cancelled"
}

public struct AcpError: Error, Sendable, Equatable, LocalizedError {
    public let code: AcpErrorCode
    public let message: String

    public init(code: AcpErrorCode, message: String) {
        self.code = code
        self.message = String(message.prefix(500))
    }

    public var errorDescription: String? {
        message
    }
}

// MARK: - Launch, Probe & MCP Specifications

public struct AcpEnvEntry: Sendable, Codable, Equatable, Hashable {
    public let name: String
    public let value: String

    public init(name: String, value: String) {
        self.name = name
        self.value = value
    }
}

public struct AcpCommandSpec: Sendable, Codable, Equatable, Hashable {
    public let program: String
    public let args: [String]
    public let env: [AcpEnvEntry]
    public let clearedEnvKeys: [String]

    public init(
        program: String,
        args: [String] = [],
        env: [AcpEnvEntry] = [],
        clearedEnvKeys: [String] = []
    ) {
        self.program = program
        self.args = args
        self.env = env
        self.clearedEnvKeys = clearedEnvKeys
    }
}

public struct AcpProbeSpec: Sendable, Codable, Equatable, Hashable {
    public let binary: String
    public let versionArgs: [String]
    public let companionBinaries: [String]

    public init(
        binary: String,
        versionArgs: [String] = ["--version"],
        companionBinaries: [String] = []
    ) {
        self.binary = binary
        self.versionArgs = versionArgs
        self.companionBinaries = companionBinaries
    }
}

public struct AcpMcpServerSpec: Sendable, Codable, Equatable, Hashable {
    public let name: String
    public let command: String
    public let args: [String]
    public let env: [AcpEnvEntry]

    public init(
        name: String,
        command: String,
        args: [String] = [],
        env: [AcpEnvEntry] = []
    ) {
        self.name = name
        self.command = command
        self.args = args
        self.env = env
    }
}

public struct AcpSessionConfig: Sendable, Equatable {
    public let cwd: String
    public let mcpServers: [AcpMcpServerSpec]
    public let handshakeTimeoutSeconds: Double
    public let permissionTimeoutSeconds: Double
    public let allowMutations: Bool

    public init(
        cwd: String = NSHomeDirectory(),
        mcpServers: [AcpMcpServerSpec] = [],
        handshakeTimeoutSeconds: Double = 30.0,
        permissionTimeoutSeconds: Double = 120.0,
        allowMutations: Bool = false
    ) {
        self.cwd = cwd
        self.mcpServers = mcpServers
        self.handshakeTimeoutSeconds = handshakeTimeoutSeconds
        self.permissionTimeoutSeconds = permissionTimeoutSeconds
        self.allowMutations = allowMutations
    }
}

// MARK: - AG-UI-Aligned Event Vocabulary (Mirrors mangodisk-acp/src/event.rs)

public enum AcpRunStopReason: String, Sendable, Codable, Equatable, Hashable {
    case endTurn = "end_turn"
    case maxTokens = "max_tokens"
    case maxTurnRequests = "max_turn_requests"
    case refusal = "refusal"
    case cancelled = "cancelled"
    case other = "other"

    public static func fromWire(_ raw: String?) -> AcpRunStopReason {
        switch raw?.lowercased() {
        case "end_turn", "endturn", "stop": return .endTurn
        case "max_tokens", "maxtokens", "length": return .maxTokens
        case "max_turn_requests": return .maxTurnRequests
        case "refusal": return .refusal
        case "cancelled", "canceled": return .cancelled
        default: return .other
        }
    }
}

public enum AcpToolCallKind: String, Sendable, Codable, Equatable, Hashable {
    case read
    case edit
    case delete
    case move
    case search
    case execute
    case think
    case fetch
    case switchMode = "switch_mode"
    case other

    public var isMutating: Bool {
        switch self {
        case .edit, .delete, .move, .execute:
            return true
        case .read, .search, .think, .fetch, .switchMode, .other:
            return false
        }
    }

    public var symbolName: String {
        switch self {
        case .read: return "doc.text"
        case .edit: return "pencil"
        case .delete: return "trash"
        case .move: return "arrow.right.doc.on.clipboard"
        case .search: return "magnifyingglass"
        case .execute: return "terminal"
        case .think: return "brain"
        case .fetch: return "globe"
        case .switchMode: return "arrow.triangle.2.circlepath"
        case .other: return "wrench"
        }
    }

    public static func fromWire(_ raw: String?) -> AcpToolCallKind {
        switch raw?.lowercased() {
        case "read": return .read
        case "edit", "write": return .edit
        case "delete", "remove", "trash": return .delete
        case "move", "rename": return .move
        case "search", "grep", "find": return .search
        case "execute", "bash", "shell", "command": return .execute
        case "think": return .think
        case "fetch", "http": return .fetch
        case "switch_mode": return .switchMode
        default: return .other
        }
    }
}

public enum AcpToolCallStatus: String, Sendable, Codable, Equatable, Hashable {
    case pending
    case inProgress = "in_progress"
    case completed
    case failed
    case other

    public var isTerminal: Bool {
        self == .completed || self == .failed
    }

    public static func fromWire(_ raw: String?) -> AcpToolCallStatus {
        switch raw?.lowercased() {
        case "pending": return .pending
        case "in_progress", "running", "inprogress": return .inProgress
        case "completed", "done", "success", "ok": return .completed
        case "failed", "error": return .failed
        default: return .other
        }
    }
}

public enum AcpPlanEntryPriority: String, Sendable, Codable, Equatable, Hashable {
    case high
    case medium
    case low
    case other

    public static func fromWire(_ raw: String?) -> AcpPlanEntryPriority {
        switch raw?.lowercased() {
        case "high": return .high
        case "medium": return .medium
        case "low": return .low
        default: return .other
        }
    }
}

public enum AcpPlanEntryStatus: String, Sendable, Codable, Equatable, Hashable {
    case pending
    case inProgress = "in_progress"
    case completed
    case other

    public static func fromWire(_ raw: String?) -> AcpPlanEntryStatus {
        switch raw?.lowercased() {
        case "pending": return .pending
        case "in_progress", "running": return .inProgress
        case "completed", "done": return .completed
        default: return .other
        }
    }
}

public struct AcpPlanEntry: Identifiable, Sendable, Codable, Equatable, Hashable {
    public let id: String
    public let content: String
    public let priority: AcpPlanEntryPriority
    public let status: AcpPlanEntryStatus

    public init(
        id: String = UUID().uuidString,
        content: String,
        priority: AcpPlanEntryPriority = .medium,
        status: AcpPlanEntryStatus = .pending
    ) {
        self.id = id
        self.content = content
        self.priority = priority
        self.status = status
    }
}

public enum AcpPermissionOptionKind: String, Sendable, Codable, Equatable, Hashable {
    case allowOnce = "allow_once"
    case allowAlways = "allow_always"
    case rejectOnce = "reject_once"
    case rejectAlways = "reject_always"
    case other

    public var isAllow: Bool {
        self == .allowOnce || self == .allowAlways
    }

    public static func fromWire(_ raw: String?) -> AcpPermissionOptionKind {
        switch raw?.lowercased() {
        case "allow_once", "allowonce": return .allowOnce
        case "allow_always", "allowalways": return .allowAlways
        case "reject_once", "rejectonce", "deny_once": return .rejectOnce
        case "reject_always", "rejectalways", "deny_always": return .rejectAlways
        default: return .other
        }
    }
}

public struct AcpPermissionOption: Identifiable, Sendable, Codable, Equatable, Hashable {
    public var id: String { optionId }
    public let optionId: String
    public let label: String
    public let kind: AcpPermissionOptionKind

    public init(optionId: String, label: String, kind: AcpPermissionOptionKind) {
        self.optionId = optionId
        self.label = label
        self.kind = kind
    }
}

public struct AcpPermissionRequest: Identifiable, Sendable, Codable, Equatable, Hashable {
    public var id: UInt64 { requestId }
    public let requestId: UInt64
    public let toolCallId: String
    public let title: String
    public let toolKind: AcpToolCallKind
    public let options: [AcpPermissionOption]

    public init(
        requestId: UInt64,
        toolCallId: String,
        title: String,
        toolKind: AcpToolCallKind = .other,
        options: [AcpPermissionOption]
    ) {
        self.requestId = requestId
        self.toolCallId = toolCallId
        self.title = title
        self.toolKind = toolKind
        self.options = options
    }
}

public enum AcpPermissionResolution: Sendable, Codable, Equatable, Hashable {
    case selected(optionId: String)
    case declined
}

// MARK: - Executable Cleanup Proposals

public enum AcpCleanupProposalStatus: String, Sendable, Codable, Equatable, Hashable {
    case pending
    case executed
    case dryRunComplete = "dry_run_complete"
    case declined
    case blocked
}

public struct AcpCleanupProposal: Identifiable, Sendable, Codable, Equatable, Hashable {
    public let id: String
    public let title: String
    public let scope: String
    public let targetPaths: [String]
    public let estimatedBytes: Int64
    public let riskLabel: String
    public let reason: String
    public var status: AcpCleanupProposalStatus

    public init(
        id: String,
        title: String,
        scope: String,
        targetPaths: [String],
        estimatedBytes: Int64,
        riskLabel: String,
        reason: String,
        status: AcpCleanupProposalStatus = .pending
    ) {
        self.id = id
        self.title = title
        self.scope = scope
        self.targetPaths = targetPaths
        self.estimatedBytes = max(0, estimatedBytes)
        self.riskLabel = riskLabel
        self.reason = reason
        self.status = status
    }
}

// MARK: - Stream Envelope & Events

public enum AgentUiEvent: Sendable, Equatable {
    case sessionReady(providerId: String, sessionId: String, transportLabel: String)
    case runStarted(runId: String)
    case runFinished(runId: String, stopReason: AcpRunStopReason)
    case runError(runId: String?, code: AcpErrorCode, message: String)
    case textMessageStart(messageId: String)
    case textMessageContent(messageId: String, delta: String)
    case textMessageEnd(messageId: String)
    case thinkingMessageStart(messageId: String)
    case thinkingMessageContent(messageId: String, delta: String)
    case thinkingMessageEnd(messageId: String)
    case toolCallStart(toolCallId: String, name: String, kind: AcpToolCallKind, status: AcpToolCallStatus)
    case toolCallArgs(toolCallId: String, argsSummary: String)
    case toolCallEnd(toolCallId: String, status: AcpToolCallStatus)
    case planUpdated(entries: [AcpPlanEntry])
    case permissionRequested(request: AcpPermissionRequest)
    case proposalEmitted(proposal: AcpCleanupProposal)
}

public struct AgentUiEventEnvelope: Sendable, Equatable {
    public static let currentSchemaVersion: Int = 1

    public let schemaVersion: Int
    public let seq: UInt64
    public let event: AgentUiEvent

    public init(seq: UInt64, event: AgentUiEvent, schemaVersion: Int = Self.currentSchemaVersion) {
        self.schemaVersion = schemaVersion
        self.seq = seq
        self.event = event
    }
}

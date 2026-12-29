import Foundation

/// Pure synchronous state machine that translates raw ACP `session/update`
/// notifications and streaming CLI/Ollama deltas into ordered `AgentUiEvent`s.
/// Mirrors `src-tauri/crates/mangodisk-acp/src/translate.rs`.
public struct AcpEventTranslator: Sendable {
    public static let maxRunErrorMessageLength: Int = 500
    public static let maxToolArgsSummaryLength: Int = 240

    private var nextRunSeq: UInt64 = 0
    private var nextMessageSeq: UInt64 = 0
    private var activeRunId: String?
    private var openTextMessageId: String?
    private var openThinkingMessageId: String?

    public init() {}

    public var currentRunId: String? { activeRunId }

    /// Begin a prompt run. Any previously unclosed run is closed cleanly with
    /// `*End` events and a `sessionLost` error so consumers never see overlap.
    public mutating func beginRun() -> (runId: String, events: [AgentUiEvent]) {
        var events: [AgentUiEvent] = []
        if let previous = activeRunId {
            activeRunId = nil
            events.append(contentsOf: closeOpenMessages())
            events.append(
                .runError(
                    runId: previous,
                    code: .sessionLost,
                    message: "Run was superseded by a new prompt before completing"
                )
            )
        }

        nextRunSeq &+= 1
        let runId = "run-\(nextRunSeq)"
        activeRunId = runId
        events.append(.runStarted(runId: runId))
        return (runId, events)
    }

    /// Close the active run normally, closing any open thinking/text messages first.
    public mutating func finishRun(_ stopReason: AcpRunStopReason) -> [AgentUiEvent] {
        guard let runId = activeRunId else { return [] }
        activeRunId = nil
        var events = closeOpenMessages()
        events.append(.runFinished(runId: runId, stopReason: stopReason))
        return events
    }

    /// Close the active run with an error, capping forwarded message text.
    public mutating func failRun(code: AcpErrorCode, message: String) -> [AgentUiEvent] {
        guard let runId = activeRunId else { return [] }
        activeRunId = nil
        var events = closeOpenMessages()
        events.append(
            .runError(
                runId: runId,
                code: code,
                message: String(message.prefix(Self.maxRunErrorMessageLength))
            )
        )
        return events
    }

    /// Emit a streaming text delta, opening/switching message IDs as needed.
    public mutating func translateTextDelta(_ delta: String, messageId: String? = nil) -> [AgentUiEvent] {
        guard !delta.isEmpty else { return [] }
        return translateChunk(delta: delta, explicitMessageId: messageId, isThinking: false)
    }

    /// Emit a streaming reasoning/thought delta, opening/switching message IDs as needed.
    public mutating func translateThinkingDelta(_ delta: String, messageId: String? = nil) -> [AgentUiEvent] {
        guard !delta.isEmpty else { return [] }
        return translateChunk(delta: delta, explicitMessageId: messageId, isThinking: true)
    }

    /// Translate one ACP `session/update` payload dictionary.
    public mutating func translateAcpSessionUpdate(_ update: [String: Any]) -> [AgentUiEvent] {
        let kind = (update["sessionUpdate"] as? String) ?? (update["type"] as? String) ?? ""
        switch kind {
        case "agent_message_chunk":
            return translateAcpContentChunk(update, isThinking: false)
        case "agent_thought_chunk":
            return translateAcpContentChunk(update, isThinking: true)
        case "tool_call":
            return translateAcpToolCall(update)
        case "tool_call_update":
            return translateAcpToolCallUpdate(update)
        case "plan":
            return translateAcpPlan(update)
        default:
            return []
        }
    }

    /// Summarize a raw JSON input payload without exposing huge blobs.
    public static func summarizeArgs(_ rawInput: Any?) -> String {
        guard let rawInput else { return "" }
        if let str = rawInput as? String {
            return String(str.trimmingCharacters(in: .whitespacesAndNewlines).prefix(maxToolArgsSummaryLength))
        }
        guard JSONSerialization.isValidJSONObject(rawInput),
              let data = try? JSONSerialization.data(withJSONObject: rawInput, options: [.sortedKeys]),
              let json = String(data: data, encoding: .utf8) else {
            return ""
        }
        return String(json.prefix(maxToolArgsSummaryLength))
    }

    private mutating func translateAcpContentChunk(_ update: [String: Any], isThinking: Bool) -> [AgentUiEvent] {
        let contentObj = update["content"] as? [String: Any]
        let blockType = (contentObj?["type"] as? String) ?? "text"
        guard blockType == "text" else { return [] }

        let text = (contentObj?["text"] as? String) ?? (update["text"] as? String) ?? ""
        guard !text.isEmpty else { return [] }
        let msgId = (update["messageId"] as? String) ?? (update["message_id"] as? String)
        return translateChunk(delta: text, explicitMessageId: msgId, isThinking: isThinking)
    }

    private mutating func translateChunk(
        delta: String,
        explicitMessageId: String?,
        isThinking: Bool
    ) -> [AgentUiEvent] {
        let currentOpen = isThinking ? openThinkingMessageId : openTextMessageId
        let resolvedId: String
        if let explicitMessageId, !explicitMessageId.isEmpty {
            resolvedId = explicitMessageId
        } else if let currentOpen {
            resolvedId = currentOpen
        } else {
            resolvedId = synthesizeMessageId()
        }

        var events: [AgentUiEvent] = []
        if currentOpen != resolvedId {
            if let previous = currentOpen {
                events.append(isThinking ? .thinkingMessageEnd(messageId: previous) : .textMessageEnd(messageId: previous))
            }
            events.append(isThinking ? .thinkingMessageStart(messageId: resolvedId) : .textMessageStart(messageId: resolvedId))
            if isThinking {
                openThinkingMessageId = resolvedId
            } else {
                openTextMessageId = resolvedId
            }
        }

        events.append(
            isThinking
                ? .thinkingMessageContent(messageId: resolvedId, delta: delta)
                : .textMessageContent(messageId: resolvedId, delta: delta)
        )
        return events
    }

    private mutating func translateAcpToolCall(_ update: [String: Any]) -> [AgentUiEvent] {
        let toolCallId = (update["toolCallId"] as? String) ?? (update["tool_call_id"] as? String) ?? UUID().uuidString
        let title = (update["title"] as? String) ?? (update["name"] as? String) ?? "Tool"
        let kind = AcpToolCallKind.fromWire(update["kind"] as? String)
        let status = AcpToolCallStatus.fromWire(update["status"] as? String)

        var events: [AgentUiEvent] = [
            .toolCallStart(toolCallId: toolCallId, name: title, kind: kind, status: status),
        ]
        if let rawInput = update["rawInput"] ?? update["raw_input"] {
            let summary = Self.summarizeArgs(rawInput)
            if !summary.isEmpty {
                events.append(.toolCallArgs(toolCallId: toolCallId, argsSummary: summary))
            }
        }
        if status.isTerminal {
            events.append(.toolCallEnd(toolCallId: toolCallId, status: status))
        }
        return events
    }

    private mutating func translateAcpToolCallUpdate(_ update: [String: Any]) -> [AgentUiEvent] {
        let toolCallId = (update["toolCallId"] as? String) ?? (update["tool_call_id"] as? String) ?? ""
        guard !toolCallId.isEmpty else { return [] }

        var events: [AgentUiEvent] = []
        if let rawInput = update["rawInput"] ?? update["raw_input"] {
            let summary = Self.summarizeArgs(rawInput)
            if !summary.isEmpty {
                events.append(.toolCallArgs(toolCallId: toolCallId, argsSummary: summary))
            }
        }
        if let statusRaw = update["status"] as? String {
            let status = AcpToolCallStatus.fromWire(statusRaw)
            if status.isTerminal {
                events.append(.toolCallEnd(toolCallId: toolCallId, status: status))
            }
        }
        return events
    }

    private mutating func translateAcpPlan(_ update: [String: Any]) -> [AgentUiEvent] {
        guard let rawEntries = update["entries"] as? [[String: Any]] else { return [] }
        let entries: [AcpPlanEntry] = rawEntries.enumerated().compactMap { idx, dict in
            guard let content = dict["content"] as? String, !content.isEmpty else { return nil }
            let priority = AcpPlanEntryPriority.fromWire(dict["priority"] as? String)
            let status = AcpPlanEntryStatus.fromWire(dict["status"] as? String)
            return AcpPlanEntry(id: "plan-\(idx)", content: content, priority: priority, status: status)
        }
        return [.planUpdated(entries: entries)]
    }

    private mutating func synthesizeMessageId() -> String {
        nextMessageSeq &+= 1
        return "msg-\(nextMessageSeq)"
    }

    private mutating func closeOpenMessages() -> [AgentUiEvent] {
        var events: [AgentUiEvent] = []
        if let thinkingId = openThinkingMessageId {
            openThinkingMessageId = nil
            events.append(.thinkingMessageEnd(messageId: thinkingId))
        }
        if let textId = openTextMessageId {
            openTextMessageId = nil
            events.append(.textMessageEnd(messageId: textId))
        }
        return events
    }
}

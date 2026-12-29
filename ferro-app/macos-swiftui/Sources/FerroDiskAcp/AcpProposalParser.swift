import Foundation

/// Extracts structured, SafetyGuard-filtered cleanup proposals from agent prose
/// without ever letting raw JSON directives leak into user-facing chat text.
public enum AcpProposalParser {
    public static let directivePrefix = "FERRO_PROPOSAL:"

    public struct ExtractionResult: Sendable, Equatable {
        public let cleanedText: String
        public let proposals: [AcpCleanupProposal]

        public init(cleanedText: String, proposals: [AcpCleanupProposal]) {
            self.cleanedText = cleanedText
            self.proposals = proposals
        }
    }

    /// Extract valid `FERRO_PROPOSAL:{...}` directives, strip them from `text`,
    /// and drop any path rejected by `isProtectedPath`.
    public static func extractProposals(
        from text: String,
        allowProposals: Bool,
        isProtectedPath: (String) -> Bool
    ) -> ExtractionResult {
        guard !text.isEmpty else {
            return ExtractionResult(cleanedText: "", proposals: [])
        }

        var visibleLines: [String] = []
        var extracted: [AcpCleanupProposal] = []
        var seenIds = Set<String>()

        for rawLine in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(rawLine)
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix(directivePrefix) {
                if allowProposals {
                    let jsonPart = String(trimmed.dropFirst(directivePrefix.count))
                        .trimmingCharacters(in: .whitespaces)
                    if let proposal = parseProposalJSON(jsonPart, isProtectedPath: isProtectedPath),
                       seenIds.insert(proposal.id).inserted {
                        extracted.append(proposal)
                    }
                }
                continue
            }
            visibleLines.append(line)
        }

        let cleaned = visibleLines
            .joined(separator: "\n")
            .replacingOccurrences(of: "\n\n\n", with: "\n\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        return ExtractionResult(cleanedText: cleaned, proposals: extracted)
    }

    /// System instruction block teaching the agent how to emit structured proposals
    /// exclusively when `Propose` mode is explicitly enabled by the user.
    public static func proposalSystemInstructions(
        allowProposals: Bool,
        candidateSummary: String
    ) -> String {
        guard allowProposals else {
            return "Read-only guard is ON. Answer concisely in 2-4 plain-text sentences. Never emit FERRO_PROPOSAL lines or destructive commands."
        }
        return """
        Approval-gated Propose mode is ON. Answer concisely in 2-4 plain-text sentences.
        When recommending safe cleanup, you may append up to 2 single-line directives matching:
        FERRO_PROPOSAL:{"title":"...","scope":"cleanup|downloads|duplicates","paths":["/abs/path"],"estimated_bytes":1234,"risk":"Recoverable|Safe|Caution","reason":"..."}
        Only use exact paths from the live candidates below:
        \(candidateSummary)
        """
    }

    private static func parseProposalJSON(
        _ jsonText: String,
        isProtectedPath: (String) -> Bool
    ) -> AcpCleanupProposal? {
        guard let data = jsonText.data(using: .utf8),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let title = (dict["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !title.isEmpty,
              let rawPaths = dict["paths"] as? [String],
              !rawPaths.isEmpty else {
            return nil
        }

        let home = NSHomeDirectory()
        var seenPaths = Set<String>()
        let safePaths: [String] = rawPaths.compactMap { raw in
            let expanded = raw.hasPrefix("~/")
                ? home + String(raw.dropFirst(1))
                : raw
            let standardized = URL(fileURLWithPath: expanded).standardizedFileURL.path
            guard standardized.hasPrefix("/"),
                  !isProtectedPath(standardized),
                  seenPaths.insert(standardized).inserted else {
                return nil
            }
            return standardized
        }

        guard !safePaths.isEmpty else { return nil }

        let scope = (dict["scope"] as? String) ?? "cleanup"
        let bytesNum = (dict["estimated_bytes"] as? NSNumber)?.int64Value ?? 0
        let risk = (dict["risk"] as? String) ?? "Recoverable"
        let reason = (dict["reason"] as? String) ?? "Suggested from live storage scan."
        let stableId = "prop_\(abs(title.hashValue ^ safePaths.joined().hashValue))"

        return AcpCleanupProposal(
            id: stableId,
            title: title,
            scope: scope,
            targetPaths: safePaths,
            estimatedBytes: max(0, bytesNum),
            riskLabel: risk,
            reason: reason,
            status: .pending
        )
    }
}

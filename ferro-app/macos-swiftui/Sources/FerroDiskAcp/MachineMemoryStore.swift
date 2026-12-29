import Foundation

// MARK: - On-Device Machine Memory Contracts

public enum PreferenceSentiment: String, Sendable, Codable, Equatable, Hashable {
    case keep
    case preferClean = "prefer_clean"

    public var displayLabel: String {
        switch self {
        case .keep: return "Keep"
        case .preferClean: return "Prefer Clean"
        }
    }
}

public struct MemoryGrowthSample: Sendable, Codable, Equatable, Hashable {
    public let path: String
    public let label: String
    public let bytes: Int64
    public let recordedAt: Date

    public init(path: String, label: String, bytes: Int64, recordedAt: Date) {
        self.path = path
        self.label = label
        self.bytes = max(0, bytes)
        self.recordedAt = recordedAt
    }
}

public struct MemoryGrowthHotspot: Identifiable, Sendable, Codable, Equatable, Hashable {
    public var id: String { path }
    public let path: String
    public let label: String
    public let previousBytes: Int64
    public let latestBytes: Int64
    public let deltaBytes: Int64
    public let daysElapsed: Double
    public let bytesPerDay: Int64

    public init(
        path: String,
        label: String,
        previousBytes: Int64,
        latestBytes: Int64,
        deltaBytes: Int64,
        daysElapsed: Double,
        bytesPerDay: Int64
    ) {
        self.path = path
        self.label = label
        self.previousBytes = previousBytes
        self.latestBytes = latestBytes
        self.deltaBytes = deltaBytes
        self.daysElapsed = daysElapsed
        self.bytesPerDay = bytesPerDay
    }
}

public struct MemoryPreferenceEntry: Identifiable, Sendable, Codable, Equatable, Hashable {
    public let id: String
    public let path: String
    public let label: String
    public let sentiment: PreferenceSentiment
    public let confirmCount: Int
    public let updatedAt: Date

    public init(
        id: String,
        path: String,
        label: String,
        sentiment: PreferenceSentiment,
        confirmCount: Int,
        updatedAt: Date
    ) {
        self.id = id
        self.path = path
        self.label = label
        self.sentiment = sentiment
        self.confirmCount = max(1, confirmCount)
        self.updatedAt = updatedAt
    }
}

public struct LearnedCleanupRule: Identifiable, Sendable, Codable, Equatable, Hashable {
    public let id: String
    public let path: String
    public let label: String
    public let scope: String
    public let confirmCount: Int
    public let graduatedAt: Date

    public init(
        id: String,
        path: String,
        label: String,
        scope: String,
        confirmCount: Int,
        graduatedAt: Date
    ) {
        self.id = id
        self.path = path
        self.label = label
        self.scope = scope
        self.confirmCount = max(2, confirmCount)
        self.graduatedAt = graduatedAt
    }
}

public struct MachineMemorySnapshot: Sendable, Codable, Equatable {
    public static let currentSchemaVersion = 1

    public var schemaVersion: Int
    public var observedScanCount: Int
    public var discoveredDevRoots: [String]
    public var growthSamples: [MemoryGrowthSample]
    public var preferences: [MemoryPreferenceEntry]
    public var learnedRules: [LearnedCleanupRule]
    public var updatedAt: Date

    public init(
        schemaVersion: Int = Self.currentSchemaVersion,
        observedScanCount: Int = 0,
        discoveredDevRoots: [String] = [],
        growthSamples: [MemoryGrowthSample] = [],
        preferences: [MemoryPreferenceEntry] = [],
        learnedRules: [LearnedCleanupRule] = [],
        updatedAt: Date = Date()
    ) {
        self.schemaVersion = schemaVersion
        self.observedScanCount = max(0, observedScanCount)
        self.discoveredDevRoots = discoveredDevRoots
        self.growthSamples = growthSamples
        self.preferences = preferences
        self.learnedRules = learnedRules
        self.updatedAt = updatedAt
    }

    public static let empty = MachineMemorySnapshot()
}

// MARK: - Self-Learning On-Device Machine Memory Store

public actor MachineMemoryStore {
    public static let maxRetentionSeconds: TimeInterval = 90.0 * 86_400.0
    public static let maxSamples: Int = 1_200
    public static let dedupWindowSeconds: TimeInterval = 300.0

    private let persistenceURL: URL
    private let learnedRulesTomlURL: URL
    private var state: MachineMemorySnapshot = .empty
    private var loaded: Bool = false

    public init(
        persistenceURL: URL? = nil,
        learnedRulesTomlURL: URL? = nil
    ) {
        let fm = FileManager.default
        if let persistenceURL {
            self.persistenceURL = persistenceURL
        } else {
            let appSupport = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support", isDirectory: true)
            self.persistenceURL = appSupport
                .appendingPathComponent("FerroDisk", isDirectory: true)
                .appendingPathComponent("machine_memory.json")
        }

        if let learnedRulesTomlURL {
            self.learnedRulesTomlURL = learnedRulesTomlURL
        } else {
            self.learnedRulesTomlURL = URL(fileURLWithPath: NSHomeDirectory())
                .appendingPathComponent(".config/ferrodisk/learned-rules.toml")
        }
    }

    @discardableResult
    public func load() -> MachineMemorySnapshot {
        loaded = true
        guard let data = try? Data(contentsOf: persistenceURL) else {
            state = .empty
            return state
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let decoded = try? decoder.decode(MachineMemorySnapshot.self, from: data) else {
            state = .empty
            return state
        }
        state = decoded
        return state
    }

    public func snapshot() -> MachineMemorySnapshot {
        if !loaded { _ = load() }
        return state
    }

    @discardableResult
    public func recordObservations(
        _ observations: [(path: String, label: String, bytes: Int64)],
        discoveredRoots: [String] = [],
        now: Date = Date()
    ) -> MachineMemorySnapshot {
        if !loaded { _ = load() }

        var roots = Set(state.discoveredDevRoots)
        for root in discoveredRoots {
            let std = Self.standardizePath(root)
            if !std.isEmpty && std.hasPrefix("/") {
                roots.insert(std)
            }
        }
        state.discoveredDevRoots = Array(roots).sorted()

        let validObs = observations.filter { !$0.path.isEmpty && $0.bytes > 0 }
        if !validObs.isEmpty || !discoveredRoots.isEmpty {
            state.observedScanCount += 1
        }

        var samples = state.growthSamples
        for obs in validObs {
            let std = Self.standardizePath(obs.path)
            let label = obs.label.trimmingCharacters(in: .whitespacesAndNewlines)
            let safeLabel = label.isEmpty ? URL(fileURLWithPath: std).lastPathComponent : label
            if let existingIdx = samples.lastIndex(where: { $0.path == std }),
               now.timeIntervalSince(samples[existingIdx].recordedAt) >= 0,
               now.timeIntervalSince(samples[existingIdx].recordedAt) < Self.dedupWindowSeconds {
                samples[existingIdx] = MemoryGrowthSample(
                    path: std,
                    label: safeLabel,
                    bytes: obs.bytes,
                    recordedAt: now
                )
            } else {
                samples.append(MemoryGrowthSample(
                    path: std,
                    label: safeLabel,
                    bytes: obs.bytes,
                    recordedAt: now
                ))
            }
        }

        // Enforce 90-day retention & 1,200 sample cap
        let cutoff = now.addingTimeInterval(-Self.maxRetentionSeconds)
        samples = samples
            .filter { $0.recordedAt >= cutoff }
            .sorted { $0.recordedAt < $1.recordedAt }
        if samples.count > Self.maxSamples {
            samples = Array(samples.suffix(Self.maxSamples))
        }

        state.growthSamples = samples
        state.updatedAt = now
        persistState()
        return state
    }

    @discardableResult
    public func recordDecision(
        path: String,
        label: String,
        scope: String = "cleanup",
        approved: Bool,
        isProtected: Bool = false,
        now: Date = Date()
    ) -> MachineMemorySnapshot {
        if !loaded { _ = load() }
        let std = Self.standardizePath(path)
        guard std.hasPrefix("/"), std != "/" else { return state }
        let prefId = Self.stableId(prefix: "pref", key: std)
        let sentiment: PreferenceSentiment = approved ? .preferClean : .keep
        let cleanLabel = label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? URL(fileURLWithPath: std).lastPathComponent
            : label.trimmingCharacters(in: .whitespacesAndNewlines)

        var newCount = 1
        if let idx = state.preferences.firstIndex(where: { $0.path == std }) {
            let existing = state.preferences[idx]
            newCount = (existing.sentiment == sentiment) ? existing.confirmCount + 1 : 1
            state.preferences[idx] = MemoryPreferenceEntry(
                id: existing.id,
                path: std,
                label: cleanLabel,
                sentiment: sentiment,
                confirmCount: newCount,
                updatedAt: now
            )
        } else {
            state.preferences.append(MemoryPreferenceEntry(
                id: prefId,
                path: std,
                label: cleanLabel,
                sentiment: sentiment,
                confirmCount: 1,
                updatedAt: now
            ))
        }

        // Sort preferences most recently updated first.
        state.preferences.sort { $0.updatedAt > $1.updatedAt }

        // If user flips to Keep, remove any graduated rule for that path.
        if !approved {
            let removedRule = state.learnedRules.contains { $0.path == std }
            state.learnedRules.removeAll { $0.path == std }
            if removedRule {
                writeLearnedRulesToml()
            }
        } else if !isProtected && newCount >= 2 {
            let ruleId = Self.stableId(prefix: "rule", key: std)
            let updatedRule = LearnedCleanupRule(
                id: ruleId,
                path: std,
                label: cleanLabel,
                scope: scope,
                confirmCount: newCount,
                graduatedAt: now
            )
            if let rIdx = state.learnedRules.firstIndex(where: { $0.path == std }) {
                state.learnedRules[rIdx] = updatedRule
            } else {
                state.learnedRules.append(updatedRule)
            }
            state.learnedRules.sort { $0.graduatedAt > $1.graduatedAt }
            writeLearnedRulesToml()
        }

        state.updatedAt = now
        persistState()
        return state
    }

    public func isSuppressedPath(_ path: String) -> Bool {
        if !loaded { _ = load() }
        let std = Self.standardizePath(path)
        for entry in state.preferences where entry.sentiment == .keep {
            if std == entry.path || std.hasPrefix(entry.path + "/") {
                return true
            }
        }
        return false
    }

    public func computeGrowthHotspots(minDeltaBytes: Int64 = 100_000_000) -> [MemoryGrowthHotspot] {
        if !loaded { _ = load() }
        let grouped = Dictionary(grouping: state.growthSamples, by: \.path)
        var hotspots: [MemoryGrowthHotspot] = []
        for (path, samples) in grouped {
            guard samples.count >= 2 else { continue }
            let ordered = samples.sorted { $0.recordedAt < $1.recordedAt }
            guard let earliest = ordered.first, let latest = ordered.last else { continue }
            let delta = latest.bytes - earliest.bytes
            guard delta >= minDeltaBytes else { continue }
            let elapsedSeconds = max(0, latest.recordedAt.timeIntervalSince(earliest.recordedAt))
            let days = max(0.01, elapsedSeconds / 86_400.0)
            let velocity = Int64((Double(delta) / days).rounded())
            hotspots.append(MemoryGrowthHotspot(
                path: path,
                label: latest.label,
                previousBytes: earliest.bytes,
                latestBytes: latest.bytes,
                deltaBytes: delta,
                daysElapsed: days,
                bytesPerDay: max(0, velocity)
            ))
        }
        return hotspots.sorted {
            if $0.deltaBytes != $1.deltaBytes { return $0.deltaBytes > $1.deltaBytes }
            return $0.path < $1.path
        }
    }

    @discardableResult
    public func deletePreference(id: String) -> MachineMemorySnapshot {
        if !loaded { _ = load() }
        state.preferences.removeAll { $0.id == id }
        state.updatedAt = Date()
        persistState()
        return state
    }

    @discardableResult
    public func deleteLearnedRule(id: String) -> MachineMemorySnapshot {
        if !loaded { _ = load() }
        state.learnedRules.removeAll { $0.id == id }
        state.updatedAt = Date()
        persistState()
        writeLearnedRulesToml()
        return state
    }

    @discardableResult
    public func resetAll() -> MachineMemorySnapshot {
        loaded = true
        state = .empty
        try? FileManager.default.removeItem(at: persistenceURL)
        try? FileManager.default.removeItem(at: learnedRulesTomlURL)
        return state
    }

    public func renderDossierSummary() -> String {
        if !loaded { _ = load() }
        var parts: [String] = []
        if state.observedScanCount > 0 {
            parts.append("\(state.observedScanCount) observed scans")
        }
        if !state.discoveredDevRoots.isEmpty {
            parts.append("\(state.discoveredDevRoots.count) discovered dev roots")
        }
        let hotspots = computeGrowthHotspots(minDeltaBytes: 100_000_000).prefix(3)
        if !hotspots.isEmpty {
            let list = hotspots.map { "\($0.label) (+\(FerroSystemDossier.formatBytes($0.deltaBytes)))" }.joined(separator: ", ")
            parts.append("Fast-growing: \(list)")
        }
        let keeps = state.preferences.filter { $0.sentiment == .keep }.prefix(4)
        if !keeps.isEmpty {
            let list = keeps.map(\.label).joined(separator: ", ")
            parts.append("User prefers keeping (suppress proposals): \(list)")
        }
        let rules = state.learnedRules.prefix(4)
        if !rules.isEmpty {
            let list = rules.map(\.label).joined(separator: ", ")
            parts.append("Previously approved cleanup targets: \(list)")
        }
        return parts.joined(separator: ". ")
    }

    // MARK: - Persistence Helpers

    private func persistState() {
        let dir = persistenceURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(state) else { return }
        try? data.write(to: persistenceURL, options: .atomic)
    }

    private func writeLearnedRulesToml() {
        let fm = FileManager.default
        if state.learnedRules.isEmpty {
            try? fm.removeItem(at: learnedRulesTomlURL)
            return
        }
        let dir = learnedRulesTomlURL.deletingLastPathComponent()
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)

        var lines: [String] = [
            "# Auto-generated by FerroDisk MachineMemoryStore — edit via Settings -> Memory",
            "schema_version = 1",
            "",
        ]
        for rule in state.learnedRules {
            lines.append("[[rules]]")
            lines.append("id = \"\(Self.escapeToml(rule.id))\"")
            lines.append("label = \"\(Self.escapeToml(rule.label))\"")
            lines.append("path = \"\(Self.escapeToml(rule.path))\"")
            lines.append("scope = \"\(Self.escapeToml(rule.scope))\"")
            lines.append("confirm_count = \(rule.confirmCount)")
            lines.append("risk = \"Recoverable\"")
            lines.append("")
        }
        let content = lines.joined(separator: "\n")
        try? content.data(using: .utf8)?.write(to: learnedRulesTomlURL, options: .atomic)
    }

    private static func standardizePath(_ raw: String) -> String {
        URL(fileURLWithPath: raw).standardizedFileURL.path
    }

    private static func escapeToml(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: " ")
    }

    private static func stableId(prefix: String, key: String) -> String {
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in key.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1_099_511_628_211
        }
        return "\(prefix)_\(String(hash, radix: 16))"
    }
}

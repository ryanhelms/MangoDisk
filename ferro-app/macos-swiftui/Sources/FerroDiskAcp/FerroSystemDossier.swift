import Foundation

// MARK: - Cross-Tab System Dossier Snapshot (Omniscient Detective Context)

public struct DossierVolumeInfo: Sendable, Codable, Equatable {
    public let name: String
    public let totalBytes: Int64
    public let freeBytes: Int64
    public let usedBytes: Int64

    public init(name: String, totalBytes: Int64, freeBytes: Int64) {
        self.name = name
        self.totalBytes = max(0, totalBytes)
        self.freeBytes = max(0, freeBytes)
        self.usedBytes = max(0, totalBytes - freeBytes)
    }

    public var usedPercent: Double {
        guard totalBytes > 0 else { return 0 }
        return (Double(usedBytes) / Double(totalBytes)) * 100.0
    }
}

public struct DossierStratumItem: Sendable, Codable, Equatable {
    public let id: String
    public let title: String
    public let selectedBytes: Int64
    public let enabled: Bool

    public init(id: String, title: String, selectedBytes: Int64, enabled: Bool) {
        self.id = id
        self.title = title
        self.selectedBytes = max(0, selectedBytes)
        self.enabled = enabled
    }
}

public struct DossierFolderSlice: Sendable, Codable, Equatable {
    public let name: String
    public let path: String
    public let bytes: Int64

    public init(name: String, path: String, bytes: Int64) {
        self.name = name
        self.path = path
        self.bytes = max(0, bytes)
    }
}

public struct DossierLargeFile: Sendable, Codable, Equatable {
    public let name: String
    public let path: String
    public let bytes: Int64

    public init(name: String, path: String, bytes: Int64) {
        self.name = name
        self.path = path
        self.bytes = max(0, bytes)
    }
}

public struct DossierDuplicateSummary: Sendable, Codable, Equatable {
    public let clusterCount: Int
    public let wastedBytes: Int64
    public let topClusterName: String?

    public init(clusterCount: Int, wastedBytes: Int64, topClusterName: String? = nil) {
        self.clusterCount = max(0, clusterCount)
        self.wastedBytes = max(0, wastedBytes)
        self.topClusterName = topClusterName
    }
}

public struct DossierProcessInfo: Sendable, Codable, Equatable {
    public let pid: Int
    public let name: String
    public let cpuPercent: Double
    public let memMB: Double

    public init(pid: Int, name: String, cpuPercent: Double, memMB: Double) {
        self.pid = pid
        self.name = name
        self.cpuPercent = cpuPercent
        self.memMB = memMB
    }
}

public struct DossierAppInfo: Sendable, Codable, Equatable {
    public let indexedCount: Int
    public let unused90DayCount: Int
    public let topApps: [String]

    public init(indexedCount: Int, unused90DayCount: Int, topApps: [String] = []) {
        self.indexedCount = max(0, indexedCount)
        self.unused90DayCount = max(0, unused90DayCount)
        self.topApps = topApps
    }
}

public struct DossierStartupInfo: Sendable, Codable, Equatable {
    public let totalCount: Int
    public let enabledCount: Int
    public let notableLabels: [String]

    public init(totalCount: Int, enabledCount: Int, notableLabels: [String] = []) {
        self.totalCount = max(0, totalCount)
        self.enabledCount = max(0, enabledCount)
        self.notableLabels = notableLabels
    }
}

public struct DossierHealthInfo: Sendable, Codable, Equatable {
    public let score: Int?
    public let localSnapshotCount: Int
    public let ssdSmartSummary: String

    public init(score: Int?, localSnapshotCount: Int, ssdSmartSummary: String) {
        self.score = score
        self.localSnapshotCount = max(0, localSnapshotCount)
        self.ssdSmartSummary = ssdSmartSummary
    }
}

public struct DossierDevFinding: Sendable, Codable, Equatable {
    public let label: String
    public let path: String
    public let category: String
    public let safety: String
    public let allocatedBytes: Int64
    public let staleDays: Int
    public let canProposeCleanup: Bool
    public let reason: String

    public init(
        label: String,
        path: String,
        category: String,
        safety: String,
        allocatedBytes: Int64,
        staleDays: Int,
        canProposeCleanup: Bool,
        reason: String
    ) {
        self.label = label
        self.path = path
        self.category = category
        self.safety = safety
        self.allocatedBytes = max(0, allocatedBytes)
        self.staleDays = max(0, staleDays)
        self.canProposeCleanup = canProposeCleanup
        self.reason = reason
    }
}

public struct DossierTelemetryInfo: Sendable, Codable, Equatable {
    public let cpuPercent: Double
    public let memUsedGB: Double
    public let memTotalGB: Double
    public let swapUsedMB: Double
    public let diskIoMBs: Double
    public let topProcesses: [DossierProcessInfo]

    public init(
        cpuPercent: Double,
        memUsedGB: Double,
        memTotalGB: Double,
        swapUsedMB: Double,
        diskIoMBs: Double,
        topProcesses: [DossierProcessInfo]
    ) {
        self.cpuPercent = cpuPercent
        self.memUsedGB = memUsedGB
        self.memTotalGB = memTotalGB
        self.swapUsedMB = swapUsedMB
        self.diskIoMBs = diskIoMBs
        self.topProcesses = topProcesses
    }
}

public struct FerroSystemDossier: Sendable, Codable, Equatable {
    public let generatedAt: Date
    public let volume: DossierVolumeInfo
    public let strata: [DossierStratumItem]
    public let sunburstRoot: String
    public let topFolders: [DossierFolderSlice]
    public let largeFiles: [DossierLargeFile]
    public let duplicates: DossierDuplicateSummary
    public let telemetry: DossierTelemetryInfo
    public let apps: DossierAppInfo
    public let startup: DossierStartupInfo
    public let health: DossierHealthInfo
    public let devFindings: [DossierDevFinding]
    public let recentHistorySummary: String
    public let learnedContextSummary: String

    public init(
        generatedAt: Date = Date(),
        volume: DossierVolumeInfo,
        strata: [DossierStratumItem] = [],
        sunburstRoot: String = "/",
        topFolders: [DossierFolderSlice] = [],
        largeFiles: [DossierLargeFile] = [],
        duplicates: DossierDuplicateSummary = DossierDuplicateSummary(clusterCount: 0, wastedBytes: 0),
        telemetry: DossierTelemetryInfo,
        apps: DossierAppInfo = DossierAppInfo(indexedCount: 0, unused90DayCount: 0),
        startup: DossierStartupInfo = DossierStartupInfo(totalCount: 0, enabledCount: 0),
        health: DossierHealthInfo = DossierHealthInfo(score: nil, localSnapshotCount: 0, ssdSmartSummary: ""),
        devFindings: [DossierDevFinding] = [],
        recentHistorySummary: String = "",
        learnedContextSummary: String = ""
    ) {
        self.generatedAt = generatedAt
        self.volume = volume
        self.strata = strata
        self.sunburstRoot = sunburstRoot
        self.topFolders = topFolders
        self.largeFiles = largeFiles
        self.duplicates = duplicates
        self.telemetry = telemetry
        self.apps = apps
        self.startup = startup
        self.health = health
        self.devFindings = devFindings
        self.recentHistorySummary = recentHistorySummary
        self.learnedContextSummary = learnedContextSummary
    }

    public var knownCachesBytes: Int64 {
        strata.filter(\.enabled).reduce(0) { $0 + $1.selectedBytes }
    }

    public var reclaimableDevBytes: Int64 {
        devFindings.filter(\.canProposeCleanup).reduce(0) { $0 + $1.allocatedBytes }
    }

    /// Space consumed on the volume that is NOT explained by currently selected cleanup caches.
    public var unaccountedBytes: Int64 {
        max(0, volume.usedBytes - knownCachesBytes)
    }

    public func renderDetectivePrompt(allowProposals: Bool, candidateSummary: String) -> String {
        var lines: [String] = []
        lines.append("You are FERRO Detective, a sharp, evidence-driven macOS disk & system investigator.")
        lines.append("Always cite exact sizes, paths, rebuildability, and staleness from the live dossier below.")
        lines.append("Always explain the gap between total used space and known reclaimable caches (unaccounted space).")
        lines.append("SAFETY RULE: Never recommend deleting dirty or unmerged Git worktrees or tracked source code.")
        lines.append("")

        lines.append("=== LIVE SYSTEM DOSSIER ===")
        lines.append(
            String(
                format: "Volume %@: %@ used of %@ (%.1f%% used), %@ free. Selected cleanup caches: %@. Unaccounted used space: %@.",
                volume.name,
                Self.formatBytes(volume.usedBytes),
                Self.formatBytes(volume.totalBytes),
                volume.usedPercent,
                Self.formatBytes(volume.freeBytes),
                Self.formatBytes(knownCachesBytes),
                Self.formatBytes(unaccountedBytes)
            )
        )

        if !strata.isEmpty {
            let parts = strata.map { "\($0.title): \(Self.formatBytes($0.selectedBytes))\($0.enabled ? "" : " (off)")" }
            lines.append("Cleanup Strata: \(parts.joined(separator: "; ")).")
        }

        if !topFolders.isEmpty {
            let parts = topFolders.prefix(6).map { "\($0.name) (\(Self.formatBytes($0.bytes)))" }
            lines.append("Disk Sunburst (\(sunburstRoot)): \(parts.joined(separator: ", ")).")
        }

        if !largeFiles.isEmpty {
            let parts = largeFiles.prefix(5).map { "\($0.name) (\(Self.formatBytes($0.bytes)))" }
            lines.append("Top Large Files: \(parts.joined(separator: ", ")).")
        }

        if duplicates.clusterCount > 0 {
            let topNote = duplicates.topClusterName.map { ", largest: \($0)" } ?? ""
            lines.append("Duplicates: \(duplicates.clusterCount) clusters wasting \(Self.formatBytes(duplicates.wastedBytes))\(topNote).")
        } else {
            lines.append("Duplicates: not scanned yet.")
        }

        let procParts = telemetry.topProcesses.prefix(5).map {
            String(format: "%@ (PID %d, %.1f%% CPU, %.0f MB)", $0.name, $0.pid, $0.cpuPercent, $0.memMB)
        }
        lines.append(
            String(
                format: "Telemetry: CPU %.1f%%, RAM %.1f/%.0f GB, Swap %.0f MB, Disk I/O %.1f MB/s. Top processes: %@.",
                telemetry.cpuPercent,
                telemetry.memUsedGB,
                telemetry.memTotalGB,
                telemetry.swapUsedMB,
                telemetry.diskIoMBs,
                procParts.isEmpty ? "idle" : procParts.joined(separator: ", ")
            )
        )

        let topAppsNote = apps.topApps.isEmpty ? "" : " Largest: \(apps.topApps.prefix(4).joined(separator: ", "))."
        lines.append("Apps: \(apps.indexedCount) indexed (\(apps.unused90DayCount) unused 90d+).\(topAppsNote)")

        let startupNote = startup.notableLabels.isEmpty ? "" : " Notable: \(startup.notableLabels.prefix(4).joined(separator: ", "))."
        lines.append("Startup: \(startup.enabledCount)/\(startup.totalCount) active items.\(startupNote)")

        let healthText = health.score.map { "\($0)/100" } ?? "checking"
        let ssdText = health.ssdSmartSummary.isEmpty ? "" : "; Storage: \(health.ssdSmartSummary)"
        lines.append("Health: \(healthText), \(health.localSnapshotCount) local APFS snapshots\(ssdText).")

        if !devFindings.isEmpty {
            let reclaimable = devFindings.filter(\.canProposeCleanup)
            let protected = devFindings.filter { !$0.canProposeCleanup }
            lines.append("Dev Footprint Detective: \(devFindings.count) findings (\(Self.formatBytes(reclaimableDevBytes)) reclaimable, \(protected.count) protected).")
            if !reclaimable.isEmpty {
                lines.append("Reclaimable Dev Areas:")
                for f in reclaimable.prefix(8) {
                    lines.append("- [\(f.category)|\(f.safety)] \(f.label): \(Self.formatBytes(f.allocatedBytes)), stale \(f.staleDays)d, path=\(f.path) — \(f.reason)")
                }
            }
            if !protected.isEmpty {
                lines.append("Protected Dev Areas (DO NOT propose deleting):")
                for f in protected.prefix(5) {
                    lines.append("- [PROTECTED|\(f.category)] \(f.label): \(Self.formatBytes(f.allocatedBytes)), path=\(f.path) — \(f.reason)")
                }
            }
        } else {
            lines.append("Dev Footprint Detective: scan in progress or no large dev footprints found.")
        }

        if !recentHistorySummary.isEmpty {
            lines.append("Recent Cleanup Activity: \(recentHistorySummary)")
        }

        if !learnedContextSummary.isEmpty {
            lines.append("On-Device Machine Memory: \(learnedContextSummary)")
        }

        lines.append("")
        lines.append(AcpProposalParser.proposalSystemInstructions(allowProposals: allowProposals, candidateSummary: candidateSummary))
        return lines.joined(separator: "\n")
    }

    public static func formatBytes(_ bytes: Int64) -> String {
        guard bytes > 0 else { return "0 B" }
        let units = ["B", "KB", "MB", "GB", "TB"]
        let base = 1000.0
        let raw = Double(bytes)
        let index = min(Int(floor(log(raw) / log(base))), units.count - 1)
        let value = raw / pow(base, Double(index))
        let digits = (value >= 100.0 || index == 0) ? 0 : (value >= 10.0 ? 1 : 2)
        return String(format: "%.\(digits)f %@", value, units[index])
    }
}

import Foundation
import XCTest
@testable import FerroDiskAcp

final class FerroSystemDossierTests: XCTestCase {
    func testUnaccountedBytesAndDetectivePromptDirectives() {
        let dossier = FerroSystemDossier(
            volume: DossierVolumeInfo(
                name: "Macintosh HD",
                totalBytes: 1_000_000_000_000,
                freeBytes: 100_000_000_000
            ),
            strata: [
                DossierStratumItem(id: "dev_caches", title: "Developer Caches", selectedBytes: 50_000_000_000, enabled: true),
                DossierStratumItem(id: "logs", title: "Logs", selectedBytes: 5_000_000_000, enabled: false),
            ],
            sunburstRoot: "/Users/example",
            topFolders: [
                DossierFolderSlice(name: "Library", path: "/Users/example/Library", bytes: 420_000_000_000),
            ],
            largeFiles: [
                DossierLargeFile(name: "disk.raw", path: "/Users/example/disk.raw", bytes: 80_000_000_000),
            ],
            duplicates: DossierDuplicateSummary(clusterCount: 12, wastedBytes: 4_000_000_000, topClusterName: "archive.zip"),
            telemetry: DossierTelemetryInfo(
                cpuPercent: 18.4,
                memUsedGB: 24.0,
                memTotalGB: 64.0,
                swapUsedMB: 512,
                diskIoMBs: 12.5,
                topProcesses: [
                    DossierProcessInfo(pid: 123, name: "swift-frontend", cpuPercent: 11.2, memMB: 1400),
                ]
            ),
            apps: DossierAppInfo(indexedCount: 45, unused90DayCount: 7, topApps: ["Xcode (34 GB)"]),
            startup: DossierStartupInfo(totalCount: 18, enabledCount: 9, notableLabels: ["Docker"]),
            health: DossierHealthInfo(score: 91, localSnapshotCount: 3, ssdSmartSummary: "Verified"),
            devFindings: [
                DossierDevFinding(
                    label: "demo/target",
                    path: "/Users/example/Projects/demo/target",
                    category: "Build Artifact",
                    safety: "Safe",
                    allocatedBytes: 18_000_000_000,
                    staleDays: 42,
                    canProposeCleanup: true,
                    reason: "Rebuildable Rust build output."
                ),
                DossierDevFinding(
                    label: "demo/dirty-wt",
                    path: "/Users/example/.worktrees/demo/dirty-wt",
                    category: "Git Worktree",
                    safety: "Protected",
                    allocatedBytes: 6_000_000_000,
                    staleDays: 1,
                    canProposeCleanup: false,
                    reason: "Has uncommitted changes."
                ),
            ],
            recentHistorySummary: "Caches (12 GB)",
            learnedContextSummary: "User prefers keeping Ollama weights."
        )

        XCTAssertEqual(dossier.knownCachesBytes, 50_000_000_000)
        XCTAssertEqual(dossier.unaccountedBytes, 850_000_000_000)
        XCTAssertEqual(dossier.reclaimableDevBytes, 18_000_000_000)

        let prompt = dossier.renderDetectivePrompt(allowProposals: true, candidateSummary: "- demo/target | /Users/example/Projects/demo/target | 18000000000 bytes | Safe")
        XCTAssertTrue(prompt.contains("FERRO Detective"))
        XCTAssertTrue(prompt.contains("Unaccounted used space: 850 GB"))
        XCTAssertTrue(prompt.contains("45 indexed (7 unused 90d+)"))
        XCTAssertTrue(prompt.contains("91/100"))
        XCTAssertTrue(prompt.contains("9/18 active items"))
        XCTAssertTrue(prompt.contains("Reclaimable Dev Areas:"))
        XCTAssertTrue(prompt.contains("Protected Dev Areas (DO NOT propose deleting):"))
        XCTAssertTrue(prompt.contains("demo/dirty-wt"))
        XCTAssertTrue(prompt.contains("User prefers keeping Ollama weights."))
        XCTAssertTrue(prompt.contains("FERRO_PROPOSAL:"))

        let readOnlyPrompt = dossier.renderDetectivePrompt(allowProposals: false, candidateSummary: "")
        XCTAssertTrue(readOnlyPrompt.contains("Read-only guard is ON"))
    }
}

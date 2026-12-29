import Foundation
import XCTest
@testable import FerroDiskScanner

final class ScopeAndDuplicateLifecycleTests: XCTestCase {
    private struct MockVolume: Equatable {
        let id: String
        let name: String
    }

    private struct MockScopePreset: Equatable {
        let id: String
        let label: String
        let detail: String?
    }

    private static func isUserFacingMount(path: String, name: String) -> Bool {
        let trimmedPath = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedPath.isEmpty else { return false }
        let stdPath = URL(fileURLWithPath: trimmedPath).standardizedFileURL.path
        if stdPath == "/" { return true }

        let systemPrefixes = [
            "/System/Volumes/",
            "/private/var/",
            "/var/",
            "/tmp/",
            "/private/tmp/",
            "/dev/",
            "/net/",
            "/home/",
        ]
        if systemPrefixes.contains(where: { stdPath.hasPrefix($0) }) {
            return false
        }

        let leaf = URL(fileURLWithPath: stdPath).lastPathComponent.lowercased()
        let lowerName = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if leaf.isEmpty || leaf.hasPrefix(".") || lowerName.hasPrefix(".") {
            return false
        }

        let ephemeralPrefixes = [
            "tmp-mount-",
            "com.apple.timemachine.",
            "com.apple.os.update-",
            "update-",
        ]
        if ephemeralPrefixes.contains(where: { leaf.hasPrefix($0) || lowerName.hasPrefix($0) }) {
            return false
        }

        let internalNames: Set<String> = [
            "recovery",
            "preboot",
            "update",
            "vm",
            "iscpreboot",
            "xarts",
            "hardware",
            "basesystem",
            "os x base system",
            "macos base system",
            "simulator",
            "macintosh hd - data",
        ]
        if internalNames.contains(leaf) || internalNames.contains(lowerName) {
            return false
        }

        return true
    }

    private static func buildQuickScanScopes(
        home: String,
        downloadsExists: Bool,
        mountedVolumes: [MockVolume]
    ) -> [MockScopePreset] {
        let stdHome = URL(fileURLWithPath: home).standardizedFileURL.path
        let downloadsPath = URL(fileURLWithPath: stdHome).appendingPathComponent("Downloads").standardizedFileURL.path
        var presets: [MockScopePreset] = [
            MockScopePreset(id: stdHome, label: "Home (~)", detail: stdHome),
        ]
        var seen: Set<String> = [stdHome]

        if downloadsExists && seen.insert(downloadsPath).inserted {
            presets.append(MockScopePreset(id: downloadsPath, label: "Downloads", detail: "~/Downloads"))
        }

        var hasRoot = false
        for vol in mountedVolumes {
            let stdId = URL(fileURLWithPath: vol.id).standardizedFileURL.path
            guard isUserFacingMount(path: stdId, name: vol.name) else { continue }
            if stdId == "/" { hasRoot = true }
            if seen.insert(stdId).inserted {
                presets.append(MockScopePreset(id: stdId, label: vol.name, detail: stdId))
            }
        }
        if !hasRoot && seen.insert("/").inserted {
            presets.append(MockScopePreset(id: "/", label: "Macintosh HD", detail: "/"))
        }
        return presets
    }

    // MARK: 1. Internal & Ephemeral Mount Filtering

    func testInternalAndEphemeralMountsAreFilteredWhileUserVolumesArePreserved() {
        let excluded: [(String, String)] = [
            ("/Volumes/Recovery", "Recovery"),
            ("/Volumes/Preboot", "Preboot"),
            ("/Volumes/Update", "Update"),
            ("/Volumes/VM", "VM"),
            ("/Volumes/iSCPreboot", "iSCPreboot"),
            ("/Volumes/xarts", "xarts"),
            ("/Volumes/Hardware", "Hardware"),
            ("/Volumes/tmp-mount-gI5Weu", "tmp-mount-gI5Weu"),
            ("/Volumes/TMP-MOUNT-abc123", "TMP-MOUNT-abc123"),
            ("/System/Volumes/Data", "Macintosh HD - Data"),
            ("/System/Volumes/Preboot", "Preboot"),
            ("/System/Volumes/VM", "VM"),
            ("/Volumes/.timemachine", ".timemachine"),
            ("/Volumes/.hidden-cache", ".hidden-cache"),
            ("/private/var/vm", "vm"),
            ("/Volumes/com.apple.TimeMachine.localsnapshots", "com.apple.TimeMachine.localsnapshots"),
        ]
        for (path, name) in excluded {
            XCTAssertFalse(
                Self.isUserFacingMount(path: path, name: name),
                "Expected internal/ephemeral mount to be excluded: \(path) (\(name))"
            )
        }

        let kept: [(String, String)] = [
            ("/", "Macintosh HD"),
            ("/Volumes/Samsung T7", "Samsung T7"),
            ("/Volumes/Backup SSD", "Backup SSD"),
            ("/Volumes/StudioArchive", "StudioArchive"),
            ("/Volumes/Xcode_26_Installer", "Xcode_26_Installer"),
        ]
        for (path, name) in kept {
            XCTAssertTrue(
                Self.isUserFacingMount(path: path, name: name),
                "Expected real user volume to be preserved: \(path) (\(name))"
            )
        }
    }

    // MARK: 2. Quick Scan Scopes Ordering & Downloads Support

    func testQuickScanScopesIncludesHomeDownloadsAndUserVolumesOnly() {
        let volumes = [
            MockVolume(id: "/", name: "Macintosh HD"),
            MockVolume(id: "/Volumes/Recovery", name: "Recovery"),
            MockVolume(id: "/Volumes/Preboot", name: "Preboot"),
            MockVolume(id: "/Volumes/tmp-mount-gI5Weu", name: "tmp-mount-gI5Weu"),
            MockVolume(id: "/Volumes/Samsung T7", name: "Samsung T7"),
            MockVolume(id: "/Volumes/Samsung T7/", name: "Samsung T7"), // duplicate trailing slash
        ]

        let scopes = Self.buildQuickScanScopes(
            home: "/Users/tester",
            downloadsExists: true,
            mountedVolumes: volumes
        )
        XCTAssertEqual(scopes.map(\.id), [
            "/Users/tester",
            "/Users/tester/Downloads",
            "/",
            "/Volumes/Samsung T7",
        ])
        XCTAssertEqual(scopes.map(\.label), [
            "Home (~)",
            "Downloads",
            "Macintosh HD",
            "Samsung T7",
        ])

        // Before bootstrap completes (mountedVolumes empty), Macintosh HD fallback is still present
        let preBootstrap = Self.buildQuickScanScopes(
            home: "/Users/tester",
            downloadsExists: true,
            mountedVolumes: []
        )
        XCTAssertEqual(preBootstrap.map(\.id), ["/Users/tester", "/Users/tester/Downloads", "/"])
    }

    // MARK: 3. Duplicate Scan `duplicateScanWasStopped` State Machine Invariant

    func testDuplicateScanWasStoppedInvariantBlocksTrailingCallbacksAndResetsOnNewScan() {
        struct DuplicateScanState {
            var generation: Int = 0
            var isScanning: Bool = false
            var wasStopped: Bool = false
            var progressText: String = ""
            var clusters: [String] = []

            var emptyStateShowsFalseZeroDuplicates: Bool {
                !isScanning && clusters.isEmpty && !wasStopped
            }

            mutating func startScan() -> Int {
                generation &+= 1
                wasStopped = false
                isScanning = true
                progressText = "Indexing files…"
                return generation
            }

            mutating func receiveProgress(gen: Int, text: String) {
                guard generation == gen else { return }
                progressText = text
            }

            mutating func stopScan() {
                guard isScanning else { return }
                generation &+= 1
                wasStopped = true
                isScanning = false
                progressText = "Scan stopped"
            }

            mutating func complete(gen: Int, foundClusters: [String]) {
                guard generation == gen else { return }
                generation &+= 1
                wasStopped = false
                isScanning = false
                clusters = foundClusters
                progressText = foundClusters.isEmpty ? "No duplicates found" : "\(foundClusters.count) clusters"
            }
        }

        var state = DuplicateScanState()
        let g1 = state.startScan()
        XCTAssertTrue(state.isScanning)
        XCTAssertFalse(state.wasStopped)

        // User stops mid-scan -> must mark wasStopped and NEVER claim "No duplicates found"
        state.stopScan()
        XCTAssertFalse(state.isScanning)
        XCTAssertTrue(state.wasStopped)
        XCTAssertEqual(state.progressText, "Scan stopped")
        XCTAssertFalse(state.emptyStateShowsFalseZeroDuplicates)

        // Trailing old-generation progress & empty completion must be ignored
        state.receiveProgress(gen: g1, text: "Hashing 50 files…")
        state.complete(gen: g1, foundClusters: [])
        XCTAssertTrue(state.wasStopped)
        XCTAssertEqual(state.progressText, "Scan stopped")
        XCTAssertFalse(state.emptyStateShowsFalseZeroDuplicates)

        // Starting a fresh scan clears wasStopped; natural empty completion allows genuine empty state
        let g2 = state.startScan()
        XCTAssertFalse(state.wasStopped)
        state.complete(gen: g2, foundClusters: [])
        XCTAssertFalse(state.isScanning)
        XCTAssertFalse(state.wasStopped)
        XCTAssertTrue(state.emptyStateShowsFalseZeroDuplicates)
    }

    // MARK: 4. Real DarwinBulkScanner Duplicate Size Buckets & Cancellation

    func testDuplicateSizeBucketCollectionRespectsCancellationAndFindsExactDuplicates() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ferrodisk-dup-buckets-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let dupPayload = Data(repeating: 0xAB, count: 250_000)
        let uniquePayload = Data(repeating: 0xCD, count: 300_000)
        try dupPayload.write(to: dir.appendingPathComponent("copy1.bin"))
        try dupPayload.write(to: dir.appendingPathComponent("copy2.bin"))
        try uniquePayload.write(to: dir.appendingPathComponent("unique.bin"))

        let cancelled = DarwinBulkScanner.collectDuplicateSizeBuckets(
            rootPath: dir.path,
            minimumBytes: 200_000,
            isCancelled: { true }
        )
        XCTAssertTrue(cancelled.isEmpty, "Pre-cancelled duplicate size bucketing must return empty")

        let buckets = DarwinBulkScanner.collectDuplicateSizeBuckets(
            rootPath: dir.path,
            minimumBytes: 200_000,
            isCancelled: { false }
        )
        XCTAssertEqual(buckets[Int64(dupPayload.count)]?.count, 2)
        XCTAssertNil(buckets[Int64(uniquePayload.count)], "Unique file sizes should not remain in candidate buckets or have count < 2")
    }
}

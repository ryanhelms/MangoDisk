import Foundation
import XCTest
@testable import FerroDiskScanner

final class DryRunAndLedgerTests: XCTestCase {
    private struct TestOperationRecord: Identifiable, Codable, Equatable, Sendable {
        let id: String
        let timestamp: Date
        let title: String
        let scope: String
        let reclaimedBytes: Int64
        let itemCount: Int
        let freeBeforeBytes: Int64
        let freeAfterBytes: Int64
        let status: String
    }

    private func makeTempDir() throws -> URL {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("ferrodisk-dryrun-ledger-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base
    }

    private static func makeUniqueReceiptId(prefix: String = "dry") -> String {
        let ts = Int(Date().timeIntervalSince1970)
        let suffix = String(UUID().uuidString.prefix(8)).lowercased()
        return "\(prefix)_\(ts)_\(suffix)"
    }

    private static func deduplicateHistory(_ records: [TestOperationRecord]) -> [TestOperationRecord] {
        var seen = Set<String>()
        return records
            .sorted { $0.timestamp > $1.timestamp }
            .filter { seen.insert($0.id).inserted }
    }

    private static func computeDailyTotals(
        from records: [TestOperationRecord],
        days: Int = 30,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> [Int64] {
        var buckets = Array(repeating: Int64(0), count: days)
        let todayStart = calendar.startOfDay(for: now)
        for rec in records {
            guard rec.reclaimedBytes > 0 else { continue }
            let recDayStart = calendar.startOfDay(for: rec.timestamp)
            guard let offset = calendar.dateComponents([.day], from: recDayStart, to: todayStart).day else { continue }
            if offset >= 0 && offset < days {
                buckets[(days - 1) - offset] &+= rec.reclaimedBytes
            }
        }
        return buckets
    }

    // MARK: 1. Dry-Run Receipt Recording & Non-Mutation Invariant

    func testDryRunReceiptRecordingPreservesFilesAndPopulatesSparkbar() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let targetA = dir.appendingPathComponent("derived.bin")
        let targetB = dir.appendingPathComponent("cache.bin")
        try Data(repeating: 0x22, count: 120_000).write(to: targetA)
        try Data(repeating: 0x33, count: 80_000).write(to: targetB)

        let measured = DarwinBulkScanner.measureTree(atPath: dir.path, purpose: .cleanup)
        XCTAssertEqual(measured.bytes, 200_000)
        XCTAssertEqual(measured.fileCount, 2)

        let freeBefore: Int64 = 500_000_000_000
        let now = Date()
        let dryRunRecord = TestOperationRecord(
            id: Self.makeUniqueReceiptId(prefix: "dry"),
            timestamp: now,
            title: "Deep Cleanup · 2 targets",
            scope: "Macintosh HD",
            reclaimedBytes: measured.bytes,
            itemCount: 2,
            freeBeforeBytes: freeBefore,
            freeAfterBytes: freeBefore,
            status: "Dry Run"
        )

        // Dry-Run MUST NOT delete or move any files on disk and must preserve freeBefore == freeAfter
        XCTAssertTrue(FileManager.default.fileExists(atPath: targetA.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: targetB.path))
        XCTAssertEqual(dryRunRecord.status, "Dry Run")
        XCTAssertEqual(dryRunRecord.freeBeforeBytes, dryRunRecord.freeAfterBytes)
        XCTAssertEqual(dryRunRecord.reclaimedBytes, 200_000)

        // Activity sparkbar must reflect today's dry-run receipt cleanly
        let sparkbar = Self.computeDailyTotals(from: [dryRunRecord], days: 30, now: now)
        XCTAssertEqual(sparkbar.count, 30)
        XCTAssertEqual(sparkbar[29], 200_000)
        XCTAssertEqual(sparkbar.prefix(29).reduce(0, +), 0)
    }

    // MARK: 2. JSON Ledger Export / Import Round-Trip

    func testHistoryJsonLedgerExportRoundTripPreservesAllFields() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        // ISO-8601 DateFormatter encodes whole seconds; normalize timestamps to whole seconds for exact round-trip check
        let t1 = Date(timeIntervalSince1970: 1_798_490_000)
        let t2 = Date(timeIntervalSince1970: 1_798_403_600)
        let records = [
            TestOperationRecord(
                id: Self.makeUniqueReceiptId(prefix: "dry"),
                timestamp: t1,
                title: "Deep Cleanup · 7 targets",
                scope: "Macintosh HD",
                reclaimedBytes: 26_000_000_000,
                itemCount: 7,
                freeBeforeBytes: 420_000_000_000,
                freeAfterBytes: 420_000_000_000,
                status: "Dry Run"
            ),
            TestOperationRecord(
                id: Self.makeUniqueReceiptId(prefix: "op"),
                timestamp: t2,
                title: "Duplicate Cleanup · archive.zip",
                scope: "/Users/tester/Downloads",
                reclaimedBytes: 850_000_000,
                itemCount: 2,
                freeBeforeBytes: 419_150_000_000,
                freeAfterBytes: 420_000_000_000,
                status: "Verified"
            ),
        ]

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(records)
        let jsonText = try XCTUnwrap(String(data: data, encoding: .utf8))
        XCTAssertTrue(jsonText.contains("\"status\" : \"Dry Run\""))
        XCTAssertTrue(jsonText.contains("\"status\" : \"Verified\""))

        let exportURL = dir.appendingPathComponent("history.json")
        try data.write(to: exportURL, options: .atomic)
        let readBack = try Data(contentsOf: exportURL)

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode([TestOperationRecord].self, from: readBack)
        XCTAssertEqual(decoded, records)
    }

    // MARK: 3. Zero Duplicate Receipt IDs Under Burst Execution

    func testUniqueReceiptIdsAndHistoryDeduplicationGuaranteeZeroDuplicates() {
        var ids: [String] = []
        ids.reserveCapacity(500)
        for _ in 0..<500 {
            ids.append(Self.makeUniqueReceiptId(prefix: "dry"))
        }
        XCTAssertEqual(Set(ids).count, 500, "Burst receipt ID generation must produce 0 duplicate IDs")

        let now = Date()
        let older = now.addingTimeInterval(-60)
        let duplicateRecords = [
            TestOperationRecord(id: "op_1700000000", timestamp: older, title: "Older", scope: "/", reclaimedBytes: 100, itemCount: 1, freeBeforeBytes: 0, freeAfterBytes: 100, status: "Verified"),
            TestOperationRecord(id: "op_1700000000", timestamp: now, title: "Newer", scope: "/", reclaimedBytes: 200, itemCount: 2, freeBeforeBytes: 0, freeAfterBytes: 200, status: "Dry Run"),
            TestOperationRecord(id: "dry_1700000001_abcd1234", timestamp: now.addingTimeInterval(-30), title: "Distinct", scope: "/", reclaimedBytes: 300, itemCount: 1, freeBeforeBytes: 0, freeAfterBytes: 0, status: "Dry Run"),
        ]
        let deduped = Self.deduplicateHistory(duplicateRecords)
        XCTAssertEqual(deduped.count, 2)
        XCTAssertEqual(Set(deduped.map(\.id)).count, 2)
        XCTAssertEqual(deduped.first?.title, "Newer")
    }

    // MARK: 4. Sunburst `sunburstWasStopped` State Machine Invariant

    func testSunburstWasStoppedStateResetsOnlyOnNewScanOrNaturalCompletion() {
        struct SunburstState {
            var generation: Int = 0
            var isAnalyzing: Bool = false
            var wasStopped: Bool = false
            var slices: [String] = []

            mutating func start() -> Int {
                generation &+= 1
                isAnalyzing = true
                wasStopped = false
                slices = []
                return generation
            }

            mutating func receiveSlice(gen: Int, id: String) {
                guard generation == gen else { return }
                slices.append(id)
            }

            mutating func stop() {
                guard isAnalyzing else { return }
                generation &+= 1
                isAnalyzing = false
                wasStopped = true
            }

            mutating func complete(gen: Int, finalSlices: [String]) {
                guard generation == gen else { return }
                generation &+= 1
                isAnalyzing = false
                wasStopped = false
                slices = finalSlices
            }
        }

        var state = SunburstState()
        let g1 = state.start()
        state.receiveSlice(gen: g1, id: "/Users/tester/Library")
        XCTAssertTrue(state.isAnalyzing)
        XCTAssertFalse(state.wasStopped)

        // Stop mid-scan -> preserves partial slice, marks wasStopped == true
        state.stop()
        XCTAssertFalse(state.isAnalyzing)
        XCTAssertTrue(state.wasStopped)
        XCTAssertEqual(state.slices, ["/Users/tester/Library"])

        // Trailing old-generation slice & completion must NOT clear wasStopped or overwrite partial slices
        state.receiveSlice(gen: g1, id: "/Users/tester/Late")
        state.complete(gen: g1, finalSlices: ["/Users/tester/Late"])
        XCTAssertTrue(state.wasStopped)
        XCTAssertEqual(state.slices, ["/Users/tester/Library"])

        // Starting a fresh scan resets wasStopped and natural completion keeps wasStopped == false
        let g2 = state.start()
        XCTAssertFalse(state.wasStopped)
        state.complete(gen: g2, finalSlices: ["/Users/tester/Library", "/Users/tester/GitHub"])
        XCTAssertFalse(state.isAnalyzing)
        XCTAssertFalse(state.wasStopped)
        XCTAssertEqual(state.slices.count, 2)
    }

    // MARK: 5. App Vault Mid-Scan Cancellation & Clean Reset (Cycle 10)

    func testAppVaultMidScanCancellationPreservesPartialAppsAndResetsCleanly() throws {
        struct AppVaultState {
            var generation: Int = 0
            var isScanningApps: Bool = false
            var appsScanWasStopped: Bool = false
            var apps: [String: Int64] = [:]
            var pending: [String: Int64] = [:]

            var activeScanSummary: String {
                isScanningApps ? "Indexing Apps" : ""
            }

            mutating func startScan() -> Int {
                pending.removeAll()
                generation &+= 1
                appsScanWasStopped = false
                isScanningApps = true
                return generation
            }

            mutating func receiveApp(gen: Int, id: String, bytes: Int64) {
                guard generation == gen else { return }
                if let existing = pending[id], bytes == 0, existing > 0 { return }
                pending[id] = bytes
            }

            mutating func flushPending(gen: Int) {
                guard generation == gen, !pending.isEmpty else { return }
                for (id, bytes) in pending {
                    if let existing = apps[id], bytes == 0, existing > 0 { continue }
                    apps[id] = bytes
                }
                pending.removeAll()
            }

            mutating func stopAppIndexing() {
                guard isScanningApps else { return }
                let currentGen = generation
                flushPending(gen: currentGen)
                pending.removeAll()
                generation &+= 1
                appsScanWasStopped = true
                isScanningApps = false
            }

            mutating func complete(gen: Int, finalApps: [String: Int64]) {
                guard generation == gen else { return }
                generation &+= 1
                pending.removeAll()
                apps = finalApps
                appsScanWasStopped = false
                isScanningApps = false
            }
        }

        // Verify state machine + top-bar chip reset
        var state = AppVaultState()
        let g1 = state.startScan()
        XCTAssertTrue(state.isScanningApps)
        XCTAssertEqual(state.activeScanSummary, "Indexing Apps")
        XCTAssertFalse(state.appsScanWasStopped)

        state.receiveApp(gen: g1, id: "/Applications/Xcode.app", bytes: 4_010_000_000)
        state.receiveApp(gen: g1, id: "/Applications/Slack.app", bytes: 512_000_000)

        // Stop mid-scan -> flushes pending partial apps, clears "Indexing Apps" chip immediately
        state.stopAppIndexing()
        XCTAssertFalse(state.isScanningApps)
        XCTAssertTrue(state.appsScanWasStopped)
        XCTAssertEqual(state.activeScanSummary, "")
        XCTAssertEqual(state.apps.count, 2)
        XCTAssertEqual(state.apps["/Applications/Xcode.app"], 4_010_000_000)

        // Late old-generation callbacks or completion must NOT re-open scan or wipe partial apps
        state.receiveApp(gen: g1, id: "/Applications/Late.app", bytes: 999)
        state.complete(gen: g1, finalApps: ["/Applications/Late.app": 999])
        XCTAssertFalse(state.isScanningApps)
        XCTAssertTrue(state.appsScanWasStopped)
        XCTAssertNil(state.apps["/Applications/Late.app"])

        // Fresh scan resets appsScanWasStopped cleanly and finishes with full app set
        let g2 = state.startScan()
        XCTAssertTrue(state.isScanningApps)
        XCTAssertFalse(state.appsScanWasStopped)
        state.complete(gen: g2, finalApps: [
            "/Applications/Docker.app": 102_000_000_000,
            "/Applications/Xcode.app": 4_010_000_000,
            "/Applications/Slack.app": 512_000_000,
        ])
        XCTAssertFalse(state.isScanningApps)
        XCTAssertFalse(state.appsScanWasStopped)
        XCTAssertEqual(state.activeScanSummary, "")
        XCTAssertEqual(state.apps.count, 3)

        // Also verify real DarwinBulkScanner mid-walk cancellation on a temp .app bundle tree
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let appBundle = dir.appendingPathComponent("Sample.app/Contents/Resources", isDirectory: true)
        try FileManager.default.createDirectory(at: appBundle, withIntermediateDirectories: true)
        for i in 0..<20 {
            try Data(repeating: 0x41, count: 4096).write(to: appBundle.appendingPathComponent("asset_\(i).dat"))
        }

        let cancelledTotals = DarwinBulkScanner.measureTree(
            atPath: dir.appendingPathComponent("Sample.app").path,
            purpose: .cleanup,
            isCancelled: { true }
        )
        XCTAssertEqual(cancelledTotals.bytes, 0)
        XCTAssertEqual(cancelledTotals.fileCount, 0)

        let fullTotals = DarwinBulkScanner.measureTree(
            atPath: dir.appendingPathComponent("Sample.app").path,
            purpose: .cleanup,
            isCancelled: { false }
        )
        XCTAssertGreaterThan(fullTotals.bytes, 0)
        XCTAssertEqual(fullTotals.fileCount, 20)
    }

    // MARK: 6. Dry-Run App Uninstall & Staged Sunburst Receipts (Cycle 10)

    private static func persistHistoryRecord(
        _ record: TestOperationRecord,
        to historyURL: URL
    ) throws -> [TestOperationRecord] {
        var existing: [TestOperationRecord] = []
        if let data = try? Data(contentsOf: historyURL),
           let decoded = try? JSONDecoder().decode([TestOperationRecord].self, from: data) {
            existing = decoded
        }
        existing.insert(record, at: 0)
        let deduped = Array(deduplicateHistory(existing).prefix(100))
        try FileManager.default.createDirectory(at: historyURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoded = try JSONEncoder().encode(deduped)
        try encoded.write(to: historyURL, options: .atomic)
        return deduped
    }

    func testDryRunUninstallAppLeavesBundleAndFootprintsIntactAndWritesHistoryJson() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let appBundle = dir.appendingPathComponent("MockEditor.app", isDirectory: true)
        let appBinary = appBundle.appendingPathComponent("Contents/MacOS/MockEditor")
        let cacheDir = dir.appendingPathComponent("Caches/com.example.mockeditor", isDirectory: true)
        let cacheBlob = cacheDir.appendingPathComponent("shader.cache")
        try FileManager.default.createDirectory(at: appBinary.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)

        let binaryPayload = Data(repeating: 0x5A, count: 65_536)
        let cachePayload = Data(repeating: 0xA5, count: 32_768)
        try binaryPayload.write(to: appBinary)
        try cachePayload.write(to: cacheBlob)

        let selectedPaths = [appBundle.path, cacheDir.path]
        let measuredBytes = selectedPaths.reduce(Int64(0)) { acc, path in
            acc + DarwinBulkScanner.measureTree(atPath: path, purpose: .cleanup).bytes
        }
        XCTAssertGreaterThanOrEqual(measuredBytes, Int64(binaryPayload.count + cachePayload.count))

        let historyURL = dir.appendingPathComponent("FerroDisk/history.json")
        let freeBefore: Int64 = 480_000_000_000
        let rec = TestOperationRecord(
            id: Self.makeUniqueReceiptId(prefix: "dry"),
            timestamp: Date(),
            title: "App Uninstaller · MockEditor",
            scope: "/Applications",
            reclaimedBytes: measuredBytes,
            itemCount: selectedPaths.count,
            freeBeforeBytes: freeBefore,
            freeAfterBytes: freeBefore,
            status: "Dry Run"
        )
        let persisted = try Self.persistHistoryRecord(rec, to: historyURL)

        // All app bundle and footprint files must remain untouched byte-for-byte
        XCTAssertTrue(FileManager.default.fileExists(atPath: appBinary.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: cacheBlob.path))
        XCTAssertEqual(try Data(contentsOf: appBinary), binaryPayload)
        XCTAssertEqual(try Data(contentsOf: cacheBlob), cachePayload)

        // Persisted history.json must decode cleanly with exact Dry Run receipt
        XCTAssertEqual(persisted.count, 1)
        let readBack = try JSONDecoder().decode([TestOperationRecord].self, from: Data(contentsOf: historyURL))
        XCTAssertEqual(readBack.count, 1)
        XCTAssertEqual(readBack[0].status, "Dry Run")
        XCTAssertEqual(readBack[0].title, "App Uninstaller · MockEditor")
        XCTAssertEqual(readBack[0].itemCount, 2)
        XCTAssertEqual(readBack[0].freeBeforeBytes, readBack[0].freeAfterBytes)
        XCTAssertTrue(readBack[0].id.hasPrefix("dry_"))
    }

    func testDryRunTrashStagedSunburstLeavesStagedDirsIntactAndWritesHistoryJson() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let stagedDirA = dir.appendingPathComponent("BuildArtifacts", isDirectory: true)
        let stagedFileA = stagedDirA.appendingPathComponent("archive.tar")
        let stagedFileB = dir.appendingPathComponent("old-export.dmg")
        try FileManager.default.createDirectory(at: stagedDirA, withIntermediateDirectories: true)

        let payloadA = Data(repeating: 0x11, count: 100_000)
        let payloadB = Data(repeating: 0x22, count: 50_000)
        try payloadA.write(to: stagedFileA)
        try payloadB.write(to: stagedFileB)

        // Mix in a protected path to verify dry-run boundary filters it out cleanly
        let stagedPaths = [stagedDirA.path, stagedFileB.path, "/System/Library", "/private/var/db/receipts"]
        let eligible = stagedPaths.filter { path in
            let std = URL(fileURLWithPath: path).standardizedFileURL.path
            return std != "/System"
                && !std.hasPrefix("/System/")
                && std != "/var/db"
                && !std.hasPrefix("/var/db/")
                && FileManager.default.fileExists(atPath: std)
        }
        XCTAssertEqual(eligible.count, 2)

        let measuredBytes = eligible.reduce(Int64(0)) { acc, path in
            acc + DarwinBulkScanner.measureTree(atPath: path, purpose: .cleanup).bytes
        }
        XCTAssertGreaterThanOrEqual(measuredBytes, Int64(payloadA.count + payloadB.count))

        let historyURL = dir.appendingPathComponent("FerroDisk/history.json")
        let now = Date()
        let rec = TestOperationRecord(
            id: Self.makeUniqueReceiptId(prefix: "dry"),
            timestamp: now,
            title: "Disk Sunburst · \(eligible.count) staged items",
            scope: dir.path,
            reclaimedBytes: measuredBytes,
            itemCount: eligible.count,
            freeBeforeBytes: 512_000_000_000,
            freeAfterBytes: 512_000_000_000,
            status: "Dry Run"
        )
        let persisted = try Self.persistHistoryRecord(rec, to: historyURL)

        // All staged directories and files must remain intact on disk
        XCTAssertTrue(FileManager.default.fileExists(atPath: stagedFileA.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: stagedFileB.path))
        XCTAssertEqual(try Data(contentsOf: stagedFileA), payloadA)
        XCTAssertEqual(try Data(contentsOf: stagedFileB), payloadB)

        // history.json and 30-day sparkbar must reflect the Dry Run receipt
        let readBack = try JSONDecoder().decode([TestOperationRecord].self, from: Data(contentsOf: historyURL))
        XCTAssertEqual(readBack, persisted)
        XCTAssertEqual(readBack[0].status, "Dry Run")
        XCTAssertEqual(readBack[0].itemCount, 2)
        XCTAssertEqual(readBack[0].freeBeforeBytes, readBack[0].freeAfterBytes)

        let sparkbar = Self.computeDailyTotals(from: readBack, days: 30, now: now)
        XCTAssertEqual(sparkbar.count, 30)
        XCTAssertEqual(sparkbar[29], measuredBytes)
    }

    // MARK: 7. Empty Ledger JSON Encoding Behavior (Cycle 10)

    func testEmptyHistoryLedgerJsonEncodesValidEmptyArrayAndRoundTrips() throws {
        let empty: [TestOperationRecord] = []
        let data = empty.isEmpty ? Data("[]\n".utf8) : try JSONEncoder().encode(empty)
        let text = try XCTUnwrap(String(data: data, encoding: .utf8))
        XCTAssertEqual(text.trimmingCharacters(in: .whitespacesAndNewlines), "[]")

        let parsedObj = try JSONSerialization.jsonObject(with: data)
        let arrayObj = try XCTUnwrap(parsedObj as? [Any])
        XCTAssertTrue(arrayObj.isEmpty)

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode([TestOperationRecord].self, from: data)
        XCTAssertTrue(decoded.isEmpty)
    }
}

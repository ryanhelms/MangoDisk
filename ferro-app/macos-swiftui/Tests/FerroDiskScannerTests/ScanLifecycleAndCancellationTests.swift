import Foundation
import os
import XCTest
@testable import FerroDiskScanner

final class ScanLifecycleAndCancellationTests: XCTestCase {
    private func makeTempDir() throws -> URL {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("ferrodisk-lifecycle-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base
    }

    /// Pure generation-guarded lifecycle model mirroring `FerroAppModel.startLargeFileScan` / `stopLargeFileScan`.
    private struct LargeScanLifecycleState {
        var generation: Int = 0
        var isRunning: Bool = false
        var wasStopped: Bool = false
        var currentPath: String = ""
        var matchingCount: Int64 = 0
        var matchingBytes: Int64 = 0
        var items: [ScannedLargeFile] = []

        mutating func begin(root: String) -> Int {
            generation &+= 1
            isRunning = true
            wasStopped = false
            currentPath = root
            matchingCount = 0
            matchingBytes = 0
            items = []
            return generation
        }

        mutating func applyProgress(gen: Int, progress: LargeFileScanProgress, top: [ScannedLargeFile]) {
            guard generation == gen else { return }
            items = top
            isRunning = progress.isRunning
            currentPath = progress.isRunning ? progress.currentPath : ""
            matchingCount = top.isEmpty ? (progress.isRunning ? progress.matchingCount : 0) : max(Int64(top.count), progress.matchingCount)
            let sumBytes = top.reduce(0 as Int64) { $0 + $1.bytes }
            matchingBytes = top.isEmpty ? (progress.isRunning ? progress.matchingBytes : 0) : max(sumBytes, progress.matchingBytes)
        }

        mutating func stop() {
            guard isRunning else { return }
            generation &+= 1
            isRunning = false
            wasStopped = true
            currentPath = ""
            let sumBytes = items.reduce(0 as Int64) { $0 + $1.bytes }
            matchingCount = items.isEmpty ? 0 : max(Int64(items.count), matchingCount)
            matchingBytes = items.isEmpty ? 0 : max(sumBytes, matchingBytes)
        }

        mutating func complete(gen: Int, result: LargeFileScanResult) {
            guard generation == gen else { return }
            generation &+= 1
            isRunning = false
            wasStopped = false
            currentPath = ""
            items = result.items
            let sumBytes = result.items.reduce(0 as Int64) { $0 + $1.bytes }
            matchingCount = result.items.isEmpty ? 0 : max(Int64(result.items.count), result.totalMatchingCount)
            matchingBytes = result.items.isEmpty ? 0 : max(sumBytes, result.totalMatchingBytes)
        }
    }

    // MARK: 1. Large File Scan Stop vs Natural Completion Status Invariant

    func testLargeFileScanNaturalCompletionSetsCompleteAndClearsPath() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        try Data(repeating: 1, count: 400_000).write(to: dir.appendingPathComponent("clip.mov"))
        try Data(repeating: 2, count: 600_000).write(to: dir.appendingPathComponent("image.dmg"))

        var state = LargeScanLifecycleState()
        let gen = state.begin(root: dir.path)
        XCTAssertTrue(state.isRunning)
        XCTAssertFalse(state.wasStopped)

        let result = DarwinBulkScanner.scanLargeFiles(rootPath: dir.path, minimumBytes: 250_000)
        state.complete(gen: gen, result: result)

        XCTAssertFalse(state.isRunning)
        XCTAssertFalse(state.wasStopped, "Natural completion must leave wasStopped == false")
        XCTAssertEqual(state.currentPath, "", "Completed scan must clear currentPath")
        XCTAssertEqual(state.matchingCount, 2)
        XCTAssertEqual(state.matchingBytes, 1_000_000)

        // Calling stop() after natural completion must be a no-op (never flips Complete -> Stopped)
        state.stop()
        XCTAssertFalse(state.wasStopped, "Stopping an already-completed scan must not flip wasStopped to true")
    }

    func testLargeFileScanStopPreventsTrailingCompletionFromFlippingToComplete() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileA = dir.appendingPathComponent("a.dmg")
        let fileB = dir.appendingPathComponent("b.dmg")
        try Data(repeating: 3, count: 300_000).write(to: fileA)
        try Data(repeating: 4, count: 500_000).write(to: fileB)

        var state = LargeScanLifecycleState()
        let gen = state.begin(root: dir.path)

        // Simulate a mid-scan progress tick with 1 item found and an active mid-walk path
        let midItem = ScannedLargeFile(name: "a.dmg", path: fileA.path, bytes: 300_000, modifiedAt: Date())
        let midSnap = LargeFileScanProgress(
            filesChecked: 42,
            bytesScanned: 300_000,
            matchingCount: 1,
            matchingBytes: 300_000,
            elapsedSeconds: 0.4,
            currentPath: "/opt/homebrew/lib/node_modules/openai/src",
            isRunning: true
        )
        state.applyProgress(gen: gen, progress: midSnap, top: [midItem])
        XCTAssertTrue(state.isRunning)
        XCTAssertEqual(state.currentPath, "/opt/homebrew/lib/node_modules/openai/src")

        // User clicks Stop
        state.stop()
        XCTAssertFalse(state.isRunning)
        XCTAssertTrue(state.wasStopped)
        XCTAssertEqual(state.currentPath, "", "Stopped scan must immediately clear stale traversal path")
        XCTAssertEqual(state.matchingCount, 1)
        XCTAssertEqual(state.matchingBytes, 300_000)

        // A trailing completion or progress callback from the old generation must NOT flip wasStopped back to false
        let trailingResult = DarwinBulkScanner.scanLargeFiles(rootPath: dir.path, minimumBytes: 200_000)
        state.complete(gen: gen, result: trailingResult)
        state.applyProgress(
            gen: gen,
            progress: LargeFileScanProgress(
                filesChecked: 100,
                bytesScanned: 800_000,
                matchingCount: 0,
                matchingBytes: 0,
                elapsedSeconds: 1.0,
                currentPath: "/stale/path",
                isRunning: false
            ),
            top: []
        )

        XCTAssertTrue(state.wasStopped, "Trailing completion from cancelled generation must not flip wasStopped to false")
        XCTAssertEqual(state.currentPath, "")
        XCTAssertEqual(state.matchingCount, 1, "Stopped matchingCount must remain preserved")
        XCTAssertEqual(state.matchingBytes, 300_000, "Stopped matchingBytes must remain preserved")
    }

    // MARK: 2. Disk Sunburst Cancellation

    func testSunburstDirectoryAnalysisPreCancellationExitsImmediately() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        for i in 0..<20 {
            let sub = dir.appendingPathComponent("folder_\(i)", isDirectory: true)
            try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
            try Data(repeating: 0xAA, count: 4096).write(to: sub.appendingPathComponent("file.bin"))
        }

        let start = Date()
        let result = DarwinBulkScanner.analyzeDirectory(atPath: dir.path, isCancelled: { true })
        let elapsed = Date().timeIntervalSince(start)

        XCTAssertLessThan(elapsed, 0.25, "Pre-cancelled Sunburst analysis should exit promptly")
        XCTAssertEqual(result.totals.bytes, 0, "Pre-cancelled Sunburst analysis should not accumulate bytes")
        XCTAssertEqual(result.totals.fileCount, 0, "Pre-cancelled Sunburst analysis should not walk child files")
        XCTAssertTrue(
            result.children.allSatisfy { $0.bytes == 0 && $0.fileCount == 0 },
            "Pre-cancelled child folders must not be traversed"
        )
    }

    func testSunburstDirectoryAnalysisMidScanCancellationStopsPromptly() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let payload = Data(repeating: 0x55, count: 256)
        for i in 0..<30 {
            let sub = dir.appendingPathComponent("branch_\(i)", isDirectory: true)
            try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
            for j in 0..<30 {
                try payload.write(to: sub.appendingPathComponent("item_\(j).dat"))
            }
        }

        // Trip cancellation after only a few poll checks to simulate clicking Stop mid-walk
        let pollCounter = OSAllocatedUnfairLock<Int>(initialState: 0)
        let start = Date()
        let partial = DarwinBulkScanner.analyzeDirectory(
            atPath: dir.path,
            isCancelled: {
                pollCounter.withLock { count in
                    count += 1
                    return count > 3
                }
            }
        )
        let elapsed = Date().timeIntervalSince(start)

        XCTAssertLessThan(elapsed, 1.0, "Mid-scan Sunburst cancellation must finish promptly")
        XCTAssertLessThan(partial.totals.fileCount, 900, "Cancelled Sunburst scan should stop before walking all 900 files")
    }

    // MARK: 3. Selected Strata Summary Math Invariant

    func testSelectedStrataSummaryMatchesHeaderTotalExactly() {
        struct MockTarget { let bytes: Int64; let enabled: Bool }
        struct MockStratum { let id: String; let rawBytes: Int64; let isEnabled: Bool }

        let strata = [
            MockStratum(id: "dev_caches", rawBytes: 26_000_000_000, isEnabled: true),
            MockStratum(id: "sys_caches", rawBytes: 48_200_000_000, isEnabled: true),
            MockStratum(id: "logs", rawBytes: 260_000_000, isEnabled: true),
            MockStratum(id: "trash", rawBytes: 27_700_000_000, isEnabled: false),
        ]
        let targets: [String: [MockTarget]] = [
            "dev_caches": [
                MockTarget(bytes: 14_100_000_000, enabled: true),
                MockTarget(bytes: 11_900_000_000, enabled: true),
            ],
            "sys_caches": [
                MockTarget(bytes: 28_000_000_000, enabled: true),
                MockTarget(bytes: 17_000_000_000, enabled: true),
                MockTarget(bytes: 3_200_000_000, enabled: false), // unchecked individual target
            ],
            "logs": [
                MockTarget(bytes: 250_000_000, enabled: true),
            ],
            "trash": [
                MockTarget(bytes: 10_000_000_000, enabled: true), // stratum itself disabled
            ],
        ]

        func selectedBytes(for stratum: MockStratum) -> Int64 {
            guard stratum.isEnabled else { return 0 }
            if let list = targets[stratum.id], !list.isEmpty {
                return list.filter(\.enabled).reduce(0) { $0 + $1.bytes }
            }
            return stratum.rawBytes
        }

        let summaryRows = strata.filter(\.isEnabled).map { ($0.id, selectedBytes(for: $0)) }
        let headerTotal = strata.reduce(0 as Int64) { $0 + selectedBytes(for: $1) }
        let rowsSum = summaryRows.reduce(0 as Int64) { $0 + $1.1 }

        XCTAssertEqual(summaryRows.count, 3)
        XCTAssertEqual(headerTotal, 71_250_000_000)
        XCTAssertEqual(rowsSum, headerTotal, "AI Core context rail rows must sum identically to totalSelectedReclaimBytes")
    }
}

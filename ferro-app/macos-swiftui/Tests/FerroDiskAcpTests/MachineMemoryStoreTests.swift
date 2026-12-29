import Foundation
import XCTest
@testable import FerroDiskAcp

final class MachineMemoryStoreTests: XCTestCase {
    private var tempDir: URL!
    private var memoryURL: URL!
    private var tomlURL: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ferro_memory_test_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        memoryURL = tempDir.appendingPathComponent("machine_memory.json")
        tomlURL = tempDir.appendingPathComponent("learned-rules.toml")
    }

    override func tearDownWithError() throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
    }

    func testRetentionPruningAndSampleCap() async {
        let store = MachineMemoryStore(persistenceURL: memoryURL, learnedRulesTomlURL: tomlURL)
        let now = Date()
        let oldDate = now.addingTimeInterval(-95 * 86_400)

        await store.recordObservations(
            [(path: "/tmp/old-cache", label: "Old Cache", bytes: 500_000_000)],
            discoveredRoots: ["/tmp/dev"],
            now: oldDate
        )

        // Add 1,250 recent samples spaced 10 minutes apart to bypass 5-minute dedup.
        for i in 0..<1_250 {
            let t = now.addingTimeInterval(TimeInterval(-1_250 + i) * 600.0)
            await store.recordObservations(
                [(path: "/tmp/cache-\(i % 20)", label: "Cache \(i % 20)", bytes: Int64(100_000_000 + i))],
                now: t
            )
        }

        let snap = await store.snapshot()
        XCTAssertLessThanOrEqual(snap.growthSamples.count, MachineMemoryStore.maxSamples)
        XCTAssertFalse(snap.growthSamples.contains { $0.path == "/tmp/old-cache" })
        XCTAssertEqual(snap.discoveredDevRoots, ["/tmp/dev"])
    }

    func testGrowthHotspotsVelocityAndSuppressionAndTomlGraduation() async throws {
        let store = MachineMemoryStore(persistenceURL: memoryURL, learnedRulesTomlURL: tomlURL)
        let base = Date().addingTimeInterval(-10 * 86_400)
        let later = Date()

        await store.recordObservations(
            [(path: "/Users/example/Library/Caches/big", label: "Big Cache", bytes: 1_000_000_000)],
            now: base
        )
        await store.recordObservations(
            [(path: "/Users/example/Library/Caches/big", label: "Big Cache", bytes: 3_000_000_000)],
            now: later
        )

        let hotspots = await store.computeGrowthHotspots(minDeltaBytes: 100_000_000)
        XCTAssertEqual(hotspots.count, 1)
        XCTAssertEqual(hotspots[0].deltaBytes, 2_000_000_000)
        XCTAssertEqual(hotspots[0].bytesPerDay, 200_000_000)

        // Decline creates .keep suppression matching path & children
        await store.recordDecision(path: "/Users/example/.ollama/models", label: "Ollama Models", approved: false, now: later)
        let suppressedExact = await store.isSuppressedPath("/Users/example/.ollama/models")
        let suppressedChild = await store.isSuppressedPath("/Users/example/.ollama/models/blobs/abc")
        let notSuppressed = await store.isSuppressedPath("/Users/example/Library/Caches/big")
        XCTAssertTrue(suppressedExact)
        XCTAssertTrue(suppressedChild)
        XCTAssertFalse(notSuppressed)

        // Protected path double-approve must NEVER graduate into TOML rules
        await store.recordDecision(path: "/System/Library/Cache", label: "System Cache", approved: true, isProtected: true, now: later)
        await store.recordDecision(path: "/System/Library/Cache", label: "System Cache", approved: true, isProtected: true, now: later)
        let afterProtected = await store.snapshot()
        XCTAssertTrue(afterProtected.learnedRules.isEmpty)

        // Non-protected double-approve graduates to learnedRules & declarative TOML
        await store.recordDecision(path: "/Users/example/Library/Caches/big", label: "Big Cache", scope: "cleanup", approved: true, isProtected: false, now: later)
        await store.recordDecision(path: "/Users/example/Library/Caches/big", label: "Big Cache", scope: "cleanup", approved: true, isProtected: false, now: later)
        let afterGrad = await store.snapshot()
        XCTAssertEqual(afterGrad.learnedRules.count, 1)
        let tomlText = try String(contentsOf: tomlURL, encoding: .utf8)
        XCTAssertTrue(tomlText.contains("[[rules]]"))
        XCTAssertTrue(tomlText.contains("Big Cache"))

        // Atomic reload into fresh actor preserves all data
        let reloaded = MachineMemoryStore(persistenceURL: memoryURL, learnedRulesTomlURL: tomlURL)
        let reloadedSnap = await reloaded.load()
        XCTAssertEqual(reloadedSnap.learnedRules.count, 1)
        XCTAssertEqual(reloadedSnap.preferences.count, 3)

        // Summary includes growth, keep, and learned rules
        let summary = await reloaded.renderDossierSummary()
        XCTAssertTrue(summary.contains("Fast-growing"))
        XCTAssertTrue(summary.contains("Ollama Models"))
        XCTAssertTrue(summary.contains("Big Cache"))

        // Delete & reset
        let prefId = reloadedSnap.preferences.first { $0.path.contains("ollama") }!.id
        await reloaded.deletePreference(id: prefId)
        let stillSuppressed = await reloaded.isSuppressedPath("/Users/example/.ollama/models")
        XCTAssertFalse(stillSuppressed)

        let ruleId = reloadedSnap.learnedRules[0].id
        await reloaded.deleteLearnedRule(id: ruleId)
        let afterRuleDel = await reloaded.snapshot()
        XCTAssertTrue(afterRuleDel.learnedRules.isEmpty)

        let resetSnap = await reloaded.resetAll()
        XCTAssertEqual(resetSnap, .empty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: memoryURL.path))
    }
}

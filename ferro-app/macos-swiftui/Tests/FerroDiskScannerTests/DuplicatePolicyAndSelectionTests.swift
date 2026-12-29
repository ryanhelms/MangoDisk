import Foundation
import XCTest
@testable import FerroDiskScanner

final class DuplicatePolicyAndSelectionTests: XCTestCase {
    private struct TestCopy: Equatable {
        let id: String
        let path: String
        let modified: Date
        let bytes: Int64
    }

    private struct TestCluster: Equatable {
        let id: String
        let name: String
        let eachBytes: Int64
        let copies: [TestCopy]
        var wastedBytes: Int64 { eachBytes * Int64(max(0, copies.count - 1)) }
    }

    private static func stepSelectionId(
        in orderedIds: [String],
        currentId: String?,
        delta: Int
    ) -> String? {
        guard !orderedIds.isEmpty else { return nil }
        let currentIndex = currentId.flatMap { orderedIds.firstIndex(of: $0) } ?? 0
        let clamped = max(0, min(orderedIds.count - 1, currentIndex + delta))
        return orderedIds[clamped]
    }

    private static func sortDuplicateClusters(_ clusters: [TestCluster]) -> [TestCluster] {
        let normalized = clusters.map { cluster -> TestCluster in
            let sortedCopies = cluster.copies.sorted { lhs, rhs in
                if lhs.modified != rhs.modified { return lhs.modified > rhs.modified }
                if lhs.path != rhs.path { return lhs.path < rhs.path }
                return lhs.id < rhs.id
            }
            return TestCluster(
                id: cluster.id,
                name: cluster.name,
                eachBytes: cluster.eachBytes,
                copies: sortedCopies
            )
        }

        return normalized.sorted { lhs, rhs in
            if lhs.wastedBytes != rhs.wastedBytes { return lhs.wastedBytes > rhs.wastedBytes }
            if lhs.eachBytes != rhs.eachBytes { return lhs.eachBytes > rhs.eachBytes }
            let nameOrder = lhs.name.localizedCaseInsensitiveCompare(rhs.name)
            if nameOrder != .orderedSame { return nameOrder == .orderedAscending }
            let lhsPath = lhs.copies.map(\.path).min() ?? ""
            let rhsPath = rhs.copies.map(\.path).min() ?? ""
            if lhsPath != rhsPath { return lhsPath < rhsPath }
            return lhs.id < rhs.id
        }
    }

    private static func keptCopyId(in cluster: TestCluster, rule: String) -> String? {
        guard !cluster.copies.isEmpty else { return nil }
        switch rule.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "oldest":
            return cluster.copies.min { lhs, rhs in
                if lhs.modified != rhs.modified { return lhs.modified < rhs.modified }
                if lhs.path.count != rhs.path.count { return lhs.path.count < rhs.path.count }
                if lhs.path != rhs.path { return lhs.path < rhs.path }
                return lhs.id < rhs.id
            }?.id ?? cluster.copies[0].id
        case "shortest":
            return cluster.copies.min { lhs, rhs in
                if lhs.path.count != rhs.path.count { return lhs.path.count < rhs.path.count }
                if lhs.path != rhs.path { return lhs.path < rhs.path }
                if lhs.modified != rhs.modified { return lhs.modified > rhs.modified }
                return lhs.id < rhs.id
            }?.id ?? cluster.copies[0].id
        default:
            return cluster.copies.min { lhs, rhs in
                if lhs.modified != rhs.modified { return lhs.modified > rhs.modified }
                if lhs.path.count != rhs.path.count { return lhs.path.count < rhs.path.count }
                if lhs.path != rhs.path { return lhs.path < rhs.path }
                return lhs.id < rhs.id
            }?.id ?? cluster.copies[0].id
        }
    }

    private static func removableCopyPaths(in cluster: TestCluster, rule: String) -> [String] {
        guard cluster.copies.count >= 2, let kept = keptCopyId(in: cluster, rule: rule) else {
            return []
        }
        return cluster.copies.filter { $0.id != kept }.map(\.path)
    }

    // MARK: 1. Deterministic DuplicateCluster Sorting Tie-Break

    func testDuplicateClusterSortingIsStrictlyDeterministicAcrossPermutations() {
        let t = Date(timeIntervalSince1970: 1_798_500_000)

        let cHeavy = TestCluster(
            id: "sha_heavy",
            name: "video.mp4",
            eachBytes: 500_000_000,
            copies: [
                TestCopy(id: "h1", path: "/Users/t/Downloads/video.mp4", modified: t, bytes: 500_000_000),
                TestCopy(id: "h2", path: "/Users/t/Desktop/video.mp4", modified: t, bytes: 500_000_000),
            ]
        )
        // Same wastedBytes (200 MB), higher eachBytes (200 MB x2 vs 100 MB x3)
        let cTieHigherEach = TestCluster(
            id: "sha_200x2",
            name: "zeta.zip",
            eachBytes: 200_000_000,
            copies: [
                TestCopy(id: "e1", path: "/Users/t/z1.zip", modified: t, bytes: 200_000_000),
                TestCopy(id: "e2", path: "/Users/t/z2.zip", modified: t, bytes: 200_000_000),
            ]
        )
        let cTieAlphaA = TestCluster(
            id: "sha_alpha_a",
            name: "alpha.dmg",
            eachBytes: 100_000_000,
            copies: [
                TestCopy(id: "a1", path: "/Users/t/a/alpha.dmg", modified: t, bytes: 100_000_000),
                TestCopy(id: "a2", path: "/Users/t/b/alpha.dmg", modified: t, bytes: 100_000_000),
                TestCopy(id: "a3", path: "/Users/t/c/alpha.dmg", modified: t, bytes: 100_000_000),
            ]
        )
        // Exact same wastedBytes, eachBytes, and name — tie-broken by shortest/lexicographical path
        let cTieAlphaB = TestCluster(
            id: "sha_alpha_b",
            name: "Alpha.dmg",
            eachBytes: 100_000_000,
            copies: [
                TestCopy(id: "b1", path: "/Users/t/d/Alpha.dmg", modified: t, bytes: 100_000_000),
                TestCopy(id: "b2", path: "/Users/t/e/Alpha.dmg", modified: t, bytes: 100_000_000),
                TestCopy(id: "b3", path: "/Users/t/f/Alpha.dmg", modified: t, bytes: 100_000_000),
            ]
        )
        // Exact same wastedBytes, eachBytes, name, and paths — tie-broken by SHA-256 id
        let cTieAlphaC = TestCluster(
            id: "sha_alpha_c",
            name: "Alpha.dmg",
            eachBytes: 100_000_000,
            copies: cTieAlphaB.copies.reversed()
        )

        let expectedIds = ["sha_heavy", "sha_200x2", "sha_alpha_a", "sha_alpha_b", "sha_alpha_c"]
        let permutations: [[TestCluster]] = [
            [cHeavy, cTieHigherEach, cTieAlphaA, cTieAlphaB, cTieAlphaC],
            [cTieAlphaC, cTieAlphaB, cTieAlphaA, cTieHigherEach, cHeavy],
            [cTieAlphaB, cHeavy, cTieAlphaC, cTieHigherEach, cTieAlphaA],
            [cTieHigherEach, cTieAlphaC, cHeavy, cTieAlphaA, cTieAlphaB],
        ]

        let baseline = Self.sortDuplicateClusters(permutations[0])
        XCTAssertEqual(baseline.map(\.id), expectedIds)
        for perm in permutations {
            let sorted = Self.sortDuplicateClusters(perm)
            XCTAssertEqual(sorted, baseline, "Cluster sort order and copy order must never jitter across input permutations")
        }
    }

    // MARK: 2. Copy-Selection Policies Always Keep Exactly 1 Copy

    func testDuplicateCopyPoliciesAlwaysKeepExactlyOneCopyAcrossAllRules() {
        let tOld = Date(timeIntervalSince1970: 1_700_000_000)
        let tMid = Date(timeIntervalSince1970: 1_750_000_000)
        let tNew = Date(timeIntervalSince1970: 1_790_000_000)

        let cluster = TestCluster(
            id: "sha_policy",
            name: "installer.pkg",
            eachBytes: 50_000_000,
            copies: [
                TestCopy(id: "c_old", path: "/Users/tester/Archives/2023/installer.pkg", modified: tOld, bytes: 50_000_000),
                TestCopy(id: "c_short", path: "/Users/tester/a.pkg", modified: tMid, bytes: 50_000_000),
                TestCopy(id: "c_new", path: "/Users/tester/Downloads/fresh/installer.pkg", modified: tNew, bytes: 50_000_000),
            ]
        )

        let expectedKeepers: [(rule: String, keptId: String)] = [
            ("newest", "c_new"),
            ("oldest", "c_old"),
            ("shortest", "c_short"),
            ("unknown_fallback", "c_new"),
        ]

        for (rule, expectedKeptId) in expectedKeepers {
            let kept = Self.keptCopyId(in: cluster, rule: rule)
            let removable = Self.removableCopyPaths(in: cluster, rule: rule)
            XCTAssertEqual(kept, expectedKeptId, "Rule '\(rule)' selected wrong keeper")
            XCTAssertEqual(removable.count, cluster.copies.count - 1, "Rule '\(rule)' must remove N-1 copies and keep exactly 1")
            let keptPath = cluster.copies.first(where: { $0.id == expectedKeptId })?.path
            XCTAssertFalse(removable.contains(keptPath ?? ""), "Kept copy must NEVER appear in removable paths")
        }

        // Identical timestamps across reversed permutations must still choose the exact same single keeper
        let tiedCopies = [
            TestCopy(id: "t1", path: "/Users/t/long/folder/file.bin", modified: tNew, bytes: 1024),
            TestCopy(id: "t2", path: "/Users/t/file.bin", modified: tNew, bytes: 1024),
            TestCopy(id: "t3", path: "/Users/t/b/file.bin", modified: tNew, bytes: 1024),
        ]
        let tiedA = TestCluster(id: "tied", name: "file.bin", eachBytes: 1024, copies: tiedCopies)
        let tiedB = TestCluster(id: "tied", name: "file.bin", eachBytes: 1024, copies: tiedCopies.reversed())
        for rule in ["newest", "oldest", "shortest"] {
            XCTAssertEqual(Self.keptCopyId(in: tiedA, rule: rule), "t2")
            XCTAssertEqual(Self.keptCopyId(in: tiedB, rule: rule), "t2")
            XCTAssertEqual(Self.removableCopyPaths(in: tiedA, rule: rule).count, 2)
        }

        // Degenerate 1-copy and 0-copy clusters MUST NEVER delete any files
        let singleCopy = TestCluster(
            id: "single",
            name: "solo.bin",
            eachBytes: 1024,
            copies: [TestCopy(id: "only", path: "/Users/t/solo.bin", modified: tNew, bytes: 1024)]
        )
        let emptyCluster = TestCluster(id: "empty", name: "none.bin", eachBytes: 1024, copies: [])
        for rule in ["newest", "oldest", "shortest"] {
            XCTAssertEqual(Self.keptCopyId(in: singleCopy, rule: rule), "only")
            XCTAssertTrue(Self.removableCopyPaths(in: singleCopy, rule: rule).isEmpty)
            XCTAssertNil(Self.keptCopyId(in: emptyCluster, rule: rule))
            XCTAssertTrue(Self.removableCopyPaths(in: emptyCluster, rule: rule).isEmpty)
        }
    }

    // MARK: 3. Selection-Step Clamping Bounds

    func testSelectionStepClampingBoundsForLargeFilesAndDuplicates() {
        // Empty list
        XCTAssertNil(Self.stepSelectionId(in: [], currentId: nil, delta: 1))
        XCTAssertNil(Self.stepSelectionId(in: [], currentId: "a", delta: -1))

        // Single-item list always clamps to the sole element
        for delta in [-10, -1, 0, 1, 10] {
            XCTAssertEqual(Self.stepSelectionId(in: ["only"], currentId: nil, delta: delta), "only")
            XCTAssertEqual(Self.stepSelectionId(in: ["only"], currentId: "only", delta: delta), "only")
        }

        // Multi-item list stepping and boundary clamping
        let ids = ["item_0", "item_1", "item_2", "item_3"]
        XCTAssertEqual(Self.stepSelectionId(in: ids, currentId: nil, delta: -1), "item_0")
        XCTAssertEqual(Self.stepSelectionId(in: ids, currentId: nil, delta: 0), "item_0")
        XCTAssertEqual(Self.stepSelectionId(in: ids, currentId: nil, delta: 1), "item_1")

        // Walk down to bottom and clamp
        var cur: String? = "item_0"
        cur = Self.stepSelectionId(in: ids, currentId: cur, delta: 1)
        XCTAssertEqual(cur, "item_1")
        cur = Self.stepSelectionId(in: ids, currentId: cur, delta: 1)
        XCTAssertEqual(cur, "item_2")
        cur = Self.stepSelectionId(in: ids, currentId: cur, delta: 1)
        XCTAssertEqual(cur, "item_3")
        cur = Self.stepSelectionId(in: ids, currentId: cur, delta: 1)
        XCTAssertEqual(cur, "item_3", "Down past last item must clamp to last item")

        // Walk up to top and clamp
        cur = Self.stepSelectionId(in: ids, currentId: cur, delta: -1)
        XCTAssertEqual(cur, "item_2")
        cur = Self.stepSelectionId(in: ids, currentId: cur, delta: -99)
        XCTAssertEqual(cur, "item_0", "Large negative delta must clamp to index 0")
        cur = Self.stepSelectionId(in: ids, currentId: cur, delta: 99)
        XCTAssertEqual(cur, "item_3", "Large positive delta must clamp to last index")

        // Stale/removed currentId safely recovers from index 0
        XCTAssertEqual(Self.stepSelectionId(in: ids, currentId: "deleted_row", delta: 1), "item_1")
        XCTAssertEqual(Self.stepSelectionId(in: ids, currentId: "deleted_row", delta: -1), "item_0")
    }

    // MARK: 4. End-to-End Real Disk Candidate Discovery + Policy Safety

    func testEndToEndDuplicatePolicyNeverMarksKeptFileForDeletionOnDisk() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ferrodisk-policy-e2e-\(UUID().uuidString)", isDirectory: true)
        let nested = dir.appendingPathComponent("deep/nested/backup", isDirectory: true)
        let archive = dir.appendingPathComponent("archive", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: archive, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let payload = Data(repeating: 0x5E, count: 256_000)
        let shortURL = dir.appendingPathComponent("a.bin")
        let oldURL = archive.appendingPathComponent("backup.bin")
        let newURL = nested.appendingPathComponent("latest-copy.bin")
        try payload.write(to: shortURL)
        try payload.write(to: oldURL)
        try payload.write(to: newURL)

        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_700_000_000)], ofItemAtPath: oldURL.path)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_750_000_000)], ofItemAtPath: shortURL.path)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_790_000_000)], ofItemAtPath: newURL.path)

        let buckets = DarwinBulkScanner.collectDuplicateSizeBuckets(rootPath: dir.path, minimumBytes: 200_000)
        let candidates = try XCTUnwrap(buckets[Int64(payload.count)])
        XCTAssertEqual(candidates.count, 3)

        let cluster = TestCluster(
            id: "sha_disk_e2e",
            name: "a.bin",
            eachBytes: Int64(payload.count),
            copies: candidates.map {
                TestCopy(id: $0.path, path: $0.path, modified: $0.modifiedAt, bytes: $0.bytes)
            }
        )

        let newestKept = try XCTUnwrap(Self.keptCopyId(in: cluster, rule: "newest"))
        let oldestKept = try XCTUnwrap(Self.keptCopyId(in: cluster, rule: "oldest"))
        let shortestKept = try XCTUnwrap(Self.keptCopyId(in: cluster, rule: "shortest"))

        XCTAssertTrue(newestKept.hasSuffix("/latest-copy.bin"))
        XCTAssertTrue(oldestKept.hasSuffix("/backup.bin"))
        XCTAssertTrue(shortestKept.hasSuffix("/a.bin"))

        for rule in ["newest", "oldest", "shortest"] {
            let kept = try XCTUnwrap(Self.keptCopyId(in: cluster, rule: rule))
            let removable = Self.removableCopyPaths(in: cluster, rule: rule)
            XCTAssertEqual(removable.count, 2)
            XCTAssertFalse(removable.contains(kept))
            XCTAssertTrue(FileManager.default.fileExists(atPath: kept))
        }
    }
}

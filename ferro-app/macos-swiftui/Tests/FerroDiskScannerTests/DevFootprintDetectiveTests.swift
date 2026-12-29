import Foundation
import os
import XCTest
@testable import FerroDiskScanner

final class DevFootprintDetectiveTests: XCTestCase {
    private var tempRoot: URL!

    override func setUpWithError() throws {
        tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("ferro_detective_test_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempRoot {
            try? FileManager.default.removeItem(at: tempRoot)
        }
    }

    @discardableResult
    private func runGit(_ args: [String], cwd: URL) throws -> String {
        let proc = Process()
        let out = Pipe()
        let err = Pipe()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        proc.arguments = args
        proc.currentDirectoryURL = cwd
        proc.standardOutput = out
        proc.standardError = err
        var env = ProcessInfo.processInfo.environment
        env["GIT_TERMINAL_PROMPT"] = "0"
        env["GIT_AUTHOR_NAME"] = "Test"
        env["GIT_AUTHOR_EMAIL"] = "test@example.com"
        env["GIT_COMMITTER_NAME"] = "Test"
        env["GIT_COMMITTER_EMAIL"] = "test@example.com"
        proc.environment = env
        try proc.run()
        proc.waitUntilExit()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        let errData = err.fileHandleForReading.readDataToEndOfFile()
        XCTAssertEqual(
            proc.terminationStatus,
            0,
            "git \(args.joined(separator: " ")) failed: \(String(data: errData, encoding: .utf8) ?? "")"
        )
        return String(data: data, encoding: .utf8) ?? ""
    }

    private func writeSizedFile(at url: URL, bytes: Int) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = Data(repeating: 0x41, count: bytes)
        try data.write(to: url)
    }

    func testWorktreeSafetyClassifiesMergedCleanDirtyAndUnmerged() throws {
        let fakeHome = tempRoot.appendingPathComponent("home", isDirectory: true)
        let devRoot = fakeHome.appendingPathComponent("Projects", isDirectory: true)
        let repo = devRoot.appendingPathComponent("sample-repo", isDirectory: true)
        let wtRoot = fakeHome.appendingPathComponent(".worktrees/sample-repo", isDirectory: true)
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: wtRoot, withIntermediateDirectories: true)

        try runGit(["init", "-b", "main"], cwd: repo)
        try writeSizedFile(at: repo.appendingPathComponent("README.md"), bytes: 1024)
        try runGit(["add", "README.md"], cwd: repo)
        try runGit(["commit", "-m", "initial"], cwd: repo)

        // 1. Merged & clean worktree -> eligible for cleanup proposal
        let mergedClean = wtRoot.appendingPathComponent("1-merged-clean")
        try runGit(["worktree", "add", "-b", "feat/merged-clean", mergedClean.path], cwd: repo)
        try writeSizedFile(at: mergedClean.appendingPathComponent("merged.txt"), bytes: 4096)
        try runGit(["add", "merged.txt"], cwd: mergedClean)
        try runGit(["commit", "-m", "merged clean work"], cwd: mergedClean)
        try runGit(["merge", "--no-ff", "feat/merged-clean", "-m", "merge clean"], cwd: repo)

        // 2. Merged but dirty worktree -> strictly protected
        let mergedDirty = wtRoot.appendingPathComponent("2-merged-dirty")
        try runGit(["worktree", "add", "-b", "feat/merged-dirty", mergedDirty.path], cwd: repo)
        try writeSizedFile(at: mergedDirty.appendingPathComponent("dirty.tmp"), bytes: 4096)

        // 3. Unmerged clean worktree -> strictly protected
        let unmerged = wtRoot.appendingPathComponent("3-unmerged")
        try runGit(["worktree", "add", "-b", "feat/unmerged", unmerged.path], cwd: repo)
        try writeSizedFile(at: unmerged.appendingPathComponent("wip.txt"), bytes: 4096)
        try runGit(["add", "wip.txt"], cwd: unmerged)
        try runGit(["commit", "-m", "wip unmerged"], cwd: unmerged)

        let options = DevFootprintScanOptions(
            homeDirectory: fakeHome.path,
            extraRoots: [],
            minBytes: 1,
            maxDepth: 4,
            gitTimeoutSeconds: 3.0,
            includeWellKnownLocations: false
        )
        let report = DevFootprintDetective.scan(options: options)

        let fClean = report.findings.first { $0.path == mergedClean.standardizedFileURL.path }
        let fDirty = report.findings.first { $0.path == mergedDirty.standardizedFileURL.path }
        let fUnmerged = report.findings.first { $0.path == unmerged.standardizedFileURL.path }

        XCTAssertNotNil(fClean, "Expected merged clean worktree to be found")
        XCTAssertEqual(fClean?.safety, .mergedCleanWorktree)
        XCTAssertTrue(fClean?.canProposeCleanup == true)

        XCTAssertNotNil(fDirty, "Expected merged dirty worktree to be found")
        XCTAssertEqual(fDirty?.safety, .protectedDirtyWorktree)
        XCTAssertFalse(fDirty?.canProposeCleanup == true)

        XCTAssertNotNil(fUnmerged, "Expected unmerged worktree to be found")
        XCTAssertEqual(fUnmerged?.safety, .protectedActiveWorktree)
        XCTAssertFalse(fUnmerged?.canProposeCleanup == true)
    }

    func testBuildArtifactsDetectCargoAndSwiftPmAndNeverFlagSourceDirs() throws {
        let fakeHome = tempRoot.appendingPathComponent("home", isDirectory: true)
        let rustProj = fakeHome.appendingPathComponent("Projects/rust-app", isDirectory: true)
        let swiftProj = fakeHome.appendingPathComponent("Projects/swift-app", isDirectory: true)
        let decoy = fakeHome.appendingPathComponent("Projects/notes", isDirectory: true)

        try writeSizedFile(at: rustProj.appendingPathComponent("Cargo.toml"), bytes: 64)
        try writeSizedFile(at: rustProj.appendingPathComponent("src/main.rs"), bytes: 64_000)
        try writeSizedFile(at: rustProj.appendingPathComponent("target/debug/app"), bytes: 200_000)

        try writeSizedFile(at: swiftProj.appendingPathComponent("Package.swift"), bytes: 64)
        try writeSizedFile(at: swiftProj.appendingPathComponent("Sources/App/main.swift"), bytes: 64_000)
        try writeSizedFile(at: swiftProj.appendingPathComponent(".build/debug/app"), bytes: 200_000)

        // Folder named `target` without Cargo.toml must NEVER be flagged.
        try writeSizedFile(at: decoy.appendingPathComponent("target/keep.txt"), bytes: 200_000)

        let options = DevFootprintScanOptions(
            homeDirectory: fakeHome.path,
            extraRoots: [],
            minBytes: 50_000,
            maxDepth: 4,
            gitTimeoutSeconds: 2.0,
            includeWellKnownLocations: false
        )
        let report = DevFootprintDetective.scan(options: options)

        XCTAssertTrue(report.findings.contains { $0.path.hasSuffix("rust-app/target") && $0.safety == .safeRebuildable })
        XCTAssertTrue(report.findings.contains { $0.path.hasSuffix("swift-app/.build") && $0.safety == .safeRebuildable })
        XCTAssertFalse(report.findings.contains { $0.path.contains("/src") || $0.path.contains("/Sources") })
        XCTAssertFalse(report.findings.contains { $0.path.hasSuffix("notes/target") })
    }

    func testStreamingProgressEmitsFindingsBeforeCompletion() throws {
        let fakeHome = tempRoot.appendingPathComponent("home_stream", isDirectory: true)
        let rustProj = fakeHome.appendingPathComponent("Projects/stream-rust", isDirectory: true)
        try writeSizedFile(at: rustProj.appendingPathComponent("Cargo.toml"), bytes: 64)
        try writeSizedFile(at: rustProj.appendingPathComponent("target/debug/bin"), bytes: 150_000)
        try writeSizedFile(at: fakeHome.appendingPathComponent("Library/Developer/Xcode/DerivedData/cache.dat"), bytes: 150_000)

        let emissions = OSAllocatedUnfairLock<[Int]>(initialState: [])
        let options = DevFootprintScanOptions(
            homeDirectory: fakeHome.path,
            extraRoots: [],
            minBytes: 50_000,
            maxDepth: 4,
            gitTimeoutSeconds: 2.0,
            includeWellKnownLocations: true
        )
        let finalReport = DevFootprintDetective.scan(options: options) { partial in
            emissions.withLock { $0.append(partial.findings.count) }
        }

        let recorded = emissions.withLock { $0 }
        XCTAssertFalse(recorded.isEmpty, "Expected onProgress to emit at least once before completion")
        XCTAssertGreaterThanOrEqual(finalReport.findings.count, 2)
    }
}

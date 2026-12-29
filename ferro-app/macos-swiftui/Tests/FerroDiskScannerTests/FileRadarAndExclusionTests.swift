import Darwin
import Foundation
import os
import XCTest
@testable import FerroDiskScanner

final class FileRadarAndExclusionTests: XCTestCase {
    private func makeTempDir() throws -> URL {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("ferrodisk-radar-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base
    }

    // Canonical File Radar category classifier matching `FerroAppModel.matchesLargeFileCategory`.
    private static func matchesCategory(path: String, kind: String = "", category: String) -> Bool {
        let ext = URL(fileURLWithPath: path).pathExtension.lowercased()
        let lowerKind = kind.lowercased()
        switch category {
        case "all", "":
            return true
        case "video":
            let exts: Set<String> = ["mp4", "mov", "mkv", "avi", "m4v", "webm", "wmv", "flv", "ts", "m2ts", "mpg", "mpeg", "prores", "r3d", "braw", "mxf"]
            return exts.contains(ext) || lowerKind.contains("video") || lowerKind.contains("movie")
        case "archives":
            let exts: Set<String> = ["zip", "tar", "gz", "tgz", "bz2", "xz", "7z", "rar", "zst", "lz4", "xip", "cab", "cpio", "tbz2", "txz"]
            return exts.contains(ext) || lowerKind.contains("archive")
        case "images":
            let exts: Set<String> = ["dmg", "iso", "img", "sparseimage", "sparsebundle", "vhd", "vhdx", "vmdk", "vdi", "qcow2", "raw", "cdr", "toast", "ipsw", "utm"]
            return exts.contains(ext) || lowerKind.contains("disk image")
        case "models":
            let exts: Set<String> = ["gguf", "ggml", "safetensors", "bin", "pt", "pth", "ckpt", "onnx", "mlmodel", "mlpackage", "mlmodelc", "weights", "h5", "pb", "tflite", "mlx", "npz"]
            if exts.contains(ext) { return true }
            let lowerPath = path.lowercased()
            return lowerPath.contains("/.ollama/models/")
                || lowerPath.contains("/ollama/models/")
                || lowerPath.contains("/huggingface/hub/")
                || lowerPath.contains("/.cache/huggingface/")
                || lowerPath.contains("/.lmstudio/models/")
                || lowerPath.contains("/lm-studio/models/")
                || lowerPath.contains("/mlx-community/")
        case "packages":
            let exts: Set<String> = ["pkg", "mpkg", "app", "xcarchive", "framework", "bundle", "kext", "plugin", "photoslibrary", "fcpbundle", "logicx", "vmwarevm", "pvm", "deb", "rpm", "ipa", "apk"]
            return exts.contains(ext) || lowerKind.contains("package") || lowerKind.contains("application") || lowerKind.contains("bundle") || lowerKind.contains("installer")
        default:
            return true
        }
    }

    // Canonical custom excluded-path matcher matching `FerroAppModel.effectiveExcludedPaths` / `isPathExcluded`.
    private static func effectiveExcludedPaths(_ entries: [String], forRoot rootPath: String) -> [String] {
        let stdRoot = URL(fileURLWithPath: rootPath).standardizedFileURL.path
        return entries.filter { raw in
            let entry = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !entry.isEmpty else { return false }
            if entry.hasPrefix("/") || entry.hasPrefix("~") {
                let expanded = URL(fileURLWithPath: (entry as NSString).expandingTildeInPath).standardizedFileURL.path
                if expanded == stdRoot { return false }
                if expanded != "/" && stdRoot.hasPrefix(expanded + "/") { return false }
            }
            return true
        }
    }

    private static func isPathExcluded(_ path: String, excludedEntries: [String]) -> Bool {
        guard !excludedEntries.isEmpty else { return false }
        let stdPath = URL(fileURLWithPath: path).standardizedFileURL.path
        let components = stdPath.split(separator: "/")

        for raw in excludedEntries {
            let entry = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !entry.isEmpty else { continue }
            if entry.hasPrefix("/") || entry.hasPrefix("~") {
                let expanded = URL(fileURLWithPath: (entry as NSString).expandingTildeInPath).standardizedFileURL.path
                if stdPath == expanded || (expanded != "/" && stdPath.hasPrefix(expanded + "/")) {
                    return true
                }
            } else if entry.contains("/") {
                let normalized = entry.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                if !normalized.isEmpty && (stdPath.hasSuffix("/" + normalized) || stdPath.contains("/" + normalized + "/")) {
                    return true
                }
            } else if components.contains(where: { $0 == Substring(entry) }) {
                return true
            }
        }
        return false
    }

    // MARK: 1. File Radar Category Classification

    func testFileRadarCategoryClassificationAcrossAllFiveCategories() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let ollamaBlobs = dir.appendingPathComponent(".ollama/models/blobs", isDirectory: true)
        let hfCache = dir.appendingPathComponent(".cache/huggingface/hub", isDirectory: true)
        try FileManager.default.createDirectory(at: ollamaBlobs, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: hfCache, withIntermediateDirectories: true)

        let payload = Data(repeating: 0x3A, count: 4096)
        let fixtures: [(url: URL, expectedCategory: String)] = [
            (dir.appendingPathComponent("capture.mov"), "video"),
            (dir.appendingPathComponent("render.mp4"), "video"),
            (dir.appendingPathComponent("archive.tar.gz"), "archives"),
            (dir.appendingPathComponent("bundle.zst"), "archives"),
            (dir.appendingPathComponent("Xcode.dmg"), "images"),
            (dir.appendingPathComponent("vm-disk.qcow2"), "images"),
            (dir.appendingPathComponent("qwen3.gguf"), "models"),
            (dir.appendingPathComponent("adapter.safetensors"), "models"),
            (ollamaBlobs.appendingPathComponent("sha256-deadbeef"), "models"),
            (hfCache.appendingPathComponent("model-shard"), "models"),
            (dir.appendingPathComponent("CommandLineTools.pkg"), "packages"),
            (dir.appendingPathComponent("Release.ipa"), "packages"),
        ]

        for (url, _) in fixtures {
            try payload.write(to: url)
        }

        let scan = DarwinBulkScanner.scanLargeFiles(rootPath: dir.path, minimumBytes: 2048)
        XCTAssertEqual(scan.totalMatchingCount, Int64(fixtures.count))
        XCTAssertEqual(scan.items.count, fixtures.count)

        let categories = ["video", "archives", "images", "models", "packages"]
        for (url, expected) in fixtures {
            let scanned = try XCTUnwrap(scan.items.first(where: { $0.path == url.standardizedFileURL.path || $0.name == url.lastPathComponent }))
            XCTAssertTrue(Self.matchesCategory(path: scanned.path, category: "all"))
            for cat in categories {
                let matched = Self.matchesCategory(path: scanned.path, category: cat)
                XCTAssertEqual(
                    matched,
                    cat == expected,
                    "File \(scanned.name) expected category '\(expected)' (checked '\(cat)')"
                )
            }
        }
    }

    // MARK: 2. Excluded Paths Matching & Scan Policy Boundaries

    func testExcludedPathsComponentExactnessAndRootExemption() {
        let userExclusions = ["/System", "/Volumes", ".git", "node_modules", "target/release", "~/Movies/Scratch"]

        // Root scan `/` honors `/System`, `/Volumes`, `.git`, `node_modules`, relative `target/release`, and `~/` expansion
        let activeOnRoot = Self.effectiveExcludedPaths(userExclusions, forRoot: "/")
        XCTAssertTrue(Self.isPathExcluded("/System/Library/CoreServices", excludedEntries: activeOnRoot))
        XCTAssertFalse(Self.isPathExcluded("/SystemBackup/file.bin", excludedEntries: activeOnRoot))
        XCTAssertTrue(Self.isPathExcluded("/Volumes/Backup/disk.img", excludedEntries: activeOnRoot))
        XCTAssertTrue(Self.isPathExcluded("/Users/example/repo/.git/objects/pack/pack.idx", excludedEntries: activeOnRoot))
        XCTAssertFalse(Self.isPathExcluded("/Users/example/repo/.github/workflows/ci.yml", excludedEntries: activeOnRoot))
        XCTAssertTrue(Self.isPathExcluded("/Users/example/web/node_modules/pkg/index.js", excludedEntries: activeOnRoot))
        XCTAssertTrue(Self.isPathExcluded("/Users/example/rust/target/release/app", excludedEntries: activeOnRoot))
        XCTAssertFalse(Self.isPathExcluded("/Users/example/rust/target/debug/app", excludedEntries: activeOnRoot))

        let homeScratch = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Movies/Scratch/clip.mov").path
        XCTAssertTrue(Self.isPathExcluded(homeScratch, excludedEntries: activeOnRoot))

        // Selecting an explicit external drive root exempts ancestor `/Volumes` so its contents are scanned,
        // while still filtering nested `.git` and `node_modules` directories.
        let activeOnExternal = Self.effectiveExcludedPaths(userExclusions, forRoot: "/Volumes/ExternalSSD")
        XCTAssertFalse(Self.isPathExcluded("/Volumes/ExternalSSD/Archive/movie.mov", excludedEntries: activeOnExternal))
        XCTAssertTrue(Self.isPathExcluded("/Volumes/ExternalSSD/repo/.git/objects/pack", excludedEntries: activeOnExternal))
        XCTAssertTrue(Self.isPathExcluded("/Volumes/ExternalSSD/app/node_modules/lib.js", excludedEntries: activeOnExternal))
    }

    // MARK: 3. Sparse-vs-Logical Sizing Consistency

    func testSparseVsLogicalAndAllocatedBlockConsistency() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        // 1. Pure sparse file (16 MB logical, 0 allocated blocks via ftruncate)
        let pureSparseURL = dir.appendingPathComponent("pure-sparse.raw")
        let pureLogical: Int64 = 16_000_000
        let fd1 = open(pureSparseURL.path, O_CREAT | O_RDWR | O_TRUNC, 0o644)
        XCTAssertGreaterThanOrEqual(fd1, 0)
        XCTAssertEqual(ftruncate(fd1, off_t(pureLogical)), 0)
        close(fd1)

        var st1 = stat()
        XCTAssertEqual(lstat(pureSparseURL.path, &st1), 0)
        let pureAllocated = Int64(st1.st_blocks) * 512
        let pureResourceAllocated = Int64((try pureSparseURL.resourceValues(forKeys: [.totalFileAllocatedSizeKey]).totalFileAllocatedSize) ?? -1)
        XCTAssertEqual(Int64(st1.st_size), pureLogical)
        XCTAssertEqual(pureAllocated, 0)
        XCTAssertEqual(pureResourceAllocated, 0)

        // 2. Partially allocated sparse file (16 MiB logical with APFS F_PUNCHHOLE leaving only the 64 KB head allocated)
        let partialSparseURL = dir.appendingPathComponent("partial-sparse.raw")
        let partialLogical: Int64 = 16 * 1024 * 1024
        let fd2 = open(partialSparseURL.path, O_CREAT | O_RDWR | O_TRUNC, 0o644)
        XCTAssertGreaterThanOrEqual(fd2, 0)
        let headChunk = [UInt8](repeating: 0xAB, count: 65_536)
        _ = headChunk.withUnsafeBytes { write(fd2, $0.baseAddress, $0.count) }
        XCTAssertEqual(ftruncate(fd2, off_t(partialLogical)), 0)
        var punch = fpunchhole_t(fp_flags: 0, reserved: 0, fp_offset: 65_536, fp_length: off_t(partialLogical - 65_536))
        XCTAssertEqual(fcntl(fd2, F_PUNCHHOLE, &punch), 0)
        close(fd2)

        var st2 = stat()
        XCTAssertEqual(lstat(partialSparseURL.path, &st2), 0)
        let partialAllocated = Int64(st2.st_blocks) * 512
        let partialResourceAllocated = Int64((try partialSparseURL.resourceValues(forKeys: [.totalFileAllocatedSizeKey]).totalFileAllocatedSize) ?? -1)
        XCTAssertEqual(Int64(st2.st_size), partialLogical)
        XCTAssertGreaterThan(partialAllocated, 0)
        XCTAssertLessThan(partialAllocated, partialLogical)
        XCTAssertEqual(partialResourceAllocated, partialAllocated)

        // 3. Dense file (256 KB real bytes)
        let denseURL = dir.appendingPathComponent("dense.bin")
        let denseLogical: Int64 = 262_144
        try Data(repeating: 0x7F, count: Int(denseLogical)).write(to: denseURL)

        var st3 = stat()
        XCTAssertEqual(lstat(denseURL.path, &st3), 0)
        let denseAllocated = Int64(st3.st_blocks) * 512
        XCTAssertEqual(Int64(st3.st_size), denseLogical)
        XCTAssertGreaterThanOrEqual(denseAllocated, denseLogical)

        // Verify DarwinBulkScanner stays strictly consistent on logical totals across all 3 files
        let analysis = DarwinBulkScanner.analyzeDirectory(atPath: dir.path)
        XCTAssertEqual(analysis.totals.fileCount, 3)
        XCTAssertEqual(analysis.totals.bytes, pureLogical + partialLogical + denseLogical)

        let large = DarwinBulkScanner.scanLargeFiles(rootPath: dir.path, minimumBytes: 1_000_000)
        XCTAssertEqual(large.totalMatchingCount, 2)
        XCTAssertEqual(large.totalMatchingBytes, pureLogical + partialLogical)
    }

    // MARK: 4. Large File Scan Summary Consistency Invariant

    func testLargeFileScanProgressSummaryNeverZeroesPopulatedItems() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileA = dir.appendingPathComponent("video-a.mov")
        let fileB = dir.appendingPathComponent("disk-b.img")
        try Data(repeating: 1, count: 600_000).write(to: fileA)
        try Data(repeating: 2, count: 400_000).write(to: fileB)

        let lastProgressLock = OSAllocatedUnfairLock<LargeFileScanProgress?>(initialState: nil)
        let result = DarwinBulkScanner.scanLargeFiles(
            rootPath: dir.path,
            minimumBytes: 250_000,
            onProgress: { progress, _ in
                lastProgressLock.withLock { $0 = progress }
            }
        )

        XCTAssertEqual(result.items.count, 2)
        XCTAssertEqual(result.totalMatchingCount, 2)
        XCTAssertEqual(result.totalMatchingBytes, 1_000_000)
        let finalProgress = try XCTUnwrap(lastProgressLock.withLock { $0 })
        XCTAssertFalse(finalProgress.isRunning)
        XCTAssertEqual(finalProgress.matchingCount, result.totalMatchingCount)
        XCTAssertEqual(finalProgress.matchingBytes, result.totalMatchingBytes)
    }
}

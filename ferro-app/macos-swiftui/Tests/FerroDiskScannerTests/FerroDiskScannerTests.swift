import Darwin
import Foundation
import XCTest
@testable import FerroDiskScanner

final class FerroDiskScannerTests: XCTestCase {
    private func makeTempDir() throws -> URL {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("ferrodisk-scanner-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base
    }

    func testByteFormatMatchesMangoDiskDecimalConvention() {
        XCTAssertEqual(MangoByteFormat.format(0), "0 B")
        XCTAssertEqual(MangoByteFormat.format(999), "999 B")
        XCTAssertEqual(MangoByteFormat.format(1_000), "1.00 KB")
        XCTAssertEqual(MangoByteFormat.format(100 * 1024 * 1024), "105 MB")
        XCTAssertEqual(MangoByteFormat.format(2_000_000_000_000), "2.00 TB")
        XCTAssertEqual(MangoByteFormat.format(551_000_000_000), "551 GB")
        XCTAssertEqual(MangoByteFormat.format(14_800_000_000_000), "14.8 TB")
        XCTAssertEqual(MangoByteFormat.decimalMegabytes(100), 100_000_000)
        XCTAssertEqual(MangoByteFormat.decimalMegabytes(1000), 1_000_000_000)
    }

    func testStatvfsVolumeSpaceMatchesSystemStatvfs() throws {
        var st = statvfs()
        XCTAssertEqual(statvfs("/", &st), 0)
        let expectedTotal = Int64(st.f_blocks) * Int64(st.f_frsize)
        let expectedAvail = Int64(st.f_bavail) * Int64(st.f_frsize)

        let snap = try XCTUnwrap(VolumeSpaceReader.read(atPath: "/"))
        XCTAssertEqual(snap.totalBytes, expectedTotal)
        // Available space can fluctuate slightly between two syscalls on an active disk,
        // so allow a 64 MB window, whereas purgeable-space error was ~10 GB.
        XCTAssertLessThan(abs(snap.availableBytes - expectedAvail), 64 * 1_000_000)
    }

    func testScanPolicyMatchesMangoDiskMacOsRules() {
        XCTAssertTrue(MangoScanPolicy.isDataless(flags: 0x4000_0000))
        XCTAssertFalse(MangoScanPolicy.isDataless(flags: 0))

        // System-critical paths skipped for analysis, largeFiles, duplicateFiles (not cleanup)
        XCTAssertTrue(MangoScanPolicy.shouldSkip(path: "/System/Library", scanRoot: "/", purpose: .analysis))
        XCTAssertFalse(MangoScanPolicy.shouldSkip(path: "/Systematic", scanRoot: "/", purpose: .analysis))
        XCTAssertTrue(MangoScanPolicy.shouldSkip(path: "/Library/Apple", scanRoot: "/", purpose: .analysis))
        XCTAssertTrue(MangoScanPolicy.shouldSkip(path: "/private/var/vm/swapfile0", scanRoot: "/", purpose: .analysis))
        XCTAssertTrue(MangoScanPolicy.shouldSkip(path: "/dev/null", scanRoot: "/", purpose: .analysis))
        XCTAssertFalse(MangoScanPolicy.shouldSkip(path: "/System/Library", scanRoot: "/", purpose: .cleanup))

        // LargeFiles & DuplicateFiles also skip /Library and /Applications
        XCTAssertFalse(MangoScanPolicy.shouldSkip(path: "/Applications/Foo.app", scanRoot: "/", purpose: .analysis))
        XCTAssertTrue(MangoScanPolicy.shouldSkip(path: "/Applications/Foo.app", scanRoot: "/", purpose: .largeFiles))
        XCTAssertFalse(MangoScanPolicy.shouldSkip(path: "/Applications-Backup", scanRoot: "/", purpose: .largeFiles))
        XCTAssertTrue(MangoScanPolicy.shouldSkip(path: "/Library/Caches", scanRoot: "/", purpose: .largeFiles))

        // DuplicateFiles skips protected dirs, volume metadata, managed bundles, and broad transient scopes
        XCTAssertTrue(MangoScanPolicy.shouldSkip(path: "/usr/lib/foo.dylib", scanRoot: "/", purpose: .duplicateFiles))
        XCTAssertTrue(MangoScanPolicy.shouldSkip(path: "/Users/example/Projects/App.app/Contents/MacOS/App", scanRoot: "/Users/example", purpose: .duplicateFiles))
        XCTAssertTrue(MangoScanPolicy.shouldSkip(path: "/Users/example/Library/Caches/a.bin", scanRoot: "/Users/example", purpose: .duplicateFiles))
        XCTAssertFalse(MangoScanPolicy.shouldSkip(path: "/Users/example/Library/Caches/a.bin", scanRoot: "/Users/example/Library", purpose: .duplicateFiles))
    }

    func testSparseFileUsesLogicalSizeNotAllocatedSize() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let sparseURL = dir.appendingPathComponent("sparse.raw")
        let fd = open(sparseURL.path, O_CREAT | O_RDWR | O_TRUNC, 0o644)
        XCTAssertGreaterThanOrEqual(fd, 0)
        // Create a 10 MB sparse file with only 1 byte written at the end (allocated << logical)
        let logicalSize: off_t = 10_000_000
        XCTAssertEqual(lseek(fd, logicalSize - 1, SEEK_SET), logicalSize - 1)
        var byte: UInt8 = 0x42
        XCTAssertEqual(write(fd, &byte, 1), 1)
        close(fd)

        let analysis = DarwinBulkScanner.analyzeDirectory(atPath: dir.path)
        XCTAssertEqual(analysis.totals.bytes, Int64(logicalSize))
        XCTAssertEqual(analysis.totals.fileCount, 1)
        XCTAssertEqual(analysis.children.first?.bytes, Int64(logicalSize))

        let large = DarwinBulkScanner.scanLargeFiles(rootPath: dir.path, minimumBytes: 5_000_000)
        XCTAssertEqual(large.totalMatchingCount, 1)
        XCTAssertEqual(large.totalMatchingBytes, Int64(logicalSize))
        XCTAssertEqual(large.items.first?.bytes, Int64(logicalSize))
    }

    func testSymlinksAndSymlinkLoopsAreSkipped() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let sub = dir.appendingPathComponent("sub", isDirectory: true)
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        let realFile = sub.appendingPathComponent("real.bin")
        try Data(repeating: 1, count: 4096).write(to: realFile)

        // Symlink to file + symlink loop back to parent
        try FileManager.default.createSymbolicLink(
            at: dir.appendingPathComponent("link_to_file"),
            withDestinationURL: realFile
        )
        try FileManager.default.createSymbolicLink(
            at: sub.appendingPathComponent("loop_to_root"),
            withDestinationURL: dir
        )

        let analysis = DarwinBulkScanner.analyzeDirectory(atPath: dir.path)
        XCTAssertEqual(analysis.totals.bytes, 4096)
        XCTAssertEqual(analysis.totals.fileCount, 1)
        XCTAssertEqual(analysis.totals.dirCount, 1) // only "sub"
        XCTAssertEqual(analysis.totals.skippedCount, 2) // 2 symlinks skipped
    }

    func testHiddenFilesAndDotDirectoriesAreIncluded() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let dotDir = dir.appendingPathComponent(".hidden_models", isDirectory: true)
        try FileManager.default.createDirectory(at: dotDir, withIntermediateDirectories: true)
        try Data(repeating: 7, count: 2048).write(to: dotDir.appendingPathComponent("weights.gguf"))
        try Data(repeating: 9, count: 1024).write(to: dir.appendingPathComponent(".env"))

        let analysis = DarwinBulkScanner.analyzeDirectory(atPath: dir.path)
        XCTAssertEqual(analysis.totals.bytes, 3072)
        XCTAssertEqual(analysis.totals.fileCount, 2)
        XCTAssertEqual(analysis.totals.dirCount, 1)

        let large = DarwinBulkScanner.scanLargeFiles(rootPath: dir.path, minimumBytes: 1500)
        XCTAssertEqual(large.totalMatchingCount, 1)
        XCTAssertEqual(large.items.first?.name, "weights.gguf")
    }

    func testLargeFileScanDoesNotCollapsePackages() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        // A .bundle / .app directory containing two 2KB files should NOT be collapsed into a 4KB "file"
        let pkg = dir.appendingPathComponent("Sample.app", isDirectory: true)
        try FileManager.default.createDirectory(at: pkg, withIntermediateDirectories: true)
        try Data(repeating: 1, count: 2000).write(to: pkg.appendingPathComponent("a.bin"))
        try Data(repeating: 2, count: 2000).write(to: pkg.appendingPathComponent("b.bin"))

        let large = DarwinBulkScanner.scanLargeFiles(rootPath: dir.path, minimumBytes: 3000)
        XCTAssertEqual(large.totalMatchingCount, 0)
        XCTAssertTrue(large.items.isEmpty)
    }

    func testZeroEntryCapCountsAllFilesAndDirs() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let subA = dir.appendingPathComponent("a", isDirectory: true)
        let subB = dir.appendingPathComponent("b", isDirectory: true)
        try FileManager.default.createDirectory(at: subA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: subB, withIntermediateDirectories: true)

        let payload = Data(repeating: 0x55, count: 100)
        for i in 0..<600 {
            try payload.write(to: subA.appendingPathComponent("f_\(i).dat"))
        }
        for i in 0..<600 {
            try payload.write(to: subB.appendingPathComponent("g_\(i).dat"))
        }

        let analysis = DarwinBulkScanner.analyzeDirectory(atPath: dir.path)
        XCTAssertEqual(analysis.totals.fileCount, 1200)
        XCTAssertEqual(analysis.totals.dirCount, 2)
        XCTAssertEqual(analysis.totals.bytes, 120_000)
        XCTAssertEqual(analysis.children.count, 2)
        XCTAssertEqual(analysis.children[0].fileCount, 600)
        XCTAssertEqual(analysis.children[1].fileCount, 600)
    }
}

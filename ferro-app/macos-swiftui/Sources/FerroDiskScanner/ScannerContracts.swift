import Foundation

public struct VolumeSpaceSnapshot: Sendable, Equatable {
    public let name: String
    public let mountPoint: String
    public let totalBytes: Int64
    public let availableBytes: Int64
    public var usedBytes: Int64 { max(0, totalBytes - availableBytes) }

    public init(name: String, mountPoint: String, totalBytes: Int64, availableBytes: Int64) {
        self.name = name
        self.mountPoint = mountPoint
        self.totalBytes = totalBytes
        self.availableBytes = availableBytes
    }
}

public enum MangoScanPurpose: Sendable, Equatable {
    case analysis
    case largeFiles
    case duplicateFiles
    case cleanup
}

public struct DirectoryTotals: Sendable, Equatable {
    public var bytes: Int64
    public var fileCount: Int64
    public var dirCount: Int64
    public var skippedCount: Int64

    public init(bytes: Int64 = 0, fileCount: Int64 = 0, dirCount: Int64 = 0, skippedCount: Int64 = 0) {
        self.bytes = bytes
        self.fileCount = fileCount
        self.dirCount = dirCount
        self.skippedCount = skippedCount
    }

    public mutating func merge(_ other: DirectoryTotals) {
        bytes = bytes.addingReportingOverflow(other.bytes).overflow ? Int64.max : bytes + other.bytes
        fileCount += other.fileCount
        dirCount += other.dirCount
        skippedCount += other.skippedCount
    }
}

public struct AnalyzedChildEntry: Sendable, Equatable {
    public let name: String
    public let path: String
    public let bytes: Int64
    public let fileCount: Int64
    public let dirCount: Int64
    public let skippedCount: Int64
    public let isDirectory: Bool

    public init(
        name: String,
        path: String,
        bytes: Int64,
        fileCount: Int64,
        dirCount: Int64,
        skippedCount: Int64,
        isDirectory: Bool
    ) {
        self.name = name
        self.path = path
        self.bytes = bytes
        self.fileCount = fileCount
        self.dirCount = dirCount
        self.skippedCount = skippedCount
        self.isDirectory = isDirectory
    }
}

public struct DirectoryAnalysisResult: Sendable, Equatable {
    public let rootPath: String
    public let totals: DirectoryTotals
    public let children: [AnalyzedChildEntry]

    public init(rootPath: String, totals: DirectoryTotals, children: [AnalyzedChildEntry]) {
        self.rootPath = rootPath
        self.totals = totals
        self.children = children
    }
}

public struct ScannedLargeFile: Sendable, Equatable {
    public let name: String
    public let path: String
    public let bytes: Int64
    public let modifiedAt: Date

    public init(name: String, path: String, bytes: Int64, modifiedAt: Date) {
        self.name = name
        self.path = path
        self.bytes = bytes
        self.modifiedAt = modifiedAt
    }
}

public struct LargeFileScanProgress: Sendable {
    public let filesChecked: Int64
    public let bytesScanned: Int64
    public let matchingCount: Int64
    public let matchingBytes: Int64
    public let elapsedSeconds: Double
    public let currentPath: String
    public let isRunning: Bool

    public init(
        filesChecked: Int64,
        bytesScanned: Int64,
        matchingCount: Int64,
        matchingBytes: Int64,
        elapsedSeconds: Double,
        currentPath: String,
        isRunning: Bool
    ) {
        self.filesChecked = filesChecked
        self.bytesScanned = bytesScanned
        self.matchingCount = matchingCount
        self.matchingBytes = matchingBytes
        self.elapsedSeconds = elapsedSeconds
        self.currentPath = currentPath
        self.isRunning = isRunning
    }
}

public struct LargeFileScanResult: Sendable {
    public let totalMatchingCount: Int64
    public let totalMatchingBytes: Int64
    public let filesChecked: Int64
    public let bytesScanned: Int64
    public let dirCount: Int64
    public let skippedCount: Int64
    public let items: [ScannedLargeFile]

    public init(
        totalMatchingCount: Int64,
        totalMatchingBytes: Int64,
        filesChecked: Int64,
        bytesScanned: Int64,
        dirCount: Int64,
        skippedCount: Int64,
        items: [ScannedLargeFile]
    ) {
        self.totalMatchingCount = totalMatchingCount
        self.totalMatchingBytes = totalMatchingBytes
        self.filesChecked = filesChecked
        self.bytesScanned = bytesScanned
        self.dirCount = dirCount
        self.skippedCount = skippedCount
        self.items = items
    }
}

public struct DuplicateCandidateFile: Sendable, Equatable {
    public let path: String
    public let bytes: Int64
    public let modifiedAt: Date

    public init(path: String, bytes: Int64, modifiedAt: Date) {
        self.path = path
        self.bytes = bytes
        self.modifiedAt = modifiedAt
    }
}

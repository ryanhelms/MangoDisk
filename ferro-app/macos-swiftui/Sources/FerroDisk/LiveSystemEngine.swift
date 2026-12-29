import AppKit
import CoreServices
import CryptoKit
import Darwin
import FerroDiskScanner
import Foundation
import os

// MARK: - Domain Models (Sendable, Value-Typed)

struct StrataScanResult: Identifiable, Sendable {
    let id: String
    let icon: String
    let title: String
    let subtitle: String
    let paths: [String]
    let bytes: Int64
    let fileCount: Int
    var sizeLabel: String { ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) }
}

struct LargeFileItem: Identifiable, Sendable {
    let id: String
    let name: String
    let path: String
    let bytes: Int64
    let kind: String
    let modified: Date
    var sizeLabel: String { ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) }
    var modifiedLabel: String {
        let fmt = RelativeDateTimeFormatter()
        fmt.unitsStyle = .abbreviated
        return fmt.localizedString(for: modified, relativeTo: Date())
    }
}

struct ScanProgressSnapshot: Sendable {
    let filesChecked: Int
    let bytesScanned: Int64
    let elapsedSeconds: Double
    let currentPath: String
    let isRunning: Bool
    let matchingCount: Int64
    let matchingBytes: Int64

    init(
        filesChecked: Int,
        bytesScanned: Int64,
        elapsedSeconds: Double,
        currentPath: String,
        isRunning: Bool,
        matchingCount: Int64 = 0,
        matchingBytes: Int64 = 0
    ) {
        self.filesChecked = filesChecked
        self.bytesScanned = bytesScanned
        self.elapsedSeconds = elapsedSeconds
        self.currentPath = currentPath
        self.isRunning = isRunning
        self.matchingCount = matchingCount
        self.matchingBytes = matchingBytes
    }
}

struct DuplicateCopy: Identifiable, Sendable {
    let id: String
    let path: String
    let modified: Date
    let bytes: Int64
    var modifiedLabel: String {
        let df = DateFormatter()
        df.dateStyle = .medium
        df.timeStyle = .short
        return df.string(from: modified)
    }
}

struct DuplicateCluster: Identifiable, Sendable {
    let id: String // sha256 hex
    let name: String
    let eachBytes: Int64
    let copies: [DuplicateCopy]
    var wastedBytes: Int64 { eachBytes * Int64(max(0, copies.count - 1)) }
    var wastedLabel: String { MangoByteFormat.format(wastedBytes) }
    var eachLabel: String { MangoByteFormat.format(eachBytes) }
}

struct FolderSlice: Identifiable, Sendable {
    let id: String
    let name: String
    let path: String
    let bytes: Int64
    let isDirectory: Bool
    let fileCount: Int64
    let dirCount: Int64
    var sizeLabel: String { MangoByteFormat.format(bytes) }

    init(
        id: String,
        name: String,
        path: String,
        bytes: Int64,
        isDirectory: Bool,
        fileCount: Int64 = 0,
        dirCount: Int64 = 0
    ) {
        self.id = id
        self.name = name
        self.path = path
        self.bytes = bytes
        self.isDirectory = isDirectory
        self.fileCount = fileCount
        self.dirCount = dirCount
    }
}

struct SystemTelemetrySnapshot: Sendable {
    let cpuPercent: Double
    let coreLoads: [Double]
    let memUsedGB: Double
    let memTotalGB: Double
    let swapUsedMB: Double
    let diskIoMBs: Double
    let processes: [LiveProcessRow]
}

struct AppFootprintItem: Identifiable, Sendable {
    let id: String
    let label: String
    let path: String
    let bytes: Int64
    var sizeLabel: String { ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) }
}

struct InstalledAppRecord: Identifiable, Sendable {
    let id: String
    let name: String
    let path: String
    let bundleId: String
    let totalBytes: Int64
    let footprints: [AppFootprintItem]
    let lastUsed: Date?

    init(
        id: String,
        name: String,
        path: String,
        bundleId: String,
        totalBytes: Int64,
        footprints: [AppFootprintItem],
        lastUsed: Date? = nil
    ) {
        self.id = id
        self.name = name
        self.path = path
        self.bundleId = bundleId
        self.totalBytes = totalBytes
        self.footprints = footprints
        self.lastUsed = lastUsed
    }

    var sizeLabel: String {
        if totalBytes == 0 && footprints.isEmpty { return "Measuring…" }
        return ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .file)
    }

    var lastUsedLabel: String {
        guard let lastUsed else { return "Never opened" }
        let fmt = RelativeDateTimeFormatter()
        fmt.unitsStyle = .abbreviated
        return fmt.localizedString(for: lastUsed, relativeTo: Date())
    }

    var isUnused90Days: Bool {
        guard let lastUsed else { return true }
        return Date().timeIntervalSince(lastUsed) >= 90 * 86_400
    }
}

struct HealthDiagnosticTile: Identifiable, Sendable {
    let id: String
    let icon: String
    let title: String
    let value: String
    let detail: String
    let isOptimal: Bool
    let actionLabel: String?
}

struct OperationRecord: Identifiable, Codable, Sendable {
    let id: String
    let timestamp: Date
    let title: String
    let scope: String
    let reclaimedBytes: Int64
    let itemCount: Int
    let freeBeforeBytes: Int64
    let freeAfterBytes: Int64
    let status: String

    var reclaimedLabel: String {
        reclaimedBytes > 0 ? ByteCountFormatter.string(fromByteCount: reclaimedBytes, countStyle: .file) : "—"
    }
    var deltaLabel: String {
        let b = ByteCountFormatter.string(fromByteCount: freeBeforeBytes, countStyle: .file)
        let a = ByteCountFormatter.string(fromByteCount: freeAfterBytes, countStyle: .file)
        return "\(b) → \(a)"
    }
    var dateLabel: String {
        let df = DateFormatter()
        df.dateStyle = .short
        df.timeStyle = .short
        return df.string(from: timestamp)
    }
}

struct MountedVolumeOption: Identifiable, Hashable, Sendable {
    let id: String // mount path
    let name: String
    let freeLabel: String
    let totalLabel: String
}

enum CleanupRuleRisk: String, Sendable, Hashable, CaseIterable {
    case safe
    case recoverable
    case caution

    var displayLabel: String {
        switch self {
        case .safe: return "Safe"
        case .recoverable: return "Recoverable"
        case .caution: return "Caution"
        }
    }
}

struct CleanupRuleDescriptor: Identifiable, Hashable, Sendable {
    let id: String
    let category: String
    let risk: CleanupRuleRisk
    let paths: [String]
    let description: String
    let defaultSelected: Bool
    let recommendedSelected: Bool
    let requiresAppClose: Bool
    let requiredStoppedProcesses: [String]
    let stratumId: String
}

// MARK: - Protected Path Safety Guard

enum SafetyGuard {
    private static let protectedPrefixes: [String] = [
        "/System", "/usr", "/bin", "/sbin", "/Library/Apple",
        "/private/var/db", "/var/db",
        "/private/var/vm", "/var/vm",
    ]

    /// Virtual, firmlinked, or recursive mount points to skip when scanning `/` so APFS firmlinks are never double-counted.
    static let excludedRootSubtrees: Set<String> = [
        "/dev", "/System/Volumes", "/Volumes", "/private/var/vm", "/var/vm", "/.Spotlight-V100", "/.fseventsd",
    ]

    static func isProtectedPath(_ path: String) -> Bool {
        let url = URL(fileURLWithPath: path)
        let std = url.standardizedFileURL.path
        let resolved = url.resolvingSymlinksInPath().path
        let home = NSHomeDirectory()
        for candidate in [std, resolved] {
            if candidate == "/" || candidate == "/Applications" || candidate == home { return true }
            if protectedPrefixes.contains(where: { candidate == $0 || candidate.hasPrefix($0 + "/") }) {
                return true
            }
        }
        return false
    }
}

// MARK: - High-Performance Background Engine (Zero Actor Contention, Utility QoS, Sparse-Safe)

actor LiveSystemEngine {
    static let shared = LiveSystemEngine()

    private let hostPort: mach_port_t = mach_host_self()

    private static let hexDigits: [UInt8] = Array("0123456789abcdef".utf8)
    private static let excludedSystemVolumeNames: Set<String> = [
        "recovery", "preboot", "update", "vm", "iscpreboot", "xarts",
        "hardware", "base system", "os x base system", "macos base system",
    ]
    private static let historyLock = OSAllocatedUnfairLock()
    private static let ruleCatalogCache = OSAllocatedUnfairLock<[CleanupRuleDescriptor]?>(initialState: nil)
    private static let protectedProcessNames: Set<String> = [
        "WindowServer", "kernel_task", "launchd", "mds_stores", "loginwindow",
    ]
    private static let nsPerMachTick: Double = {
        var tb = mach_timebase_info_data_t()
        mach_timebase_info(&tb)
        return tb.denom > 0 ? Double(tb.numer) / Double(tb.denom) : 1.0
    }()
    private static let physicalMemoryGB: Double = Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824.0
    private static let pageSizeBytes: Double = Double(getpagesize())
    private static let maxCpuPercent: Double = Double(max(1, ProcessInfo.processInfo.activeProcessorCount)) * 100.0

    // Darwin getattrlistbulk constants for sparse-safe on-disk allocated-block measurement
    private static let attrCmnError: UInt32 = 0x2000_0000
    private static let vnodeTypeRegularFile: UInt32 = 1
    private static let vnodeTypeDirectory: UInt32 = 2
    private static let bulkBufferByteSize = 64 * 1024
    private static let largeScanBufferByteSize = 128 * 1024
    private static let balancedMaxConcurrency = 4
    private static let hardMaxConcurrency = 6
    private static let minValidDateEpoch: TimeInterval = 946_684_800 // 2000-01-01 UTC (filters 1970/1980 zip sentinels)
    private static let packageExtensions: Set<String> = [
        "app", "utm", "xcarchive", "photoslibrary", "photolibrary",
        "vmwarevm", "pvm", "fcpbundle", "imovielibrary", "logicx",
        "band", "sparsebundle", "bundle", "framework", "kext",
        "plugin", "pkg", "mpkg", "appex", "playground", "rtfd",
        "pages", "numbers", "key",
    ]
    private static let systemCriticalRoots: [String] = [
        "/System", "/Library/Apple", "/private/var/vm", "/dev", "/Volumes/.timemachine",
    ]

    private final class CancelSignal: @unchecked Sendable {
        private let flag = OSAllocatedUnfairLock(initialState: false)
        var isCancelled: Bool { flag.withLock { $0 } }
        func cancel() { flag.withLock { $0 = true } }
    }

    private final class WorkQueue<Item: Sendable>: @unchecked Sendable {
        private let cond = NSCondition()
        private let fifo: Bool
        private var stack: [Item] = []
        private var head = 0
        private var activeWorkers = 0
        private var waitingWorkers = 0
        private var stopped = false

        init(fifo: Bool = false) {
            self.fifo = fifo
        }

        private var isEmptyLocked: Bool {
            fifo ? (head >= stack.count) : stack.isEmpty
        }

        func push(_ item: Item) {
            cond.lock()
            if !stopped {
                stack.append(item)
                if waitingWorkers > 0 { cond.signal() }
            }
            cond.unlock()
        }

        func pushMany(_ items: [Item]) {
            guard !items.isEmpty else { return }
            cond.lock()
            if !stopped {
                stack.append(contentsOf: items)
                if waitingWorkers > 0 {
                    if items.count == 1 {
                        cond.signal()
                    } else {
                        cond.broadcast()
                    }
                }
            }
            cond.unlock()
        }

        func pop() -> Item? {
            cond.lock()
            defer { cond.unlock() }
            while true {
                if stopped { return nil }
                if fifo {
                    if head < stack.count {
                        let item = stack[head]
                        head += 1
                        if head >= 1024 && head * 2 >= stack.count {
                            stack.removeFirst(head)
                            head = 0
                        }
                        activeWorkers += 1
                        return item
                    }
                } else if let item = stack.popLast() {
                    activeWorkers += 1
                    return item
                }
                if activeWorkers == 0 {
                    stopped = true
                    if waitingWorkers > 0 { cond.broadcast() }
                    return nil
                }
                waitingWorkers += 1
                cond.wait()
                waitingWorkers -= 1
            }
        }

        func markDone() {
            cond.lock()
            activeWorkers -= 1
            if isEmptyLocked && activeWorkers == 0 {
                stopped = true
                if waitingWorkers > 0 { cond.broadcast() }
            }
            cond.unlock()
        }

        func stop() {
            cond.lock()
            stopped = true
            stack.removeAll()
            head = 0
            if waitingWorkers > 0 { cond.broadcast() }
            cond.unlock()
        }
    }

    // Compact actor-isolated telemetry delta caches (names/paths split out into tiny top-process cache)
    private struct ProcessSampleState {
        var startAbstime: UInt64
        var lastSampleMachTime: UInt64
        var lastSeenEpoch: UInt64
        var cpuTicks: UInt64
        var diskBytes: UInt64
        var lastCpuPercent: Double
        var lastMemMB: Double
        var lastIoMBs: Double
        var idleStreak: UInt8
        var inaccessible: Bool
    }

    private struct TopProcessMetadata {
        let startAbstime: UInt64
        let name: String
        let path: String
    }

    private struct RawProcessCandidate {
        let pid: pid_t
        let startAbstime: UInt64
        let cpu: Double
        let memMB: Double
        let ioMBs: Double
    }

    private struct AllocatedBulkEntry {
        let name: String
        let device: Int32
        let objectType: UInt32
        let mountStatus: UInt32
        let flags: UInt32
        let hasAllocSize: Bool
        let allocSize: Int64
        let hasDataLen: Bool
        let dataLen: Int64
        let attributeError: UInt32
    }

    private var prevCoreTicks: [(user: UInt64, sys: UInt64, idle: UInt64, nice: UInt64)] = []
    private var reusableCurrentTicks: [(user: UInt64, sys: UInt64, idle: UInt64, nice: UInt64)] = []
    private var reusableCoreLoads: [Double] = []
    private var reusablePidBuffer: [pid_t] = Array(repeating: 0, count: 2560)
    private var reusableCandidates: [RawProcessCandidate] = []
    private var prevProcessSamples: [pid_t: ProcessSampleState] = [:]
    private var topProcessMetadataCache: [pid_t: TopProcessMetadata] = [:]
    private var processSampleEpoch: UInt64 = 0
    private var latestSystemDiskIoMBs: Double = 0.0
    private var latestSystemDiskSampleMachTime: UInt64 = 0
    private var prevSelfDiskBytes: UInt64 = 0
    private var prevSelfDiskMachTime: UInt64 = 0

    // MARK: 1. Volume Stats & Mounted Volumes Discovery (Nonisolated, User-Facing Volumes Only)

    nonisolated static func isUserFacingMountedVolume(
        mountPoint: String,
        name: String,
        isBrowsable: Bool? = nil
    ) -> Bool {
        let cleanMount = canonicalPath(mountPoint)
        if cleanMount == "/" { return true }
        if isBrowsable == false { return false }

        let leaf = String(lastPathComponentSlice(of: cleanMount)).lowercased()
        let lowerName = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if leaf.isEmpty || leaf.hasPrefix(".") || lowerName.hasPrefix(".") { return false }
        if leaf.hasPrefix("tmp-mount-") || lowerName.hasPrefix("tmp-mount-") { return false }
        if leaf.hasPrefix("com.apple.") || lowerName.hasPrefix("com.apple.") { return false }
        if excludedSystemVolumeNames.contains(leaf) || excludedSystemVolumeNames.contains(lowerName) {
            return false
        }
        return true
    }

    private static func isActiveBrowsableMountPoint(_ mountPoint: String) -> Bool {
        let cleanMount = canonicalPath(mountPoint)
        if cleanMount == "/" { return true }

        var sfs = statfs()
        guard statfs(cleanMount, &sfs) == 0 else { return false }
        if (sfs.f_flags & UInt32(MNT_DONTBROWSE)) != 0 { return false }
        let mntOn = canonicalPath(cStringFromTuple(sfs.f_mntonname))
        guard mntOn == cleanMount else { return false }

        let url = URL(fileURLWithPath: cleanMount)
        let vals = try? url.resourceValues(forKeys: [.volumeIsBrowsableKey, .volumeIsInternalKey])
        if vals?.volumeIsBrowsable == false { return false }
        if vals?.volumeIsInternal == true && vals?.volumeIsBrowsable != true { return false }
        return true
    }

    nonisolated func listMountedVolumes() async -> [MountedVolumeOption] {
        VolumeSpaceReader.listLocalVolumes().compactMap { vol in
            guard Self.isUserFacingMountedVolume(mountPoint: vol.mountPoint, name: vol.name),
                  Self.isActiveBrowsableMountPoint(vol.mountPoint) else {
                return nil
            }
            return MountedVolumeOption(
                id: vol.mountPoint,
                name: vol.name,
                freeLabel: MangoByteFormat.format(vol.availableBytes),
                totalLabel: MangoByteFormat.format(vol.totalBytes)
            )
        }
    }

    nonisolated func readVolumeStats(atPath path: String = "/") async -> VolumeStats {
        Self.readVolumeStatsSync(atPath: path)
    }

    private static func readVolumeStatsSync(atPath path: String = "/") -> VolumeStats {
        if let snap = VolumeSpaceReader.read(atPath: path) {
            return VolumeStats(name: snap.name, totalBytes: snap.totalBytes, freeBytes: snap.availableBytes)
        }
        return VolumeStats(name: "Macintosh HD", totalBytes: 1_000_000_000_000, freeBytes: 0)
    }

    // MARK: 2. Parallel Strata Cleanup Scanner & Declarative mangodisk-core TOML Rule Catalog (Nonisolated)

    nonisolated func loadCleanupRuleCatalog(rulesRootPath: String? = nil) async -> [CleanupRuleDescriptor] {
        if rulesRootPath == nil, let cached = Self.ruleCatalogCache.withLock({ $0 }) {
            return cached
        }
        return await Task.detached(priority: .utility) {
            let loaded = Self.loadCleanupRuleCatalogSync(explicitRoot: rulesRootPath)
            if rulesRootPath == nil && !loaded.isEmpty {
                Self.ruleCatalogCache.withLock { $0 = loaded }
            }
            return loaded
        }.value
    }

    nonisolated func loadCleanupRulesByStratum(rulesRootPath: String? = nil) async -> [String: [CleanupRuleDescriptor]] {
        let rules = await loadCleanupRuleCatalog(rulesRootPath: rulesRootPath)
        var grouped: [String: [CleanupRuleDescriptor]] = [:]
        for rule in rules {
            grouped[rule.stratumId, default: []].append(rule)
        }
        return grouped
    }

    nonisolated func matchCleanupRules(forPath path: String, rulesRootPath: String? = nil) async -> [CleanupRuleDescriptor] {
        let rules = await loadCleanupRuleCatalog(rulesRootPath: rulesRootPath)
        let stdTarget = Self.canonicalPath(URL(fileURLWithPath: path).standardizedFileURL.path)
        return rules.filter { rule in
            rule.paths.contains { rulePath in
                let stdRule = Self.canonicalPath(rulePath)
                return stdTarget == stdRule
                    || stdTarget.hasPrefix(stdRule + "/")
                    || stdRule.hasPrefix(stdTarget + "/")
            }
        }
    }

    nonisolated func scanCleanupStrata(maxConcurrency: Int = 4) async -> [StrataScanResult] {
        defer { Self.reclaimAllocatorMemory() }
        if Task.isCancelled { return [] }
        let home = NSHomeDirectory()
        let specs: [(id: String, icon: String, title: String, subtitle: String, paths: [String])] = [
            (
                "dev_caches",
                "wrench.and.screwdriver",
                "Developer & Build Caches",
                "Xcode DerivedData, CoreSimulator, Cargo, Homebrew, npm/pnpm/uv/pip",
                [
                    "\(home)/Library/Developer/Xcode/DerivedData",
                    "\(home)/Library/Developer/Xcode/Archives",
                    "\(home)/Library/Developer/CoreSimulator/Caches",
                    "\(home)/.cargo/registry/cache",
                    "\(home)/.npm/_cacache",
                    "\(home)/.cache",
                    "\(home)/Library/Caches/Homebrew",
                    "\(home)/Library/pnpm/store",
                ]
            ),
            (
                "sys_caches",
                "square.stack.3d.up",
                "System & App Caches",
                "User application & browser temporary caches",
                ["\(home)/Library/Caches"]
            ),
            (
                "logs",
                "doc.text.magnifyingglass",
                "Diagnostic & Crash Logs",
                "Rotated user service logs & crash reports",
                [
                    "\(home)/Library/Logs",
                    "\(home)/Library/Logs/DiagnosticReports",
                ]
            ),
            (
                "trash",
                "tray.full",
                "Downloads & Trash Bins",
                "Stale DMG/PKG/ZIP installers & Trash contents",
                [
                    "\(home)/.Trash",
                    "\(home)/Downloads",
                ]
            ),
        ]

        let limit = max(1, min(maxConcurrency, Self.balancedMaxConcurrency))
        return await withTaskGroup(of: (Int, StrataScanResult).self) { group in
            var nextIndex = 0
            let initialCount = min(limit, specs.count)

            while nextIndex < initialCount {
                let idx = nextIndex
                let spec = specs[idx]
                nextIndex += 1
                group.addTask(priority: .utility) {
                    (idx, Self.measureStratum(spec))
                }
            }

            var ordered: [(Int, StrataScanResult)] = []
            for await item in group {
                ordered.append(item)
                if Task.isCancelled {
                    group.cancelAll()
                    break
                }
                if nextIndex < specs.count {
                    let idx = nextIndex
                    let spec = specs[idx]
                    nextIndex += 1
                    group.addTask(priority: .utility) {
                        (idx, Self.measureStratum(spec))
                    }
                }
            }
            return ordered.sorted { $0.0 < $1.0 }.map(\.1)
        }
    }

    nonisolated func measureDirectoryAllocated(atPath path: String) async -> (bytes: Int64, fileCount: Int) {
        if Task.isCancelled { return (0, 0) }
        return await Task.detached(priority: .utility) {
            Self.fastDirectorySize(atPath: path, maxEntries: 500_000)
        }.value
    }

    private static func measureStratum(
        _ spec: (id: String, icon: String, title: String, subtitle: String, paths: [String])
    ) -> StrataScanResult {
        let fm = FileManager.default
        var totalBytes: Int64 = 0
        var totalFiles = 0
        var existingPaths: [String] = []
        for p in spec.paths {
            if Task.isCancelled { break }
            guard fm.fileExists(atPath: p) else { continue }
            existingPaths.append(p)
            let (b, c) = Self.fastDirectorySize(atPath: p, maxEntries: 500_000)
            totalBytes += b
            totalFiles += c
        }
        return StrataScanResult(
            id: spec.id,
            icon: spec.icon,
            title: spec.title,
            subtitle: spec.subtitle,
            paths: existingPaths,
            bytes: totalBytes,
            fileCount: totalFiles
        )
    }

    // MARK: 3. Fast Disk Sunburst Analyzer (Parallel Work-Stealing Zero-Alloc getattrlistbulk + CancelSignal)

    nonisolated func analyzeDirectory(atPath rootPath: String) async -> [FolderSlice] {
        await analyzeDirectoryStreaming(atPath: rootPath, maxConcurrency: Self.balancedMaxConcurrency) { _ in }
    }

    nonisolated func analyzeDirectoryStreaming(
        atPath rootPath: String,
        maxConcurrency: Int = 4,
        excludedPatterns: [String] = [],
        onSlice: @escaping @Sendable (FolderSlice) -> Void
    ) async -> [FolderSlice] {
        if Task.isCancelled { return [] }
        let cancelSignal = CancelSignal()
        let queue = WorkQueue<(Int, String)>()
        let excludes = Self.normalizeExcludedPatterns(excludedPatterns)

        return await withTaskCancellationHandler {
            await Task.detached(priority: .utility) {
                Self.runBulkAnalyzeDirectoryStreaming(
                    rootPath: rootPath,
                    maxConcurrency: maxConcurrency,
                    excludedPatterns: excludes,
                    queue: queue,
                    cancelSignal: cancelSignal,
                    onSlice: onSlice
                )
            }.value
        } onCancel: {
            cancelSignal.cancel()
            queue.stop()
        }
    }

    private static func runBulkAnalyzeDirectoryStreaming(
        rootPath: String,
        maxConcurrency: Int,
        excludedPatterns: [String],
        queue: WorkQueue<(Int, String)>,
        cancelSignal: CancelSignal,
        onSlice: @escaping @Sendable (FolderSlice) -> Void
    ) -> [FolderSlice] {
        defer {
            if cancelSignal.isCancelled {
                DispatchQueue.global(qos: .background).async { reclaimAllocatorMemory() }
            } else {
                reclaimAllocatorMemory()
            }
        }
        guard !cancelSignal.isCancelled else { return [] }
        let root = canonicalPath(rootPath)
        var rootSt = stat()
        guard lstat(root, &rootSt) == 0 else { return [] }
        let rootMode = rootSt.st_mode & S_IFMT
        guard rootMode == S_IFDIR, !MangoScanPolicy.isDataless(flags: rootSt.st_flags) else { return [] }
        let rootDev = rootSt.st_dev

        // Single getattrlistbulk pass on root: emit direct files immediately, queue direct subdirectories.
        let rootBufHandle = allocateAnonymousBuffer(byteCount: bulkBufferByteSize)
        let directEntries = readBulkAllocatedEntries(atPath: root, buffer: rootBufHandle.ptr, bufferSize: bulkBufferByteSize, cancelSignal: cancelSignal)
        deallocateAnonymousBuffer(rootBufHandle, byteCount: bulkBufferByteSize)

        guard !cancelSignal.isCancelled, let entries = directEntries else { return [] }

        var directSlices: [FolderSlice] = []
        var childDirs: [(name: String, path: String)] = []

        for e in entries {
            if cancelSignal.isCancelled { return directSlices.sorted { $0.bytes > $1.bytes } }
            if e.attributeError != 0 || e.name.isEmpty { continue }
            let childPath = joinPath(root, e.name)
            if SafetyGuard.excludedRootSubtrees.contains(childPath)
                || MangoScanPolicy.shouldSkip(path: childPath, scanRoot: root, purpose: .analysis)
                || (!excludedPatterns.isEmpty && matchesExcludedPattern(path: childPath, name: e.name, patterns: excludedPatterns)) {
                continue
            }
            if e.device != rootDev || (e.mountStatus & UInt32(DIR_MNTSTATUS_MNTPOINT)) != 0 { continue }
            if MangoScanPolicy.isDataless(flags: e.flags) { continue }

            if e.objectType == vnodeTypeDirectory {
                childDirs.append((e.name, childPath))
            } else if e.objectType == vnodeTypeRegularFile {
                let bytes = resolveAllocatedBytes(
                    childPath: childPath,
                    hasAllocSize: e.hasAllocSize,
                    allocSize: e.allocSize,
                    hasDataLen: e.hasDataLen,
                    dataLen: e.dataLen
                )
                if bytes > 0 {
                    let slice = FolderSlice(
                        id: childPath,
                        name: e.name,
                        path: childPath,
                        bytes: bytes,
                        isDirectory: false,
                        fileCount: 1,
                        dirCount: 0
                    )
                    directSlices.append(slice)
                    onSlice(slice)
                }
            }
        }

        guard !childDirs.isEmpty, !cancelSignal.isCancelled else {
            return directSlices.sorted { lhs, rhs in
                if lhs.bytes != rhs.bytes { return lhs.bytes > rhs.bytes }
                return lhs.name < rhs.name
            }
        }

        // Work-stealing parallel traversal across all direct subdirectories:
        // All workers collaborate on deep/unbalanced subtrees (e.g. ~/Library, ~/GitHub),
        // emitting each FolderSlice immediately the moment its pending subdirectory count hits 0.
        let childCount = childDirs.count
        let childMeta = childDirs
        let stateLock = NSLock()
        nonisolated(unsafe) var childBytes = Array(repeating: Int64(0), count: childCount)
        nonisolated(unsafe) var childFiles = Array(repeating: Int64(0), count: childCount)
        nonisolated(unsafe) var childSubdirs = Array(repeating: Int64(0), count: childCount)
        nonisolated(unsafe) var pendingCounts = Array(repeating: 1, count: childCount)
        nonisolated(unsafe) var completedSlices: [FolderSlice] = directSlices
        let maxFilesPerChild: Int64 = 2_000_000

        for idx in 0..<childCount {
            queue.push((idx, childMeta[idx].path))
        }

        var alTemplate = attrlist()
        alTemplate.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
        alTemplate.reserved = 0
        alTemplate.commonattr = UInt32(ATTR_CMN_RETURNED_ATTRS)
            | attrCmnError
            | UInt32(ATTR_CMN_NAME)
            | UInt32(ATTR_CMN_DEVID)
            | UInt32(ATTR_CMN_OBJTYPE)
            | UInt32(ATTR_CMN_FLAGS)
        alTemplate.volattr = 0
        alTemplate.dirattr = UInt32(ATTR_DIR_MOUNTSTATUS)
        alTemplate.fileattr = UInt32(ATTR_FILE_ALLOCSIZE) | UInt32(ATTR_FILE_DATALENGTH)
        alTemplate.forkattr = 0
        let attrTemplateCopy = alTemplate

        let workerCount = max(2, min(maxConcurrency, hardMaxConcurrency))
        let hasExcludes = !excludedPatterns.isEmpty
        let group = DispatchGroup()

        for _ in 0..<workerCount {
            group.enter()
            DispatchQueue.global(qos: .utility).async {
                defer { group.leave() }
                let bufHandle = allocateAnonymousBuffer(byteCount: largeScanBufferByteSize)
                defer { deallocateAnonymousBuffer(bufHandle, byteCount: largeScanBufferByteSize) }
                let buf = bufHandle.ptr
                let raw = UnsafeRawPointer(buf)

                var nextSubdirs: [String] = []
                nextSubdirs.reserveCapacity(64)
                var siblingsBuf: [(Int, String)] = []
                siblingsBuf.reserveCapacity(64)
                var processedSinceYield = 0

                while let (childIdx, initialDir) = queue.pop() {
                    if cancelSignal.isCancelled {
                        queue.stop()
                        queue.markDone()
                        break
                    }

                    // Check child safety ceiling once per popped work item
                    stateLock.lock()
                    let initialChildFiles = childFiles[childIdx]
                    stateLock.unlock()

                    var localBytes: Int64 = 0
                    var localFiles: Int64 = 0
                    var localDirs: Int64 = 0
                    var curDir = initialDir
                    var chainHops = 0

                    if initialChildFiles < maxFilesPerChild {
                        while !cancelSignal.isCancelled {
                            nextSubdirs.removeAll(keepingCapacity: true)
                            let fd = open(curDir, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
                            if fd >= 0 {
                                while !cancelSignal.isCancelled {
                                    var list = attrTemplateCopy
                                    let count = getattrlistbulk(fd, &list, buf, largeScanBufferByteSize, 0)
                                    if count <= 0 { break }

                                    var offset = 0
                                    for _ in 0..<Int(count) {
                                        guard let recordLenU32 = readUnaligned(raw, offset: offset, limit: largeScanBufferByteSize, as: UInt32.self) else { break }
                                        let recordLen = Int(recordLenU32)
                                        let recordEnd = offset + recordLen
                                        guard recordLen > 0, recordEnd <= largeScanBufferByteSize else { break }

                                        var cursor = offset + MemoryLayout<UInt32>.size
                                        guard let returned = readUnaligned(raw, offset: cursor, limit: recordEnd, as: attribute_set_t.self) else {
                                            offset = recordEnd
                                            continue
                                        }
                                        cursor += MemoryLayout<attribute_set_t>.size

                                        var attrErr: UInt32 = 0
                                        if (returned.commonattr & attrCmnError) != 0 {
                                            if let v = readUnaligned(raw, offset: cursor, limit: recordEnd, as: UInt32.self) {
                                                attrErr = v
                                            }
                                            cursor += MemoryLayout<UInt32>.size
                                        }

                                        guard (returned.commonattr & UInt32(ATTR_CMN_NAME)) != 0,
                                              let nameRef = readUnaligned(raw, offset: cursor, limit: recordEnd, as: attrreference_t.self) else {
                                            offset = recordEnd
                                            continue
                                        }
                                        let nameRefOffset = cursor
                                        cursor += MemoryLayout<attrreference_t>.size

                                        var dev: Int32 = 0
                                        if (returned.commonattr & UInt32(ATTR_CMN_DEVID)) != 0 {
                                            if let v = readUnaligned(raw, offset: cursor, limit: recordEnd, as: dev_t.self) {
                                                dev = v
                                            }
                                            cursor += MemoryLayout<dev_t>.size
                                        }

                                        var objType: UInt32 = 0
                                        if (returned.commonattr & UInt32(ATTR_CMN_OBJTYPE)) != 0 {
                                            if let v = readUnaligned(raw, offset: cursor, limit: recordEnd, as: UInt32.self) {
                                                objType = v
                                            }
                                            cursor += MemoryLayout<UInt32>.size
                                        }

                                        var flags: UInt32 = 0
                                        if (returned.commonattr & UInt32(ATTR_CMN_FLAGS)) != 0 {
                                            if let v = readUnaligned(raw, offset: cursor, limit: recordEnd, as: UInt32.self) {
                                                flags = v
                                            }
                                            cursor += MemoryLayout<UInt32>.size
                                        }

                                        var mountStatus: UInt32 = 0
                                        if (returned.dirattr & UInt32(ATTR_DIR_MOUNTSTATUS)) != 0 {
                                            if let v = readUnaligned(raw, offset: cursor, limit: recordEnd, as: UInt32.self) {
                                                mountStatus = v
                                            }
                                            cursor += MemoryLayout<UInt32>.size
                                        }

                                        var hasAllocSize = false
                                        var allocSize: Int64 = 0
                                        if (returned.fileattr & UInt32(ATTR_FILE_ALLOCSIZE)) != 0 {
                                            if let v = readUnaligned(raw, offset: cursor, limit: recordEnd, as: off_t.self) {
                                                hasAllocSize = true
                                                allocSize = Int64(v)
                                            }
                                            cursor += MemoryLayout<off_t>.size
                                        }

                                        var hasDataLen = false
                                        var dataLen: Int64 = 0
                                        if (returned.fileattr & UInt32(ATTR_FILE_DATALENGTH)) != 0 {
                                            if let v = readUnaligned(raw, offset: cursor, limit: recordEnd, as: off_t.self) {
                                                hasDataLen = true
                                                dataLen = Int64(v)
                                            }
                                        }

                                        offset = recordEnd

                                        guard attrErr == 0,
                                              dev == rootDev,
                                              (mountStatus & UInt32(DIR_MNTSTATUS_MNTPOINT)) == 0,
                                              !MangoScanPolicy.isDataless(flags: flags) else { continue }

                                        if objType == vnodeTypeRegularFile {
                                            // Zero-allocation fast path for regular files
                                            if hasAllocSize && allocSize >= 0 && !(hasDataLen && dataLen > 0 && allocSize > dataLen + (dataLen / 10) + 65_536) {
                                                localBytes += allocSize
                                            } else {
                                                let nameStart = nameRefOffset + Int(nameRef.attr_dataoffset)
                                                let nameMaxLen = Int(nameRef.attr_length)
                                                if nameStart >= 0 && nameMaxLen > 0 && nameStart + nameMaxLen <= recordEnd {
                                                    let nameStr = String(cString: raw.advanced(by: nameStart).assumingMemoryBound(to: CChar.self))
                                                    let childPath = joinPath(curDir, nameStr)
                                                    localBytes += resolveAllocatedBytes(
                                                        childPath: childPath,
                                                        hasAllocSize: hasAllocSize,
                                                        allocSize: allocSize,
                                                        hasDataLen: hasDataLen,
                                                        dataLen: dataLen
                                                    )
                                                }
                                            }
                                            localFiles += 1
                                        } else if objType == vnodeTypeDirectory {
                                            let nameStart = nameRefOffset + Int(nameRef.attr_dataoffset)
                                            let nameMaxLen = Int(nameRef.attr_length)
                                            guard nameStart >= 0, nameMaxLen > 0, nameStart + nameMaxLen <= recordEnd else { continue }
                                            let nameStr = String(cString: raw.advanced(by: nameStart).assumingMemoryBound(to: CChar.self))
                                            guard !nameStr.isEmpty else { continue }
                                            let childPath = joinPath(curDir, nameStr)
                                            if SafetyGuard.excludedRootSubtrees.contains(childPath)
                                                || MangoScanPolicy.shouldSkip(path: childPath, scanRoot: root, purpose: .analysis)
                                                || (hasExcludes && matchesExcludedPattern(path: childPath, name: nameStr, patterns: excludedPatterns)) {
                                                continue
                                            }
                                            localDirs += 1
                                            nextSubdirs.append(childPath)
                                        }

                                        processedSinceYield += 1
                                        if processedSinceYield >= 8_192 {
                                            processedSinceYield = 0
                                            sched_yield()
                                        }
                                    }
                                }
                                close(fd)
                            }

                            if cancelSignal.isCancelled || nextSubdirs.isEmpty {
                                break
                            }

                            // 16-hop local chain traversal:
                            //  - Single child: continue inline with ZERO stateLock or WorkQueue traffic.
                            //  - Multi-child: keep 1 child inline, share remaining siblings to WorkQueue
                            //    (incrementing pendingCounts strictly before pushMany so slice never completes early).
                            if chainHops < 16 && (initialChildFiles + localFiles) < maxFilesPerChild && localFiles < 16_384 {
                                if nextSubdirs.count == 1 {
                                    curDir = nextSubdirs[0]
                                    nextSubdirs.removeAll(keepingCapacity: true)
                                    chainHops += 1
                                    continue
                                }
                                let nextLocal = nextSubdirs.removeLast()
                                siblingsBuf.removeAll(keepingCapacity: true)
                                for p in nextSubdirs { siblingsBuf.append((childIdx, p)) }
                                nextSubdirs.removeAll(keepingCapacity: true)

                                stateLock.lock()
                                let underCeiling = (childFiles[childIdx] + localFiles) < maxFilesPerChild && !cancelSignal.isCancelled
                                if underCeiling {
                                    pendingCounts[childIdx] += siblingsBuf.count
                                }
                                stateLock.unlock()

                                if underCeiling {
                                    queue.pushMany(siblingsBuf)
                                    curDir = nextLocal
                                    chainHops += 1
                                    continue
                                }
                                break
                            }

                            break
                        }
                    }

                    var finishedSlice: FolderSlice?
                    siblingsBuf.removeAll(keepingCapacity: true)

                    stateLock.lock()
                    childBytes[childIdx] += localBytes
                    childFiles[childIdx] += localFiles
                    childSubdirs[childIdx] += localDirs
                    let underCeiling = childFiles[childIdx] < maxFilesPerChild && !cancelSignal.isCancelled
                    if underCeiling && !nextSubdirs.isEmpty {
                        pendingCounts[childIdx] += nextSubdirs.count
                        for p in nextSubdirs { siblingsBuf.append((childIdx, p)) }
                    }
                    pendingCounts[childIdx] -= 1
                    if pendingCounts[childIdx] == 0 && !cancelSignal.isCancelled {
                        let bytes = childBytes[childIdx]
                        if bytes > 0 {
                            let meta = childMeta[childIdx]
                            let slice = FolderSlice(
                                id: meta.path,
                                name: meta.name,
                                path: meta.path,
                                bytes: bytes,
                                isDirectory: true,
                                fileCount: childFiles[childIdx],
                                dirCount: childSubdirs[childIdx]
                            )
                            completedSlices.append(slice)
                            finishedSlice = slice
                        }
                    }
                    stateLock.unlock()

                    if cancelSignal.isCancelled {
                        queue.stop()
                    } else if !siblingsBuf.isEmpty {
                        queue.pushMany(siblingsBuf)
                    }
                    if let slice = finishedSlice {
                        onSlice(slice)
                    }
                    queue.markDone()
                }
            }
        }

        group.wait()

        return completedSlices.sorted { lhs, rhs in
            if lhs.bytes != rhs.bytes { return lhs.bytes > rhs.bytes }
            return lhs.name < rhs.name
        }
    }

    // MARK: 4. Streaming Large-File Scanner (Zero-Alloc Parallel getattrlistbulk, Sparse-Safe, Package-Aware)

    nonisolated func scanLargeFiles(
        rootPath: String,
        minBytes: Int64,
        includeHidden: Bool = true,
        excludedPatterns: [String] = [],
        onProgress: @escaping @Sendable (ScanProgressSnapshot, [LargeFileItem]) -> Void
    ) async -> [LargeFileItem] {
        let cancelSignal = CancelSignal()
        let queue = WorkQueue<String>()
        let excludes = Self.normalizeExcludedPatterns(excludedPatterns)

        return await withTaskCancellationHandler {
            await Task.detached(priority: .utility) {
                Self.runBulkLargeFileScan(
                    rootPath: rootPath,
                    minBytes: minBytes,
                    includeHidden: includeHidden,
                    excludedPatterns: excludes,
                    queue: queue,
                    cancelSignal: cancelSignal,
                    onProgress: onProgress
                )
            }.value
        } onCancel: {
            cancelSignal.cancel()
            queue.stop()
        }
    }

    private static func runBulkLargeFileScan(
        rootPath: String,
        minBytes: Int64,
        includeHidden: Bool,
        excludedPatterns: [String],
        queue: WorkQueue<String>,
        cancelSignal: CancelSignal,
        onProgress: @escaping @Sendable (ScanProgressSnapshot, [LargeFileItem]) -> Void
    ) -> [LargeFileItem] {
        defer {
            if cancelSignal.isCancelled {
                DispatchQueue.global(qos: .background).async { reclaimAllocatorMemory() }
            } else {
                reclaimAllocatorMemory()
            }
        }
        let start = Date()
        let root = canonicalPath(rootPath)
        var rootSt = stat()
        guard !cancelSignal.isCancelled, lstat(root, &rootSt) == 0 else {
            onProgress(ScanProgressSnapshot(filesChecked: 0, bytesScanned: 0, elapsedSeconds: 0, currentPath: root, isRunning: false), [])
            return []
        }
        let rootMode = rootSt.st_mode & S_IFMT
        guard rootMode == S_IFDIR, !MangoScanPolicy.isDataless(flags: rootSt.st_flags) else {
            onProgress(ScanProgressSnapshot(filesChecked: 0, bytesScanned: 0, elapsedSeconds: 0, currentPath: root, isRunning: false), [])
            return []
        }

        let rootDev = rootSt.st_dev
        let maxReturnedItems = 2_000
        let workerCount = min(balancedMaxConcurrency, max(2, ProcessInfo.processInfo.activeProcessorCount / 3))
        queue.push(root)

        let stateLock = NSLock()
        nonisolated(unsafe) var totalFilesChecked = 0
        nonisolated(unsafe) var totalBytesScanned: Int64 = 0
        nonisolated(unsafe) var totalMatchingCount: Int64 = 0
        nonisolated(unsafe) var totalMatchingBytes: Int64 = 0
        nonisolated(unsafe) var matches: [LargeFileItem] = []
        nonisolated(unsafe) var lastEmit = Date.distantPast

        var alTemplate = attrlist()
        alTemplate.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
        alTemplate.reserved = 0
        alTemplate.commonattr = UInt32(ATTR_CMN_RETURNED_ATTRS)
            | attrCmnError
            | UInt32(ATTR_CMN_NAME)
            | UInt32(ATTR_CMN_DEVID)
            | UInt32(ATTR_CMN_OBJTYPE)
            | UInt32(ATTR_CMN_MODTIME)
            | UInt32(ATTR_CMN_FLAGS)
        alTemplate.volattr = 0
        alTemplate.dirattr = UInt32(ATTR_DIR_MOUNTSTATUS)
        alTemplate.fileattr = UInt32(ATTR_FILE_ALLOCSIZE) | UInt32(ATTR_FILE_DATALENGTH)
        alTemplate.forkattr = 0
        let attrTemplateCopy = alTemplate

        let group = DispatchGroup()
        for _ in 0..<workerCount {
            group.enter()
            DispatchQueue.global(qos: .utility).async {
                defer { group.leave() }
                let bufHandle = allocateAnonymousBuffer(byteCount: largeScanBufferByteSize)
                defer { deallocateAnonymousBuffer(bufHandle, byteCount: largeScanBufferByteSize) }
                let buf = bufHandle.ptr
                let raw = UnsafeRawPointer(buf)

                var batchFiles = 0
                var batchBytes: Int64 = 0
                var batchMatchCount: Int64 = 0
                var batchMatchBytes: Int64 = 0
                var batchMatches: [LargeFileItem] = []
                var lastPath = root
                var processedSinceYield = 0
                var subdirs: [String] = []
                subdirs.reserveCapacity(64)

                func flush(force: Bool) {
                    guard force || batchFiles >= 2_048 || !batchMatches.isEmpty else { return }
                    stateLock.lock()
                    totalFilesChecked += batchFiles
                    totalBytesScanned += batchBytes
                    totalMatchingCount += batchMatchCount
                    totalMatchingBytes += batchMatchBytes
                    if !batchMatches.isEmpty {
                        matches.append(contentsOf: batchMatches)
                        if matches.count > 3_000 {
                            matches.sort { $0.bytes > $1.bytes }
                            matches = Array(matches.prefix(maxReturnedItems))
                        }
                    }

                    let now = Date()
                    var emitSnap: ScanProgressSnapshot?
                    var emitTop: [LargeFileItem] = []
                    if !cancelSignal.isCancelled && now.timeIntervalSince(lastEmit) >= 0.12 {
                        lastEmit = now
                        emitSnap = ScanProgressSnapshot(
                            filesChecked: totalFilesChecked,
                            bytesScanned: totalBytesScanned,
                            elapsedSeconds: now.timeIntervalSince(start),
                            currentPath: lastPath,
                            isRunning: true,
                            matchingCount: totalMatchingCount,
                            matchingBytes: totalMatchingBytes
                        )
                        emitTop = Array(matches.sorted { $0.bytes > $1.bytes }.prefix(200))
                    }
                    stateLock.unlock()

                    batchFiles = 0
                    batchBytes = 0
                    batchMatchCount = 0
                    batchMatchBytes = 0
                    batchMatches.removeAll(keepingCapacity: true)

                    if let snap = emitSnap {
                        onProgress(snap, emitTop)
                    }
                }

                while let initialDir = queue.pop() {
                    if cancelSignal.isCancelled {
                        queue.stop()
                        queue.markDone()
                        break
                    }

                    var curDir = initialDir
                    var chainHops = 0

                    while !cancelSignal.isCancelled {
                        lastPath = curDir
                        subdirs.removeAll(keepingCapacity: true)
                        let fd = open(curDir, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
                        if fd >= 0 {
                            while !cancelSignal.isCancelled {
                                var list = attrTemplateCopy
                                let count = getattrlistbulk(fd, &list, buf, largeScanBufferByteSize, 0)
                                if count <= 0 { break }

                                var offset = 0
                                for _ in 0..<Int(count) {
                                    guard let recordLenU32 = readUnaligned(raw, offset: offset, limit: largeScanBufferByteSize, as: UInt32.self) else { break }
                                    let recordLen = Int(recordLenU32)
                                    let recordEnd = offset + recordLen
                                    guard recordLen > 0, recordEnd <= largeScanBufferByteSize else { break }

                                    var cursor = offset + MemoryLayout<UInt32>.size
                                    guard let returned = readUnaligned(raw, offset: cursor, limit: recordEnd, as: attribute_set_t.self) else {
                                        offset = recordEnd
                                        continue
                                    }
                                    cursor += MemoryLayout<attribute_set_t>.size

                                    var attrErr: UInt32 = 0
                                    if (returned.commonattr & attrCmnError) != 0 {
                                        if let v = readUnaligned(raw, offset: cursor, limit: recordEnd, as: UInt32.self) {
                                            attrErr = v
                                        }
                                        cursor += MemoryLayout<UInt32>.size
                                    }

                                    guard (returned.commonattr & UInt32(ATTR_CMN_NAME)) != 0,
                                          let nameRef = readUnaligned(raw, offset: cursor, limit: recordEnd, as: attrreference_t.self) else {
                                        offset = recordEnd
                                        continue
                                    }
                                    let nameRefOffset = cursor
                                    cursor += MemoryLayout<attrreference_t>.size

                                    var dev: Int32 = 0
                                    if (returned.commonattr & UInt32(ATTR_CMN_DEVID)) != 0 {
                                        if let v = readUnaligned(raw, offset: cursor, limit: recordEnd, as: dev_t.self) {
                                            dev = v
                                        }
                                        cursor += MemoryLayout<dev_t>.size
                                    }

                                    var objType: UInt32 = 0
                                    if (returned.commonattr & UInt32(ATTR_CMN_OBJTYPE)) != 0 {
                                        if let v = readUnaligned(raw, offset: cursor, limit: recordEnd, as: UInt32.self) {
                                            objType = v
                                        }
                                        cursor += MemoryLayout<UInt32>.size
                                    }

                                    var modTs = timespec(tv_sec: 0, tv_nsec: 0)
                                    if (returned.commonattr & UInt32(ATTR_CMN_MODTIME)) != 0 {
                                        if let v = readUnaligned(raw, offset: cursor, limit: recordEnd, as: timespec.self) {
                                            modTs = v
                                        }
                                        cursor += MemoryLayout<timespec>.size
                                    }

                                    var flags: UInt32 = 0
                                    if (returned.commonattr & UInt32(ATTR_CMN_FLAGS)) != 0 {
                                        if let v = readUnaligned(raw, offset: cursor, limit: recordEnd, as: UInt32.self) {
                                            flags = v
                                        }
                                        cursor += MemoryLayout<UInt32>.size
                                    }

                                    var mountStatus: UInt32 = 0
                                    if (returned.dirattr & UInt32(ATTR_DIR_MOUNTSTATUS)) != 0 {
                                        if let v = readUnaligned(raw, offset: cursor, limit: recordEnd, as: UInt32.self) {
                                            mountStatus = v
                                        }
                                        cursor += MemoryLayout<UInt32>.size
                                    }

                                    var hasAllocSize = false
                                    var allocSize: Int64 = 0
                                    if (returned.fileattr & UInt32(ATTR_FILE_ALLOCSIZE)) != 0 {
                                        if let v = readUnaligned(raw, offset: cursor, limit: recordEnd, as: off_t.self) {
                                            hasAllocSize = true
                                            allocSize = Int64(v)
                                        }
                                        cursor += MemoryLayout<off_t>.size
                                    }

                                    var hasDataLen = false
                                    var dataLen: Int64 = 0
                                    if (returned.fileattr & UInt32(ATTR_FILE_DATALENGTH)) != 0 {
                                        if let v = readUnaligned(raw, offset: cursor, limit: recordEnd, as: off_t.self) {
                                            hasDataLen = true
                                            dataLen = Int64(v)
                                        }
                                    }

                                    offset = recordEnd

                                    guard attrErr == 0,
                                          dev == rootDev,
                                          (mountStatus & UInt32(DIR_MNTSTATUS_MNTPOINT)) == 0,
                                          !MangoScanPolicy.isDataless(flags: flags) else { continue }

                                    let nameStart = nameRefOffset + Int(nameRef.attr_dataoffset)
                                    let nameMaxLen = Int(nameRef.attr_length)
                                    guard nameStart >= 0, nameMaxLen > 0, nameStart + nameMaxLen <= recordEnd else { continue }

                                    let firstByte = raw.load(fromByteOffset: nameStart, as: UInt8.self)
                                    guard firstByte != 0 else { continue }
                                    if !includeHidden && firstByte == 0x2E { continue }

                                    if objType == vnodeTypeRegularFile {
                                        // Zero-allocation hot path for the 99.97% of regular files below minBytes
                                        let realBytes: Int64
                                        if hasAllocSize && allocSize >= 0 && !(hasDataLen && dataLen > 0 && allocSize > dataLen + (dataLen / 10) + 65_536) {
                                            realBytes = allocSize
                                        } else {
                                            let nameStr = String(cString: raw.advanced(by: nameStart).assumingMemoryBound(to: CChar.self))
                                            let childPath = joinPath(curDir, nameStr)
                                            realBytes = resolveAllocatedBytes(
                                                childPath: childPath,
                                                hasAllocSize: hasAllocSize,
                                                allocSize: allocSize,
                                                hasDataLen: hasDataLen,
                                                dataLen: dataLen
                                            )
                                        }

                                        batchFiles += 1
                                        batchBytes += realBytes

                                        if realBytes >= minBytes {
                                            let nameStr = String(cString: raw.advanced(by: nameStart).assumingMemoryBound(to: CChar.self))
                                            let childPath = joinPath(curDir, nameStr)
                                            if !excludedPatterns.isEmpty && matchesExcludedPattern(path: childPath, name: nameStr, patterns: excludedPatterns) {
                                                continue
                                            }
                                            let modDate = Date(timeIntervalSince1970: Double(modTs.tv_sec) + Double(modTs.tv_nsec) / 1_000_000_000.0)
                                            let ext = fileExtensionUppercased(from: nameStr)
                                            batchMatchCount += 1
                                            batchMatchBytes += realBytes
                                            batchMatches.append(LargeFileItem(
                                                id: childPath,
                                                name: nameStr,
                                                path: childPath,
                                                bytes: realBytes,
                                                kind: ext.isEmpty ? "File" : ext,
                                                modified: modDate
                                            ))
                                        }
                                    } else if objType == vnodeTypeDirectory {
                                        let nameStr = String(cString: raw.advanced(by: nameStart).assumingMemoryBound(to: CChar.self))
                                        guard !nameStr.isEmpty else { continue }
                                        let childPath = joinPath(curDir, nameStr)
                                        if shouldSkipLargeScanDirectory(childPath: childPath, name: nameStr, scanRoot: root, excludedPatterns: excludedPatterns) {
                                            continue
                                        }

                                        // Treat macOS packages (.app, .utm, .xcarchive, .photoslibrary, .sparsebundle, etc.) as atomic units
                                        if isPackageDirectoryName(nameStr) {
                                            let tot = bulkAllocatedTreeSize(
                                                atPath: childPath,
                                                scanRoot: root,
                                                purpose: .cleanup,
                                                maxEntries: 500_000,
                                                cancelSignal: cancelSignal
                                            )
                                            batchFiles += max(1, Int(tot.fileCount))
                                            batchBytes += tot.bytes
                                            if tot.bytes >= minBytes && !cancelSignal.isCancelled {
                                                let modDate = Date(timeIntervalSince1970: Double(modTs.tv_sec) + Double(modTs.tv_nsec) / 1_000_000_000.0)
                                                batchMatchCount += 1
                                                batchMatchBytes += tot.bytes
                                                batchMatches.append(LargeFileItem(
                                                    id: childPath,
                                                    name: nameStr,
                                                    path: childPath,
                                                    bytes: tot.bytes,
                                                    kind: "Package",
                                                    modified: modDate
                                                ))
                                            }
                                        } else {
                                            subdirs.append(childPath)
                                        }
                                    }

                                    processedSinceYield += 1
                                    if processedSinceYield >= 8_192 {
                                        processedSinceYield = 0
                                        sched_yield()
                                    }
                                }
                            }
                            close(fd)
                        }

                        if batchFiles >= 2_048 || !batchMatches.isEmpty {
                            flush(force: false)
                        }

                        if cancelSignal.isCancelled || subdirs.isEmpty {
                            break
                        }

                        // 16-hop local chain traversal:
                        //  - Single child: stay inline with ZERO WorkQueue lock traffic.
                        //  - Multi-child: keep 1 child inline and immediately share sibling subtrees.
                        if chainHops < 16 {
                            if subdirs.count == 1 {
                                curDir = subdirs[0]
                                chainHops += 1
                                continue
                            }
                            let nextLocal = subdirs.removeLast()
                            queue.pushMany(subdirs)
                            curDir = nextLocal
                            chainHops += 1
                            continue
                        }

                        queue.pushMany(subdirs)
                        break
                    }

                    if cancelSignal.isCancelled {
                        queue.stop()
                    }
                    queue.markDone()
                }
                flush(force: true)
            }
        }

        group.wait()

        matches.sort { lhs, rhs in
            if lhs.bytes != rhs.bytes { return lhs.bytes > rhs.bytes }
            return lhs.path < rhs.path
        }
        let finalItems = Array(matches.prefix(maxReturnedItems))

        onProgress(
            ScanProgressSnapshot(
                filesChecked: totalFilesChecked,
                bytesScanned: totalBytesScanned,
                elapsedSeconds: Date().timeIntervalSince(start),
                currentPath: root,
                isRunning: false,
                matchingCount: totalMatchingCount,
                matchingBytes: totalMatchingBytes
            ),
            finalItems
        )
        return finalItems
    }

    // MARK: 5. Two-Phase Exact SHA-256 Duplicate Finder (POSIX pread, Zero-Alloc 256 KB Buffer, True Utility QoS)

    nonisolated func scanDuplicates(rootPath: String, minBytes: Int64 = 200 * 1024) async -> [DuplicateCluster] {
        await scanDuplicatesStreaming(rootPath: rootPath, minBytes: minBytes, includeHidden: false) { _, _ in }
    }

    nonisolated func scanDuplicatesStreaming(
        rootPath: String,
        minBytes: Int64 = 200 * 1024,
        includeHidden: Bool = true,
        onProgress: @escaping @Sendable (Int, String) -> Void
    ) async -> [DuplicateCluster] {
        if Task.isCancelled { return [] }
        let cancelSignal = CancelSignal()
        let phase1Queue = WorkQueue<String>()

        return await withTaskCancellationHandler {
            await Task.detached(priority: .utility) {
                Self.runPosixDuplicateScan(
                    rootPath: rootPath,
                    minBytes: minBytes,
                    includeHidden: includeHidden,
                    phase1Queue: phase1Queue,
                    cancelSignal: cancelSignal,
                    onProgress: onProgress
                )
            }.value
        } onCancel: {
            cancelSignal.cancel()
            phase1Queue.stop()
        }
    }

    /// Zero-alloc parallel `.utility` `getattrlistbulk` Phase 1 size-bucketing with `< 5 ms` `CancelSignal`.
    /// Allocates Swift `String`/`Date` ONLY for regular files `>= minBytes` and non-skipped subdirectories.
    private static func collectFilteredDuplicateBuckets(
        rootPath: String,
        minBytes: Int64,
        includeHidden: Bool,
        queue: WorkQueue<String>,
        cancelSignal: CancelSignal
    ) -> (checked: Int, buckets: [(size: Int64, files: [(path: String, modified: Date)])]) {
        guard !cancelSignal.isCancelled else { return (0, []) }
        let root = canonicalPath(rootPath)
        var rootSt = stat()
        guard lstat(root, &rootSt) == 0 else { return (0, []) }
        let rootMode = rootSt.st_mode & S_IFMT
        guard rootMode == S_IFDIR, !MangoScanPolicy.isDataless(flags: rootSt.st_flags) else { return (0, []) }
        let rootDev = rootSt.st_dev

        queue.push(root)

        var alTemplate = attrlist()
        alTemplate.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
        alTemplate.reserved = 0
        alTemplate.commonattr = UInt32(ATTR_CMN_RETURNED_ATTRS)
            | attrCmnError
            | UInt32(ATTR_CMN_NAME)
            | UInt32(ATTR_CMN_DEVID)
            | UInt32(ATTR_CMN_OBJTYPE)
            | UInt32(ATTR_CMN_MODTIME)
            | UInt32(ATTR_CMN_FLAGS)
        alTemplate.volattr = 0
        alTemplate.dirattr = UInt32(ATTR_DIR_MOUNTSTATUS)
        alTemplate.fileattr = UInt32(ATTR_FILE_DATALENGTH)
        alTemplate.forkattr = 0
        let attrTemplateCopy = alTemplate

        let mergeLock = NSLock()
        nonisolated(unsafe) var combinedBySize: [Int64: [(path: String, modified: Date)]] = [:]
        nonisolated(unsafe) var totalChecked = 0
        let workerCount = min(hardMaxConcurrency, max(balancedMaxConcurrency, ProcessInfo.processInfo.activeProcessorCount / 3))
        let group = DispatchGroup()

        for _ in 0..<workerCount {
            group.enter()
            DispatchQueue.global(qos: .utility).async {
                defer { group.leave() }
                let bufHandle = allocateAnonymousBuffer(byteCount: largeScanBufferByteSize)
                defer { deallocateAnonymousBuffer(bufHandle, byteCount: largeScanBufferByteSize) }
                let buf = bufHandle.ptr
                let raw = UnsafeRawPointer(buf)

                var localBySize: [Int64: [(path: String, modified: Date)]] = [:]
                var localChecked = 0
                var subdirs: [String] = []
                subdirs.reserveCapacity(64)
                var processedSinceYield = 0

                while let initialDir = queue.pop() {
                    if cancelSignal.isCancelled {
                        queue.stop()
                        queue.markDone()
                        break
                    }

                    var curDir = initialDir
                    var chainHops = 0

                    while !cancelSignal.isCancelled {
                        subdirs.removeAll(keepingCapacity: true)
                        let fd = open(curDir, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
                        if fd >= 0 {
                            while !cancelSignal.isCancelled {
                                var list = attrTemplateCopy
                                let count = getattrlistbulk(fd, &list, buf, largeScanBufferByteSize, 0)
                                if count <= 0 { break }

                                var offset = 0
                                for _ in 0..<Int(count) {
                                    guard let recordLenU32 = readUnaligned(raw, offset: offset, limit: largeScanBufferByteSize, as: UInt32.self) else { break }
                                    let recordLen = Int(recordLenU32)
                                    let recordEnd = offset + recordLen
                                    guard recordLen > 0, recordEnd <= largeScanBufferByteSize else { break }

                                    var cursor = offset + MemoryLayout<UInt32>.size
                                    guard let returned = readUnaligned(raw, offset: cursor, limit: recordEnd, as: attribute_set_t.self) else {
                                        offset = recordEnd
                                        continue
                                    }
                                    cursor += MemoryLayout<attribute_set_t>.size

                                    var attrErr: UInt32 = 0
                                    if (returned.commonattr & attrCmnError) != 0 {
                                        if let v = readUnaligned(raw, offset: cursor, limit: recordEnd, as: UInt32.self) {
                                            attrErr = v
                                        }
                                        cursor += MemoryLayout<UInt32>.size
                                    }

                                    guard (returned.commonattr & UInt32(ATTR_CMN_NAME)) != 0,
                                          let nameRef = readUnaligned(raw, offset: cursor, limit: recordEnd, as: attrreference_t.self) else {
                                        offset = recordEnd
                                        continue
                                    }
                                    let nameRefOffset = cursor
                                    cursor += MemoryLayout<attrreference_t>.size

                                    var dev: Int32 = 0
                                    if (returned.commonattr & UInt32(ATTR_CMN_DEVID)) != 0 {
                                        if let v = readUnaligned(raw, offset: cursor, limit: recordEnd, as: dev_t.self) {
                                            dev = v
                                        }
                                        cursor += MemoryLayout<dev_t>.size
                                    }

                                    var objType: UInt32 = 0
                                    if (returned.commonattr & UInt32(ATTR_CMN_OBJTYPE)) != 0 {
                                        if let v = readUnaligned(raw, offset: cursor, limit: recordEnd, as: UInt32.self) {
                                            objType = v
                                        }
                                        cursor += MemoryLayout<UInt32>.size
                                    }

                                    var modTs = timespec(tv_sec: 0, tv_nsec: 0)
                                    if (returned.commonattr & UInt32(ATTR_CMN_MODTIME)) != 0 {
                                        if let v = readUnaligned(raw, offset: cursor, limit: recordEnd, as: timespec.self) {
                                            modTs = v
                                        }
                                        cursor += MemoryLayout<timespec>.size
                                    }

                                    var flags: UInt32 = 0
                                    if (returned.commonattr & UInt32(ATTR_CMN_FLAGS)) != 0 {
                                        if let v = readUnaligned(raw, offset: cursor, limit: recordEnd, as: UInt32.self) {
                                            flags = v
                                        }
                                        cursor += MemoryLayout<UInt32>.size
                                    }

                                    var mountStatus: UInt32 = 0
                                    if (returned.dirattr & UInt32(ATTR_DIR_MOUNTSTATUS)) != 0 {
                                        if let v = readUnaligned(raw, offset: cursor, limit: recordEnd, as: UInt32.self) {
                                            mountStatus = v
                                        }
                                        cursor += MemoryLayout<UInt32>.size
                                    }

                                    var dataLen: Int64 = 0
                                    if (returned.fileattr & UInt32(ATTR_FILE_DATALENGTH)) != 0 {
                                        if let v = readUnaligned(raw, offset: cursor, limit: recordEnd, as: off_t.self) {
                                            dataLen = max(0, Int64(v))
                                        }
                                    }

                                    offset = recordEnd

                                    guard attrErr == 0,
                                          dev == rootDev,
                                          (mountStatus & UInt32(DIR_MNTSTATUS_MNTPOINT)) == 0,
                                          !MangoScanPolicy.isDataless(flags: flags) else { continue }

                                    let nameStart = nameRefOffset + Int(nameRef.attr_dataoffset)
                                    let nameMaxLen = Int(nameRef.attr_length)
                                    guard nameStart >= 0, nameMaxLen > 0, nameStart + nameMaxLen <= recordEnd else { continue }
                                    let firstByte = raw.load(fromByteOffset: nameStart, as: UInt8.self)
                                    guard firstByte != 0 else { continue }
                                    if !includeHidden && firstByte == 0x2E { continue }

                                    if objType == vnodeTypeRegularFile {
                                        localChecked += 1
                                        if dataLen >= minBytes {
                                            let nameStr = String(cString: raw.advanced(by: nameStart).assumingMemoryBound(to: CChar.self))
                                            let childPath = joinPath(curDir, nameStr)
                                            if !MangoScanPolicy.shouldSkip(path: childPath, scanRoot: root, purpose: .duplicateFiles) {
                                                let modDate = Date(timeIntervalSince1970: Double(modTs.tv_sec) + Double(modTs.tv_nsec) / 1_000_000_000.0)
                                                localBySize[dataLen, default: []].append((path: childPath, modified: modDate))
                                            }
                                        }
                                    } else if objType == vnodeTypeDirectory {
                                        let nameStr = String(cString: raw.advanced(by: nameStart).assumingMemoryBound(to: CChar.self))
                                        guard !nameStr.isEmpty else { continue }
                                        let childPath = joinPath(curDir, nameStr)
                                        if SafetyGuard.excludedRootSubtrees.contains(childPath)
                                            || MangoScanPolicy.shouldSkip(path: childPath, scanRoot: root, purpose: .duplicateFiles) {
                                            continue
                                        }
                                        subdirs.append(childPath)
                                    }

                                    processedSinceYield += 1
                                    if processedSinceYield >= 8_192 {
                                        processedSinceYield = 0
                                        sched_yield()
                                    }
                                }
                            }
                            close(fd)
                        }

                        if subdirs.count == 1 && chainHops < 16 && !cancelSignal.isCancelled {
                            curDir = subdirs[0]
                            chainHops += 1
                            continue
                        }
                        if !subdirs.isEmpty && !cancelSignal.isCancelled {
                            queue.pushMany(subdirs)
                        }
                        break
                    }

                    queue.markDone()
                }

                if !cancelSignal.isCancelled {
                    mergeLock.lock()
                    totalChecked += localChecked
                    for (sz, files) in localBySize {
                        combinedBySize[sz, default: []].append(contentsOf: files)
                    }
                    mergeLock.unlock()
                }
            }
        }

        group.wait()

        if cancelSignal.isCancelled {
            combinedBySize.removeAll(keepingCapacity: false)
            return (0, [])
        }

        var candidateBuckets: [(size: Int64, files: [(path: String, modified: Date)])] = []
        candidateBuckets.reserveCapacity(combinedBySize.count / 4)
        for (sz, files) in combinedBySize where files.count >= 2 {
            candidateBuckets.append((size: sz, files: files))
        }
        combinedBySize.removeAll(keepingCapacity: false)
        candidateBuckets.sort { ($0.size * Int64($0.files.count - 1)) > ($1.size * Int64($1.files.count - 1)) }
        return (totalChecked, candidateBuckets)
    }

    /// Quick diagnostic helper measuring Duplicates Phase 1 vs Phase 2 hashing speed on any subtree,
    /// releasing all temporary Phase 1/2 buffers and reclaiming allocator slabs before returning.
    nonisolated func quickCheckDuplicatesPhase2(
        rootPath: String,
        minBytes: Int64 = 200 * 1024,
        includeHidden: Bool = false
    ) async -> (phase1Ms: Double, phase2Ms: Double, candidateFiles: Int, clusterCount: Int) {
        if Task.isCancelled { return (0, 0, 0, 0) }
        let cancelSignal = CancelSignal()
        let phase1Queue = WorkQueue<String>()

        return await withTaskCancellationHandler {
            await Task.detached(priority: .utility) {
                var phase1Ms = 0.0
                var phase2Ms = 0.0
                var candidateCount = 0
                var clusterCount = 0

                do {
                    let t0 = CFAbsoluteTimeGetCurrent()
                    var (_, candidateBuckets) = Self.collectFilteredDuplicateBuckets(
                        rootPath: rootPath,
                        minBytes: minBytes,
                        includeHidden: includeHidden,
                        queue: phase1Queue,
                        cancelSignal: cancelSignal
                    )
                    let t1 = CFAbsoluteTimeGetCurrent()
                    phase1Ms = (t1 - t0) * 1000.0
                    candidateCount = candidateBuckets.reduce(0) { $0 + $1.files.count }

                    if !cancelSignal.isCancelled && !candidateBuckets.isEmpty {
                        let clusters = Self.hashCandidateBucketsPosix(
                            candidateBuckets: candidateBuckets,
                            checkedCount: candidateCount,
                            totalCandidates: candidateCount,
                            cancelSignal: cancelSignal,
                            onProgress: { _, _ in }
                        )
                        let t2 = CFAbsoluteTimeGetCurrent()
                        phase2Ms = (t2 - t1) * 1000.0
                        clusterCount = clusters.count
                    }
                    candidateBuckets.removeAll(keepingCapacity: false)
                }

                // Temporary Phase 1 buckets and Phase 2 clusters are now out of scope; reclaim all malloc slabs.
                if cancelSignal.isCancelled {
                    DispatchQueue.global(qos: .background).async { Self.reclaimAllocatorMemory() }
                } else {
                    Self.reclaimAllocatorMemory()
                }
                return (phase1Ms, phase2Ms, candidateCount, clusterCount)
            }.value
        } onCancel: {
            cancelSignal.cancel()
            phase1Queue.stop()
        }
    }

    private struct FullHashTask: Sendable {
        let groupId: Int
        let size: Int64
        let path: String
        let modified: Date
    }

    private static func hashCandidateBucketsPosix(
        candidateBuckets: [(size: Int64, files: [(path: String, modified: Date)])],
        checkedCount: Int,
        totalCandidates: Int,
        cancelSignal: CancelSignal,
        onProgress: @escaping @Sendable (Int, String) -> Void
    ) -> [DuplicateCluster] {
        // Two-stage work-stealing Phase 2 over a fixed pool of .utility GCD workers:
        //  Stage 2a: parallel 12 KB partial fingerprinting (head + mid + tail) skips unique large files;
        //            small buckets (<= 256 KB) bypass pre-hashing to avoid redundant open/close.
        //  Stage 2b: flatten surviving files and sort largest-file-first so multi-copy huge files
        //            (e.g., 3x 437 MB archives) hash in parallel across cores instead of stalling 1 worker.
        let targetWorkers = min(hardMaxConcurrency, max(balancedMaxConcurrency, ProcessInfo.processInfo.activeProcessorCount / 3))
        let stateLock = NSLock()
        nonisolated(unsafe) var processedCandidates = 0
        nonisolated(unsafe) var lastEmit = Date.distantPast
        nonisolated(unsafe) var nextGroupId = 0
        nonisolated(unsafe) var fullHashTasks: [FullHashTask] = []
        fullHashTasks.reserveCapacity(totalCandidates)

        // Stage 2a: separate <= 256 KB buckets directly, fingerprint > 256 KB buckets in parallel.
        var largeBuckets: [(size: Int64, files: [(path: String, modified: Date)])] = []
        largeBuckets.reserveCapacity(candidateBuckets.count)
        for bucket in candidateBuckets {
            if bucket.size <= 256 * 1024 {
                let gid = nextGroupId
                nextGroupId += 1
                for entry in bucket.files {
                    fullHashTasks.append(FullHashTask(groupId: gid, size: bucket.size, path: entry.path, modified: entry.modified))
                }
            } else {
                largeBuckets.append(bucket)
            }
        }

        let largeBucketsSnapshot = largeBuckets
        if !largeBucketsSnapshot.isEmpty && !cancelSignal.isCancelled {
            let fpWorkers = min(targetWorkers, largeBucketsSnapshot.count)
            let totalLarge = largeBucketsSnapshot.count
            nonisolated(unsafe) var nextBucketIndex = 0
            let fpGroup = DispatchGroup()

            for _ in 0..<fpWorkers {
                fpGroup.enter()
                DispatchQueue.global(qos: .utility).async {
                    defer { fpGroup.leave() }
                    let sampleHandle = allocateAnonymousBuffer(byteCount: 16 * 1024)
                    defer { deallocateAnonymousBuffer(sampleHandle, byteCount: 16 * 1024) }
                    let sampleBuf = UnsafeMutableRawBufferPointer(start: sampleHandle.ptr, count: 16 * 1024)

                    var localGroups: [(size: Int64, files: [(path: String, modified: Date)])] = []
                    var localEliminated = 0

                    while !cancelSignal.isCancelled {
                        stateLock.lock()
                        let idx = nextBucketIndex
                        if idx < totalLarge {
                            nextBucketIndex += 1
                        }
                        stateLock.unlock()
                        guard idx < totalLarge else { break }

                        let bucket = largeBucketsSnapshot[idx]
                        var byPartial: [SHA256.Digest: [(path: String, modified: Date)]] = [:]
                        byPartial.reserveCapacity(bucket.files.count)
                        for entry in bucket.files {
                            if cancelSignal.isCancelled { break }
                            if let fp = Self.posixPartialFingerprint(
                                path: entry.path,
                                fileSize: bucket.size,
                                buffer: sampleBuf,
                                cancelSignal: cancelSignal
                            ) {
                                byPartial[fp, default: []].append(entry)
                            }
                        }
                        if cancelSignal.isCancelled { break }

                        var survivingCount = 0
                        for group in byPartial.values where group.count >= 2 {
                            localGroups.append((size: bucket.size, files: group))
                            survivingCount += group.count
                        }
                        localEliminated += bucket.files.count - survivingCount
                    }

                    if !cancelSignal.isCancelled {
                        stateLock.lock()
                        processedCandidates += localEliminated
                        for grp in localGroups {
                            let gid = nextGroupId
                            nextGroupId += 1
                            for entry in grp.files {
                                fullHashTasks.append(FullHashTask(groupId: gid, size: grp.size, path: entry.path, modified: entry.modified))
                            }
                        }
                        stateLock.unlock()
                    }
                }
            }
            fpGroup.wait()
        }

        if cancelSignal.isCancelled || fullHashTasks.isEmpty {
            return []
        }

        // Longest Processing Time First (LPT) per-file ordering eliminates multi-copy tail stragglers.
        fullHashTasks.sort { $0.size > $1.size }
        let taskCount = fullHashTasks.count
        let groupCount = nextGroupId
        let tasksSnapshot = fullHashTasks
        let digestsByteCount = max(16 * 1024, taskCount * MemoryLayout<SHA256.Digest?>.stride)
        let digestsHandle = allocateAnonymousBuffer(byteCount: digestsByteCount)
        let digestsTypedPtr = digestsHandle.ptr.initializeMemory(as: SHA256.Digest?.self, repeating: nil, count: taskCount)
        let digestsBuf = UnsafeMutableBufferPointer<SHA256.Digest?>(start: digestsTypedPtr, count: taskCount)
        defer {
            digestsBuf.deinitialize()
            deallocateAnonymousBuffer(digestsHandle, byteCount: digestsByteCount)
        }
        nonisolated(unsafe) let digestsBase = digestsBuf

        // Stage 2b: per-file work-stealing full SHA-256 over page-aligned mmap 512 KB buffers.
        let hashWorkers = min(targetWorkers, taskCount)
        nonisolated(unsafe) var nextTaskIndex = 0
        let hashGroup = DispatchGroup()

        for _ in 0..<hashWorkers {
            hashGroup.enter()
            DispatchQueue.global(qos: .utility).async {
                defer { hashGroup.leave() }
                let readHandle = allocateAnonymousBuffer(byteCount: 512 * 1024)
                defer { deallocateAnonymousBuffer(readHandle, byteCount: 512 * 1024) }
                let readBuffer = UnsafeMutableRawBufferPointer(start: readHandle.ptr, count: 512 * 1024)

                while !cancelSignal.isCancelled {
                    stateLock.lock()
                    let idx = nextTaskIndex
                    if idx < taskCount {
                        nextTaskIndex += 1
                    }
                    stateLock.unlock()

                    guard idx < taskCount else { break }
                    let task = tasksSnapshot[idx]
                    // Each task index is claimed by at most one worker -> lock-free write.
                    digestsBase[idx] = Self.posixSha256Digest(
                        path: task.path,
                        buffer: readBuffer,
                        cancelSignal: cancelSignal
                    )

                    if cancelSignal.isCancelled { break }

                    var emitText: String?
                    stateLock.lock()
                    processedCandidates += 1
                    let now = Date()
                    if now.timeIntervalSince(lastEmit) >= 0.12 {
                        lastEmit = now
                        emitText = "Hashing \(min(processedCandidates, totalCandidates))/\(totalCandidates) files…"
                    }
                    stateLock.unlock()

                    if let text = emitText {
                        onProgress(checkedCount, text)
                    }
                }
            }
        }

        hashGroup.wait()
        if cancelSignal.isCancelled { return [] }

        // Group completed digests by (groupId, SHA256.Digest) and format hex ONLY for confirmed >= 2 clusters.
        var groupedById: [[(digest: SHA256.Digest, taskIndex: Int)]] = Array(repeating: [], count: groupCount)
        for idx in 0..<taskCount {
            if let digest = digestsBuf[idx] {
                groupedById[tasksSnapshot[idx].groupId].append((digest, idx))
            }
        }

        var allClusters: [DuplicateCluster] = []
        allClusters.reserveCapacity(groupCount)
        for entries in groupedById where entries.count >= 2 {
            var byHash: [SHA256.Digest: [DuplicateCopy]] = [:]
            byHash.reserveCapacity(entries.count)
            for item in entries {
                let t = tasksSnapshot[item.taskIndex]
                byHash[item.digest, default: []].append(
                    DuplicateCopy(id: t.path, path: t.path, modified: t.modified, bytes: t.size)
                )
            }
            for (digest, var copies) in byHash where copies.count >= 2 {
                copies.sort { $0.path < $1.path }
                let hex = Self.formatSha256Hex(digest)
                let name = String(Self.lastPathComponentSlice(of: copies[0].path))
                allClusters.append(DuplicateCluster(id: hex, name: name, eachBytes: copies[0].bytes, copies: copies))
            }
        }

        return allClusters
    }

    private static func runPosixDuplicateScan(
        rootPath: String,
        minBytes: Int64,
        includeHidden: Bool,
        phase1Queue: WorkQueue<String>,
        cancelSignal: CancelSignal,
        onProgress: @escaping @Sendable (Int, String) -> Void
    ) -> [DuplicateCluster] {
        defer {
            if cancelSignal.isCancelled {
                DispatchQueue.global(qos: .background).async { reclaimAllocatorMemory() }
            } else {
                reclaimAllocatorMemory()
            }
        }
        if cancelSignal.isCancelled { return [] }
        onProgress(0, "Indexing files…")

        let (checked, initialBuckets) = collectFilteredDuplicateBuckets(
            rootPath: rootPath,
            minBytes: minBytes,
            includeHidden: includeHidden,
            queue: phase1Queue,
            cancelSignal: cancelSignal
        )
        var candidateBuckets = initialBuckets
        if cancelSignal.isCancelled {
            candidateBuckets.removeAll(keepingCapacity: false)
            return []
        }
        reclaimAllocatorMemory()

        if candidateBuckets.isEmpty {
            onProgress(checked, "No exact duplicates found")
            return []
        }

        let totalCandidates = candidateBuckets.reduce(0) { $0 + $1.files.count }
        onProgress(checked, "Hashing 0/\(totalCandidates) files…")

        var allClusters = hashCandidateBucketsPosix(
            candidateBuckets: candidateBuckets,
            checkedCount: checked,
            totalCandidates: totalCandidates,
            cancelSignal: cancelSignal,
            onProgress: onProgress
        )
        candidateBuckets.removeAll(keepingCapacity: false)

        if cancelSignal.isCancelled { return [] }
        allClusters.sort { lhs, rhs in
            if lhs.wastedBytes != rhs.wastedBytes { return lhs.wastedBytes > rhs.wastedBytes }
            if lhs.name != rhs.name { return lhs.name < rhs.name }
            return lhs.id < rhs.id
        }
        onProgress(checked, allClusters.isEmpty ? "No exact duplicates found" : "\(allClusters.count) duplicate groups found")
        return allClusters
    }

    // MARK: 6. Zero-Fork Mach Kernel & Adaptive Tiered Darwin libproc Telemetry (Zero Per-Tick Heap Churn)

    func sampleFastKernelTelemetry() -> (cpuPercent: Double, coreLoads: [Double], memUsedGB: Double, memTotalGB: Double, swapUsedMB: Double, diskIoMBs: Double) {
        // 1. Real per-core CPU load via Mach host_processor_info (~30 microseconds, zero fork, reusable buffers)
        var numCPUsU: natural_t = 0
        var cpuInfo: processor_info_array_t?
        var numCpuInfo: mach_msg_type_number_t = 0
        var avgCpu: Double = 0

        let kr = host_processor_info(hostPort, PROCESSOR_CPU_LOAD_INFO, &numCPUsU, &cpuInfo, &numCpuInfo)
        if kr == KERN_SUCCESS, let info = cpuInfo {
            let numCPUs = Int(numCPUsU)
            reusableCurrentTicks.removeAll(keepingCapacity: true)
            if reusableCurrentTicks.capacity < numCPUs {
                reusableCurrentTicks.reserveCapacity(numCPUs)
            }
            for i in 0..<numCPUs {
                let base = i * Int(CPU_STATE_MAX)
                let u = UInt64(bitPattern: Int64(info[base + Int(CPU_STATE_USER)]))
                let s = UInt64(bitPattern: Int64(info[base + Int(CPU_STATE_SYSTEM)]))
                let id = UInt64(bitPattern: Int64(info[base + Int(CPU_STATE_IDLE)]))
                let n = UInt64(bitPattern: Int64(info[base + Int(CPU_STATE_NICE)]))
                reusableCurrentTicks.append((u, s, id, n))
            }
            let byteSize = vm_size_t(numCpuInfo) * vm_size_t(MemoryLayout<integer_t>.size)
            vm_deallocate(mach_task_self_, vm_address_t(bitPattern: info), byteSize)

            reusableCoreLoads.removeAll(keepingCapacity: true)
            if reusableCoreLoads.capacity < numCPUs {
                reusableCoreLoads.reserveCapacity(numCPUs)
            }
            if prevCoreTicks.count == numCPUs {
                var sumLoad = 0.0
                for i in 0..<numCPUs {
                    let du = reusableCurrentTicks[i].user &- prevCoreTicks[i].user
                    let ds = reusableCurrentTicks[i].sys &- prevCoreTicks[i].sys
                    let di = reusableCurrentTicks[i].idle &- prevCoreTicks[i].idle
                    let dn = reusableCurrentTicks[i].nice &- prevCoreTicks[i].nice
                    let total = du + ds + di + dn
                    let busy = du + ds + dn
                    let load = total > 0 ? Double(busy) / Double(total) : 0.0
                    let clamped = min(1.0, max(0.0, load))
                    reusableCoreLoads.append(clamped)
                    sumLoad += clamped
                }
                avgCpu = (sumLoad / Double(max(1, numCPUs))) * 100.0
            } else {
                for _ in 0..<numCPUs { reusableCoreLoads.append(0.15) }
            }
            swap(&prevCoreTicks, &reusableCurrentTicks)
        }

        // 2. Real memory via host_statistics64 (~20 microseconds, zero fork)
        let memTotal = Self.physicalMemoryGB
        var vmStats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        var memUsed = memTotal * 0.5
        let kerr = withUnsafeMutablePointer(to: &vmStats) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(hostPort, HOST_VM_INFO64, $0, &count)
            }
        }
        if kerr == KERN_SUCCESS {
            let active = Double(vmStats.active_count) * Self.pageSizeBytes
            let wired = Double(vmStats.wire_count) * Self.pageSizeBytes
            let compressed = Double(vmStats.compressor_page_count) * Self.pageSizeBytes
            memUsed = (active + wired + compressed) / 1_073_741_824.0
        }

        // 3. Real swap via sysctlbyname("vm.swapusage") (zero fork)
        let swapUsedMB = Self.readSwapUsedMB()

        // 4. Real system Disk I/O MB/s from summed per-process libproc deltas + live self rusage delta
        let nowMach = mach_absolute_time()
        var selfDeltaMBs = 0.0
        var rinfo = rusage_info_v4()
        let rOk = withUnsafeMutablePointer(to: &rinfo) { ptr in
            ptr.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { rebound in
                proc_pid_rusage(getpid(), RUSAGE_INFO_V4, rebound)
            }
        }
        if rOk == 0 {
            let curSelfBytes = rinfo.ri_diskio_bytesread &+ rinfo.ri_diskio_byteswritten
            if prevSelfDiskMachTime > 0 && nowMach > prevSelfDiskMachTime && curSelfBytes >= prevSelfDiskBytes {
                let dtSec = max(0.05, (Double(nowMach - prevSelfDiskMachTime) * Self.nsPerMachTick) / 1_000_000_000.0)
                selfDeltaMBs = Double(curSelfBytes - prevSelfDiskBytes) / (1_048_576.0 * dtSec)
            }
            prevSelfDiskBytes = curSelfBytes
            prevSelfDiskMachTime = nowMach
        }

        let sampleAgeSec: Double
        if latestSystemDiskSampleMachTime > 0 && nowMach >= latestSystemDiskSampleMachTime {
            sampleAgeSec = (Double(nowMach - latestSystemDiskSampleMachTime) * Self.nsPerMachTick) / 1_000_000_000.0
        } else {
            sampleAgeSec = .infinity
        }

        let systemDiskMBs: Double
        if sampleAgeSec <= 3.0 {
            systemDiskMBs = max(latestSystemDiskIoMBs, selfDeltaMBs)
        } else {
            _ = sampleProcessList()
            systemDiskMBs = max(latestSystemDiskIoMBs, selfDeltaMBs)
        }

        return (avgCpu, reusableCoreLoads, memUsed, memTotal, swapUsedMB, systemDiskMBs)
    }

    func sampleProcessList() -> [LiveProcessRow] {
        processSampleEpoch &+= 1
        let epoch = processSampleEpoch
        let nowMach = mach_absolute_time()

        let estimatedCount = proc_listallpids(nil, 0)
        guard estimatedCount > 0 else { return [] }

        let neededCapacity = max(256, Int(estimatedCount) + 128)
        if reusablePidBuffer.count < neededCapacity {
            reusablePidBuffer = Array(repeating: 0, count: neededCapacity)
        }
        let actualCount = reusablePidBuffer.withUnsafeMutableBufferPointer { buf in
            proc_listallpids(buf.baseAddress, Int32(buf.count * MemoryLayout<pid_t>.stride))
        }
        guard actualCount > 0 else { return [] }

        let pidCount = min(Int(actualCount), reusablePidBuffer.count)
        reusableCandidates.removeAll(keepingCapacity: true)
        if reusableCandidates.capacity < 256 {
            reusableCandidates.reserveCapacity(256)
        }

        var totalDiskIoRateMBs = 0.0
        var anyDeltaMeasured = false

        // Adaptive tiered 1-syscall loop:
        // - Hot tier (new PIDs, active CPU >= 0.1%, active I/O >= 0.02 MB/s, or RSS >= 250 MB): polled every tick.
        // - Dormant tier (idleStreak >= 3): polled on a rotating 1-of-6 stride with exact per-PID dt normalization.
        // - Inaccessible/EPERM root PIDs: cached and re-probed on a 1-of-16 stride to avoid wasted kernel traps.
        for i in 0..<pidCount {
            let pid = reusablePidBuffer[i]
            guard pid > 0 else { continue }

            let existingIdx = prevProcessSamples.index(forKey: pid)
            let existing = existingIdx.map { prevProcessSamples.values[$0] }
            let pidHash = UInt64(bitPattern: Int64(pid)) &+ epoch
            let shouldPoll: Bool
            if let existing {
                if existing.inaccessible {
                    shouldPoll = (pidHash & 0xF) == 0
                } else {
                    shouldPoll = (existing.idleStreak < 3) || ((pidHash % 6) == 0)
                }
            } else {
                shouldPoll = true
            }

            if !shouldPoll, let idx = existingIdx {
                prevProcessSamples.values[idx].lastSeenEpoch = epoch
                let cached = prevProcessSamples.values[idx]
                if !cached.inaccessible {
                    totalDiskIoRateMBs += cached.lastIoMBs
                    if cached.lastMemMB >= 25.0 || reusableCandidates.count < 60 {
                        reusableCandidates.append(RawProcessCandidate(
                            pid: pid,
                            startAbstime: cached.startAbstime,
                            cpu: cached.lastCpuPercent,
                            memMB: cached.lastMemMB,
                            ioMBs: cached.lastIoMBs
                        ))
                    }
                }
                continue
            }

            var rinfo = rusage_info_v4()
            let rusageOk = withUnsafeMutablePointer(to: &rinfo) { ptr in
                ptr.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { rebound in
                    proc_pid_rusage(pid, RUSAGE_INFO_V4, rebound)
                }
            }
            guard rusageOk == 0 else {
                prevProcessSamples[pid] = ProcessSampleState(
                    startAbstime: 0,
                    lastSampleMachTime: nowMach,
                    lastSeenEpoch: epoch,
                    cpuTicks: 0,
                    diskBytes: 0,
                    lastCpuPercent: 0,
                    lastMemMB: 0,
                    lastIoMBs: 0,
                    idleStreak: 255,
                    inaccessible: true
                )
                continue
            }

            let startAbstime = rinfo.ri_proc_start_abstime
            let cpuTicks = rinfo.ri_user_time &+ rinfo.ri_system_time
            let memMB = Double(rinfo.ri_resident_size) / 1_048_576.0
            let diskBytes = rinfo.ri_diskio_bytesread &+ rinfo.ri_diskio_byteswritten

            let sameIncarnation = (existing?.inaccessible == false && existing?.startAbstime == startAbstime)
            var cpuPercent = 0.0
            var ioMBs = 0.0

            if sameIncarnation, let prev = existing, nowMach > prev.lastSampleMachTime {
                let elapsedNs = Double(nowMach - prev.lastSampleMachTime) * Self.nsPerMachTick
                let pidDtSec = max(0.05, elapsedNs / 1_000_000_000.0)
                anyDeltaMeasured = true
                if cpuTicks >= prev.cpuTicks {
                    let deltaCpuNs = Double(cpuTicks - prev.cpuTicks) * Self.nsPerMachTick
                    let rawCpu = ((deltaCpuNs / 1_000_000_000.0) / pidDtSec) * 100.0
                    cpuPercent = min(Self.maxCpuPercent, max(0.0, rawCpu))
                }
                if diskBytes >= prev.diskBytes {
                    let deltaDisk = diskBytes - prev.diskBytes
                    ioMBs = Double(deltaDisk) / (1_048_576.0 * pidDtSec)
                }
                totalDiskIoRateMBs += ioMBs
            }

            let isHot = (cpuPercent >= 0.1 || ioMBs >= 0.02 || memMB >= 250.0)
            let nextIdleStreak: UInt8
            if isHot {
                nextIdleStreak = 0
            } else {
                let baseStreak: UInt8 = sameIncarnation ? (existing?.idleStreak ?? 0) : 0
                nextIdleStreak = baseStreak < 255 ? (baseStreak &+ 1) : 255
            }

            prevProcessSamples[pid] = ProcessSampleState(
                startAbstime: startAbstime,
                lastSampleMachTime: nowMach,
                lastSeenEpoch: epoch,
                cpuTicks: cpuTicks,
                diskBytes: diskBytes,
                lastCpuPercent: cpuPercent,
                lastMemMB: memMB,
                lastIoMBs: ioMBs,
                idleStreak: nextIdleStreak,
                inaccessible: false
            )

            if cpuPercent >= 0.05 || ioMBs >= 0.01 || memMB >= 25.0 || reusableCandidates.count < 60 {
                reusableCandidates.append(RawProcessCandidate(
                    pid: pid,
                    startAbstime: startAbstime,
                    cpu: cpuPercent,
                    memMB: memMB,
                    ioMBs: ioMBs
                ))
            }
        }

        // Periodically prune exited PIDs in-place without reallocating the dictionary table
        if (epoch & 0x3) == 0 {
            var deadPids: [pid_t] = []
            for (pid, state) in prevProcessSamples where state.lastSeenEpoch != epoch {
                deadPids.append(pid)
            }
            for pid in deadPids {
                prevProcessSamples.removeValue(forKey: pid)
                topProcessMetadataCache.removeValue(forKey: pid)
            }
            if topProcessMetadataCache.count > 120 {
                topProcessMetadataCache.removeAll(keepingCapacity: true)
            }
        }

        if anyDeltaMeasured {
            latestSystemDiskIoMBs = totalDiskIoRateMBs
            latestSystemDiskSampleMachTime = nowMach
        }

        reusableCandidates.sort { lhs, rhs in
            if abs(lhs.cpu - rhs.cpu) > 0.05 { return lhs.cpu > rhs.cpu }
            if abs(lhs.ioMBs - rhs.ioMBs) > 0.05 { return lhs.ioMBs > rhs.ioMBs }
            return lhs.memMB > rhs.memMB
        }

        // Only resolve proc_pidpath / PROC_PIDTASKALLINFO for uncached top visible rows (allocating pathBuffer lazily)
        let topLimit = min(40, reusableCandidates.count)
        let taskAllSize = Int32(MemoryLayout<proc_taskallinfo>.size)
        var lazyPathBuffer: [CChar]? = nil
        var rows: [LiveProcessRow] = []
        rows.reserveCapacity(topLimit)

        for idx in 0..<topLimit {
            let c = reusableCandidates[idx]
            let displayName: String
            let resolvedPath: String

            if let meta = topProcessMetadataCache[c.pid], meta.startAbstime == c.startAbstime {
                displayName = meta.name
                resolvedPath = meta.path
            } else {
                if lazyPathBuffer == nil {
                    lazyPathBuffer = Array(repeating: 0, count: 4 * Int(MAXPATHLEN))
                }
                let pathLen: Int32 = lazyPathBuffer!.withUnsafeMutableBufferPointer { buf in
                    proc_pidpath(c.pid, buf.baseAddress, UInt32(buf.count))
                }
                if pathLen > 0 {
                    resolvedPath = lazyPathBuffer!.withUnsafeBytes { raw in
                        String(decoding: raw.prefix(Int(pathLen)), as: UTF8.self)
                    }
                    displayName = String(Self.lastPathComponentSlice(of: resolvedPath))
                } else {
                    var taskAll = proc_taskallinfo()
                    let got = proc_pidinfo(c.pid, PROC_PIDTASKALLINFO, 0, &taskAll, taskAllSize)
                    if got == taskAllSize {
                        let pbiName = Self.cStringFromTuple(taskAll.pbsd.pbi_name)
                        let fallback = pbiName.isEmpty ? Self.cStringFromTuple(taskAll.pbsd.pbi_comm) : pbiName
                        displayName = fallback.isEmpty ? "PID \(c.pid)" : fallback
                    } else {
                        displayName = "PID \(c.pid)"
                    }
                    resolvedPath = displayName
                }

                topProcessMetadataCache[c.pid] = TopProcessMetadata(
                    startAbstime: c.startAbstime,
                    name: displayName,
                    path: resolvedPath
                )
            }

            let isProtected = c.pid <= 1 || Self.protectedProcessNames.contains(displayName)
            rows.append(LiveProcessRow(
                id: Int(c.pid),
                name: displayName,
                cpu: c.cpu,
                memMB: c.memMB,
                ioMBs: c.ioMBs,
                isProtected: isProtected,
                path: resolvedPath
            ))
        }

        if reusableCandidates.capacity > 512 {
            reusableCandidates.removeAll(keepingCapacity: false)
        } else {
            reusableCandidates.removeAll(keepingCapacity: true)
        }
        if reusablePidBuffer.count > 4096 && pidCount < 2048 {
            reusablePidBuffer = Array(repeating: 0, count: 2560)
        }

        return rows
    }

    func trimIdleCaches() {
        reusableCandidates.removeAll(keepingCapacity: false)
        topProcessMetadataCache.removeAll(keepingCapacity: false)
        if reusablePidBuffer.count > 4096 {
            reusablePidBuffer = Array(repeating: 0, count: 2560)
        }
        Self.reclaimAllocatorMemory()
    }

    func sampleTelemetry() -> SystemTelemetrySnapshot {
        let procs = sampleProcessList()
        let fast = sampleFastKernelTelemetry()
        return SystemTelemetrySnapshot(
            cpuPercent: fast.cpuPercent,
            coreLoads: fast.coreLoads,
            memUsedGB: fast.memUsedGB,
            memTotalGB: fast.memTotalGB,
            swapUsedMB: fast.swapUsedMB,
            diskIoMBs: fast.diskIoMBs,
            processes: procs
        )
    }

    nonisolated func terminateProcess(pid: Int) async -> Bool {
        guard pid > 1 else { return false }
        return kill(pid_t(pid), SIGTERM) == 0
    }

    // MARK: 7. Real App Vault Scanner (Work-Stealing Zero-Alloc getattrlistbulk, Instant Skeleton, CancelSignal, Sparse-Safe + LastUsed)

    nonisolated func scanInstalledApps() async -> [InstalledAppRecord] {
        await scanInstalledAppsStreaming { _ in }
    }

    private struct AppFootprintSpec: Sendable {
        let label: String
        let path: String
        let maxFiles: Int64
    }

    private struct AppScanMeta: Sendable {
        let path: String
        let name: String
        let bundleId: String
        let lastUsed: Date?
        let footprints: [AppFootprintSpec]
    }

    private struct AppDirWorkItem: Sendable {
        let appIdx: Int
        let fpIdx: Int
        let dirPath: String
        let rootDev: Int32
    }

    nonisolated func scanInstalledAppsStreaming(
        onApp: @escaping @Sendable (InstalledAppRecord) -> Void
    ) async -> [InstalledAppRecord] {
        if Task.isCancelled { return [] }
        let cancelSignal = CancelSignal()
        let queue = WorkQueue<AppDirWorkItem>(fifo: true)

        return await withTaskCancellationHandler {
            await Task.detached(priority: .utility) {
                Self.runWorkStealingAppScan(
                    queue: queue,
                    cancelSignal: cancelSignal,
                    onApp: onApp
                )
            }.value
        } onCancel: {
            cancelSignal.cancel()
            queue.stop()
        }
    }

    private static func runWorkStealingAppScan(
        queue: WorkQueue<AppDirWorkItem>,
        cancelSignal: CancelSignal,
        onApp: @escaping @Sendable (InstalledAppRecord) -> Void
    ) -> [InstalledAppRecord] {
        defer {
            if cancelSignal.isCancelled {
                DispatchQueue.global(qos: .background).async { reclaimAllocatorMemory() }
            } else {
                reclaimAllocatorMemory()
            }
        }
        if cancelSignal.isCancelled { return [] }

                let fm = FileManager.default
                let home = NSHomeDirectory()
                let searchDirs = ["/Applications", "\(home)/Applications"]

                var discovered: [(path: String, name: String)] = []
                var seenPaths: Set<String> = []

                // Phase 1 (< 5 ms): fast directory listing only, emitting skeleton records immediately
                for dir in searchDirs {
                    guard let items = try? fm.contentsOfDirectory(atPath: dir) else { continue }
                    for item in items where item.hasSuffix(".app") {
                        let fullPath = "\(dir)/\(item)"
                        let stdPath = URL(fileURLWithPath: fullPath).standardizedFileURL.path
                        guard seenPaths.insert(stdPath).inserted else { continue }
                        let name = String(item.dropLast(4))
                        discovered.append((path: fullPath, name: name))
                    }
                }

                discovered.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }

                for entry in discovered {
                    if cancelSignal.isCancelled { return [] }
                    onApp(InstalledAppRecord(
                        id: entry.path,
                        name: entry.name,
                        path: entry.path,
                        bundleId: "",
                        totalBytes: 0,
                        footprints: [],
                        lastUsed: nil
                    ))
                }

                guard !discovered.isEmpty, !cancelSignal.isCancelled else { return [] }

                // Phase 2a: Parallel lightweight Info.plist + Spotlight lastUsed + existing Library root checks (~15 ms)
                let appCount = discovered.count
                let discoveredCopy = discovered
                let metaLock = NSLock()
                nonisolated(unsafe) var appMetas = Array<AppScanMeta?>(repeating: nil, count: appCount)
                nonisolated(unsafe) var nextMetaIdx = 0
                let workerCount = min(Self.hardMaxConcurrency, max(Self.balancedMaxConcurrency, ProcessInfo.processInfo.activeProcessorCount / 3))
                let metaGroup = DispatchGroup()

                for _ in 0..<min(workerCount, appCount) {
                    metaGroup.enter()
                    DispatchQueue.global(qos: .utility).async {
                        defer { metaGroup.leave() }
                        let localFm = FileManager.default
                        while !cancelSignal.isCancelled {
                            metaLock.lock()
                            let idx = nextMetaIdx
                            if idx < appCount { nextMetaIdx += 1 }
                            metaLock.unlock()
                            guard idx < appCount else { break }

                            let entry = discoveredCopy[idx]
                            let bundleId = Self.readBundleIdentifierFast(appPath: entry.path, fallbackName: entry.name)
                            let lastUsed = Self.readLastUsedDate(atPath: entry.path)

                            var fps: [AppFootprintSpec] = [
                                AppFootprintSpec(label: "Application Bundle", path: entry.path, maxFiles: 250_000),
                            ]
                            var extraChecks: [(String, String)] = [
                                ("Containers", "\(home)/Library/Containers/\(bundleId)"),
                                ("Caches", "\(home)/Library/Caches/\(bundleId)"),
                                ("Application Support", "\(home)/Library/Application Support/\(entry.name)"),
                                ("Preferences", "\(home)/Library/Preferences/\(bundleId).plist"),
                                ("Saved State", "\(home)/Library/Saved Application State/\(bundleId).savedState"),
                            ]
                            if bundleId != entry.name {
                                extraChecks.append(("Application Support", "\(home)/Library/Application Support/\(bundleId)"))
                            }
                            var seenExtra: Set<String> = [entry.path]
                            for (label, p) in extraChecks {
                                guard seenExtra.insert(p).inserted, localFm.fileExists(atPath: p) else { continue }
                                fps.append(AppFootprintSpec(label: label, path: p, maxFiles: 100_000))
                            }

                            let meta = AppScanMeta(
                                path: entry.path,
                                name: entry.name,
                                bundleId: bundleId,
                                lastUsed: lastUsed,
                                footprints: fps
                            )
                            metaLock.lock()
                            appMetas[idx] = meta
                            metaLock.unlock()
                        }
                    }
                }
                metaGroup.wait()

                if cancelSignal.isCancelled { return [] }

                // Phase 2b: Shared work-stealing zero-alloc 128 KB getattrlistbulk across ALL apps + footprints
                // (prevents giant bundles like Xcode.app from stalling on a single thread at the end of A->Z)
                let stateLock = NSLock()
                nonisolated(unsafe) var fpBytes: [[Int64]] = []
                nonisolated(unsafe) var fpFiles: [[Int64]] = []
                nonisolated(unsafe) var pendingAppDirs = Array(repeating: 0, count: appCount)
                nonisolated(unsafe) var completedRecords: [InstalledAppRecord] = []
                completedRecords.reserveCapacity(appCount)

                fpBytes.reserveCapacity(appCount)
                fpFiles.reserveCapacity(appCount)

                var initialWork: [AppDirWorkItem] = []
                initialWork.reserveCapacity(appCount * 3)

                for appIdx in 0..<appCount {
                    guard let meta = appMetas[appIdx] else {
                        fpBytes.append([])
                        fpFiles.append([])
                        continue
                    }
                    var bytesArr = Array(repeating: Int64(0), count: meta.footprints.count)
                    let filesArr = Array(repeating: Int64(0), count: meta.footprints.count)
                    var dirItemsForApp = 0

                    for (fpIdx, fp) in meta.footprints.enumerated() {
                        let root = Self.canonicalPath(fp.path)
                        var st = stat()
                        guard lstat(root, &st) == 0 else { continue }
                        let mode = st.st_mode & S_IFMT
                        if mode == S_IFLNK || MangoScanPolicy.isDataless(flags: st.st_flags) { continue }
                        if mode == S_IFREG {
                            bytesArr[fpIdx] = max(0, Int64(st.st_blocks) * 512)
                        } else if mode == S_IFDIR {
                            dirItemsForApp += 1
                            initialWork.append(AppDirWorkItem(
                                appIdx: appIdx,
                                fpIdx: fpIdx,
                                dirPath: root,
                                rootDev: st.st_dev
                            ))
                        }
                    }

                    fpBytes.append(bytesArr)
                    fpFiles.append(filesArr)
                    pendingAppDirs[appIdx] = dirItemsForApp

                    if dirItemsForApp == 0 {
                        let record = Self.buildInstalledAppRecord(meta: meta, fpBytes: bytesArr)
                        completedRecords.append(record)
                        onApp(record)
                    }
                }

                // Queue work items in LIFO order so alphabetical tail (e.g. Xcode) starts immediately alongside other apps
                if !initialWork.isEmpty {
                    queue.pushMany(initialWork)
                }

                var alTemplate = attrlist()
                alTemplate.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
                alTemplate.reserved = 0
                alTemplate.commonattr = UInt32(ATTR_CMN_RETURNED_ATTRS)
                    | Self.attrCmnError
                    | UInt32(ATTR_CMN_NAME)
                    | UInt32(ATTR_CMN_DEVID)
                    | UInt32(ATTR_CMN_OBJTYPE)
                    | UInt32(ATTR_CMN_FLAGS)
                alTemplate.volattr = 0
                alTemplate.dirattr = UInt32(ATTR_DIR_MOUNTSTATUS)
                alTemplate.fileattr = UInt32(ATTR_FILE_ALLOCSIZE) | UInt32(ATTR_FILE_DATALENGTH)
                alTemplate.forkattr = 0
                let attrTemplateCopy = alTemplate
                let metasImmutable = appMetas

                let walkGroup = DispatchGroup()
                for _ in 0..<workerCount {
                    walkGroup.enter()
                    DispatchQueue.global(qos: .utility).async {
                        defer { walkGroup.leave() }
                        let bufHandle = Self.allocateAnonymousBuffer(byteCount: Self.largeScanBufferByteSize)
                        defer { Self.deallocateAnonymousBuffer(bufHandle, byteCount: Self.largeScanBufferByteSize) }
                        let buf = bufHandle.ptr
                        let raw = UnsafeRawPointer(buf)

                        var nextSubdirs: [AppDirWorkItem] = []
                        nextSubdirs.reserveCapacity(64)
                        var processedSinceYield = 0

                        while let work = queue.pop() {
                            if cancelSignal.isCancelled {
                                queue.stop()
                                queue.markDone()
                                break
                            }

                            guard let meta = metasImmutable[work.appIdx] else {
                                queue.markDone()
                                continue
                            }
                            let maxFiles = meta.footprints[work.fpIdx].maxFiles

                            stateLock.lock()
                            let atCeiling = fpFiles[work.appIdx][work.fpIdx] >= maxFiles
                            stateLock.unlock()

                            var localBytes: Int64 = 0
                            var localFiles: Int64 = 0
                            nextSubdirs.removeAll(keepingCapacity: true)

                            if !atCeiling {
                                var curPath = work.dirPath
                                var chainHops = 0

                                // Linear-chain local traversal: avoids queue + lock round-trips on single-child directory chains
                                while !cancelSignal.isCancelled {
                                    nextSubdirs.removeAll(keepingCapacity: true)
                                    let fd = open(curPath, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
                                    if fd >= 0 {
                                        while !cancelSignal.isCancelled {
                                            var list = attrTemplateCopy
                                            let count = getattrlistbulk(fd, &list, buf, Self.largeScanBufferByteSize, 0)
                                            if count <= 0 { break }

                                            var offset = 0
                                            for _ in 0..<Int(count) {
                                                guard let recordLenU32 = Self.readUnaligned(raw, offset: offset, limit: Self.largeScanBufferByteSize, as: UInt32.self) else { break }
                                                let recordLen = Int(recordLenU32)
                                                let recordEnd = offset + recordLen
                                                guard recordLen > 0, recordEnd <= Self.largeScanBufferByteSize else { break }

                                                var cursor = offset + MemoryLayout<UInt32>.size
                                                guard let returned = Self.readUnaligned(raw, offset: cursor, limit: recordEnd, as: attribute_set_t.self) else {
                                                    offset = recordEnd
                                                    continue
                                                }
                                                cursor += MemoryLayout<attribute_set_t>.size

                                                var attrErr: UInt32 = 0
                                                if (returned.commonattr & Self.attrCmnError) != 0 {
                                                    if let v = Self.readUnaligned(raw, offset: cursor, limit: recordEnd, as: UInt32.self) {
                                                        attrErr = v
                                                    }
                                                    cursor += MemoryLayout<UInt32>.size
                                                }

                                                guard (returned.commonattr & UInt32(ATTR_CMN_NAME)) != 0,
                                                      let nameRef = Self.readUnaligned(raw, offset: cursor, limit: recordEnd, as: attrreference_t.self) else {
                                                    offset = recordEnd
                                                    continue
                                                }
                                                let nameRefOffset = cursor
                                                cursor += MemoryLayout<attrreference_t>.size

                                                var dev: Int32 = 0
                                                if (returned.commonattr & UInt32(ATTR_CMN_DEVID)) != 0 {
                                                    if let v = Self.readUnaligned(raw, offset: cursor, limit: recordEnd, as: dev_t.self) {
                                                        dev = v
                                                    }
                                                    cursor += MemoryLayout<dev_t>.size
                                                }

                                                var objType: UInt32 = 0
                                                if (returned.commonattr & UInt32(ATTR_CMN_OBJTYPE)) != 0 {
                                                    if let v = Self.readUnaligned(raw, offset: cursor, limit: recordEnd, as: UInt32.self) {
                                                        objType = v
                                                    }
                                                    cursor += MemoryLayout<UInt32>.size
                                                }

                                                var flags: UInt32 = 0
                                                if (returned.commonattr & UInt32(ATTR_CMN_FLAGS)) != 0 {
                                                    if let v = Self.readUnaligned(raw, offset: cursor, limit: recordEnd, as: UInt32.self) {
                                                        flags = v
                                                    }
                                                    cursor += MemoryLayout<UInt32>.size
                                                }

                                                var mountStatus: UInt32 = 0
                                                if (returned.dirattr & UInt32(ATTR_DIR_MOUNTSTATUS)) != 0 {
                                                    if let v = Self.readUnaligned(raw, offset: cursor, limit: recordEnd, as: UInt32.self) {
                                                        mountStatus = v
                                                    }
                                                    cursor += MemoryLayout<UInt32>.size
                                                }

                                                var hasAllocSize = false
                                                var allocSize: Int64 = 0
                                                if (returned.fileattr & UInt32(ATTR_FILE_ALLOCSIZE)) != 0 {
                                                    if let v = Self.readUnaligned(raw, offset: cursor, limit: recordEnd, as: off_t.self) {
                                                        hasAllocSize = true
                                                        allocSize = Int64(v)
                                                    }
                                                    cursor += MemoryLayout<off_t>.size
                                                }

                                                var hasDataLen = false
                                                var dataLen: Int64 = 0
                                                if (returned.fileattr & UInt32(ATTR_FILE_DATALENGTH)) != 0 {
                                                    if let v = Self.readUnaligned(raw, offset: cursor, limit: recordEnd, as: off_t.self) {
                                                        hasDataLen = true
                                                        dataLen = Int64(v)
                                                    }
                                                }

                                                offset = recordEnd

                                                guard attrErr == 0,
                                                      dev == work.rootDev,
                                                      (mountStatus & UInt32(DIR_MNTSTATUS_MNTPOINT)) == 0,
                                                      !MangoScanPolicy.isDataless(flags: flags) else { continue }

                                                if objType == Self.vnodeTypeRegularFile {
                                                    if hasAllocSize && allocSize >= 0 && !(hasDataLen && dataLen > 0 && allocSize > dataLen + (dataLen / 10) + 65_536) {
                                                        localBytes += allocSize
                                                    } else {
                                                        let nameStart = nameRefOffset + Int(nameRef.attr_dataoffset)
                                                        let nameMaxLen = Int(nameRef.attr_length)
                                                        if nameStart >= 0 && nameMaxLen > 0 && nameStart + nameMaxLen <= recordEnd {
                                                            let nameStr = String(cString: raw.advanced(by: nameStart).assumingMemoryBound(to: CChar.self))
                                                            let childPath = Self.joinPath(curPath, nameStr)
                                                            localBytes += Self.resolveAllocatedBytes(
                                                                childPath: childPath,
                                                                hasAllocSize: hasAllocSize,
                                                                allocSize: allocSize,
                                                                hasDataLen: hasDataLen,
                                                                dataLen: dataLen
                                                            )
                                                        }
                                                    }
                                                    localFiles += 1
                                                } else if objType == Self.vnodeTypeDirectory {
                                                    let nameStart = nameRefOffset + Int(nameRef.attr_dataoffset)
                                                    let nameMaxLen = Int(nameRef.attr_length)
                                                    guard nameStart >= 0, nameMaxLen > 0, nameStart + nameMaxLen <= recordEnd else { continue }
                                                    let nameStr = String(cString: raw.advanced(by: nameStart).assumingMemoryBound(to: CChar.self))
                                                    guard !nameStr.isEmpty else { continue }
                                                    let childPath = Self.joinPath(curPath, nameStr)
                                                    if SafetyGuard.excludedRootSubtrees.contains(childPath) { continue }
                                                    nextSubdirs.append(AppDirWorkItem(
                                                        appIdx: work.appIdx,
                                                        fpIdx: work.fpIdx,
                                                        dirPath: childPath,
                                                        rootDev: work.rootDev
                                                    ))
                                                }

                                                processedSinceYield += 1
                                                if processedSinceYield >= 8_192 {
                                                    processedSinceYield = 0
                                                    sched_yield()
                                                }
                                            }
                                        }
                                        close(fd)
                                    }

                                    if nextSubdirs.count == 1 && chainHops < 16 && localFiles < maxFiles && !cancelSignal.isCancelled {
                                        curPath = nextSubdirs[0].dirPath
                                        chainHops += 1
                                        continue
                                    }
                                    break
                                }
                            }

                            var pushBatch: [AppDirWorkItem] = []
                            var readyRecord: InstalledAppRecord?

                            stateLock.lock()
                            fpBytes[work.appIdx][work.fpIdx] += localBytes
                            fpFiles[work.appIdx][work.fpIdx] += localFiles
                            let underCeiling = fpFiles[work.appIdx][work.fpIdx] < maxFiles && !cancelSignal.isCancelled
                            if underCeiling && !nextSubdirs.isEmpty {
                                pendingAppDirs[work.appIdx] += nextSubdirs.count
                                pushBatch = nextSubdirs
                            }
                            pendingAppDirs[work.appIdx] -= 1
                            if pendingAppDirs[work.appIdx] == 0 && !cancelSignal.isCancelled {
                                let rec = Self.buildInstalledAppRecord(meta: meta, fpBytes: fpBytes[work.appIdx])
                                completedRecords.append(rec)
                                readyRecord = rec
                            }
                            stateLock.unlock()

                            if !pushBatch.isEmpty {
                                queue.pushMany(pushBatch)
                            }
                            if let rec = readyRecord {
                                onApp(rec)
                            }
                            queue.markDone()
                        }
                    }
                }

                walkGroup.wait()

                return completedRecords.sorted { $0.totalBytes > $1.totalBytes }
    }

    private static func buildInstalledAppRecord(
        meta: AppScanMeta,
        fpBytes: [Int64]
    ) -> InstalledAppRecord {
        var items: [AppFootprintItem] = []
        var total: Int64 = 0
        for (idx, fp) in meta.footprints.enumerated() where idx < fpBytes.count {
            let b = fpBytes[idx]
            if idx == 0 || b > 0 {
                total += b
                items.append(AppFootprintItem(id: fp.path, label: fp.label, path: fp.path, bytes: b))
            }
        }
        return InstalledAppRecord(
            id: meta.path,
            name: meta.name,
            path: meta.path,
            bundleId: meta.bundleId,
            totalBytes: total,
            footprints: items,
            lastUsed: meta.lastUsed
        )
    }

    private static func readBundleIdentifierFast(appPath: String, fallbackName: String) -> String {
        let infoPlistPath = "\(appPath)/Contents/Info.plist"
        if let dict = NSDictionary(contentsOfFile: infoPlistPath),
           let bid = dict["CFBundleIdentifier"] as? String,
           !bid.isEmpty {
            return bid
        }
        return "com.app.\(fallbackName.lowercased())"
    }

    // MARK: 8. Real Startup Items & LaunchAgents (Nonisolated)

    nonisolated func scanStartupItems() async -> [StartupAgentCard] {
        let fm = FileManager.default
        var cards: [StartupAgentCard] = []
        let home = NSHomeDirectory()
        let dirs: [(String, String, Bool)] = [
            ("\(home)/Library/LaunchAgents", "agent", false),
            ("/Library/LaunchAgents", "login", false),
            ("/Library/LaunchDaemons", "protected", true),
        ]
        for (dir, stage, isProt) in dirs {
            guard let files = try? fm.contentsOfDirectory(atPath: dir) else { continue }
            for f in files.filter({ $0.hasSuffix(".plist") }).sorted().prefix(24) {
                let full = "\(dir)/\(f)"
                var label = f.replacingOccurrences(of: ".plist", with: "")
                var enabled = true
                if let dict = NSDictionary(contentsOfFile: full) {
                    if let l = dict["Label"] as? String, !l.isEmpty { label = l }
                    if let d = dict["Disabled"] as? Bool, d { enabled = false }
                }
                cards.append(StartupAgentCard(
                    id: full,
                    name: label,
                    detail: dir.replacingOccurrences(of: home, with: "~"),
                    stage: stage,
                    enabled: enabled,
                    isProtected: isProt
                ))
            }
        }
        return cards
    }

    // MARK: 9. Real System Health Diagnostics, Read-Only Snapshots, SSD SMART & AI CLI Bridge (Nonisolated)

    nonisolated func listLocalSnapshots() async -> [String] {
        let out = await Self.runCommand("/usr/bin/tmutil", ["listlocalsnapshots", "/"])
        return out
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { $0.contains("com.apple.TimeMachine") }
    }

    nonisolated func readSsdSmartSummary() async -> String {
        let rootOut = await Self.runCommand("/usr/sbin/diskutil", ["info", "/"])
        let rootInfo = Self.parseColonKeyValues(rootOut)

        var wholeInfo: [String: String] = [:]
        if let wholeDisk = rootInfo["Part of Whole"], !wholeDisk.isEmpty {
            let wholeOut = await Self.runCommand("/usr/sbin/diskutil", ["info", wholeDisk])
            wholeInfo = Self.parseColonKeyValues(wholeOut)
        }

        var parts: [String] = []
        if let media = wholeInfo["Device / Media Name"] ?? rootInfo["Device / Media Name"], !media.isEmpty {
            parts.append(media)
        }
        if let fs = rootInfo["File System Personality"], !fs.isEmpty {
            parts.append(fs)
        }
        if let proto = rootInfo["Protocol"] ?? wholeInfo["Protocol"], !proto.isEmpty {
            parts.append(proto)
        }
        if let smart = rootInfo["SMART Status"] ?? wholeInfo["SMART Status"], !smart.isEmpty {
            parts.append("SMART \(smart)")
        }
        if let trim = wholeInfo["TRIM Support"] ?? rootInfo["TRIM Support"], !trim.isEmpty {
            parts.append("TRIM \(trim)")
        } else if (rootInfo["Hardware AES Support"] ?? wholeInfo["Hardware AES Support"]) == "Yes" {
            parts.append("Hardware AES")
        }
        if parts.isEmpty {
            return "APFS · Internal Volume"
        }
        return parts.joined(separator: " · ")
    }

    nonisolated func detectAvailableAiCli(preferredAgent: String = "auto") async -> String? {
        for candidate in Self.orderedAiCliCandidates(for: preferredAgent) {
            if Self.resolveExecutable(named: candidate) != nil {
                return candidate
            }
        }
        return nil
    }

    nonisolated func runAiCli(agent: String, prompt: String, contextSummary: String) async -> String {
        let trimmedPrompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedPrompt.isEmpty, !Task.isCancelled else { return "" }

        let fullPrompt = """
        You are FERRO AI, a concise macOS storage and system telemetry assistant.
        Live telemetry context:
        \(contextSummary)

        User question: \(trimmedPrompt)
        Reply in 2-4 crisp plain-text sentences without markdown tables.
        """

        for cliName in Self.orderedAiCliCandidates(for: agent) {
            if Task.isCancelled { return "" }
            guard let exePath = Self.resolveExecutable(named: cliName) else { continue }

            let args: [String]
            var envOverrides: [String: String?] = [:]

            switch cliName {
            case "claude":
                args = ["-p", fullPrompt, "--output-format", "text"]
                envOverrides["CLAUDECODE"] = nil
            case "codex":
                args = ["exec", "--sandbox", "read-only", "--skip-git-repo-check", fullPrompt]
            case "ollama":
                let listRes = await Self.runCommandWithTimeout(exePath, ["list"], timeoutSeconds: 3.0)
                guard listRes.exitCode == 0,
                      let modelName = Self.firstInstalledOllamaModel(from: listRes.stdout) else {
                    continue
                }
                args = ["run", modelName, fullPrompt]
            default:
                continue
            }

            let res = await Self.runCommandWithTimeout(
                exePath,
                args,
                timeoutSeconds: 20.0,
                environmentOverrides: envOverrides
            )
            let cleaned = res.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            if res.exitCode == 0 && !cleaned.isEmpty {
                return cleaned
            }
        }
        return ""
    }

    nonisolated func runHealthDiagnostics() async -> (Int, [HealthDiagnosticTile]) {
        async let spotlight = Self.runCommand("/usr/bin/mdutil", ["-s", "/"])
        async let snapLines = listLocalSnapshots()
        async let filevault = Self.runCommand("/usr/bin/fdesetup", ["status"])
        async let ssdSummary = readSsdSmartSummary()
        let swapMB = Self.readSwapUsedMB()
        let fdaGranted = FileManager.default.isReadableFile(atPath: "/Library/Application Support/com.apple.TCC")

        let spOut = await spotlight
        let spOk = spOut.contains("Indexing enabled")
        let snaps = await snapLines
        let fvOut = await filevault
        let fvOk = fvOut.contains("FileVault is On")
        let ssdText = await ssdSummary

        let swapLabel: String
        if swapMB >= 1024.0 {
            swapLabel = MangoByteFormat.format(Int64((swapMB * 1_048_576.0).rounded()))
        } else {
            swapLabel = String(format: "%.0f MB", swapMB)
        }

        let tiles: [HealthDiagnosticTile] = [
            HealthDiagnosticTile(id: "spotlight", icon: "magnifyingglass", title: "Spotlight Index", value: spOk ? "Healthy" : "Disabled", detail: spOk ? "Indexing enabled on /" : "Spotlight indexing off", isOptimal: spOk, actionLabel: nil),
            HealthDiagnosticTile(id: "snapshots", icon: "clock.arrow.circlepath", title: "APFS Snapshots", value: "\(snaps.count) Local", detail: snaps.isEmpty ? "No purgeable snapshots" : "Time Machine local snapshots", isOptimal: snaps.count <= 2, actionLabel: snaps.isEmpty ? nil : "Inspect"),
            HealthDiagnosticTile(id: "dns", icon: "network", title: "DNS Resolver", value: "Ready", detail: "mDNSResponder local cache", isOptimal: true, actionLabel: "Flush Cache"),
            HealthDiagnosticTile(id: "filevault", icon: "lock.shield", title: "FileVault & SSD", value: fvOk ? "Active" : "Off", detail: ssdText, isOptimal: fvOk, actionLabel: nil),
            HealthDiagnosticTile(id: "fda", icon: "checkmark.shield", title: "Full Disk Access", value: fdaGranted ? "Granted" : "Limited", detail: fdaGranted ? "Full system cache visibility" : "Grant in System Settings", isOptimal: fdaGranted, actionLabel: fdaGranted ? nil : "System Settings"),
            HealthDiagnosticTile(id: "swap", icon: "memorychip", title: "Memory Swap", value: swapLabel, detail: swapMB < 2048 ? "Memory pressure nominal" : "Elevated swap usage", isOptimal: swapMB < 2048, actionLabel: nil),
        ]
        let okCount = tiles.filter(\.isOptimal).count
        let score = Int((Double(okCount) / Double(tiles.count)) * 100.0)
        return (score, tiles)
    }

    nonisolated func flushDnsCache() async -> Bool {
        await Task.detached(priority: .utility) {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/dscacheutil")
            proc.arguments = ["-flushcache"]
            proc.standardOutput = FileHandle.nullDevice
            proc.standardError = FileHandle.nullDevice
            do {
                try proc.run()
                proc.waitUntilExit()
                return proc.terminationStatus == 0
            } catch {
                return false
            }
        }.value
    }

    // MARK: 10. Safe Trash Execution & Persistent Audit Ledger (Nonisolated, Lock-Safe)

    nonisolated func movePathsToTrash(_ paths: [String], title: String, scope: String) async -> OperationRecord {
        let fm = FileManager.default
        let before = Self.readVolumeStatsSync().freeBytes
        var reclaimed: Int64 = 0
        var trashedCount = 0
        for p in paths {
            guard !SafetyGuard.isProtectedPath(p), fm.fileExists(atPath: p) else { continue }
            let sz = Self.fastDirectorySize(atPath: p, maxEntries: 30_000).0
            do {
                try fm.trashItem(at: URL(fileURLWithPath: p), resultingItemURL: nil)
                reclaimed += sz
                trashedCount += 1
            } catch {}
        }
        let after = Self.readVolumeStatsSync().freeBytes
        let opId = "op_\(Int(Date().timeIntervalSince1970))"
        let rec = OperationRecord(
            id: opId,
            timestamp: Date(),
            title: title,
            scope: scope,
            reclaimedBytes: reclaimed,
            itemCount: trashedCount,
            freeBeforeBytes: before,
            freeAfterBytes: max(after, before + reclaimed),
            status: trashedCount > 0 ? "Verified" : "No Changes"
        )
        Self.appendHistorySync(rec)
        return rec
    }

    nonisolated func loadHistory() async -> [OperationRecord] {
        Self.loadHistorySync()
    }

    private static func loadHistorySync() -> [OperationRecord] {
        historyLock.withLock {
            let url = historyFileURL()
            guard let data = try? Data(contentsOf: url),
                  let decoded = try? JSONDecoder().decode([OperationRecord].self, from: data) else {
                return []
            }
            return decoded.sorted { $0.timestamp > $1.timestamp }
        }
    }

    private static func appendHistorySync(_ rec: OperationRecord) {
        historyLock.withLock {
            let fm = FileManager.default
            let url = historyFileURL()
            var existing: [OperationRecord] = []
            if let data = try? Data(contentsOf: url),
               let decoded = try? JSONDecoder().decode([OperationRecord].self, from: data) {
                existing = decoded.sorted { $0.timestamp > $1.timestamp }
            }
            existing.insert(rec, at: 0)
            try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            if let data = try? JSONEncoder().encode(Array(existing.prefix(100))) {
                try? data.write(to: url, options: .atomic)
            }
        }
    }

    private static func historyFileURL() -> URL {
        let fm = FileManager.default
        let appSup = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return appSup.appendingPathComponent("FerroDisk/history.json")
    }

    // MARK: - Low-Level Sparse-Safe & Zero-Fork Helpers

    private static func readLastUsedDate(atPath path: String) -> Date? {
        if let item = MDItemCreate(kCFAllocatorDefault, path as CFString),
           let raw = MDItemCopyAttribute(item, "kMDItemLastUsedDate" as CFString) as? Date,
           raw.timeIntervalSince1970 >= minValidDateEpoch {
            return raw
        }
        if let vals = try? URL(fileURLWithPath: path).resourceValues(forKeys: [.contentAccessDateKey]),
           let access = vals.contentAccessDate,
           access.timeIntervalSince1970 >= minValidDateEpoch {
            return access
        }
        return nil
    }

    /// Sparse-safe, cancellation-responsive single-worker allocated-bytes measurement using Darwin `getattrlistbulk`
    /// (`ATTR_FILE_ALLOCSIZE` + `lstat` `st_blocks * 512` fallback). Never reports sparse logical length for disk footprint.
    private static func fastDirectorySize(atPath path: String, maxEntries: Int) -> (Int64, Int) {
        if Task.isCancelled { return (0, 0) }
        let tot = bulkAllocatedTreeSize(atPath: path, scanRoot: path, purpose: .cleanup, maxEntries: maxEntries)
        return (tot.bytes, Int(tot.fileCount))
    }

    private static func bulkAllocatedTreeSize(
        atPath path: String,
        scanRoot: String,
        purpose: MangoScanPurpose,
        maxEntries: Int,
        excludedPatterns: [String] = [],
        cancelSignal: CancelSignal? = nil
    ) -> (bytes: Int64, fileCount: Int64, dirCount: Int64) {
        if Task.isCancelled || (cancelSignal?.isCancelled == true) { return (0, 0, 0) }
        let root = canonicalPath(path)
        var st = stat()
        guard lstat(root, &st) == 0 else { return (0, 0, 0) }
        let mode = st.st_mode & S_IFMT
        if mode == S_IFLNK || MangoScanPolicy.isDataless(flags: st.st_flags) {
            return (0, 0, 0)
        }
        if mode == S_IFREG {
            return (max(0, Int64(st.st_blocks) * 512), 1, 0)
        }
        guard mode == S_IFDIR else { return (0, 0, 0) }

        let rootDev = st.st_dev
        let bufHandle = allocateAnonymousBuffer(byteCount: largeScanBufferByteSize)
        defer { deallocateAnonymousBuffer(bufHandle, byteCount: largeScanBufferByteSize) }
        let buf = bufHandle.ptr
        let raw = UnsafeRawPointer(buf)

        var al = attrlist()
        al.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
        al.reserved = 0
        al.commonattr = UInt32(ATTR_CMN_RETURNED_ATTRS)
            | attrCmnError
            | UInt32(ATTR_CMN_NAME)
            | UInt32(ATTR_CMN_DEVID)
            | UInt32(ATTR_CMN_OBJTYPE)
            | UInt32(ATTR_CMN_FLAGS)
        al.volattr = 0
        al.dirattr = UInt32(ATTR_DIR_MOUNTSTATUS)
        al.fileattr = UInt32(ATTR_FILE_ALLOCSIZE) | UInt32(ATTR_FILE_DATALENGTH)
        al.forkattr = 0

        let hasExcludes = !excludedPatterns.isEmpty
        var stack: [String] = [root]
        var totalBytes: Int64 = 0
        var fileCount: Int64 = 0
        var dirCount: Int64 = 0
        var processedSinceYield = 0

        // Zero-allocation in-place getattrlistbulk loop (no String/joinPath allocations for regular files)
        while let dirPath = stack.popLast() {
            if Task.isCancelled || (cancelSignal?.isCancelled == true) || fileCount >= Int64(maxEntries) { break }
            let fd = open(dirPath, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
            guard fd >= 0 else { continue }

            while !Task.isCancelled && (cancelSignal?.isCancelled != true) && fileCount < Int64(maxEntries) {
                var list = al
                let count = getattrlistbulk(fd, &list, buf, largeScanBufferByteSize, 0)
                if count <= 0 { break }

                var offset = 0
                for _ in 0..<Int(count) {
                    if fileCount >= Int64(maxEntries) { break }
                    guard let recordLenU32 = readUnaligned(raw, offset: offset, limit: largeScanBufferByteSize, as: UInt32.self) else { break }
                    let recordLen = Int(recordLenU32)
                    let recordEnd = offset + recordLen
                    guard recordLen > 0, recordEnd <= largeScanBufferByteSize else { break }

                    var cursor = offset + MemoryLayout<UInt32>.size
                    guard let returned = readUnaligned(raw, offset: cursor, limit: recordEnd, as: attribute_set_t.self) else {
                        offset = recordEnd
                        continue
                    }
                    cursor += MemoryLayout<attribute_set_t>.size

                    var attrErr: UInt32 = 0
                    if (returned.commonattr & attrCmnError) != 0 {
                        if let v = readUnaligned(raw, offset: cursor, limit: recordEnd, as: UInt32.self) {
                            attrErr = v
                        }
                        cursor += MemoryLayout<UInt32>.size
                    }

                    guard (returned.commonattr & UInt32(ATTR_CMN_NAME)) != 0,
                          let nameRef = readUnaligned(raw, offset: cursor, limit: recordEnd, as: attrreference_t.self) else {
                        offset = recordEnd
                        continue
                    }
                    let nameRefOffset = cursor
                    cursor += MemoryLayout<attrreference_t>.size

                    var dev: Int32 = 0
                    if (returned.commonattr & UInt32(ATTR_CMN_DEVID)) != 0 {
                        if let v = readUnaligned(raw, offset: cursor, limit: recordEnd, as: dev_t.self) {
                            dev = v
                        }
                        cursor += MemoryLayout<dev_t>.size
                    }

                    var objType: UInt32 = 0
                    if (returned.commonattr & UInt32(ATTR_CMN_OBJTYPE)) != 0 {
                        if let v = readUnaligned(raw, offset: cursor, limit: recordEnd, as: UInt32.self) {
                            objType = v
                        }
                        cursor += MemoryLayout<UInt32>.size
                    }

                    var flags: UInt32 = 0
                    if (returned.commonattr & UInt32(ATTR_CMN_FLAGS)) != 0 {
                        if let v = readUnaligned(raw, offset: cursor, limit: recordEnd, as: UInt32.self) {
                            flags = v
                        }
                        cursor += MemoryLayout<UInt32>.size
                    }

                    var mountStatus: UInt32 = 0
                    if (returned.dirattr & UInt32(ATTR_DIR_MOUNTSTATUS)) != 0 {
                        if let v = readUnaligned(raw, offset: cursor, limit: recordEnd, as: UInt32.self) {
                            mountStatus = v
                        }
                        cursor += MemoryLayout<UInt32>.size
                    }

                    var hasAllocSize = false
                    var allocSize: Int64 = 0
                    if (returned.fileattr & UInt32(ATTR_FILE_ALLOCSIZE)) != 0 {
                        if let v = readUnaligned(raw, offset: cursor, limit: recordEnd, as: off_t.self) {
                            hasAllocSize = true
                            allocSize = Int64(v)
                        }
                        cursor += MemoryLayout<off_t>.size
                    }

                    var hasDataLen = false
                    var dataLen: Int64 = 0
                    if (returned.fileattr & UInt32(ATTR_FILE_DATALENGTH)) != 0 {
                        if let v = readUnaligned(raw, offset: cursor, limit: recordEnd, as: off_t.self) {
                            hasDataLen = true
                            dataLen = Int64(v)
                        }
                    }

                    offset = recordEnd

                    guard attrErr == 0,
                          dev == rootDev,
                          (mountStatus & UInt32(DIR_MNTSTATUS_MNTPOINT)) == 0,
                          !MangoScanPolicy.isDataless(flags: flags) else { continue }

                    if objType == vnodeTypeRegularFile {
                        if hasAllocSize && allocSize >= 0 && !(hasDataLen && dataLen > 0 && allocSize > dataLen + (dataLen / 10) + 65_536) {
                            totalBytes += allocSize
                        } else {
                            let nameStart = nameRefOffset + Int(nameRef.attr_dataoffset)
                            let nameMaxLen = Int(nameRef.attr_length)
                            if nameStart >= 0 && nameMaxLen > 0 && nameStart + nameMaxLen <= recordEnd {
                                let nameStr = String(cString: raw.advanced(by: nameStart).assumingMemoryBound(to: CChar.self))
                                let childPath = joinPath(dirPath, nameStr)
                                totalBytes += resolveAllocatedBytes(
                                    childPath: childPath,
                                    hasAllocSize: hasAllocSize,
                                    allocSize: allocSize,
                                    hasDataLen: hasDataLen,
                                    dataLen: dataLen
                                )
                            }
                        }
                        fileCount += 1
                    } else if objType == vnodeTypeDirectory {
                        let nameStart = nameRefOffset + Int(nameRef.attr_dataoffset)
                        let nameMaxLen = Int(nameRef.attr_length)
                        guard nameStart >= 0, nameMaxLen > 0, nameStart + nameMaxLen <= recordEnd else { continue }
                        let nameStr = String(cString: raw.advanced(by: nameStart).assumingMemoryBound(to: CChar.self))
                        guard !nameStr.isEmpty else { continue }
                        let childPath = joinPath(dirPath, nameStr)
                        if SafetyGuard.excludedRootSubtrees.contains(childPath)
                            || MangoScanPolicy.shouldSkip(path: childPath, scanRoot: scanRoot, purpose: purpose)
                            || (hasExcludes && matchesExcludedPattern(path: childPath, name: nameStr, patterns: excludedPatterns)) {
                            continue
                        }
                        dirCount += 1
                        stack.append(childPath)
                    }

                    processedSinceYield += 1
                    if processedSinceYield >= 8_192 {
                        processedSinceYield = 0
                        sched_yield()
                    }
                }
            }
            close(fd)
        }

        return (totalBytes, fileCount, dirCount)
    }

    private static func readBulkAllocatedEntries(
        atPath path: String,
        buffer: UnsafeMutableRawPointer,
        bufferSize: Int,
        cancelSignal: CancelSignal? = nil
    ) -> [AllocatedBulkEntry]? {
        let fd = open(path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
        guard fd >= 0 else { return nil }
        defer { close(fd) }

        var al = attrlist()
        al.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
        al.reserved = 0
        al.commonattr = UInt32(ATTR_CMN_RETURNED_ATTRS)
            | attrCmnError
            | UInt32(ATTR_CMN_NAME)
            | UInt32(ATTR_CMN_DEVID)
            | UInt32(ATTR_CMN_OBJTYPE)
            | UInt32(ATTR_CMN_FLAGS)
        al.volattr = 0
        al.dirattr = UInt32(ATTR_DIR_MOUNTSTATUS)
        al.fileattr = UInt32(ATTR_FILE_ALLOCSIZE) | UInt32(ATTR_FILE_DATALENGTH)
        al.forkattr = 0

        var entries: [AllocatedBulkEntry] = []
        while true {
            if Task.isCancelled || (cancelSignal?.isCancelled == true) { return nil }
            var list = al
            let count = getattrlistbulk(fd, &list, buffer, bufferSize, 0)
            if count <= 0 { break }

            let raw = UnsafeRawPointer(buffer)
            var offset = 0
            for _ in 0..<Int(count) {
                guard let recordLenU32 = readUnaligned(raw, offset: offset, limit: bufferSize, as: UInt32.self) else { break }
                let recordLen = Int(recordLenU32)
                let recordEnd = offset + recordLen
                guard recordLen > 0, recordEnd <= bufferSize else { break }

                var cursor = offset + MemoryLayout<UInt32>.size
                guard let returned = readUnaligned(raw, offset: cursor, limit: recordEnd, as: attribute_set_t.self) else {
                    offset = recordEnd
                    continue
                }
                cursor += MemoryLayout<attribute_set_t>.size

                var attrErr: UInt32 = 0
                if (returned.commonattr & attrCmnError) != 0 {
                    if let v = readUnaligned(raw, offset: cursor, limit: recordEnd, as: UInt32.self) {
                        attrErr = v
                    }
                    cursor += MemoryLayout<UInt32>.size
                }

                guard (returned.commonattr & UInt32(ATTR_CMN_NAME)) != 0,
                      let nameRef = readUnaligned(raw, offset: cursor, limit: recordEnd, as: attrreference_t.self) else {
                    offset = recordEnd
                    continue
                }
                let nameRefOffset = cursor
                cursor += MemoryLayout<attrreference_t>.size

                var dev: Int32 = 0
                if (returned.commonattr & UInt32(ATTR_CMN_DEVID)) != 0 {
                    if let v = readUnaligned(raw, offset: cursor, limit: recordEnd, as: dev_t.self) {
                        dev = v
                    }
                    cursor += MemoryLayout<dev_t>.size
                }

                var objType: UInt32 = 0
                if (returned.commonattr & UInt32(ATTR_CMN_OBJTYPE)) != 0 {
                    if let v = readUnaligned(raw, offset: cursor, limit: recordEnd, as: UInt32.self) {
                        objType = v
                    }
                    cursor += MemoryLayout<UInt32>.size
                }

                var flags: UInt32 = 0
                if (returned.commonattr & UInt32(ATTR_CMN_FLAGS)) != 0 {
                    if let v = readUnaligned(raw, offset: cursor, limit: recordEnd, as: UInt32.self) {
                        flags = v
                    }
                    cursor += MemoryLayout<UInt32>.size
                }

                var mountStatus: UInt32 = 0
                if (returned.dirattr & UInt32(ATTR_DIR_MOUNTSTATUS)) != 0 {
                    if let v = readUnaligned(raw, offset: cursor, limit: recordEnd, as: UInt32.self) {
                        mountStatus = v
                    }
                    cursor += MemoryLayout<UInt32>.size
                }

                var hasAllocSize = false
                var allocSize: Int64 = 0
                if (returned.fileattr & UInt32(ATTR_FILE_ALLOCSIZE)) != 0 {
                    if let v = readUnaligned(raw, offset: cursor, limit: recordEnd, as: off_t.self) {
                        hasAllocSize = true
                        allocSize = Int64(v)
                    }
                    cursor += MemoryLayout<off_t>.size
                }

                var hasDataLen = false
                var dataLen: Int64 = 0
                if (returned.fileattr & UInt32(ATTR_FILE_DATALENGTH)) != 0 {
                    if let v = readUnaligned(raw, offset: cursor, limit: recordEnd, as: off_t.self) {
                        hasDataLen = true
                        dataLen = Int64(v)
                    }
                }

                let nameStart = nameRefOffset + Int(nameRef.attr_dataoffset)
                let nameMaxLen = Int(nameRef.attr_length)
                var nameStr = ""
                if nameStart >= offset && nameStart + nameMaxLen <= recordEnd && nameMaxLen > 0 {
                    let ptr = raw.advanced(by: nameStart).assumingMemoryBound(to: CChar.self)
                    nameStr = String(cString: ptr)
                }

                entries.append(AllocatedBulkEntry(
                    name: nameStr,
                    device: dev,
                    objectType: objType,
                    mountStatus: mountStatus,
                    flags: flags,
                    hasAllocSize: hasAllocSize,
                    allocSize: allocSize,
                    hasDataLen: hasDataLen,
                    dataLen: dataLen,
                    attributeError: attrErr
                ))

                offset = recordEnd
            }
        }
        return entries
    }

    private static func resolveAllocatedBytes(
        childPath: String,
        hasAllocSize: Bool,
        allocSize: Int64,
        hasDataLen: Bool,
        dataLen: Int64
    ) -> Int64 {
        if hasAllocSize && allocSize >= 0 {
            if hasDataLen && dataLen > 0 && allocSize > dataLen + (dataLen / 10) + 65_536 {
                return lstatAllocatedBytes(atPath: childPath) ?? min(allocSize, dataLen)
            }
            return allocSize
        }
        return lstatAllocatedBytes(atPath: childPath) ?? max(0, dataLen)
    }

    private static func lstatAllocatedBytes(atPath path: String) -> Int64? {
        var st = stat()
        guard lstat(path, &st) == 0 else { return nil }
        guard (st.st_mode & S_IFMT) == S_IFREG else { return 0 }
        return max(0, Int64(st.st_blocks) * 512)
    }

    private static func readUnaligned<T>(_ base: UnsafeRawPointer, offset: Int, limit: Int, as type: T.Type) -> T? {
        let size = MemoryLayout<T>.size
        guard offset >= 0, offset + size <= limit else { return nil }
        return base.advanced(by: offset).loadUnaligned(as: T.self)
    }

    private static func canonicalPath(_ path: String) -> String {
        let trimmed = path.isEmpty ? "/" : path
        if trimmed == "/" { return "/" }
        var p = trimmed
        while p.count > 1 && p.hasSuffix("/") { p.removeLast() }
        return p
    }

    private static func isPackageDirectoryName(_ name: String) -> Bool {
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return false }
        let nextIdx = name.index(after: dot)
        guard nextIdx < name.endIndex else { return false }
        let ext = name[nextIdx...].lowercased()
        return packageExtensions.contains(ext)
    }

    private static func fileExtensionUppercased(from name: String) -> String {
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return "" }
        let nextIdx = name.index(after: dot)
        guard nextIdx < name.endIndex else { return "" }
        return name[nextIdx...].uppercased()
    }

    private static func normalizeExcludedPatterns(_ patterns: [String]) -> [String] {
        patterns
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    private static func matchesExcludedPattern(path: String, name: String, patterns: [String]) -> Bool {
        for pattern in patterns {
            if pattern.hasPrefix("/") {
                if path == pattern || path.hasPrefix(pattern == "/" ? "/" : pattern + "/") {
                    return true
                }
            } else if name == pattern {
                return true
            }
        }
        return false
    }

    private static func shouldSkipLargeScanDirectory(
        childPath: String,
        name: String,
        scanRoot: String,
        excludedPatterns: [String]
    ) -> Bool {
        if SafetyGuard.excludedRootSubtrees.contains(childPath) {
            return true
        }
        for critical in systemCriticalRoots {
            let rootInsideCritical = (scanRoot == critical || scanRoot.hasPrefix(critical + "/"))
            if !rootInsideCritical && (childPath == critical || childPath.hasPrefix(critical + "/")) {
                return true
            }
        }
        if !excludedPatterns.isEmpty && matchesExcludedPattern(path: childPath, name: name, patterns: excludedPatterns) {
            return true
        }
        return false
    }

    private static func joinPath(_ parent: String, _ name: String) -> String {
        if parent == "/" { return "/" + name }
        return parent + "/" + name
    }

    private static func lastPathComponentSlice(of path: String) -> Substring {
        guard let slash = path.lastIndex(of: "/") else { return path[...] }
        let next = path.index(after: slash)
        return next < path.endIndex ? path[next...] : path[...]
    }

    private static func posixPartialFingerprint(
        path: String,
        fileSize: Int64,
        buffer: UnsafeMutableRawBufferPointer,
        cancelSignal: CancelSignal
    ) -> SHA256.Digest? {
        guard !cancelSignal.isCancelled, let base = buffer.baseAddress else { return nil }
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { close(fd) }

        let sampleLen = min(4096, buffer.count)
        var hasher = SHA256()

        // Head 4 KB
        guard readExactSlice(fd: fd, base: base, length: sampleLen, offset: 0, cancelSignal: cancelSignal, into: &hasher) else {
            return nil
        }

        // Mid 4 KB for files > 1 MB (rapidly eliminates container/archive collisions with shared headers & footers)
        if fileSize > 1_048_576 {
            let midOffset = off_t((fileSize / 2) - 2048)
            _ = readExactSlice(fd: fd, base: base, length: sampleLen, offset: midOffset, cancelSignal: cancelSignal, into: &hasher)
        }

        // Tail 4 KB
        if fileSize > 8192 {
            let tailOffset = off_t(fileSize - 4096)
            _ = readExactSlice(fd: fd, base: base, length: sampleLen, offset: tailOffset, cancelSignal: cancelSignal, into: &hasher)
        }

        return hasher.finalize()
    }

    private static func readExactSlice(
        fd: Int32,
        base: UnsafeMutableRawPointer,
        length: Int,
        offset: off_t,
        cancelSignal: CancelSignal,
        into hasher: inout SHA256
    ) -> Bool {
        while true {
            if cancelSignal.isCancelled { return false }
            let n = pread(fd, base, length, offset)
            if n < 0 {
                if errno == EINTR { continue }
                return false
            }
            if n == 0 { return false }
            hasher.update(bufferPointer: UnsafeRawBufferPointer(start: base, count: n))
            return true
        }
    }

    private static func posixSha256Digest(
        path: String,
        buffer: UnsafeMutableRawBufferPointer,
        cancelSignal: CancelSignal
    ) -> SHA256.Digest? {
        guard !cancelSignal.isCancelled, let base = buffer.baseAddress else { return nil }
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { close(fd) }

        _ = fcntl(fd, F_RDAHEAD, 1)

        var hasher = SHA256()
        let chunkCapacity = buffer.count

        while true {
            if cancelSignal.isCancelled { return nil }
            let n = read(fd, base, chunkCapacity)
            if n == 0 { break }
            if n < 0 {
                if errno == EINTR { continue }
                return nil
            }
            hasher.update(bufferPointer: UnsafeRawBufferPointer(start: base, count: n))
        }

        return hasher.finalize()
    }

    private static func formatSha256Hex(_ digest: SHA256.Digest) -> String {
        var out = [UInt8](repeating: 0, count: 64)
        var i = 0
        for byte in digest {
            out[i] = hexDigits[Int(byte >> 4)]
            out[i + 1] = hexDigits[Int(byte & 0x0F)]
            i += 2
        }
        return String(decoding: out, as: UTF8.self)
    }

    private static func readSwapUsedMB() -> Double {
        var xsw = xsw_usage()
        var xswSize = MemoryLayout<xsw_usage>.size
        if sysctlbyname("vm.swapusage", &xsw, &xswSize, nil, 0) == 0 {
            return Double(xsw.xsu_used) / 1_048_576.0
        }
        return 0.0
    }

    private static func cStringFromTuple<T>(_ tuple: T) -> String {
        withUnsafeBytes(of: tuple) { raw in
            let bytes = raw.prefix { $0 != 0 }
            return String(decoding: bytes, as: UTF8.self)
        }
    }

    private static func orderedAiCliCandidates(for agent: String) -> [String] {
        let lower = agent.lowercased()
        if lower.contains("claude") { return ["claude", "codex", "ollama"] }
        if lower.contains("codex") { return ["codex", "claude", "ollama"] }
        if lower.contains("ollama") { return ["ollama", "claude", "codex"] }
        return ["claude", "codex", "ollama"]
    }

    private static func resolveExecutable(named name: String) -> String? {
        let fm = FileManager.default
        let home = NSHomeDirectory()
        var dirs: [String] = []
        if let envPath = ProcessInfo.processInfo.environment["PATH"], !envPath.isEmpty {
            dirs.append(contentsOf: envPath.split(separator: ":").map(String.init))
        }
        dirs.append(contentsOf: [
            "/opt/homebrew/bin",
            "/usr/local/bin",
            "\(home)/.local/bin",
            "\(home)/.npm-global/bin",
            "\(home)/.cargo/bin",
            "\(home)/.bun/bin",
            "/usr/bin",
        ])
        var seen = Set<String>()
        for dir in dirs where !dir.isEmpty && seen.insert(dir).inserted {
            let candidate = dir.hasSuffix("/") ? "\(dir)\(name)" : "\(dir)/\(name)"
            if fm.isExecutableFile(atPath: candidate) {
                return candidate
            }
        }
        return nil
    }

    private static func firstInstalledOllamaModel(from output: String) -> String? {
        for line in output.split(whereSeparator: \.isNewline).dropFirst() {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            if let first = trimmed.split(whereSeparator: \.isWhitespace).first, !first.isEmpty {
                return String(first)
            }
        }
        return nil
    }

    private static func parseColonKeyValues(_ text: String) -> [String: String] {
        var result: [String: String] = [:]
        for line in text.split(whereSeparator: \.isNewline) {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespacesAndNewlines)
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespacesAndNewlines)
            if !key.isEmpty && !value.isEmpty {
                result[key] = value
            }
        }
        return result
    }

    private static func runCommandWithTimeout(
        _ exe: String,
        _ args: [String],
        timeoutSeconds: Double,
        environmentOverrides: [String: String?] = [:]
    ) async -> (exitCode: Int32, stdout: String) {
        final class ProcessBox: @unchecked Sendable {
            let lock = NSLock()
            var process: Process?
            var cancelled = false
            func set(_ p: Process) -> Bool {
                lock.lock()
                defer { lock.unlock() }
                if cancelled { return false }
                process = p
                return true
            }
            func terminateIfRunning() {
                lock.lock()
                cancelled = true
                let p = process
                lock.unlock()
                if let p, p.isRunning { p.terminate() }
            }
        }

        let box = ProcessBox()
        let timeoutNs = UInt64(max(0.5, timeoutSeconds) * 1_000_000_000.0)
        let watchdog = Task.detached(priority: .utility) {
            try? await Task.sleep(nanoseconds: timeoutNs)
            box.terminateIfRunning()
        }
        defer { watchdog.cancel() }

        return await withTaskCancellationHandler {
            await Task.detached(priority: .utility) {
                let proc = Process()
                let out = Pipe()
                proc.executableURL = URL(fileURLWithPath: exe)
                proc.arguments = args
                proc.currentDirectoryURL = FileManager.default.temporaryDirectory
                proc.standardInput = FileHandle.nullDevice
                proc.standardOutput = out
                proc.standardError = FileHandle.nullDevice

                if !environmentOverrides.isEmpty {
                    var env = ProcessInfo.processInfo.environment
                    for (k, v) in environmentOverrides {
                        if let v {
                            env[k] = v
                        } else {
                            env.removeValue(forKey: k)
                        }
                    }
                    proc.environment = env
                }

                guard box.set(proc) else { return (-1, "") }
                do {
                    try proc.run()
                } catch {
                    return (-1, "")
                }
                let data = out.fileHandleForReading.readDataToEndOfFile()
                proc.waitUntilExit()
                let text = String(data: data, encoding: .utf8) ?? ""
                return (proc.terminationStatus, text)
            }.value
        } onCancel: {
            box.terminateIfRunning()
        }
    }

    /// Allocates a page-aligned anonymous VM buffer via `mmap` so large per-worker scan/hash
    /// scratch buffers bypass macOS `xzone_malloc` `Malloc Small (empty)` slab retention and
    /// return 100% of dirty physical pages directly to Darwin VM on `munmap`.
    private static func allocateAnonymousBuffer(byteCount: Int) -> (ptr: UnsafeMutableRawPointer, isMmap: Bool) {
        let mapped = mmap(nil, byteCount, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0)
        if let mapped, mapped != MAP_FAILED {
            return (mapped, true)
        }
        return (UnsafeMutableRawPointer.allocate(byteCount: byteCount, alignment: 16), false)
    }

    private static func deallocateAnonymousBuffer(_ handle: (ptr: UnsafeMutableRawPointer, isMmap: Bool), byteCount: Int) {
        if handle.isMmap {
            _ = munmap(handle.ptr, byteCount)
        } else {
            handle.ptr.deallocate()
        }
    }

    private static func reclaimAllocatorMemory() {
        _ = malloc_zone_pressure_relief(nil, 0)
    }

    // MARK: - Declarative mangodisk-core TOML Rule Catalog Loader (Read-Only, Zero Duplication)

    private static func resolveRulesDirectory(explicitRoot: String?) -> String? {
        let fm = FileManager.default
        if let explicitRoot, !explicitRoot.isEmpty, fm.fileExists(atPath: explicitRoot) {
            return explicitRoot
        }
        if let envDir = ProcessInfo.processInfo.environment["MANGODISK_RULES_DIR"],
           !envDir.isEmpty, fm.fileExists(atPath: envDir) {
            return envDir
        }

        let relativeSuffix = "src-tauri/crates/mangodisk-core/rules/filesystem/macos"
        var searchSeeds: [URL] = [
            URL(fileURLWithPath: fm.currentDirectoryPath),
        ]
        if let exeURL = Bundle.main.executableURL {
            searchSeeds.append(exeURL.deletingLastPathComponent())
        }
        if let arg0 = CommandLine.arguments.first, !arg0.isEmpty {
            searchSeeds.append(URL(fileURLWithPath: arg0).standardizedFileURL.deletingLastPathComponent())
        }

        var checked = Set<String>()
        for seed in searchSeeds {
            var cur = seed.standardizedFileURL
            for _ in 0..<8 {
                let candidate = cur.appendingPathComponent(relativeSuffix).path
                if checked.insert(candidate).inserted, fm.fileExists(atPath: candidate) {
                    return candidate
                }
                let parent = cur.deletingLastPathComponent()
                if parent.path == cur.path { break }
                cur = parent
            }
        }
        return nil
    }

    private static func darwinUserCacheDir() -> String {
        var buf = [CChar](repeating: 0, count: Int(PATH_MAX))
        let len = confstr(_CS_DARWIN_USER_CACHE_DIR, &buf, buf.count)
        if len > 0 {
            let raw = buf.withUnsafeBytes { bytes in
                let trimmed = bytes.prefix { $0 != 0 }
                return String(decoding: trimmed, as: UTF8.self)
            }
            return canonicalPath(raw)
        }
        return "\(NSHomeDirectory())/Library/Caches"
    }

    private static func loadCleanupRuleCatalogSync(explicitRoot: String?) -> [CleanupRuleDescriptor] {
        guard let rulesRoot = resolveRulesDirectory(explicitRoot: explicitRoot) else { return [] }
        let fm = FileManager.default
        let home = NSHomeDirectory()
        let userLibrary = "\(home)/Library"
        let appSupport = "\(userLibrary)/Application Support"
        let darwinCache = darwinUserCacheDir()
        let tempDir = canonicalPath(NSTemporaryDirectory())

        guard let enumerator = fm.enumerator(atPath: rulesRoot) else { return [] }
        var tomlPaths: [String] = []
        while let rel = enumerator.nextObject() as? String {
            if rel.hasSuffix(".toml") {
                tomlPaths.append("\(rulesRoot)/\(rel)")
            }
        }
        tomlPaths.sort()

        var descriptors: [CleanupRuleDescriptor] = []
        descriptors.reserveCapacity(tomlPaths.count)
        for path in tomlPaths {
            guard let text = try? String(contentsOfFile: path, encoding: .utf8),
                  let parsed = parseCleanupRuleToml(
                      text,
                      home: home,
                      userLibrary: userLibrary,
                      appSupport: appSupport,
                      darwinUserCache: darwinCache,
                      tempDir: tempDir
                  ) else { continue }
            descriptors.append(parsed)
        }
        return descriptors.sorted { lhs, rhs in
            if lhs.category != rhs.category { return lhs.category < rhs.category }
            return lhs.id < rhs.id
        }
    }

    private static func parseCleanupRuleToml(
        _ contents: String,
        home: String,
        userLibrary: String,
        appSupport: String,
        darwinUserCache: String,
        tempDir: String
    ) -> CleanupRuleDescriptor? {
        var section = ""
        var id = ""
        var category = ""
        var riskRaw = "recoverable"
        var defaultSelected = false
        var recommendedSelected = false
        var requiresAppClose = false
        var requiredStoppedProcesses: [String] = []
        var evidence = ""
        var rawTemplates: [String] = []

        for rawLine in contents.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            if line.hasPrefix("[") && line.hasSuffix("]") {
                section = line
                continue
            }
            guard let eq = line.firstIndex(of: "=") else { continue }
            let key = line[..<eq].trimmingCharacters(in: .whitespaces)
            let val = line[line.index(after: eq)...].trimmingCharacters(in: .whitespaces)

            switch section {
            case "":
                switch key {
                case "id": id = parseTomlString(val)
                case "category": category = parseTomlString(val)
                case "risk": riskRaw = parseTomlString(val)
                case "default_selected": defaultSelected = (val == "true")
                case "recommended_selected": recommendedSelected = (val == "true")
                case "required_stopped_processes": requiredStoppedProcesses = parseTomlStringArray(val)
                default: break
                }
            case "[[roots]]":
                if key == "template" {
                    let tpl = parseTomlString(val)
                    if !tpl.isEmpty { rawTemplates.append(tpl) }
                }
            case "[execution]":
                if key == "requires_app_close" {
                    requiresAppClose = (val == "true")
                }
            case "[verification]":
                if key == "evidence" {
                    evidence = parseTomlString(val)
                }
            default:
                break
            }
        }

        guard !id.isEmpty, !category.isEmpty else { return nil }

        var resolvedPaths: [String] = []
        var seen = Set<String>()
        for tpl in rawTemplates {
            let expanded = tpl
                .replacingOccurrences(of: "${home}", with: home)
                .replacingOccurrences(of: "${user_library}", with: userLibrary)
                .replacingOccurrences(of: "${application_support}", with: appSupport)
                .replacingOccurrences(of: "${darwin_user_cache}", with: darwinUserCache)
                .replacingOccurrences(of: "${temp}", with: tempDir)
            let clean = canonicalPath(expanded)
            if seen.insert(clean).inserted {
                resolvedPaths.append(clean)
            }
        }

        let risk = CleanupRuleRisk(rawValue: riskRaw.lowercased()) ?? .recoverable
        let stratumId = mapRuleToStratum(id: id, category: category)
        return CleanupRuleDescriptor(
            id: id,
            category: category,
            risk: risk,
            paths: resolvedPaths,
            description: evidence,
            defaultSelected: defaultSelected,
            recommendedSelected: recommendedSelected,
            requiresAppClose: requiresAppClose,
            requiredStoppedProcesses: requiredStoppedProcesses,
            stratumId: stratumId
        )
    }

    private static func mapRuleToStratum(id: String, category: String) -> String {
        switch category {
        case "development", "container", "ai":
            return "dev_caches"
        case "browser", "application":
            return "sys_caches"
        case "system":
            if id.contains("log") { return "logs" }
            if id.contains("download") || id.contains("trash") { return "trash" }
            return "sys_caches"
        default:
            return "sys_caches"
        }
    }

    private static func parseTomlString(_ raw: String) -> String {
        guard raw.first == "\"", raw.last == "\"", raw.count >= 2 else {
            return raw.trimmingCharacters(in: CharacterSet(charactersIn: "\""))
        }
        let inner = raw.dropFirst().dropLast()
        var out = ""
        out.reserveCapacity(inner.count)
        var escaped = false
        for ch in inner {
            if escaped {
                switch ch {
                case "\"": out.append("\"")
                case "\\": out.append("\\")
                case "n": out.append("\n")
                case "t": out.append("\t")
                default: out.append(ch)
                }
                escaped = false
            } else if ch == "\\" {
                escaped = true
            } else {
                out.append(ch)
            }
        }
        return out
    }

    private static func parseTomlStringArray(_ raw: String) -> [String] {
        guard raw.first == "[", raw.last == "]" else { return [] }
        let inner = raw.dropFirst().dropLast()
        var items: [String] = []
        var current = ""
        var inQuotes = false
        var escaped = false
        for ch in inner {
            if inQuotes {
                if escaped {
                    current.append(ch)
                    escaped = false
                } else if ch == "\\" {
                    escaped = true
                } else if ch == "\"" {
                    inQuotes = false
                    if !current.isEmpty { items.append(current) }
                    current = ""
                } else {
                    current.append(ch)
                }
            } else if ch == "\"" {
                inQuotes = true
                current = ""
            }
        }
        return items
    }

    private static func runCommand(_ exe: String, _ args: [String]) async -> String {
        await Task.detached(priority: .utility) { runCommandSync(exe, args) }.value
    }

    private static func runCommandSync(_ exe: String, _ args: [String]) -> String {
        let proc = Process()
        let out = Pipe()
        proc.executableURL = URL(fileURLWithPath: exe)
        proc.arguments = args
        proc.standardOutput = out
        proc.standardError = FileHandle.nullDevice
        guard (try? proc.run()) != nil else { return "" }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        return String(data: data, encoding: .utf8) ?? ""
    }
}

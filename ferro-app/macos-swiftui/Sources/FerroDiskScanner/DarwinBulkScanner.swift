import Darwin
import Foundation

/// High-performance parallel Darwin `getattrlistbulk` filesystem scanner matching
/// `mangodisk-platform/src/macos/bulk_directory.rs` and `analysis.rs`.
///
/// Key invariants:
/// - Opens directories with `O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW`
/// - Uses logical file length (`ATTR_FILE_DATALENGTH`), never allocated block size
/// - Enforces same-device (`ATTR_CMN_DEVID == rootDev`) and mount-point (`DIR_MNTSTATUS_MNTPOINT`) boundaries
/// - Skips cloud placeholders (`SF_DATALESS`) without materializing remote files/dirs
/// - Skips symlinks (`VNODE_TYPE_SYMBOLIC_LINK`) and special files
/// - Enforces `MangoScanPolicy.shouldSkip`
/// - Zero artificial entry count cap
public enum DarwinBulkScanner {
    private static let attrCmnError: UInt32 = 0x2000_0000
    private static let vnodeTypeRegularFile: UInt32 = 1
    private static let vnodeTypeDirectory: UInt32 = 2
    private static let bufferByteSize = 64 * 1024
    private static let maxWorkers = 8

    private struct BulkEntry {
        let name: String
        let device: Int32
        let objectType: UInt32
        let mountStatus: UInt32
        let flags: UInt32
        let logicalBytes: Int64
        let modifiedAt: Date
        let attributeError: UInt32
    }

    private static func makeAttrList() -> attrlist {
        var al = attrlist()
        al.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
        al.reserved = 0
        al.commonattr = UInt32(ATTR_CMN_RETURNED_ATTRS)
            | attrCmnError
            | UInt32(ATTR_CMN_NAME)
            | UInt32(ATTR_CMN_DEVID)
            | UInt32(ATTR_CMN_OBJTYPE)
            | UInt32(ATTR_CMN_MODTIME)
            | UInt32(ATTR_CMN_FLAGS)
        al.volattr = 0
        al.dirattr = UInt32(ATTR_DIR_MOUNTSTATUS)
        al.fileattr = UInt32(ATTR_FILE_DATALENGTH)
        al.forkattr = 0
        return al
    }

    private static func readUnaligned<T>(_ base: UnsafeRawPointer, offset: Int, limit: Int, as type: T.Type) -> T? {
        let size = MemoryLayout<T>.size
        guard offset >= 0, offset + size <= limit else { return nil }
        return base.advanced(by: offset).loadUnaligned(as: T.self)
    }

    private static func readDirectoryEntries(atPath path: String, buffer: UnsafeMutableRawPointer, bufferSize: Int) -> [BulkEntry]? {
        let fd = open(path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
        guard fd >= 0 else { return nil }
        defer { close(fd) }

        var al = makeAttrList()
        var entries: [BulkEntry] = []

        while true {
            let count = getattrlistbulk(fd, &al, buffer, bufferSize, 0)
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

                var modDate = Date(timeIntervalSince1970: 0)
                if (returned.commonattr & UInt32(ATTR_CMN_MODTIME)) != 0 {
                    if let ts = readUnaligned(raw, offset: cursor, limit: recordEnd, as: timespec.self) {
                        let secs = Double(ts.tv_sec) + Double(ts.tv_nsec) / 1_000_000_000.0
                        modDate = Date(timeIntervalSince1970: secs)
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

                let nameStart = nameRefOffset + Int(nameRef.attr_dataoffset)
                let nameMaxLen = Int(nameRef.attr_length)
                var nameStr = ""
                if nameStart >= offset && nameStart + nameMaxLen <= recordEnd && nameMaxLen > 0 {
                    let ptr = raw.advanced(by: nameStart).assumingMemoryBound(to: CChar.self)
                    nameStr = String(cString: ptr)
                }

                entries.append(BulkEntry(
                    name: nameStr,
                    device: dev,
                    objectType: objType,
                    mountStatus: mountStatus,
                    flags: flags,
                    logicalBytes: dataLen,
                    modifiedAt: modDate,
                    attributeError: attrErr
                ))

                offset = recordEnd
            }
        }
        return entries
    }

    private static func joinPath(_ parent: String, _ name: String) -> String {
        if parent == "/" { return "/" + name }
        return parent + "/" + name
    }

    private static func validateRoot(_ path: String) -> (dev: Int32, isDir: Bool)? {
        var st = stat()
        guard lstat(path, &st) == 0 else { return nil }
        let mode = st.st_mode & S_IFMT
        if mode == S_IFLNK { return nil }
        if MangoScanPolicy.isDataless(flags: st.st_flags) { return nil }
        return (st.st_dev, mode == S_IFDIR)
    }

    private static func canonicalRootPath(_ path: String) -> String {
        let trimmed = path.isEmpty ? "/" : path
        if trimmed == "/" { return "/" }
        var p = trimmed
        while p.count > 1 && p.hasSuffix("/") {
            p.removeLast()
        }
        return p
    }

    // MARK: - Parallel Work Queue Helper

    private final class WorkQueue<T>: @unchecked Sendable {
        private let lock = NSLock()
        private let cond = NSCondition()
        private var stack: [T] = []
        private var activeWorkers = 0
        private var stopped = false

        func push(_ item: T) {
            cond.lock()
            stack.append(item)
            cond.signal()
            cond.unlock()
        }

        func pushMany(_ items: [T]) {
            guard !items.isEmpty else { return }
            cond.lock()
            stack.append(contentsOf: items)
            cond.broadcast()
            cond.unlock()
        }

        func pop() -> T? {
            cond.lock()
            defer { cond.unlock() }
            while true {
                if stopped { return nil }
                if let item = stack.popLast() {
                    activeWorkers += 1
                    return item
                }
                if activeWorkers == 0 {
                    stopped = true
                    cond.broadcast()
                    return nil
                }
                cond.wait()
            }
        }

        func markDone() {
            cond.lock()
            activeWorkers -= 1
            if stack.isEmpty && activeWorkers == 0 {
                stopped = true
                cond.broadcast()
            }
            cond.unlock()
        }

        func stop() {
            cond.lock()
            stopped = true
            stack.removeAll()
            cond.broadcast()
            cond.unlock()
        }
    }

    // MARK: - 1. Measure Single Directory Tree (Cleanup / Subtree Totals)

    public static func measureTree(
        atPath path: String,
        purpose: MangoScanPurpose = .cleanup,
        isCancelled: @escaping @Sendable () -> Bool = { false }
    ) -> DirectoryTotals {
        let root = canonicalRootPath(path)
        var st = stat()
        guard lstat(root, &st) == 0 else { return DirectoryTotals(skippedCount: 1) }
        let mode = st.st_mode & S_IFMT
        if mode == S_IFLNK || MangoScanPolicy.isDataless(flags: st.st_flags) {
            return DirectoryTotals(skippedCount: 1)
        }
        if mode == S_IFREG {
            return DirectoryTotals(bytes: max(0, Int64(st.st_size)), fileCount: 1, dirCount: 0, skippedCount: 0)
        }
        guard mode == S_IFDIR else { return DirectoryTotals(skippedCount: 1) }

        let rootDev = st.st_dev
        let queue = WorkQueue<String>()
        queue.push(root)

        let workerCount = min(maxWorkers, max(1, ProcessInfo.processInfo.activeProcessorCount))
        let totalsLock = NSLock()
        nonisolated(unsafe) var combined = DirectoryTotals()
        let group = DispatchGroup()

        for _ in 0..<workerCount {
            group.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                defer { group.leave() }
                let buf = UnsafeMutableRawPointer.allocate(byteCount: bufferByteSize, alignment: 8)
                defer { buf.deallocate() }
                var local = DirectoryTotals()

                while let dirPath = queue.pop() {
                    if isCancelled() {
                        queue.stop()
                        queue.markDone()
                        break
                    }
                    if let entries = readDirectoryEntries(atPath: dirPath, buffer: buf, bufferSize: bufferByteSize) {
                        var subdirs: [String] = []
                        for e in entries {
                            if e.attributeError != 0 || e.name.isEmpty {
                                local.skippedCount += 1
                                continue
                            }
                            let childPath = joinPath(dirPath, e.name)
                            if MangoScanPolicy.shouldSkip(path: childPath, scanRoot: root, purpose: purpose) {
                                local.skippedCount += 1
                                continue
                            }
                            if e.device != rootDev || (e.mountStatus & UInt32(DIR_MNTSTATUS_MNTPOINT)) != 0 {
                                local.skippedCount += 1
                                continue
                            }
                            if e.objectType == vnodeTypeDirectory {
                                if MangoScanPolicy.isDataless(flags: e.flags) {
                                    local.skippedCount += 1
                                    continue
                                }
                                local.dirCount += 1
                                subdirs.append(childPath)
                            } else if e.objectType == vnodeTypeRegularFile {
                                if MangoScanPolicy.isDataless(flags: e.flags) {
                                    local.skippedCount += 1
                                    continue
                                }
                                local.bytes += e.logicalBytes
                                local.fileCount += 1
                            } else {
                                local.skippedCount += 1
                            }
                        }
                        if !subdirs.isEmpty {
                            queue.pushMany(subdirs)
                        }
                    } else if dirPath != root {
                        local.skippedCount += 1
                    }
                    queue.markDone()
                }

                totalsLock.lock()
                combined.merge(local)
                totalsLock.unlock()
            }
        }

        group.wait()
        return combined
    }

    // MARK: - 2. Disk Space Analysis (Root Totals + Direct Children)

    public static func analyzeDirectory(
        atPath rootPath: String,
        isCancelled: @escaping @Sendable () -> Bool = { false }
    ) -> DirectoryAnalysisResult {
        let root = canonicalRootPath(rootPath)
        guard let rootInfo = validateRoot(root), rootInfo.isDir else {
            return DirectoryAnalysisResult(rootPath: root, totals: DirectoryTotals(skippedCount: 1), children: [])
        }
        let rootDev = rootInfo.dev
        let buf = UnsafeMutableRawPointer.allocate(byteCount: bufferByteSize, alignment: 8)
        let rootEntries = readDirectoryEntries(atPath: root, buffer: buf, bufferSize: bufferByteSize)
        buf.deallocate()

        guard let entries = rootEntries else {
            return DirectoryAnalysisResult(rootPath: root, totals: DirectoryTotals(skippedCount: 1), children: [])
        }

        var rootTotals = DirectoryTotals()
        var directChildren: [AnalyzedChildEntry] = []
        var childDirs: [(index: Int, name: String, path: String)] = []

        for e in entries {
            if e.attributeError != 0 || e.name.isEmpty {
                rootTotals.skippedCount += 1
                continue
            }
            let childPath = joinPath(root, e.name)
            if MangoScanPolicy.shouldSkip(path: childPath, scanRoot: root, purpose: .analysis) {
                rootTotals.skippedCount += 1
                continue
            }
            if e.device != rootDev || (e.mountStatus & UInt32(DIR_MNTSTATUS_MNTPOINT)) != 0 {
                rootTotals.skippedCount += 1
                continue
            }
            if e.objectType == vnodeTypeDirectory {
                if MangoScanPolicy.isDataless(flags: e.flags) {
                    rootTotals.skippedCount += 1
                    continue
                }
                rootTotals.dirCount += 1
                childDirs.append((childDirs.count, e.name, childPath))
            } else if e.objectType == vnodeTypeRegularFile {
                if MangoScanPolicy.isDataless(flags: e.flags) {
                    rootTotals.skippedCount += 1
                    continue
                }
                rootTotals.bytes += e.logicalBytes
                rootTotals.fileCount += 1
                directChildren.append(AnalyzedChildEntry(
                    name: e.name,
                    path: childPath,
                    bytes: e.logicalBytes,
                    fileCount: 1,
                    dirCount: 0,
                    skippedCount: 0,
                    isDirectory: false
                ))
            } else {
                rootTotals.skippedCount += 1
            }
        }

        if !childDirs.isEmpty {
            let queue = WorkQueue<(childIdx: Int, dirPath: String)>()
            for item in childDirs {
                queue.push((item.index, item.path))
            }

            let perChildLock = NSLock()
            nonisolated(unsafe) var perChildTotals = Array(repeating: DirectoryTotals(), count: childDirs.count)
            let workerCount = min(maxWorkers, max(1, ProcessInfo.processInfo.activeProcessorCount))
            let group = DispatchGroup()

            for _ in 0..<workerCount {
                group.enter()
                DispatchQueue.global(qos: .userInitiated).async {
                    defer { group.leave() }
                    let wbuf = UnsafeMutableRawPointer.allocate(byteCount: bufferByteSize, alignment: 8)
                    defer { wbuf.deallocate() }
                    var localBuckets: [Int: DirectoryTotals] = [:]

                    while let task = queue.pop() {
                        if isCancelled() {
                            queue.stop()
                            queue.markDone()
                            break
                        }
                        var bucket = localBuckets[task.childIdx] ?? DirectoryTotals()
                        if let subEntries = readDirectoryEntries(atPath: task.dirPath, buffer: wbuf, bufferSize: bufferByteSize) {
                            var nextTasks: [(Int, String)] = []
                            for e in subEntries {
                                if e.attributeError != 0 || e.name.isEmpty {
                                    bucket.skippedCount += 1
                                    continue
                                }
                                let childPath = joinPath(task.dirPath, e.name)
                                if MangoScanPolicy.shouldSkip(path: childPath, scanRoot: root, purpose: .analysis) {
                                    bucket.skippedCount += 1
                                    continue
                                }
                                if e.device != rootDev || (e.mountStatus & UInt32(DIR_MNTSTATUS_MNTPOINT)) != 0 {
                                    bucket.skippedCount += 1
                                    continue
                                }
                                if e.objectType == vnodeTypeDirectory {
                                    if MangoScanPolicy.isDataless(flags: e.flags) {
                                        bucket.skippedCount += 1
                                        continue
                                    }
                                    bucket.dirCount += 1
                                    nextTasks.append((task.childIdx, childPath))
                                } else if e.objectType == vnodeTypeRegularFile {
                                    if MangoScanPolicy.isDataless(flags: e.flags) {
                                        bucket.skippedCount += 1
                                        continue
                                    }
                                    bucket.bytes += e.logicalBytes
                                    bucket.fileCount += 1
                                } else {
                                    bucket.skippedCount += 1
                                }
                            }
                            if !nextTasks.isEmpty {
                                queue.pushMany(nextTasks)
                            }
                        } else {
                            bucket.skippedCount += 1
                        }
                        localBuckets[task.childIdx] = bucket
                        queue.markDone()
                    }

                    perChildLock.lock()
                    for (idx, tot) in localBuckets {
                        perChildTotals[idx].merge(tot)
                    }
                    perChildLock.unlock()
                }
            }
            group.wait()

            for item in childDirs {
                let tot = perChildTotals[item.index]
                rootTotals.merge(tot)
                directChildren.append(AnalyzedChildEntry(
                    name: item.name,
                    path: item.path,
                    bytes: tot.bytes,
                    fileCount: tot.fileCount,
                    dirCount: tot.dirCount,
                    skippedCount: tot.skippedCount,
                    isDirectory: true
                ))
            }
        }

        directChildren.sort { lhs, rhs in
            if lhs.bytes != rhs.bytes { return lhs.bytes > rhs.bytes }
            return lhs.name < rhs.name
        }

        return DirectoryAnalysisResult(rootPath: root, totals: rootTotals, children: directChildren)
    }

    // MARK: - 3. Parallel Large-File Scanner (Spotlight Fast Path + Darwin getattrlistbulk Fallback)

    private static func spotlightIndexingEnabled(forRoot root: String) -> Bool {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/mdutil")
        proc.arguments = ["-s", root]
        proc.environment = ["LC_ALL": "C"]
        let outPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = outPipe
        do {
            try proc.run()
            let data = outPipe.fileHandleForReading.readDataToEndOfFile()
            proc.waitUntilExit()
            guard proc.terminationStatus == 0,
                  let text = String(data: data, encoding: .utf8) else { return false }
            let lower = text.lowercased()
            return lower.contains("indexing enabled") && !lower.contains("indexing disabled")
        } catch {
            return false
        }
    }

    private static func scanLargeFilesViaSpotlight(
        root: String,
        rootDev: Int32,
        minimumBytes: Int64,
        includeHidden: Bool,
        maxReturnedItems: Int,
        isCancelled: @escaping @Sendable () -> Bool,
        onProgress: (@Sendable (LargeFileScanProgress, [ScannedLargeFile]) -> Void)?
    ) -> LargeFileScanResult? {
        guard spotlightIndexingEnabled(forRoot: root) else { return nil }

        let start = Date()
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/mdfind")
        proc.arguments = ["-0", "-onlyin", root, "kMDItemFSSize >= \(minimumBytes)"]
        proc.environment = ["LC_ALL": "C"]
        let outPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
        } catch {
            return nil
        }

        let data = outPipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        if isCancelled() { return nil }
        guard proc.terminationStatus == 0 else { return nil }

        var matches: [ScannedLargeFile] = []
        var filesChecked: Int64 = 0
        var bytesScanned: Int64 = 0
        var matchingCount: Int64 = 0
        var matchingBytes: Int64 = 0
        var skippedCount: Int64 = 0
        var seenPaths = Set<String>()

        data.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.bindMemory(to: UInt8.self).baseAddress else { return }
            let totalLen = rawBuf.count
            var startIdx = 0
            for idx in 0..<totalLen {
                if base[idx] == 0 {
                    if isCancelled() { break }
                    if idx > startIdx {
                        let slice = UnsafeBufferPointer(start: base.advanced(by: startIdx), count: idx - startIdx)
                        if let path = String(bytes: slice, encoding: .utf8), !path.isEmpty {
                            if seenPaths.insert(path).inserted {
                                if !includeHidden {
                                    let comps = path.split(separator: "/")
                                    if comps.contains(where: { $0.hasPrefix(".") }) {
                                        skippedCount += 1
                                        startIdx = idx + 1
                                        continue
                                    }
                                }
                                if MangoScanPolicy.shouldSkip(path: path, scanRoot: root, purpose: .largeFiles) {
                                    skippedCount += 1
                                    startIdx = idx + 1
                                    continue
                                }
                                var st = stat()
                                guard lstat(path, &st) == 0 else {
                                    skippedCount += 1
                                    startIdx = idx + 1
                                    continue
                                }
                                let mode = st.st_mode & S_IFMT
                                guard mode == S_IFREG,
                                      st.st_dev == rootDev,
                                      !MangoScanPolicy.isDataless(flags: st.st_flags) else {
                                    skippedCount += 1
                                    startIdx = idx + 1
                                    continue
                                }
                                let logicalBytes = max(0, Int64(st.st_size))
                                filesChecked += 1
                                bytesScanned += logicalBytes
                                if logicalBytes >= minimumBytes {
                                    matchingCount += 1
                                    matchingBytes += logicalBytes
                                    let modSecs = Double(st.st_mtimespec.tv_sec) + Double(st.st_mtimespec.tv_nsec) / 1_000_000_000.0
                                    let name = URL(fileURLWithPath: path).lastPathComponent
                                    matches.append(ScannedLargeFile(
                                        name: name,
                                        path: path,
                                        bytes: logicalBytes,
                                        modifiedAt: Date(timeIntervalSince1970: modSecs)
                                    ))
                                }
                            }
                        }
                    }
                    startIdx = idx + 1
                }
            }
        }

        matches.sort { lhs, rhs in
            if lhs.bytes != rhs.bytes { return lhs.bytes > rhs.bytes }
            return lhs.path < rhs.path
        }
        let finalItems = Array(matches.prefix(maxReturnedItems))

        if let cb = onProgress {
            cb(
                LargeFileScanProgress(
                    filesChecked: filesChecked,
                    bytesScanned: bytesScanned,
                    matchingCount: matchingCount,
                    matchingBytes: matchingBytes,
                    elapsedSeconds: Date().timeIntervalSince(start),
                    currentPath: root,
                    isRunning: false
                ),
                finalItems
            )
        }

        return LargeFileScanResult(
            totalMatchingCount: matchingCount,
            totalMatchingBytes: matchingBytes,
            filesChecked: filesChecked,
            bytesScanned: bytesScanned,
            dirCount: 0,
            skippedCount: skippedCount,
            items: finalItems
        )
    }

    public static func scanLargeFiles(
        rootPath: String,
        minimumBytes: Int64,
        includeHidden: Bool = true,
        maxReturnedItems: Int = 2000,
        isCancelled: @escaping @Sendable () -> Bool = { false },
        onProgress: (@Sendable (LargeFileScanProgress, [ScannedLargeFile]) -> Void)? = nil
    ) -> LargeFileScanResult {
        let start = Date()
        let root = canonicalRootPath(rootPath)
        guard let rootInfo = validateRoot(root), rootInfo.isDir else {
            return LargeFileScanResult(
                totalMatchingCount: 0,
                totalMatchingBytes: 0,
                filesChecked: 0,
                bytesScanned: 0,
                dirCount: 0,
                skippedCount: 1,
                items: []
            )
        }
        let rootDev = rootInfo.dev

        // Match MangoDisk's macOS fast path: use Spotlight (`mdutil -s` + `mdfind -0`)
        // when the scan root itself is a Spotlight-indexed volume root (e.g. `/`),
        // validating every candidate with `lstat` (`st_size`, `SF_DATALESS`, `shouldSkip`).
        if let spotlightResult = scanLargeFilesViaSpotlight(
            root: root,
            rootDev: rootDev,
            minimumBytes: minimumBytes,
            includeHidden: includeHidden,
            maxReturnedItems: maxReturnedItems,
            isCancelled: isCancelled,
            onProgress: onProgress
        ) {
            return spotlightResult
        }

        let queue = WorkQueue<String>()
        queue.push(root)

        let stateLock = NSLock()
        nonisolated(unsafe) var totalFilesChecked: Int64 = 0
        nonisolated(unsafe) var totalBytesScanned: Int64 = 0
        nonisolated(unsafe) var totalDirCount: Int64 = 0
        nonisolated(unsafe) var totalSkippedCount: Int64 = 0
        nonisolated(unsafe) var totalMatchingCount: Int64 = 0
        nonisolated(unsafe) var totalMatchingBytes: Int64 = 0
        nonisolated(unsafe) var matches: [ScannedLargeFile] = []
        nonisolated(unsafe) var lastEmit = Date.distantPast

        let workerCount = min(maxWorkers, max(1, ProcessInfo.processInfo.activeProcessorCount))
        let group = DispatchGroup()

        for _ in 0..<workerCount {
            group.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                defer { group.leave() }
                let buf = UnsafeMutableRawPointer.allocate(byteCount: bufferByteSize, alignment: 8)
                defer { buf.deallocate() }

                var batchFiles: Int64 = 0
                var batchBytes: Int64 = 0
                var batchDirs: Int64 = 0
                var batchSkipped: Int64 = 0
                var batchMatchCount: Int64 = 0
                var batchMatchBytes: Int64 = 0
                var batchMatches: [ScannedLargeFile] = []
                var lastPath = root

                func flush(force: Bool) {
                    guard force || batchFiles >= 1024 || !batchMatches.isEmpty else { return }
                    stateLock.lock()
                    totalFilesChecked += batchFiles
                    totalBytesScanned += batchBytes
                    totalDirCount += batchDirs
                    totalSkippedCount += batchSkipped
                    totalMatchingCount += batchMatchCount
                    totalMatchingBytes += batchMatchBytes
                    if !batchMatches.isEmpty {
                        matches.append(contentsOf: batchMatches)
                    }
                    let now = Date()
                    var emitSnap: LargeFileScanProgress? = nil
                    var emitTop: [ScannedLargeFile] = []
                    if onProgress != nil && now.timeIntervalSince(lastEmit) >= 0.15 {
                        lastEmit = now
                        emitSnap = LargeFileScanProgress(
                            filesChecked: totalFilesChecked,
                            bytesScanned: totalBytesScanned,
                            matchingCount: totalMatchingCount,
                            matchingBytes: totalMatchingBytes,
                            elapsedSeconds: now.timeIntervalSince(start),
                            currentPath: lastPath,
                            isRunning: true
                        )
                        emitTop = Array(matches.sorted { $0.bytes > $1.bytes }.prefix(120))
                    }
                    stateLock.unlock()

                    batchFiles = 0
                    batchBytes = 0
                    batchDirs = 0
                    batchSkipped = 0
                    batchMatchCount = 0
                    batchMatchBytes = 0
                    batchMatches.removeAll(keepingCapacity: true)

                    if let snap = emitSnap, let cb = onProgress {
                        cb(snap, emitTop)
                    }
                }

                while let dirPath = queue.pop() {
                    if isCancelled() {
                        queue.stop()
                        queue.markDone()
                        break
                    }
                    lastPath = dirPath
                    if let entries = readDirectoryEntries(atPath: dirPath, buffer: buf, bufferSize: bufferByteSize) {
                        var subdirs: [String] = []
                        for e in entries {
                            if e.attributeError != 0 || e.name.isEmpty {
                                batchSkipped += 1
                                continue
                            }
                            if !includeHidden && e.name.hasPrefix(".") {
                                batchSkipped += 1
                                continue
                            }
                            let childPath = joinPath(dirPath, e.name)
                            if MangoScanPolicy.shouldSkip(path: childPath, scanRoot: root, purpose: .largeFiles) {
                                batchSkipped += 1
                                continue
                            }
                            if e.device != rootDev || (e.mountStatus & UInt32(DIR_MNTSTATUS_MNTPOINT)) != 0 {
                                batchSkipped += 1
                                continue
                            }
                            if e.objectType == vnodeTypeDirectory {
                                if MangoScanPolicy.isDataless(flags: e.flags) {
                                    batchSkipped += 1
                                    continue
                                }
                                batchDirs += 1
                                subdirs.append(childPath)
                            } else if e.objectType == vnodeTypeRegularFile {
                                if MangoScanPolicy.isDataless(flags: e.flags) {
                                    batchSkipped += 1
                                    continue
                                }
                                batchFiles += 1
                                batchBytes += e.logicalBytes
                                if e.logicalBytes >= minimumBytes {
                                    batchMatchCount += 1
                                    batchMatchBytes += e.logicalBytes
                                    batchMatches.append(ScannedLargeFile(
                                        name: e.name,
                                        path: childPath,
                                        bytes: e.logicalBytes,
                                        modifiedAt: e.modifiedAt
                                    ))
                                }
                            } else {
                                batchSkipped += 1
                            }
                        }
                        if !subdirs.isEmpty {
                            queue.pushMany(subdirs)
                        }
                    } else if dirPath != root {
                        batchSkipped += 1
                    }
                    flush(force: false)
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

        if let cb = onProgress {
            cb(
                LargeFileScanProgress(
                    filesChecked: totalFilesChecked,
                    bytesScanned: totalBytesScanned,
                    matchingCount: totalMatchingCount,
                    matchingBytes: totalMatchingBytes,
                    elapsedSeconds: Date().timeIntervalSince(start),
                    currentPath: root,
                    isRunning: false
                ),
                finalItems
            )
        }

        return LargeFileScanResult(
            totalMatchingCount: totalMatchingCount,
            totalMatchingBytes: totalMatchingBytes,
            filesChecked: totalFilesChecked,
            bytesScanned: totalBytesScanned,
            dirCount: totalDirCount,
            skippedCount: totalSkippedCount,
            items: finalItems
        )
    }

    // MARK: - 4. Duplicate Size-Bucket Collector (MangoDisk Policy, Logical Size, Zero Cap)

    public static func collectDuplicateSizeBuckets(
        rootPath: String,
        minimumBytes: Int64,
        isCancelled: @escaping @Sendable () -> Bool = { false }
    ) -> [Int64: [DuplicateCandidateFile]] {
        let root = canonicalRootPath(rootPath)
        guard let rootInfo = validateRoot(root), rootInfo.isDir else { return [:] }
        let rootDev = rootInfo.dev
        let queue = WorkQueue<String>()
        queue.push(root)

        let lock = NSLock()
        nonisolated(unsafe) var bySize: [Int64: [DuplicateCandidateFile]] = [:]
        let workerCount = min(maxWorkers, max(1, ProcessInfo.processInfo.activeProcessorCount))
        let group = DispatchGroup()

        for _ in 0..<workerCount {
            group.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                defer { group.leave() }
                let buf = UnsafeMutableRawPointer.allocate(byteCount: bufferByteSize, alignment: 8)
                defer { buf.deallocate() }
                var local: [Int64: [DuplicateCandidateFile]] = [:]

                while let dirPath = queue.pop() {
                    if isCancelled() {
                        queue.stop()
                        queue.markDone()
                        break
                    }
                    if let entries = readDirectoryEntries(atPath: dirPath, buffer: buf, bufferSize: bufferByteSize) {
                        var subdirs: [String] = []
                        for e in entries {
                            if e.attributeError != 0 || e.name.isEmpty { continue }
                            let childPath = joinPath(dirPath, e.name)
                            if MangoScanPolicy.shouldSkip(path: childPath, scanRoot: root, purpose: .duplicateFiles) {
                                continue
                            }
                            if e.device != rootDev || (e.mountStatus & UInt32(DIR_MNTSTATUS_MNTPOINT)) != 0 {
                                continue
                            }
                            if e.objectType == vnodeTypeDirectory {
                                if MangoScanPolicy.isDataless(flags: e.flags) { continue }
                                subdirs.append(childPath)
                            } else if e.objectType == vnodeTypeRegularFile {
                                if MangoScanPolicy.isDataless(flags: e.flags) { continue }
                                guard e.logicalBytes >= minimumBytes else { continue }
                                local[e.logicalBytes, default: []].append(DuplicateCandidateFile(
                                    path: childPath,
                                    bytes: e.logicalBytes,
                                    modifiedAt: e.modifiedAt
                                ))
                            }
                        }
                        if !subdirs.isEmpty {
                            queue.pushMany(subdirs)
                        }
                    }
                    queue.markDone()
                }

                lock.lock()
                for (sz, files) in local {
                    bySize[sz, default: []].append(contentsOf: files)
                }
                lock.unlock()
            }
        }

        group.wait()
        return bySize.filter { $0.value.count >= 2 }
    }
}

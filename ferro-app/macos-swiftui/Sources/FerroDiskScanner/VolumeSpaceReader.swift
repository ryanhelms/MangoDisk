import Darwin
import Foundation

/// Reads volume total and available space via Darwin `statvfs` (`f_blocks * f_frsize`,
/// `f_bavail * f_frsize`) and discovers local volumes via `MNT_LOCAL`, matching
/// `mangodisk-platform/src/macos/volumes.rs`.
public enum VolumeSpaceReader {
    public static func read(atPath path: String, fallbackName: String = "Macintosh HD") -> VolumeSpaceSnapshot? {
        var st = statvfs()
        guard statvfs(path, &st) == 0 else { return nil }
        let blockSize = UInt64(st.f_frsize)
        let total = Int64(min(UInt64(Int64.max), UInt64(st.f_blocks).multipliedReportingOverflow(by: blockSize).partialValue))
        let avail = Int64(min(UInt64(Int64.max), UInt64(st.f_bavail).multipliedReportingOverflow(by: blockSize).partialValue))
        let name: String
        if path == "/" {
            name = (try? URL(fileURLWithPath: "/").resourceValues(forKeys: [.volumeNameKey]).volumeName) ?? fallbackName
        } else {
            let leaf = URL(fileURLWithPath: path).lastPathComponent
            name = leaf.isEmpty ? fallbackName : leaf
        }
        return VolumeSpaceSnapshot(
            name: name.isEmpty ? fallbackName : name,
            mountPoint: path,
            totalBytes: total,
            availableBytes: avail
        )
    }

    public static func listLocalVolumes() -> [VolumeSpaceSnapshot] {
        var results: [VolumeSpaceSnapshot] = []
        if let root = read(atPath: "/", fallbackName: "Macintosh HD") {
            results.append(root)
        }
        let fm = FileManager.default
        if let entries = try? fm.contentsOfDirectory(atPath: "/Volumes") {
            for name in entries.sorted() {
                if name.hasPrefix(".") { continue }
                let fullPath = "/Volumes/\(name)"
                var lst = stat()
                guard lstat(fullPath, &lst) == 0 else { continue }
                let isDir = (lst.st_mode & S_IFMT) == S_IFDIR
                guard isDir else { continue }
                guard isLocalVolume(fullPath) else { continue }
                if let vol = read(atPath: fullPath, fallbackName: name) {
                    results.append(vol)
                }
            }
        }
        return results
    }

    private static func isLocalVolume(_ path: String) -> Bool {
        var sfs = statfs()
        guard statfs(path, &sfs) == 0 else { return false }
        return (sfs.f_flags & UInt32(MNT_LOCAL)) != 0
    }
}

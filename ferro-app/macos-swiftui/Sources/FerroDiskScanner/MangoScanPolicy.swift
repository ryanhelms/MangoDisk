import Foundation

/// Exact macOS scan skip policy matching `mangodisk-platform/src/macos/directories.rs`
/// and `mangodisk-platform/src/macos/mod.rs`.
public enum MangoScanPolicy {
    /// Darwin `SF_DATALESS` flag in `st_flags` (`sys/stat.h`), marking remote cloud placeholders.
    public static let sfDataless: UInt32 = 0x4000_0000

    private static let systemCriticalRoots: [String] = [
        "/System",
        "/Library/Apple",
        "/private/var/vm",
        "/dev",
        "/Volumes/.timemachine",
    ]

    private static let sharedLibraryOrApplicationRoots: [String] = [
        "/Library",
        "/Applications",
    ]

    private static let duplicateProtectedDirectories: [String] = [
        "/bin",
        "/sbin",
        "/etc",
        "/usr",
        "/private/etc",
        "/private/var/db",
        "/var/db",
        "/private/var/log",
        "/var/log",
        "/private/var/run",
        "/var/run",
        "/private/var/root",
        "/var/root",
        "/private/var/vm",
        "/var/vm",
        "/cores",
        "/.vol",
    ]

    private static let duplicateTransientDirectories: [String] = [
        "/private/var/folders",
        "/var/folders",
        "/private/var/tmp",
        "/private/tmp",
        "/tmp",
    ]

    private static let volumeMetadataNames: Set<String> = [
        ".DocumentRevisions-V100",
        ".Spotlight-V100",
        ".Trashes",
        ".fseventsd",
    ]

    private static let managedBundleExtensions: Set<String> = [
        "app",
        "appex",
        "bundle",
        "framework",
        "kext",
        "mdimporter",
        "plugin",
        "prefpane",
        "qlgenerator",
        "xpc",
    ]

    public static func isDataless(flags: UInt32) -> Bool {
        (flags & sfDataless) != 0
    }

    public static func shouldSkip(path: String, scanRoot: String, purpose: MangoScanPurpose) -> Bool {
        if purpose == .cleanup {
            return false
        }
        if isSystemCritical(path) {
            return true
        }
        if (purpose == .largeFiles || purpose == .duplicateFiles) && isSharedLibraryOrApplication(path) {
            return true
        }
        if purpose == .duplicateFiles && isProtectedDuplicateScope(path) {
            return true
        }
        if purpose == .duplicateFiles && isTransientDuplicateScope(path, scanRoot: scanRoot) {
            return true
        }
        return false
    }

    private static func matchesRoot(_ path: String, root: String) -> Bool {
        if path == root { return true }
        let prefix = root == "/" ? "/" : root + "/"
        return path.hasPrefix(prefix)
    }

    private static func isSystemCritical(_ path: String) -> Bool {
        systemCriticalRoots.contains { matchesRoot(path, root: $0) }
    }

    private static func isSharedLibraryOrApplication(_ path: String) -> Bool {
        sharedLibraryOrApplicationRoots.contains { matchesRoot(path, root: $0) }
    }

    private static func isProtectedDuplicateScope(_ path: String) -> Bool {
        if duplicateProtectedDirectories.contains(where: { matchesRoot(path, root: $0) }) {
            return true
        }
        let components = path.split(separator: "/")
        for comp in components {
            let s = String(comp)
            if volumeMetadataNames.contains(s) {
                return true
            }
            if let dotIdx = s.lastIndex(of: ".") {
                let ext = s[s.index(after: dotIdx)...].lowercased()
                if managedBundleExtensions.contains(ext) {
                    return true
                }
            }
        }
        return false
    }

    private static func isTransientDuplicateScope(_ path: String, scanRoot: String) -> Bool {
        let pathIsTransient = duplicateTransientDirectories.contains { matchesRoot(path, root: $0) }
            || isUserLibrary(path)
        let rootIsTransient = duplicateTransientDirectories.contains { matchesRoot(scanRoot, root: $0) }
            || isUserLibrary(scanRoot)
        return pathIsTransient && !rootIsTransient
    }

    private static func isUserLibrary(_ path: String) -> Bool {
        guard path.hasPrefix("/Users/") else { return false }
        let parts = path.split(separator: "/", maxSplits: 3, omittingEmptySubsequences: true)
        return parts.count >= 3 && parts[0] == "Users" && parts[2] == "Library"
    }
}

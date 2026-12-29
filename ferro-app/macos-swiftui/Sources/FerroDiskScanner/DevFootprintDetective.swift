import Darwin
import Foundation
import os

// MARK: - Developer Footprint Detective Contracts

public enum DevFootprintCategory: String, Sendable, Codable, Equatable, Hashable, CaseIterable {
    case worktree
    case buildArtifact = "build_artifact"
    case containerVm = "container_vm"
    case mlModel = "ml_model"
    case xcodeSim = "xcode_sim"
    case other

    public var displayLabel: String {
        switch self {
        case .worktree: return "Git Worktree"
        case .buildArtifact: return "Build Artifact"
        case .containerVm: return "Container / VM"
        case .mlModel: return "ML Model"
        case .xcodeSim: return "Xcode Data"
        case .other: return "Developer Cache"
        }
    }

    public var symbolName: String {
        switch self {
        case .worktree: return "arrow.triangle.branch"
        case .buildArtifact: return "hammer"
        case .containerVm: return "shippingbox"
        case .mlModel: return "cpu"
        case .xcodeSim: return "iphone"
        case .other: return "folder"
        }
    }
}

public enum DevFootprintSafety: String, Sendable, Codable, Equatable, Hashable {
    case safeRebuildable = "safe_rebuildable"
    case mergedCleanWorktree = "merged_clean_worktree"
    case cautionRedownloadable = "caution_redownloadable"
    case protectedDirtyWorktree = "protected_dirty_worktree"
    case protectedActiveWorktree = "protected_active_worktree"

    public var canProposeCleanup: Bool {
        switch self {
        case .safeRebuildable, .mergedCleanWorktree, .cautionRedownloadable:
            return true
        case .protectedDirtyWorktree, .protectedActiveWorktree:
            return false
        }
    }

    public var riskLabel: String {
        switch self {
        case .safeRebuildable, .mergedCleanWorktree:
            return "Safe"
        case .cautionRedownloadable:
            return "Caution"
        case .protectedDirtyWorktree, .protectedActiveWorktree:
            return "Protected"
        }
    }

    public var impactWeight: Double {
        switch self {
        case .safeRebuildable: return 1.0
        case .mergedCleanWorktree: return 0.95
        case .cautionRedownloadable: return 0.72
        case .protectedDirtyWorktree, .protectedActiveWorktree: return 0.0
        }
    }
}

public struct DevFootprintFinding: Identifiable, Sendable, Codable, Equatable, Hashable {
    public let id: String
    public let label: String
    public let path: String
    public let category: DevFootprintCategory
    public let safety: DevFootprintSafety
    public let allocatedBytes: Int64
    public let modifiedAt: Date
    public let staleDays: Int
    public let reason: String
    public let rebuildHint: String
    public let impactScore: Double
    public let canProposeCleanup: Bool

    public init(
        id: String,
        label: String,
        path: String,
        category: DevFootprintCategory,
        safety: DevFootprintSafety,
        allocatedBytes: Int64,
        modifiedAt: Date,
        staleDays: Int,
        reason: String,
        rebuildHint: String,
        impactScore: Double,
        canProposeCleanup: Bool
    ) {
        self.id = id
        self.label = label
        self.path = path
        self.category = category
        self.safety = safety
        self.allocatedBytes = max(0, allocatedBytes)
        self.modifiedAt = modifiedAt
        self.staleDays = max(0, staleDays)
        self.reason = reason
        self.rebuildHint = rebuildHint
        self.impactScore = impactScore
        self.canProposeCleanup = canProposeCleanup
    }
}

public struct DevFootprintReport: Sendable, Codable, Equatable {
    public let scannedAt: Date
    public let durationMs: Int
    public let rootsScanned: [String]
    public let findings: [DevFootprintFinding]

    public init(
        scannedAt: Date,
        durationMs: Int,
        rootsScanned: [String],
        findings: [DevFootprintFinding]
    ) {
        self.scannedAt = scannedAt
        self.durationMs = max(0, durationMs)
        self.rootsScanned = rootsScanned
        self.findings = findings
    }

    public var totalBytes: Int64 {
        findings.reduce(0) { $0 + $1.allocatedBytes }
    }

    public var reclaimableBytes: Int64 {
        findings.filter(\.canProposeCleanup).reduce(0) { $0 + $1.allocatedBytes }
    }

    public var reclaimableCount: Int {
        findings.filter(\.canProposeCleanup).count
    }

    public var protectedCount: Int {
        findings.filter { !$0.canProposeCleanup }.count
    }
}

public struct DevFootprintScanOptions: Sendable, Equatable {
    public let homeDirectory: String
    public let extraRoots: [String]
    public let minBytes: Int64
    public let maxDepth: Int
    public let gitTimeoutSeconds: Double
    public let includeWellKnownLocations: Bool
    public let maxScanSeconds: Double?

    public init(
        homeDirectory: String = NSHomeDirectory(),
        extraRoots: [String] = [],
        minBytes: Int64 = 50_000_000,
        maxDepth: Int = 5,
        gitTimeoutSeconds: Double = 2.0,
        includeWellKnownLocations: Bool = true,
        maxScanSeconds: Double? = nil
    ) {
        self.homeDirectory = homeDirectory
        self.extraRoots = extraRoots
        self.minBytes = max(0, minBytes)
        self.maxDepth = max(1, min(10, maxDepth))
        self.gitTimeoutSeconds = max(0.5, min(10.0, gitTimeoutSeconds))
        self.includeWellKnownLocations = includeWellKnownLocations
        self.maxScanSeconds = maxScanSeconds.map { max(1.0, $0) }
    }
}

// MARK: - Read-Only Developer Footprint Detective (Progressive Streaming, Highest-Impact First)

public enum DevFootprintDetective {
    private static let defaultDevFolderNames = [
        "GitHub", "Developer", "Projects", "Code", "src", "repos", "workspace", "Work",
    ]
    private static let baseBranchNames = [
        "main", "master", "develop",
    ]
    private static let protectedRefCandidates = [
        "origin/main", "main", "origin/master", "master", "origin/develop", "develop",
    ]
    private static let artifactMarkers: [String: (manifests: [String], label: String, rebuildHint: String)] = [
        "target": (["Cargo.toml"], "Rust target/", "Rebuild with cargo build"),
        ".build": (["Package.swift"], "SwiftPM .build/", "Rebuild with swift build"),
        "node_modules": (["package.json"], "node_modules/", "Restore with npm/pnpm install"),
        ".next": (["package.json"], "Next.js .next/", "Rebuild with next build"),
        "dist": (["package.json", "pyproject.toml"], "dist/ bundle", "Rebuild with project build script"),
        ".venv": (["pyproject.toml", "requirements.txt", "setup.py"], "Python .venv/", "Recreate with uv/python -m venv"),
        ".gradle": (["build.gradle", "build.gradle.kts", "settings.gradle", "settings.gradle.kts"], "Gradle cache", "Regenerate on next Gradle sync"),
        "Pods": (["Podfile"], "CocoaPods Pods/", "Restore with pod install"),
    ]
    private static let skippedTraversalNames: Set<String> = [
        ".git", ".hg", ".svn", ".Trash", "Library", ".cargo", ".rustup", ".npm", ".pnpm-store",
    ]
    private static let maxConcurrentWorkers = 6

    private struct ArtifactCandidate: Sendable {
        let path: String
        let label: String
        let reason: String
        let rebuildHint: String
    }

    private struct WorktreeTarget: Sendable {
        let path: String
        let label: String
    }

    private struct AccumulatorState: Sendable {
        var findingsByPath: [String: DevFootprintFinding] = [:]
        var lastEmitTime: CFAbsoluteTime = 0
    }

    public static func scan(
        options: DevFootprintScanOptions = DevFootprintScanOptions(),
        onProgress: (@Sendable (DevFootprintReport) -> Void)? = nil
    ) -> DevFootprintReport {
        let start = CFAbsoluteTimeGetCurrent()
        let deadline = options.maxScanSeconds.map { start + $0 }
        let now = Date()
        let home = URL(fileURLWithPath: options.homeDirectory).standardizedFileURL.path
        let fm = FileManager.default

        let deadlineReached: @Sendable () -> Bool = {
            guard let deadline else { return false }
            return CFAbsoluteTimeGetCurrent() >= deadline
        }

        var rootsScanned: [String] = []
        var seenRoots = Set<String>()
        func addRoot(_ raw: String) {
            let expanded = raw.hasPrefix("~/") ? home + String(raw.dropFirst(1)) : raw
            let std = URL(fileURLWithPath: expanded).standardizedFileURL.path
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: std, isDirectory: &isDir), isDir.boolValue else { return }
            if seenRoots.insert(std).inserted {
                rootsScanned.append(std)
            }
        }

        for name in defaultDevFolderNames {
            addRoot((home as NSString).appendingPathComponent(name))
        }
        for extra in options.extraRoots {
            addRoot(extra)
        }
        let canonicalWorktreesRoot = (home as NSString).appendingPathComponent(".worktrees")
        if dirExists(canonicalWorktreesRoot) && seenRoots.insert(canonicalWorktreesRoot).inserted {
            rootsScanned.append(canonicalWorktreesRoot)
        }
        let sortedRoots = rootsScanned.sorted()

        let accBox = OSAllocatedUnfairLock(initialState: AccumulatorState())

        let makeSortedReport: @Sendable ([String: DevFootprintFinding]) -> DevFootprintReport = { dict in
            let sorted = dict.values.sorted { lhs, rhs in
                if lhs.canProposeCleanup != rhs.canProposeCleanup {
                    return lhs.canProposeCleanup && !rhs.canProposeCleanup
                }
                if lhs.impactScore != rhs.impactScore {
                    return lhs.impactScore > rhs.impactScore
                }
                if lhs.allocatedBytes != rhs.allocatedBytes {
                    return lhs.allocatedBytes > rhs.allocatedBytes
                }
                return lhs.path < rhs.path
            }
            let durationMs = Int(((CFAbsoluteTimeGetCurrent() - start) * 1000.0).rounded())
            return DevFootprintReport(
                scannedAt: now,
                durationMs: durationMs,
                rootsScanned: sortedRoots,
                findings: sorted
            )
        }

        let record: @Sendable (DevFootprintFinding, Bool) -> Void = { finding, emitIfDue in
            let std = URL(fileURLWithPath: finding.path).standardizedFileURL.path
            let snapshot: DevFootprintReport? = accBox.withLock { state in
                if let existing = state.findingsByPath[std] {
                    if finding.allocatedBytes > existing.allocatedBytes {
                        state.findingsByPath[std] = finding
                    }
                } else {
                    state.findingsByPath[std] = finding
                }
                guard emitIfDue, onProgress != nil else { return nil }
                let nowCFA = CFAbsoluteTimeGetCurrent()
                if nowCFA - state.lastEmitTime >= 1.1 {
                    state.lastEmitTime = nowCFA
                    return makeSortedReport(state.findingsByPath)
                }
                return nil
            }
            if let snapshot, let onProgress {
                onProgress(snapshot)
            }
        }

        let emitNow: @Sendable () -> Void = {
            guard let onProgress else { return }
            let snapshot = accBox.withLock { state -> DevFootprintReport in
                state.lastEmitTime = CFAbsoluteTimeGetCurrent()
                return makeSortedReport(state.findingsByPath)
            }
            onProgress(snapshot)
        }

        // Stage 1 — Well-known Containers / VMs / ML Models / Xcode (highest impact, finishes fast!)
        if options.includeWellKnownLocations && !Task.isCancelled && !deadlineReached() {
            let wellKnown: [(relPath: String, label: String, category: DevFootprintCategory, safety: DevFootprintSafety, reason: String, rebuildHint: String)] = [
                ("Library/Developer/Xcode/DerivedData", "Xcode DerivedData", .buildArtifact, .safeRebuildable, "Compiled Xcode intermediate build products and indexes.", "Rebuilds automatically on next Xcode build."),
                ("Library/Developer/Xcode/iOS DeviceSupport", "iOS DeviceSupport Symbols", .xcodeSim, .safeRebuildable, "Debug symbols downloaded for previously connected iOS devices.", "Re-downloads automatically when a device reconnects."),
                ("Library/Developer/CoreSimulator/Devices", "Xcode Simulator Devices", .xcodeSim, .cautionRedownloadable, "Simulator runtimes, app sandboxes, and simulator caches.", "Recreate unused simulators with xcrun simctl."),
                ("Library/Developer/Xcode/Archives", "Xcode Archives", .xcodeSim, .cautionRedownloadable, "Signed app archives kept for dSYM symbolication and submission.", "Review before removing historical release archives."),
                ("Library/Containers/com.docker.docker", "Docker Desktop Data", .containerVm, .cautionRedownloadable, "Docker virtual disk, images, containers, and build cache.", "Prune inside Docker or re-pull container images."),
                ("Library/Group Containers/HUAQ24HBR6.dev.orbstack", "OrbStack Data", .containerVm, .cautionRedownloadable, "OrbStack Linux VMs, Docker images, and volume snapshots.", "Prune unused images/volumes via orb or docker system prune."),
                (".orbstack", "OrbStack Runtime State", .containerVm, .cautionRedownloadable, "OrbStack configuration and VM metadata.", "Managed by OrbStack."),
                (".colima", "Colima VMs", .containerVm, .cautionRedownloadable, "Colima VM disks and container layer storage.", "Recreate with colima start if removed."),
                ("Library/Containers/com.utmapp.UTM", "UTM Virtual Machines", .containerVm, .cautionRedownloadable, "UTM guest operating system disk images.", "Back up important VMs before deleting."),
                (".ollama/models", "Ollama Local Models", .mlModel, .cautionRedownloadable, "Downloaded local LLM weight blobs.", "Re-download with ollama pull <model>."),
                (".cache/huggingface", "Hugging Face Model Cache", .mlModel, .cautionRedownloadable, "Cached datasets and transformer model weights.", "Re-downloads on next load."),
                (".cache/lm-studio", "LM Studio Model Cache", .mlModel, .cautionRedownloadable, "Downloaded GGUF/MLX local models.", "Re-download in LM Studio."),
            ]

            let wkCursor = OSAllocatedUnfairLock<Int>(initialState: 0)
            let wkWorkers = min(maxConcurrentWorkers, wellKnown.count)
            DispatchQueue.concurrentPerform(iterations: wkWorkers) { _ in
                while true {
                    if Task.isCancelled || deadlineReached() { return }
                    let idx = wkCursor.withLock { v -> Int in let cur = v; v += 1; return cur }
                    guard idx < wellKnown.count else { return }
                    let spec = wellKnown[idx]
                    let fullPath = (home as NSString).appendingPathComponent(spec.relPath)
                    guard dirExists(fullPath) else { continue }
                    let (bytes, latestMod) = measureAllocatedDirectory(atPath: fullPath)
                    guard bytes >= options.minBytes else { continue }
                    let finding = makeFinding(
                        label: spec.label,
                        path: fullPath,
                        category: spec.category,
                        safety: spec.safety,
                        allocatedBytes: bytes,
                        modifiedAt: latestMod,
                        staleDays: daysSince(latestMod, now: now),
                        reason: spec.reason,
                        rebuildHint: spec.rebuildHint
                    )
                    record(finding, true)
                }
            }
            emitNow()
        }

        // Stage 2 — Fast metadata-only DFS across dev roots to collect artifact candidates & worktrees
        var artifactCandidates: [ArtifactCandidate] = []
        var worktreeTargets: [WorktreeTarget] = []
        var seenWorktrees = Set<String>()

        if dirExists(canonicalWorktreesRoot) {
            if let repoDirs = try? fm.contentsOfDirectory(atPath: canonicalWorktreesRoot) {
                for repoName in repoDirs.sorted() where !repoName.hasPrefix(".") {
                    let repoDir = (canonicalWorktreesRoot as NSString).appendingPathComponent(repoName)
                    guard dirExists(repoDir),
                          let wtNames = try? fm.contentsOfDirectory(atPath: repoDir) else { continue }
                    for wtName in wtNames.sorted() where !wtName.hasPrefix(".") {
                        let wtPath = (repoDir as NSString).appendingPathComponent(wtName)
                        guard dirExists(wtPath), seenWorktrees.insert(wtPath).inserted else { continue }
                        worktreeTargets.append(WorktreeTarget(path: wtPath, label: "\(repoName)/\(wtName)"))
                    }
                }
            }
        }

        for root in sortedRoots where root != canonicalWorktreesRoot {
            if Task.isCancelled || deadlineReached() { break }
            collectDevRootCandidates(
                root: root,
                options: options,
                seenWorktrees: &seenWorktrees,
                artifactCandidates: &artifactCandidates,
                worktreeTargets: &worktreeTargets
            )
        }

        // Measure rebuildable build artifacts concurrently and stream progress
        let artifactsSnapshot = artifactCandidates
        if !artifactsSnapshot.isEmpty && !Task.isCancelled && !deadlineReached() {
            let artCursor = OSAllocatedUnfairLock<Int>(initialState: 0)
            let artWorkers = min(maxConcurrentWorkers, artifactsSnapshot.count)
            DispatchQueue.concurrentPerform(iterations: artWorkers) { _ in
                while true {
                    if Task.isCancelled || deadlineReached() { return }
                    let idx = artCursor.withLock { v -> Int in let cur = v; v += 1; return cur }
                    guard idx < artifactsSnapshot.count else { return }
                    let cand = artifactsSnapshot[idx]
                    let (bytes, latestMod) = measureAllocatedDirectory(atPath: cand.path)
                    guard bytes >= options.minBytes else { continue }
                    let finding = makeFinding(
                        label: cand.label,
                        path: cand.path,
                        category: .buildArtifact,
                        safety: .safeRebuildable,
                        allocatedBytes: bytes,
                        modifiedAt: latestMod,
                        staleDays: daysSince(latestMod, now: now),
                        reason: cand.reason,
                        rebuildHint: cand.rebuildHint
                    )
                    record(finding, true)
                }
            }
            emitNow()
        }

        // Stage 3 — Inspect all discovered Git worktrees concurrently and stream progress
        let worktreesSnapshot = worktreeTargets
        if !worktreesSnapshot.isEmpty && !Task.isCancelled && !deadlineReached() {
            let wtCursor = OSAllocatedUnfairLock<Int>(initialState: 0)
            let wtWorkers = min(maxConcurrentWorkers, worktreesSnapshot.count)
            DispatchQueue.concurrentPerform(iterations: wtWorkers) { _ in
                while true {
                    if Task.isCancelled || deadlineReached() { return }
                    let idx = wtCursor.withLock { v -> Int in let cur = v; v += 1; return cur }
                    guard idx < worktreesSnapshot.count else { return }
                    let target = worktreesSnapshot[idx]
                    if let finding = inspectWorktree(
                        at: target.path,
                        labelPrefix: target.label,
                        options: options,
                        now: now
                    ) {
                        record(finding, true)
                    }
                }
            }
        }

        return accBox.withLock { makeSortedReport($0.findingsByPath) }
    }

    // MARK: - Fast Metadata-Only Dev Root Candidate Collector

    private static func collectDevRootCandidates(
        root: String,
        options: DevFootprintScanOptions,
        seenWorktrees: inout Set<String>,
        artifactCandidates: inout [ArtifactCandidate],
        worktreeTargets: inout [WorktreeTarget]
    ) {
        let fm = FileManager.default
        var stack: [(path: String, depth: Int)] = [(root, 0)]
        var rootStat = stat()
        guard lstat(root, &rootStat) == 0 else { return }
        let rootDevice = rootStat.st_dev

        while let current = stack.popLast() {
            if Task.isCancelled { return }
            let dirPath = current.path
            let depth = current.depth

            let leaf = (dirPath as NSString).lastPathComponent
            if depth > 0 && leaf.hasSuffix("-wt") && isGitWorktreeMarker(at: dirPath) {
                if seenWorktrees.insert(dirPath).inserted {
                    worktreeTargets.append(WorktreeTarget(path: dirPath, label: leaf))
                }
                continue
            }

            let gitWorktreesMeta = (dirPath as NSString).appendingPathComponent(".git/worktrees")
            if dirExists(gitWorktreesMeta), let entries = try? fm.contentsOfDirectory(atPath: gitWorktreesMeta) {
                for name in entries where !name.hasPrefix(".") {
                    let gitdirFile = ((gitWorktreesMeta as NSString).appendingPathComponent(name) as NSString).appendingPathComponent("gitdir")
                    if let rawGitdir = try? String(contentsOfFile: gitdirFile, encoding: .utf8) {
                        let cleaned = rawGitdir.trimmingCharacters(in: .whitespacesAndNewlines)
                        let wtRoot = URL(fileURLWithPath: cleaned).deletingLastPathComponent().standardizedFileURL.path
                        if dirExists(wtRoot) && seenWorktrees.insert(wtRoot).inserted {
                            let label = "\((dirPath as NSString).lastPathComponent)/\((wtRoot as NSString).lastPathComponent)"
                            worktreeTargets.append(WorktreeTarget(path: wtRoot, label: label))
                        }
                    }
                }
            }

            guard let children = try? fm.contentsOfDirectory(atPath: dirPath) else { continue }
            let childSet = Set(children)

            for child in children {
                if Task.isCancelled { return }
                let childPath = (dirPath as NSString).appendingPathComponent(child)

                if let spec = artifactMarkers[child] {
                    if let matchedManifest = spec.manifests.first(where: { childSet.contains($0) }),
                       isRealDirectoryOnDevice(childPath, device: rootDevice) {
                        let projectName = (dirPath as NSString).lastPathComponent
                        artifactCandidates.append(ArtifactCandidate(
                            path: childPath,
                            label: "\(projectName) · \(spec.label)",
                            reason: "Rebuildable build output next to \(matchedManifest).",
                            rebuildHint: spec.rebuildHint
                        ))
                        continue
                    }
                }

                if depth >= options.maxDepth { continue }
                if skippedTraversalNames.contains(child) { continue }
                if child.hasPrefix(".") && child != ".worktrees" { continue }
                if artifactMarkers[child] != nil { continue }
                guard isRealDirectoryOnDevice(childPath, device: rootDevice) else { continue }
                stack.append((childPath, depth + 1))
            }
        }
    }

    // MARK: - Git Worktree Safety Inspector (Strictly Read-Only)

    private static func inspectWorktree(
        at path: String,
        labelPrefix: String,
        options: DevFootprintScanOptions,
        now: Date
    ) -> DevFootprintFinding? {
        guard isGitWorktreeMarker(at: path) else {
            return nil
        }

        guard let statusOut = runGitReadOnly(
            ["-C", path, "--no-optional-locks", "status", "--porcelain=v1", "-b"],
            timeoutSeconds: options.gitTimeoutSeconds
        ) else {
            let (bytes, latestMod) = measureAllocatedDirectory(atPath: path)
            return makeFinding(
                label: labelPrefix,
                path: path,
                category: .worktree,
                safety: .protectedActiveWorktree,
                allocatedBytes: bytes,
                modifiedAt: latestMod,
                staleDays: daysSince(latestMod, now: now),
                reason: "Could not verify git cleanliness; protected by default.",
                rebuildHint: "Inspect manually with git status."
            )
        }

        let lines = statusOut.split(separator: "\n", omittingEmptySubsequences: true)
        var currentBranch = ""
        var isDirty = false
        for line in lines {
            if line.hasPrefix("## ") {
                let header = line.dropFirst(3)
                if header.hasPrefix("HEAD") || header.hasPrefix("No commits yet") {
                    currentBranch = "HEAD"
                } else if let dotsRange = header.range(of: "...") {
                    currentBranch = String(header[..<dotsRange.lowerBound])
                } else {
                    currentBranch = String(header.split(separator: " ", maxSplits: 1).first ?? "")
                }
            } else {
                isDirty = true
                break
            }
        }

        let (bytes, latestMod) = measureAllocatedDirectory(atPath: path)
        let staleDays = daysSince(latestMod, now: now)

        if isDirty {
            guard bytes >= options.minBytes || options.minBytes <= 1_000_000 else { return nil }
            return makeFinding(
                label: labelPrefix,
                path: path,
                category: .worktree,
                safety: .protectedDirtyWorktree,
                allocatedBytes: bytes,
                modifiedAt: latestMod,
                staleDays: staleDays,
                reason: "Has uncommitted or untracked changes — never safe to delete.",
                rebuildHint: "Commit, stash, or discard changes manually before removing."
            )
        }

        if baseBranchNames.contains(currentBranch) {
            guard bytes >= options.minBytes || options.minBytes <= 1_000_000 else { return nil }
            return makeFinding(
                label: labelPrefix,
                path: path,
                category: .worktree,
                safety: .protectedActiveWorktree,
                allocatedBytes: bytes,
                modifiedAt: latestMod,
                staleDays: staleDays,
                reason: "Primary branch (\(currentBranch)) worktree is protected.",
                rebuildHint: "Keep primary repository branches."
            )
        }

        guard bytes >= options.minBytes || options.minBytes <= 1_000_000 else {
            return nil
        }

        let mergedRefsOut = runGitReadOnly(
            [
                "-C", path, "--no-optional-locks",
                "for-each-ref", "--format=%(refname:short)", "--contains=HEAD",
                "refs/heads/main", "refs/heads/master", "refs/heads/develop",
                "refs/remotes/origin/main", "refs/remotes/origin/master", "refs/remotes/origin/develop",
            ],
            timeoutSeconds: options.gitTimeoutSeconds
        ) ?? ""
        let containingRefs = Set(
            mergedRefsOut
                .split(separator: "\n", omittingEmptySubsequences: true)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        )
        let mergedIntoRef = protectedRefCandidates.first { containingRefs.contains($0) }

        if let baseRef = mergedIntoRef {
            let branchNote = currentBranch.isEmpty || currentBranch == "HEAD" ? "Detached HEAD" : "Branch \(currentBranch)"
            return makeFinding(
                label: labelPrefix,
                path: path,
                category: .worktree,
                safety: .mergedCleanWorktree,
                allocatedBytes: bytes,
                modifiedAt: latestMod,
                staleDays: staleDays,
                reason: "\(branchNote) is clean and merged into \(baseRef).",
                rebuildHint: "Remove with git worktree remove after review."
            )
        }

        return makeFinding(
            label: labelPrefix,
            path: path,
            category: .worktree,
            safety: .protectedActiveWorktree,
            allocatedBytes: bytes,
            modifiedAt: latestMod,
            staleDays: staleDays,
            reason: "Clean worktree with unmerged commits — protected from auto-cleanup.",
            rebuildHint: "Merge or archive branch before removing worktree."
        )
    }

    // MARK: - Helpers

    private static func makeFinding(
        label: String,
        path: String,
        category: DevFootprintCategory,
        safety: DevFootprintSafety,
        allocatedBytes: Int64,
        modifiedAt: Date,
        staleDays: Int,
        reason: String,
        rebuildHint: String
    ) -> DevFootprintFinding {
        let std = URL(fileURLWithPath: path).standardizedFileURL.path
        let gb = Double(allocatedBytes) / 1_000_000_000.0
        let staleBonus = 1.0 + (min(Double(max(0, staleDays)), 180.0) / 180.0) * 0.5
        let score = ((gb * safety.impactWeight * staleBonus) * 100.0).rounded() / 100.0
        let stableHash = fnv1a64(std)
        return DevFootprintFinding(
            id: "dev_\(String(stableHash, radix: 16))",
            label: label,
            path: std,
            category: category,
            safety: safety,
            allocatedBytes: allocatedBytes,
            modifiedAt: modifiedAt,
            staleDays: staleDays,
            reason: reason,
            rebuildHint: rebuildHint,
            impactScore: score,
            canProposeCleanup: safety.canProposeCleanup
        )
    }

    private static func fnv1a64(_ text: String) -> UInt64 {
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1_099_511_628_211
        }
        return hash
    }

    private static func daysSince(_ date: Date, now: Date) -> Int {
        guard date.timeIntervalSince1970 > 0 else { return 0 }
        let seconds = max(0, now.timeIntervalSince(date))
        return Int(seconds / 86_400.0)
    }

    private static func dirExists(_ path: String) -> Bool {
        var st = stat()
        guard lstat(path, &st) == 0 else { return false }
        return (st.st_mode & S_IFMT) == S_IFDIR
    }

    private static func isRealDirectoryOnDevice(_ path: String, device: dev_t) -> Bool {
        var st = stat()
        guard lstat(path, &st) == 0 else { return false }
        guard (st.st_mode & S_IFMT) == S_IFDIR else { return false }
        return st.st_dev == device
    }

    private static func isGitWorktreeMarker(at path: String) -> Bool {
        let dotGit = (path as NSString).appendingPathComponent(".git")
        var st = stat()
        guard lstat(dotGit, &st) == 0 else { return false }
        return (st.st_mode & S_IFMT) == S_IFREG || (st.st_mode & S_IFMT) == S_IFDIR
    }

    private static let attrCmnError: UInt32 = 0x2000_0000
    private static let vnodeTypeRegularFile: UInt32 = 1
    private static let vnodeTypeDirectory: UInt32 = 2
    private static let bulkBufferSize = 64 * 1024

    /// Sparse-safe allocated disk usage using Darwin `getattrlistbulk` (`ATTR_FILE_ALLOCSIZE`),
    /// avoiding per-file `lstat` syscalls, symlinks, `SF_DATALESS` cloud placeholders,
    /// and cross-device mount points.
    public static func measureAllocatedDirectory(atPath rootPath: String) -> (bytes: Int64, latestModified: Date) {
        var rootStat = stat()
        guard lstat(rootPath, &rootStat) == 0 else {
            return (0, Date(timeIntervalSince1970: 0))
        }
        let rootMode = rootStat.st_mode & S_IFMT
        if rootMode == S_IFREG {
            if MangoScanPolicy.isDataless(flags: rootStat.st_flags) {
                return (0, Date(timeIntervalSince1970: 0))
            }
            let alloc = Int64(rootStat.st_blocks) * 512
            let mod = Date(timeIntervalSince1970: TimeInterval(rootStat.st_mtimespec.tv_sec))
            return (max(0, alloc), mod)
        }
        guard rootMode == S_IFDIR else {
            return (0, Date(timeIntervalSince1970: 0))
        }

        let rootDev = rootStat.st_dev
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: bulkBufferSize, alignment: 8)
        defer { buffer.deallocate() }

        var al = attrlist()
        al.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
        al.commonattr = UInt32(ATTR_CMN_RETURNED_ATTRS)
            | attrCmnError
            | UInt32(ATTR_CMN_NAME)
            | UInt32(ATTR_CMN_DEVID)
            | UInt32(ATTR_CMN_OBJTYPE)
            | UInt32(ATTR_CMN_MODTIME)
            | UInt32(ATTR_CMN_FLAGS)
        al.dirattr = UInt32(ATTR_DIR_MOUNTSTATUS)
        al.fileattr = UInt32(ATTR_FILE_ALLOCSIZE)

        var totalBytes: Int64 = 0
        var latestSec: Int = rootStat.st_mtimespec.tv_sec
        var stack: [String] = [rootPath]

        while let dirPath = stack.popLast() {
            if Task.isCancelled { break }
            let fd = open(dirPath, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
            guard fd >= 0 else { continue }
            defer { close(fd) }

            while true {
                let count = getattrlistbulk(fd, &al, buffer, bulkBufferSize, 0)
                if count <= 0 { break }
                let raw = UnsafeRawPointer(buffer)
                var offset = 0
                for _ in 0..<Int(count) {
                    guard offset + 4 <= bulkBufferSize else { break }
                    let recordLen = Int(raw.advanced(by: offset).loadUnaligned(as: UInt32.self))
                    let recordEnd = offset + recordLen
                    guard recordLen > 0, recordEnd <= bulkBufferSize else { break }

                    var cursor = offset + 4
                    guard cursor + MemoryLayout<attribute_set_t>.size <= recordEnd else {
                        offset = recordEnd
                        continue
                    }
                    let returned = raw.advanced(by: cursor).loadUnaligned(as: attribute_set_t.self)
                    cursor += MemoryLayout<attribute_set_t>.size

                    var attrErr: UInt32 = 0
                    if (returned.commonattr & attrCmnError) != 0, cursor + 4 <= recordEnd {
                        attrErr = raw.advanced(by: cursor).loadUnaligned(as: UInt32.self)
                        cursor += 4
                    }

                    guard (returned.commonattr & UInt32(ATTR_CMN_NAME)) != 0,
                          cursor + MemoryLayout<attrreference_t>.size <= recordEnd else {
                        offset = recordEnd
                        continue
                    }
                    let nameRefOffset = cursor
                    let nameRef = raw.advanced(by: cursor).loadUnaligned(as: attrreference_t.self)
                    cursor += MemoryLayout<attrreference_t>.size

                    var dev: dev_t = rootDev
                    if (returned.commonattr & UInt32(ATTR_CMN_DEVID)) != 0, cursor + MemoryLayout<dev_t>.size <= recordEnd {
                        dev = raw.advanced(by: cursor).loadUnaligned(as: dev_t.self)
                        cursor += MemoryLayout<dev_t>.size
                    }

                    var objType: UInt32 = 0
                    if (returned.commonattr & UInt32(ATTR_CMN_OBJTYPE)) != 0, cursor + 4 <= recordEnd {
                        objType = raw.advanced(by: cursor).loadUnaligned(as: UInt32.self)
                        cursor += 4
                    }

                    var modSec: Int = 0
                    if (returned.commonattr & UInt32(ATTR_CMN_MODTIME)) != 0, cursor + MemoryLayout<timespec>.size <= recordEnd {
                        let ts = raw.advanced(by: cursor).loadUnaligned(as: timespec.self)
                        modSec = ts.tv_sec
                        cursor += MemoryLayout<timespec>.size
                    }

                    var flags: UInt32 = 0
                    if (returned.commonattr & UInt32(ATTR_CMN_FLAGS)) != 0, cursor + 4 <= recordEnd {
                        flags = raw.advanced(by: cursor).loadUnaligned(as: UInt32.self)
                        cursor += 4
                    }

                    var mntStatus: UInt32 = 0
                    if (returned.dirattr & UInt32(ATTR_DIR_MOUNTSTATUS)) != 0, cursor + 4 <= recordEnd {
                        mntStatus = raw.advanced(by: cursor).loadUnaligned(as: UInt32.self)
                        cursor += 4
                    }

                    var allocBytes: Int64 = 0
                    if (returned.fileattr & UInt32(ATTR_FILE_ALLOCSIZE)) != 0, cursor + 8 <= recordEnd {
                        allocBytes = raw.advanced(by: cursor).loadUnaligned(as: Int64.self)
                    }

                    offset = recordEnd
                    if attrErr != 0 { continue }
                    if dev != rootDev { continue }
                    if (mntStatus & UInt32(DIR_MNTSTATUS_MNTPOINT)) != 0 { continue }
                    if MangoScanPolicy.isDataless(flags: flags) { continue }

                    if objType == vnodeTypeRegularFile {
                        if allocBytes > 0 {
                            totalBytes = totalBytes.addingReportingOverflow(allocBytes).overflow ? Int64.max : totalBytes + allocBytes
                        }
                        if modSec > latestSec { latestSec = modSec }
                    } else if objType == vnodeTypeDirectory {
                        let strStart = nameRefOffset + Int(nameRef.attr_dataoffset)
                        let strLen = Int(nameRef.attr_length)
                        guard strStart >= 0, strLen > 0, strStart + strLen <= recordEnd else { continue }
                        let nameBytes = UnsafeRawBufferPointer(start: raw.advanced(by: strStart), count: max(0, strLen - 1))
                        guard let name = String(bytes: nameBytes, encoding: .utf8),
                              !name.isEmpty, name != ".", name != ".." else { continue }
                        let fullPath = dirPath == "/" ? "/\(name)" : "\(dirPath)/\(name)"
                        stack.append(fullPath)
                        if modSec > latestSec { latestSec = modSec }
                    }
                }
            }
        }

        return (totalBytes, Date(timeIntervalSince1970: TimeInterval(latestSec)))
    }

    private static func runGitReadOnly(_ args: [String], timeoutSeconds: Double) -> String? {
        let result = runGitProcess(args, timeoutSeconds: timeoutSeconds)
        guard result.exitCode == 0 else { return nil }
        return result.stdout
    }

    private static func runGitProcess(_ args: [String], timeoutSeconds: Double) -> (exitCode: Int32, stdout: String) {
        let proc = Process()
        let outPipe = Pipe()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        proc.arguments = args
        proc.standardOutput = outPipe
        proc.standardError = FileHandle.nullDevice
        var env = ProcessInfo.processInfo.environment
        env["GIT_TERMINAL_PROMPT"] = "0"
        env["LC_ALL"] = "C"
        proc.environment = env

        let deadline = Date().addingTimeInterval(timeoutSeconds)
        do {
            try proc.run()
        } catch {
            return (-1, "")
        }

        let dataBox = OSAllocatedUnfairLock<Data>(initialState: Data())
        let readGroup = DispatchGroup()
        readGroup.enter()
        let handle = outPipe.fileHandleForReading
        DispatchQueue.global(qos: .utility).async {
            let captured = handle.readDataToEndOfFile()
            dataBox.withLock { $0 = captured }
            readGroup.leave()
        }

        let sem = DispatchSemaphore(value: 0)
        proc.terminationHandler = { _ in sem.signal() }
        let waitResult = sem.wait(timeout: .now() + max(0.2, deadline.timeIntervalSinceNow))
        if waitResult == .timedOut {
            proc.terminate()
            usleep(50_000)
            if proc.isRunning {
                kill(proc.processIdentifier, SIGKILL)
            }
            return (-1, "")
        }
        _ = readGroup.wait(timeout: .now() + 0.5)
        let text = dataBox.withLock { String(data: $0, encoding: .utf8) ?? "" }
        return (proc.terminationStatus, text)
    }
}

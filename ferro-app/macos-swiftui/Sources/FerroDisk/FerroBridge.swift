import AppKit
import Darwin
import FerroDiskAcp
import FerroDiskScanner
import Foundation
import Observation
import os
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Wire Contracts for Pure-Ferro MVU Bridge (stdio_ndjson)

struct FerroIrPayloadDTO: Decodable, Sendable {
    let schemaVersion: Int
    let renderer: String
    let contractId: String
    let title: String
    let theme: FerroThemeTokensDTO

    enum CodingKeys: String, CodingKey {
        case renderer, title, theme
        case schemaVersion = "schema_version"
        case contractId = "contract_id"
    }
}

struct FerroRenderEnvelopeDTO: Decodable, Sendable {
    let kind: String
    let screen: String
    let pillar: String
    let theme: String
    let auditOk: Bool
    let ir: FerroIrPayloadDTO

    enum CodingKeys: String, CodingKey {
        case kind, screen, pillar, theme, ir
        case auditOk = "audit_ok"
    }
}

// MARK: - Core View Models

struct VolumeStats: Sendable {
    let name: String
    let totalBytes: Int64
    let freeBytes: Int64
    var usedBytes: Int64 { max(0, totalBytes - freeBytes) }
    var usedFraction: Double { totalBytes > 0 ? Double(usedBytes) / Double(totalBytes) : 0 }
    var freeLabel: String { MangoByteFormat.format(freeBytes) }
    var totalLabel: String { MangoByteFormat.format(totalBytes) }
    var percentLabel: String { String(format: "%.1f%%", usedFraction * 100.0) }
}

struct LiveProcessRow: Identifiable, Equatable, Sendable {
    let id: Int
    let name: String
    let cpu: Double
    let memMB: Double
    let ioMBs: Double
    let isProtected: Bool
    let path: String
}

struct StartupAgentCard: Identifiable, Sendable {
    let id: String
    let name: String
    let detail: String
    let stage: String
    var enabled: Bool
    let isProtected: Bool
    let program: String
    let runAtLoad: Bool
    let isRunning: Bool
    let pid: Int?

    init(
        id: String,
        name: String,
        detail: String,
        stage: String,
        enabled: Bool,
        isProtected: Bool,
        program: String = "",
        runAtLoad: Bool = false,
        isRunning: Bool = false,
        pid: Int? = nil
    ) {
        self.id = id
        self.name = name
        self.detail = detail
        self.stage = stage
        self.enabled = enabled
        self.isProtected = isProtected
        self.program = program
        self.runAtLoad = runAtLoad
        self.isRunning = isRunning
        self.pid = pid
    }
}

struct AiToolCallRecord: Identifiable, Sendable, Equatable {
    let id: String
    var name: String
    var kind: AcpToolCallKind
    var status: AcpToolCallStatus
    var argsSummary: String
}

struct AiChatMessage: Identifiable, Sendable {
    let id = UUID()
    let isUser: Bool
    var text: String
    let actionTitle: String?
    let actionTargetScreen: String?
    var thinkingText: String
    var toolCalls: [AiToolCallRecord]
    var proposals: [AcpCleanupProposal]
    var isStreaming: Bool
    var providerLabel: String

    init(
        isUser: Bool,
        text: String,
        actionTitle: String? = nil,
        actionTargetScreen: String? = nil,
        thinkingText: String = "",
        toolCalls: [AiToolCallRecord] = [],
        proposals: [AcpCleanupProposal] = [],
        isStreaming: Bool = false,
        providerLabel: String = "Ferro Core"
    ) {
        self.isUser = isUser
        self.text = text
        self.actionTitle = actionTitle
        self.actionTargetScreen = actionTargetScreen
        self.thinkingText = thinkingText
        self.toolCalls = toolCalls
        self.proposals = proposals
        self.isStreaming = isStreaming
        self.providerLabel = providerLabel
    }
}

struct CleanupTargetItem: Identifiable, Sendable {
    let id: String
    let label: String
    let path: String
    let bytes: Int64
    let fileCount: Int
    var enabled: Bool
    let ruleId: String?
    let riskLabel: String?
    let ruleDescription: String?

    init(
        id: String,
        label: String,
        path: String,
        bytes: Int64,
        fileCount: Int,
        enabled: Bool,
        ruleId: String? = nil,
        riskLabel: String? = nil,
        ruleDescription: String? = nil
    ) {
        self.id = id
        self.label = label
        self.path = path
        self.bytes = bytes
        self.fileCount = fileCount
        self.enabled = enabled
        self.ruleId = ruleId
        self.riskLabel = riskLabel
        self.ruleDescription = ruleDescription
    }

    var sizeLabel: String { MangoByteFormat.format(bytes) }
}

struct SelectedStratumSummary: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let selectedBytes: Int64
    let isEnabled: Bool
}

struct ScanScopePreset: Identifiable, Equatable, Sendable {
    let id: String
    let label: String
    let detail: String?
}

// MARK: - Persisted Settings Keys

private enum SettingsKey {
    static let updateIntervalMs = "ferro.updateIntervalMs"
    static let includeHiddenInScans = "ferro.includeHiddenInScans"
    static let defaultScanScope = "ferro.defaultScanScope"
    static let duplicateMinKB = "ferro.duplicateMinKB"
    static let scanConcurrency = "ferro.scanConcurrency"
    static let scanPriorityBalanced = "ferro.scanPriorityBalanced"
    static let useBinaryUnits = "ferro.useBinaryUnits"
    static let excludedPathsText = "ferro.excludedPathsText"
    static let deletionMode = "ferro.deletionMode"
    static let aiUseLocalCli = "ferro.aiUseLocalCli"
    static let selectedAiAgentId = "ferro.selectedAiAgentId"
}

// MARK: - Observable App Controller (@MainActor, Swift 6 Strict Concurrency)

@MainActor
@Observable
final class FerroAppModel {
    var activeScreen: String = "storage_cleanup"
    var activePillar: String = "storage"
    var theme: UiThemeStyle = UiThemeStyle(from: .defaultFerro)
    var themeId: String = "ferro"
    var bridgeConnected: Bool = false
    var auditPassed: Bool = true
    var showPreferencesSheet: Bool = false
    var statusToast: String? = nil

    // MVU toggles synced with Ferro core
    var devCachesOn: Bool = true
    var sysCachesOn: Bool = true
    var logsOn: Bool = true
    var trashOn: Bool = false
    var aiMutationsOn: Bool = false
    var procTreeView: Bool = false
    var dupRule: String = "newest"

    // User-Configurable Settings (Persisted in UserDefaults)
    var updateIntervalMs: Int = FerroAppModel.loadPositiveInt(SettingsKey.updateIntervalMs, defaultValue: 200) {
        didSet { UserDefaults.standard.set(updateIntervalMs, forKey: SettingsKey.updateIntervalMs) }
    }
    var includeHiddenInScans: Bool = (UserDefaults.standard.object(forKey: SettingsKey.includeHiddenInScans) as? Bool) ?? true {
        didSet { UserDefaults.standard.set(includeHiddenInScans, forKey: SettingsKey.includeHiddenInScans) }
    }
    var defaultScanScope: String = FerroAppModel.loadNonEmptyString(SettingsKey.defaultScanScope, defaultValue: NSHomeDirectory()) {
        didSet { UserDefaults.standard.set(defaultScanScope, forKey: SettingsKey.defaultScanScope) }
    }
    var duplicateMinKB: Int = FerroAppModel.loadPositiveInt(SettingsKey.duplicateMinKB, defaultValue: 200) {
        didSet { UserDefaults.standard.set(duplicateMinKB, forKey: SettingsKey.duplicateMinKB) }
    }
    var scanConcurrency: Int = min(16, max(1, FerroAppModel.loadPositiveInt(SettingsKey.scanConcurrency, defaultValue: 6))) {
        didSet { UserDefaults.standard.set(scanConcurrency, forKey: SettingsKey.scanConcurrency) }
    }
    var scanPriorityBalanced: Bool = (UserDefaults.standard.object(forKey: SettingsKey.scanPriorityBalanced) as? Bool) ?? true {
        didSet { UserDefaults.standard.set(scanPriorityBalanced, forKey: SettingsKey.scanPriorityBalanced) }
    }
    var useBinaryUnits: Bool = UserDefaults.standard.bool(forKey: SettingsKey.useBinaryUnits) {
        didSet { UserDefaults.standard.set(useBinaryUnits, forKey: SettingsKey.useBinaryUnits) }
    }
    var excludedPathsText: String = UserDefaults.standard.string(forKey: SettingsKey.excludedPathsText) ?? "/System, /Volumes, .git" {
        didSet { UserDefaults.standard.set(excludedPathsText, forKey: SettingsKey.excludedPathsText) }
    }
    var deletionMode: String = FerroAppModel.normalizeDeletionMode(
        FerroAppModel.loadNonEmptyString(SettingsKey.deletionMode, defaultValue: "trash")
    ) {
        didSet { UserDefaults.standard.set(deletionMode, forKey: SettingsKey.deletionMode) }
    }
    var aiUseLocalCli: Bool = (UserDefaults.standard.object(forKey: SettingsKey.aiUseLocalCli) as? Bool) ?? true {
        didSet { UserDefaults.standard.set(aiUseLocalCli, forKey: SettingsKey.aiUseLocalCli) }
    }

    // Mounted Volumes & Active Scan Scopes
    var mountedVolumes: [MountedVolumeOption] = []
    var largeScanRoot: String = NSHomeDirectory()
    var duplicateScanRoot: String = NSHomeDirectory()

    // Live Data State (Populated asynchronously by LiveSystemEngine)
    var volume: VolumeStats = VolumeStats(name: "Macintosh HD", totalBytes: 1_000_000_000_000, freeBytes: 0)
    var strata: [StrataScanResult] = []
    var strataTargets: [String: [CleanupTargetItem]] = [:]
    var cleanupRuleCatalog: [CleanupRuleDescriptor] = []
    var cleanupRulesByStratum: [String: [CleanupRuleDescriptor]] = [:]
    var isScanningStrata: Bool = false
    var isScanningStrataTargets: Bool = false

    var sunburstRoot: String = NSHomeDirectory()
    var sunburstSlices: [FolderSlice] = []
    var isAnalyzingSunburst: Bool = false
    var sunburstWasStopped: Bool = false
    var stagedSunburstPaths: Set<String> = []

    var isAnalyzingDisk: Bool { isAnalyzingSunburst }

    var largeFiles: [LargeFileItem] = []
    var largeFileMinMB: Int = 100
    var largeFileCategory: String = "all"
    var largeScanWasStopped: Bool = false
    var selectedLargeFileId: String? = nil
    var largeScanProgress: ScanProgressSnapshot = ScanProgressSnapshot(filesChecked: 0, bytesScanned: 0, elapsedSeconds: 0, currentPath: "", isRunning: false)

    var duplicateClusters: [DuplicateCluster] = []
    var isScanningDuplicates: Bool = false
    var duplicateScanWasStopped: Bool = false
    var duplicateScanProgressText: String = ""
    var selectedDuplicateClusterId: String? = nil

    var totalDuplicateWastedBytes: Int64 {
        duplicateClusters.reduce(0) { $0 + $1.wastedBytes }
    }

    var totalDuplicateClusterCount: Int {
        duplicateClusters.count
    }

    // Granular @Observable telemetry fields so 5 Hz CPU/waveform ticks never invalidate the process table
    var cpuPercent: Double = 0
    var coreLoads: [Double] = Array(repeating: 0.1, count: 16)
    var memUsedGB: Double = 0
    var memTotalGB: Double = 36
    var swapUsedMB: Double = 0
    var diskIoMBs: Double = 0
    var processes: [LiveProcessRow] = []
    var processSortMode: String = "cpu"
    var ioHistory: [Double] = Array(repeating: 12.0, count: 60)
    var lastTelemetryTick: Date = Date()
    var telemetryPaused: Bool = false

    var totalProcessCount: Int {
        processes.count
    }

    var installedApps: [InstalledAppRecord] = []
    var isScanningApps: Bool = false
    var appsScanWasStopped: Bool = false
    var appSortMode: String = "largest"

    var launchAgents: [StartupAgentCard] = []
    var isScanningStartup: Bool = false

    var healthScore: Int = 0
    var healthTiles: [HealthDiagnosticTile] = []
    var localSnapshots: [String] = []
    var ssdSmartSummary: String = ""
    var isCheckingHealth: Bool = false

    var devFootprintReport: DevFootprintReport? = nil
    var isScanningDevFootprints: Bool = false
    var isMcpDetectiveAvailable: Bool = FerroAppModel.resolveMcpServerBinaryPath() != nil
    let mcpDetectiveToolCount: Int = 5

    private let memoryStore = MachineMemoryStore()
    var machineMemory: MachineMemorySnapshot = .empty
    var growthHotspots: [MemoryGrowthHotspot] = []
    var learnedContextSummary: String = ""
    private var keepSuppressedPaths: [String] = []

    var history: [OperationRecord] = [] {
        didSet {
            historyDailyTotals = Self.computeDailyTotals(from: history, days: 30)
        }
    }
    var historyDailyTotals: [Int64] = Array(repeating: 0, count: 30)
    var aiMessages: [AiChatMessage] = []
    var isAiThinking: Bool = false
    var selectedAiAgent: String = UserDefaults.standard.string(forKey: SettingsKey.selectedAiAgentId) ?? "claude" {
        didSet { UserDefaults.standard.set(selectedAiAgent, forKey: SettingsKey.selectedAiAgentId) }
    }
    var availableAiProviders: [AcpProbedProvider] = AcpProviderCatalog.defaultProviders().map {
        AcpProbedProvider(descriptor: $0, isAvailable: $0.transport == .localTelemetry, version: $0.transport == .localTelemetry ? "Built-in" : nil)
    }
    var isProbingAiProviders: Bool = false
    var aiSessionState: String = "Ready"
    var aiTransportLabel: String = "Stream"
    var aiPlanEntries: [AcpPlanEntry] = []
    var pendingAiPermissions: [AcpPermissionRequest] = []

    private var activeAcpSession: (any AcpSessionHandle)?
    private var activeAcpSessionProviderId: String?
    private var acpEventConsumerTask: Task<Void, Never>?
    private var acpFlushTask: Task<Void, Never>?
    private var activeAiMessageId: UUID?
    private var pendingTextBuffer: String = ""
    private var pendingThinkingBuffer: String = ""
    private var aiProvidersProbedOnce: Bool = false

    var sortedFilteredApps: [InstalledAppRecord] {
        filteredApps(matching: "")
    }

    var isDryRunMode: Bool {
        Self.normalizeDeletionMode(deletionMode) == "dry_run"
    }

    var resolvedDefaultScanScope: String {
        Self.resolveScanScope(defaultScanScope)
    }

    var quickScanScopes: [ScanScopePreset] {
        Self.buildQuickScanScopes(mountedVolumes: mountedVolumes)
    }

    var effectiveScanConcurrency: Int {
        let base = max(1, min(16, scanConcurrency))
        return scanPriorityBalanced ? min(base, 6) : base
    }

    var excludedPaths: [String] {
        excludedPathsText
            .split(whereSeparator: { $0 == "," || $0 == "\n" })
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    var isAnyScanRunning: Bool {
        isScanningStrata
            || isScanningStrataTargets
            || isAnalyzingSunburst
            || largeScanProgress.isRunning
            || isScanningDuplicates
            || isScanningApps
            || isScanningStartup
            || isCheckingHealth
            || isScanningDevFootprints
    }

    var activeScanSummary: String {
        if largeScanProgress.isRunning { return "Scanning Large Files" }
        if isScanningDuplicates { return "Scanning Duplicates" }
        if isAnalyzingSunburst { return "Analyzing Disk" }
        if isScanningStrata || isScanningStrataTargets { return "Scanning Caches" }
        if isScanningDevFootprints { return "Scanning Dev Footprints" }
        if isScanningApps { return "Indexing Apps" }
        if isCheckingHealth { return "Checking Health" }
        if isScanningStartup { return "Scanning Startup" }
        return ""
    }

    var totalSelectedReclaimBytes: Int64 {
        strata.reduce(0) { $0 + selectedReclaimBytes(forStratum: $1.id) }
    }

    private var coreProc: Process?
    private var stdinPipe: Pipe?
    private var readerTask: Task<Void, Never>?
    private var strataTask: Task<Void, Never>?
    private var strataTargetsTask: Task<Void, Never>?
    private var sunburstTask: Task<Void, Never>?
    private var sunburstFlushTask: Task<Void, Never>?
    private var largeScanTask: Task<Void, Never>?
    private var duplicateScanTask: Task<Void, Never>?
    private var appsTask: Task<Void, Never>?
    private var appsFlushTask: Task<Void, Never>?
    private var startupTask: Task<Void, Never>?
    private var healthTask: Task<Void, Never>?
    private var devFootprintTask: Task<Void, Never>?
    private var historyTask: Task<Void, Never>?
    var lastDryRunTask: Task<Void, Never>?
    var historyPersistenceURLOverride: URL? = nil
    private var telemetryLoopTask: Task<Void, Never>?
    private var processLoopTask: Task<Void, Never>?
    private var toastTask: Task<Void, Never>?
    private var aiPromptTask: Task<Void, Never>?

    private var strataGeneration: Int = 0
    private var sunburstGeneration: Int = 0
    private var pendingSunburstSlices: [FolderSlice] = []
    private var appsGeneration: Int = 0
    private var pendingApps: [String: InstalledAppRecord] = [:]
    private var largeScanGeneration: Int = 0
    private var duplicateGeneration: Int = 0
    private var devFootprintGeneration: Int = 0

    init() {
        let initialScope = Self.resolveScanScope(defaultScanScope)
        largeScanRoot = "/"
        duplicateScanRoot = initialScope
        sunburstRoot = initialScope

        ThemeFonts.registerBundledFonts()
        startFerroCore()
        bootstrapLiveData()
    }

    func navigate(_ screen: String) {
        if screen == "settings" {
            showPreferencesSheet = true
            return
        }
        activeScreen = screen
        activePillar = Self.pillarFor(screen)
        sendCommand(["op": "nav", "screen": screen])
        lazyLoadForScreen(screen)
    }

    // MARK: - Settings Persistence Setters & Formatting

    func setUpdateInterval(_ ms: Int) {
        let clamped = max(100, ms)
        updateIntervalMs = clamped
        showToast("Live telemetry cadence set to \(clamped >= 1000 ? "\(clamped / 1000)s" : "\(clamped) ms")")
    }

    func setIncludeHidden(_ enabled: Bool) {
        includeHiddenInScans = enabled
    }

    func setDefaultScanScope(_ scope: String) {
        let trimmed = scope.trimmingCharacters(in: .whitespacesAndNewlines)
        let stored = trimmed.isEmpty ? NSHomeDirectory() : trimmed
        defaultScanScope = stored

        let resolved = Self.resolveScanScope(stored)
        if sunburstSlices.isEmpty && !isAnalyzingSunburst { sunburstRoot = resolved }
        if largeFiles.isEmpty && !largeScanProgress.isRunning { largeScanRoot = resolved }
        if duplicateClusters.isEmpty && !isScanningDuplicates { duplicateScanRoot = resolved }
        showToast("Default scan scope set to \(resolved == NSHomeDirectory() ? "Home (~)" : resolved)")
    }

    func setDuplicateMinKB(_ kb: Int) {
        duplicateMinKB = max(1, kb)
    }

    func setScanConcurrency(_ value: Int) {
        scanConcurrency = max(1, min(16, value))
    }

    func setScanPriorityBalanced(_ enabled: Bool) {
        scanPriorityBalanced = enabled
    }

    func setUseBinaryUnits(_ enabled: Bool) {
        useBinaryUnits = enabled
    }

    func setExcludedPathsText(_ text: String) {
        let previous = Set(excludedPaths)
        excludedPathsText = text
        let added = excludedPaths.filter { !previous.contains($0) && $0.hasPrefix("/") }
        for path in added {
            let label = URL(fileURLWithPath: path).lastPathComponent
            recordMemoryDecision(path: path, label: label.isEmpty ? path : label, scope: "exclusion", approved: false, isProtected: false)
        }
    }

    func setDeletionMode(_ mode: String) {
        deletionMode = Self.normalizeDeletionMode(mode)
    }

    func setAiUseLocalCli(_ enabled: Bool) {
        aiUseLocalCli = enabled
    }

    func setAiMutations(_ enabled: Bool) {
        if aiMutationsOn != enabled {
            toggle("ai_mutations")
        }
    }

    func setAppSortMode(_ mode: String) {
        switch mode {
        case "largest", "name", "unused90":
            appSortMode = mode
        default:
            appSortMode = "largest"
        }
    }

    func setLargeFileCategory(_ category: String) {
        switch category {
        case "all", "video", "archives", "images", "models", "packages":
            largeFileCategory = category
        default:
            largeFileCategory = "all"
        }
    }

    func setProcessSortMode(_ mode: String) {
        switch mode {
        case "cpu", "mem", "io", "pid", "name":
            processSortMode = mode
        default:
            processSortMode = "cpu"
        }
    }

    @discardableResult
    func stepLargeFileSelection(delta: Int, matching query: String = "") -> String? {
        let ids = filteredLargeFiles(matching: query).map(\.id)
        let next = Self.stepSelectionId(in: ids, currentId: selectedLargeFileId, delta: delta)
        selectedLargeFileId = next
        return next
    }

    @discardableResult
    func stepLargeFileSelection(delta: Int, currentId: String?, matching query: String = "") -> String? {
        let ids = filteredLargeFiles(matching: query).map(\.id)
        let next = Self.stepSelectionId(in: ids, currentId: currentId, delta: delta)
        selectedLargeFileId = next
        return next
    }

    @discardableResult
    func stepDuplicateClusterSelection(delta: Int) -> String? {
        let ids = duplicateClusters.map(\.id)
        let next = Self.stepSelectionId(in: ids, currentId: selectedDuplicateClusterId, delta: delta)
        selectedDuplicateClusterId = next
        return next
    }

    @discardableResult
    func stepDuplicateClusterSelection(delta: Int, currentId: String?) -> String? {
        let ids = duplicateClusters.map(\.id)
        let next = Self.stepSelectionId(in: ids, currentId: currentId, delta: delta)
        selectedDuplicateClusterId = next
        return next
    }

    func keptCopyId(in cluster: DuplicateCluster) -> String? {
        Self.keptCopyId(in: cluster, rule: dupRule)
    }

    func removableCopyPaths(in cluster: DuplicateCluster) -> [String] {
        Self.removableCopyPaths(in: cluster, rule: dupRule)
    }

    func filteredLargeFiles(matching query: String = "") -> [LargeFileItem] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let activeExclusions = Self.effectiveExcludedPaths(excludedPaths, forRoot: largeScanRoot)
        return largeFiles.filter { item in
            if !activeExclusions.isEmpty && Self.isPathExcluded(item.path, excludedEntries: activeExclusions) {
                return false
            }
            if !Self.matchesLargeFileCategory(item, category: largeFileCategory) {
                return false
            }
            if !q.isEmpty {
                return item.name.lowercased().contains(q)
                    || item.path.lowercased().contains(q)
                    || item.kind.lowercased().contains(q)
            }
            return true
        }
    }

    func filteredApps(matching query: String = "") -> [InstalledAppRecord] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var list = q.isEmpty
            ? installedApps
            : installedApps.filter { $0.name.lowercased().contains(q) || $0.bundleId.lowercased().contains(q) }

        switch appSortMode {
        case "name":
            list.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        case "unused90":
            list = list.filter(\.isUnused90Days)
            list.sort { lhs, rhs in
                let lDate = lhs.lastUsed ?? .distantPast
                let rDate = rhs.lastUsed ?? .distantPast
                if lDate != rDate { return lDate < rDate }
                return lhs.totalBytes > rhs.totalBytes
            }
        default:
            list = Self.sortInstalledApps(list)
        }
        return list
    }

    func formatBytes(_ bytes: Int64) -> String {
        if bytes <= 0 { return "0 B" }
        if useBinaryUnits {
            return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .binary)
        }
        return MangoByteFormat.format(bytes)
    }

    func formatMB(_ mb: Double) -> String {
        guard mb.isFinite && mb > 0 else { return "0 B" }
        let clampedBytes = min(mb * 1_048_576.0, Double(Int64.max / 2))
        return formatBytes(Int64(clampedBytes.rounded()))
    }

    func pickFolder(title: String, onSelect: @escaping @MainActor (String) -> Void) {
        let panel = NSOpenPanel()
        panel.title = title
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = includeHiddenInScans
        if panel.runModal() == .OK, let url = panel.url {
            onSelect(url.path)
        }
    }

    func switchTheme(_ id: String) {
        themeId = id
        sendCommand(["op": "theme", "theme_id": id])
    }

    func toggle(_ id: String) {
        switch id {
        case "dev_caches": devCachesOn.toggle()
        case "sys_caches": sysCachesOn.toggle()
        case "logs": logsOn.toggle()
        case "trash": trashOn.toggle()
        case "ai_mutations": aiMutationsOn.toggle()
        case "proc_tree_view": procTreeView.toggle()
        default: break
        }
        sendCommand(["op": "toggle", "id": id])
    }

    func isStrataEnabled(_ id: String) -> Bool {
        switch id {
        case "dev_caches": return devCachesOn
        case "sys_caches": return sysCachesOn
        case "logs": return logsOn
        case "trash": return trashOn
        default: return false
        }
    }

    func shutdown() {
        strataTask?.cancel()
        strataTargetsTask?.cancel()
        sunburstTask?.cancel()
        sunburstFlushTask?.cancel()
        largeScanTask?.cancel()
        duplicateScanTask?.cancel()
        appsTask?.cancel()
        appsFlushTask?.cancel()
        startupTask?.cancel()
        healthTask?.cancel()
        devFootprintTask?.cancel()
        historyTask?.cancel()
        lastDryRunTask?.cancel()
        telemetryLoopTask?.cancel()
        processLoopTask?.cancel()
        toastTask?.cancel()
        aiPromptTask?.cancel()
        acpFlushTask?.cancel()
        acpEventConsumerTask?.cancel()
        if let session = activeAcpSession {
            activeAcpSession = nil
            activeAcpSessionProviderId = nil
            Task.detached { await session.close() }
        }
        sendCommand(["op": "close"])
        try? stdinPipe?.fileHandleForWriting.close()
        readerTask?.cancel()
        if let p = coreProc, p.isRunning { p.terminate() }
        coreProc = nil
    }

    // MARK: - Live Actions

    private func bootstrapLiveData() {
        let store = memoryStore
        Task { [weak self] in
            async let volsTask = LiveSystemEngine.shared.listMountedVolumes()
            async let volTask = LiveSystemEngine.shared.readVolumeStats()
            async let histTask = LiveSystemEngine.shared.loadHistory()
            async let memTask = store.load()
            let (vols, vol, hist, memSnap) = await (volsTask, volTask, histTask, memTask)
            let hotspots = await store.computeGrowthHotspots(minDeltaBytes: 100_000_000)
            let summary = await store.renderDossierSummary()
            guard let self else { return }
            self.mountedVolumes = Self.filterUserFacingVolumes(vols)
            self.volume = vol
            self.history = Self.deduplicateHistory(hist)
            self.applyMemorySnapshot(memSnap, hotspots: hotspots, summary: summary)
            self.aiMessages = [
                AiChatMessage(
                    isUser: false,
                    text: "Ferro Core is connected to \(vol.name) (\(self.formatBytes(vol.freeBytes)) free of \(self.formatBytes(vol.totalBytes))). Ask me to audit caches, find large files, or inspect disk activity.",
                    actionTitle: "Run Deep Scan",
                    actionTargetScreen: "storage_cleanup"
                )
            ]
        }
        runStrataScan()
        startTelemetryLoop()
    }

    private func lazyLoadForScreen(_ screen: String) {
        switch screen {
        case "storage_cleanup":
            if strata.isEmpty && !isScanningStrata { runStrataScan() }
        case "storage_sunburst":
            if sunburstSlices.isEmpty && !isAnalyzingSunburst { analyzeSunburst(at: sunburstRoot) }
        case "files_large":
            if largeFiles.isEmpty && !largeScanProgress.isRunning { startLargeFileScan() }
        case "files_duplicates":
            if duplicateClusters.isEmpty && !isScanningDuplicates { startDuplicateScan() }
        case "system_processes":
            refreshTelemetryOnce()
        case "system_apps":
            if installedApps.isEmpty && !isScanningApps { scanApps() }
        case "system_startup":
            if launchAgents.isEmpty && !isScanningStartup { scanStartup() }
        case "system_health":
            if healthTiles.isEmpty && !isCheckingHealth { runHealthCheck() }
        case "activity_history":
            refreshHistory()
        case "ai_core":
            if !aiProvidersProbedOnce && !isProbingAiProviders {
                probeAiProviders()
            }
            hydrateDetectiveContextIfNeeded()
        default:
            break
        }
    }

    func selectedReclaimBytes(forStratum id: String) -> Int64 {
        guard isStrataEnabled(id) else { return 0 }
        if let targets = strataTargets[id], !targets.isEmpty {
            return targets.filter(\.enabled).reduce(0) { $0 + $1.bytes }
        }
        return strata.first(where: { $0.id == id })?.bytes ?? 0
    }

    func selectedBytes(forStratum id: String) -> Int64 {
        selectedReclaimBytes(forStratum: id)
    }

    var selectedStrataSummary: [SelectedStratumSummary] {
        strata.filter { isStrataEnabled($0.id) }.map { stratum in
            SelectedStratumSummary(
                id: stratum.id,
                title: stratum.title,
                selectedBytes: selectedReclaimBytes(forStratum: stratum.id),
                isEnabled: true
            )
        }
    }

    func ruleSummary(forStratum id: String) -> String {
        guard let rules = cleanupRulesByStratum[id], !rules.isEmpty else { return "" }
        let safeCount = rules.filter { $0.risk == .safe }.count
        let cautionCount = rules.filter { $0.risk == .caution }.count
        let tier: String
        if safeCount == rules.count {
            tier = CleanupRuleRisk.safe.displayLabel
        } else if cautionCount > 0 && safeCount == 0 {
            tier = CleanupRuleRisk.caution.displayLabel
        } else {
            tier = CleanupRuleRisk.recoverable.displayLabel
        }
        return "\(rules.count) rule\(rules.count == 1 ? "" : "s") · \(tier)"
    }

    func matchingRule(forPath path: String) -> CleanupRuleDescriptor? {
        Self.matchCatalogRule(forPath: path, catalog: cleanupRuleCatalog)
    }

    func toggleCleanupTarget(stratumId: String, targetId: String) {
        guard var list = strataTargets[stratumId],
              let idx = list.firstIndex(where: { $0.id == targetId }) else { return }
        list[idx].enabled.toggle()
        let becameEnabled = list[idx].enabled
        strataTargets[stratumId] = list
        if becameEnabled && !isStrataEnabled(stratumId) {
            toggle(stratumId)
        } else if !becameEnabled {
            let target = list[idx]
            recordMemoryDecision(
                path: target.path,
                label: target.label,
                scope: stratumId,
                approved: false,
                isProtected: SafetyGuard.isProtectedPath(target.path)
            )
        }
    }

    func runStrataScan() {
        strataTask?.cancel()
        strataTargetsTask?.cancel()
        strataGeneration &+= 1
        let gen = strataGeneration
        let concurrency = effectiveScanConcurrency
        let previousEnabled: [String: Bool] = Dictionary(
            uniqueKeysWithValues: strataTargets.values.flatMap { $0 }.map { ($0.id, $0.enabled) }
        )

        isScanningStrata = true
        isScanningStrataTargets = true

        strataTask = Task { [weak self] in
            async let volTask = LiveSystemEngine.shared.readVolumeStats()
            async let resultsTask = LiveSystemEngine.shared.scanCleanupStrata(maxConcurrency: concurrency)
            async let rulesTask = LiveSystemEngine.shared.loadCleanupRuleCatalog()
            let (vol, results, rules) = await (volTask, resultsTask, rulesTask)
            guard let self, !Task.isCancelled, self.strataGeneration == gen else { return }
            self.volume = vol
            self.strata = results
            if !rules.isEmpty {
                self.cleanupRuleCatalog = rules
                self.cleanupRulesByStratum = Dictionary(grouping: rules, by: \.stratumId)
            }
            self.isScanningStrata = false
            self.refreshStrataTargets(
                for: results,
                previousEnabled: previousEnabled,
                ruleCatalog: rules,
                maxConcurrency: concurrency,
                generation: gen
            )
        }
    }

    private func refreshStrataTargets(
        for strataList: [StrataScanResult],
        previousEnabled: [String: Bool],
        ruleCatalog: [CleanupRuleDescriptor],
        maxConcurrency: Int,
        generation: Int
    ) {
        strataTargetsTask?.cancel()
        isScanningStrataTargets = true
        let validStrataIds = Set(strataList.map(\.id))
        strataTargets = strataTargets.filter { validStrataIds.contains($0.key) }

        let onStratumTargets: @Sendable (String, [CleanupTargetItem]) -> Void = { [weak self] stratumId, items in
            guard let model = self else { return }
            Task { @MainActor in
                guard model.strataGeneration == generation else { return }
                model.strataTargets[stratumId] = items
            }
        }

        strataTargetsTask = Task.detached(priority: .utility) { [weak self] in
            let allTargets = await Self.discoverCleanupTargets(
                for: strataList,
                previousEnabled: previousEnabled,
                ruleCatalog: ruleCatalog,
                maxConcurrency: maxConcurrency,
                onStratumReady: onStratumTargets
            )
            guard let model = self, !Task.isCancelled else { return }
            await MainActor.run {
                guard model.strataGeneration == generation else { return }
                model.strataTargets = allTargets
                model.isScanningStrataTargets = false
                let observations = allTargets.values.flatMap { $0 }.prefix(40).map { (path: $0.path, label: $0.label, bytes: $0.bytes) }
                model.recordMemoryObservations(Array(observations), discoveredRoots: [])
            }
        }
    }

    func reclaimSelectedStrata() {
        let enabledStrata = strata.filter { isStrataEnabled($0.id) }
        var targetPaths: [String] = []
        var enabledTargetCount = 0

        for stratum in enabledStrata {
            if let targets = strataTargets[stratum.id] {
                let checked = targets.filter(\.enabled)
                enabledTargetCount += checked.count
                targetPaths.append(contentsOf: checked.map(\.path))
            } else {
                enabledTargetCount += stratum.paths.count
                targetPaths.append(contentsOf: stratum.paths)
            }
        }

        var seen = Set<String>()
        let uniquePaths = targetPaths.filter { path in
            let std = URL(fileURLWithPath: path).standardizedFileURL.path
            guard !std.hasSuffix("/Downloads"),
                  !std.hasSuffix("/.Trash"),
                  std != "/var/db",
                  !std.hasPrefix("/var/db/"),
                  !SafetyGuard.isProtectedPath(std) else { return false }
            return seen.insert(std).inserted
        }

        guard !uniquePaths.isEmpty else {
            showToast("Enable at least one cleanup target to reclaim.")
            return
        }

        let scopeName = volume.name
        let title = "Deep Cleanup · \(enabledTargetCount) target\(enabledTargetCount == 1 ? "" : "s")"
        if isDryRunMode {
            recordDryRunReceipt(
                paths: uniquePaths,
                title: title,
                scope: scopeName,
                knownBytes: totalSelectedReclaimBytes
            )
            return
        }
        Task { [weak self] in
            let rec = await LiveSystemEngine.shared.movePathsToTrash(uniquePaths, title: title, scope: scopeName)
            async let histTask = LiveSystemEngine.shared.loadHistory()
            async let volTask = LiveSystemEngine.shared.readVolumeStats()
            let (hist, vol) = await (histTask, volTask)
            guard let self else { return }
            self.history = Self.deduplicateHistory(hist)
            self.volume = vol
            self.showToast("Moved \(rec.itemCount) locations to Trash (\(self.formatBytes(rec.reclaimedBytes)) reclaimed)")
            self.runStrataScan()
        }
    }

    func analyzeSunburst(at path: String) {
        sunburstTask?.cancel()
        sunburstFlushTask?.cancel()
        sunburstFlushTask = nil
        pendingSunburstSlices.removeAll(keepingCapacity: true)

        sunburstGeneration &+= 1
        let gen = sunburstGeneration
        let resolvedPath = Self.resolveScanScope(path)
        let concurrency = effectiveScanConcurrency
        let activeExclusions = Self.effectiveExcludedPaths(excludedPaths, forRoot: resolvedPath)

        sunburstRoot = resolvedPath
        sunburstSlices = []
        sunburstWasStopped = false
        isAnalyzingSunburst = true

        let onSlice: @Sendable (FolderSlice) -> Void = { [weak self] slice in
            if !activeExclusions.isEmpty && Self.isPathExcluded(slice.path, excludedEntries: activeExclusions) {
                return
            }
            guard let model = self else { return }
            Task { @MainActor in
                guard model.sunburstGeneration == gen else { return }
                model.enqueueSunburstSlice(slice, generation: gen)
            }
        }

        sunburstTask = Task { [weak self] in
            let rawSlices = await LiveSystemEngine.shared.analyzeDirectoryStreaming(
                atPath: resolvedPath,
                maxConcurrency: concurrency,
                excludedPatterns: activeExclusions,
                onSlice: onSlice
            )
            let filteredSlices = activeExclusions.isEmpty
                ? rawSlices
                : rawSlices.filter { !Self.isPathExcluded($0.path, excludedEntries: activeExclusions) }
            guard let self, !Task.isCancelled, self.sunburstGeneration == gen else { return }
            self.sunburstGeneration &+= 1
            self.sunburstFlushTask?.cancel()
            self.sunburstFlushTask = nil
            self.pendingSunburstSlices.removeAll()
            self.sunburstSlices = Self.sortFolderSlices(filteredSlices)
            self.sunburstWasStopped = false
            self.isAnalyzingSunburst = false
            let observations = self.sunburstSlices.prefix(20).map { (path: $0.path, label: $0.name, bytes: $0.bytes) }
            self.recordMemoryObservations(Array(observations), discoveredRoots: [])
        }
    }

    func stopSunburstAnalysis() {
        guard isAnalyzingSunburst || sunburstTask != nil else { return }
        let currentGen = sunburstGeneration
        sunburstTask?.cancel()
        sunburstTask = nil
        sunburstFlushTask?.cancel()
        sunburstFlushTask = nil
        flushPendingSunburstSlices(generation: currentGen)
        pendingSunburstSlices.removeAll()
        sunburstGeneration &+= 1
        sunburstWasStopped = true
        isAnalyzingSunburst = false
    }

    private func enqueueSunburstSlice(_ slice: FolderSlice, generation: Int) {
        pendingSunburstSlices.append(slice)
        if sunburstSlices.isEmpty {
            flushPendingSunburstSlices(generation: generation)
        } else if sunburstFlushTask == nil {
            sunburstFlushTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(60))
                guard let self else { return }
                self.sunburstFlushTask = nil
                self.flushPendingSunburstSlices(generation: generation)
            }
        }
    }

    private func flushPendingSunburstSlices(generation: Int) {
        guard sunburstGeneration == generation, !pendingSunburstSlices.isEmpty else { return }
        var byId = Dictionary(uniqueKeysWithValues: sunburstSlices.map { ($0.id, $0) })
        for slice in pendingSunburstSlices {
            byId[slice.id] = slice
        }
        pendingSunburstSlices.removeAll(keepingCapacity: true)
        sunburstSlices = Self.sortFolderSlices(Array(byId.values))
    }

    func trashStagedSunburst() {
        let paths = Array(stagedSunburstPaths)
        guard !paths.isEmpty else { return }
        let root = sunburstRoot
        let title = "Disk Sunburst · \(paths.count) staged item\(paths.count == 1 ? "" : "s")"
        if isDryRunMode {
            let stagedSet = stagedSunburstPaths
            let known = sunburstSlices
                .filter { stagedSet.contains($0.path) }
                .reduce(0 as Int64) { $0 + $1.bytes }
            recordDryRunReceipt(paths: paths, title: title, scope: root, knownBytes: known > 0 ? known : nil)
            return
        }
        Task { [weak self] in
            let rec = await LiveSystemEngine.shared.movePathsToTrash(paths, title: title, scope: root)
            async let histTask = LiveSystemEngine.shared.loadHistory()
            async let volTask = LiveSystemEngine.shared.readVolumeStats()
            let (hist, vol) = await (histTask, volTask)
            guard let self else { return }
            self.stagedSunburstPaths.removeAll()
            self.history = Self.deduplicateHistory(hist)
            self.volume = vol
            self.showToast("Trashed \(rec.itemCount) staged items (\(self.formatBytes(rec.reclaimedBytes)))")
            self.analyzeSunburst(at: self.sunburstRoot)
        }
    }

    func startLargeFileScan(root: String? = nil) {
        largeScanTask?.cancel()
        largeScanGeneration &+= 1
        let gen = largeScanGeneration

        let targetRoot = Self.resolveScanScope(root ?? largeScanRoot)
        largeScanRoot = targetRoot
        let minBytes: Int64 = (largeFileMinMB == 1024) ? 1_000_000_000 : MangoByteFormat.decimalMegabytes(largeFileMinMB)
        let incHidden = includeHiddenInScans
        let activeExclusions = Self.effectiveExcludedPaths(excludedPaths, forRoot: targetRoot)
        let latestProgressLock = OSAllocatedUnfairLock<ScanProgressSnapshot?>(initialState: nil)

        largeFiles = []
        selectedLargeFileId = nil
        largeScanWasStopped = false
        largeScanProgress = ScanProgressSnapshot(
            filesChecked: 0,
            bytesScanned: 0,
            elapsedSeconds: 0,
            currentPath: targetRoot,
            isRunning: true,
            matchingCount: 0,
            matchingBytes: 0
        )

        let onProgress: @Sendable (ScanProgressSnapshot, [LargeFileItem]) -> Void = { [weak self] snap, top in
            let filteredTop = activeExclusions.isEmpty
                ? top
                : top.filter { !Self.isPathExcluded($0.path, excludedEntries: activeExclusions) }
            let reconciled = Self.reconcileLargeScanProgress(snap, items: filteredTop, isRunning: snap.isRunning)
            latestProgressLock.withLock { current in
                if let existing = current,
                   existing.isRunning == reconciled.isRunning,
                   existing.filesChecked > reconciled.filesChecked {
                    return
                }
                current = reconciled
            }
            guard let model = self else { return }
            Task { @MainActor in
                guard model.largeScanGeneration == gen else { return }
                if reconciled.isRunning && reconciled.filesChecked < model.largeScanProgress.filesChecked {
                    return
                }
                model.largeScanProgress = reconciled
                model.largeFiles = filteredTop
            }
        }

        largeScanTask = Task { [weak self] in
            let rawItems = await LiveSystemEngine.shared.scanLargeFiles(
                rootPath: targetRoot,
                minBytes: minBytes,
                includeHidden: incHidden,
                excludedPatterns: activeExclusions,
                onProgress: onProgress
            )
            let finalItems = activeExclusions.isEmpty
                ? rawItems
                : rawItems.filter { !Self.isPathExcluded($0.path, excludedEntries: activeExclusions) }
            let capturedSnap = latestProgressLock.withLock { $0 }
            guard let self, !Task.isCancelled, self.largeScanGeneration == gen else { return }
            // Advance generation as we commit final state so trailing queued onProgress tasks cannot overwrite it.
            self.largeScanGeneration &+= 1
            self.largeScanTask = nil
            self.largeScanWasStopped = false
            self.largeFiles = finalItems
            let baseSnap = capturedSnap ?? self.largeScanProgress
            self.largeScanProgress = Self.reconcileLargeScanProgress(
                baseSnap,
                items: finalItems,
                currentPath: "",
                isRunning: false
            )
        }
    }

    func stopLargeFileScan() {
        guard largeScanProgress.isRunning || largeScanTask != nil else { return }
        largeScanTask?.cancel()
        largeScanTask = nil
        largeScanGeneration &+= 1
        largeScanWasStopped = true
        largeScanProgress = Self.reconcileLargeScanProgress(
            largeScanProgress,
            items: largeFiles,
            currentPath: "",
            isRunning: false
        )
    }

    func trashSinglePath(_ path: String, title: String) {
        let parentScope = URL(fileURLWithPath: path).deletingLastPathComponent().path
        if isDryRunMode {
            let known = largeFiles.first(where: { $0.path == path })?.bytes
            recordDryRunReceipt(paths: [path], title: title, scope: parentScope, knownBytes: known)
            return
        }
        Task { [weak self] in
            let rec = await LiveSystemEngine.shared.movePathsToTrash([path], title: title, scope: parentScope)
            async let histTask = LiveSystemEngine.shared.loadHistory()
            async let volTask = LiveSystemEngine.shared.readVolumeStats()
            let (hist, vol) = await (histTask, volTask)
            guard let self else { return }
            self.history = Self.deduplicateHistory(hist)
            self.volume = vol
            let removedBytes = self.largeFiles.first(where: { $0.path == path })?.bytes ?? 0
            let hadItem = self.largeFiles.contains { $0.path == path }
            self.largeFiles.removeAll { $0.path == path }
            if hadItem {
                let remainingBytes = self.largeFiles.reduce(0 as Int64) { $0 + $1.bytes }
                let nextCount = self.largeFiles.isEmpty ? 0 : max(Int64(self.largeFiles.count), self.largeScanProgress.matchingCount - 1)
                let nextBytes = self.largeFiles.isEmpty ? 0 : max(remainingBytes, self.largeScanProgress.matchingBytes - removedBytes)
                self.largeScanProgress = ScanProgressSnapshot(
                    filesChecked: self.largeScanProgress.filesChecked,
                    bytesScanned: self.largeScanProgress.bytesScanned,
                    elapsedSeconds: self.largeScanProgress.elapsedSeconds,
                    currentPath: self.largeScanProgress.isRunning ? self.largeScanProgress.currentPath : "",
                    isRunning: self.largeScanProgress.isRunning,
                    matchingCount: nextCount,
                    matchingBytes: nextBytes
                )
            }
            self.showToast("Moved to Trash (\(self.formatBytes(rec.reclaimedBytes)))")
        }
    }

    func startDuplicateScan(root: String? = nil) {
        duplicateScanTask?.cancel()
        duplicateGeneration &+= 1
        let gen = duplicateGeneration

        let targetRoot = Self.resolveScanScope(root ?? duplicateScanRoot)
        duplicateScanRoot = targetRoot
        let minBytes = Int64(max(1, duplicateMinKB)) * 1024
        let incHidden = includeHiddenInScans

        duplicateScanWasStopped = false
        isScanningDuplicates = true
        duplicateScanProgressText = "Indexing files…"

        let onProgress: @Sendable (Int, String) -> Void = { [weak self] count, detail in
            guard let model = self else { return }
            Task { @MainActor in
                guard model.duplicateGeneration == gen else { return }
                model.duplicateScanProgressText = Self.formatDuplicateProgress(count: count, detail: detail)
            }
        }

        duplicateScanTask = Task { [weak self] in
            let clusters = await LiveSystemEngine.shared.scanDuplicatesStreaming(
                rootPath: targetRoot,
                minBytes: minBytes,
                includeHidden: incHidden,
                onProgress: onProgress
            )
            guard let self, !Task.isCancelled, self.duplicateGeneration == gen else { return }
            // Advance generation as final state commits so trailing queued progress callbacks cannot mutate state.
            self.duplicateGeneration &+= 1
            self.duplicateScanTask = nil
            self.duplicateScanWasStopped = false
            let sortedClusters = Self.sortDuplicateClusters(clusters)
            self.duplicateClusters = sortedClusters
            if let currentId = self.selectedDuplicateClusterId,
               !sortedClusters.contains(where: { $0.id == currentId }) {
                self.selectedDuplicateClusterId = sortedClusters.first?.id
            } else if self.selectedDuplicateClusterId == nil {
                self.selectedDuplicateClusterId = sortedClusters.first?.id
            }
            self.isScanningDuplicates = false
            if sortedClusters.isEmpty {
                self.duplicateScanProgressText = "No duplicates found ≥ \(self.formatBytes(minBytes))"
            } else {
                let totalWasted = sortedClusters.reduce(0 as Int64) { $0 + $1.wastedBytes }
                self.duplicateScanProgressText = "\(sortedClusters.count) clusters · \(self.formatBytes(totalWasted)) reclaimable"
            }
        }
    }

    func cancelDuplicateScan() {
        guard isScanningDuplicates || duplicateScanTask != nil else { return }
        duplicateScanTask?.cancel()
        duplicateScanTask = nil
        duplicateGeneration &+= 1
        duplicateScanWasStopped = true
        isScanningDuplicates = false
        duplicateScanProgressText = "Scan stopped"
    }

    func stopDuplicateScan() {
        cancelDuplicateScan()
    }

    func trashDuplicateCopies(_ paths: [String], clusterName: String) {
        guard !paths.isEmpty else { return }
        let scope = duplicateScanRoot
        let title = "Duplicate Cleanup · \(clusterName)"
        if isDryRunMode {
            let pathSet = Set(paths)
            let known = duplicateClusters
                .flatMap(\.copies)
                .filter { pathSet.contains($0.path) }
                .reduce(0 as Int64) { $0 + $1.bytes }
            recordDryRunReceipt(paths: paths, title: title, scope: scope, knownBytes: known > 0 ? known : nil)
            return
        }
        Task { [weak self] in
            let rec = await LiveSystemEngine.shared.movePathsToTrash(paths, title: title, scope: scope)
            async let histTask = LiveSystemEngine.shared.loadHistory()
            async let volTask = LiveSystemEngine.shared.readVolumeStats()
            let (hist, vol) = await (histTask, volTask)
            guard let self else { return }
            self.history = Self.deduplicateHistory(hist)
            self.volume = vol
            self.showToast("Trashed \(rec.itemCount) duplicate copies (\(self.formatBytes(rec.reclaimedBytes)))")
            self.startDuplicateScan()
        }
    }

    func scanApps() {
        appsTask?.cancel()
        appsFlushTask?.cancel()
        appsFlushTask = nil
        pendingApps.removeAll(keepingCapacity: true)

        appsGeneration &+= 1
        let gen = appsGeneration
        appsScanWasStopped = false
        isScanningApps = true

        let onApp: @Sendable (InstalledAppRecord) -> Void = { [weak self] app in
            guard let model = self else { return }
            Task { @MainActor in
                guard model.appsGeneration == gen else { return }
                model.enqueueAppRecord(app, generation: gen)
            }
        }

        appsTask = Task { [weak self] in
            let finalApps = await LiveSystemEngine.shared.scanInstalledAppsStreaming(onApp: onApp)
            guard let self, !Task.isCancelled, self.appsGeneration == gen else { return }
            self.appsGeneration &+= 1
            self.appsTask = nil
            self.appsFlushTask?.cancel()
            self.appsFlushTask = nil
            self.pendingApps.removeAll()
            self.installedApps = Self.sortInstalledApps(finalApps)
            self.appsScanWasStopped = false
            self.isScanningApps = false
        }
    }

    func stopAppIndexing() {
        guard isScanningApps || appsTask != nil else { return }
        let currentGen = appsGeneration
        appsTask?.cancel()
        appsTask = nil
        appsFlushTask?.cancel()
        appsFlushTask = nil
        flushPendingApps(generation: currentGen)
        pendingApps.removeAll()
        appsGeneration &+= 1
        appsScanWasStopped = true
        isScanningApps = false
    }

    private func enqueueAppRecord(_ app: InstalledAppRecord, generation: Int) {
        if let existing = pendingApps[app.id], app.totalBytes == 0, existing.totalBytes > 0 {
            // Preserve non-zero calculated size if a skeleton update arrives out of order.
        } else {
            pendingApps[app.id] = app
        }

        if appsFlushTask == nil {
            let delayMs = installedApps.isEmpty ? 12 : 60
            appsFlushTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(delayMs))
                guard let self else { return }
                self.appsFlushTask = nil
                self.flushPendingApps(generation: generation)
            }
        }
    }

    private func flushPendingApps(generation: Int) {
        guard appsGeneration == generation, !pendingApps.isEmpty else { return }
        var byId = Dictionary(uniqueKeysWithValues: installedApps.map { ($0.id, $0) })
        for (id, app) in pendingApps {
            if let existing = byId[id], app.totalBytes == 0, existing.totalBytes > 0 {
                continue
            }
            byId[id] = app
        }
        pendingApps.removeAll(keepingCapacity: true)
        installedApps = Self.sortInstalledApps(Array(byId.values))
    }

    func uninstallApp(_ app: InstalledAppRecord, selectedPaths: [String]) {
        guard !selectedPaths.isEmpty else { return }
        let title = "App Uninstaller · \(app.name)"
        if isDryRunMode {
            let pathSet = Set(selectedPaths)
            let known = app.footprints
                .filter { pathSet.contains($0.path) }
                .reduce(0 as Int64) { $0 + $1.bytes }
            recordDryRunReceipt(paths: selectedPaths, title: title, scope: "/Applications", knownBytes: known > 0 ? known : nil)
            return
        }
        Task { [weak self] in
            let rec = await LiveSystemEngine.shared.movePathsToTrash(selectedPaths, title: title, scope: "/Applications")
            async let histTask = LiveSystemEngine.shared.loadHistory()
            async let volTask = LiveSystemEngine.shared.readVolumeStats()
            let (hist, vol) = await (histTask, volTask)
            guard let self else { return }
            self.installedApps.removeAll { $0.id == app.id }
            self.history = Self.deduplicateHistory(hist)
            self.volume = vol
            self.showToast("Uninstalled \(app.name) (\(self.formatBytes(rec.reclaimedBytes)))")
            self.scanApps()
        }
    }

    func scanStartup() {
        startupTask?.cancel()
        isScanningStartup = true
        startupTask = Task { [weak self] in
            let rawItems = await LiveSystemEngine.shared.scanStartupItems()
            let enriched = await Task.detached(priority: .utility) {
                Self.enrichStartupItems(rawItems)
            }.value
            guard let self, !Task.isCancelled else { return }
            self.launchAgents = enriched
            self.isScanningStartup = false
        }
    }

    func revealStartupItem(_ item: StartupAgentCard) {
        let fm = FileManager.default
        if fm.fileExists(atPath: item.id) {
            NSWorkspace.shared.selectFile(item.id, inFileViewerRootedAtPath: "")
        } else if !item.program.isEmpty && fm.fileExists(atPath: item.program) {
            NSWorkspace.shared.selectFile(item.program, inFileViewerRootedAtPath: "")
        } else {
            showToast("Startup item configuration file is no longer on disk")
        }
    }

    func runHealthCheck() {
        healthTask?.cancel()
        isCheckingHealth = true
        healthTask = Task { [weak self] in
            async let diagTask = LiveSystemEngine.shared.runHealthDiagnostics()
            async let snapsTask = LiveSystemEngine.shared.listLocalSnapshots()
            async let ssdTask = LiveSystemEngine.shared.readSsdSmartSummary()
            let ((score, tiles), snaps, ssd) = await (diagTask, snapsTask, ssdTask)
            guard let self, !Task.isCancelled else { return }
            self.healthScore = score
            self.healthTiles = tiles
            self.localSnapshots = snaps
            self.ssdSmartSummary = ssd
            self.isCheckingHealth = false
        }
    }

    func flushDnsAndRecheck() {
        Task { [weak self] in
            let ok = await LiveSystemEngine.shared.flushDnsCache()
            guard let self else { return }
            self.showToast(ok ? "Flushed macOS DNS resolver cache" : "DNS flush completed with warnings")
            self.runHealthCheck()
        }
    }

    func inspectLocalSnapshots() {
        Task { [weak self] in
            let snapshots = await LiveSystemEngine.shared.listLocalSnapshots()
            guard let self else { return }
            self.localSnapshots = snapshots
            if snapshots.isEmpty {
                self.showToast("No local Time Machine APFS snapshots on /")
            } else if let latest = snapshots.last {
                let shortName = latest.replacingOccurrences(of: "com.apple.TimeMachine.", with: "")
                self.showToast("\(snapshots.count) local APFS snapshot\(snapshots.count == 1 ? "" : "s") · latest \(shortName)")
            }
        }
    }

    func applyHealthAction(for tile: HealthDiagnosticTile) {
        switch tile.id {
        case "dns":
            flushDnsAndRecheck()
        case "snapshots":
            inspectLocalSnapshots()
        case "fda":
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
                NSWorkspace.shared.open(url)
            }
        default:
            runHealthCheck()
        }
    }

    func refreshHistory() {
        historyTask?.cancel()
        historyTask = Task { [weak self] in
            let records = await LiveSystemEngine.shared.loadHistory()
            guard let self, !Task.isCancelled else { return }
            self.history = Self.deduplicateHistory(records)
        }
    }

    @discardableResult
    func recordDryRunReceipt(
        paths: [String],
        title: String,
        scope: String,
        knownBytes: Int64? = nil
    ) -> Task<Void, Never> {
        let customHistoryURL = historyPersistenceURLOverride
        let task = Task { [weak self] in
            let fm = FileManager.default
            var seen = Set<String>()
            let eligible = paths.compactMap { raw -> String? in
                let std = URL(fileURLWithPath: raw).standardizedFileURL.path
                guard !std.hasSuffix("/Downloads"),
                      !std.hasSuffix("/.Trash"),
                      std != "/var/db",
                      !std.hasPrefix("/var/db/"),
                      !SafetyGuard.isProtectedPath(std),
                      fm.fileExists(atPath: std) else { return nil }
                guard seen.insert(std).inserted else { return nil }
                return std
            }

            let simulatedBytes: Int64
            if let known = knownBytes, known > 0, !eligible.isEmpty {
                simulatedBytes = known
            } else {
                var measured: Int64 = 0
                for path in eligible {
                    let (bytes, _) = await LiveSystemEngine.shared.measureDirectoryAllocated(atPath: path)
                    measured += bytes
                }
                simulatedBytes = measured
            }

            let vol = await LiveSystemEngine.shared.readVolumeStats()
            let rec = OperationRecord(
                id: Self.makeUniqueReceiptId(prefix: "dry"),
                timestamp: Date(),
                title: title,
                scope: scope,
                reclaimedBytes: simulatedBytes,
                itemCount: eligible.count,
                freeBeforeBytes: vol.freeBytes,
                freeAfterBytes: vol.freeBytes,
                status: "Dry Run"
            )
            let updatedHistory = await Task.detached(priority: .utility) {
                Self.appendPersistedHistoryRecord(rec, to: customHistoryURL)
            }.value
            guard let self else { return }
            self.volume = vol
            self.history = updatedHistory
            self.showToast("Dry Run · \(rec.itemCount) item\(rec.itemCount == 1 ? "" : "s") (\(self.formatBytes(rec.reclaimedBytes))) — no files moved")
        }
        lastDryRunTask = task
        return task
    }

    func exportHistoryToFile() {
        guard !history.isEmpty else {
            showToast("No receipts to export yet")
            return
        }
        let panel = NSSavePanel()
        panel.title = "Export Audit History"
        panel.nameFieldStringValue = "history.json"
        panel.allowedContentTypes = [.json]
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        guard panel.runModal() == .OK, let url = panel.url else { return }

        let records = history
        do {
            let data = try Self.encodeHistoryLedgerJSON(records)
            try data.write(to: url, options: .atomic)
            showToast("Exported \(records.count) audit records to \(url.lastPathComponent)")
        } catch {
            showToast("Failed to export history: \(error.localizedDescription)")
        }
    }

    func terminateProcess(_ p: LiveProcessRow) {
        guard !p.isProtected else { return }
        let pid = p.id
        Task { [weak self] in
            let ok = await LiveSystemEngine.shared.terminateProcess(pid: pid)
            guard let self else { return }
            self.showToast(ok ? "Sent SIGTERM to \(p.name) (PID \(p.id))" : "Permission denied terminating \(p.name)")
            let procs = await LiveSystemEngine.shared.sampleProcessList()
            self.applyProcessSample(procs)
        }
    }

    // MARK: - Native Swift ACP & Streaming AI Studio

    func probeAiProviders() {
        guard !isProbingAiProviders else { return }
        isProbingAiProviders = true
        aiProvidersProbedOnce = true
        Task { [weak self] in
            let probed = await AcpProviderCatalog.probeProviders()
            guard let self else { return }
            self.availableAiProviders = probed
            self.isProbingAiProviders = false

            // Keep user selection if available; otherwise choose the best available provider.
            if let current = probed.first(where: { $0.id == self.selectedAiAgent && $0.isAvailable }) {
                self.aiTransportLabel = current.descriptor.transport.displayBadge
            } else if let best = probed.first(where: \.isAvailable) {
                self.selectedAiAgent = best.id
                self.aiTransportLabel = best.descriptor.transport.displayBadge
            }
        }
    }

    func switchAiProvider(_ id: String) {
        let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != selectedAiAgent else { return }
        selectedAiAgent = trimmed
        if let match = availableAiProviders.first(where: { $0.id == trimmed }) {
            aiTransportLabel = match.descriptor.transport.displayBadge
        }
        resetAiSession(clearMessages: false)
    }

    func resetAiSession(clearMessages: Bool = true) {
        aiPromptTask?.cancel()
        aiPromptTask = nil
        acpFlushTask?.cancel()
        acpFlushTask = nil
        acpEventConsumerTask?.cancel()
        acpEventConsumerTask = nil
        pendingTextBuffer = ""
        pendingThinkingBuffer = ""
        activeAiMessageId = nil
        isAiThinking = false
        aiPlanEntries = []
        pendingAiPermissions = []
        aiSessionState = "Ready"

        if let session = activeAcpSession {
            activeAcpSession = nil
            activeAcpSessionProviderId = nil
            Task.detached { await session.close() }
        }

        if clearMessages {
            aiMessages = [
                AiChatMessage(
                    isUser: false,
                    text: "New session started on \(volume.name) (\(formatBytes(volume.freeBytes)) free of \(formatBytes(volume.totalBytes))). Ask me to audit caches, find large files, or inspect disk activity.",
                    actionTitle: "Run Deep Scan",
                    actionTargetScreen: "storage_cleanup",
                    providerLabel: "Ferro Core"
                ),
            ]
        }
    }

    func resolveAiPermission(requestId: UInt64, resolution: AcpPermissionResolution) {
        pendingAiPermissions.removeAll { $0.requestId == requestId }
        guard let session = activeAcpSession else { return }
        Task { await session.resolvePermission(requestId: requestId, resolution: resolution) }
    }

    func approveAiProposal(_ proposalId: String, messageId: UUID) {
        guard let msgIdx = aiMessages.firstIndex(where: { $0.id == messageId }),
              let propIdx = aiMessages[msgIdx].proposals.firstIndex(where: { $0.id == proposalId }) else {
            return
        }
        let proposal = aiMessages[msgIdx].proposals[propIdx]
        guard proposal.status == .pending else { return }

        // Re-verify every path against SafetyGuard right before execution.
        let safePaths = proposal.targetPaths.filter { !SafetyGuard.isProtectedPath($0) }
        guard !safePaths.isEmpty else {
            aiMessages[msgIdx].proposals[propIdx].status = .blocked
            showToast("Blocked by SafetyGuard — no removable paths left")
            return
        }

        if isDryRunMode {
            recordDryRunReceipt(
                paths: safePaths,
                title: "AI Proposal · \(proposal.title)",
                scope: proposal.scope,
                knownBytes: proposal.estimatedBytes
            )
            aiMessages[msgIdx].proposals[propIdx].status = .dryRunComplete
            for path in safePaths {
                recordMemoryDecision(path: path, label: proposal.title, scope: proposal.scope, approved: true, isProtected: false)
            }
            return
        }

        let targetTitle = proposal.title
        let targetScope = proposal.scope
        Task { [weak self] in
            let receipt = await LiveSystemEngine.shared.movePathsToTrash(
                safePaths,
                title: "AI Proposal · \(targetTitle)",
                scope: targetScope
            )
            guard let self else { return }
            if let mIdx = self.aiMessages.firstIndex(where: { $0.id == messageId }),
               let pIdx = self.aiMessages[mIdx].proposals.firstIndex(where: { $0.id == proposalId }) {
                self.aiMessages[mIdx].proposals[pIdx].status = .executed
            }
            for path in safePaths {
                self.recordMemoryDecision(path: path, label: targetTitle, scope: targetScope, approved: true, isProtected: false)
            }
            self.history = Self.deduplicateHistory([receipt] + self.history)
            self.volume = await LiveSystemEngine.shared.readVolumeStats()
            self.showToast("Moved \(receipt.itemCount) item(s) to Trash (\(self.formatBytes(receipt.reclaimedBytes)))")
        }
    }

    func declineAiProposal(_ proposalId: String, messageId: UUID) {
        guard let msgIdx = aiMessages.firstIndex(where: { $0.id == messageId }),
              let propIdx = aiMessages[msgIdx].proposals.firstIndex(where: { $0.id == proposalId }) else {
            return
        }
        let proposal = aiMessages[msgIdx].proposals[propIdx]
        aiMessages[msgIdx].proposals[propIdx].status = .declined
        for path in proposal.targetPaths {
            recordMemoryDecision(path: path, label: proposal.title, scope: proposal.scope, approved: false, isProtected: SafetyGuard.isProtectedPath(path))
        }
    }

    func submitAiPrompt(_ prompt: String, agent: String? = nil) {
        let q = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        if let agent, !agent.isEmpty, agent != selectedAiAgent {
            switchAiProvider(agent)
        }

        aiMessages.append(AiChatMessage(isUser: true, text: q))

        let fallback = buildLocalTelemetryReply(for: q)
        let probedMatch = availableAiProviders.first(where: { $0.id == selectedAiAgent && $0.isAvailable })
            ?? availableAiProviders.first(where: \.isAvailable)

        guard aiUseLocalCli,
              let chosen = probedMatch,
              chosen.descriptor.transport != .localTelemetry else {
            aiTransportLabel = "Local"
            aiSessionState = aiUseLocalCli ? "Offline Fallback" : "Local"
            var reply = fallback
            if aiMutationsOn {
                reply.proposals = synthesizeLocalProposals(for: q)
            }
            aiMessages.append(reply)
            return
        }

        aiPromptTask?.cancel()
        aiPlanEntries = []
        pendingAiPermissions = []
        pendingTextBuffer = ""
        pendingThinkingBuffer = ""
        isAiThinking = true
        aiTransportLabel = chosen.descriptor.transport.displayBadge
        aiSessionState = "Connecting…"

        let placeholder = AiChatMessage(
            isUser: false,
            text: "",
            actionTitle: fallback.actionTitle,
            actionTargetScreen: fallback.actionTargetScreen,
            isStreaming: true,
            providerLabel: chosen.descriptor.displayName
        )
        aiMessages.append(placeholder)
        let msgId = placeholder.id
        activeAiMessageId = msgId

        let dossier = buildSystemDossier()
        let allowProposals = aiMutationsOn
        let candidateSummary = buildProposalCandidateSummary()
        let systemPrompt = dossier.renderDetectivePrompt(
            allowProposals: allowProposals,
            candidateSummary: candidateSummary
        )

        aiPromptTask = Task { [weak self] in
            guard let self else { return }
            do {
                let session = try await self.ensureActiveAcpSession(for: chosen)
                guard !Task.isCancelled else { return }
                self.aiSessionState = "Streaming…"
                await session.sendPrompt(q, systemContext: systemPrompt, allowProposals: allowProposals)
            } catch {
                guard !Task.isCancelled else { return }
                self.flushPendingAiDeltas()
                self.isAiThinking = false
                self.aiSessionState = "Offline Fallback"
                if let idx = self.aiMessages.firstIndex(where: { $0.id == msgId }) {
                    self.aiMessages[idx].isStreaming = false
                    if self.aiMessages[idx].text.isEmpty {
                        self.aiMessages[idx].text = fallback.text
                        self.aiMessages[idx].providerLabel = "Ferro Core (Local Fallback)"
                        if allowProposals {
                            self.aiMessages[idx].proposals = self.synthesizeLocalProposals(for: q)
                        }
                    }
                }
            }
        }
    }

    func cancelAiPrompt() {
        aiPromptTask?.cancel()
        aiPromptTask = nil
        acpFlushTask?.cancel()
        acpFlushTask = nil
        flushPendingAiDeltas()
        isAiThinking = false
        aiSessionState = activeAcpSession != nil ? "Connected" : "Ready"
        if let msgId = activeAiMessageId, let idx = aiMessages.firstIndex(where: { $0.id == msgId }) {
            aiMessages[idx].isStreaming = false
            if aiMessages[idx].text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                aiMessages[idx].text = "Stopped before reply."
            }
        }
        activeAiMessageId = nil
        if let session = activeAcpSession {
            Task { await session.cancelRun() }
        }
    }

    static func resolveMcpServerBinaryPath() -> String? {
        let fm = FileManager.default
        var candidates: [String] = []
        if let resourceURL = Bundle.main.resourceURL {
            candidates.append(resourceURL.appendingPathComponent("ferrodisk-mcp").path)
        }
        if let executableURL = Bundle.main.executableURL {
            let dir = executableURL.deletingLastPathComponent()
            candidates.append(dir.appendingPathComponent("ferrodisk-mcp").path)
        }
        let cwd = fm.currentDirectoryPath
        candidates.append("\(cwd)/.build/release/ferrodisk-mcp")
        candidates.append("\(cwd)/.build/debug/ferrodisk-mcp")
        candidates.append("\(cwd)/macos-swiftui/.build/release/ferrodisk-mcp")
        candidates.append("\(cwd)/macos-swiftui/.build/debug/ferrodisk-mcp")

        for path in candidates where fm.isExecutableFile(atPath: path) {
            return path
        }
        return nil
    }

    private func ensureActiveAcpSession(for probed: AcpProbedProvider) async throws -> any AcpSessionHandle {
        if let existing = activeAcpSession, activeAcpSessionProviderId == probed.id {
            return existing
        }
        if let old = activeAcpSession {
            acpEventConsumerTask?.cancel()
            activeAcpSession = nil
            activeAcpSessionProviderId = nil
            await old.close()
        }

        let session = AcpSessionFactory.makeSession(for: probed)
        acpEventConsumerTask = Task { [weak self] in
            for await envelope in session.events {
                if Task.isCancelled { break }
                guard let self else { break }
                self.handleAcpEnvelope(envelope)
            }
        }

        let mcpPath = Self.resolveMcpServerBinaryPath()
        isMcpDetectiveAvailable = mcpPath != nil
        let mcpSpecs: [AcpMcpServerSpec] = mcpPath.map {
            [AcpMcpServerSpec(name: "ferrodisk-detective", command: $0)]
        } ?? []

        let config = AcpSessionConfig(
            cwd: NSHomeDirectory(),
            mcpServers: mcpSpecs,
            handshakeTimeoutSeconds: 20.0,
            permissionTimeoutSeconds: 120.0,
            allowMutations: aiMutationsOn
        )
        do {
            try await session.start(config: config)
            activeAcpSession = session
            activeAcpSessionProviderId = probed.id
            aiSessionState = "Connected"
            return session
        } catch {
            acpEventConsumerTask?.cancel()
            acpEventConsumerTask = nil
            await session.close()
            throw error
        }
    }

    private func handleAcpEnvelope(_ envelope: AgentUiEventEnvelope) {
        switch envelope.event {
        case .sessionReady(_, _, let transportLabel):
            aiTransportLabel = transportLabel
            aiSessionState = "Connected"

        case .runStarted:
            isAiThinking = true
            aiSessionState = "Streaming…"

        case .thinkingMessageContent(_, let delta):
            pendingThinkingBuffer += delta
            scheduleAiDeltaFlush()

        case .textMessageContent(_, let delta):
            pendingTextBuffer += delta
            scheduleAiDeltaFlush()

        case .toolCallStart(let id, let name, let kind, let status):
            guard let msgId = activeAiMessageId, let idx = aiMessages.firstIndex(where: { $0.id == msgId }) else { return }
            if let existingIdx = aiMessages[idx].toolCalls.firstIndex(where: { $0.id == id }) {
                aiMessages[idx].toolCalls[existingIdx].status = status
            } else {
                aiMessages[idx].toolCalls.append(
                    AiToolCallRecord(id: id, name: name, kind: kind, status: status, argsSummary: "")
                )
            }

        case .toolCallArgs(let id, let summary):
            guard let msgId = activeAiMessageId, let idx = aiMessages.firstIndex(where: { $0.id == msgId }),
                  let tIdx = aiMessages[idx].toolCalls.firstIndex(where: { $0.id == id }) else { return }
            aiMessages[idx].toolCalls[tIdx].argsSummary = summary

        case .toolCallEnd(let id, let status):
            guard let msgId = activeAiMessageId, let idx = aiMessages.firstIndex(where: { $0.id == msgId }),
                  let tIdx = aiMessages[idx].toolCalls.firstIndex(where: { $0.id == id }) else { return }
            aiMessages[idx].toolCalls[tIdx].status = status

        case .planUpdated(let entries):
            aiPlanEntries = entries

        case .permissionRequested(let request):
            // Read-only guard automatically declines mutating requests.
            if !aiMutationsOn && request.toolKind.isMutating {
                if let session = activeAcpSession {
                    Task { await session.resolvePermission(requestId: request.requestId, resolution: .declined) }
                }
                showToast("Read-only guard declined: \(request.title)")
            } else {
                pendingAiPermissions.append(request)
            }

        case .proposalEmitted(let proposal):
            guard aiMutationsOn,
                  let msgId = activeAiMessageId,
                  let idx = aiMessages.firstIndex(where: { $0.id == msgId }) else { return }
            if !aiMessages[idx].proposals.contains(where: { $0.id == proposal.id }) {
                aiMessages[idx].proposals.append(proposal)
            }

        case .runFinished:
            flushPendingAiDeltas()
            finalizeActiveAiMessage(fallbackOnEmpty: true)

        case .runError(_, _, let message):
            flushPendingAiDeltas()
            aiSessionState = "Connected"
            if let msgId = activeAiMessageId, let idx = aiMessages.firstIndex(where: { $0.id == msgId }) {
                aiMessages[idx].isStreaming = false
                if aiMessages[idx].text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    let fb = buildLocalTelemetryReply(for: aiMessages.last(where: \.isUser)?.text ?? "")
                    aiMessages[idx].text = fb.text
                    if aiMutationsOn {
                        aiMessages[idx].proposals = synthesizeLocalProposals(for: aiMessages.last(where: \.isUser)?.text ?? "")
                    }
                    aiSessionState = "Offline Fallback"
                } else {
                    showToast(message)
                }
            }
            isAiThinking = false
            activeAiMessageId = nil

        case .textMessageStart, .textMessageEnd, .thinkingMessageStart, .thinkingMessageEnd:
            break
        }
    }

    private func scheduleAiDeltaFlush() {
        guard acpFlushTask == nil else { return }
        acpFlushTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(30))
            guard let self else { return }
            self.flushPendingAiDeltas()
        }
    }

    private func flushPendingAiDeltas() {
        acpFlushTask?.cancel()
        acpFlushTask = nil
        guard let msgId = activeAiMessageId,
              let idx = aiMessages.firstIndex(where: { $0.id == msgId }) else {
            pendingTextBuffer = ""
            pendingThinkingBuffer = ""
            return
        }
        if !pendingThinkingBuffer.isEmpty {
            aiMessages[idx].thinkingText += pendingThinkingBuffer
            pendingThinkingBuffer = ""
        }
        if !pendingTextBuffer.isEmpty {
            aiMessages[idx].text += pendingTextBuffer
            pendingTextBuffer = ""
        }
    }

    private func finalizeActiveAiMessage(fallbackOnEmpty: Bool) {
        if let msgId = activeAiMessageId,
           let idx = aiMessages.firstIndex(where: { $0.id == msgId }) {
            let extraction = AcpProposalParser.extractProposals(
                from: aiMessages[idx].text,
                allowProposals: aiMutationsOn,
                isProtectedPath: { SafetyGuard.isProtectedPath($0) }
            )
            aiMessages[idx].text = extraction.cleanedText
            if !extraction.proposals.isEmpty {
                for prop in extraction.proposals where !aiMessages[idx].proposals.contains(where: { $0.id == prop.id }) {
                    aiMessages[idx].proposals.append(prop)
                }
            }
            aiMessages[idx].isStreaming = false
            if fallbackOnEmpty && aiMessages[idx].text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let lastQ = aiMessages.last(where: \.isUser)?.text ?? ""
                let fb = buildLocalTelemetryReply(for: lastQ)
                aiMessages[idx].text = fb.text
                if aiMutationsOn && aiMessages[idx].proposals.isEmpty {
                    aiMessages[idx].proposals = synthesizeLocalProposals(for: lastQ)
                }
                aiSessionState = "Offline Fallback"
            } else {
                aiSessionState = activeAcpSession != nil ? "Connected" : "Ready"
            }
        }
        isAiThinking = false
        activeAiMessageId = nil
    }

    func scanDevFootprints(extraRoots: [String] = []) {
        devFootprintTask?.cancel()
        devFootprintGeneration &+= 1
        let gen = devFootprintGeneration
        isScanningDevFootprints = true

        let options = DevFootprintScanOptions(
            homeDirectory: NSHomeDirectory(),
            extraRoots: extraRoots,
            minBytes: 50_000_000,
            maxDepth: 5,
            gitTimeoutSeconds: 2.0,
            includeWellKnownLocations: true
        )

        let onProgress: @Sendable (DevFootprintReport) -> Void = { [weak self] partial in
            Task { @MainActor [weak self] in
                guard let self, self.devFootprintGeneration == gen else { return }
                self.devFootprintReport = partial
            }
        }
        devFootprintTask = Task.detached(priority: .utility) { [weak self] in
            let report = DevFootprintDetective.scan(options: options, onProgress: onProgress)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard let self, self.devFootprintGeneration == gen else { return }
                self.devFootprintReport = report
                self.isScanningDevFootprints = false
                let observations = report.findings.prefix(30).map { (path: $0.path, label: $0.label, bytes: $0.allocatedBytes) }
                self.recordMemoryObservations(Array(observations), discoveredRoots: report.rootsScanned)
            }
        }
    }

    func hydrateDetectiveContextIfNeeded() {
        if strata.isEmpty && !isScanningStrata {
            runStrataScan()
        }
        if healthTiles.isEmpty && !isCheckingHealth {
            runHealthCheck()
        }
        if installedApps.isEmpty && !isScanningApps {
            scanApps()
        }
        if launchAgents.isEmpty && !isScanningStartup {
            scanStartup()
        }
        if devFootprintReport == nil && !isScanningDevFootprints {
            scanDevFootprints()
        }
    }

    // MARK: - On-Device Machine Memory

    private func applyMemorySnapshot(
        _ snap: MachineMemorySnapshot,
        hotspots: [MemoryGrowthHotspot],
        summary: String
    ) {
        machineMemory = snap
        growthHotspots = hotspots
        learnedContextSummary = summary
        keepSuppressedPaths = snap.preferences
            .filter { $0.sentiment == .keep }
            .map(\.path)
    }

    private func isMemorySuppressed(_ path: String) -> Bool {
        let std = URL(fileURLWithPath: path).standardizedFileURL.path
        return keepSuppressedPaths.contains { std == $0 || std.hasPrefix($0 + "/") }
    }

    func recordMemoryObservations(
        _ observations: [(path: String, label: String, bytes: Int64)],
        discoveredRoots: [String]
    ) {
        guard !observations.isEmpty || !discoveredRoots.isEmpty else { return }
        Task { [weak self] in
            guard let self else { return }
            let snap = await self.memoryStore.recordObservations(observations, discoveredRoots: discoveredRoots)
            let hotspots = await self.memoryStore.computeGrowthHotspots(minDeltaBytes: 100_000_000)
            let summary = await self.memoryStore.renderDossierSummary()
            self.applyMemorySnapshot(snap, hotspots: hotspots, summary: summary)
        }
    }

    func recordMemoryDecision(
        path: String,
        label: String,
        scope: String,
        approved: Bool,
        isProtected: Bool
    ) {
        Task { [weak self] in
            guard let self else { return }
            let snap = await self.memoryStore.recordDecision(
                path: path,
                label: label,
                scope: scope,
                approved: approved,
                isProtected: isProtected
            )
            let hotspots = await self.memoryStore.computeGrowthHotspots(minDeltaBytes: 100_000_000)
            let summary = await self.memoryStore.renderDossierSummary()
            self.applyMemorySnapshot(snap, hotspots: hotspots, summary: summary)
        }
    }

    func removeMemoryPreference(_ id: String) {
        Task { [weak self] in
            guard let self else { return }
            let snap = await self.memoryStore.deletePreference(id: id)
            let hotspots = await self.memoryStore.computeGrowthHotspots(minDeltaBytes: 100_000_000)
            let summary = await self.memoryStore.renderDossierSummary()
            self.applyMemorySnapshot(snap, hotspots: hotspots, summary: summary)
        }
    }

    func removeLearnedRule(_ id: String) {
        Task { [weak self] in
            guard let self else { return }
            let snap = await self.memoryStore.deleteLearnedRule(id: id)
            let hotspots = await self.memoryStore.computeGrowthHotspots(minDeltaBytes: 100_000_000)
            let summary = await self.memoryStore.renderDossierSummary()
            self.applyMemorySnapshot(snap, hotspots: hotspots, summary: summary)
        }
    }

    func resetMachineMemory() {
        Task { [weak self] in
            guard let self else { return }
            let snap = await self.memoryStore.resetAll()
            self.applyMemorySnapshot(snap, hotspots: [], summary: "")
            self.showToast("On-device learned profile reset")
        }
    }

    func buildSystemDossier(learnedContextSummary overrideSummary: String? = nil) -> FerroSystemDossier {
        let volInfo = DossierVolumeInfo(
            name: volume.name,
            totalBytes: volume.totalBytes,
            freeBytes: volume.freeBytes
        )
        let strataItems = strata.map { item in
            DossierStratumItem(
                id: item.id,
                title: item.title,
                selectedBytes: selectedReclaimBytes(forStratum: item.id),
                enabled: isStrataEnabled(item.id)
            )
        }
        let folderSlices = sunburstSlices.prefix(8).map {
            DossierFolderSlice(name: $0.name, path: $0.path, bytes: $0.bytes)
        }
        let topLarge = largeFiles.prefix(8).map {
            DossierLargeFile(name: $0.name, path: $0.path, bytes: $0.bytes)
        }
        let dupSummary = DossierDuplicateSummary(
            clusterCount: duplicateClusters.count,
            wastedBytes: totalDuplicateWastedBytes,
            topClusterName: duplicateClusters.first?.name
        )
        let topProcs = processes.prefix(6).map {
            DossierProcessInfo(pid: $0.id, name: $0.name, cpuPercent: $0.cpu, memMB: $0.memMB)
        }
        let telemetryInfo = DossierTelemetryInfo(
            cpuPercent: cpuPercent,
            memUsedGB: memUsedGB,
            memTotalGB: memTotalGB,
            swapUsedMB: swapUsedMB,
            diskIoMBs: diskIoMBs,
            topProcesses: topProcs
        )
        let unusedCount = installedApps.filter(\.isUnused90Days).count
        let topAppsList = installedApps.prefix(5).map { "\($0.name) (\(formatBytes($0.totalBytes)))" }
        let appsInfo = DossierAppInfo(
            indexedCount: installedApps.count,
            unused90DayCount: unusedCount,
            topApps: topAppsList
        )
        let enabledStartup = launchAgents.filter(\.enabled).count
        let startupLabels = launchAgents.filter(\.enabled).prefix(5).map(\.name)
        let startupInfo = DossierStartupInfo(
            totalCount: launchAgents.count,
            enabledCount: enabledStartup,
            notableLabels: startupLabels
        )
        let healthInfo = DossierHealthInfo(
            score: healthTiles.isEmpty ? nil : healthScore,
            localSnapshotCount: localSnapshots.count,
            ssdSmartSummary: ssdSmartSummary
        )
        let devItems = (devFootprintReport?.findings ?? []).map { finding in
            DossierDevFinding(
                label: finding.label,
                path: finding.path,
                category: finding.category.displayLabel,
                safety: finding.safety.riskLabel,
                allocatedBytes: finding.allocatedBytes,
                staleDays: finding.staleDays,
                canProposeCleanup: finding.canProposeCleanup,
                reason: finding.reason
            )
        }
        let recentHist = history.prefix(3).map { "\($0.title) (\(formatBytes($0.reclaimedBytes)))" }.joined(separator: "; ")

        return FerroSystemDossier(
            volume: volInfo,
            strata: strataItems,
            sunburstRoot: sunburstRoot,
            topFolders: folderSlices,
            largeFiles: topLarge,
            duplicates: dupSummary,
            telemetry: telemetryInfo,
            apps: appsInfo,
            startup: startupInfo,
            health: healthInfo,
            devFindings: devItems,
            recentHistorySummary: recentHist,
            learnedContextSummary: overrideSummary ?? learnedContextSummary
        )
    }

    private func buildProposalCandidateSummary() -> String {
        var lines: [String] = []
        for s in strata {
            if let targets = strataTargets[s.id] {
                for t in targets.prefix(4) where !SafetyGuard.isProtectedPath(t.path) && !isMemorySuppressed(t.path) && t.bytes > 0 {
                    lines.append("- \(t.label) | \(t.path) | \(t.bytes) bytes | \(t.riskLabel ?? "Recoverable")")
                }
            }
        }
        if let devFindings = devFootprintReport?.findings {
            for f in devFindings where f.canProposeCleanup && !SafetyGuard.isProtectedPath(f.path) && !isMemorySuppressed(f.path) {
                lines.append("- \(f.label) | \(f.path) | \(f.allocatedBytes) bytes | \(f.safety.riskLabel)")
            }
        }
        return lines.isEmpty ? "(No scanned target paths yet)" : lines.prefix(16).joined(separator: "\n")
    }

    private func synthesizeLocalProposals(for query: String) -> [AcpCleanupProposal] {
        guard aiMutationsOn else { return [] }
        let lower = query.lowercased()
        if lower.contains("worktree") || lower.contains("dev") || lower.contains("build") || lower.contains("docker") || lower.contains("model") || lower.contains("xcode") || lower.contains("filling") || lower.contains("full") {
            if let findings = devFootprintReport?.findings {
                let safeDev = findings.filter { $0.canProposeCleanup && !SafetyGuard.isProtectedPath($0.path) && !isMemorySuppressed($0.path) }.prefix(3)
                if !safeDev.isEmpty {
                    return safeDev.map { finding in
                        AcpCleanupProposal(
                            id: "dev_\(finding.id)",
                            title: finding.label,
                            scope: "cleanup",
                            targetPaths: [finding.path],
                            estimatedBytes: finding.allocatedBytes,
                            riskLabel: finding.safety.riskLabel,
                            reason: "\(finding.reason) \(finding.rebuildHint)"
                        )
                    }
                }
            }
        }
        let stratumId: String
        if lower.contains("download") || lower.contains("installer") || lower.contains("trash") {
            stratumId = "trash"
        } else if lower.contains("log") {
            stratumId = "logs"
        } else {
            stratumId = "dev_caches"
        }
        guard let targets = strataTargets[stratumId] else { return [] }
        let candidates = targets.filter { $0.bytes > 0 && !SafetyGuard.isProtectedPath($0.path) && !isMemorySuppressed($0.path) }.prefix(3)
        return candidates.map { item in
            AcpCleanupProposal(
                id: "local_\(item.id)",
                title: item.label,
                scope: stratumId == "trash" ? "downloads" : "cleanup",
                targetPaths: [item.path],
                estimatedBytes: item.bytes,
                riskLabel: item.riskLabel ?? "Recoverable",
                reason: item.ruleDescription ?? "Candidate from live storage scan."
            )
        }
    }

    private func buildAiContextSummary() -> String {
        let summaryRows = selectedStrataSummary
        let strataLines = summaryRows.map { "\($0.title): \(formatBytes($0.selectedBytes))" }.joined(separator: "; ")
        let totalSelected = formatBytes(totalSelectedReclaimBytes)
        let topProcs = processes.prefix(3).map { String(format: "%@ (%.1f%% CPU, %@)", $0.name, $0.cpu, formatMB($0.memMB)) }.joined(separator: ", ")
        let unusedCount = installedApps.filter(\.isUnused90Days).count
        let healthLine = healthTiles.isEmpty ? "pending" : "\(healthScore)/100"
        let ssdLine = ssdSmartSummary.isEmpty ? "" : "; Storage: \(ssdSmartSummary)"
        return "Volume \(volume.name): \(formatBytes(volume.freeBytes)) free of \(formatBytes(volume.totalBytes)) (\(volume.percentLabel) used). Selected reclaimable strata (\(totalSelected) total): \(strataLines.isEmpty ? "scanning" : strataLines). Telemetry: CPU \(String(format: "%.1f%%", cpuPercent)), RAM \(String(format: "%.1f", memUsedGB))/\(String(format: "%.0f", memTotalGB)) GB, Swap \(formatMB(swapUsedMB)), Disk I/O \(String(format: "%.1f MB/s", diskIoMBs)). Top processes: \(topProcs.isEmpty ? "idle" : topProcs). Apps: \(installedApps.count) indexed (\(unusedCount) unused 90d+). Health: \(healthLine), \(localSnapshots.count) local APFS snapshots\(ssdLine)."
    }

    private func buildLocalTelemetryReply(for q: String) -> AiChatMessage {
        let lower = q.lowercased()
        if lower.contains("download") || lower.contains("installer") || lower.contains("trash") {
            let trashTargets = strataTargets["trash"] ?? []
            let total = trashTargets.reduce(0 as Int64) { $0 + $1.bytes }
            let detail = trashTargets.isEmpty
                ? "No large stale installers detected in ~/Downloads right now."
                : "Found \(trashTargets.count) stale installer/trash targets totaling \(formatBytes(total)) — largest is \(trashTargets[0].label) (\(formatBytes(trashTargets[0].bytes)))."
            return AiChatMessage(
                isUser: false,
                text: detail,
                actionTitle: "Review Cleanup Targets",
                actionTargetScreen: "storage_cleanup"
            )
        } else if lower.contains("worktree") || lower.contains("build") || lower.contains("artifact") || lower.contains("docker") || lower.contains("model") || lower.contains("xcode") || lower.contains("filling") {
            let dossier = buildSystemDossier()
            let unaccounted = formatBytes(dossier.unaccountedBytes)
            if let report = devFootprintReport, !report.findings.isEmpty {
                let topList = report.findings.prefix(3).map { "\($0.label) (\(formatBytes($0.allocatedBytes)), \($0.safety.riskLabel))" }.joined(separator: "; ")
                return AiChatMessage(
                    isUser: false,
                    text: "\(volume.name) has \(formatBytes(volume.usedBytes)) used (\(unaccounted) outside selected caches). Detective found \(report.findings.count) dev footprints (\(formatBytes(report.reclaimableBytes)) reclaimable, \(report.protectedCount) protected): \(topList).",
                    actionTitle: "Open Storage Forge",
                    actionTargetScreen: "storage_cleanup"
                )
            }
            return AiChatMessage(
                isUser: false,
                text: "\(volume.name) has \(formatBytes(volume.usedBytes)) used (\(unaccounted) outside selected caches). Dev Footprint Detective is scanning worktrees, build outputs, VMs, and ML models.",
                actionTitle: "Open Disk Sunburst",
                actionTargetScreen: "storage_sunburst"
            )
        } else if lower.contains("cache") || lower.contains("free") || lower.contains("clean") || lower.contains("full") {
            let totalReclaim = totalSelectedReclaimBytes
            let fmt = formatBytes(totalReclaim)
            let top = selectedStrataSummary.max { $0.selectedBytes < $1.selectedBytes }
            let topSize = top.map { formatBytes($0.selectedBytes) } ?? "scanning…"
            let dossier = buildSystemDossier()
            let devNote = (devFootprintReport?.reclaimableBytes ?? 0) > 0
                ? " Dev Detective also spotted \(formatBytes(devFootprintReport?.reclaimableBytes ?? 0)) in rebuildable dev footprints."
                : ""
            return AiChatMessage(
                isUser: false,
                text: "\(volume.name) currently has \(formatBytes(volume.freeBytes)) free (\(volume.percentLabel) used; \(formatBytes(dossier.unaccountedBytes)) outside selected caches). Selected cleanup strata total \(fmt) — largest is \(top?.title ?? "Developer Caches") (\(topSize)).\(devNote)",
                actionTitle: "Open Storage Forge",
                actionTargetScreen: "storage_cleanup"
            )
        } else if lower.contains("process") || lower.contains("cpu") || lower.contains("busy") || lower.contains("ram") || lower.contains("mem") || lower.contains("swap") {
            let topP = processes.first
            return AiChatMessage(
                isUser: false,
                text: String(format: "Live CPU load is %.1f%%, memory is %.1f / %.0f GB (swap %@). Top active process right now is %@ (PID %d, %.1f%% CPU, %@).", cpuPercent, memUsedGB, memTotalGB, formatMB(swapUsedMB), topP?.name ?? "kernel_task", topP?.id ?? 0, topP?.cpu ?? 0, formatMB(topP?.memMB ?? 0)),
                actionTitle: "Inspect Processes",
                actionTargetScreen: "system_processes"
            )
        } else if lower.contains("dup") {
            return AiChatMessage(
                isUser: false,
                text: "I can run an exact SHA-256 duplicate scan across your folders, skipping unique file sizes so only matching files are read.",
                actionTitle: "Open Duplicates Studio",
                actionTargetScreen: "files_duplicates"
            )
        } else if lower.contains("app") || lower.contains("unused") || lower.contains("docker") {
            let unusedCount = installedApps.filter(\.isUnused90Days).count
            let biggest = installedApps.first
            let biggestText = biggest.map { "\($0.name) (\(formatBytes($0.totalBytes)))" } ?? "scanning…"
            return AiChatMessage(
                isUser: false,
                text: "App Vault indexed \(installedApps.count) apps (\(unusedCount) unused 90d+). Largest real allocated footprint is \(biggestText).",
                actionTitle: "Open App Vault",
                actionTargetScreen: "system_apps"
            )
        } else if lower.contains("health") || lower.contains("ssd") || lower.contains("snapshot") || lower.contains("smart") {
            let healthSummary = healthTiles.isEmpty ? "health check pending" : "health score \(healthScore)/100"
            let ssdNote = ssdSmartSummary.isEmpty ? "" : " Storage: \(ssdSmartSummary)."
            return AiChatMessage(
                isUser: false,
                text: "System diagnostics: \(healthSummary), \(localSnapshots.count) local APFS snapshots.\(ssdNote)",
                actionTitle: "Open Health Matrix",
                actionTargetScreen: "system_health"
            )
        } else {
            let healthSummary = healthTiles.isEmpty ? "health check pending" : "health score \(healthScore)/100"
            return AiChatMessage(
                isUser: false,
                text: "Live status on \(volume.name): \(formatBytes(volume.freeBytes)) free, \(installedApps.count) apps indexed, \(healthSummary). Ask about caches, downloads, large files, duplicates, apps, or busy processes.",
                actionTitle: "Open Disk Sunburst",
                actionTargetScreen: "storage_sunburst"
            )
        }
    }

    func showToast(_ msg: String) {
        statusToast = msg
        toastTask?.cancel()
        toastTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard let self, !Task.isCancelled else { return }
            if self.statusToast == msg { self.statusToast = nil }
        }
    }

    private func applyFastTelemetry(
        _ fast: (cpuPercent: Double, coreLoads: [Double], memUsedGB: Double, memTotalGB: Double, swapUsedMB: Double, diskIoMBs: Double)
    ) {
        let prevIo = ioHistory.last ?? fast.diskIoMBs
        let smoothedIo = ((prevIo * 0.35 + fast.diskIoMBs * 0.65) * 10.0).rounded() / 10.0
        let quantizedCpu = (fast.cpuPercent * 10.0).rounded() / 10.0
        let quantizedCores = fast.coreLoads.map { ($0 * 50.0).rounded() / 50.0 }

        if abs(cpuPercent - quantizedCpu) >= 0.1 { cpuPercent = quantizedCpu }
        if coreLoads != quantizedCores { coreLoads = quantizedCores }
        if abs(memUsedGB - fast.memUsedGB) >= 0.05 { memUsedGB = fast.memUsedGB }
        if memTotalGB != fast.memTotalGB { memTotalGB = fast.memTotalGB }
        if abs(swapUsedMB - fast.swapUsedMB) >= 1.0 { swapUsedMB = fast.swapUsedMB }
        if abs(diskIoMBs - smoothedIo) >= 0.1 { diskIoMBs = smoothedIo }
        ioHistory.append(smoothedIo)
        if ioHistory.count > 60 { ioHistory.removeFirst() }
        lastTelemetryTick = Date()
    }

    private func applyProcessSample(_ incoming: [LiveProcessRow]) {
        let stabilized = Self.stabilizeProcessList(previous: processes, incoming: incoming)
        if stabilized != processes {
            processes = stabilized
        }
    }

    private func refreshTelemetryOnce() {
        guard !telemetryPaused else { return }
        Task { [weak self] in
            async let fastTask = LiveSystemEngine.shared.sampleFastKernelTelemetry()
            async let procsTask = LiveSystemEngine.shared.sampleProcessList()
            let (fast, procs) = await (fastTask, procsTask)
            guard let self, !self.telemetryPaused else { return }
            self.applyFastTelemetry(fast)
            self.applyProcessSample(procs)
        }
    }

    private func startTelemetryLoop() {
        telemetryLoopTask?.cancel()
        processLoopTask?.cancel()

        // Fast zero-fork Mach kernel stream ONLY when Processes is visible (1.5 s idle elsewhere)
        telemetryLoopTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { break }
                let onProcesses = (self.activeScreen == "system_processes")
                if !self.telemetryPaused && onProcesses {
                    let fast = await LiveSystemEngine.shared.sampleFastKernelTelemetry()
                    if !Task.isCancelled && !self.telemetryPaused && self.activeScreen == "system_processes" {
                        self.applyFastTelemetry(fast)
                    }
                }
                let intervalMs: UInt64 = onProcesses ? UInt64(max(100, self.updateIntervalMs)) : 1500
                try? await Task.sleep(for: .milliseconds(intervalMs))
            }
        }

        // Process table stream: calm >= 1.0 s cadence with anti-jitter hysteresis & zero-diff skipping
        processLoopTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { break }
                let onProcesses = (self.activeScreen == "system_processes")
                if !self.telemetryPaused && onProcesses {
                    let procs = await LiveSystemEngine.shared.sampleProcessList()
                    if !Task.isCancelled && !self.telemetryPaused && self.activeScreen == "system_processes" {
                        self.applyProcessSample(procs)
                    }
                }
                let procMs: UInt64 = onProcesses ? UInt64(max(1000, self.updateIntervalMs * 4)) : 2000
                try? await Task.sleep(for: .milliseconds(procMs))
            }
        }
    }

    // MARK: - Pure-Ferro stdio_ndjson Process

    private func startFerroCore() {
        let binPath = resolveCoreBinaryPath()
        guard FileManager.default.isExecutableFile(atPath: binPath) else {
            bridgeConnected = false
            return
        }
        let proc = Process()
        let inPipe = Pipe()
        let outPipe = Pipe()
        proc.executableURL = URL(fileURLWithPath: binPath)
        proc.arguments = ["--stdio"]
        proc.standardInput = inPipe
        proc.standardOutput = outPipe
        proc.standardError = FileHandle.nullDevice
        do { try proc.run() } catch { bridgeConnected = false; return }
        coreProc = proc
        stdinPipe = inPipe
        bridgeConnected = true

        let handle = outPipe.fileHandleForReading
        readerTask = Task { [weak self] in
            do {
                for try await line in handle.bytes.lines {
                    guard let self else { break }
                    self.consumeIrLine(line)
                }
            } catch {}
        }
    }

    private func sendCommand(_ dict: [String: String]) {
        guard let handle = stdinPipe?.fileHandleForWriting,
              var data = try? JSONSerialization.data(withJSONObject: dict) else { return }
        data.append(0x0A)
        try? handle.write(contentsOf: data)
    }

    private func consumeIrLine(_ line: String) {
        guard let data = line.data(using: .utf8),
              let env = try? JSONDecoder().decode(FerroRenderEnvelopeDTO.self, from: data) else { return }
        let screenChanged = env.screen != activeScreen
        activeScreen = env.screen
        activePillar = env.pillar
        themeId = env.theme
        auditPassed = env.auditOk
        theme = UiThemeStyle(from: env.ir.theme)
        if screenChanged {
            lazyLoadForScreen(env.screen)
        }
    }

    private func resolveCoreBinaryPath() -> String {
        if let env = ProcessInfo.processInfo.environment["FERRO_CORE_BIN"],
           !env.isEmpty,
           FileManager.default.isExecutableFile(atPath: env) {
            return env
        }
        var candidates: [String] = []
        if let resURL = Bundle.main.resourceURL {
            candidates.append(resURL.appendingPathComponent("ferro-mangodisk-core").path)
        }
        if let execURL = Bundle.main.executableURL {
            let execDir = execURL.deletingLastPathComponent()
            candidates.append(execDir.appendingPathComponent("../Resources/ferro-mangodisk-core").standardizedFileURL.path)
            candidates.append(execDir.appendingPathComponent("../../../.build/ferro-mangodisk-core").standardizedFileURL.path)
        }
        let cwd = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        candidates.append(cwd.appendingPathComponent("../.build/ferro-mangodisk-core").standardizedFileURL.path)
        candidates.append(cwd.appendingPathComponent(".build/ferro-mangodisk-core").standardizedFileURL.path)
        candidates.append(cwd.appendingPathComponent("ferro-app/.build/ferro-mangodisk-core").standardizedFileURL.path)
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) } ?? candidates[0]
    }

    // MARK: - Pure Static Helpers

    nonisolated private static let dryRunHistoryLock = OSAllocatedUnfairLock()

    nonisolated static func makeUniqueReceiptId(prefix: String = "op") -> String {
        let ts = Int(Date().timeIntervalSince1970)
        let suffix = String(UUID().uuidString.prefix(8)).lowercased()
        return "\(prefix)_\(ts)_\(suffix)"
    }

    nonisolated static func deduplicateHistory(_ records: [OperationRecord]) -> [OperationRecord] {
        var seen = Set<String>()
        return records
            .sorted { $0.timestamp > $1.timestamp }
            .filter { seen.insert($0.id).inserted }
    }

    nonisolated static func encodeHistoryLedgerJSON(_ records: [OperationRecord]) throws -> Data {
        if records.isEmpty {
            return Data("[]\n".utf8)
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(records)
    }

    nonisolated static func decodeHistoryLedgerJSON(_ data: Data) throws -> [OperationRecord] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode([OperationRecord].self, from: data)
    }

    nonisolated static func normalizeDeletionMode(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let lowered = trimmed.lowercased()
        if lowered == "dry_run" || lowered == "dryrun" || lowered == "dry-run" {
            return "dry_run"
        }
        return trimmed.isEmpty ? "trash" : trimmed
    }

    nonisolated static func appendPersistedHistoryRecord(
        _ record: OperationRecord,
        to customURL: URL? = nil
    ) -> [OperationRecord] {
        dryRunHistoryLock.withLock {
            let fm = FileManager.default
            let url: URL
            if let customURL {
                url = customURL
            } else {
                let appSup = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                    ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
                url = appSup.appendingPathComponent("FerroDisk/history.json")
            }
            var existing: [OperationRecord] = []
            if let data = try? Data(contentsOf: url),
               let decoded = try? JSONDecoder().decode([OperationRecord].self, from: data) {
                existing = decoded
            }
            existing.insert(record, at: 0)
            let deduped = Array(deduplicateHistory(existing).prefix(100))
            try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            if let data = try? JSONEncoder().encode(deduped) {
                try? data.write(to: url, options: .atomic)
            }
            return deduped
        }
    }

    private static func loadPositiveInt(_ key: String, defaultValue: Int) -> Int {
        let stored = UserDefaults.standard.integer(forKey: key)
        return stored > 0 ? stored : defaultValue
    }

    private static func loadNonEmptyString(_ key: String, defaultValue: String) -> String {
        guard let stored = UserDefaults.standard.string(forKey: key), !stored.isEmpty else {
            return defaultValue
        }
        return stored
    }

    nonisolated static func isUserFacingMount(path: String, name: String) -> Bool {
        let trimmedPath = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedPath.isEmpty else { return false }
        let stdPath = URL(fileURLWithPath: trimmedPath).standardizedFileURL.path
        if stdPath == "/" { return true }

        let systemPrefixes = [
            "/System/Volumes/",
            "/private/var/",
            "/var/",
            "/tmp/",
            "/private/tmp/",
            "/dev/",
            "/net/",
            "/home/",
        ]
        if systemPrefixes.contains(where: { stdPath.hasPrefix($0) }) {
            return false
        }

        let leaf = URL(fileURLWithPath: stdPath).lastPathComponent.lowercased()
        let lowerName = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if leaf.isEmpty || leaf.hasPrefix(".") || lowerName.hasPrefix(".") {
            return false
        }

        let ephemeralPrefixes = [
            "tmp-mount-",
            "com.apple.timemachine.",
            "com.apple.os.update-",
            "update-",
        ]
        if ephemeralPrefixes.contains(where: { leaf.hasPrefix($0) || lowerName.hasPrefix($0) }) {
            return false
        }

        let internalNames: Set<String> = [
            "recovery",
            "preboot",
            "update",
            "vm",
            "iscpreboot",
            "xarts",
            "hardware",
            "basesystem",
            "os x base system",
            "macos base system",
            "simulator",
            "macintosh hd - data",
        ]
        if internalNames.contains(leaf) || internalNames.contains(lowerName) {
            return false
        }

        return true
    }

    nonisolated static func filterUserFacingVolumes(_ volumes: [MountedVolumeOption]) -> [MountedVolumeOption] {
        var seen = Set<String>()
        return volumes.filter { vol in
            let std = URL(fileURLWithPath: vol.id).standardizedFileURL.path
            guard isUserFacingMount(path: std, name: vol.name) else { return false }
            return seen.insert(std).inserted
        }
    }

    nonisolated static func buildQuickScanScopes(
        home: String = NSHomeDirectory(),
        downloadsExists: Bool? = nil,
        mountedVolumes: [MountedVolumeOption]
    ) -> [ScanScopePreset] {
        let stdHome = URL(fileURLWithPath: home).standardizedFileURL.path
        let downloadsPath = URL(fileURLWithPath: stdHome).appendingPathComponent("Downloads").standardizedFileURL.path
        var presets: [ScanScopePreset] = [
            ScanScopePreset(id: stdHome, label: "Home (~)", detail: stdHome),
        ]
        var seen: Set<String> = [stdHome]

        let hasDownloads = downloadsExists ?? FileManager.default.fileExists(atPath: downloadsPath)
        if hasDownloads && seen.insert(downloadsPath).inserted {
            presets.append(ScanScopePreset(id: downloadsPath, label: "Downloads", detail: "~/Downloads"))
        }

        let filtered = filterUserFacingVolumes(mountedVolumes)
        var hasRoot = false
        for vol in filtered {
            let stdId = URL(fileURLWithPath: vol.id).standardizedFileURL.path
            if stdId == "/" { hasRoot = true }
            if seen.insert(stdId).inserted {
                presets.append(ScanScopePreset(id: stdId, label: vol.name, detail: stdId))
            }
        }
        if !hasRoot && seen.insert("/").inserted {
            presets.append(ScanScopePreset(id: "/", label: "Macintosh HD", detail: "/"))
        }
        return presets
    }

    nonisolated static func stepSelectionId(
        in orderedIds: [String],
        currentId: String?,
        delta: Int
    ) -> String? {
        guard !orderedIds.isEmpty else { return nil }
        let currentIndex = currentId.flatMap { orderedIds.firstIndex(of: $0) } ?? 0
        let clamped = max(0, min(orderedIds.count - 1, currentIndex + delta))
        return orderedIds[clamped]
    }

    nonisolated static func sortDuplicateClusters(_ clusters: [DuplicateCluster]) -> [DuplicateCluster] {
        let normalized = clusters.map { cluster -> DuplicateCluster in
            let sortedCopies = cluster.copies.sorted { lhs, rhs in
                if lhs.modified != rhs.modified { return lhs.modified > rhs.modified }
                if lhs.path != rhs.path { return lhs.path < rhs.path }
                return lhs.id < rhs.id
            }
            return DuplicateCluster(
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

    nonisolated static func keptCopyId(in cluster: DuplicateCluster, rule: String) -> String? {
        guard !cluster.copies.isEmpty else { return nil }
        let normalizedRule = rule.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let keeper: DuplicateCopy?
        switch normalizedRule {
        case "oldest":
            keeper = cluster.copies.min { lhs, rhs in
                if lhs.modified != rhs.modified { return lhs.modified < rhs.modified }
                if lhs.path.count != rhs.path.count { return lhs.path.count < rhs.path.count }
                if lhs.path != rhs.path { return lhs.path < rhs.path }
                return lhs.id < rhs.id
            }
        case "shortest":
            keeper = cluster.copies.min { lhs, rhs in
                if lhs.path.count != rhs.path.count { return lhs.path.count < rhs.path.count }
                if lhs.path != rhs.path { return lhs.path < rhs.path }
                if lhs.modified != rhs.modified { return lhs.modified > rhs.modified }
                return lhs.id < rhs.id
            }
        default:
            keeper = cluster.copies.min { lhs, rhs in
                if lhs.modified != rhs.modified { return lhs.modified > rhs.modified }
                if lhs.path.count != rhs.path.count { return lhs.path.count < rhs.path.count }
                if lhs.path != rhs.path { return lhs.path < rhs.path }
                return lhs.id < rhs.id
            }
        }
        return keeper?.id ?? cluster.copies[0].id
    }

    nonisolated static func removableCopyPaths(in cluster: DuplicateCluster, rule: String) -> [String] {
        guard cluster.copies.count >= 2, let kept = keptCopyId(in: cluster, rule: rule) else {
            return []
        }
        return cluster.copies.filter { $0.id != kept }.map(\.path)
    }

    static func resolveScanScope(_ scope: String) -> String {
        let trimmed = scope.trimmingCharacters(in: .whitespacesAndNewlines)
        let lowered = trimmed.lowercased()
        if trimmed.isEmpty || lowered == "home" || trimmed == "~" {
            return NSHomeDirectory()
        }
        if lowered == "downloads" || trimmed == "~/Downloads" {
            return (NSHomeDirectory() as NSString).appendingPathComponent("Downloads")
        }
        return (trimmed as NSString).expandingTildeInPath
    }

    private static func sortFolderSlices(_ slices: [FolderSlice]) -> [FolderSlice] {
        slices.sorted { lhs, rhs in
            if lhs.bytes != rhs.bytes { return lhs.bytes > rhs.bytes }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
    }

    private static func sortInstalledApps(_ apps: [InstalledAppRecord]) -> [InstalledAppRecord] {
        apps.sorted { lhs, rhs in
            if lhs.totalBytes != rhs.totalBytes { return lhs.totalBytes > rhs.totalBytes }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
    }

    nonisolated static func stabilizeProcessList(
        previous: [LiveProcessRow],
        incoming: [LiveProcessRow]
    ) -> [LiveProcessRow] {
        let quantized = incoming.map { row in
            LiveProcessRow(
                id: row.id,
                name: row.name,
                cpu: (row.cpu * 10.0).rounded() / 10.0,
                memMB: row.memMB >= 10.0 ? row.memMB.rounded() : ((row.memMB * 10.0).rounded() / 10.0),
                ioMBs: (row.ioMBs * 10.0).rounded() / 10.0,
                isProtected: row.isProtected,
                path: row.path
            )
        }
        guard !previous.isEmpty else { return quantized }

        var prevRank: [Int: Int] = [:]
        prevRank.reserveCapacity(previous.count)
        for (idx, row) in previous.enumerated() {
            prevRank[row.id] = idx
        }

        // Strict total order: 2% CPU / 0.5 MB/s IO hysteresis buckets preserve prior rank
        // for small fluctuations while letting genuine spikes jump immediately.
        func sortKey(_ row: LiveProcessRow) -> (Int, Int, Int, Int, Int) {
            let cpuBucket = Int((max(0, row.cpu) / 2.0).rounded(.down))
            let ioBucket = Int((max(0, row.ioMBs) / 0.5).rounded(.down))
            let negRank = prevRank[row.id].map { -$0 } ?? Int.min
            let memBucket = Int((max(0, row.memMB) / 32.0).rounded(.down))
            return (cpuBucket, ioBucket, negRank, memBucket, -row.id)
        }

        return quantized.sorted { sortKey($0) > sortKey($1) }
    }

    nonisolated static func formatDuplicateProgress(count: Int, detail: String) -> String {
        let trimmed = detail.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return count > 0 ? "Indexed \(count.formatted()) files…" : "Indexing files…"
        }
        let lower = trimmed.lowercased()
        if lower.contains("getattrlistbulk")
            || lower.contains("darwin")
            || lower.contains("libproc")
            || lower.contains("sysctl")
            || lower.contains("pread")
        {
            if lower.contains("hash") {
                return count > 0 ? "Hashing \(count.formatted()) candidates…" : "Hashing candidates…"
            }
            return count > 0 ? "Indexed \(count.formatted()) files…" : "Indexing files…"
        }
        if lower.hasPrefix("hashing ") && lower.contains("size-matched files") {
            return trimmed.replacingOccurrences(of: "size-matched files", with: "candidates")
        }
        return trimmed
    }

    static func computeDailyTotals(
        from records: [OperationRecord],
        days: Int = 30,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> [Int64] {
        guard days > 0 else { return [] }
        var buckets = Array(repeating: Int64(0), count: days)
        let todayStart = calendar.startOfDay(for: now)
        for rec in records {
            guard rec.reclaimedBytes > 0 else { continue }
            let recDayStart = calendar.startOfDay(for: rec.timestamp)
            guard let dayOffset = calendar.dateComponents([.day], from: recDayStart, to: todayStart).day else { continue }
            if dayOffset >= 0 && dayOffset < days {
                let idx = (days - 1) - dayOffset
                buckets[idx] &+= rec.reclaimedBytes
            }
        }
        return buckets
    }

    nonisolated static func reconcileLargeScanProgress(
        _ snapshot: ScanProgressSnapshot,
        items: [LargeFileItem],
        currentPath: String? = nil,
        isRunning: Bool
    ) -> ScanProgressSnapshot {
        let itemCount = Int64(items.count)
        let itemBytes = items.reduce(0 as Int64) { $0 + $1.bytes }
        let reconciledCount: Int64
        let reconciledBytes: Int64
        if items.isEmpty {
            reconciledCount = isRunning ? snapshot.matchingCount : 0
            reconciledBytes = isRunning ? snapshot.matchingBytes : 0
        } else {
            reconciledCount = max(itemCount, snapshot.matchingCount)
            reconciledBytes = max(itemBytes, snapshot.matchingBytes)
        }
        return ScanProgressSnapshot(
            filesChecked: snapshot.filesChecked,
            bytesScanned: snapshot.bytesScanned,
            elapsedSeconds: snapshot.elapsedSeconds,
            currentPath: isRunning ? (currentPath ?? snapshot.currentPath) : "",
            isRunning: isRunning,
            matchingCount: reconciledCount,
            matchingBytes: reconciledBytes
        )
    }

    nonisolated static func matchesLargeFileCategory(_ item: LargeFileItem, category: String) -> Bool {
        switch category {
        case "all", "":
            return true
        case "video":
            let ext = URL(fileURLWithPath: item.path).pathExtension.lowercased()
            let exts: Set<String> = ["mp4", "mov", "mkv", "avi", "m4v", "webm", "wmv", "flv", "ts", "m2ts", "mpg", "mpeg", "prores", "r3d", "braw", "mxf"]
            if exts.contains(ext) { return true }
            let k = item.kind.lowercased()
            return k.contains("video") || k.contains("movie")
        case "archives":
            let ext = URL(fileURLWithPath: item.path).pathExtension.lowercased()
            let exts: Set<String> = ["zip", "tar", "gz", "tgz", "bz2", "xz", "7z", "rar", "zst", "lz4", "xip", "cab", "cpio", "tbz2", "txz"]
            if exts.contains(ext) { return true }
            return item.kind.lowercased().contains("archive")
        case "images":
            let ext = URL(fileURLWithPath: item.path).pathExtension.lowercased()
            let exts: Set<String> = ["dmg", "iso", "img", "sparseimage", "sparsebundle", "vhd", "vhdx", "vmdk", "vdi", "qcow2", "raw", "cdr", "toast", "ipsw", "utm"]
            if exts.contains(ext) { return true }
            return item.kind.lowercased().contains("disk image")
        case "models":
            let ext = URL(fileURLWithPath: item.path).pathExtension.lowercased()
            let exts: Set<String> = ["gguf", "ggml", "safetensors", "bin", "pt", "pth", "ckpt", "onnx", "mlmodel", "mlpackage", "mlmodelc", "weights", "h5", "pb", "tflite", "mlx", "npz"]
            if exts.contains(ext) { return true }
            let lowerPath = item.path.lowercased()
            return lowerPath.contains("/.ollama/models/")
                || lowerPath.contains("/ollama/models/")
                || lowerPath.contains("/huggingface/hub/")
                || lowerPath.contains("/.cache/huggingface/")
                || lowerPath.contains("/.lmstudio/models/")
                || lowerPath.contains("/lm-studio/models/")
                || lowerPath.contains("/mlx-community/")
        case "packages":
            let ext = URL(fileURLWithPath: item.path).pathExtension.lowercased()
            let exts: Set<String> = ["pkg", "mpkg", "app", "xcarchive", "framework", "bundle", "kext", "plugin", "photoslibrary", "fcpbundle", "logicx", "vmwarevm", "pvm", "deb", "rpm", "ipa", "apk"]
            if exts.contains(ext) { return true }
            let k = item.kind.lowercased()
            return k.contains("package") || k.contains("application") || k.contains("bundle") || k.contains("installer")
        default:
            return true
        }
    }

    nonisolated static func effectiveExcludedPaths(_ entries: [String], forRoot rootPath: String) -> [String] {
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

    nonisolated static func isPathExcluded(_ path: String, excludedEntries: [String]) -> Bool {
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

    nonisolated private static func enrichStartupItems(_ items: [StartupAgentCard]) -> [StartupAgentCard] {
        let runningByLabel = readLaunchctlRunningMap()
        let disabledOverrides = readLaunchctlDisabledMap()

        return items.map { item in
            var programPath = ""
            var runAtLoad = false
            var keepAlive = false
            var plistDisabled: Bool? = nil

            if let data = try? Data(contentsOf: URL(fileURLWithPath: item.id)),
               let rawPlist = try? PropertyListSerialization.propertyList(from: data, format: nil),
               let dict = rawPlist as? [String: Any] {
                if let prog = dict["Program"] as? String, !prog.isEmpty {
                    programPath = prog
                } else if let args = dict["ProgramArguments"] as? [String], let first = args.first, !first.isEmpty {
                    programPath = first
                }
                if let ral = dict["RunAtLoad"] as? Bool {
                    runAtLoad = ral
                }
                if let ka = dict["KeepAlive"] as? Bool {
                    keepAlive = ka
                } else if let kaDict = dict["KeepAlive"] as? [String: Any], !kaDict.isEmpty {
                    keepAlive = true
                }
                if let dis = dict["Disabled"] as? Bool {
                    plistDisabled = dis
                }
            }

            let launchdDisabled = disabledOverrides[item.name]
            let isDisabled = launchdDisabled ?? plistDisabled ?? !item.enabled
            let finalEnabled = !isDisabled

            let runtimeEntry = runningByLabel[item.name]
            let isLoaded = runtimeEntry != nil
            let pid = runtimeEntry ?? nil
            let isRunning = (pid != nil)

            var detailParts: [String] = []
            if !programPath.isEmpty {
                detailParts.append(URL(fileURLWithPath: programPath).lastPathComponent)
            }
            if runAtLoad {
                detailParts.append("At Login")
            } else if keepAlive {
                detailParts.append("Keep Alive")
            } else {
                detailParts.append("On Demand")
            }
            if let pid {
                detailParts.append("Running (PID \(pid))")
            } else if !finalEnabled {
                detailParts.append("Disabled")
            } else if isLoaded {
                detailParts.append("Loaded")
            }

            let summary = detailParts.isEmpty ? item.detail : detailParts.joined(separator: " · ")
            return StartupAgentCard(
                id: item.id,
                name: item.name,
                detail: summary,
                stage: item.stage,
                enabled: finalEnabled,
                isProtected: item.isProtected,
                program: programPath,
                runAtLoad: runAtLoad,
                isRunning: isRunning,
                pid: pid
            )
        }
    }

    nonisolated private static func readLaunchctlRunningMap() -> [String: Int?] {
        let out = runReadOnlyCommand("/bin/launchctl", ["list"])
        var map: [String: Int?] = [:]
        for line in out.split(whereSeparator: \.isNewline).dropFirst() {
            let cols = line.split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false)
            guard cols.count == 3 else { continue }
            let pidField = cols[0].trimmingCharacters(in: .whitespaces)
            let label = String(cols[2]).trimmingCharacters(in: .whitespaces)
            guard !label.isEmpty else { continue }
            let pid = Int(pidField)
            map[label] = pid
        }
        return map
    }

    nonisolated private static func readLaunchctlDisabledMap() -> [String: Bool] {
        let uid = getuid()
        let out = runReadOnlyCommand("/bin/launchctl", ["print-disabled", "gui/\(uid)"])
        var map: [String: Bool] = [:]
        for line in out.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("\""), let arrowRange = trimmed.range(of: "\" => ") else { continue }
            let labelStart = trimmed.index(after: trimmed.startIndex)
            let label = String(trimmed[labelStart..<arrowRange.lowerBound])
            let state = trimmed[arrowRange.upperBound...].trimmingCharacters(in: .whitespaces).lowercased()
            if state == "disabled" || state == "true" {
                map[label] = true
            } else if state == "enabled" || state == "false" {
                map[label] = false
            }
        }
        return map
    }

    nonisolated private static func runReadOnlyCommand(_ exe: String, _ args: [String]) -> String {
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

    nonisolated private static func discoverCleanupTargets(
        for strataList: [StrataScanResult],
        previousEnabled: [String: Bool],
        ruleCatalog: [CleanupRuleDescriptor],
        maxConcurrency: Int,
        onStratumReady: @escaping @Sendable (String, [CleanupTargetItem]) -> Void
    ) async -> [String: [CleanupTargetItem]] {
        let limit = max(1, min(maxConcurrency, 6))
        var result: [String: [CleanupTargetItem]] = [:]

        for stratum in strataList {
            if Task.isCancelled { break }
            let policy = stratumTargetPolicy(for: stratum.id)
            let candidates = targetCandidates(for: stratum)
            if candidates.isEmpty {
                result[stratum.id] = []
                onStratumReady(stratum.id, [])
                continue
            }

            var items: [CleanupTargetItem] = []
            await withTaskGroup(of: CleanupTargetItem?.self) { group in
                var nextIndex = 0
                let initial = min(limit, candidates.count)

                while nextIndex < initial {
                    let c = candidates[nextIndex]
                    nextIndex += 1
                    group.addTask(priority: .utility) {
                        await measureCleanupTarget(candidate: c, previousEnabled: previousEnabled, ruleCatalog: ruleCatalog)
                    }
                }

                for await measured in group {
                    if let measured { items.append(measured) }
                    if Task.isCancelled {
                        group.cancelAll()
                        break
                    }
                    if nextIndex < candidates.count {
                        let c = candidates[nextIndex]
                        nextIndex += 1
                        group.addTask(priority: .utility) {
                            await measureCleanupTarget(candidate: c, previousEnabled: previousEnabled, ruleCatalog: ruleCatalog)
                        }
                    }
                }
            }

            if Task.isCancelled { break }
            items.sort { lhs, rhs in
                if lhs.bytes != rhs.bytes { return lhs.bytes > rhs.bytes }
                return lhs.label.localizedCaseInsensitiveCompare(rhs.label) == .orderedAscending
            }

            // Apply per-stratum minimum threshold (falling back to all non-zero if threshold filters everything)
            let filtered = items.filter { $0.bytes >= policy.minBytes }
            let chosen = filtered.isEmpty ? items : filtered
            let capped = Array(chosen.prefix(policy.maxItems))
            result[stratum.id] = capped
            onStratumReady(stratum.id, capped)
        }

        return result
    }

    private struct StratumTargetPolicy: Sendable {
        let minBytes: Int64
        let maxItems: Int
    }

    nonisolated private static func stratumTargetPolicy(for stratumId: String) -> StratumTargetPolicy {
        switch stratumId {
        case "dev_caches":
            // Exact distinct developer cache roots (no artificial cap hiding known dev tools)
            return StratumTargetPolicy(minBytes: 1, maxItems: 12)
        case "sys_caches":
            // Top substantial ~/Library/Caches/* consumers (>= 10 MB)
            return StratumTargetPolicy(minBytes: 10_000_000, maxItems: 12)
        case "logs":
            // DiagnosticReports + top ~/Library/Logs/* consumers (>= 100 KB)
            return StratumTargetPolicy(minBytes: 100_000, maxItems: 8)
        case "trash":
            // Stale ~/Downloads installers (>= 5 MB) + ~/.Trash
            return StratumTargetPolicy(minBytes: 5_000_000, maxItems: 10)
        default:
            return StratumTargetPolicy(minBytes: 1, maxItems: 10)
        }
    }

    private struct CleanupTargetCandidate: Sendable {
        let label: String
        let path: String
        let defaultEnabled: Bool
    }

    nonisolated private static func targetCandidates(for stratum: StrataScanResult) -> [CleanupTargetCandidate] {
        let fm = FileManager.default
        let home = NSHomeDirectory()
        var out: [CleanupTargetCandidate] = []
        var seen = Set<String>()

        func appendCandidate(label: String, path: String, defaultEnabled: Bool) {
            let std = URL(fileURLWithPath: path).standardizedFileURL.path
            guard seen.insert(std).inserted, fm.fileExists(atPath: std), !SafetyGuard.isProtectedPath(std) else { return }
            out.append(CleanupTargetCandidate(label: label, path: std, defaultEnabled: defaultEnabled))
        }

        switch stratum.id {
        case "dev_caches":
            let knownLabels: [(String, String)] = [
                ("\(home)/Library/Developer/Xcode/DerivedData", "Xcode DerivedData"),
                ("\(home)/Library/Developer/Xcode/Archives", "Xcode Archives"),
                ("\(home)/Library/Developer/CoreSimulator/Caches", "CoreSimulator Caches"),
                ("\(home)/.cargo/registry/cache", "Cargo Registry Cache"),
                ("\(home)/.npm/_cacache", "npm Cache"),
                ("\(home)/.cache", "Tool & ML Caches (~/.cache)"),
                ("\(home)/Library/Caches/Homebrew", "Homebrew Cache"),
                ("\(home)/Library/pnpm/store", "pnpm Store"),
            ]
            for (path, label) in knownLabels {
                appendCandidate(label: label, path: path, defaultEnabled: true)
            }

        case "sys_caches":
            let cachesDir = "\(home)/Library/Caches"
            if let children = try? fm.contentsOfDirectory(atPath: cachesDir) {
                for child in children.sorted() where child != "Homebrew" && !child.hasPrefix(".") {
                    let full = "\(cachesDir)/\(child)"
                    appendCandidate(label: child, path: full, defaultEnabled: true)
                }
            }

        case "logs":
            let diagDir = "\(home)/Library/Logs/DiagnosticReports"
            appendCandidate(label: "Diagnostic & Crash Reports", path: diagDir, defaultEnabled: true)
            let logsDir = "\(home)/Library/Logs"
            if let children = try? fm.contentsOfDirectory(atPath: logsDir) {
                for child in children.sorted() where child != "DiagnosticReports" && !child.hasPrefix(".") {
                    let full = "\(logsDir)/\(child)"
                    appendCandidate(label: child, path: full, defaultEnabled: true)
                }
            }

        case "trash":
            let trashDir = "\(home)/.Trash"
            if let trashEntries = try? fm.contentsOfDirectory(atPath: trashDir), !trashEntries.isEmpty {
                appendCandidate(label: "Trash Bin (~/.Trash)", path: trashDir, defaultEnabled: false)
            }
            let downloadsDir = "\(home)/Downloads"
            let installerExts: Set<String> = ["dmg", "pkg", "zip", "xip", "iso", "tgz", "gz", "bz2", "xz"]
            if let children = try? fm.contentsOfDirectory(atPath: downloadsDir) {
                for child in children.sorted() where !child.hasPrefix(".") {
                    let ext = URL(fileURLWithPath: child).pathExtension.lowercased()
                    guard installerExts.contains(ext) else { continue }
                    let full = "\(downloadsDir)/\(child)"
                    appendCandidate(label: "Downloads · \(child)", path: full, defaultEnabled: true)
                }
            }

        default:
            for path in stratum.paths {
                let name = URL(fileURLWithPath: path).lastPathComponent
                appendCandidate(label: name, path: path, defaultEnabled: true)
            }
        }

        return out
    }

    nonisolated private static func matchCatalogRule(
        forPath path: String,
        catalog: [CleanupRuleDescriptor]
    ) -> CleanupRuleDescriptor? {
        guard !catalog.isEmpty else { return nil }
        let stdTarget = URL(fileURLWithPath: path).standardizedFileURL.path
        for rule in catalog {
            for rulePath in rule.paths {
                let stdRule = URL(fileURLWithPath: rulePath).standardizedFileURL.path
                if stdTarget == stdRule
                    || stdTarget.hasPrefix(stdRule + "/")
                    || stdRule.hasPrefix(stdTarget + "/") {
                    return rule
                }
            }
        }
        return nil
    }

    nonisolated private static func measureCleanupTarget(
        candidate: CleanupTargetCandidate,
        previousEnabled: [String: Bool],
        ruleCatalog: [CleanupRuleDescriptor]
    ) async -> CleanupTargetItem? {
        if Task.isCancelled { return nil }
        let (bytes, files) = await LiveSystemEngine.shared.measureDirectoryAllocated(atPath: candidate.path)
        if Task.isCancelled || bytes <= 0 { return nil }
        let enabled = previousEnabled[candidate.path] ?? candidate.defaultEnabled
        let matched = matchCatalogRule(forPath: candidate.path, catalog: ruleCatalog)
        return CleanupTargetItem(
            id: candidate.path,
            label: candidate.label,
            path: candidate.path,
            bytes: bytes,
            fileCount: files,
            enabled: enabled,
            ruleId: matched?.id,
            riskLabel: matched?.risk.displayLabel,
            ruleDescription: matched?.description
        )
    }

    static func pillarFor(_ screen: String) -> String {
        switch screen {
        case "storage_cleanup", "storage_sunburst": return "storage"
        case "files_large", "files_duplicates": return "files"
        case "system_processes", "system_apps", "system_startup", "system_health": return "system"
        case "activity_history": return "activity"
        case "ai_core": return "ai"
        default: return "settings"
        }
    }
}

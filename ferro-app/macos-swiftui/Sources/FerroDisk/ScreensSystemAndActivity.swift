import AppKit
import SwiftUI

// MARK: - Screen 06: System -> Processes (Isolated Subviews for Zero Layout Thrash)

struct TelemetryDeckScreen: View {
    @Environment(\.uiTheme) private var theme
    let model: FerroAppModel
    @State private var selectedPid: Int? = nil
    @State private var query: String = ""
    @State private var userOnly: Bool = false

    private static let viewModeOptions: [ThemedMenuOption<Bool>] = [
        ThemedMenuOption(value: false, label: "Flat"),
        ThemedMenuOption(value: true, label: "Tree"),
    ]

    private static let scopeOptions: [ThemedMenuOption<Bool>] = [
        ThemedMenuOption(value: false, label: "All"),
        ThemedMenuOption(value: true, label: "User"),
    ]

    var body: some View {
        VStack(spacing: 14) {
            HStack(spacing: 12) {
                CpuOscilloscopeCard(model: model)
                MemoryOscilloscopeCard(model: model)
                ActivityWaveformCard(model: model)
            }
            .frame(height: 126)

            HStack(spacing: 10) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").font(.system(size: 11)).foregroundStyle(theme.textMuted)
                    TextField("Filter processes or PID…", text: $query)
                        .textFieldStyle(.plain)
                        .font(theme.bodyFont(12.5))
                        .foregroundStyle(theme.textPrimary)
                    if !query.isEmpty {
                        Button { query = "" } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(theme.textMuted)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 10).padding(.vertical, 6)
                .background(RoundedRectangle(cornerRadius: theme.radiusSm).fill(theme.surface))
                .overlay(RoundedRectangle(cornerRadius: theme.radiusSm).strokeBorder(theme.panelBorder, lineWidth: 1))
                .frame(width: 240)

                ThemedSegmentedControl(
                    selection: model.procTreeView,
                    options: Self.viewModeOptions
                ) { wantsTree in
                    if wantsTree != model.procTreeView {
                        model.toggle("proc_tree_view")
                    }
                }

                ThemedSegmentedControl(
                    selection: userOnly,
                    options: Self.scopeOptions
                ) { userOnly = $0 }

                Spacer()
                Text("\(model.processes.count) live · \(model.updateIntervalMs >= 1000 ? "\(model.updateIntervalMs / 1000)s" : "\(model.updateIntervalMs)ms")")
                    .font(theme.monoFont(11)).foregroundStyle(theme.textMuted)
                SecondaryActionButton(
                    title: model.telemetryPaused ? "Resume" : "Pause",
                    icon: model.telemetryPaused ? "play.fill" : "pause.fill"
                ) {
                    model.telemetryPaused.toggle()
                }
            }

            ProcessStreamSplitView(
                model: model,
                query: query,
                userOnly: userOnly,
                selectedPid: $selectedPid
            )
        }
        .padding(18)
    }
}

private struct CpuCoreTrackShape: Shape {
    let count: Int

    func path(in rect: CGRect) -> Path {
        guard count > 0, rect.width > 0, rect.height > 0 else { return Path() }
        let spacing: CGFloat = 3
        let barWidth = max(2, (rect.width - spacing * CGFloat(max(0, count - 1))) / CGFloat(count))
        var path = Path()
        for idx in 0..<count {
            let x = rect.minX + CGFloat(idx) * (barWidth + spacing)
            path.addRoundedRect(in: CGRect(x: x, y: rect.minY, width: barWidth, height: rect.height), cornerSize: CGSize(width: 2, height: 2))
        }
        return path
    }
}

private struct CpuCoreBarsShape: Shape {
    let loads: [Double]
    let hotOnly: Bool

    func path(in rect: CGRect) -> Path {
        guard !loads.isEmpty, rect.width > 0, rect.height > 0 else { return Path() }
        let spacing: CGFloat = 3
        let barWidth = max(2, (rect.width - spacing * CGFloat(max(0, loads.count - 1))) / CGFloat(loads.count))
        var path = Path()
        for (idx, load) in loads.enumerated() {
            let isHot = load > 0.65
            guard isHot == hotOnly else { continue }
            let x = rect.minX + CGFloat(idx) * (barWidth + spacing)
            let barH = max(3, min(rect.height, CGFloat(load) * rect.height))
            let barRect = CGRect(x: x, y: rect.maxY - barH, width: barWidth, height: barH)
            path.addRoundedRect(in: barRect, cornerSize: CGSize(width: 2, height: 2))
        }
        return path
    }
}

private struct CpuOscilloscopeCard: View {
    @Environment(\.uiTheme) private var theme
    let model: FerroAppModel

    var body: some View {
        SurfacePanel(padding: 14) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("CPU LOAD · \(model.coreLoads.count) CORES").font(theme.monoFont(10.5)).foregroundStyle(theme.textMuted)
                    Spacer()
                    Circle().fill(model.telemetryPaused ? theme.textMuted : theme.accent).frame(width: 6, height: 6)
                }
                Text(String(format: "%.1f%%", model.cpuPercent))
                    .font(theme.numericFont(24, weight: .bold))
                    .foregroundStyle(theme.textPrimary)
                ZStack {
                    CpuCoreTrackShape(count: model.coreLoads.count)
                        .fill(theme.meterTrack)
                    CpuCoreBarsShape(loads: model.coreLoads, hotOnly: false)
                        .fill(theme.borderStrong)
                    CpuCoreBarsShape(loads: model.coreLoads, hotOnly: true)
                        .fill(theme.accent)
                }
                .frame(height: 30)
            }
        }
    }
}

private struct MemoryOscilloscopeCard: View {
    @Environment(\.uiTheme) private var theme
    let model: FerroAppModel

    var body: some View {
        let frac = model.memTotalGB > 0 ? min(1.0, model.memUsedGB / model.memTotalGB) : 0
        SurfacePanel(padding: 14) {
            VStack(alignment: .leading, spacing: 8) {
                Text("MEMORY").font(theme.monoFont(10.5)).foregroundStyle(theme.textMuted)
                Text(String(format: "%.1f / %.0f GB", model.memUsedGB, model.memTotalGB))
                    .font(theme.numericFont(24, weight: .bold))
                    .foregroundStyle(theme.textPrimary)
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(theme.meterTrack)
                        Capsule()
                            .fill(frac > 0.85 ? theme.accent : theme.borderStrong)
                            .frame(width: geo.size.width * CGFloat(frac))
                    }
                }
                .frame(height: 10)
                Text("SWAP: \(model.formatMB(model.swapUsedMB)) · \(String(format: "%.0f%%", frac * 100)) USED")
                    .font(theme.monoFont(10.5)).foregroundStyle(theme.textMuted)
            }
        }
    }
}

private struct ActivityWaveformCard: View {
    @Environment(\.uiTheme) private var theme
    let model: FerroAppModel

    var body: some View {
        SurfacePanel(padding: 14) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("ACTIVITY WAVEFORM").font(theme.monoFont(10.5)).foregroundStyle(theme.textMuted)
                    Spacer()
                    Text(model.telemetryPaused ? "PAUSED" : "LIVE")
                        .font(theme.monoFont(9.5, weight: .medium))
                        .foregroundStyle(model.telemetryPaused ? theme.textMuted : theme.accent)
                }
                Text(String(format: "%.1f MB/s", model.diskIoMBs))
                    .font(theme.numericFont(24, weight: .bold))
                    .foregroundStyle(theme.textPrimary)

                WaveformVectorView(points: model.ioHistory)
            }
        }
    }
}

private func computeWaveformPoints(_ points: [Double], in rect: CGRect) -> [CGPoint] {
    guard points.count >= 2, rect.width > 0, rect.height > 0 else { return [] }
    let maxV = max(30.0, (points.max() ?? 30.0) * 1.18)
    let stepX = rect.width / CGFloat(max(1, points.count - 1))
    var cgPts: [CGPoint] = []
    cgPts.reserveCapacity(points.count)
    for (i, v) in points.enumerated() {
        let x = rect.minX + CGFloat(i) * stepX
        let norm = min(1.0, max(0.04, v / maxV))
        let y = rect.minY + rect.height * (1.0 - CGFloat(norm))
        cgPts.append(CGPoint(x: x, y: y))
    }
    return cgPts
}

private func buildWaveformLinePath(_ cgPts: [CGPoint]) -> Path {
    var linePath = Path()
    guard !cgPts.isEmpty else { return linePath }
    linePath.move(to: cgPts[0])
    for i in 1..<cgPts.count {
        let prev = cgPts[i - 1]
        let curr = cgPts[i]
        let mid = CGPoint(x: (prev.x + curr.x) * 0.5, y: (prev.y + curr.y) * 0.5)
        linePath.addQuadCurve(to: mid, control: prev)
    }
    if let last = cgPts.last { linePath.addLine(to: last) }
    return linePath
}

private struct WaveformLineShape: Shape {
    let points: [Double]

    func path(in rect: CGRect) -> Path {
        buildWaveformLinePath(computeWaveformPoints(points, in: rect))
    }
}

private struct WaveformFillShape: Shape {
    let points: [Double]

    func path(in rect: CGRect) -> Path {
        let cgPts = computeWaveformPoints(points, in: rect)
        guard let first = cgPts.first, let last = cgPts.last else { return Path() }
        var fillPath = buildWaveformLinePath(cgPts)
        fillPath.addLine(to: CGPoint(x: last.x, y: rect.maxY))
        fillPath.addLine(to: CGPoint(x: first.x, y: rect.maxY))
        fillPath.closeSubpath()
        return fillPath
    }
}

private struct WaveformTailDotShape: Shape {
    let points: [Double]

    func path(in rect: CGRect) -> Path {
        let cgPts = computeWaveformPoints(points, in: rect)
        guard let tail = cgPts.last else { return Path() }
        let dotX = min(rect.maxX - 3, tail.x)
        return Path(ellipseIn: CGRect(x: dotX - 3, y: tail.y - 3, width: 6, height: 6))
    }
}

private struct WaveformVectorView: View {
    @Environment(\.uiTheme) private var theme
    let points: [Double]

    var body: some View {
        ZStack {
            WaveformFillShape(points: points)
                .fill(
                    LinearGradient(
                        colors: [theme.accent.opacity(0.28), theme.accent.opacity(0.0)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
            WaveformLineShape(points: points)
                .stroke(theme.accent, style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
            WaveformTailDotShape(points: points)
                .fill(theme.accent)
        }
        .frame(height: 30)
        .clipped()
    }
}

private enum ProcessSortColumn: String, CaseIterable {
    case name = "PROCESS"
    case pid = "PID"
    case cpu = "CPU"
    case mem = "MEM"
    case io = "I/O"
}

private struct ProcessDisplayEntry: Identifiable, Equatable, Sendable {
    let process: LiveProcessRow
    let depth: Int
    let siblingCount: Int
    let groupKey: String?
    let isCollapsed: Bool
    var id: Int { process.id }
}

private struct ProcessRowView: View, Equatable {
    let entry: ProcessDisplayEntry
    let active: Bool
    let cpuPeak: Double
    let memText: String
    let searchQuery: String
    let theme: UiThemeStyle
    let onSelect: () -> Void
    let onToggleGroup: (() -> Void)?

    nonisolated static func == (lhs: ProcessRowView, rhs: ProcessRowView) -> Bool {
        lhs.entry == rhs.entry
            && lhs.active == rhs.active
            && abs(lhs.cpuPeak - rhs.cpuPeak) < 0.5
            && lhs.memText == rhs.memText
            && lhs.searchQuery == rhs.searchQuery
            && lhs.theme == rhs.theme
    }

    private func highlightedName(_ name: String) -> AttributedString {
        var attr = AttributedString(name)
        guard !searchQuery.isEmpty,
              let range = attr.range(of: searchQuery, options: [.caseInsensitive, .diacriticInsensitive]) else {
            return attr
        }
        attr[range].foregroundColor = theme.accent
        attr[range].font = theme.bodyFont(12.5, weight: .bold)
        return attr
    }

    var body: some View {
        let p = entry.process
        let cpuFraction = min(1.0, max(0.0, p.cpu / max(1.0, cpuPeak)))

        Button(action: onSelect) {
            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    if entry.depth > 0 {
                        HStack(spacing: 4) {
                            Rectangle()
                                .fill(theme.borderStrong)
                                .frame(width: 1.5, height: 14)
                            Rectangle()
                                .fill(theme.borderStrong)
                                .frame(width: 6, height: 1.5)
                        }
                        .padding(.leading, 8)
                    } else if entry.siblingCount > 0, let toggle = onToggleGroup, let key = entry.groupKey {
                        Button(action: toggle) {
                            Image(systemName: entry.isCollapsed ? "chevron.right" : "chevron.down")
                                .font(.system(size: 8.5, weight: .semibold))
                                .foregroundStyle(theme.textMuted)
                                .frame(width: 14, height: 16)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help(entry.isCollapsed
                            ? "Expand \(entry.siblingCount) grouped processes in \(key)"
                            : "Collapse \(entry.siblingCount) grouped processes in \(key)")
                    }
                    Text(highlightedName(p.name))
                        .font(theme.bodyFont(12.5, weight: entry.depth == 0 ? .medium : .regular))
                        .foregroundStyle(entry.depth == 0 ? theme.textPrimary : theme.textSecondary)
                        .lineLimit(1)
                    if entry.siblingCount > 0 {
                        Text("+\(entry.siblingCount)")
                            .font(theme.monoFont(10))
                            .foregroundStyle(theme.textMuted)
                            .help("\(entry.siblingCount) related helper processes grouped under \(entry.groupKey ?? p.name)")
                    } else if p.isProtected {
                        Text("Protected")
                            .font(theme.monoFont(10))
                            .foregroundStyle(theme.textMuted)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(RoundedRectangle(cornerRadius: max(3, theme.radiusSm - 2)).fill(theme.isDark ? theme.canvas : theme.elevated))
                    }
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Text("\(p.id)")
                    .font(theme.monoFont(11.5))
                    .foregroundStyle(theme.textSecondary)
                    .frame(width: 56, alignment: .trailing)

                Text(String(format: "%.1f%%", p.cpu))
                    .font(theme.monoFont(11.5, weight: p.cpu >= 25 ? .semibold : .regular))
                    .foregroundStyle(p.cpu >= 50 ? theme.accent : theme.textPrimary)
                    .frame(width: 64, alignment: .trailing)

                Text(memText)
                    .font(theme.monoFont(11.5))
                    .foregroundStyle(theme.textSecondary)
                    .frame(width: 78, alignment: .trailing)

                Text(p.ioMBs >= 0.05 ? String(format: "%.1f MB/s", p.ioMBs) : "—")
                    .font(theme.monoFont(11.5))
                    .foregroundStyle(p.ioMBs >= 1.0 ? theme.textPrimary : theme.textMuted)
                    .frame(width: 78, alignment: .trailing)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background {
                ZStack(alignment: .leading) {
                    if active {
                        RoundedRectangle(cornerRadius: theme.radiusSm, style: .continuous)
                            .fill(theme.elevated.opacity(0.85))
                    }
                    if cpuFraction > 0.005 {
                        let fillOpacity = active ? (theme.isDark ? 0.22 : 0.16) : (p.cpu >= 40 ? 0.16 : 0.08)
                        ProportionalBarShape(fraction: cpuFraction, minWidth: 4, cornerRadius: theme.radiusSm)
                            .fill(theme.accent.opacity(fillOpacity))
                    }
                }
            }
            .overlay(
                RoundedRectangle(cornerRadius: theme.radiusSm, style: .continuous)
                    .strokeBorder(active ? theme.accent : Color.clear, lineWidth: theme.isHighContrast ? 1.5 : 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: theme.radiusSm, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}

private struct ProcessStreamSplitView: View {
    @Environment(\.uiTheme) private var theme
    let model: FerroAppModel
    let query: String
    let userOnly: Bool
    @Binding var selectedPid: Int?
    @State private var sortColumn: ProcessSortColumn = .cpu
    @State private var sortAscending: Bool = false
    @State private var collapsedTreeGroups: Set<String> = []

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var sortedProcesses: [LiveProcessRow] {
        let q = trimmedQuery.lowercased()
        let base = model.processes.filter { proc in
            if userOnly && proc.isProtected { return false }
            if q.isEmpty { return true }
            return proc.name.lowercased().contains(q) || "\(proc.id)".contains(q)
        }

        return base.sorted { lhs, rhs in
            let ordered: Bool
            switch sortColumn {
            case .name:
                let cmp = lhs.name.localizedCaseInsensitiveCompare(rhs.name)
                if cmp == .orderedSame { return lhs.id < rhs.id }
                ordered = (cmp == .orderedAscending)
            case .pid:
                ordered = lhs.id < rhs.id
            case .cpu:
                if lhs.cpu == rhs.cpu { return lhs.id < rhs.id }
                ordered = lhs.cpu < rhs.cpu
            case .mem:
                if lhs.memMB == rhs.memMB { return lhs.id < rhs.id }
                ordered = lhs.memMB < rhs.memMB
            case .io:
                if lhs.ioMBs == rhs.ioMBs { return lhs.id < rhs.id }
                ordered = lhs.ioMBs < rhs.ioMBs
            }
            return sortAscending ? ordered : !ordered
        }
    }

    private static func appBundleGroupName(for path: String) -> String? {
        guard let range = path.range(of: ".app/") else { return nil }
        let prefix = String(path[..<range.lowerBound])
        let leaf = URL(fileURLWithPath: prefix).lastPathComponent
        return leaf.isEmpty ? nil : leaf
    }

    private var displayEntries: [ProcessDisplayEntry] {
        let flat = sortedProcesses
        guard model.procTreeView else {
            return flat.map { ProcessDisplayEntry(process: $0, depth: 0, siblingCount: 0, groupKey: nil, isCollapsed: false) }
        }

        var grouped: [String: [LiveProcessRow]] = [:]
        var standalone: [LiveProcessRow] = []
        var orderKeys: [String] = []

        for proc in flat {
            if let bundle = Self.appBundleGroupName(for: proc.path) {
                if grouped[bundle] == nil { orderKeys.append(bundle) }
                grouped[bundle, default: []].append(proc)
            } else {
                standalone.append(proc)
            }
        }

        var entries: [ProcessDisplayEntry] = []
        entries.reserveCapacity(flat.count)
        for key in orderKeys {
            guard var members = grouped[key], !members.isEmpty else { continue }
            let isCollapsed = collapsedTreeGroups.contains(key)
            // Place exact bundle-name parent first if present.
            if let parentIdx = members.firstIndex(where: { $0.name.caseInsensitiveCompare(key) == .orderedSame }) {
                let parent = members.remove(at: parentIdx)
                entries.append(ProcessDisplayEntry(process: parent, depth: 0, siblingCount: members.count, groupKey: members.isEmpty ? nil : key, isCollapsed: isCollapsed))
                if !isCollapsed {
                    for child in members {
                        entries.append(ProcessDisplayEntry(process: child, depth: 1, siblingCount: 0, groupKey: key, isCollapsed: false))
                    }
                }
            } else if members.count > 1 {
                let lead = members.removeFirst()
                entries.append(ProcessDisplayEntry(process: lead, depth: 0, siblingCount: members.count, groupKey: key, isCollapsed: isCollapsed))
                if !isCollapsed {
                    for child in members {
                        entries.append(ProcessDisplayEntry(process: child, depth: 1, siblingCount: 0, groupKey: key, isCollapsed: false))
                    }
                }
            } else {
                entries.append(ProcessDisplayEntry(process: members[0], depth: 0, siblingCount: 0, groupKey: nil, isCollapsed: false))
            }
        }
        for proc in standalone {
            entries.append(ProcessDisplayEntry(process: proc, depth: 0, siblingCount: 0, groupKey: nil, isCollapsed: false))
        }
        return entries
    }

    private func toggleTreeGroup(_ key: String) {
        if collapsedTreeGroups.contains(key) {
            collapsedTreeGroups.remove(key)
        } else {
            collapsedTreeGroups.insert(key)
        }
    }

    private var maxRowCpu: Double {
        max(10.0, sortedProcesses.map(\.cpu).max() ?? 100.0)
    }

    private var selectedProcess: LiveProcessRow? {
        if let pid = selectedPid, let found = sortedProcesses.first(where: { $0.id == pid }) { return found }
        return sortedProcesses.first
    }

    private func toggleSort(_ column: ProcessSortColumn) {
        if sortColumn == column {
            sortAscending.toggle()
        } else {
            sortColumn = column
            sortAscending = (column == .name)
        }
    }

    private func sortHeader(_ column: ProcessSortColumn, alignment: Alignment, width: CGFloat? = nil) -> some View {
        let active = sortColumn == column
        return Button { toggleSort(column) } label: {
            HStack(spacing: 4) {
                if alignment == .trailing { Spacer(minLength: 0) }
                Text(column.rawValue)
                    .font(theme.monoFont(10.5, weight: active ? .semibold : .regular))
                    .foregroundStyle(active ? theme.accent : theme.textMuted)
                if active {
                    Image(systemName: sortAscending ? "chevron.up" : "chevron.down")
                        .font(.system(size: 8.5, weight: .bold))
                        .foregroundStyle(theme.accent)
                }
                if alignment == .leading { Spacer(minLength: 0) }
            }
            .frame(maxWidth: width == nil ? .infinity : nil, alignment: alignment)
            .frame(width: width, alignment: alignment)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    var body: some View {
        let entries = displayEntries
        let cpuPeak = maxRowCpu

        HStack(spacing: 14) {
            SurfacePanel(padding: 12) {
                VStack(spacing: 6) {
                    HStack(spacing: 8) {
                        sortHeader(.name, alignment: .leading)
                        sortHeader(.pid, alignment: .trailing, width: 56)
                        sortHeader(.cpu, alignment: .trailing, width: 64)
                        sortHeader(.mem, alignment: .trailing, width: 78)
                        sortHeader(.io, alignment: .trailing, width: 78)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)

                    Divider().overlay(theme.borderSubtle)

                    ScrollView {
                        LazyVStack(spacing: 4) {
                            let activePid = selectedProcess?.id
                            let q = trimmedQuery
                            ForEach(entries) { entry in
                                ProcessRowView(
                                    entry: entry,
                                    active: entry.process.id == activePid,
                                    cpuPeak: cpuPeak,
                                    memText: model.formatMB(entry.process.memMB),
                                    searchQuery: q,
                                    theme: theme,
                                    onSelect: { selectedPid = entry.process.id },
                                    onToggleGroup: entry.groupKey.map { key in
                                        { toggleTreeGroup(key) }
                                    }
                                )
                                .equatable()
                            }
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity)

            SurfacePanel(elevated: true, padding: 16) {
                if let p = selectedProcess {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(alignment: .top, spacing: 8) {
                            Text(p.name)
                                .font(theme.displayFont(17, weight: .bold))
                                .foregroundStyle(theme.textPrimary)
                                .lineLimit(2)
                                .truncationMode(.middle)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 6)
                            Text("PID \(p.id)")
                                .font(theme.monoFont(11.5))
                                .foregroundStyle(theme.accent)
                                .fixedSize(horizontal: true, vertical: true)
                        }
                        Text(p.path).font(theme.monoFont(11)).foregroundStyle(theme.textMuted).lineLimit(3)
                        Divider().overlay(theme.borderSubtle)
                        HStack {
                            Text("CPU Usage").font(theme.bodyFont(12)).foregroundStyle(theme.textMuted)
                            Spacer()
                            Text(String(format: "%.1f%%", p.cpu)).font(theme.monoFont(12)).foregroundStyle(theme.textPrimary)
                        }
                        HStack {
                            Text("Resident Memory").font(theme.bodyFont(12)).foregroundStyle(theme.textMuted)
                            Spacer()
                            Text(model.formatMB(p.memMB)).font(theme.monoFont(12)).foregroundStyle(theme.textPrimary)
                        }
                        HStack {
                            Text("Disk I/O").font(theme.bodyFont(12)).foregroundStyle(theme.textMuted)
                            Spacer()
                            Text(p.ioMBs >= 0.05 ? String(format: "%.1f MB/s", p.ioMBs) : "0.0 MB/s")
                                .font(theme.monoFont(12)).foregroundStyle(theme.textPrimary)
                        }
                        Spacer()
                        if p.isProtected {
                            HStack(spacing: 6) {
                                Image(systemName: "lock.fill").foregroundStyle(theme.textMuted)
                                Text("System-protected process").font(theme.bodyFont(12)).foregroundStyle(theme.textMuted)
                            }
                        } else {
                            PrimaryActionButton(title: "Send SIGTERM", icon: "xmark.octagon") {
                                model.terminateProcess(p)
                            }
                            .frame(maxWidth: .infinity, alignment: .trailing)
                        }
                    }
                } else {
                    Text("Sampling live processes…").font(theme.bodyFont(13)).foregroundStyle(theme.textMuted)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(width: 310)
        }
    }
}

// MARK: - Screen 07: System -> Apps (Live App Vault + Real Leftover Dissector)

struct AppVaultScreen: View {
    @Environment(\.uiTheme) private var theme
    let model: FerroAppModel
    @State private var selectedAppId: String? = nil
    @State private var query: String = ""
    @State private var confirmUninstall = false

    private static let sortOptions: [ThemedMenuOption<String>] = [
        ThemedMenuOption(value: "largest", label: "Largest"),
        ThemedMenuOption(value: "name", label: "Name"),
        ThemedMenuOption(value: "unused90", label: "Unused 90d+"),
    ]

    private var filteredApps: [InstalledAppRecord] {
        model.filteredApps(matching: query)
    }

    private var selectedApp: InstalledAppRecord? {
        if let id = selectedAppId, let hit = filteredApps.first(where: { $0.id == id }) { return hit }
        return filteredApps.first
    }

    private var maxBytes: Int64 { max(1, model.installedApps.map(\.totalBytes).max() ?? 1) }

    private func footprintSegmentColor(index: Int) -> Color {
        switch index % 5 {
        case 0: return theme.accent
        case 1: return theme.warning
        case 2: return theme.success
        case 3: return theme.borderStrong
        default: return theme.textMuted.opacity(0.75)
        }
    }

    private func shortFootprintLabel(_ raw: String) -> String {
        let lower = raw.lowercased()
        if lower.contains("bundle") { return "App" }
        if lower.contains("support") { return "Support" }
        if lower.contains("cache") { return "Caches" }
        if lower.contains("container") { return "Containers" }
        if lower.contains("log") { return "Logs" }
        if lower.contains("pref") { return "Prefs" }
        return raw
    }

    var body: some View {
        let apps = filteredApps

        VStack(spacing: 12) {
            HStack(spacing: 10) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").font(.system(size: 11)).foregroundStyle(theme.textMuted)
                    TextField("Search installed apps…", text: $query).textFieldStyle(.plain).font(theme.bodyFont(12.5)).foregroundStyle(theme.textPrimary)
                }
                .padding(.horizontal, 10).padding(.vertical, 6)
                .background(RoundedRectangle(cornerRadius: theme.radiusSm).fill(theme.surface))
                .overlay(RoundedRectangle(cornerRadius: theme.radiusSm).strokeBorder(theme.panelBorder, lineWidth: theme.isHighContrast ? 1.5 : 1))
                .frame(width: 240)

                ThemedSegmentedControl(selection: model.appSortMode, options: Self.sortOptions) {
                    model.setAppSortMode($0)
                }

                Spacer()

                if model.isScanningApps && !model.installedApps.isEmpty {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(theme.accent)
                            .frame(width: 6, height: 6)
                        Text("Calculating footprints…")
                            .font(theme.monoFont(11))
                            .foregroundStyle(theme.textMuted)
                    }
                } else if !model.installedApps.isEmpty {
                    Text("\(apps.count) apps")
                        .font(theme.monoFont(11))
                        .foregroundStyle(theme.textMuted)
                }

                SecondaryActionButton(
                    title: model.isScanningApps ? "Stop" : "Rescan /Applications",
                    icon: model.isScanningApps ? "stop.fill" : "arrow.clockwise"
                ) {
                    if model.isScanningApps {
                        model.stopAppIndexing()
                    } else {
                        model.scanApps()
                    }
                }
            }

            HStack(spacing: 16) {
                if model.isScanningApps && model.installedApps.isEmpty {
                    SurfacePanel(padding: 24) {
                        HStack(spacing: 10) {
                            ProgressView().controlSize(.small)
                            Text("Calculating real /Applications + Library footprint sizes in parallel…").font(theme.bodyFont(13)).foregroundStyle(theme.textSecondary)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if apps.isEmpty {
                    SurfacePanel(padding: 24) {
                        VStack(spacing: 10) {
                            Spacer()
                            Text(model.appSortMode == "unused90"
                                ? "No apps unused for 90+ days match your filter."
                                : "No installed apps match \"\(query)\".")
                                .font(theme.bodyFont(13))
                                .foregroundStyle(theme.textSecondary)
                            if model.appSortMode == "unused90" {
                                SecondaryActionButton(title: "Show All Apps") {
                                    model.setAppSortMode("largest")
                                }
                            }
                            Spacer()
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 3), spacing: 12) {
                            ForEach(apps) { app in
                                let active = app.id == selectedApp?.id
                                Button { selectedAppId = app.id } label: {
                                    SurfacePanel(elevated: active, highlighted: active, padding: 14) {
                                        VStack(spacing: 10) {
                                            Image(nsImage: IconCache.icon(forPath: app.path))
                                                .resizable()
                                                .frame(width: 48, height: 48)
                                            Text(app.name)
                                                .font(theme.bodyFont(13, weight: .semibold))
                                                .foregroundStyle(theme.textPrimary)
                                                .lineLimit(1)
                                            GeometryReader { geo in
                                                ZStack(alignment: .leading) {
                                                    Capsule().fill(theme.meterTrack)
                                                    Capsule()
                                                        .fill(active ? theme.accent : theme.borderStrong)
                                                        .frame(width: max(10, geo.size.width * CGFloat(Double(app.totalBytes) / Double(maxBytes))))
                                                }
                                            }
                                            .frame(height: 5)
                                            Text(app.totalBytes == 0 && model.isScanningApps ? "Sizing…" : model.formatBytes(app.totalBytes))
                                                .font(theme.monoFont(11.5))
                                                .foregroundStyle(theme.textSecondary)
                                        }
                                    }
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity)
                }

                SurfacePanel(elevated: true, padding: 18) {
                    VStack(alignment: .leading, spacing: 14) {
                        if let app = selectedApp {
                            HStack(spacing: 12) {
                                Image(nsImage: IconCache.icon(forPath: app.path))
                                    .resizable()
                                    .frame(width: 40, height: 40)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(app.name).font(theme.displayFont(17, weight: .bold)).foregroundStyle(theme.textPrimary).lineLimit(1)
                                    Text(app.bundleId).font(theme.monoFont(11)).foregroundStyle(theme.textMuted).lineLimit(1).truncationMode(.middle)
                                    HStack(spacing: 4) {
                                        Image(systemName: "clock")
                                            .font(.system(size: 9.5))
                                        Text("Last used: \(app.lastUsedLabel)")
                                            .font(theme.bodyFont(11))
                                    }
                                    .foregroundStyle(app.isUnused90Days ? theme.warning : theme.textMuted)
                                }
                                Spacer()
                                Text(app.totalBytes == 0 && model.isScanningApps ? "Sizing…" : model.formatBytes(app.totalBytes))
                                    .font(theme.numericFont(16, weight: .bold))
                                    .foregroundStyle(theme.accent)
                            }

                            Divider().overlay(theme.borderSubtle)

                            // Stacked proportional footprint breakdown bar
                            if !app.footprints.isEmpty && app.totalBytes > 0 {
                                VStack(alignment: .leading, spacing: 7) {
                                    Text("FOOTPRINT BREAKDOWN")
                                        .font(theme.monoFont(10))
                                        .foregroundStyle(theme.textMuted)

                                    GeometryReader { geo in
                                        let totalW = max(1, geo.size.width)
                                        let totalB = Double(max(1, app.totalBytes))
                                        HStack(spacing: 2) {
                                            ForEach(Array(app.footprints.enumerated()), id: \.element.id) { idx, fp in
                                                let segW = max(6, totalW * CGFloat(Double(fp.bytes) / totalB))
                                                RoundedRectangle(cornerRadius: 3, style: .continuous)
                                                    .fill(footprintSegmentColor(index: idx))
                                                    .frame(width: segW)
                                            }
                                        }
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .clipShape(Capsule())
                                    }
                                    .frame(height: 8)

                                    LazyVGrid(
                                        columns: [GridItem(.adaptive(minimum: 84), spacing: 8)],
                                        alignment: .leading,
                                        spacing: 5
                                    ) {
                                        ForEach(Array(app.footprints.prefix(6).enumerated()), id: \.element.id) { idx, fp in
                                            let pct = Int((Double(fp.bytes) / Double(max(1, app.totalBytes)) * 100.0).rounded())
                                            HStack(spacing: 4) {
                                                Circle()
                                                    .fill(footprintSegmentColor(index: idx))
                                                    .frame(width: 6, height: 6)
                                                Text("\(shortFootprintLabel(fp.label)) \(pct)%")
                                                    .font(theme.monoFont(10))
                                                    .foregroundStyle(theme.textSecondary)
                                                    .lineLimit(1)
                                                    .fixedSize(horizontal: true, vertical: false)
                                            }
                                        }
                                    }
                                }
                            }

                            ScrollView {
                                VStack(spacing: 10) {
                                    ForEach(Array(app.footprints.enumerated()), id: \.element.id) { idx, fp in
                                        HStack(spacing: 10) {
                                            Circle()
                                                .fill(footprintSegmentColor(index: idx))
                                                .frame(width: 8, height: 8)
                                            VStack(alignment: .leading, spacing: 2) {
                                                Text(fp.label).font(theme.bodyFont(12.5, weight: .semibold)).foregroundStyle(theme.textPrimary)
                                                Text(fp.path).font(theme.monoFont(10.5)).foregroundStyle(theme.textMuted).lineLimit(1).truncationMode(.middle)
                                            }
                                            Spacer()
                                            Text(model.formatBytes(fp.bytes)).font(theme.monoFont(11.5)).foregroundStyle(theme.textSecondary)
                                        }
                                    }
                                }
                            }

                            HStack {
                                SecondaryActionButton(title: "Reveal Bundle", icon: "folder") {
                                    NSWorkspace.shared.selectFile(app.path, inFileViewerRootedAtPath: "/Applications")
                                }
                                Spacer()
                                PrimaryActionButton(
                                    title: model.isDryRunMode
                                        ? "Preview Uninstall · \(model.formatBytes(app.totalBytes))"
                                        : "Trash App · \(model.formatBytes(app.totalBytes))",
                                    icon: model.isDryRunMode ? "eye" : "trash",
                                    disabled: app.footprints.isEmpty
                                ) {
                                    confirmUninstall = true
                                }
                            }
                            .confirmationDialog(
                                model.isDryRunMode
                                    ? "Run dry-run uninstall preview for \(app.name)?"
                                    : "Move \(app.name) and \(max(0, app.footprints.count - 1)) related folders to Trash?",
                                isPresented: $confirmUninstall
                            ) {
                                if model.isDryRunMode {
                                    Button("Run Dry-Run Preview") {
                                        model.uninstallApp(app, selectedPaths: app.footprints.map(\.path))
                                    }
                                } else {
                                    Button("Move to Trash", role: .destructive) {
                                        model.uninstallApp(app, selectedPaths: app.footprints.map(\.path))
                                    }
                                }
                                Button("Cancel", role: .cancel) {}
                            } message: {
                                Text(
                                    model.isDryRunMode
                                        ? "Dry-Run Only mode is active. No app bundles or Library files will be moved; a preview receipt will be logged in Activity."
                                        : "The app bundle and related Library support files will be moved safely to macOS Trash."
                                )
                            }
                        } else {
                            Spacer()
                            Text("Select an app to inspect its full footprint.")
                                .font(theme.bodyFont(13))
                                .foregroundStyle(theme.textMuted)
                                .frame(maxWidth: .infinity)
                            Spacer()
                            HStack {
                                SecondaryActionButton(title: "Reveal Bundle", icon: "folder", disabled: true) {}
                                Spacer()
                                PrimaryActionButton(
                                    title: model.isDryRunMode ? "Preview Uninstall" : "Trash App",
                                    icon: model.isDryRunMode ? "eye" : "trash",
                                    disabled: true
                                ) {}
                            }
                        }
                    }
                }
                .frame(width: 370)
            }
        }
        .padding(18)
    }
}

// MARK: - Screen 08: System -> Startup (Real LaunchAgents & LaunchDaemons Swimlanes)

struct BootTimelineScreen: View {
    @Environment(\.uiTheme) private var theme
    let model: FerroAppModel

    var body: some View {
        VStack(spacing: 14) {
            SurfacePanel(padding: 16) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Boot & Launch Sequence").font(theme.displayFont(16, weight: .bold)).foregroundStyle(theme.textPrimary)
                        Text("Live inspection of ~/Library/LaunchAgents, /Library/LaunchAgents & /Library/LaunchDaemons")
                            .font(theme.bodyFont(11.5)).foregroundStyle(theme.textMuted)
                    }
                    Spacer()
                    Text("\(model.launchAgents.count) items").font(theme.numericFont(22, weight: .bold)).foregroundStyle(theme.accent)
                    SecondaryActionButton(
                        title: model.isScanningStartup ? "Scanning…" : "Rescan",
                        icon: "arrow.clockwise",
                        disabled: model.isScanningStartup
                    ) { model.scanStartup() }
                }
            }

            HStack(alignment: .top, spacing: 12) {
                swimlane(title: "User LaunchAgents", items: model.launchAgents.filter { $0.stage == "agent" })
                swimlane(title: "Global LaunchAgents", items: model.launchAgents.filter { $0.stage == "login" })
                swimlane(title: "Protected System Daemons", items: model.launchAgents.filter { $0.stage == "protected" })
            }
            .frame(maxHeight: .infinity)
        }
        .padding(18)
    }

    private func swimlane(title: String, items: [StartupAgentCard]) -> some View {
        SurfacePanel(padding: 12) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text(title).font(theme.displayFont(13.5, weight: .bold)).foregroundStyle(theme.textPrimary)
                    Spacer()
                    Text("\(items.count)").font(theme.monoFont(11)).foregroundStyle(theme.textMuted)
                }
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(items) { item in
                            HStack(spacing: 8) {
                                Circle()
                                    .fill(item.isRunning ? theme.success : (item.enabled ? theme.borderStrong : theme.textMuted.opacity(0.45)))
                                    .frame(width: 6, height: 6)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.name)
                                        .font(theme.monoFont(11.5, weight: .medium))
                                        .foregroundStyle(item.enabled ? theme.textPrimary : theme.textMuted)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                    Text(item.detail)
                                        .font(theme.bodyFont(11))
                                        .foregroundStyle(theme.textMuted)
                                        .lineLimit(2)
                                }
                                Spacer(minLength: 6)
                                if item.isProtected {
                                    HStack(spacing: 4) {
                                        Image(systemName: "lock.fill").font(.system(size: 10))
                                        Text("On · Protected").font(theme.monoFont(10))
                                    }
                                    .foregroundStyle(theme.textMuted)
                                } else {
                                    Button {
                                        model.revealStartupItem(item)
                                    } label: {
                                        Image(systemName: "folder").font(.system(size: 12)).foregroundStyle(theme.textSecondary)
                                    }
                                    .buttonStyle(.plain)
                                    .help("Reveal in Finder")
                                }
                            }
                            .padding(10)
                            .background(RoundedRectangle(cornerRadius: theme.radiusSm).fill(theme.isDark ? theme.canvas : theme.elevated.opacity(0.65)))
                            .overlay(RoundedRectangle(cornerRadius: theme.radiusSm).strokeBorder(theme.panelBorder, lineWidth: theme.isHighContrast ? 1.5 : 1))
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity)
    }
}

// MARK: - Screen 09: System -> Health (Real Parallel macOS Diagnostics Matrix)

struct HealthMatrixScreen: View {
    @Environment(\.uiTheme) private var theme
    let model: FerroAppModel

    private var isHealthLoading: Bool {
        model.isCheckingHealth || model.healthTiles.isEmpty
    }

    var body: some View {
        VStack(spacing: 14) {
            SurfacePanel(padding: 16) {
                HStack(spacing: 16) {
                    ZStack {
                        Circle().stroke(theme.meterTrack, lineWidth: theme.isHighContrast ? 6 : 5)
                        if !isHealthLoading {
                            Circle()
                                .trim(from: 0, to: CGFloat(max(0, min(100, model.healthScore))) / 100.0)
                                .stroke(
                                    model.healthScore >= 80 ? theme.success : theme.warning,
                                    style: StrokeStyle(lineWidth: theme.isHighContrast ? 6 : 5, lineCap: .round)
                                )
                                .rotationEffect(.degrees(-90))
                        }
                        Text(isHealthLoading ? "—" : "\(model.healthScore)")
                            .font(theme.numericFont(15, weight: .bold))
                            .foregroundStyle(isHealthLoading ? theme.textMuted : theme.textPrimary)
                    }
                    .frame(width: 48, height: 48)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("System Health").font(theme.displayFont(16, weight: .bold)).foregroundStyle(theme.textPrimary)
                        Text("Live read-only checks for Spotlight, APFS snapshots, FileVault, SSD, and memory").font(theme.bodyFont(12)).foregroundStyle(theme.textMuted)
                    }
                    Spacer()
                    SecondaryActionButton(
                        title: model.isCheckingHealth ? "Checking…" : "Check Again",
                        icon: "arrow.clockwise",
                        disabled: model.isCheckingHealth
                    ) {
                        model.runHealthCheck()
                    }
                }
            }

            if model.healthTiles.isEmpty {
                SurfacePanel(padding: 24) {
                    HStack(spacing: 10) {
                        ProgressView().controlSize(.small)
                        Text("Running live macOS system health checks…").font(theme.bodyFont(13)).foregroundStyle(theme.textSecondary)
                    }
                }
            } else {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 3), spacing: 12) {
                    ForEach(model.healthTiles) { t in
                        SurfacePanel(padding: 16) {
                            VStack(alignment: .leading, spacing: 10) {
                                HStack {
                                    Image(systemName: t.icon).foregroundStyle(theme.textSecondary)
                                    Text(t.title).font(theme.bodyFont(13, weight: .medium)).foregroundStyle(theme.textSecondary)
                                    Spacer()
                                    Circle().fill(t.isOptimal ? theme.success : theme.warning).frame(width: 8, height: 8)
                                }
                                Text(t.value).font(theme.numericFont(23, weight: .bold)).foregroundStyle(theme.textPrimary)
                                HStack {
                                    Text(t.detail).font(theme.bodyFont(11.5)).foregroundStyle(theme.textMuted)
                                    Spacer()
                                    if let act = t.actionLabel {
                                        SecondaryActionButton(title: act, disabled: model.isCheckingHealth) {
                                            model.applyHealthAction(for: t)
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(18)
    }
}

// MARK: - Screen 10: Activity -> Operation History (Real Persistent Audit Ledger)

struct AuditTimelineScreen: View {
    @Environment(\.uiTheme) private var theme
    let model: FerroAppModel
    @State private var selectedId: String? = nil

    private var selectedRecord: OperationRecord? {
        if let id = selectedId, let hit = model.history.first(where: { $0.id == id }) { return hit }
        return model.history.first
    }

    private var totalReclaimed: Int64 { model.history.reduce(0) { $0 + $1.reclaimedBytes } }

    private var thirtyDayTotals: [Int64] {
        let raw = model.historyDailyTotals
        if raw.count == 30 { return raw }
        if raw.count > 30 { return Array(raw.suffix(30)) }
        return Array(repeating: Int64(0), count: max(0, 30 - raw.count)) + raw
    }

    var body: some View {
        let daily = thirtyDayTotals
        let dailyPeak = max(Int64(1), daily.max() ?? 1)
        let activeDays = daily.filter { $0 > 0 }.count

        VStack(spacing: 14) {
            SurfacePanel(padding: 16) {
                HStack(spacing: 18) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(model.formatBytes(totalReclaimed))
                            .font(theme.numericFont(26, weight: .bold))
                            .foregroundStyle(theme.textPrimary)
                        Text("\(model.history.count) verified operations logged")
                            .font(theme.bodyFont(11.5))
                            .foregroundStyle(theme.textMuted)
                    }

                    Spacer(minLength: 12)

                    // Real 30-day reclaimed activity sparkbar
                    VStack(alignment: .leading, spacing: 5) {
                        HStack {
                            Text("LAST 30 DAYS")
                                .font(theme.monoFont(9.5, weight: .medium))
                                .foregroundStyle(theme.textMuted)
                            Spacer()
                            Text(activeDays > 0 ? "\(activeDays)d active" : "No cleanups")
                                .font(theme.monoFont(9.5))
                                .foregroundStyle(activeDays > 0 ? theme.accent : theme.textMuted)
                        }
                        HStack(alignment: .bottom, spacing: 3) {
                            ForEach(Array(daily.enumerated()), id: \.offset) { idx, bytes in
                                let isActive = bytes > 0
                                let barHeight: CGFloat = isActive
                                    ? max(6, CGFloat(Double(bytes) / Double(dailyPeak)) * 28.0)
                                    : 4.0
                                RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                                    .fill(isActive ? theme.accent : theme.borderStrong.opacity(theme.isHighContrast ? 0.8 : 0.45))
                                    .frame(width: 5, height: barHeight)
                                    .help(isActive ? "Day \(idx + 1): \(model.formatBytes(bytes)) reclaimed" : "Day \(idx + 1): 0 B")
                            }
                        }
                        .frame(height: 28, alignment: .bottom)
                    }
                    .frame(width: 240)

                    Spacer(minLength: 12)

                    SecondaryActionButton(
                        title: "Copy JSON Ledger",
                        icon: "doc.on.doc",
                        disabled: model.history.isEmpty
                    ) {
                        if let data = try? JSONEncoder().encode(model.history), let str = String(data: data, encoding: .utf8) {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(str, forType: .string)
                            model.showToast("Copied audit ledger JSON to clipboard")
                        }
                    }
                    .help(model.history.isEmpty ? "No receipts to export yet" : "Copy verified audit ledger JSON to clipboard")

                    SecondaryActionButton(
                        title: "Export File…",
                        icon: "square.and.arrow.up",
                        disabled: model.history.isEmpty
                    ) {
                        model.exportHistoryToFile()
                    }
                    .help(model.history.isEmpty ? "No receipts to export yet" : "Save verified audit ledger as JSON")
                }
            }

            HStack(spacing: 14) {
                SurfacePanel(padding: 14) {
                    if model.history.isEmpty {
                        VStack(spacing: 10) {
                            Spacer()
                            Image(systemName: "clock.arrow.trianglehead.counterclockwise.rotate.90").font(.system(size: 28)).foregroundStyle(theme.textMuted)
                            Text("No operations recorded yet").font(theme.bodyFont(13.5, weight: .semibold)).foregroundStyle(theme.textPrimary)
                            Text("Completed cleanups, dry-run previews, duplicate removals, and app uninstalls appear here with before/after verification.")
                                .font(theme.bodyFont(12))
                                .foregroundStyle(theme.textMuted)
                                .multilineTextAlignment(.center)
                                .frame(maxWidth: 360)
                            SecondaryActionButton(title: "Go to Deep Cleanup", icon: "sparkles") {
                                model.navigate("storage_cleanup")
                            }
                            .padding(.top, 4)
                            Spacer()
                        }
                        .frame(maxWidth: .infinity)
                    } else {
                        ScrollView {
                            LazyVStack(spacing: 0) {
                                ForEach(Array(model.history.enumerated()), id: \.element.id) { idx, op in
                                    let active = op.id == selectedRecord?.id
                                    let isFirst = idx == 0
                                    let isLast = idx == model.history.count - 1

                                    HStack(spacing: 12) {
                                        // Crisp vertical timeline rail connecting milestone dots
                                        VStack(spacing: 0) {
                                            Rectangle()
                                                .fill(isFirst ? Color.clear : theme.borderStrong.opacity(theme.isHighContrast ? 0.95 : 0.65))
                                                .frame(width: 2)
                                                .frame(maxHeight: .infinity)
                                            ZStack {
                                                Circle()
                                                    .fill(theme.surface)
                                                    .frame(width: 14, height: 14)
                                                Circle()
                                                    .fill(active ? theme.accent : (op.status == "Dry Run" ? theme.warning : theme.success))
                                                    .frame(width: 9, height: 9)
                                            }
                                            Rectangle()
                                                .fill(isLast ? Color.clear : theme.borderStrong.opacity(theme.isHighContrast ? 0.95 : 0.65))
                                                .frame(width: 2)
                                                .frame(maxHeight: .infinity)
                                        }
                                        .frame(width: 18)

                                        Button { selectedId = op.id } label: {
                                            HStack {
                                                VStack(alignment: .leading, spacing: 2) {
                                                    Text(op.dateLabel).font(theme.monoFont(11)).foregroundStyle(theme.textMuted)
                                                    Text(op.title).font(theme.bodyFont(13, weight: .semibold)).foregroundStyle(theme.textPrimary)
                                                }
                                                Spacer()
                                                Text(op.reclaimedBytes > 0 ? model.formatBytes(op.reclaimedBytes) : "—")
                                                    .font(theme.numericFont(15, weight: .bold))
                                                    .foregroundStyle(theme.textPrimary)
                                            }
                                            .padding(12)
                                            .background(RoundedRectangle(cornerRadius: theme.radiusSm).fill(active ? theme.elevated : theme.canvas.opacity(0.6)))
                                            .overlay(
                                                RoundedRectangle(cornerRadius: theme.radiusSm)
                                                    .strokeBorder(
                                                        active ? theme.accent : theme.panelBorder,
                                                        lineWidth: active ? (theme.isHighContrast ? 2 : 1.3) : (theme.isHighContrast ? 1.5 : 1)
                                                    )
                                            )
                                        }
                                        .buttonStyle(.plain)
                                        .padding(.vertical, 5)
                                    }
                                    .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity)

                SurfacePanel(elevated: true, padding: 18) {
                    if let cur = selectedRecord {
                        VStack(alignment: .leading, spacing: 14) {
                            HStack {
                                Text(cur.title).font(theme.displayFont(15, weight: .bold)).foregroundStyle(theme.textPrimary)
                                Spacer()
                                Text(cur.status)
                                    .font(theme.monoFont(11))
                                    .foregroundStyle(cur.status == "Dry Run" ? theme.warning : theme.success)
                            }
                            VStack(alignment: .leading, spacing: 4) {
                                Text("FREE SPACE DELTA").font(theme.monoFont(10.5)).foregroundStyle(theme.textMuted)
                                Text("\(model.formatBytes(cur.freeBeforeBytes)) → \(model.formatBytes(cur.freeAfterBytes))")
                                    .font(theme.numericFont(20, weight: .bold))
                                    .foregroundStyle(theme.accent)
                            }
                            .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                            .background(RoundedRectangle(cornerRadius: theme.radiusSm).fill(theme.canvas))
                            .overlay(RoundedRectangle(cornerRadius: theme.radiusSm).strokeBorder(theme.panelBorder, lineWidth: 1))

                            VStack(alignment: .leading, spacing: 4) {
                                Text("Receipt: \(cur.id)").font(theme.monoFont(11.5)).foregroundStyle(theme.textPrimary)
                                Text("Items: \(cur.itemCount) · Scope: \(cur.scope)").font(theme.monoFont(11)).foregroundStyle(theme.textMuted)
                            }
                            .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                            .background(RoundedRectangle(cornerRadius: theme.radiusSm).fill(theme.canvas))
                            .overlay(RoundedRectangle(cornerRadius: theme.radiusSm).strokeBorder(theme.panelBorder, lineWidth: 1))
                            Spacer()
                        }
                    } else {
                        Text("Select an operation to inspect its audit receipt.").font(theme.bodyFont(13)).foregroundStyle(theme.textMuted)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
                .frame(width: 360)
            }
        }
        .padding(18)
    }
}

// MARK: - Screen 11: Settings (5-Tab Native macOS Preferences Sheet — Live Theme Hot-Swap)

private enum PreferencesTab: String, CaseIterable, Identifiable {
    case general
    case scanning
    case safety
    case memory
    case appearance
    case about

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: return "General"
        case .scanning: return "Scanning"
        case .safety: return "Safety"
        case .memory: return "Memory"
        case .appearance: return "Appearance"
        case .about: return "About"
        }
    }

    var icon: String {
        switch self {
        case .general: return "slider.horizontal.3"
        case .scanning: return "magnifyingglass"
        case .safety: return "lock.shield"
        case .memory: return "brain"
        case .appearance: return "paintpalette"
        case .about: return "info.circle"
        }
    }
}

private struct ThemeSwatchSpec: Identifiable, Sendable {
    let id: String
    let name: String
    let bgHex: String
    let surfaceHex: String
    let accentHex: String
    let mutedHex: String
}

struct PreferencesUtilitySheet: View {
    @Environment(\.uiTheme) private var theme
    let model: FerroAppModel
    @State private var activeTab: PreferencesTab = .general
    @State private var newExclusionDraft: String = ""

    private static let themeSwatches: [ThemeSwatchSpec] = [
        ThemeSwatchSpec(id: "ferro", name: "Ferro Dark", bgHex: "#0b0d12", surfaceHex: "#131720", accentHex: "#dc2626", mutedHex: "#7c879b"),
        ThemeSwatchSpec(id: "ferro-light", name: "Ferro Light", bgHex: "#f8fafc", surfaceHex: "#ffffff", accentHex: "#dc2626", mutedHex: "#64748b"),
        ThemeSwatchSpec(id: "obsidian", name: "Obsidian", bgHex: "#0b0f17", surfaceHex: "#121826", accentHex: "#38bdf8", mutedHex: "#7c8ea8"),
        ThemeSwatchSpec(id: "helms", name: "Helms", bgHex: "#090d16", surfaceHex: "#111827", accentHex: "#60a5fa", mutedHex: "#7b8ba6"),
        ThemeSwatchSpec(id: "paper", name: "Paper", bgHex: "#f8fafc", surfaceHex: "#ffffff", accentHex: "#1d4ed8", mutedHex: "#64748b"),
        ThemeSwatchSpec(id: "high-contrast", name: "High Contrast", bgHex: "#000000", surfaceHex: "#0a0a0a", accentHex: "#ffd400", mutedHex: "#cccccc"),
    ]

    private static let intervalOptions: [ThemedMenuOption<Int>] = [
        ThemedMenuOption(value: 200, label: "200 ms (5 Hz)"),
        ThemedMenuOption(value: 500, label: "500 ms (2 Hz)"),
        ThemedMenuOption(value: 1000, label: "1 sec"),
        ThemedMenuOption(value: 2000, label: "2 sec"),
        ThemedMenuOption(value: 5000, label: "5 sec"),
    ]

    private static let unitOptions: [ThemedMenuOption<Bool>] = [
        ThemedMenuOption(value: false, label: "Decimal (GB)"),
        ThemedMenuOption(value: true, label: "Binary (GiB)"),
    ]

    private static let duplicateMinOptions: [ThemedMenuOption<Int>] = [
        ThemedMenuOption(value: 200, label: "≥ 200 KB"),
        ThemedMenuOption(value: 1024, label: "≥ 1 MB"),
        ThemedMenuOption(value: 10240, label: "≥ 10 MB"),
        ThemedMenuOption(value: 51200, label: "≥ 50 MB"),
    ]

    private static let concurrencyOptions: [ThemedMenuOption<Int>] = [
        ThemedMenuOption(value: 2, label: "2 workers"),
        ThemedMenuOption(value: 4, label: "4 workers"),
        ThemedMenuOption(value: 6, label: "6 workers"),
        ThemedMenuOption(value: 8, label: "8 workers"),
        ThemedMenuOption(value: 12, label: "12 workers"),
    ]

    private static let deletionModeOptions: [ThemedMenuOption<String>] = [
        ThemedMenuOption(value: "trash", label: "Move to Trash"),
        ThemedMenuOption(value: "dry_run", label: "Dry-Run Only"),
    ]

    private var defaultScopeOptions: [ThemedMenuOption<String>] {
        let home = NSHomeDirectory()
        let downloads = "\(home)/Downloads"
        var opts: [ThemedMenuOption<String>] = [
            ThemedMenuOption(value: home, label: "Home (~)"),
            ThemedMenuOption(value: downloads, label: "Downloads", detail: "~/Downloads"),
            ThemedMenuOption(value: "/", label: "Macintosh HD", detail: "/"),
        ]
        for v in model.mountedVolumes where v.id != home && v.id != downloads && v.id != "/" {
            opts.append(ThemedMenuOption(value: v.id, label: v.name, detail: v.id))
        }
        return opts
    }

    private var normalizedDefaultScopeSelection: String {
        if model.defaultScanScope == "home" { return NSHomeDirectory() }
        return model.defaultScanScope
    }

    private var excludedPathTokens: [String] {
        model.excludedPathsText
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    private func addExclusionToken() {
        let trimmed = newExclusionDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        var tokens = excludedPathTokens
        if !tokens.contains(trimmed) {
            tokens.append(trimmed)
            model.setExcludedPathsText(tokens.joined(separator: ", "))
        }
        newExclusionDraft = ""
    }

    private func removeExclusionToken(_ token: String) {
        let remaining = excludedPathTokens.filter { $0 != token }
        model.setExcludedPathsText(remaining.joined(separator: ", "))
    }

    var body: some View {
        VStack(spacing: 0) {
            // Sheet Title & Dismiss Row
            HStack {
                Text("Settings")
                    .font(theme.displayFont(16, weight: .bold))
                    .foregroundStyle(theme.textPrimary)
                Spacer()
                Button("Done") { model.showPreferencesSheet = false }
                    .buttonStyle(.plain)
                    .font(theme.bodyFont(13, weight: .semibold))
                    .foregroundStyle(theme.accent)
            }
            .padding(.horizontal, 20)
            .padding(.top, 16)
            .padding(.bottom, 12)

            // Native 5-Tab Strip
            HStack(spacing: 6) {
                ForEach(PreferencesTab.allCases) { tab in
                    let active = activeTab == tab
                    Button { activeTab = tab } label: {
                        VStack(spacing: 4) {
                            Image(systemName: tab.icon)
                                .font(.system(size: 14, weight: active ? .semibold : .regular))
                                .foregroundStyle(active ? theme.accent : theme.textSecondary)
                            Text(tab.title)
                                .font(theme.bodyFont(11.5, weight: active ? .semibold : .medium))
                                .foregroundStyle(active ? theme.textPrimary : theme.textSecondary)
                                .lineLimit(1)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background(
                            RoundedRectangle(cornerRadius: theme.radiusSm + 2, style: .continuous)
                                .fill(active ? theme.elevated : Color.clear)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: theme.radiusSm + 2, style: .continuous)
                                .strokeBorder(active ? theme.accent.opacity(theme.isHighContrast ? 1.0 : 0.75) : Color.clear, lineWidth: theme.isHighContrast ? 1.5 : 1)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 12)

            Divider().overlay(theme.panelBorder)

            // Active Tab Content (sized cleanly so all 6 tabs fit cleanly)
            VStack(alignment: .leading, spacing: 12) {
                switch activeTab {
                case .general:
                    generalTab
                case .scanning:
                    scanningTab
                case .safety:
                    safetyTab
                case .memory:
                    memoryTab
                case .appearance:
                    appearanceTab
                case .about:
                    aboutTab
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 16)
        }
        .frame(width: 700, height: 600)
        .background(theme.canvas)
    }

    // MARK: Tab 1 — General

    private var generalTab: some View {
        VStack(alignment: .leading, spacing: 12) {
            SurfacePanel(padding: 14) {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Telemetry Update Interval")
                            .font(theme.bodyFont(12.5, weight: .semibold))
                            .foregroundStyle(theme.textPrimary)
                        Text("Controls live CPU, memory, and waveform refresh cadence")
                            .font(theme.bodyFont(11))
                            .foregroundStyle(theme.textMuted)
                    }
                    Spacer()
                    ThemedMenuPicker(
                        selection: model.updateIntervalMs,
                        options: Self.intervalOptions,
                        width: 148
                    ) { model.setUpdateInterval($0) }
                }
            }

            SurfacePanel(padding: 14) {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Storage Size Units")
                            .font(theme.bodyFont(12.5, weight: .semibold))
                            .foregroundStyle(theme.textPrimary)
                        Text("Format byte counts in base-10 (GB) or base-2 (GiB)")
                            .font(theme.bodyFont(11))
                            .foregroundStyle(theme.textMuted)
                    }
                    Spacer()
                    ThemedSegmentedControl(
                        selection: model.useBinaryUnits,
                        options: Self.unitOptions
                    ) { model.setUseBinaryUnits($0) }
                }
            }

            SurfacePanel(padding: 14) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Default Scan Scope")
                                .font(theme.bodyFont(12.5, weight: .semibold))
                                .foregroundStyle(theme.textPrimary)
                            Text("Initial directory used for Large Files, Duplicates, and Sunburst")
                                .font(theme.bodyFont(11))
                                .foregroundStyle(theme.textMuted)
                        }
                        Spacer()
                        ThemedMenuPicker(
                            selection: normalizedDefaultScopeSelection,
                            options: defaultScopeOptions,
                            icon: "externaldrive",
                            fallbackLabel: URL(fileURLWithPath: normalizedDefaultScopeSelection).lastPathComponent,
                            width: 172
                        ) { model.setDefaultScanScope($0) }

                        SecondaryActionButton(title: "Choose…", icon: "folder") {
                            model.pickFolder(title: "Choose default scan folder") { path in
                                model.setDefaultScanScope(path)
                            }
                        }
                    }

                    Text("Active path: \(normalizedDefaultScopeSelection)")
                        .font(theme.monoFont(11))
                        .foregroundStyle(theme.textMuted)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
        }
    }

    // MARK: Tab 2 — Scanning

    private var scanningTab: some View {
        VStack(alignment: .leading, spacing: 10) {
            SurfacePanel(padding: 12) {
                VStack(spacing: 10) {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Include Hidden Files in Scans")
                                .font(theme.bodyFont(12.5, weight: .semibold))
                                .foregroundStyle(theme.textPrimary)
                            Text("Inspect dotfiles, .cache, .ollama, and hidden build directories")
                                .font(theme.bodyFont(11))
                                .foregroundStyle(theme.textMuted)
                        }
                        Spacer()
                        ThemedSwitch(
                            isOn: model.includeHiddenInScans,
                            accessibilityLabel: "Include Hidden Files in Scans"
                        ) { model.setIncludeHidden(!model.includeHiddenInScans) }
                    }

                    Divider().overlay(theme.borderSubtle)

                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Balanced Background Priority")
                                .font(theme.bodyFont(12.5, weight: .semibold))
                                .foregroundStyle(theme.textPrimary)
                            Text("Cap background scan workers to keep CPU cool and telemetry smooth")
                                .font(theme.bodyFont(11))
                                .foregroundStyle(theme.textMuted)
                        }
                        Spacer()
                        ThemedSwitch(
                            isOn: model.scanPriorityBalanced,
                            accessibilityLabel: "Balanced Background Priority"
                        ) { model.setScanPriorityBalanced(!model.scanPriorityBalanced) }
                    }
                }
            }

            SurfacePanel(padding: 12) {
                VStack(spacing: 10) {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Duplicate Minimum File Size")
                                .font(theme.bodyFont(12.5, weight: .semibold))
                                .foregroundStyle(theme.textPrimary)
                            Text("Skip smaller files during two-phase SHA-256 deduplication")
                                .font(theme.bodyFont(11))
                                .foregroundStyle(theme.textMuted)
                        }
                        Spacer()
                        ThemedMenuPicker(
                            selection: model.duplicateMinKB,
                            options: Self.duplicateMinOptions,
                            fallbackLabel: "≥ \(model.duplicateMinKB) KB",
                            width: 126
                        ) { model.setDuplicateMinKB($0) }
                    }

                    Divider().overlay(theme.borderSubtle)

                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Parallel Scan Concurrency")
                                .font(theme.bodyFont(12.5, weight: .semibold))
                                .foregroundStyle(theme.textPrimary)
                            Text("Bounded worker count for streaming Sunburst and App indexing")
                                .font(theme.bodyFont(11))
                                .foregroundStyle(theme.textMuted)
                        }
                        Spacer()
                        ThemedMenuPicker(
                            selection: model.scanConcurrency,
                            options: Self.concurrencyOptions,
                            fallbackLabel: "\(model.scanConcurrency) workers",
                            width: 126
                        ) { model.setScanConcurrency($0) }
                    }
                }
            }

            SurfacePanel(padding: 12) {
                VStack(alignment: .leading, spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Excluded Paths")
                            .font(theme.bodyFont(12.5, weight: .semibold))
                            .foregroundStyle(theme.textPrimary)
                        Text("Paths or directory names skipped during user-scoped scans")
                            .font(theme.bodyFont(11))
                            .foregroundStyle(theme.textMuted)
                    }

                    if !excludedPathTokens.isEmpty {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 110), spacing: 8)], alignment: .leading, spacing: 6) {
                            ForEach(excludedPathTokens, id: \.self) { token in
                                HStack(spacing: 6) {
                                    Text(token)
                                        .font(theme.monoFont(11))
                                        .foregroundStyle(theme.textPrimary)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                    Spacer(minLength: 2)
                                    Button { removeExclusionToken(token) } label: {
                                        Image(systemName: "xmark")
                                            .font(.system(size: 9, weight: .bold))
                                            .foregroundStyle(theme.textMuted)
                                    }
                                    .buttonStyle(.plain)
                                }
                                .padding(.horizontal, 9)
                                .padding(.vertical, 4)
                                .background(RoundedRectangle(cornerRadius: theme.radiusSm).fill(theme.isDark ? theme.canvas : theme.elevated.opacity(0.65)))
                                .overlay(RoundedRectangle(cornerRadius: theme.radiusSm).strokeBorder(theme.panelBorder, lineWidth: 1))
                            }
                        }
                    }

                    HStack(spacing: 8) {
                        TextField("Add path or folder (e.g. .git)", text: $newExclusionDraft)
                            .textFieldStyle(.plain)
                            .font(theme.monoFont(12))
                            .foregroundStyle(theme.textPrimary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(RoundedRectangle(cornerRadius: theme.radiusSm).fill(theme.isDark ? theme.canvas : theme.elevated.opacity(0.65)))
                            .overlay(RoundedRectangle(cornerRadius: theme.radiusSm).strokeBorder(theme.panelBorder, lineWidth: 1))
                            .onSubmit { addExclusionToken() }

                        SecondaryActionButton(
                            title: "Add",
                            icon: "plus",
                            disabled: newExclusionDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        ) {
                            addExclusionToken()
                        }
                    }
                }
            }
        }
    }

    // MARK: Tab 3 — Safety

    private var safetyTab: some View {
        VStack(alignment: .leading, spacing: 12) {
            SurfacePanel(padding: 14) {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Deletion Mode")
                            .font(theme.bodyFont(12.5, weight: .semibold))
                            .foregroundStyle(theme.textPrimary)
                        Text("Ferro never permanently deletes files without macOS Trash recovery")
                            .font(theme.bodyFont(11))
                            .foregroundStyle(theme.textMuted)
                    }
                    Spacer()
                    ThemedSegmentedControl(
                        selection: model.deletionMode,
                        options: Self.deletionModeOptions
                    ) { model.setDeletionMode($0) }
                }
            }

            SurfacePanel(padding: 14) {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Protected System Paths (SIP Guard)")
                            .font(theme.bodyFont(12.5, weight: .semibold))
                            .foregroundStyle(theme.textPrimary)
                        Text("/System, /usr, /bin, /sbin, /Applications, and Home root are always locked")
                            .font(theme.bodyFont(11))
                            .foregroundStyle(theme.textMuted)
                    }
                    Spacer()
                    HStack(spacing: 5) {
                        Image(systemName: "lock.fill")
                            .font(.system(size: 10.5))
                            .foregroundStyle(theme.success)
                        Text("On · Protected")
                            .font(theme.monoFont(11, weight: .medium))
                            .foregroundStyle(theme.textSecondary)
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(RoundedRectangle(cornerRadius: theme.radiusSm).fill(theme.isDark ? theme.canvas : theme.elevated))
                    .overlay(RoundedRectangle(cornerRadius: theme.radiusSm).strokeBorder(theme.panelBorder, lineWidth: 1))
                }
            }

            SurfacePanel(padding: 14) {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("AI Core Action Mode")
                            .font(theme.bodyFont(12.5, weight: .semibold))
                            .foregroundStyle(theme.textPrimary)
                        Text("Keep AI Core read-only or allow approval-gated cleanup proposals")
                            .font(theme.bodyFont(11))
                            .foregroundStyle(theme.textMuted)
                    }
                    Spacer()
                    ThemedSegmentedControl(
                        selection: model.aiMutationsOn,
                        options: [
                            ThemedMenuOption(value: false, label: "Read-only"),
                            ThemedMenuOption(value: true, label: "Propose"),
                        ]
                    ) { wantsPropose in
                        if wantsPropose != model.aiMutationsOn {
                            model.toggle("ai_mutations")
                        }
                    }
                }
            }

            SurfacePanel(padding: 14) {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Full Disk Access")
                            .font(theme.bodyFont(12.5, weight: .semibold))
                            .foregroundStyle(theme.textPrimary)
                        Text("Required for complete ~/Library and system cache inspection")
                            .font(theme.bodyFont(11))
                            .foregroundStyle(theme.textMuted)
                    }
                    Spacer()
                    SecondaryActionButton(title: "System Settings", icon: "arrow.up.right") {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                }
            }
        }
    }

    // MARK: Tab 4 — Appearance

    private var appearanceTab: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Theme Presets")
                    .font(theme.bodyFont(13, weight: .semibold))
                    .foregroundStyle(theme.textPrimary)
                Text("Instant live preview across all screens")
                    .font(theme.bodyFont(11.5))
                    .foregroundStyle(theme.textMuted)
            }

            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 3), spacing: 12) {
                ForEach(Self.themeSwatches) { swatch in
                    let active = model.themeId == swatch.id
                    Button { model.switchTheme(swatch.id) } label: {
                        VStack(spacing: 7) {
                            RoundedRectangle(cornerRadius: theme.radiusMd, style: .continuous)
                                .fill(Color(ferroHex: swatch.bgHex))
                                .frame(height: 64)
                                .overlay(
                                    VStack(spacing: 6) {
                                        RoundedRectangle(cornerRadius: 4)
                                            .fill(Color(ferroHex: swatch.surfaceHex))
                                            .frame(height: 22)
                                            .padding(.horizontal, 12)
                                            .overlay(
                                                HStack(spacing: 6) {
                                                    RoundedRectangle(cornerRadius: 2.5)
                                                        .fill(Color(ferroHex: swatch.accentHex))
                                                        .frame(width: 24, height: 7)
                                                    RoundedRectangle(cornerRadius: 2.5)
                                                        .fill(Color(ferroHex: swatch.mutedHex).opacity(0.6))
                                                        .frame(width: 42, height: 7)
                                                }
                                            )
                                        HStack(spacing: 6) {
                                            RoundedRectangle(cornerRadius: 2.5)
                                                .fill(Color(ferroHex: swatch.mutedHex).opacity(0.45))
                                                .frame(width: 34, height: 6)
                                            RoundedRectangle(cornerRadius: 2.5)
                                                .fill(Color(ferroHex: swatch.accentHex).opacity(0.75))
                                                .frame(width: 18, height: 6)
                                        }
                                    }
                                )
                                .overlay(alignment: .topTrailing) {
                                    if active {
                                        Image(systemName: "checkmark.circle.fill")
                                            .font(.system(size: 13))
                                            .foregroundStyle(theme.accent)
                                            .padding(6)
                                    }
                                }
                                .overlay(
                                    RoundedRectangle(cornerRadius: theme.radiusMd, style: .continuous)
                                        .strokeBorder(active ? theme.accent : theme.borderStrong, lineWidth: active ? 2 : (theme.isHighContrast ? 1.5 : 1))
                                )

                            Text(swatch.name)
                                .font(theme.bodyFont(12, weight: active ? .semibold : .regular))
                                .foregroundStyle(active ? theme.textPrimary : theme.textSecondary)
                        }
                    }
                    .buttonStyle(.plain)
                }
            }

            SurfacePanel(padding: 14) {
                VStack(spacing: 8) {
                    aboutRow("Active Theme", theme.name)
                    aboutRow("Color Appearance", theme.isDark ? "Dark" : "Light")
                    aboutRow("Contrast", theme.isHighContrast ? "AAA High Contrast" : "AA Standard")
                    aboutRow("Typography", "\(theme.displayFamily.isEmpty ? "SF Pro" : theme.displayFamily) · \(theme.monoFamily.isEmpty ? "SF Mono" : theme.monoFamily)")
                }
            }
        }
    }

    // MARK: Tab 4 — Memory (Self-Learning On-Device Profile)

    private var memoryTab: some View {
        VStack(alignment: .leading, spacing: 12) {
            SurfacePanel(padding: 14) {
                HStack(spacing: 12) {
                    FerroBundledAssetIcon(
                        resourceName: "ferro-memory-256",
                        fallbackSymbol: "brain",
                        size: 36
                    )
                    VStack(alignment: .leading, spacing: 2) {
                        Text("On-Device Machine Memory")
                            .font(theme.displayFont(14, weight: .bold))
                            .foregroundStyle(theme.textPrimary)
                        Text("Tracks 90-day folder growth, learned Keep preferences, and approved rules locally.")
                            .font(theme.bodyFont(11.5))
                            .foregroundStyle(theme.textMuted)
                    }
                    Spacer()
                    SecondaryActionButton(
                        title: "Reset Learned Profile",
                        icon: "arrow.counterclockwise",
                        disabled: model.machineMemory.observedScanCount == 0
                            && model.machineMemory.preferences.isEmpty
                            && model.machineMemory.learnedRules.isEmpty
                    ) {
                        model.resetMachineMemory()
                    }
                }
            }

            HStack(spacing: 10) {
                memoryStatTile("Observed Scans", "\(model.machineMemory.observedScanCount)")
                memoryStatTile("Discovered Roots", "\(model.machineMemory.discoveredDevRoots.count)")
                memoryStatTile("Growth Hotspots", "\(model.growthHotspots.count)")
                memoryStatTile("Learned Preferences", "\(model.machineMemory.preferences.count)")
            }

            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 10) {
                    SurfacePanel(padding: 12) {
                        VStack(alignment: .leading, spacing: 7) {
                            Text("Growth Hotspots")
                                .font(theme.bodyFont(12, weight: .semibold))
                                .foregroundStyle(theme.textSecondary)
                            if model.growthHotspots.isEmpty {
                                Text("No multi-scan growth spikes recorded yet. Run scans over time to track velocity.")
                                    .font(theme.bodyFont(11.5))
                                    .foregroundStyle(theme.textMuted)
                            } else {
                                ForEach(model.growthHotspots.prefix(5)) { spot in
                                    HStack(spacing: 8) {
                                        Text(spot.label)
                                            .font(theme.bodyFont(12, weight: .medium))
                                            .foregroundStyle(theme.textPrimary)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                        Spacer()
                                        Text("+\(model.formatBytes(spot.deltaBytes))")
                                            .font(theme.monoFont(11, weight: .medium))
                                            .foregroundStyle(theme.warning)
                                        Text("(\(model.formatBytes(spot.bytesPerDay))/d)")
                                            .font(theme.monoFont(10.5))
                                            .foregroundStyle(theme.textMuted)
                                    }
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    SurfacePanel(padding: 12) {
                        VStack(alignment: .leading, spacing: 7) {
                            Text("Learned Preferences")
                                .font(theme.bodyFont(12, weight: .semibold))
                                .foregroundStyle(theme.textSecondary)
                            if model.machineMemory.preferences.isEmpty {
                                Text("Decline a cleanup proposal, toggle off a target, or add an exclusion to teach FERRO what to keep.")
                                    .font(theme.bodyFont(11.5))
                                    .foregroundStyle(theme.textMuted)
                            } else {
                                ForEach(model.machineMemory.preferences.prefix(8)) { entry in
                                    HStack(spacing: 8) {
                                        Text(entry.sentiment.displayLabel)
                                            .font(theme.monoFont(10.5, weight: .medium))
                                            .foregroundStyle(entry.sentiment == .keep ? theme.success : theme.accent)
                                        Text(entry.label)
                                            .font(theme.bodyFont(12, weight: .medium))
                                            .foregroundStyle(theme.textPrimary)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                        Spacer()
                                        Text("\(entry.confirmCount)x")
                                            .font(theme.monoFont(10.5))
                                            .foregroundStyle(theme.textMuted)
                                        Button {
                                            model.removeMemoryPreference(entry.id)
                                        } label: {
                                            Image(systemName: "xmark")
                                                .font(.system(size: 10, weight: .semibold))
                                                .foregroundStyle(theme.textMuted)
                                                .padding(4)
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    if !model.machineMemory.learnedRules.isEmpty {
                        SurfacePanel(padding: 12) {
                            VStack(alignment: .leading, spacing: 7) {
                                Text("Graduated Cleanup Rules")
                                    .font(theme.bodyFont(12, weight: .semibold))
                                    .foregroundStyle(theme.textSecondary)
                                ForEach(model.machineMemory.learnedRules.prefix(6)) { rule in
                                    HStack(spacing: 8) {
                                        Text(rule.label)
                                            .font(theme.bodyFont(12, weight: .medium))
                                            .foregroundStyle(theme.textPrimary)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                        Spacer()
                                        Text(rule.scope)
                                            .font(theme.monoFont(10.5))
                                            .foregroundStyle(theme.textMuted)
                                        Button {
                                            model.removeLearnedRule(rule.id)
                                        } label: {
                                            Image(systemName: "xmark")
                                                .font(.system(size: 10, weight: .semibold))
                                                .foregroundStyle(theme.textMuted)
                                                .padding(4)
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
            }
        }
    }

    private func memoryStatTile(_ title: String, _ value: String) -> some View {
        SurfacePanel(padding: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(value)
                    .font(theme.numericFont(18, weight: .bold))
                    .foregroundStyle(theme.textPrimary)
                Text(title)
                    .font(theme.monoFont(10))
                    .foregroundStyle(theme.textMuted)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: Tab 6 — About

    private var aboutTab: some View {
        VStack(alignment: .leading, spacing: 12) {
            SurfacePanel(elevated: true, padding: 16) {
                HStack(spacing: 14) {
                    if let img = ferroIconImage() {
                        Image(nsImage: img)
                            .resizable()
                            .frame(width: 44, height: 44)
                            .clipShape(RoundedRectangle(cornerRadius: theme.radiusMd, style: .continuous))
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        Text("FERRO")
                            .font(theme.displayFont(18, weight: .bold))
                            .tracking(1.2)
                            .foregroundStyle(theme.textPrimary)
                        Text("Native macOS · Ferro v0.3.0")
                            .font(theme.monoFont(11))
                            .foregroundStyle(theme.textMuted)
                    }
                    Spacer()
                    Text(model.auditPassed ? "Audit OK" : "Check Audit")
                        .font(theme.monoFont(11, weight: .medium))
                        .foregroundStyle(model.auditPassed ? theme.success : theme.warning)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(RoundedRectangle(cornerRadius: theme.radiusSm).fill(theme.canvas))
                        .overlay(RoundedRectangle(cornerRadius: theme.radiusSm).strokeBorder(theme.panelBorder, lineWidth: 1))
                }
            }

            SurfacePanel(padding: 14) {
                VStack(spacing: 8) {
                    aboutRow("Ferro Core Engine", model.bridgeConnected ? "Connected" : "Standby")
                    aboutRow("Primary Volume", "\(model.volume.name) · \(model.formatBytes(model.volume.freeBytes)) free")
                    aboutRow("Mounted Volumes", "\(model.mountedVolumes.count) detected")
                    aboutRow("Verified Operations", "\(model.history.count) logged")
                }
            }
        }
    }

    private func aboutRow(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label)
                .font(theme.bodyFont(12))
                .foregroundStyle(theme.textMuted)
            Spacer()
            Text(value)
                .font(theme.monoFont(11.5))
                .foregroundStyle(theme.textPrimary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
    }
}

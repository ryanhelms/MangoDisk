import AppKit
import FerroDiskAcp
import FerroDiskScanner
import QuickLook
import SwiftUI

struct FerroBundledAssetIcon: View {
    @Environment(\.uiTheme) private var theme
    let resourceName: String
    let fallbackSymbol: String
    var size: CGFloat = 24

    var body: some View {
        if let url = Bundle.module.url(forResource: resourceName, withExtension: "png"),
           let image = NSImage(contentsOf: url) {
            Image(nsImage: image)
                .resizable()
                .interpolation(.high)
                .scaledToFit()
                .frame(width: size, height: size)
                .clipShape(RoundedRectangle(cornerRadius: max(4, size * 0.22), style: .continuous))
        } else {
            ZStack {
                RoundedRectangle(cornerRadius: max(4, size * 0.22), style: .continuous)
                    .fill(theme.elevated)
                    .overlay(
                        RoundedRectangle(cornerRadius: max(4, size * 0.22), style: .continuous)
                            .strokeBorder(theme.panelBorder, lineWidth: 1)
                    )
                Image(systemName: fallbackSymbol)
                    .font(.system(size: size * 0.48, weight: .semibold))
                    .foregroundStyle(theme.accent)
            }
            .frame(width: size, height: size)
        }
    }
}

// MARK: - Shared Pure Scope & Formatting Helpers

private func compactDisplayPath(_ path: String) -> String {
    let home = NSHomeDirectory()
    if path == home { return "Home (~)" }
    if path.hasPrefix(home + "/") {
        return "~" + String(path.dropFirst(home.count))
    }
    return path
}

private func scopeMenuOptions(volumes: [MountedVolumeOption]) -> [ThemedMenuOption<String>] {
    let home = NSHomeDirectory()
    let downloads = "\(home)/Downloads"
    var options: [ThemedMenuOption<String>] = [
        ThemedMenuOption(value: home, label: "Home (~)"),
        ThemedMenuOption(value: downloads, label: "Downloads", detail: "~/Downloads"),
    ]
    for vol in volumes where vol.id != home && vol.id != downloads {
        options.append(ThemedMenuOption(value: vol.id, label: vol.name, detail: vol.id))
    }
    return options
}

private func fallbackScopeLabel(_ path: String) -> String {
    let home = NSHomeDirectory()
    if path == home { return "Home (~)" }
    if path == "\(home)/Downloads" { return "Downloads" }
    if path == "/" { return "Macintosh HD" }
    let leaf = URL(fileURLWithPath: path).lastPathComponent
    return leaf.isEmpty ? path : leaf
}

private func duplicateMinSizeLabel(_ minKB: Int) -> String {
    if minKB >= 1024 {
        let mb = minKB / 1024
        return "≥ \(mb) MB"
    }
    return "≥ \(minKB) KB"
}

// MARK: - Screen 01: AI Core (Live Conversational Command Studio)

struct AiCommandStudioScreen: View {
    @Environment(\.uiTheme) private var theme
    let model: FerroAppModel
    @State private var draftPrompt: String = ""
    @State private var expandedThinkingIds: Set<UUID> = []

    private static let guardModeOptions: [ThemedMenuOption<Bool>] = [
        ThemedMenuOption(value: false, label: "Read-only"),
        ThemedMenuOption(value: true, label: "Propose"),
    ]

    private var providerOptions: [ThemedMenuOption<String>] {
        let probed = model.availableAiProviders
        if probed.isEmpty {
            return [ThemedMenuOption(value: "local", label: "Local Telemetry", detail: "Built-in")]
        }
        return probed.map { entry in
            let detailText: String
            if entry.isAvailable {
                let badge = entry.descriptor.transport.displayBadge
                if let ver = entry.version, !ver.isEmpty {
                    detailText = "\(badge) · \(ver)"
                } else {
                    detailText = badge
                }
            } else {
                detailText = "Not installed"
            }
            return ThemedMenuOption(
                value: entry.id,
                label: entry.descriptor.displayName,
                detail: detailText
            )
        }
    }

    private var activeProviderLabel: String {
        model.availableAiProviders.first(where: { $0.id == model.selectedAiAgent })?.descriptor.displayName ?? "Local Telemetry"
    }

    private var stagedReclaimBytes: Int64 {
        model.totalSelectedReclaimBytes
    }

    private var canSend: Bool {
        !model.isAiThinking && !draftPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var sessionDotColor: Color {
        switch model.aiSessionState {
        case "Streaming…", "Connecting…": return theme.accent
        case "Connected": return theme.success
        case "Offline Fallback": return theme.warning
        default: return theme.textMuted
        }
    }

    var body: some View {
        HStack(spacing: 16) {
            VStack(spacing: 12) {
                // Compact session status & control strip
                HStack(spacing: 10) {
                    FerroBundledAssetIcon(
                        resourceName: "ferro-detective-256",
                        fallbackSymbol: "sparkle.magnifyingglass",
                        size: 28
                    )
                    Circle().fill(sessionDotColor).frame(width: 7, height: 7)
                    Text(activeProviderLabel)
                        .font(theme.displayFont(13, weight: .bold))
                        .foregroundStyle(theme.textPrimary)
                        .lineLimit(1)
                    Text(model.aiTransportLabel)
                        .font(theme.monoFont(10.5, weight: .medium))
                        .foregroundStyle(theme.textSecondary)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(RoundedRectangle(cornerRadius: theme.radiusSm).fill(theme.elevated))
                        .overlay(RoundedRectangle(cornerRadius: theme.radiusSm).strokeBorder(theme.panelBorder, lineWidth: 1))
                    Text(model.aiSessionState)
                        .font(theme.monoFont(11))
                        .foregroundStyle(theme.textMuted)
                    Spacer()
                    if model.isProbingAiProviders {
                        Text("Probing…")
                            .font(theme.monoFont(11))
                            .foregroundStyle(theme.textMuted)
                    }
                    SecondaryActionButton(title: "New Session", icon: "plus") {
                        expandedThinkingIds.removeAll()
                        model.resetAiSession(clearMessages: true)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(RoundedRectangle(cornerRadius: theme.radiusMd).fill(theme.surface))
                .overlay(RoundedRectangle(cornerRadius: theme.radiusMd).strokeBorder(theme.panelBorder, lineWidth: theme.isHighContrast ? 1.5 : 1))

                // Live Execution Plan strip (shown when agent emits a plan)
                if !model.aiPlanEntries.isEmpty {
                    SurfacePanel(padding: 12) {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("EXECUTION PLAN")
                                .font(theme.monoFont(10.5, weight: .medium))
                                .foregroundStyle(theme.textMuted)
                            ForEach(model.aiPlanEntries) { entry in
                                HStack(spacing: 8) {
                                    Image(systemName: planIcon(for: entry.status))
                                        .font(.system(size: 11))
                                        .foregroundStyle(planColor(for: entry.status))
                                    Text(entry.content)
                                        .font(theme.bodyFont(12))
                                        .foregroundStyle(entry.status == .completed ? theme.textMuted : theme.textPrimary)
                                        .lineLimit(2)
                                    Spacer()
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }

                // Live streaming chat transcript
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 12) {
                            ForEach(model.aiMessages) { msg in
                                messageRow(msg)
                                    .id(msg.id)
                            }

                            ForEach(model.pendingAiPermissions) { req in
                                permissionCard(req)
                            }

                            if !model.isAiThinking {
                                HStack(spacing: 8) {
                                    quickChip("Investigate what is filling \(model.volume.name)")
                                    quickChip("What processes are busiest?")
                                    quickChip("Audit worktrees & builds")
                                }
                            }
                        }
                        .padding(4)
                    }
                    .onChange(of: model.aiMessages.count) { _, _ in
                        if let lastId = model.aiMessages.last?.id {
                            proxy.scrollTo(lastId, anchor: .bottom)
                        }
                    }
                    .onChange(of: model.aiMessages.last?.text.count ?? 0) { _, _ in
                        if model.isAiThinking, let lastId = model.aiMessages.last?.id {
                            proxy.scrollTo(lastId, anchor: .bottom)
                        }
                    }
                }

                // Composer
                SurfacePanel(elevated: true, padding: 12) {
                    VStack(spacing: 10) {
                        TextField("Ask about caches, files, or processes…", text: $draftPrompt)
                            .textFieldStyle(.plain)
                            .font(theme.bodyFont(13))
                            .foregroundStyle(theme.textPrimary)
                            .onSubmit { submit() }
                        HStack(spacing: 10) {
                            ThemedMenuPicker(
                                selection: model.selectedAiAgent,
                                options: providerOptions,
                                icon: "cpu",
                                width: 176
                            ) { model.switchAiProvider($0) }

                            HStack(spacing: 6) {
                                Image(systemName: model.aiMutationsOn ? "exclamationmark.shield" : "lock.fill")
                                    .font(.system(size: 11))
                                    .foregroundStyle(model.aiMutationsOn ? theme.warning : theme.success)
                                ThemedSegmentedControl(
                                    selection: model.aiMutationsOn,
                                    options: Self.guardModeOptions
                                ) { wantsPropose in
                                    if wantsPropose != model.aiMutationsOn {
                                        model.toggle("ai_mutations")
                                    }
                                }
                            }

                            Spacer()
                            if model.isAiThinking {
                                SecondaryActionButton(title: "Stop", icon: "stop.fill") {
                                    model.cancelAiPrompt()
                                }
                            } else {
                                PrimaryActionButton(title: "Send", icon: "arrow.up", disabled: !canSend) { submit() }
                            }
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity)

            // Live System Context Rail (scroll-safe on shorter viewports)
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 12) {
                    Text("LIVE SYSTEM CONTEXT").font(theme.monoFont(11, weight: .medium)).foregroundStyle(theme.textMuted)

                SurfacePanel(padding: 14) {
                    VStack(spacing: 8) {
                        Text("Disk Pressure Gauge").font(theme.bodyFont(12, weight: .medium)).foregroundStyle(theme.textSecondary).frame(maxWidth: .infinity, alignment: .leading)
                        Text(model.volume.percentLabel).font(theme.numericFont(30, weight: .bold)).foregroundStyle(theme.accent)
                        Text("\(model.volume.name) · \(model.formatBytes(model.volume.freeBytes)) free").font(theme.monoFont(11)).foregroundStyle(theme.textMuted)
                    }
                    .frame(maxWidth: .infinity)
                }

                SurfacePanel(padding: 14) {
                    HStack(spacing: 10) {
                        Image(systemName: model.aiMutationsOn ? "exclamationmark.shield" : "lock.shield.fill")
                            .foregroundStyle(model.aiMutationsOn ? theme.warning : theme.success)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(model.aiMutationsOn ? "Approval-Gated Proposals" : "Read-Only Guard Active")
                                .font(theme.bodyFont(12.5, weight: .semibold)).foregroundStyle(theme.textPrimary)
                            Text(model.aiMutationsOn ? "Every proposal requires your explicit click." : "Destructive requests are auto-declined.")
                                .font(theme.bodyFont(11)).foregroundStyle(theme.textMuted)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

                // High-Impact Detective Findings Card
                SurfacePanel(padding: 14) {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 8) {
                            Text("High-Impact Findings")
                                .font(theme.bodyFont(12, weight: .semibold))
                                .foregroundStyle(theme.textSecondary)
                            Spacer()
                            Button {
                                model.scanDevFootprints()
                            } label: {
                                Text(model.isScanningDevFootprints ? "Scanning…" : "Rescan")
                                    .font(theme.monoFont(10.5, weight: .medium))
                                    .foregroundStyle(model.isScanningDevFootprints ? theme.textMuted : theme.accent)
                            }
                            .buttonStyle(.plain)
                            .allowsHitTesting(!model.isScanningDevFootprints)
                        }

                        if let report = model.devFootprintReport {
                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                Text(model.formatBytes(report.reclaimableBytes))
                                    .font(theme.numericFont(22, weight: .bold))
                                    .foregroundStyle(theme.textPrimary)
                                Text("reclaimable")
                                    .font(theme.monoFont(10.5))
                                    .foregroundStyle(theme.textMuted)
                            }
                            Text("\(report.findings.count) found · \(report.protectedCount) protected")
                                .font(theme.monoFont(10.5))
                                .foregroundStyle(theme.textMuted)

                            if !report.findings.isEmpty {
                                Divider().overlay(theme.borderSubtle)
                                ForEach(report.findings.prefix(3)) { finding in
                                    VStack(alignment: .leading, spacing: 2) {
                                        HStack(spacing: 6) {
                                            Text(finding.label)
                                                .font(theme.bodyFont(11.5, weight: .medium))
                                                .foregroundStyle(theme.textPrimary)
                                                .lineLimit(1)
                                                .truncationMode(.middle)
                                            Spacer()
                                            Text(model.formatBytes(finding.allocatedBytes))
                                                .font(theme.monoFont(11))
                                                .foregroundStyle(finding.canProposeCleanup ? theme.textPrimary : theme.textMuted)
                                        }
                                        HStack(spacing: 6) {
                                            Text(finding.category.displayLabel)
                                                .font(theme.monoFont(10))
                                                .foregroundStyle(theme.textMuted)
                                            Text("·")
                                                .foregroundStyle(theme.textMuted)
                                            Text(finding.safety.riskLabel)
                                                .font(theme.monoFont(10))
                                                .foregroundStyle(finding.canProposeCleanup ? (finding.safety == .cautionRedownloadable ? theme.warning : theme.success) : theme.textSecondary)
                                        }
                                    }
                                }
                            } else {
                                Text("No large rebuildable dev footprints detected.")
                                    .font(theme.bodyFont(11))
                                    .foregroundStyle(theme.textMuted)
                            }
                        } else if model.isScanningDevFootprints {
                            Text("Scanning worktrees, builds, VMs, and ML caches…")
                                .font(theme.bodyFont(11.5))
                                .foregroundStyle(theme.textMuted)
                        } else {
                            Text("Detective scan queued on idle.")
                                .font(theme.bodyFont(11.5))
                                .foregroundStyle(theme.textMuted)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

                SurfacePanel(padding: 14) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Live Reclaimable Strata").font(theme.bodyFont(12, weight: .semibold)).foregroundStyle(theme.textSecondary)
                        Text(model.formatBytes(stagedReclaimBytes))
                            .font(theme.numericFont(24, weight: .bold)).foregroundStyle(theme.textPrimary)
                        Divider().overlay(theme.borderSubtle)
                        let rows = model.selectedStrataSummary
                        if rows.isEmpty {
                            Text("No reclaimable strata selected")
                                .font(theme.bodyFont(11.5))
                                .foregroundStyle(theme.textMuted)
                        } else {
                            ForEach(rows) { row in
                                HStack {
                                    Text(row.title).font(theme.bodyFont(11.5)).foregroundStyle(theme.textSecondary).lineLimit(1)
                                    Spacer()
                                    Text(model.formatBytes(row.selectedBytes)).font(theme.monoFont(11.5)).foregroundStyle(theme.textPrimary)
                                }
                            }
                        }
                    }
                }
                // Embedded Read-Only Detective MCP Server Card
                SurfacePanel(padding: 12) {
                    HStack(spacing: 10) {
                        FerroBundledAssetIcon(
                            resourceName: "ferro-mcp-256",
                            fallbackSymbol: "cable.connector",
                            size: 28
                        )
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Detective MCP Server")
                                .font(theme.bodyFont(12, weight: .semibold))
                                .foregroundStyle(theme.textPrimary)
                            Text(model.isMcpDetectiveAvailable ? "\(model.mcpDetectiveToolCount) read-only tools ready" : "Embedded in release app")
                                .font(theme.monoFont(10.5))
                                .foregroundStyle(model.isMcpDetectiveAvailable ? theme.success : theme.textMuted)
                        }
                        Spacer()
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

                Spacer(minLength: 0)
            }
            }
            .frame(width: 290)
        }
        .padding(18)
        .onAppear {
            if model.availableAiProviders.filter(\.isAvailable).count <= 1 && !model.isProbingAiProviders {
                model.probeAiProviders()
            }
            model.hydrateDetectiveContextIfNeeded()
        }
    }

    @ViewBuilder
    private func messageRow(_ msg: AiChatMessage) -> some View {
        if msg.isUser {
            HStack {
                Spacer()
                Text(msg.text)
                    .font(theme.bodyFont(13))
                    .foregroundStyle(theme.textPrimary)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(RoundedRectangle(cornerRadius: theme.radiusMd).fill(theme.elevated))
                    .overlay(RoundedRectangle(cornerRadius: theme.radiusMd).strokeBorder(theme.panelBorder, lineWidth: theme.isHighContrast ? 1.5 : 1))
            }
        } else {
            SurfacePanel(padding: 14) {
                VStack(alignment: .leading, spacing: 9) {
                    HStack(spacing: 6) {
                        Image(systemName: "diamond.fill").font(.system(size: 10)).foregroundStyle(theme.accent)
                        Text(msg.providerLabel)
                            .font(theme.displayFont(13, weight: .bold))
                            .foregroundStyle(theme.textPrimary)
                        if msg.isStreaming {
                            Text("Streaming…")
                                .font(theme.monoFont(10.5))
                                .foregroundStyle(theme.accent)
                        }
                        Spacer()
                    }

                    // Collapsible Thinking block
                    if !msg.thinkingText.isEmpty {
                        let isExpanded = expandedThinkingIds.contains(msg.id)
                        VStack(alignment: .leading, spacing: 6) {
                            Button {
                                if isExpanded {
                                    expandedThinkingIds.remove(msg.id)
                                } else {
                                    expandedThinkingIds.insert(msg.id)
                                }
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                                        .font(.system(size: 10, weight: .semibold))
                                        .foregroundStyle(theme.textMuted)
                                    Text("Reasoning")
                                        .font(theme.monoFont(11, weight: .medium))
                                        .foregroundStyle(theme.textSecondary)
                                }
                            }
                            .buttonStyle(.plain)

                            if isExpanded {
                                Text(msg.thinkingText)
                                    .font(theme.monoFont(11))
                                    .foregroundStyle(theme.textMuted)
                                    .padding(8)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(RoundedRectangle(cornerRadius: theme.radiusSm).fill(theme.canvas.opacity(theme.isDark ? 0.45 : 0.6)))
                            }
                        }
                    }

                    // Tool call status rows
                    if !msg.toolCalls.isEmpty {
                        VStack(alignment: .leading, spacing: 5) {
                            ForEach(msg.toolCalls) { call in
                                HStack(spacing: 8) {
                                    Image(systemName: call.kind.symbolName)
                                        .font(.system(size: 11))
                                        .foregroundStyle(theme.textSecondary)
                                        .frame(width: 14)
                                    Text(call.name)
                                        .font(theme.monoFont(11.5, weight: .medium))
                                        .foregroundStyle(theme.textPrimary)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                    Spacer()
                                    Circle()
                                        .fill(toolDotColor(for: call.status))
                                        .frame(width: 6, height: 6)
                                    Text(toolStatusLabel(for: call.status))
                                        .font(theme.monoFont(10.5))
                                        .foregroundStyle(theme.textMuted)
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 5)
                                .background(RoundedRectangle(cornerRadius: theme.radiusSm).fill(theme.elevated))
                            }
                        }
                    }

                    if !msg.text.isEmpty {
                        Text(msg.text)
                            .font(theme.bodyFont(13))
                            .foregroundStyle(theme.textSecondary)
                            .textSelection(.enabled)
                    } else if msg.isStreaming {
                        Text("Waiting for response…")
                            .font(theme.bodyFont(12.5))
                            .foregroundStyle(theme.textMuted)
                    }

                    // Approval-gated executable Cleanup Proposal cards
                    if !msg.proposals.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(msg.proposals) { prop in
                                proposalCard(prop, messageId: msg.id)
                            }
                        }
                    }

                    if !msg.isStreaming, let act = msg.actionTitle, let target = msg.actionTargetScreen {
                        SecondaryActionButton(title: act, icon: "arrow.right") {
                            model.navigate(target)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func permissionCard(_ req: AcpPermissionRequest) -> some View {
        SurfacePanel(elevated: true, padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: "hand.raised.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(theme.warning)
                    Text("Approval Required")
                        .font(theme.displayFont(12.5, weight: .bold))
                        .foregroundStyle(theme.textPrimary)
                    Spacer()
                    Text(req.toolKind.rawValue.capitalized)
                        .font(theme.monoFont(10.5))
                        .foregroundStyle(theme.textMuted)
                }
                Text(req.title)
                    .font(theme.bodyFont(12.5))
                    .foregroundStyle(theme.textSecondary)
                HStack(spacing: 8) {
                    ForEach(req.options) { opt in
                        if opt.kind.isAllow {
                            PrimaryActionButton(title: opt.label, icon: "checkmark") {
                                model.resolveAiPermission(requestId: req.requestId, resolution: .selected(optionId: opt.optionId))
                            }
                        } else {
                            SecondaryActionButton(title: opt.label, icon: "xmark") {
                                model.resolveAiPermission(requestId: req.requestId, resolution: .selected(optionId: opt.optionId))
                            }
                        }
                    }
                    if req.options.isEmpty {
                        SecondaryActionButton(title: "Decline", icon: "xmark") {
                            model.resolveAiPermission(requestId: req.requestId, resolution: .declined)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func proposalCard(_ prop: AcpCleanupProposal, messageId: UUID) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "sparkles")
                    .font(.system(size: 11))
                    .foregroundStyle(theme.accent)
                Text(prop.title)
                    .font(theme.bodyFont(12.5, weight: .semibold))
                    .foregroundStyle(theme.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(prop.riskLabel)
                    .font(theme.monoFont(10.5))
                    .foregroundStyle(theme.textMuted)
                Spacer()
                Text(model.formatBytes(prop.estimatedBytes))
                    .font(theme.monoFont(12, weight: .medium))
                    .foregroundStyle(theme.textPrimary)
            }
            Text(prop.reason)
                .font(theme.bodyFont(11.5))
                .foregroundStyle(theme.textSecondary)
                .lineLimit(2)
            if let firstPath = prop.targetPaths.first {
                Text(prop.targetPaths.count == 1 ? compactDisplayPath(firstPath) : "\(compactDisplayPath(firstPath)) (+\(prop.targetPaths.count - 1) more)")
                    .font(theme.monoFont(10.5))
                    .foregroundStyle(theme.textMuted)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            HStack(spacing: 8) {
                switch prop.status {
                case .pending:
                    PrimaryActionButton(
                        title: model.isDryRunMode ? "Preview Cleanup" : "Approve & Trash",
                        icon: model.isDryRunMode ? "eye" : "trash"
                    ) {
                        model.approveAiProposal(prop.id, messageId: messageId)
                    }
                    SecondaryActionButton(title: "Decline", icon: "xmark") {
                        model.declineAiProposal(prop.id, messageId: messageId)
                    }
                case .executed:
                    Label("Moved to Trash · Verified", systemImage: "checkmark.circle.fill")
                        .font(theme.monoFont(11, weight: .medium))
                        .foregroundStyle(theme.success)
                case .dryRunComplete:
                    Label("Dry-Run Logged · No files moved", systemImage: "eye")
                        .font(theme.monoFont(11, weight: .medium))
                        .foregroundStyle(theme.warning)
                case .declined:
                    Text("Declined")
                        .font(theme.monoFont(11))
                        .foregroundStyle(theme.textMuted)
                case .blocked:
                    Text("Blocked by protection guard")
                        .font(theme.monoFont(11))
                        .foregroundStyle(theme.danger)
                }
                Spacer()
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: theme.radiusSm).fill(theme.elevated))
        .overlay(RoundedRectangle(cornerRadius: theme.radiusSm).strokeBorder(theme.panelBorder, lineWidth: theme.isHighContrast ? 1.5 : 1))
    }

    private func planIcon(for status: AcpPlanEntryStatus) -> String {
        switch status {
        case .completed: return "checkmark"
        case .inProgress: return "circle.inset.filled"
        default: return "circle"
        }
    }

    private func planColor(for status: AcpPlanEntryStatus) -> Color {
        switch status {
        case .completed: return theme.success
        case .inProgress: return theme.accent
        default: return theme.textMuted
        }
    }

    private func toolDotColor(for status: AcpToolCallStatus) -> Color {
        switch status {
        case .completed: return theme.success
        case .failed: return theme.danger
        case .inProgress: return theme.accent
        default: return theme.textMuted
        }
    }

    private func toolStatusLabel(for status: AcpToolCallStatus) -> String {
        switch status {
        case .completed: return "Done"
        case .failed: return "Failed"
        case .inProgress: return "Running"
        case .pending: return "Queued"
        case .other: return "Active"
        }
    }

    private func quickChip(_ text: String) -> some View {
        Button { model.submitAiPrompt(text, agent: model.selectedAiAgent) } label: {
            Text(text)
                .font(theme.bodyFont(11.5))
                .foregroundStyle(theme.isHighContrast ? theme.textPrimary : theme.textSecondary)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(RoundedRectangle(cornerRadius: theme.radiusSm).fill(theme.surface))
                .overlay(RoundedRectangle(cornerRadius: theme.radiusSm).strokeBorder(theme.panelBorder, lineWidth: theme.isHighContrast ? 1.5 : 1))
        }
        .buttonStyle(.plain)
    }

    private func submit() {
        let q = draftPrompt
        draftPrompt = ""
        model.submitAiPrompt(q, agent: model.selectedAiAgent)
    }
}

// MARK: - Screen 02: Storage -> Deep Cleanup (Storage Forge Home — 100% Live)

struct StorageForgeScreen: View {
    @Environment(\.uiTheme) private var theme
    let model: FerroAppModel
    @State private var confirmReclaim = false
    @State private var expandedStrataIds: Set<String> = []

    private var maxBytes: Int64 { max(1, model.strata.map(\.bytes).max() ?? 1) }

    private func displayedBytes(for item: StrataScanResult) -> Int64 {
        if let targets = model.strataTargets[item.id], !targets.isEmpty {
            if model.isStrataEnabled(item.id) {
                return targets.filter(\.enabled).reduce(0) { $0 + $1.bytes }
            }
            return targets.reduce(0) { $0 + $1.bytes }
        }
        return item.bytes
    }

    private var selectedTotalBytes: Int64 {
        model.totalSelectedReclaimBytes
    }

    var body: some View {
        VStack(spacing: 14) {
            HStack(spacing: 18) {
                SurfacePanel(elevated: false, padding: 24) {
                    VStack(spacing: 22) {
                        Spacer(minLength: 4)
                        RadialMeterControl(
                            fraction: model.volume.usedFraction,
                            primaryValue: model.formatBytes(model.volume.freeBytes),
                            subtitle: "available of \(model.formatBytes(model.volume.totalBytes))",
                            detail: "\(model.volume.name) · APFS · \(model.volume.percentLabel)"
                        )
                        HStack(spacing: 10) {
                            PrimaryActionButton(
                                title: model.isScanningStrata
                                    ? "Scanning…"
                                    : (model.isDryRunMode
                                        ? "Preview Reclaim \(model.formatBytes(selectedTotalBytes))"
                                        : "Reclaim \(model.formatBytes(selectedTotalBytes))"),
                                icon: model.isDryRunMode ? "eye" : "sparkles",
                                disabled: model.isScanningStrata || selectedTotalBytes <= 0
                            ) {
                                confirmReclaim = true
                            }
                            SecondaryActionButton(title: "Rescan", icon: "arrow.clockwise", disabled: model.isScanningStrata) {
                                model.runStrataScan()
                            }
                        }
                        Spacer(minLength: 4)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .frame(width: 370)

                ScrollView {
                    VStack(spacing: 12) {
                        if model.strata.isEmpty {
                            SurfacePanel(padding: 24) {
                                HStack(spacing: 12) {
                                    ProgressView().controlSize(.small)
                                    Text("Scanning real macOS caches, build targets, and logs in parallel…")
                                        .font(theme.bodyFont(13))
                                        .foregroundStyle(theme.textSecondary)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        } else {
                            ForEach(model.strata) { item in
                                let targets = model.strataTargets[item.id] ?? []
                                let isExpanded = expandedStrataIds.contains(item.id)
                                let isOn = model.isStrataEnabled(item.id)
                                let rowBytes = displayedBytes(for: item)

                                ExpandableStrataCard(
                                    item: item,
                                    targets: targets,
                                    ruleSummary: model.ruleSummary(forStratum: item.id),
                                    estimateText: model.formatBytes(rowBytes),
                                    fillFraction: max(0.06, Double(rowBytes) / Double(maxBytes)),
                                    isOn: isOn,
                                    isExpanded: isExpanded,
                                    formatBytes: { model.formatBytes($0) },
                                    onToggleStratum: { model.toggle(item.id) },
                                    onToggleExpand: {
                                        guard !targets.isEmpty else { return }
                                        withAnimation(.easeOut(duration: 0.16)) {
                                            if isExpanded {
                                                expandedStrataIds.remove(item.id)
                                            } else {
                                                expandedStrataIds.insert(item.id)
                                            }
                                        }
                                    },
                                    onToggleTarget: { targetId in
                                        model.toggleCleanupTarget(stratumId: item.id, targetId: targetId)
                                    }
                                )
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity)
            }

            HStack(spacing: 8) {
                Image(systemName: "shield.checkered").font(.system(size: 12)).foregroundStyle(theme.success)
                Text("Protected paths locked (SIP + System) · Safe Trash move + Audit Log enabled")
                    .font(theme.bodyFont(11.5)).foregroundStyle(theme.textMuted)
                Spacer()
                Text(model.bridgeConnected ? "Ferro Core · Live" : "Standby")
                    .font(theme.monoFont(11)).foregroundStyle(theme.textMuted)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(RoundedRectangle(cornerRadius: theme.radiusSm).fill(theme.surface))
            .overlay(RoundedRectangle(cornerRadius: theme.radiusSm).strokeBorder(theme.borderSubtle, lineWidth: 1))
        }
        .padding(18)
        .confirmationDialog(
            model.isDryRunMode
                ? "Run dry-run cleanup preview?"
                : "Move selected caches to Trash?",
            isPresented: $confirmReclaim
        ) {
            if model.isDryRunMode {
                Button("Run Dry-Run Preview") { model.reclaimSelectedStrata() }
            } else {
                Button("Move to Trash", role: .destructive) { model.reclaimSelectedStrata() }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(
                model.isDryRunMode
                    ? "Dry-Run Only mode is active. No files will be moved or deleted; a verified preview receipt will be logged in Activity."
                    : "Protected system paths and Downloads are never deleted automatically. Items are moved safely to macOS Trash."
            )
        }
    }
}

private struct ExpandableStrataCard: View {
    @Environment(\.uiTheme) private var theme
    let item: StrataScanResult
    let targets: [CleanupTargetItem]
    let ruleSummary: String
    let estimateText: String
    let fillFraction: Double
    let isOn: Bool
    let isExpanded: Bool
    let formatBytes: (Int64) -> String
    let onToggleStratum: () -> Void
    let onToggleExpand: () -> Void
    let onToggleTarget: (String) -> Void

    private var activeTargetCount: Int {
        isOn ? targets.filter(\.enabled).count : 0
    }

    private func riskTint(for label: String) -> Color {
        switch label.lowercased() {
        case "safe": return theme.success
        case "caution": return theme.warning
        default: return theme.textSecondary
        }
    }

    var body: some View {
        SurfacePanel(elevated: false, highlighted: isExpanded, padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 12) {
                    Button(action: onToggleExpand) {
                        HStack(spacing: 12) {
                            Image(systemName: "chevron.right")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(targets.isEmpty ? Color.clear : theme.textMuted)
                                .rotationEffect(.degrees(isExpanded ? 90 : 0))
                                .frame(width: 12)

                            Image(systemName: item.icon)
                                .font(.system(size: 18, weight: .medium))
                                .foregroundStyle(isOn ? theme.textPrimary : theme.textMuted)
                                .frame(width: 26)

                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(item.title)
                                            .font(theme.displayFont(14.5, weight: .bold))
                                            .foregroundStyle(theme.textPrimary)
                                        Text(
                                            targets.isEmpty
                                                ? "\(item.subtitle) · \(item.fileCount.formatted()) files"
                                                : "\(item.subtitle) · \(activeTargetCount) / \(targets.count) targets · \(item.fileCount.formatted()) files"
                                        )
                                        .font(theme.bodyFont(11.5))
                                        .foregroundStyle(theme.textMuted)
                                        .lineLimit(1)
                                    }
                                    Spacer()
                                    Text(estimateText)
                                        .font(theme.monoFont(12.5, weight: .medium))
                                        .foregroundStyle(isOn ? theme.textPrimary : theme.textMuted)
                                }
                                GeometryReader { geo in
                                    ZStack(alignment: .leading) {
                                        Capsule().fill(theme.meterTrack)
                                        Capsule()
                                            .fill(isOn ? theme.accent : theme.borderStrong)
                                            .frame(width: max(8, geo.size.width * CGFloat(fillFraction)))
                                    }
                                }
                                .frame(height: 6)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(ruleSummary.isEmpty ? item.subtitle : ruleSummary)

                    ThemedSwitch(
                        isOn: isOn,
                        accessibilityLabel: item.title,
                        action: onToggleStratum
                    )
                }

                if isExpanded && !targets.isEmpty {
                    Divider().overlay(theme.borderSubtle)

                    VStack(spacing: 6) {
                        ForEach(targets) { target in
                            let active = isOn && target.enabled
                            let tooltipText = target.ruleDescription.map { desc in
                                desc.isEmpty ? compactDisplayPath(target.path) : desc
                            } ?? compactDisplayPath(target.path)

                            Button { onToggleTarget(target.id) } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: target.enabled ? "checkmark.square.fill" : "square")
                                        .font(.system(size: 13))
                                        .foregroundStyle(active ? theme.accent : theme.textMuted)
                                        .frame(width: 16)

                                    VStack(alignment: .leading, spacing: 2) {
                                        HStack(spacing: 6) {
                                            Text(target.label)
                                                .font(theme.bodyFont(12, weight: .medium))
                                                .foregroundStyle(active ? theme.textPrimary : theme.textSecondary)
                                                .lineLimit(1)
                                            if let risk = target.riskLabel, !risk.isEmpty {
                                                let tint = riskTint(for: risk)
                                                Text(risk)
                                                    .font(theme.monoFont(9.5, weight: .medium))
                                                    .foregroundStyle(tint)
                                                    .padding(.horizontal, 5)
                                                    .padding(.vertical, 1)
                                                    .background(
                                                        RoundedRectangle(cornerRadius: max(3, theme.radiusSm - 2), style: .continuous)
                                                            .fill(tint.opacity(theme.isHighContrast ? 0.22 : 0.12))
                                                    )
                                                    .overlay(
                                                        RoundedRectangle(cornerRadius: max(3, theme.radiusSm - 2), style: .continuous)
                                                            .strokeBorder(theme.isHighContrast ? tint : Color.clear, lineWidth: 1)
                                                    )
                                                    .fixedSize(horizontal: true, vertical: true)
                                            }
                                        }
                                        Text("\(compactDisplayPath(target.path)) · \(target.fileCount.formatted()) files")
                                            .font(theme.monoFont(10.5))
                                            .foregroundStyle(theme.textMuted)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                    }

                                    Spacer(minLength: 8)

                                    Text(formatBytes(target.bytes))
                                        .font(theme.monoFont(11.5, weight: .medium))
                                        .foregroundStyle(active ? theme.textPrimary : theme.textMuted)
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(
                                    RoundedRectangle(cornerRadius: theme.radiusSm, style: .continuous)
                                        .fill(theme.isDark ? theme.canvas.opacity(0.65) : theme.elevated.opacity(0.75))
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: theme.radiusSm, style: .continuous)
                                        .strokeBorder(active ? theme.controlBorder : theme.panelBorder, lineWidth: theme.isHighContrast ? 1.5 : 1)
                                )
                                .opacity(isOn ? 1.0 : 0.55)
                            }
                            .buttonStyle(.plain)
                            .help(tooltipText)
                        }
                    }
                    .padding(.leading, 24)
                }
            }
        }
    }
}

// MARK: - Screen 03: Files -> Large Files (Live Streaming File Radar)

struct FileRadarScreen: View {
    @Environment(\.uiTheme) private var theme
    let model: FerroAppModel
    @State private var selectedId: String? = nil
    @State private var quickLookURL: URL? = nil
    @State private var searchQuery: String = ""
    @FocusState private var isSearchFocused: Bool

    private static let minSizeOptions: [ThemedMenuOption<Int>] = [
        ThemedMenuOption(value: 50, label: "≥ 50 MB"),
        ThemedMenuOption(value: 100, label: "≥ 100 MB"),
        ThemedMenuOption(value: 500, label: "≥ 500 MB"),
        ThemedMenuOption(value: 1024, label: "≥ 1 GB"),
    ]

    private static let categoryOptions: [ThemedMenuOption<String>] = [
        ThemedMenuOption(value: "all", label: "All"),
        ThemedMenuOption(value: "video", label: "Video"),
        ThemedMenuOption(value: "archives", label: "Archives"),
        ThemedMenuOption(value: "images", label: "Disk Images"),
        ThemedMenuOption(value: "models", label: "Models"),
        ThemedMenuOption(value: "packages", label: "Packages"),
    ]

    private var visibleFiles: [LargeFileItem] {
        model.filteredLargeFiles(matching: searchQuery)
    }

    private var selectedFile: LargeFileItem? {
        let items = visibleFiles
        if let id = selectedId, let hit = items.first(where: { $0.id == id }) { return hit }
        return items.first
    }

    private var hasActiveFilter: Bool {
        model.largeFileCategory != "all" || !searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var canTrashSelected: Bool {
        guard let cur = selectedFile else { return false }
        return !SafetyGuard.isProtectedPath(cur.path)
    }

    private func stepFileSelection(delta: Int, in files: [LargeFileItem]) {
        guard !files.isEmpty else { return }
        let curIndex = selectedId.flatMap { id in files.firstIndex(where: { $0.id == id }) } ?? 0
        let nextIndex = min(files.count - 1, max(0, curIndex + delta))
        selectedId = files[nextIndex].id
    }

    var body: some View {
        let files = visibleFiles
        let peakBytes = max(Int64(1), files.first?.bytes ?? 1)

        VStack(spacing: 14) {
            SurfacePanel(padding: 12) {
                VStack(spacing: 8) {
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(theme.meterTrack)
                            Capsule()
                                .fill(LinearGradient(colors: [theme.accent.opacity(0.35), theme.accent], startPoint: .leading, endPoint: .trailing))
                                .frame(width: geo.size.width * (model.largeScanProgress.isRunning ? 0.65 : 1.0))
                        }
                    }
                    .frame(height: 4)

                    HStack(spacing: 10) {
                        Circle()
                            .fill(model.largeScanProgress.isRunning ? theme.accent : (model.largeScanWasStopped ? theme.textMuted : theme.success))
                            .frame(width: 7, height: 7)
                        Text("Found \(model.largeScanProgress.matchingCount.formatted()) files ≥ \(model.largeFileMinMB == 1024 ? "1 GB" : "\(model.largeFileMinMB) MB") · \(model.formatBytes(model.largeScanProgress.matchingBytes)) (\(model.largeScanProgress.filesChecked.formatted()) checked · \(String(format: "%.1fs", model.largeScanProgress.elapsedSeconds)))")
                            .font(theme.monoFont(12, weight: .medium))
                            .foregroundStyle(theme.textPrimary)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)

                        if model.largeScanProgress.isRunning {
                            Text(compactDisplayPath(model.largeScanProgress.currentPath))
                                .font(theme.monoFont(11))
                                .foregroundStyle(theme.textMuted)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .frame(minWidth: 48, maxWidth: .infinity, alignment: .leading)
                                .layoutPriority(-1)
                        } else {
                            if model.largeScanWasStopped {
                                Text("Stopped")
                                    .font(theme.monoFont(11, weight: .medium))
                                    .foregroundStyle(theme.textMuted)
                                    .lineLimit(1)
                                    .fixedSize(horizontal: true, vertical: false)
                            } else if model.largeScanProgress.filesChecked > 0 {
                                Text("Complete")
                                    .font(theme.monoFont(11, weight: .medium))
                                    .foregroundStyle(theme.success)
                                    .lineLimit(1)
                                    .fixedSize(horizontal: true, vertical: false)
                            }
                            Spacer(minLength: 6)
                        }

                        ThemedMenuPicker(
                            selection: model.largeScanRoot,
                            options: scopeMenuOptions(volumes: model.mountedVolumes),
                            icon: "externaldrive",
                            fallbackLabel: fallbackScopeLabel(model.largeScanRoot),
                            width: 176
                        ) { path in
                            model.startLargeFileScan(root: path)
                        }

                        SecondaryActionButton(title: "Folder…", icon: "folder") {
                            model.pickFolder(title: "Choose folder to scan for large files") { path in
                                model.startLargeFileScan(root: path)
                            }
                        }

                        ThemedMenuPicker(
                            selection: model.largeFileMinMB,
                            options: Self.minSizeOptions,
                            fallbackLabel: "≥ \(model.largeFileMinMB) MB",
                            width: 116
                        ) { minMB in
                            model.largeFileMinMB = minMB
                            model.startLargeFileScan()
                        }

                        SecondaryActionButton(
                            title: model.largeScanProgress.isRunning ? "Stop" : "Scan",
                            icon: model.largeScanProgress.isRunning ? "stop.fill" : "magnifyingglass"
                        ) {
                            if model.largeScanProgress.isRunning {
                                model.stopLargeFileScan()
                            } else {
                                model.startLargeFileScan()
                            }
                        }
                    }

                    Divider().overlay(theme.borderSubtle)

                    HStack(spacing: 10) {
                        HStack(spacing: 6) {
                            Image(systemName: "magnifyingglass")
                                .font(.system(size: 11))
                                .foregroundStyle(theme.textMuted)
                            TextField("Filter large files…", text: $searchQuery)
                                .textFieldStyle(.plain)
                                .font(theme.bodyFont(12.5))
                                .foregroundStyle(theme.textPrimary)
                                .focused($isSearchFocused)
                            if !searchQuery.isEmpty {
                                Button { searchQuery = "" } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .font(.system(size: 11))
                                        .foregroundStyle(theme.textMuted)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(RoundedRectangle(cornerRadius: theme.radiusSm).fill(theme.isDark ? theme.canvas : theme.elevated.opacity(0.65)))
                        .overlay(RoundedRectangle(cornerRadius: theme.radiusSm).strokeBorder(theme.panelBorder, lineWidth: 1))
                        .frame(width: 210)

                        ThemedSegmentedControl(
                            selection: model.largeFileCategory,
                            options: Self.categoryOptions
                        ) { model.setLargeFileCategory($0) }

                        Spacer(minLength: 6)

                        if !model.largeFiles.isEmpty {
                            Text(hasActiveFilter ? "\(files.count) of \(model.largeFiles.count)" : "\(files.count) files")
                                .font(theme.monoFont(11))
                                .foregroundStyle(theme.textMuted)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                    }
                }
            }

            HStack(spacing: 14) {
                SurfacePanel(padding: 10) {
                    if files.isEmpty {
                        VStack(spacing: 10) {
                            Spacer()
                            if model.largeScanProgress.isRunning && model.largeFiles.isEmpty {
                                ProgressView()
                                Text("Scanning \(compactDisplayPath(model.largeScanRoot)) for files ≥ \(model.largeFileMinMB) MB…")
                                    .font(theme.bodyFont(13))
                                    .foregroundStyle(theme.textSecondary)
                            } else if hasActiveFilter && !model.largeFiles.isEmpty {
                                Text("No large files match the current filter.")
                                    .font(theme.bodyFont(13))
                                    .foregroundStyle(theme.textSecondary)
                                SecondaryActionButton(title: "Clear Filters", icon: "xmark") {
                                    searchQuery = ""
                                    model.setLargeFileCategory("all")
                                }
                            } else {
                                Text("No files ≥ \(model.largeFileMinMB) MB found in \(compactDisplayPath(model.largeScanRoot)).")
                                    .font(theme.bodyFont(13))
                                    .foregroundStyle(theme.textSecondary)
                                PrimaryActionButton(title: "Start Large File Scan", icon: "magnifyingglass") { model.startLargeFileScan() }
                            }
                            Spacer()
                        }
                        .frame(maxWidth: .infinity)
                    } else {
                        ScrollViewReader { proxy in
                            ScrollView {
                                LazyVStack(spacing: 6) {
                                    ForEach(files) { item in
                                        let active = item.id == selectedFile?.id
                                        Button { selectedId = item.id } label: {
                                            VStack(spacing: 0) {
                                                HStack(spacing: 10) {
                                                    Image(nsImage: IconCache.icon(forPath: item.path, size: 24))
                                                        .resizable()
                                                        .frame(width: 22, height: 22)
                                                    VStack(alignment: .leading, spacing: 2) {
                                                        Text(item.name)
                                                            .font(theme.bodyFont(13, weight: .semibold))
                                                            .foregroundStyle(theme.textPrimary)
                                                            .lineLimit(1)
                                                            .truncationMode(.middle)
                                                        Text(compactDisplayPath(item.path))
                                                            .font(theme.monoFont(11))
                                                            .foregroundStyle(theme.textMuted)
                                                            .lineLimit(1)
                                                            .truncationMode(.middle)
                                                    }
                                                    .frame(maxWidth: .infinity, alignment: .leading)
                                                    Text(model.formatBytes(item.bytes))
                                                        .font(theme.monoFont(12.5, weight: .medium))
                                                        .foregroundStyle(active ? theme.accent : theme.textPrimary)
                                                        .lineLimit(1)
                                                        .fixedSize(horizontal: true, vertical: false)
                                                }
                                                .padding(.horizontal, 12)
                                                .padding(.top, 9)
                                                .padding(.bottom, 7)

                                                // Crisp 2 pt proportional heat rail (pure vector Shape, zero Canvas/Metal pool)
                                                ZStack(alignment: .leading) {
                                                    Rectangle()
                                                        .fill(theme.meterTrack.opacity(0.75))
                                                    ProportionalBarShape(
                                                        fraction: max(0.03, Double(item.bytes) / Double(peakBytes)),
                                                        minWidth: 6,
                                                        cornerRadius: 0
                                                    )
                                                    .fill(active ? theme.accent : theme.borderStrong)
                                                }
                                                .frame(height: 2)
                                            }
                                            .background(
                                                RoundedRectangle(cornerRadius: theme.radiusSm, style: .continuous)
                                                    .fill(active ? theme.accent.opacity(theme.isDark ? 0.14 : 0.08) : (theme.isDark ? theme.canvas.opacity(0.6) : theme.surface))
                                            )
                                            .clipShape(RoundedRectangle(cornerRadius: theme.radiusSm, style: .continuous))
                                            .overlay(
                                                RoundedRectangle(cornerRadius: theme.radiusSm, style: .continuous)
                                                    .strokeBorder(active ? theme.accent : theme.panelBorder, lineWidth: active ? (theme.isHighContrast ? 1.5 : 1.2) : 1)
                                            )
                                        }
                                        .buttonStyle(.plain)
                                        .id(item.id)
                                    }
                                }
                            }
                            .onChange(of: selectedId) { _, nextId in
                                if let nextId {
                                    proxy.scrollTo(nextId)
                                }
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity)

                SurfacePanel(elevated: true, padding: 18) {
                    VStack(alignment: .leading, spacing: 14) {
                        if let cur = selectedFile {
                            HStack {
                                Spacer()
                                Image(nsImage: IconCache.icon(forPath: cur.path, size: 72))
                                    .resizable()
                                    .frame(width: 72, height: 72)
                                Spacer()
                            }
                            Text(cur.name).font(theme.displayFont(16, weight: .bold)).foregroundStyle(theme.textPrimary).lineLimit(2)
                            VStack(spacing: 8) {
                                metaLine("Size", model.formatBytes(cur.bytes))
                                metaLine("Kind", cur.kind)
                                metaLine("Modified", cur.modifiedLabel)
                                metaLine("Path", compactDisplayPath(cur.path))
                            }
                            if SafetyGuard.isProtectedPath(cur.path) {
                                HStack(spacing: 6) {
                                    Image(systemName: "lock.fill").font(.system(size: 11)).foregroundStyle(theme.warning)
                                    Text("Protected system path cannot be moved to Trash.")
                                        .font(theme.bodyFont(11.5))
                                        .foregroundStyle(theme.textMuted)
                                }
                            }
                            Spacer()
                        } else {
                            Spacer()
                            VStack(spacing: 6) {
                                Image(systemName: "doc.text.magnifyingglass")
                                    .font(.system(size: 26))
                                    .foregroundStyle(theme.textMuted)
                                Text("Select a file to inspect metadata.")
                                    .font(theme.bodyFont(13))
                                    .foregroundStyle(theme.textMuted)
                            }
                            .frame(maxWidth: .infinity)
                            Spacer()
                        }

                        VStack(spacing: 8) {
                            HStack(spacing: 8) {
                                SecondaryActionButton(title: "Quick Look", icon: "eye", disabled: selectedFile == nil) {
                                    if let cur = selectedFile {
                                        quickLookURL = URL(fileURLWithPath: cur.path)
                                    }
                                }
                                SecondaryActionButton(title: "Reveal in Finder", icon: "folder", disabled: selectedFile == nil) {
                                    if let cur = selectedFile {
                                        NSWorkspace.shared.selectFile(cur.path, inFileViewerRootedAtPath: "")
                                    }
                                }
                                Spacer(minLength: 0)
                            }
                            HStack {
                                Text("Space to Quick Look")
                                    .font(theme.monoFont(10.5))
                                    .foregroundStyle(theme.textMuted)
                                Spacer()
                                PrimaryActionButton(
                                    title: model.isDryRunMode ? "Preview Trash" : "Move to Trash",
                                    icon: model.isDryRunMode ? "eye" : "trash",
                                    disabled: !canTrashSelected
                                ) {
                                    if let cur = selectedFile {
                                        model.trashSinglePath(cur.path, title: "Large File Cleanup · \(cur.name)")
                                    }
                                }
                            }
                        }
                    }
                }
                .frame(width: 340)
            }
        }
        .padding(18)
        .quickLookPreview($quickLookURL)
        .focusable()
        .focusEffectDisabled()
        .onKeyPress(.space) {
            guard !isSearchFocused, let cur = selectedFile else { return .ignored }
            let target = URL(fileURLWithPath: cur.path)
            quickLookURL = (quickLookURL == target) ? nil : target
            return .handled
        }
        .onKeyPress(.upArrow) {
            guard !isSearchFocused, !files.isEmpty else { return .ignored }
            stepFileSelection(delta: -1, in: files)
            return .handled
        }
        .onKeyPress(.downArrow) {
            guard !isSearchFocused, !files.isEmpty else { return .ignored }
            stepFileSelection(delta: 1, in: files)
            return .handled
        }
    }

    private func metaLine(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label).font(theme.bodyFont(12)).foregroundStyle(theme.textMuted)
            Spacer()
            Text(value).font(theme.monoFont(11.5)).foregroundStyle(theme.textPrimary).lineLimit(1).truncationMode(.middle)
        }
    }
}

// MARK: - Screen 04: Files -> Duplicates (Live Two-Phase SHA-256 Cluster Studio)

struct DuplicatesStudioScreen: View {
    @Environment(\.uiTheme) private var theme
    let model: FerroAppModel
    @State private var selectedClusterId: String? = nil
    @State private var quickLookURL: URL? = nil

    private static let minSizeOptions: [ThemedMenuOption<Int>] = [
        ThemedMenuOption(value: 200, label: "≥ 200 KB"),
        ThemedMenuOption(value: 1024, label: "≥ 1 MB"),
        ThemedMenuOption(value: 10240, label: "≥ 10 MB"),
    ]

    private static let keepRuleOptions: [ThemedMenuOption<String>] = [
        ThemedMenuOption(value: "newest", label: "Keep Newest"),
        ThemedMenuOption(value: "oldest", label: "Keep Oldest"),
        ThemedMenuOption(value: "shortest", label: "Shortest Path"),
    ]

    private var selectedCluster: DuplicateCluster? {
        if let id = selectedClusterId, let hit = model.duplicateClusters.first(where: { $0.id == id }) { return hit }
        return model.duplicateClusters.first
    }

    private var toolbarStatusText: String {
        if model.isScanningDuplicates {
            return "Scope: \(compactDisplayPath(model.duplicateScanRoot))"
        }
        if !model.duplicateScanProgressText.isEmpty && model.totalDuplicateClusterCount == 0 {
            return model.duplicateScanProgressText
        }
        return "Scope: \(compactDisplayPath(model.duplicateScanRoot))"
    }

    private func stepClusterSelection(delta: Int) {
        let clusters = model.duplicateClusters
        guard !clusters.isEmpty else { return }
        let curIndex = selectedClusterId.flatMap { id in clusters.firstIndex(where: { $0.id == id }) } ?? 0
        let nextIndex = min(clusters.count - 1, max(0, curIndex + delta))
        selectedClusterId = clusters[nextIndex].id
    }

    private func keptCopyId(in cluster: DuplicateCluster) -> String {
        switch model.dupRule {
        case "oldest": return cluster.copies.min(by: { $0.modified < $1.modified })?.id ?? cluster.copies[0].id
        case "shortest": return cluster.copies.min(by: { $0.path.count < $1.path.count })?.id ?? cluster.copies[0].id
        default: return cluster.copies.max(by: { $0.modified < $1.modified })?.id ?? cluster.copies[0].id
        }
    }

    var body: some View {
        VStack(spacing: 14) {
            // Full-width top toolbar bar above 2-pane split (prevents wrapping inside narrow left rail)
            SurfacePanel(padding: 12) {
                VStack(spacing: 8) {
                    if model.isScanningDuplicates {
                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Capsule().fill(theme.canvas)
                                Capsule()
                                    .fill(LinearGradient(colors: [theme.accent.opacity(0.35), theme.accent], startPoint: .leading, endPoint: .trailing))
                                    .frame(width: geo.size.width * 0.58)
                            }
                        }
                        .frame(height: 4)
                    }

                    HStack(spacing: 10) {
                        Circle()
                            .fill(model.isScanningDuplicates ? theme.accent : (model.totalDuplicateClusterCount == 0 ? theme.textMuted : theme.success))
                            .frame(width: 7, height: 7)

                        if model.totalDuplicateClusterCount > 0 {
                            HStack(spacing: 6) {
                                Text(model.formatBytes(model.totalDuplicateWastedBytes))
                                    .font(theme.numericFont(14, weight: .bold))
                                    .foregroundStyle(theme.accent)
                                Text("reclaimable")
                                    .font(theme.bodyFont(11.5))
                                    .foregroundStyle(theme.textMuted)
                                Text("·")
                                    .font(theme.monoFont(11))
                                    .foregroundStyle(theme.textMuted)
                                Text("\(model.totalDuplicateClusterCount) groups")
                                    .font(theme.numericFont(12.5, weight: .semibold))
                                    .foregroundStyle(theme.textPrimary)
                                Text("·")
                                    .font(theme.monoFont(11))
                                    .foregroundStyle(theme.textMuted)
                            }
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                        }

                        Text(toolbarStatusText)
                            .font(theme.monoFont(11.5, weight: .medium))
                            .foregroundStyle(model.totalDuplicateClusterCount > 0 ? theme.textMuted : theme.textPrimary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .frame(maxWidth: .infinity, alignment: .leading)

                        ThemedMenuPicker(
                            selection: model.duplicateScanRoot,
                            options: scopeMenuOptions(volumes: model.mountedVolumes),
                            icon: "externaldrive",
                            fallbackLabel: fallbackScopeLabel(model.duplicateScanRoot),
                            width: 176
                        ) { path in
                            model.startDuplicateScan(root: path)
                        }

                        SecondaryActionButton(title: "Folder…", icon: "folder") {
                            model.pickFolder(title: "Choose folder to scan for duplicates") { path in
                                model.startDuplicateScan(root: path)
                            }
                        }

                        ThemedMenuPicker(
                            selection: model.duplicateMinKB,
                            options: Self.minSizeOptions,
                            fallbackLabel: duplicateMinSizeLabel(model.duplicateMinKB),
                            width: 116
                        ) { minKB in
                            model.setDuplicateMinKB(minKB)
                            model.startDuplicateScan()
                        }

                        SecondaryActionButton(
                            title: model.isScanningDuplicates ? "Stop" : "Scan",
                            icon: model.isScanningDuplicates ? "stop.fill" : "magnifyingglass"
                        ) {
                            if model.isScanningDuplicates {
                                model.cancelDuplicateScan()
                            } else {
                                model.startDuplicateScan()
                            }
                        }
                    }
                }
            }

            HStack(spacing: 14) {
                SurfacePanel(padding: 12) {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("DUPLICATES")
                                .font(theme.monoFont(11, weight: .medium))
                                .foregroundStyle(theme.textMuted)
                            Spacer()
                            if model.isScanningDuplicates {
                                Text("Scanning…")
                                    .font(theme.monoFont(11))
                                    .foregroundStyle(theme.accent)
                            } else if !model.duplicateClusters.isEmpty {
                                Text("By wasted")
                                    .font(theme.monoFont(11))
                                    .foregroundStyle(theme.textMuted)
                            }
                        }

                        if model.isScanningDuplicates && model.duplicateClusters.isEmpty {
                            Text("Duplicate groups will appear here once verification finishes.")
                                .font(theme.bodyFont(12.5))
                                .foregroundStyle(theme.textMuted)
                                .padding(.top, 4)
                            Spacer()
                        } else if model.duplicateScanWasStopped && model.duplicateClusters.isEmpty {
                            Text("Scan stopped — click Scan to resume.")
                                .font(theme.bodyFont(12.5))
                                .foregroundStyle(theme.textSecondary)
                                .padding(.top, 4)
                            Spacer()
                        } else if model.duplicateClusters.isEmpty {
                            Text("No exact SHA-256 duplicates \(duplicateMinSizeLabel(model.duplicateMinKB)) in \(compactDisplayPath(model.duplicateScanRoot)).")
                                .font(theme.bodyFont(12.5))
                                .foregroundStyle(theme.textMuted)
                            Spacer()
                        } else {
                            ScrollViewReader { proxy in
                                ScrollView {
                                    LazyVStack(spacing: 8) {
                                        ForEach(model.duplicateClusters) { c in
                                            let active = c.id == selectedCluster?.id
                                            Button { selectedClusterId = c.id } label: {
                                                HStack(spacing: 10) {
                                                    if let samplePath = c.copies.first?.path {
                                                        Image(nsImage: IconCache.icon(forPath: samplePath, size: 24))
                                                            .resizable()
                                                            .frame(width: 22, height: 22)
                                                    }
                                                    VStack(alignment: .leading, spacing: 3) {
                                                        Text(c.name)
                                                            .font(theme.bodyFont(13, weight: .semibold))
                                                            .foregroundStyle(theme.textPrimary)
                                                            .lineLimit(1)
                                                            .truncationMode(.middle)
                                                        Text("\(c.copies.count) copies · \(model.formatBytes(c.wastedBytes)) wasted")
                                                            .font(theme.monoFont(11))
                                                            .foregroundStyle(active ? theme.accent : theme.textMuted)
                                                    }
                                                    Spacer(minLength: 0)
                                                }
                                                .frame(maxWidth: .infinity, alignment: .leading)
                                                .padding(11)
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
                                            .id(c.id)
                                        }
                                    }
                                }
                                .onChange(of: selectedClusterId) { _, nextId in
                                    if let nextId {
                                        proxy.scrollTo(nextId)
                                    }
                                }
                            }
                        }
                    }
                }
                .frame(width: 330)

                SurfacePanel(padding: 18) {
                    if let cur = selectedCluster {
                        let keepId = keptCopyId(in: cur)
                        let trashPaths = cur.copies.filter { $0.id != keepId }.map(\.path)
                        VStack(alignment: .leading, spacing: 14) {
                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(cur.name)
                                        .font(theme.displayFont(18, weight: .bold))
                                        .foregroundStyle(theme.textPrimary)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                    Text("\(model.formatBytes(cur.eachBytes)) each · SHA-256 verified identical").font(theme.monoFont(11.5)).foregroundStyle(theme.textMuted)
                                }
                                Spacer()
                                ThemedSegmentedControl(selection: model.dupRule, options: Self.keepRuleOptions) {
                                    model.dupRule = $0
                                }
                            }

                            ScrollView {
                                VStack(spacing: 8) {
                                    ForEach(cur.copies) { copy in
                                        let kept = copy.id == keepId
                                        HStack(spacing: 12) {
                                            Image(systemName: kept ? "lock.shield.fill" : "checkmark.square.fill")
                                                .font(.system(size: kept ? 14 : 13.5, weight: .medium))
                                                .foregroundStyle(kept ? theme.success : theme.accent)
                                                .frame(width: 18)
                                            VStack(alignment: .leading, spacing: 2) {
                                                Text(compactDisplayPath(copy.path))
                                                    .font(theme.monoFont(11.5))
                                                    .foregroundStyle(theme.textPrimary)
                                                    .lineLimit(1)
                                                    .truncationMode(.middle)
                                                Text("Modified \(copy.modifiedLabel)")
                                                    .font(theme.bodyFont(11))
                                                    .foregroundStyle(theme.textMuted)
                                            }
                                            Spacer()
                                            if kept {
                                                Text("Kept")
                                                    .font(theme.monoFont(11, weight: .medium))
                                                    .foregroundStyle(theme.success)
                                                    .padding(.horizontal, 8)
                                                    .padding(.vertical, 3)
                                                    .background(RoundedRectangle(cornerRadius: theme.radiusSm).fill(theme.success.opacity(theme.isHighContrast ? 0.22 : 0.14)))
                                                    .overlay(
                                                        RoundedRectangle(cornerRadius: theme.radiusSm)
                                                            .strokeBorder(theme.isHighContrast ? theme.success : Color.clear, lineWidth: 1)
                                                    )
                                            }
                                            Button {
                                                quickLookURL = URL(fileURLWithPath: copy.path)
                                            } label: {
                                                Image(systemName: "eye")
                                                    .font(.system(size: 12))
                                                    .foregroundStyle(theme.textSecondary)
                                                    .frame(width: 24, height: 24)
                                                    .contentShape(Rectangle())
                                            }
                                            .buttonStyle(.plain)
                                            .help("Quick Look copy")
                                        }
                                        .padding(12)
                                        .background(RoundedRectangle(cornerRadius: theme.radiusMd).fill(kept ? theme.canvas : theme.accent.opacity(theme.isHighContrast ? 0.16 : 0.08)))
                                        .overlay(
                                            RoundedRectangle(cornerRadius: theme.radiusMd)
                                                .strokeBorder(
                                                    kept ? theme.panelBorder : theme.accent.opacity(theme.isHighContrast ? 0.95 : 0.45),
                                                    lineWidth: theme.isHighContrast ? 1.5 : 1
                                                )
                                        )
                                    }
                                }
                            }

                            HStack(spacing: 10) {
                                Text("\(trashPaths.count) of \(cur.copies.count) copies selected · \(model.formatBytes(cur.wastedBytes)) \(model.isDryRunMode ? "preview" : "freed")")
                                    .font(theme.monoFont(12))
                                    .foregroundStyle(theme.textSecondary)
                                Spacer()
                                SecondaryActionButton(title: "Quick Look", icon: "eye", disabled: cur.copies.isEmpty) {
                                    if let sample = cur.copies.first {
                                        quickLookURL = URL(fileURLWithPath: sample.path)
                                    }
                                }
                                PrimaryActionButton(
                                    title: model.isDryRunMode ? "Preview Remove" : "Trash \(trashPaths.count) Copies",
                                    icon: model.isDryRunMode ? "eye" : "trash",
                                    disabled: trashPaths.isEmpty
                                ) {
                                    model.trashDuplicateCopies(trashPaths, clusterName: cur.name)
                                }
                            }
                        }
                    } else {
                        VStack(spacing: 10) {
                            Spacer()
                            if model.isScanningDuplicates {
                                ProgressView()
                                Text(model.duplicateScanProgressText.isEmpty ? "Hashing candidate duplicate buckets…" : model.duplicateScanProgressText)
                                    .font(theme.bodyFont(13))
                                    .foregroundStyle(theme.textSecondary)
                            } else if model.duplicateScanWasStopped {
                                Text("Scan stopped — click Scan to resume.")
                                    .font(theme.bodyFont(13))
                                    .foregroundStyle(theme.textSecondary)
                            } else {
                                Text("Run a two-phase SHA-256 scan to compare exact duplicate clusters.")
                                    .font(theme.bodyFont(13))
                                    .foregroundStyle(theme.textMuted)
                            }
                            Spacer()
                        }
                        .frame(maxWidth: .infinity)
                    }
                }
                .frame(maxWidth: .infinity)
            }
        }
        .padding(18)
        .quickLookPreview($quickLookURL)
        .focusable()
        .focusEffectDisabled()
        .onKeyPress(.space) {
            guard let sample = selectedCluster?.copies.first else { return .ignored }
            let target = URL(fileURLWithPath: sample.path)
            quickLookURL = (quickLookURL == target) ? nil : target
            return .handled
        }
        .onKeyPress(.upArrow) {
            guard !model.duplicateClusters.isEmpty else { return .ignored }
            stepClusterSelection(delta: -1)
            return .handled
        }
        .onKeyPress(.downArrow) {
            guard !model.duplicateClusters.isEmpty else { return .ignored }
            stepClusterSelection(delta: 1)
            return .handled
        }
    }
}

// MARK: - Screen 05: Storage -> Disk Sunburst (Live Interactive Drill-Down)

private struct SunburstArc: Identifiable {
    let slice: FolderSlice
    let index: Int
    let startOffsetDeg: Double // [0, 360) clockwise from 12 o'clock
    let endOffsetDeg: Double
    let fraction: Double

    var id: String { slice.id }
}

private struct SunburstWedgeShape: Shape {
    let startOffsetDeg: Double
    let endOffsetDeg: Double
    let innerRatio: CGFloat
    let outerRatio: CGFloat
    let outerExpand: CGFloat

    func path(in rect: CGRect) -> Path {
        guard rect.width > 0, rect.height > 0 else { return Path() }
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let baseOuter = min(rect.width, rect.height) * 0.44
        let rOuter = baseOuter * outerRatio + outerExpand
        let rInner = baseOuter * innerRatio
        guard rOuter > rInner else { return Path() }

        let gap = min(1.8, (endOffsetDeg - startOffsetDeg) * 0.18)
        let start = Angle.degrees(startOffsetDeg - 90.0)
        let end = Angle.degrees(endOffsetDeg - 90.0 - gap)

        var path = Path()
        path.addArc(center: center, radius: rOuter, startAngle: start, endAngle: end, clockwise: false)
        path.addArc(center: center, radius: rInner, startAngle: end, endAngle: start, clockwise: true)
        path.closeSubpath()
        return path
    }
}

private struct SunburstCenterHubShape: Shape {
    func path(in rect: CGRect) -> Path {
        guard rect.width > 0, rect.height > 0 else { return Path() }
        let baseOuter = min(rect.width, rect.height) * 0.44
        let rHub = max(0, baseOuter * 0.44 - 4)
        let center = CGPoint(x: rect.midX, y: rect.midY)
        return Path(ellipseIn: CGRect(x: center.x - rHub, y: center.y - rHub, width: rHub * 2, height: rHub * 2))
    }
}

private enum SunburstHitResult {
    case wedge(SunburstArc)
    case centerHub
    case outside
}

private struct SunburstBreadcrumbSegment: Identifiable, Hashable {
    let id: String
    let label: String
    let path: String
}

private struct SunburstBreadcrumbChip: View {
    @Environment(\.uiTheme) private var theme
    let segment: SunburstBreadcrumbSegment
    let isCurrent: Bool
    let action: () -> Void
    @State private var isHovered: Bool = false

    var body: some View {
        Button {
            guard !isCurrent else { return }
            action()
        } label: {
            Text(segment.label)
                .font(theme.monoFont(11.5, weight: isCurrent ? .semibold : .regular))
                .foregroundStyle(isCurrent ? theme.textPrimary : (isHovered ? theme.textPrimary : theme.textSecondary))
                .lineLimit(1)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(
                    RoundedRectangle(cornerRadius: theme.radiusSm, style: .continuous)
                        .fill(isCurrent ? theme.elevated : (isHovered ? theme.elevated : theme.surface))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: theme.radiusSm, style: .continuous)
                        .strokeBorder(
                            isCurrent ? theme.accent.opacity(theme.isHighContrast ? 1.0 : 0.65) : (isHovered ? theme.controlBorder : theme.panelBorder),
                            lineWidth: (isCurrent && theme.isHighContrast) ? 1.5 : 1
                        )
                )
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .allowsHitTesting(!isCurrent)
    }
}

struct DiskSunburstScreen: View {
    @Environment(\.uiTheme) private var theme
    let model: FerroAppModel
    @State private var selectedSliceId: String? = nil
    @State private var hoveredSliceId: String? = nil
    @State private var hoveredCenterHub: Bool = false
    @State private var hoverLocation: CGPoint? = nil

    private var breadcrumbSegments: [SunburstBreadcrumbSegment] {
        let std = URL(fileURLWithPath: model.sunburstRoot).standardizedFileURL.path
        var segments: [SunburstBreadcrumbSegment] = [
            SunburstBreadcrumbSegment(id: "/", label: "/", path: "/"),
        ]
        guard std != "/" else { return segments }
        var running = ""
        for part in std.split(separator: "/") {
            running += "/\(part)"
            segments.append(SunburstBreadcrumbSegment(id: running, label: String(part), path: running))
        }
        return segments
    }

    private var topSlices: [FolderSlice] { Array(model.sunburstSlices.prefix(8)) }
    private var totalBytes: Int64 { max(1, model.sunburstSlices.reduce(0) { $0 + $1.bytes }) }

    /// Shared polar geometry used by both vector Shape rendering and interactive hit-testing so angles never drift.
    private var sliceArcs: [SunburstArc] {
        let slices = topSlices
        guard !slices.isEmpty else { return [] }
        let sum = Double(max(1, slices.reduce(0) { $0 + $1.bytes }))
        let minDeg = slices.count <= 12 ? 6.0 : 3.0
        let reserved = minDeg * Double(slices.count)
        let distributable = max(0.0, 360.0 - reserved)

        var cursor = 0.0
        var result: [SunburstArc] = []
        result.reserveCapacity(slices.count)
        for (idx, slice) in slices.enumerated() {
            let frac = Double(slice.bytes) / sum
            let sweep = minDeg + frac * distributable
            let end = (idx == slices.count - 1) ? 360.0 : min(360.0, cursor + sweep)
            result.append(SunburstArc(
                slice: slice,
                index: idx,
                startOffsetDeg: cursor,
                endOffsetDeg: end,
                fraction: Double(slice.bytes) / Double(totalBytes)
            ))
            cursor = end
        }
        return result
    }

    private var activeFocusSlice: FolderSlice? {
        if let hoverId = hoveredSliceId, let hit = topSlices.first(where: { $0.id == hoverId }) {
            return hit
        }
        if let selId = selectedSliceId, let hit = topSlices.first(where: { $0.id == selId }) {
            return hit
        }
        return nil
    }

    private func hitTest(point: CGPoint, in size: CGSize) -> SunburstHitResult {
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        let dx = point.x - center.x
        let dy = point.y - center.y
        let radius = hypot(dx, dy)
        let rOuter = min(size.width, size.height) * 0.44
        let rInner = rOuter * 0.44

        if radius < rInner {
            return .centerHub
        }
        if radius > rOuter + 6 {
            return .outside
        }

        // Convert screen coordinates (y downward) to clockwise degrees from 12 o'clock [0, 360).
        let rawDeg = atan2(dy, dx) * 180.0 / .pi
        var clockwiseFromTop = rawDeg + 90.0
        if clockwiseFromTop < 0 { clockwiseFromTop += 360.0 }

        for arc in sliceArcs {
            if clockwiseFromTop >= arc.startOffsetDeg && clockwiseFromTop < arc.endOffsetDeg {
                return .wedge(arc)
            }
        }
        if let last = sliceArcs.last {
            return .wedge(last)
        }
        return .outside
    }

    private func handleTap(at location: CGPoint, in size: CGSize) {
        switch hitTest(point: location, in: size) {
        case .wedge(let arc):
            if selectedSliceId == arc.slice.id && arc.slice.isDirectory {
                selectedSliceId = nil
                hoveredSliceId = nil
                model.analyzeSunburst(at: arc.slice.path)
            } else {
                selectedSliceId = arc.slice.id
            }
        case .centerHub:
            if model.sunburstRoot != "/" {
                let parent = URL(fileURLWithPath: model.sunburstRoot).deletingLastPathComponent().path
                selectedSliceId = nil
                hoveredSliceId = nil
                model.analyzeSunburst(at: parent)
            }
        case .outside:
            selectedSliceId = nil
        }
    }

    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 8) {
                if model.sunburstRoot != "/" {
                    SecondaryActionButton(title: "Up", icon: "chevron.up") {
                        let parent = URL(fileURLWithPath: model.sunburstRoot).deletingLastPathComponent().path
                        selectedSliceId = nil
                        hoveredSliceId = nil
                        hoverLocation = nil
                        model.analyzeSunburst(at: parent)
                    }
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        let segments = breadcrumbSegments
                        ForEach(Array(segments.enumerated()), id: \.element.id) { idx, seg in
                            if idx > 0 {
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 8.5, weight: .semibold))
                                    .foregroundStyle(theme.textMuted)
                            }
                            SunburstBreadcrumbChip(
                                segment: seg,
                                isCurrent: idx == segments.count - 1
                            ) {
                                selectedSliceId = nil
                                hoveredSliceId = nil
                                hoverLocation = nil
                                model.analyzeSunburst(at: seg.path)
                            }
                        }
                    }
                    .padding(.vertical, 1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if model.isAnalyzingSunburst && !topSlices.isEmpty {
                    Circle()
                        .fill(theme.accent)
                        .frame(width: 6, height: 6)
                }
                ThemedMenuPicker(
                    selection: model.sunburstRoot,
                    options: scopeMenuOptions(volumes: model.mountedVolumes),
                    icon: "externaldrive",
                    fallbackLabel: fallbackScopeLabel(model.sunburstRoot),
                    width: 176
                ) { path in
                    selectedSliceId = nil
                    hoveredSliceId = nil
                    hoverLocation = nil
                    model.analyzeSunburst(at: path)
                }
                SecondaryActionButton(title: "Folder…", icon: "folder") {
                    model.pickFolder(title: "Analyze folder in Disk Sunburst") { path in
                        selectedSliceId = nil
                        hoveredSliceId = nil
                        hoverLocation = nil
                        model.analyzeSunburst(at: path)
                    }
                }
                SecondaryActionButton(
                    title: model.isAnalyzingSunburst ? "Stop" : "Rescan",
                    icon: model.isAnalyzingSunburst ? "stop.fill" : "arrow.clockwise"
                ) {
                    if model.isAnalyzingSunburst {
                        model.stopSunburstAnalysis()
                    } else {
                        model.analyzeSunburst(at: model.sunburstRoot)
                    }
                }
            }

            HStack(spacing: 18) {
                SurfacePanel(padding: 20) {
                    GeometryReader { geo in
                        let arcs = sliceArcs
                        ZStack {
                            if model.isAnalyzingSunburst && arcs.isEmpty {
                                VStack(spacing: 10) {
                                    ProgressView()
                                    Text("Streaming directory sizes…")
                                        .font(theme.bodyFont(12.5))
                                        .foregroundStyle(theme.textSecondary)
                                }
                            } else if arcs.isEmpty {
                                Text("No accessible entries in this folder.")
                                    .font(theme.bodyFont(13))
                                    .foregroundStyle(theme.textMuted)
                            } else {
                                // Pure vector Shape wedges (zero Canvas / zero Metal offscreen pool app-wide)
                                ZStack {
                                    if hoveredCenterHub && model.sunburstRoot != "/" {
                                        SunburstCenterHubShape()
                                            .fill(theme.elevated.opacity(0.85))
                                    }

                                    ForEach(arcs) { arc in
                                        let isSelected = (selectedSliceId ?? arcs.first?.id) == arc.id
                                        let isHovered = hoveredSliceId == arc.id
                                        let isHot = isHovered || (hoveredSliceId == nil && isSelected)
                                        let baseOpacity = 0.42 + Double(arc.index % 4) * 0.14
                                        let fill: Color = isHot
                                            ? theme.accent
                                            : (isSelected ? theme.accent.opacity(0.68) : theme.borderStrong.opacity(baseOpacity))
                                        let innerFill: Color = isHot
                                            ? theme.accent.opacity(0.52)
                                            : theme.elevated.opacity(isSelected ? 0.95 : 0.78)

                                        SunburstWedgeShape(
                                            startOffsetDeg: arc.startOffsetDeg,
                                            endOffsetDeg: arc.endOffsetDeg,
                                            innerRatio: 0.72,
                                            outerRatio: 1.0,
                                            outerExpand: isHot ? 5 : 0
                                        )
                                        .fill(fill)
                                        .overlay(
                                            SunburstWedgeShape(
                                                startOffsetDeg: arc.startOffsetDeg,
                                                endOffsetDeg: arc.endOffsetDeg,
                                                innerRatio: 0.72,
                                                outerRatio: 1.0,
                                                outerExpand: isHot ? 5 : 0
                                            )
                                            .stroke(theme.canvas, lineWidth: 2)
                                        )

                                        SunburstWedgeShape(
                                            startOffsetDeg: arc.startOffsetDeg,
                                            endOffsetDeg: arc.endOffsetDeg,
                                            innerRatio: 0.44,
                                            outerRatio: 0.72,
                                            outerExpand: -4
                                        )
                                        .fill(innerFill)
                                        .overlay(
                                            SunburstWedgeShape(
                                                startOffsetDeg: arc.startOffsetDeg,
                                                endOffsetDeg: arc.endOffsetDeg,
                                                innerRatio: 0.44,
                                                outerRatio: 0.72,
                                                outerExpand: -4
                                            )
                                            .stroke(theme.canvas, lineWidth: 2)
                                        )
                                    }
                                }
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                                .contentShape(Rectangle())
                                .onContinuousHover { phase in
                                    switch phase {
                                    case .active(let loc):
                                        hoverLocation = loc
                                        switch hitTest(point: loc, in: geo.size) {
                                        case .wedge(let arc):
                                            hoveredSliceId = arc.slice.id
                                            hoveredCenterHub = false
                                        case .centerHub:
                                            hoveredSliceId = nil
                                            hoveredCenterHub = true
                                        case .outside:
                                            hoveredSliceId = nil
                                            hoveredCenterHub = false
                                        }
                                    case .ended:
                                        hoveredSliceId = nil
                                        hoveredCenterHub = false
                                        hoverLocation = nil
                                    }
                                }
                                .gesture(
                                    SpatialTapGesture().onEnded { value in
                                        handleTap(at: value.location, in: geo.size)
                                    }
                                )

                                // Center Hub Telemetry (non-hit-testing so taps pass straight to hub/wedges)
                                VStack(spacing: 3) {
                                    if hoveredCenterHub && model.sunburstRoot != "/" {
                                        Image(systemName: "arrow.up.circle")
                                            .font(.system(size: 16, weight: .semibold))
                                            .foregroundStyle(theme.accent)
                                        Text("Parent Folder")
                                            .font(theme.bodyFont(11.5, weight: .semibold))
                                            .foregroundStyle(theme.textPrimary)
                                    } else if let focus = activeFocusSlice {
                                        let pct = Int((Double(focus.bytes) / Double(totalBytes) * 100.0).rounded())
                                        Text(model.formatBytes(focus.bytes))
                                            .font(theme.numericFont(19, weight: .bold))
                                            .foregroundStyle(theme.textPrimary)
                                        Text(focus.name)
                                            .font(theme.bodyFont(11.5, weight: .semibold))
                                            .foregroundStyle(theme.textSecondary)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                            .frame(maxWidth: 132)
                                        Text(selectedSliceId == focus.id && focus.isDirectory ? "Click to open · \(pct)%" : "\(pct)% of folder")
                                            .font(theme.monoFont(10))
                                            .foregroundStyle(selectedSliceId == focus.id && focus.isDirectory ? theme.accent : theme.textMuted)
                                    } else {
                                        Text(model.formatBytes(totalBytes))
                                            .font(theme.numericFont(20, weight: .bold))
                                            .foregroundStyle(theme.textPrimary)
                                        Text(
                                            model.isAnalyzingSunburst
                                                ? "streaming…"
                                                : (model.sunburstWasStopped ? "stopped · partial" : "analyzed")
                                        )
                                        .font(theme.monoFont(11))
                                        .foregroundStyle(theme.textMuted)
                                        let totalFiles = model.sunburstSlices.reduce(0 as Int64) { $0 + $1.fileCount }
                                        let totalDirs = model.sunburstSlices.reduce(0 as Int64) { $0 + $1.dirCount + ($1.isDirectory ? 1 : 0) }
                                        if totalFiles > 0 {
                                            Text("\(totalFiles.formatted()) files · \(totalDirs.formatted()) dirs")
                                                .font(theme.monoFont(10))
                                                .foregroundStyle(theme.textMuted)
                                        }
                                    }
                                }
                                .allowsHitTesting(false)

                                // Floating themed wedge hover tooltip (name · size · %)
                                if let hoverId = hoveredSliceId,
                                   let hovered = topSlices.first(where: { $0.id == hoverId }),
                                   let loc = hoverLocation {
                                    let rawPct = Double(hovered.bytes) / Double(totalBytes) * 100.0
                                    let pctLabel = rawPct >= 1.0 ? "\(Int(rawPct.rounded()))%" : "<1%"
                                    let clampedX = min(max(loc.x, 118), max(118, geo.size.width - 118))
                                    let clampedY = loc.y < 52 ? loc.y + 30 : loc.y - 30

                                    HStack(spacing: 6) {
                                        Image(systemName: hovered.isDirectory ? "folder.fill" : "doc.fill")
                                            .font(.system(size: 10.5))
                                            .foregroundStyle(theme.accent)
                                        Text(hovered.name)
                                            .font(theme.bodyFont(12, weight: .semibold))
                                            .foregroundStyle(theme.textPrimary)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                            .frame(maxWidth: 140, alignment: .leading)
                                        Text("·")
                                            .font(theme.monoFont(11))
                                            .foregroundStyle(theme.textMuted)
                                        Text(model.formatBytes(hovered.bytes))
                                            .font(theme.monoFont(11.5, weight: .medium))
                                            .foregroundStyle(theme.textPrimary)
                                        Text("· \(pctLabel)")
                                            .font(theme.monoFont(11, weight: .medium))
                                            .foregroundStyle(theme.accent)
                                    }
                                    .fixedSize(horizontal: true, vertical: true)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .background(
                                        RoundedRectangle(cornerRadius: theme.radiusSm, style: .continuous)
                                            .fill(theme.elevated)
                                    )
                                    .overlay(
                                        RoundedRectangle(cornerRadius: theme.radiusSm, style: .continuous)
                                            .strokeBorder(theme.accent.opacity(0.7), lineWidth: 1)
                                    )
                                    .shadow(color: theme.canvas.opacity(0.45), radius: 8, y: 3)
                                    .position(x: clampedX, y: clampedY)
                                    .allowsHitTesting(false)
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
                .frame(maxWidth: .infinity)

                VStack(spacing: 12) {
                    SurfacePanel(padding: 12) {
                        ScrollView {
                            LazyVStack(spacing: 8) {
                                ForEach(topSlices) { f in
                                    let isSelected = (selectedSliceId ?? topSlices.first?.id) == f.id
                                    let isHovered = hoveredSliceId == f.id
                                    let active = isHovered || (hoveredSliceId == nil && isSelected)
                                    let staged = model.stagedSunburstPaths.contains(f.path)
                                    HStack(spacing: 8) {
                                        Button {
                                            selectedSliceId = f.id
                                            if f.isDirectory {
                                                selectedSliceId = nil
                                                hoveredSliceId = nil
                                                model.analyzeSunburst(at: f.path)
                                            }
                                        } label: {
                                            VStack(alignment: .leading, spacing: 5) {
                                                HStack {
                                                    Image(systemName: f.isDirectory ? "folder.fill" : "doc.fill")
                                                        .foregroundStyle(active ? theme.accent : theme.textSecondary)
                                                    Text(f.name)
                                                        .font(theme.bodyFont(13, weight: .semibold))
                                                        .foregroundStyle(theme.textPrimary)
                                                        .lineLimit(1)
                                                    Spacer()
                                                    Text(model.formatBytes(f.bytes))
                                                        .font(theme.monoFont(12))
                                                        .foregroundStyle(theme.textPrimary)
                                                }
                                                GeometryReader { geo in
                                                    ZStack(alignment: .leading) {
                                                        Capsule().fill(theme.meterTrack)
                                                        Capsule()
                                                            .fill(active ? theme.accent : theme.borderStrong)
                                                            .frame(width: max(8, geo.size.width * CGFloat(Double(f.bytes) / Double(max(1, topSlices.first?.bytes ?? 1)))))
                                                    }
                                                }
                                                .frame(height: 5)
                                            }
                                        }
                                        .buttonStyle(.plain)

                                        Button {
                                            if staged {
                                                model.stagedSunburstPaths.remove(f.path)
                                            } else {
                                                model.stagedSunburstPaths.insert(f.path)
                                            }
                                        } label: {
                                            Image(systemName: staged ? "checkmark.circle.fill" : "plus.circle")
                                                .foregroundStyle(staged ? theme.accent : theme.textMuted)
                                        }
                                        .buttonStyle(.plain)
                                    }
                                    .padding(9)
                                    .background(
                                        RoundedRectangle(cornerRadius: theme.radiusSm)
                                            .fill(isHovered ? theme.elevated : (isSelected ? theme.elevated.opacity(0.75) : Color.clear))
                                    )
                                    .overlay(
                                        RoundedRectangle(cornerRadius: theme.radiusSm)
                                            .strokeBorder(active ? theme.accent : (isHovered ? theme.borderStrong : Color.clear), lineWidth: 1)
                                    )
                                    .onHover { hovering in
                                        if hovering {
                                            hoveredSliceId = f.id
                                        } else if hoveredSliceId == f.id {
                                            hoveredSliceId = nil
                                        }
                                    }
                                }
                            }
                        }
                    }

                    SurfacePanel(elevated: true, padding: 14) {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("\(model.stagedSunburstPaths.count) items staged")
                                    .font(theme.monoFont(12, weight: .medium))
                                    .foregroundStyle(theme.textPrimary)
                                Text(model.stagedSunburstPaths.isEmpty
                                    ? "Click a wedge to inspect, or + to stage"
                                    : (model.isDryRunMode ? "Dry-run preview ready (no files moved)" : "Ready to move staged items to Trash"))
                                    .font(theme.bodyFont(11))
                                    .foregroundStyle(theme.textMuted)
                            }
                            Spacer()
                            PrimaryActionButton(
                                title: model.isDryRunMode ? "Preview Staged" : "Trash Staged",
                                icon: model.isDryRunMode ? "eye" : "trash",
                                disabled: model.stagedSunburstPaths.isEmpty
                            ) {
                                model.trashStagedSunburst()
                            }
                        }
                    }
                }
                .frame(width: 410)
            }
        }
        .padding(18)
    }
}

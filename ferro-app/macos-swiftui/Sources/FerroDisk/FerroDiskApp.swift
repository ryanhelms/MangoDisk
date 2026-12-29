import AppKit
import SwiftUI

@main
struct FerroDiskApp: App {
    @State private var model = FerroAppModel()

    init() {
        ThemeFonts.registerBundledFonts()
        NSApplication.shared.setActivationPolicy(.regular)
    }

    var body: some Scene {
        WindowGroup("FERRO") {
            FerroRootShell(model: model)
                .environment(\.uiTheme, model.theme)
                .preferredColorScheme(model.theme.isDark ? .dark : .light)
                .frame(minWidth: 1080, minHeight: 680)
                .onAppear {
                    NSApp.activate(ignoringOtherApps: true)
                }
                .onDisappear {
                    model.shutdown()
                }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1220, height: 760)
    }
}

struct FerroRootShell: View {
    @Environment(\.uiTheme) private var theme
    @Bindable var model: FerroAppModel

    var body: some View {
        VStack(spacing: 0) {
            // Unified Frameless Top Bar (Zero Left Sidebar)
            ZStack {
                HStack(spacing: 12) {
                    // Brand Mark (space for macOS traffic lights)
                    HStack(spacing: 8) {
                        if let img = ferroIconImage() {
                            Image(nsImage: img)
                                .resizable()
                                .frame(width: 22, height: 22)
                                .clipShape(RoundedRectangle(cornerRadius: theme.radiusSm, style: .continuous))
                        }
                        Text("FERRO")
                            .font(theme.displayFont(15, weight: .bold))
                            .tracking(1.6)
                            .foregroundStyle(theme.textPrimary)
                    }
                    .padding(.leading, 72)

                    if model.isAnyScanRunning {
                        HStack(spacing: 6) {
                            Circle()
                                .fill(theme.accent)
                                .frame(width: 6, height: 6)
                            Text(model.activeScanSummary.isEmpty ? "Scanning…" : model.activeScanSummary)
                                .font(theme.monoFont(10.5))
                                .foregroundStyle(theme.textSecondary)
                                .lineLimit(1)
                        }
                        .fixedSize(horizontal: true, vertical: true)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(RoundedRectangle(cornerRadius: theme.radiusSm).fill(theme.surface))
                        .overlay(RoundedRectangle(cornerRadius: theme.radiusSm).strokeBorder(theme.panelBorder, lineWidth: 1))
                    }

                    Spacer()

                    // Trailing Utility Cluster: Volume Pill + AI Diamond + Settings Gear
                    HStack(spacing: 8) {
                        HStack(spacing: 6) {
                            Image(systemName: "internaldrive")
                                .font(.system(size: 11))
                                .foregroundStyle(theme.textSecondary)
                            Text("\(model.volume.name) · \(model.formatBytes(model.volume.freeBytes))")
                                .font(theme.monoFont(11.5))
                                .foregroundStyle(theme.textPrimary)
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(RoundedRectangle(cornerRadius: theme.radiusSm).fill(theme.surface))
                        .overlay(RoundedRectangle(cornerRadius: theme.radiusSm).strokeBorder(theme.panelBorder, lineWidth: 1))

                        Button { model.navigate("ai_core") } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "diamond.fill")
                                    .font(.system(size: 10))
                                    .foregroundStyle(model.activePillar == "ai" ? theme.accentFg : theme.accent)
                                Text("AI")
                                    .font(theme.displayFont(12, weight: .bold))
                                    .foregroundStyle(model.activePillar == "ai" ? theme.accentFg : theme.textPrimary)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(RoundedRectangle(cornerRadius: theme.radiusSm).fill(model.activePillar == "ai" ? theme.accent : theme.surface))
                            .overlay(RoundedRectangle(cornerRadius: theme.radiusSm).strokeBorder(model.activePillar == "ai" ? theme.accent : theme.panelBorder, lineWidth: 1))
                        }
                        .buttonStyle(.plain)

                        Button { model.showPreferencesSheet = true } label: {
                            Image(systemName: "gearshape")
                                .font(.system(size: 13))
                                .foregroundStyle(theme.textSecondary)
                                .frame(width: 28, height: 28)
                                .background(RoundedRectangle(cornerRadius: theme.radiusSm).fill(theme.surface))
                                .overlay(RoundedRectangle(cornerRadius: theme.radiusSm).strokeBorder(theme.panelBorder, lineWidth: 1))
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.trailing, 14)
                }

                // 4 Sculpted Workspace Pillars (Centered Independently of Leading Scan Indicator)
                HStack(spacing: 2) {
                    pillarButton("Storage", "storage", defaultScreen: "storage_cleanup")
                    pillarButton("Files", "files", defaultScreen: "files_large")
                    pillarButton("System", "system", defaultScreen: "system_processes")
                    pillarButton("Activity", "activity", defaultScreen: "activity_history")
                }
                .padding(3)
                .background(RoundedRectangle(cornerRadius: theme.radiusMd).fill(theme.surface))
                .overlay(RoundedRectangle(cornerRadius: theme.radiusMd).strokeBorder(theme.panelBorder, lineWidth: 1))
            }
            .frame(height: 50)
            .background(theme.canvas)
            .overlay(alignment: .bottom) {
                Rectangle().fill(theme.panelBorder).frame(height: theme.isHighContrast ? 1.5 : 1)
            }

            // Contextual Sub-Mode Strip (only for multi-view pillars)
            if let subTabs = subTabsForPillar(model.activePillar) {
                HStack(spacing: 6) {
                    ForEach(subTabs, id: \.screen) { tab in
                        let active = model.activeScreen == tab.screen
                        Button { model.navigate(tab.screen) } label: {
                            Text(tab.label)
                                .font(theme.bodyFont(12.5, weight: active ? .semibold : .regular))
                                .foregroundStyle(active ? theme.textPrimary : theme.textSecondary)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 5)
                                .background(RoundedRectangle(cornerRadius: theme.radiusSm).fill(active ? theme.elevated : Color.clear))
                                .overlay(
                                    RoundedRectangle(cornerRadius: theme.radiusSm)
                                        .strokeBorder(active && theme.isHighContrast ? theme.accent : Color.clear, lineWidth: 1.5)
                                )
                                .overlay(alignment: .bottom) {
                                    if active && !theme.isHighContrast {
                                        Rectangle().fill(theme.accent).frame(height: 2).padding(.horizontal, 6)
                                    }
                                }
                        }
                        .buttonStyle(.plain)
                    }
                    Spacer()
                }
                .padding(.horizontal, 18)
                .frame(height: 38)
                .background(theme.surface.opacity(theme.isHighContrast ? 1.0 : 0.6))
                .overlay(alignment: .bottom) {
                    Rectangle().fill(theme.panelBorder).frame(height: theme.isHighContrast ? 1.5 : 1)
                }
            }

            // Active Screen Stage
            Group {
                switch model.activeScreen {
                case "ai_core": AiCommandStudioScreen(model: model)
                case "storage_cleanup": StorageForgeScreen(model: model)
                case "storage_sunburst": DiskSunburstScreen(model: model)
                case "files_large": FileRadarScreen(model: model)
                case "files_duplicates": DuplicatesStudioScreen(model: model)
                case "system_processes": TelemetryDeckScreen(model: model)
                case "system_apps": AppVaultScreen(model: model)
                case "system_startup": BootTimelineScreen(model: model)
                case "system_health": HealthMatrixScreen(model: model)
                case "activity_history": AuditTimelineScreen(model: model)
                default: StorageForgeScreen(model: model)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(theme.canvas)
            .overlay(alignment: .bottomTrailing) {
                if let toast = model.statusToast {
                    Text(toast)
                        .font(theme.bodyFont(12.5, weight: .medium))
                        .foregroundStyle(theme.textPrimary)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 9)
                        .background(RoundedRectangle(cornerRadius: theme.radiusMd).fill(theme.elevated))
                        .overlay(
                            RoundedRectangle(cornerRadius: theme.radiusMd)
                                .strokeBorder(theme.accent.opacity(theme.isHighContrast ? 1.0 : 0.7), lineWidth: theme.isHighContrast ? 1.5 : 1)
                        )
                        .shadow(radius: 10, y: 4)
                        .padding(18)
                }
            }
        }
        .sheet(isPresented: $model.showPreferencesSheet) {
            PreferencesUtilitySheet(model: model)
                .environment(\.uiTheme, model.theme)
                .preferredColorScheme(model.theme.isDark ? .dark : .light)
        }
    }

    private func pillarButton(_ label: String, _ pillar: String, defaultScreen: String) -> some View {
        let active = model.activePillar == pillar
        return Button { model.navigate(defaultScreen) } label: {
            Text(label)
                .font(theme.bodyFont(12.5, weight: active ? .semibold : .medium))
                .foregroundStyle(active ? theme.textPrimary : theme.textSecondary)
                .padding(.horizontal, 14)
                .padding(.vertical, 5)
                .background(RoundedRectangle(cornerRadius: theme.radiusSm).fill(active ? theme.elevated : Color.clear))
                .overlay(
                    RoundedRectangle(cornerRadius: theme.radiusSm)
                        .strokeBorder(active && theme.isHighContrast ? theme.accent : Color.clear, lineWidth: 1.5)
                )
                .overlay(alignment: .bottom) {
                    if active && !theme.isHighContrast {
                        Rectangle().fill(theme.accent).frame(height: 2).padding(.horizontal, 8)
                    }
                }
        }
        .buttonStyle(.plain)
    }

    private func subTabsForPillar(_ pillar: String) -> [(label: String, screen: String)]? {
        switch pillar {
        case "storage": return [("Deep Cleanup", "storage_cleanup"), ("Disk Sunburst", "storage_sunburst")]
        case "files": return [("Large Files", "files_large"), ("Duplicates", "files_duplicates")]
        case "system": return [("Processes", "system_processes"), ("Apps", "system_apps"), ("Startup", "system_startup"), ("Health", "system_health")]
        default: return nil
        }
    }
}

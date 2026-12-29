import AppKit
import CoreText
import SwiftUI

// MARK: - Font Registration (Bundled OFL Fonts)

enum ThemeFonts {
    nonisolated(unsafe) private static var registered = false
    nonisolated(unsafe) static var hasSyne = false
    nonisolated(unsafe) static var hasIbmPlexMono = false

    static func registerBundledFonts() {
        guard !registered else { return }
        registered = true
        for name in ["Syne-Bold", "IBMPlexMono-Regular"] {
            if let url = Bundle.module.url(forResource: name, withExtension: "ttf") {
                CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
            }
        }
        hasSyne = NSFont(name: "Syne", size: 14) != nil
        hasIbmPlexMono = NSFont(name: "IBM Plex Mono", size: 14) != nil
    }
}

// MARK: - Pluggable Theme Contract (@ferro/theme@1 -> SwiftUI Environment)

struct FerroThemeTokensDTO: Decodable, Sendable, Equatable {
    let id: String
    let name: String
    let isDark: Bool
    let bgCanvas: String
    let bgSurface: String
    let bgElevated: String
    let borderSubtle: String
    let borderStrong: String
    let textPrimary: String
    let textSecondary: String
    let textMuted: String
    let accent: String
    let accentFg: String
    let success: String
    let warning: String
    let danger: String
    let fontDisplay: String
    let fontSans: String
    let fontMono: String

    enum CodingKeys: String, CodingKey {
        case id, name, accent, success, warning, danger
        case isDark = "is_dark"
        case bgCanvas = "bg_canvas"
        case bgSurface = "bg_surface"
        case bgElevated = "bg_elevated"
        case borderSubtle = "border_subtle"
        case borderStrong = "border_strong"
        case textPrimary = "text_primary"
        case textSecondary = "text_secondary"
        case textMuted = "text_muted"
        case accentFg = "accent_fg"
        case fontDisplay = "font_display"
        case fontSans = "font_sans"
        case fontMono = "font_mono"
    }

    static let defaultFerro = FerroThemeTokensDTO(
        id: "ferro", name: "Ferro", isDark: true,
        bgCanvas: "#0b0d12", bgSurface: "#131720", bgElevated: "#1c212e",
        borderSubtle: "#272e3f", borderStrong: "#3e4860",
        textPrimary: "#f1f5f9", textSecondary: "#a1adbf", textMuted: "#7c879b",
        accent: "#dc2626", accentFg: "#ffffff",
        success: "#34d399", warning: "#fbbf24", danger: "#f87171",
        fontDisplay: "Syne", fontSans: "SF Pro", fontMono: "IBM Plex Mono"
    )
}

/// Pure, swappable UI theme style derived from @ferro/theme@1 tokens.
/// All UI components are unthemed structural shells that read exclusively from this environment value.
struct UiThemeStyle: Sendable, Equatable {
    let id: String
    let name: String
    let isDark: Bool
    let canvas: Color
    let surface: Color
    let elevated: Color
    let borderSubtle: Color
    let borderStrong: Color
    let textPrimary: Color
    let textSecondary: Color
    let textMuted: Color
    let accent: Color
    let accentFg: Color
    let success: Color
    let warning: Color
    let danger: Color
    let displayFamily: String
    let monoFamily: String
    let radiusSm: CGFloat
    let radiusMd: CGFloat
    let radiusLg: CGFloat

    init(from dto: FerroThemeTokensDTO) {
        id = dto.id
        name = dto.name
        isDark = dto.isDark
        canvas = Color(ferroHex: dto.bgCanvas)
        surface = Color(ferroHex: dto.bgSurface)
        elevated = Color(ferroHex: dto.bgElevated)
        borderSubtle = Color(ferroHex: dto.borderSubtle)
        borderStrong = Color(ferroHex: dto.borderStrong)
        textPrimary = Color(ferroHex: dto.textPrimary)
        textSecondary = Color(ferroHex: dto.textSecondary)
        textMuted = Color(ferroHex: dto.textMuted)
        accent = Color(ferroHex: dto.accent)
        accentFg = Color(ferroHex: dto.accentFg)
        success = Color(ferroHex: dto.success)
        warning = Color(ferroHex: dto.warning)
        danger = Color(ferroHex: dto.danger)
        displayFamily = dto.fontDisplay.contains("Syne") ? "Syne" : ""
        monoFamily = dto.fontMono.contains("IBM Plex Mono") ? "IBM Plex Mono" : ""
        radiusSm = dto.id == "high-contrast" ? 4 : 6
        radiusMd = dto.id == "high-contrast" ? 6 : 10
        radiusLg = dto.id == "high-contrast" ? 8 : 12
    }

    func displayFont(_ size: CGFloat, weight: Font.Weight = .bold) -> Font {
        if !displayFamily.isEmpty, ThemeFonts.hasSyne {
            return .custom(displayFamily, size: size).weight(weight)
        }
        return .system(size: size, weight: weight)
    }

    func monoFont(_ size: CGFloat, weight: Font.Weight = .regular) -> Font {
        if !monoFamily.isEmpty, ThemeFonts.hasIbmPlexMono {
            return .custom(monoFamily, size: size).weight(weight)
        }
        return .system(size: size, weight: weight, design: .monospaced)
    }

    func bodyFont(_ size: CGFloat, weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight)
    }

    /// Crisp tabular numeral font for metrics and counts (avoids Syne Bold's tiny geometric `0` looking like `o`).
    func numericFont(_ size: CGFloat, weight: Font.Weight = .bold) -> Font {
        .system(size: size, weight: weight).monospacedDigit()
    }

    var isHighContrast: Bool { id == "high-contrast" }

    /// Crisp adaptive panel border ensuring strong edge definition in Light and High Contrast modes.
    var panelBorder: Color {
        isHighContrast ? borderStrong : (isDark ? borderSubtle : borderStrong.opacity(0.75))
    }

    /// Adaptive interactive control border for buttons, pickers, and inputs.
    var controlBorder: Color {
        isHighContrast ? borderStrong : (isDark ? borderStrong.opacity(0.8) : borderStrong)
    }

    /// Adaptive capacity meter track background visible in Dark, Light, and High Contrast themes.
    var meterTrack: Color {
        isHighContrast ? elevated : (isDark ? canvas : borderSubtle)
    }
}

private struct UiThemeStyleKey: EnvironmentKey {
    static let defaultValue: UiThemeStyle = UiThemeStyle(from: .defaultFerro)
}

extension EnvironmentValues {
    var uiTheme: UiThemeStyle {
        get { self[UiThemeStyleKey.self] }
        set { self[UiThemeStyleKey.self] = newValue }
    }
}

extension Color {
    init(ferroHex hex: String) {
        let cleaned = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var int: UInt64 = 0
        Scanner(string: cleaned).scanHexInt64(&int)
        let r = Double((int >> 16) & 0xFF) / 255.0
        let g = Double((int >> 8) & 0xFF) / 255.0
        let b = Double(int & 0xFF) / 255.0
        self.init(red: r, green: g, blue: b)
    }
}

// MARK: - Unthemed Structural Primitives (Re-themed solely via @Environment(\.uiTheme))

struct SurfacePanel<Content: View>: View {
    @Environment(\.uiTheme) private var theme
    var elevated: Bool = false
    var highlighted: Bool = false
    var padding: CGFloat = 16
    @ViewBuilder let content: () -> Content

    var body: some View {
        let baseStroke: CGFloat = theme.isHighContrast ? 1.5 : 1
        let activeStroke: CGFloat = theme.isHighContrast ? 2 : 1.5
        content()
            .padding(padding)
            .background(
                RoundedRectangle(cornerRadius: theme.radiusLg, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: elevated
                                ? [theme.elevated, theme.surface]
                                : (theme.isDark
                                    ? [theme.surface, theme.canvas.opacity(0.92)]
                                    : [theme.surface, theme.surface]),
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .shadow(color: theme.isDark ? Color.clear : theme.textPrimary.opacity(0.045), radius: 6, y: 2)
            )
            .overlay(
                RoundedRectangle(cornerRadius: theme.radiusLg, style: .continuous)
                    .strokeBorder(
                        highlighted ? theme.accent.opacity(theme.isHighContrast ? 1.0 : 0.85) : theme.panelBorder,
                        lineWidth: highlighted ? activeStroke : baseStroke
                    )
            )
    }
}

struct PrimaryActionButton: View {
    @Environment(\.uiTheme) private var theme
    let title: String
    var icon: String? = nil
    var disabled: Bool = false
    let action: () -> Void

    var body: some View {
        Button {
            guard !disabled else { return }
            action()
        } label: {
            HStack(spacing: 6) {
                if let icon { Image(systemName: icon).font(.system(size: 12, weight: .semibold)) }
                Text(title)
                    .lineLimit(1)
            }
            .fixedSize(horizontal: true, vertical: false)
            .font(theme.bodyFont(13, weight: .semibold))
            .foregroundStyle(disabled ? theme.textMuted : theme.accentFg)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: theme.radiusSm + 2, style: .continuous)
                    .fill(disabled ? theme.surface : theme.accent)
                    .shadow(color: disabled ? Color.clear : theme.accent.opacity(theme.isDark ? 0.35 : 0.18), radius: 8, y: 2)
            )
            .overlay(
                RoundedRectangle(cornerRadius: theme.radiusSm + 2, style: .continuous)
                    .strokeBorder(disabled ? theme.panelBorder : Color.clear, lineWidth: theme.isHighContrast ? 1.5 : 1)
            )
        }
        .buttonStyle(.plain)
        .allowsHitTesting(!disabled)
        .accessibilityAddTraits(.isButton)
        .accessibilityValue(Text(disabled ? "Disabled" : ""))
    }
}

struct SecondaryActionButton: View {
    @Environment(\.uiTheme) private var theme
    let title: String
    var icon: String? = nil
    var disabled: Bool = false
    let action: () -> Void

    var body: some View {
        Button {
            guard !disabled else { return }
            action()
        } label: {
            HStack(spacing: 6) {
                if let icon { Image(systemName: icon).font(.system(size: 11.5, weight: .medium)) }
                Text(title)
                    .lineLimit(1)
            }
            .fixedSize(horizontal: true, vertical: false)
            .font(theme.bodyFont(12.5, weight: .medium))
            .foregroundStyle(disabled ? theme.textMuted : theme.textPrimary)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: theme.radiusSm + 2, style: .continuous)
                    .fill(disabled ? theme.surface : (theme.isDark ? theme.elevated : theme.surface))
            )
            .overlay(
                RoundedRectangle(cornerRadius: theme.radiusSm + 2, style: .continuous)
                    .strokeBorder(disabled ? theme.panelBorder : theme.controlBorder, lineWidth: theme.isHighContrast ? 1.5 : 1)
            )
        }
        .buttonStyle(.plain)
        .allowsHitTesting(!disabled)
        .accessibilityAddTraits(.isButton)
        .accessibilityValue(Text(disabled ? "Disabled" : ""))
    }
}

struct ThemedMenuOption<T: Hashable>: Identifiable {
    let value: T
    let label: String
    var detail: String? = nil
    var id: T { value }
}

extension ThemedMenuOption: Sendable where T: Sendable {}

struct ThemedMenuPicker<T: Hashable>: View {
    @Environment(\.uiTheme) private var theme
    let selection: T
    let options: [ThemedMenuOption<T>]
    var icon: String? = nil
    var fallbackLabel: String? = nil
    var width: CGFloat? = nil
    var minWidth: CGFloat? = nil
    var maxWidth: CGFloat? = nil
    var disabled: Bool = false
    let onSelect: (T) -> Void

    @State private var isOpen: Bool = false
    @State private var isTriggerHovered: Bool = false

    private var selectedLabel: String {
        if let match = options.first(where: { $0.value == selection }) {
            return match.label
        }
        return fallbackLabel ?? options.first?.label ?? "Select"
    }

    private var popoverWidth: CGFloat {
        let hasDetails = options.contains { ($0.detail?.isEmpty == false) }
        let longestLabel = options.map { $0.label.count }.max() ?? 10
        let estimated = CGFloat(longestLabel) * 7.6 + 56
        let base = max(width ?? minWidth ?? 148, estimated)
        return min(280, max(hasDetails ? 228 : 156, base))
    }

    var body: some View {
        Button {
            guard !disabled else { return }
            withAnimation(.easeOut(duration: 0.14)) {
                isOpen.toggle()
            }
        } label: {
            HStack(spacing: 6) {
                if let icon {
                    Image(systemName: icon)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(disabled ? theme.textMuted : (isOpen ? theme.accent : theme.textSecondary))
                }
                Text(selectedLabel)
                    .font(theme.bodyFont(12.5, weight: .medium))
                    .foregroundStyle(disabled ? theme.textMuted : theme.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if width != nil {
                    Spacer(minLength: 4)
                }
                Image(systemName: "chevron.down")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(isOpen ? theme.accent : theme.textMuted)
                    .rotationEffect(.degrees(isOpen ? 180 : 0))
                    .animation(.easeOut(duration: 0.15), value: isOpen)
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 7)
            .frame(width: width)
            .frame(minWidth: width == nil ? minWidth : nil, maxWidth: width == nil ? maxWidth : nil)
            .background(
                RoundedRectangle(cornerRadius: theme.radiusSm, style: .continuous)
                    .fill(disabled ? theme.surface : (theme.isDark ? theme.elevated : theme.surface))
            )
            .overlay(
                RoundedRectangle(cornerRadius: theme.radiusSm, style: .continuous)
                    .strokeBorder(
                        disabled
                            ? theme.panelBorder
                            : (isOpen ? theme.accent : (isTriggerHovered ? theme.accent.opacity(theme.isHighContrast ? 0.9 : 0.65) : theme.controlBorder)),
                        lineWidth: (isOpen || theme.isHighContrast) ? 1.5 : 1
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: theme.radiusSm, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { isTriggerHovered = $0 }
        .fixedSize(horizontal: width == nil && maxWidth == nil, vertical: true)
        .layoutPriority(1)
        .allowsHitTesting(!disabled)
        .popover(isPresented: $isOpen, arrowEdge: .bottom) {
            ThemedMenuPopoverPanel(
                selection: selection,
                options: options,
                panelWidth: popoverWidth
            ) { chosen in
                onSelect(chosen)
                withAnimation(.easeOut(duration: 0.12)) {
                    isOpen = false
                }
            }
            .environment(\.uiTheme, theme)
            .preferredColorScheme(theme.isDark ? .dark : .light)
            .presentationCompactAdaptation(.popover)
            .presentationBackground(theme.surface)
        }
    }
}

private struct ThemedMenuPopoverPanel<T: Hashable>: View {
    @Environment(\.uiTheme) private var theme
    let selection: T
    let options: [ThemedMenuOption<T>]
    let panelWidth: CGFloat
    let onSelect: (T) -> Void

    var body: some View {
        Group {
            if options.count > 8 {
                ScrollView {
                    rowsContent
                }
                .frame(maxHeight: 280)
            } else {
                rowsContent
            }
        }
        .padding(6)
        .frame(width: panelWidth)
        .background(
            RoundedRectangle(cornerRadius: theme.radiusMd, style: .continuous)
                .fill(theme.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: theme.radiusMd, style: .continuous)
                .strokeBorder(theme.borderStrong, lineWidth: theme.isHighContrast ? 1.5 : 1)
        )
        .padding(2)
        .background(theme.surface)
    }

    private var rowsContent: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(options) { opt in
                ThemedMenuPopoverRow(
                    option: opt,
                    isSelected: opt.value == selection
                ) {
                    onSelect(opt.value)
                }
            }
        }
    }
}

private struct ThemedMenuPopoverRow<T: Hashable>: View {
    @Environment(\.uiTheme) private var theme
    let option: ThemedMenuOption<T>
    let isSelected: Bool
    let action: () -> Void
    @State private var isHovered: Bool = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                    .fill(isSelected ? theme.accent : Color.clear)
                    .frame(width: 2.5, height: 18)

                VStack(alignment: .leading, spacing: 1) {
                    Text(option.label)
                        .font(theme.bodyFont(12.5, weight: isSelected ? .semibold : .regular))
                        .foregroundStyle(isSelected ? theme.textPrimary : (isHovered ? theme.textPrimary : theme.textSecondary))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if let detail = option.detail, !detail.isEmpty {
                        Text(detail)
                            .font(theme.monoFont(10.5))
                            .foregroundStyle(theme.textMuted)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }

                Spacer(minLength: 10)

                Image(systemName: "checkmark")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(theme.accent)
                    .opacity(isSelected ? 1 : 0)
                    .frame(width: 14)
            }
            .padding(.leading, 4)
            .padding(.trailing, 8)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: theme.radiusSm, style: .continuous)
                    .fill(
                        isSelected
                            ? theme.accent.opacity(theme.isHighContrast ? 0.22 : (theme.isDark ? (isHovered ? 0.20 : 0.14) : (isHovered ? 0.15 : 0.10)))
                            : (isHovered ? theme.elevated : Color.clear)
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: theme.radiusSm, style: .continuous)
                    .strokeBorder(
                        isSelected && theme.isHighContrast ? theme.accent : Color.clear,
                        lineWidth: 1
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: theme.radiusSm, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
    }
}

struct ThemedSegmentedControl<T: Hashable>: View {
    @Environment(\.uiTheme) private var theme
    let selection: T
    let options: [ThemedMenuOption<T>]
    let onSelect: (T) -> Void

    var body: some View {
        HStack(spacing: 3) {
            ForEach(options) { opt in
                let active = opt.value == selection
                Button { onSelect(opt.value) } label: {
                    Text(opt.label)
                        .font(theme.bodyFont(12, weight: active ? .semibold : .medium))
                        .foregroundStyle(active ? theme.textPrimary : theme.textSecondary)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 5)
                        .background(
                            RoundedRectangle(cornerRadius: theme.radiusSm, style: .continuous)
                                .fill(active ? (theme.isDark ? theme.elevated : theme.surface) : Color.clear)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: theme.radiusSm, style: .continuous)
                                .strokeBorder(active ? theme.accent : Color.clear, lineWidth: theme.isHighContrast ? 1.5 : 1)
                        )
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .background(
            RoundedRectangle(cornerRadius: theme.radiusSm + 2, style: .continuous)
                .fill(theme.isDark ? theme.canvas : theme.elevated.opacity(0.8))
        )
        .overlay(
            RoundedRectangle(cornerRadius: theme.radiusSm + 2, style: .continuous)
                .strokeBorder(theme.panelBorder, lineWidth: theme.isHighContrast ? 1.5 : 1)
        )
    }
}

struct ThemedSwitch: View {
    @Environment(\.uiTheme) private var theme
    let isOn: Bool
    var disabled: Bool = false
    var accessibilityLabel: String = "Toggle"
    let action: () -> Void
    @State private var isHovered: Bool = false

    private let trackWidth: CGFloat = 38
    private let trackHeight: CGFloat = 22
    private let thumbSize: CGFloat = 16

    var body: some View {
        Button {
            guard !disabled else { return }
            action()
        } label: {
            ZStack(alignment: isOn ? .trailing : .leading) {
                Capsule(style: .continuous)
                    .fill(
                        disabled
                            ? theme.surface
                            : (isOn ? theme.accent : theme.elevated)
                    )
                    .overlay(
                        Capsule(style: .continuous)
                            .strokeBorder(
                                disabled
                                    ? theme.panelBorder
                                    : (isOn
                                        ? (theme.isHighContrast ? theme.textPrimary : theme.accent)
                                        : (isHovered ? theme.textSecondary : theme.borderStrong)),
                                lineWidth: theme.isHighContrast ? 1.5 : 1
                            )
                    )

                Circle()
                    .fill(
                        disabled
                            ? theme.textMuted
                            : (isOn
                                ? theme.accentFg
                                : (theme.isDark ? theme.textPrimary : theme.surface))
                    )
                    .overlay(
                        Circle()
                            .strokeBorder(
                                isOn ? Color.clear : theme.borderStrong.opacity(theme.isDark ? 0.5 : 0.9),
                                lineWidth: 0.75
                            )
                    )
                    .shadow(color: theme.canvas.opacity(theme.isDark ? 0.45 : 0.18), radius: 2, y: 1)
                    .frame(width: thumbSize, height: thumbSize)
                    .padding(3)
            }
            .frame(width: trackWidth, height: trackHeight)
            .contentShape(Capsule(style: .continuous))
            .animation(.easeOut(duration: 0.14), value: isOn)
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .allowsHitTesting(!disabled)
        .accessibilityLabel(Text(accessibilityLabel))
        .accessibilityValue(Text(disabled ? "Disabled" : (isOn ? "On" : "Off")))
        .accessibilityAddTraits(.isButton)
    }
}

struct ProportionalBarShape: Shape {
    let fraction: Double
    var minWidth: CGFloat = 4
    var cornerRadius: CGFloat = 0

    func path(in rect: CGRect) -> Path {
        guard rect.width > 0, rect.height > 0, fraction > 0 else { return Path() }
        let clamped = min(1.0, max(0.0, fraction))
        let width = min(rect.width, max(minWidth, rect.width * CGFloat(clamped)))
        let barRect = CGRect(x: rect.minX, y: rect.minY, width: width, height: rect.height)
        if cornerRadius > 0 {
            return Path(roundedRect: barRect, cornerRadius: cornerRadius, style: .continuous)
        }
        return Path(barRect)
    }
}

struct RadialMeterControl: View {
    @Environment(\.uiTheme) private var theme
    let fraction: Double
    let primaryValue: String
    let subtitle: String
    let detail: String

    var body: some View {
        ZStack {
            Circle()
                .stroke(theme.meterTrack, lineWidth: 18)
            Circle()
                .stroke(theme.borderStrong.opacity(theme.isHighContrast ? 0.85 : 0.45), style: StrokeStyle(lineWidth: 2, dash: [2, 6]))
                .padding(-12)
            Circle()
                .trim(from: 0, to: CGFloat(max(0.03, min(1.0, fraction))))
                .stroke(
                    AngularGradient(
                        colors: theme.isHighContrast
                            ? [theme.accent.opacity(0.85), theme.accent, theme.accent]
                            : [theme.accent.opacity(0.55), theme.accent, theme.danger],
                        center: .center
                    ),
                    style: StrokeStyle(lineWidth: 12, lineCap: .round)
                )
                .rotationEffect(.degrees(-90))
                .shadow(color: theme.accent.opacity(theme.isDark ? 0.45 : 0.15), radius: 10)
            VStack(spacing: 4) {
                Text(primaryValue)
                    .font(theme.numericFont(32, weight: .bold))
                    .foregroundStyle(theme.textPrimary)
                Text(subtitle)
                    .font(theme.bodyFont(12.5, weight: .medium))
                    .foregroundStyle(theme.textSecondary)
                Text(detail)
                    .font(theme.monoFont(11))
                    .foregroundStyle(theme.textMuted)
            }
        }
        .frame(width: 224, height: 224)
    }
}

struct StrataMeterRow: View {
    @Environment(\.uiTheme) private var theme
    let icon: String
    let title: String
    let subtitle: String
    let estimate: String
    let fillFraction: Double
    let isOn: Bool
    let onToggle: () -> Void

    var body: some View {
        SurfacePanel(elevated: false, highlighted: false, padding: 14) {
            HStack(spacing: 14) {
                Image(systemName: icon)
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(isOn ? theme.textPrimary : theme.textMuted)
                    .frame(width: 30)
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(title)
                                .font(theme.displayFont(14.5, weight: .bold))
                                .foregroundStyle(theme.textPrimary)
                            Text(subtitle)
                                .font(theme.bodyFont(11.5))
                                .foregroundStyle(theme.textMuted)
                        }
                        Spacer()
                        Text(estimate)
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
                ThemedSwitch(isOn: isOn, accessibilityLabel: title, action: onToggle)
            }
        }
    }
}

func ferroIconImage() -> NSImage? {
    guard let url = Bundle.module.url(forResource: "ferro-icon-512", withExtension: "png") else { return nil }
    return NSImage(contentsOf: url)
}

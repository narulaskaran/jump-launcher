import AppKit
import SwiftUI

// Shared building blocks for the Settings window. They follow the palette's
// design language: continuous corners, soft translucent surfaces, hairline
// rims, accent used sparingly for state.

/// Visual tokens for Settings.
@MainActor
enum SettingsTheme {
    static let outerPadding: CGFloat = 20
    static let cardSpacing: CGFloat = 16
    static let cardPadding: CGFloat = 14
    static let cardRadius: CGFloat = 16
    static let rowSpacing: CGFloat = 10

    static func cardFill(dark: Bool) -> Color {
        dark ? Color.white.opacity(0.055) : Color.white.opacity(0.72)
    }

    static func cardStroke(dark: Bool) -> Color {
        dark ? Color.white.opacity(0.09) : Color.black.opacity(0.07)
    }

    static func insetFill(dark: Bool) -> Color {
        dark ? Color.white.opacity(0.045) : Color.black.opacity(0.035)
    }
}

/// Rounded translucent surface card with an optional header row.
struct SettingsSectionCard<Content: View, Accessory: View>: View {
    var title: String?
    var subtitle: String?
    var symbol: String?
    @ViewBuilder var accessory: () -> Accessory
    @ViewBuilder var content: () -> Content
    @Environment(\.colorScheme) private var colorScheme

    init(
        _ title: String? = nil,
        subtitle: String? = nil,
        symbol: String? = nil,
        @ViewBuilder accessory: @escaping () -> Accessory = { EmptyView() },
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.title = title
        self.subtitle = subtitle
        self.symbol = symbol
        self.accessory = accessory
        self.content = content
    }

    var body: some View {
        let dark = colorScheme == .dark
        let shape = RoundedRectangle(cornerRadius: SettingsTheme.cardRadius, style: .continuous)
        VStack(alignment: .leading, spacing: 12) {
            if title != nil || subtitle != nil {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    if let symbol {
                        Image(systemName: symbol)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(PaletteTheme.accentSwiftUI)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        if let title {
                            Text(title)
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(.primary)
                        }
                        if let subtitle {
                            Text(subtitle)
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    Spacer(minLength: 8)
                    accessory()
                }
            }
            content()
        }
        .padding(SettingsTheme.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(shape.fill(SettingsTheme.cardFill(dark: dark)))
        .overlay(shape.strokeBorder(SettingsTheme.cardStroke(dark: dark), lineWidth: 1))
        .shadow(color: .black.opacity(dark ? 0.0 : 0.04), radius: 6, y: 2)
    }
}

/// Label + optional detail on the left, a control on the right.
struct SettingsRow<Trailing: View>: View {
    var title: String
    var detail: String?
    var symbol: String?
    var tint: Color?
    @ViewBuilder var trailing: () -> Trailing

    init(
        _ title: String,
        detail: String? = nil,
        symbol: String? = nil,
        tint: Color? = nil,
        @ViewBuilder trailing: @escaping () -> Trailing = { EmptyView() }
    ) {
        self.title = title
        self.detail = detail
        self.symbol = symbol
        self.tint = tint
        self.trailing = trailing
    }

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            if let symbol {
                SettingsIconTile(symbol: symbol, color: tint ?? PaletteTheme.accentSwiftUI, size: 26)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.primary)
                if let detail, !detail.isEmpty {
                    Text(detail)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 12)
            trailing()
        }
        .frame(minHeight: 30)
    }
}

/// Hairline divider used between rows inside a card.
struct SettingsDivider: View {
    var body: some View {
        Rectangle()
            .fill(Color(nsColor: PaletteTheme.divider))
            .frame(height: 1)
    }
}

/// Rounded-square tile with a white symbol, System Settings-style.
struct SettingsIconTile: View {
    var symbol: String
    var color: Color
    var size: CGFloat = 22

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.27, style: .continuous)
            .fill(
                LinearGradient(
                    colors: [color.mix(with: .white, by: 0.18), color],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
            .overlay {
                RoundedRectangle(cornerRadius: size * 0.27, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.22), lineWidth: 0.5)
            }
            .overlay {
                Image(systemName: symbol)
                    .font(.system(size: size * 0.5, weight: .semibold))
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.15), radius: 0.5, y: 0.5)
            }
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

/// Capsule state badge (Hotkey active, Keychain unlocked, …).
struct SettingsStatusPill: View {
    enum Tone { case positive, warning, critical, neutral, accent }

    var text: String
    var tone: Tone
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let color = toneColor
        let dark = colorScheme == .dark
        HStack(spacing: 6) {
            Circle()
                .fill(color)
                .frame(width: 6, height: 6)
                .shadow(color: tone == .neutral ? .clear : color.opacity(0.7), radius: 2.5)
            Text(text)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(.primary.opacity(0.88))
                .lineLimit(1)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .background(Capsule(style: .continuous).fill(color.opacity(dark ? 0.20 : 0.12)))
        .overlay(Capsule(style: .continuous).strokeBorder(color.opacity(dark ? 0.35 : 0.28), lineWidth: 0.5))
        .fixedSize()
        .accessibilityElement(children: .combine)
    }

    private var toneColor: Color {
        switch tone {
        case .positive: Color(nsColor: .systemGreen)
        case .warning: Color(nsColor: .systemOrange)
        case .critical: Color(nsColor: .systemRed)
        case .neutral: Color.secondary
        case .accent: PaletteTheme.accentSwiftUI
        }
    }
}

/// Row of keyboard caps such as ⌘ Space.
struct SettingsKeyCaps: View {
    var keys: [String]
    var size: CGFloat = 13
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let dark = colorScheme == .dark
        HStack(spacing: 4) {
            ForEach(keys, id: \.self) { key in
                Text(key)
                    .font(.system(size: size, weight: .semibold, design: .rounded))
                    .foregroundStyle(.primary.opacity(0.85))
                    .padding(.horizontal, size * 0.55)
                    .frame(minWidth: size * 1.9, minHeight: size * 1.85)
                    .background(
                        RoundedRectangle(cornerRadius: size * 0.42, style: .continuous)
                            .fill(dark ? Color.white.opacity(0.10) : Color.white)
                            .shadow(color: .black.opacity(dark ? 0.4 : 0.12), radius: 0.5, y: 1)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: size * 0.42, style: .continuous)
                            .strokeBorder(Color.primary.opacity(dark ? 0.14 : 0.10), lineWidth: 0.5)
                    )
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(keys.joined(separator: " "))
    }
}

/// Selectable chip for quick presets (retention days, disk cap).
struct SettingsChip: View {
    var title: String
    var isSelected: Bool
    var action: () -> Void
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let accent = PaletteTheme.accentSwiftUI
        let dark = colorScheme == .dark
        Button(action: action) {
            Text(title)
                .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(isSelected ? Color.primary : Color.secondary)
                .padding(.horizontal, 10)
                .frame(height: 24)
                .background(
                    Capsule(style: .continuous)
                        .fill(isSelected ? accent.opacity(dark ? 0.30 : 0.18) : SettingsTheme.insetFill(dark: dark))
                )
                .overlay(
                    Capsule(style: .continuous)
                        .strokeBorder(isSelected ? accent.opacity(0.55) : Color.primary.opacity(0.06), lineWidth: 1)
                )
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// Inset callout (warnings and tips) inside a card.
struct SettingsCallout<Content: View>: View {
    var symbol: String
    var tint: Color
    @ViewBuilder var content: () -> Content
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 18)
            VStack(alignment: .leading, spacing: 6) {
                content()
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(shape.fill(tint.opacity(colorScheme == .dark ? 0.14 : 0.08)))
        .overlay(shape.strokeBorder(tint.opacity(0.25), lineWidth: 0.5))
    }
}

extension View {
    /// Liquid Glass buttons in Settings. QA snapshots fall back to bordered
    /// styles because offscreen capture cannot run the glass shader.
    @ViewBuilder
    func settingsButton(prominent: Bool = false) -> some View {
        if PaletteTheme.approximatesGlassForSnapshots {
            if prominent {
                buttonStyle(.borderedProminent)
            } else {
                buttonStyle(.bordered)
            }
        } else if prominent {
            buttonStyle(.glassProminent)
        } else {
            buttonStyle(.glass)
        }
    }
}

struct ClipboardModuleSettingsView: View {
    var recordCount: Int
    var keychainStatus: String
    var pasteboardStatus: String
    var needsKeyRetry: Bool
    var needsKeyReset: Bool
    var databaseRecoveredFromCorruption: Bool
    var retry: () -> Void
    var reset: () -> Void
    var clear: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                SettingsStatusPill(text: "\(recordCount) items", tone: .accent)
                SettingsStatusPill(text: keychainStatus, tone: needsKeyRetry || needsKeyReset ? .warning : .positive)
                SettingsStatusPill(text: pasteboardStatus, tone: .neutral)
                Spacer(minLength: 0)
            }

            HStack(spacing: 8) {
                if needsKeyRetry {
                    Button("Retry Access") {
                        retry()
                    }
                    .settingsButton()
                }
                if needsKeyReset {
                    Button("Reset History & Create New Key", role: .destructive) {
                        reset()
                    }
                    .settingsButton()
                    .foregroundStyle(Color(nsColor: .systemRed))
                }
                Button("Clear History", role: .destructive) {
                    clear()
                }
                .settingsButton()
                .foregroundStyle(Color(nsColor: .systemRed))
                Spacer(minLength: 0)
            }

            if databaseRecoveredFromCorruption {
                Text("Clipboard database was reset after corruption was detected.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

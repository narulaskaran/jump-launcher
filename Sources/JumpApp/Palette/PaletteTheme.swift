import AppKit
import JumpCore
import SwiftUI

/// Palette surface style. Stored in `PreferencesStore.paletteThemeStyle` by raw value.
enum PaletteThemeStyle: String, CaseIterable, Identifiable, Sendable {
    /// macOS 26+ Liquid Glass bubbles (`GlassEffectContainer` + `.glassEffect`). Default.
    case liquidGlass
    /// Single frosted `NSVisualEffectView` card with a hairline border.
    case minimal

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .liquidGlass: "Liquid Glass"
        case .minimal: "Minimal"
        }
    }

    var summary: String {
        switch self {
        case .liquidGlass: "Refractive glass with a specular rim"
        case .minimal: "Quiet frosted surface"
        }
    }

    init(storedValue: String) {
        self = PaletteThemeStyle(rawValue: storedValue) ?? .liquidGlass
    }
}

/// One accent swatch offered in Settings. `id` is the stored preference value.
struct PaletteAccentOption: Identifiable, Sendable {
    let id: String
    let name: String

    @MainActor
    var color: NSColor { PaletteTheme.accentColor(for: id) }

    static let all: [PaletteAccentOption] = [
        .init(id: "system", name: "System"),
        .init(id: "blue", name: "Blue"),
        .init(id: "indigo", name: "Indigo"),
        .init(id: "violet", name: "Violet"),
        .init(id: "rose", name: "Rose"),
        .init(id: "coral", name: "Coral"),
        .init(id: "amber", name: "Amber"),
        .init(id: "emerald", name: "Emerald"),
        .init(id: "teal", name: "Teal")
    ]
}

/// Visual tokens for the palette and the floating HUD.
///
/// Sizes are in points. Colors are dynamic AppKit colors so the same token
/// tracks Light and Dark appearance without the view storing a resolved value.
/// Reading `style` or `accent` inside a SwiftUI `body` registers observation on
/// `PreferencesStore`, so the palette restyles live when Settings changes.
@MainActor
enum PaletteTheme {
    static var settingsPreferences: PreferencesStore?
    static var preferences: PreferencesStore { settingsPreferences ?? AppCore.shared.preferences }
    static var themeStyle: String { preferences.paletteThemeStyle }
    static var style: PaletteThemeStyle { PaletteThemeStyle(storedValue: themeStyle) }
    static var isGlass: Bool { style == .liquidGlass }

    static let panelWidth: CGFloat = 680
    static let compactHeight: CGFloat = 58
    /// Default height for sub-screens that do not declare their own.
    static let expandedHeight: CGFloat = 430
    /// Ceiling for the content-hugging root list; past this it scrolls.
    /// Leaves a sliver of the 8th row visible as a scroll hint.
    static let maxExpandedHeight: CGFloat = 446

    /// Liquid Glass results / sub-screen bubble radius.
    static let glassExpandedRadius: CGFloat = 24
    /// Liquid Glass ⌘K bubble radius.
    static let glassActionPanelRadius: CGFloat = 20
    static let minimalRadius: CGFloat = 14
    /// Gap between the search capsule and the results bubble. Smaller than the
    /// `GlassEffectContainer` spacing (18) so the two bubbles optically bridge.
    static let bubbleGap: CGFloat = 10
    static let glassContainerSpacing: CGFloat = 18

    // MARK: Stationary canvas
    //
    // The palette window never resizes while it is on screen. It is a clear,
    // shadowless canvas sized for the tallest state plus room for the
    // bubbles' own shadows; every grow/shrink happens inside SwiftUI.

    static let canvasHorizontalInset: CGFloat = 32
    static let canvasTopInset: CGFloat = 24
    static let canvasBottomInset: CGFloat = 64
    /// Tallest logical palette height (`PaletteState.panelHeight` clamps to it).
    static let maxPanelHeight: CGFloat = maxExpandedHeight
    /// Tallest stack of bubbles: capsule + gap + results card.
    static let maxSurfaceStackHeight: CGFloat = maxPanelHeight + bubbleGap
    static let canvasSize = NSSize(
        width: panelWidth + canvasHorizontalInset * 2,
        height: canvasTopInset + maxSurfaceStackHeight + canvasBottomInset
    )

    /// Height of the Liquid Glass results bubble for a logical panel height:
    /// the old single-surface layout minus the search bar and its divider.
    static func glassCardHeight(forPanelHeight height: CGFloat) -> CGFloat {
        max(height - searchBarHeight - 1, 0)
    }

    /// Expanded radius. Rows stay concentric (`radius - inset`).
    static var cornerRadius: CGFloat { cornerRadius(for: style) }
    static func cornerRadius(for style: PaletteThemeStyle) -> CGFloat {
        style == .liquidGlass ? glassExpandedRadius : minimalRadius
    }

    /// Debug QA snapshots only: offscreen capture cannot sample a backdrop,
    /// so `.glassEffect` would render empty glass and flip its adaptive text
    /// to the wrong appearance. The renderer sets this and paints an
    /// approximated backdrop behind each bubble instead.
    static var approximatesGlassForSnapshots = false

    static let searchBarHeight: CGFloat = compactHeight
    static let rowHeight: CGFloat = 44
    static let actionRowHeight: CGFloat = 30
    static let inlineResultHeight: CGFloat = 64
    static let footerHeight: CGFloat = 30
    static let rowSpacing: CGFloat = 2
    /// Single vertical stride (`rowHeight + rowSpacing`) shared by card sizing and virtualized list spacers.
    static let rowStride: CGFloat = rowHeight + rowSpacing
    static let listVerticalPadding: CGFloat = 8
    static let noResultsHeight: CGFloat = 132
    static let actionPanelWidth: CGFloat = 300
    static let actionPanelHeaderHeight: CGFloat = 36
    static let actionPanelMaxListHeight: CGFloat = 240
    static var actionPanelCornerRadius: CGFloat { isGlass ? glassActionPanelRadius : 14 }
    /// Minimum panel height while a confirmation card is up.
    static let confirmationMinHeight: CGFloat = 270
    static let rowIconSize: CGFloat = 28
    static let rowHorizontalInset: CGFloat = 8
    static var rowCornerRadius: CGFloat { cornerRadius - rowHorizontalInset }
    static let contentHorizontalPadding: CGFloat = 14
    static let searchHorizontalPadding: CGFloat = 18

    /// Liquid Glass bead uses 20 pt; Minimal keeps its v1 21 pt bar.
    static var searchFont: NSFont { isGlass ? glassSearchFont : minimalSearchFont }
    private static let glassSearchFont: NSFont = .systemFont(ofSize: 20, weight: .regular)
    private static let minimalSearchFont: NSFont = .systemFont(ofSize: 21, weight: .regular)
    static let rowTitleFont: NSFont = .systemFont(ofSize: 13, weight: .medium)
    static let rowSubtitleFont: NSFont = .systemFont(ofSize: 12, weight: .regular)
    static let badgeFont: NSFont = .systemFont(ofSize: 11, weight: .medium)
    static let hudFont: NSFont = .systemFont(ofSize: 13, weight: .medium)

    static var primaryText: NSColor { .labelColor }
    static var secondaryText: NSColor { .secondaryLabelColor }
    static var tertiaryText: NSColor { .tertiaryLabelColor }
    static var placeholderText: NSColor { .placeholderTextColor }

    static var accentID: String { preferences.paletteAccentColor }
    static var accent: NSColor { accentColor(for: accentID) }
    static var accentSwiftUI: Color { Color(nsColor: accent) }

    /// Custom swatches carry a lighter Dark variant so tinted text keeps
    /// at least ~4.5:1 against the dark glass.
    static func accentColor(for id: String) -> NSColor {
        switch id {
        case "indigo": .systemIndigo
        case "blue": .systemBlue
        case "teal": .systemTeal
        case "rose": .systemPink
        case "violet": dynamic(light: (0.47, 0.30, 0.86), dark: (0.66, 0.52, 1.00))
        case "emerald": dynamic(light: (0.10, 0.58, 0.38), dark: (0.24, 0.80, 0.55))
        case "amber": dynamic(light: (0.82, 0.52, 0.06), dark: (1.00, 0.72, 0.24))
        case "coral": dynamic(light: (0.90, 0.36, 0.30), dark: (1.00, 0.52, 0.45))
        default: .controlAccentColor
        }
    }

    static var destructive: NSColor { .systemRed }

    /// Soft accent wash for the selected row. Text stays `primaryText`.
    static func selectionFill(dark: Bool) -> Color {
        accentSwiftUI.opacity(dark ? 0.26 : 0.17)
    }

    /// Hairline accent rim drawn just inside the selected row.
    static func selectionRim(dark: Bool) -> Color {
        accentSwiftUI.opacity(dark ? 0.42 : 0.30)
    }

    /// Specular top edge for the gliding Liquid Glass selection capsule:
    /// a bright lip on top fading into the accent rim at the bottom.
    static func selectionSpecular(dark: Bool) -> LinearGradient {
        LinearGradient(
            colors: [
                Color.white.opacity(dark ? 0.30 : 0.85),
                accentSwiftUI.opacity(dark ? 0.40 : 0.28),
                accentSwiftUI.opacity(dark ? 0.30 : 0.22)
            ],
            startPoint: .top,
            endPoint: .bottom
        )
    }

    static var hoverFill: NSColor { adaptive(lightAlpha: 0.045, darkAlpha: 0.07) }

    static var divider: NSColor {
        adaptive(lightAlpha: 0.08, darkAlpha: 0.10)
    }

    static var panelStroke: NSColor {
        adaptive(lightAlpha: 0.12, darkAlpha: 0.16)
    }

    static var badgeFill: NSColor {
        adaptive(lightAlpha: 0.06, darkAlpha: 0.12)
    }

    static var keyCapFill: NSColor {
        adaptive(lightAlpha: 0.06, darkAlpha: 0.10)
    }

    // MARK: HUD

    /// Glass tint behind a toast. `nil` keeps neutral glass for info.
    static func hudGlassTint(for style: ToastStyle) -> NSColor? {
        switch style {
        case .info: nil
        case .success: NSColor.systemGreen.withAlphaComponent(0.28)
        case .error: NSColor.systemRed.withAlphaComponent(0.32)
        }
    }

    /// Solid pill used by the Minimal theme.
    static func hudBackground(for style: ToastStyle) -> NSColor {
        switch style {
        case .info:
            return adaptiveFill(
                light: (0.11, 0.11, 0.12, 0.90),
                dark: (0.15, 0.15, 0.16, 0.94)
            )
        case .success:
            return adaptiveFill(
                light: (0.14, 0.42, 0.28, 0.94),
                dark: (0.16, 0.40, 0.28, 0.96)
            )
        case .error:
            return adaptiveFill(
                light: (0.58, 0.16, 0.14, 0.94),
                dark: (0.48, 0.16, 0.15, 0.96)
            )
        }
    }

    static func hudForeground(for style: ToastStyle, glass: Bool) -> NSColor {
        glass ? .labelColor : .white
    }

    static func hudSymbolTint(for style: ToastStyle, glass: Bool) -> NSColor {
        guard glass else { return .white }
        switch style {
        case .info: return accent
        case .success: return .systemGreen
        case .error: return .systemRed
        }
    }

    static func hudSymbolName(for style: ToastStyle) -> String {
        switch style {
        case .info:
            return "circle.fill"
        case .success:
            return "checkmark.circle.fill"
        case .error:
            return "exclamationmark.triangle.fill"
        }
    }

    // MARK: Helpers

    private static func adaptive(lightAlpha: CGFloat, darkAlpha: CGFloat) -> NSColor {
        NSColor(name: nil, dynamicProvider: { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let alpha = isDark ? darkAlpha : lightAlpha
            return isDark
                ? NSColor(srgbRed: 1, green: 1, blue: 1, alpha: alpha)
                : NSColor(srgbRed: 0, green: 0, blue: 0, alpha: alpha)
        })
    }

    private static func dynamic(
        light: (CGFloat, CGFloat, CGFloat),
        dark: (CGFloat, CGFloat, CGFloat)
    ) -> NSColor {
        NSColor(name: nil, dynamicProvider: { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let c = isDark ? dark : light
            return NSColor(srgbRed: c.0, green: c.1, blue: c.2, alpha: 1)
        })
    }

    private static func adaptiveFill(
        light: (CGFloat, CGFloat, CGFloat, CGFloat),
        dark: (CGFloat, CGFloat, CGFloat, CGFloat)
    ) -> NSColor {
        NSColor(name: nil, dynamicProvider: { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let components = isDark ? dark : light
            return NSColor(
                srgbRed: components.0,
                green: components.1,
                blue: components.2,
                alpha: components.3
            )
        })
    }
}

/// Liquid Glass "Mix" geometry: a small bead at rest that hugs the query,
/// with results as separate glass pills underneath. See
/// `docs/roadmap/08-liquid-mix-palette.md`.
@MainActor
enum LiquidMetrics {
    static let capsuleHeight: CGFloat = 48
    static var capsuleRadius: CGFloat { capsuleHeight / 2 }
    /// Bead width with an empty query.
    static let restWidth: CGFloat = 168
    static let minWidth: CGFloat = 132
    static let horizontalPadding: CGFloat = 16
    static let leadingIconSize: CGFloat = 24
    static let leadingIconGap: CGFloat = 10
    static let trailingGap: CGFloat = 12
    /// Extra room after the typed text so a keystroke never scrolls the
    /// field before SwiftUI widens it.
    static let fieldSlack: CGFloat = 24
    /// Where the ghost completion starts relative to the measured (ceil'd)
    /// query width. 0 lines it up with `NSTextFieldCell` drawing: -1 let the
    /// caret crowd the first ghost letter live, +1 opened a visible
    /// "saf ari" gap in snapshots.
    static let fieldTextInset: CGFloat = 0
    /// Query width kept free of the trailing hints / ⌘K chips once typing.
    static let minQueryWidth: CGFloat = 120
    /// Space between the resting ↓ and ⌘, hints.
    static let hintSpacing: CGFloat = 10
    static let hintFont: NSFont = .systemFont(ofSize: 11.5, weight: .regular)
    static let chipFont: NSFont = .systemFont(ofSize: 12.5, weight: .medium)
    static let chipHorizontalPadding: CGFloat = 9
    static let chipSpacing: CGFloat = 2

    static let pillWidth: CGFloat = 540
    static let pillHeight: CGFloat = 44
    static let inlinePillHeight: CGFloat = 58
    static let noResultsPillWidth: CGFloat = 220
    static let pillGap: CGFloat = 6
    static var pillStride: CGFloat { pillHeight + pillGap }
    static let capsuleToPills: CGFloat = 12
    /// Room around the pills inside the scroll view so the selected pill's
    /// scale-up is not clipped.
    static let listBleed: CGFloat = 12
    static let listVerticalBleed: CGFloat = 4
    /// Tallest visible pill column; past this it scrolls with an edge fade.
    static let maxListHeight: CGFloat = 368
    static let listViewportHeight = maxListHeight + listVerticalBleed * 2
    static let listBottomFadeHeight: CGFloat = 28
    static let selectedPillScale: CGFloat = 1.018

    private struct TextWidthKey: Hashable {
        let fontID: ObjectIdentifier
        let text: String
    }

    private static var textWidthCache: [TextWidthKey: CGFloat] = [:]
    private static let maxTextWidthCacheEntries = 256

    static let returnHintWidth: CGFloat = measureTextWidth("↩", font: hintFont)
    static let restHintsWidth: CGFloat = measureTextWidth("↓", font: hintFont) + hintSpacing + measureTextWidth("⌘,", font: hintFont)
    static let noMatchingActionsWidth: CGFloat = measureTextWidth("No matching actions", font: chipFont) + chipHorizontalPadding * 2

    static func textWidth(_ string: String, font: NSFont) -> CGFloat {
        guard !string.isEmpty else { return 0 }
        let key = TextWidthKey(fontID: ObjectIdentifier(font), text: string)
        if let cached = textWidthCache[key] {
            return cached
        }
        let width = measureTextWidth(string, font: font)
        if textWidthCache.count >= maxTextWidthCacheEntries {
            textWidthCache.removeAll(keepingCapacity: true)
        }
        textWidthCache[key] = width
        return width
    }

    static func purgeTextWidthCache() {
        textWidthCache.removeAll(keepingCapacity: false)
    }

    private static func measureTextWidth(_ string: String, font: NSFont) -> CGFloat {
        ceil((string as NSString).size(withAttributes: [.font: font]).width)
    }
}

/// Shared tint and lens opacities for Liquid Mix glass bubbles (values unchanged
/// from the original inline literals in `LiquidPalette.swift`).
enum LiquidGlassTokens {
    /// Sub-screen results card in Dark Mode.
    static let subScreenDarkTintOpacity: CGFloat = 0.24

    enum PillHighlight {
        static let darkNormal: CGFloat = 0.12
        static let darkEmphasized: CGFloat = 0.22
        static let lightNormal: CGFloat = 0.08
        static let lightEmphasized: CGFloat = 0.14
    }

    enum Lens {
        static let darkFillTop: Double = 0.17
        static let darkFillBottom: Double = 0.07
        static let lightFillTop: Double = 0.09
        static let lightFillBottom: Double = 0.05
        static let darkRimTop: Double = 0.38
        static let darkRimMid: Double = 0.06
        static let darkRimBottom: Double = 0.10
        static let lightRimTop: Double = 0.14
        static let lightRimMid: Double = 0.06
        static let lightRimBottom: Double = 0.09
    }
}

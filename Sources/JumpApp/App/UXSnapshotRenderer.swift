#if DEBUG
import AppKit
import CoreImage
import JumpCore
import SwiftUI

/// Debug-only visual QA harness: `Jump --render-ux-qa <dir>` renders palette
/// and Settings states offscreen to PNGs, then exits.
///
/// Offscreen rendering cannot sample the real desktop, so the glass/frosted
/// backdrop is approximated (blurred sample wallpaper + tint + rim). Layout,
/// typography, spacing, accent usage and contrast are rendered for real.
@MainActor
enum UXSnapshotRenderer {
    static func runIfRequested() -> Bool {
        let args = CommandLine.arguments
        guard let flag = args.firstIndex(of: "--render-ux-qa"), args.count > flag + 1 else { return false }
        let dir = URL(fileURLWithPath: args[flag + 1], isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        render(to: dir)
        return true
    }

    private static func render(to dir: URL) {
        PaletteTheme.approximatesGlassForSnapshots = true
        defer { PaletteTheme.approximatesGlassForSnapshots = false }
        let prefs = AppCore.shared.preferences
        let savedTheme = prefs.paletteThemeStyle
        let savedAccent = prefs.paletteAccentColor
        defer {
            prefs.paletteThemeStyle = savedTheme
            prefs.paletteAccentColor = savedAccent
        }

        let scenes: [(String, PaletteThemeStyle, String, NSAppearance.Name, (PaletteState) -> Void)] = [
            ("01-compact-glass-light", .liquidGlass, "system", .aqua, { _ in }),
            ("02-compact-glass-dark", .liquidGlass, "system", .darkAqua, { _ in }),
            ("03-results-glass-violet-dark", .liquidGlass, "violet", .darkAqua, results),
            ("04-results-glass-coral-light", .liquidGlass, "coral", .aqua, results),
            ("05-inline-math-glass-emerald-dark", .liquidGlass, "emerald", .darkAqua, math),
            ("06-inline-math-glass-indigo-light", .liquidGlass, "indigo", .aqua, math),
            ("07-action-panel-glass-dark", .liquidGlass, "blue", .darkAqua, actions),
            ("08-results-minimal-amber-light", .minimal, "amber", .aqua, results),
            ("09-results-minimal-teal-dark", .minimal, "teal", .darkAqua, results),
            ("10-no-results-glass-light", .liquidGlass, "rose", .aqua, noResults),
            ("13-caffeine-search-glass-light", .liquidGlass, "system", .aqua, caffeineSearch(active: false)),
            ("14-caffeine-search-active-glass-dark", .liquidGlass, "violet", .darkAqua, caffeineSearch(active: true)),
            ("15-caffeine-duration-glass-light", .liquidGlass, "system", .aqua, caffeineDuration(input: "2.5", active: false)),
            ("16-caffeine-duration-glass-dark", .liquidGlass, "violet", .darkAqua, caffeineDuration(input: "1", active: true)),
            ("17-caffeine-duration-invalid-minimal-light", .minimal, "coral", .aqua, caffeineDuration(input: "abc", active: false, attempted: true)),
            ("18-caffeine-duration-indefinite-minimal-dark", .minimal, "teal", .darkAqua, caffeineDuration(input: "∞", active: false)),
            ("19-multi-row-selection-glass-dark", .liquidGlass, "system", .darkAqua, resultsSelected(3)),
            ("20-multi-row-selection-glass-light", .liquidGlass, "indigo", .aqua, resultsSelected(2)),
            ("21-caffeine-actions-short-list-glass-light", .liquidGlass, "system", .aqua, caffeineActions),
            ("22-confirmation-glass-dark", .liquidGlass, "rose", .darkAqua, confirmation),
            ("23-compact-minimal-light", .minimal, "system", .aqua, { _ in }),
            ("24-two-rows-glass-light", .liquidGlass, "emerald", .aqua, twoRows),
            ("25-browse-all-glass-light", .liquidGlass, "system", .aqua, browseAll),
            ("26-browse-all-glass-dark", .liquidGlass, "violet", .darkAqua, browseAll),
            ("27-browse-all-minimal-dark", .minimal, "teal", .darkAqua, browseAll),
            ("28-compact-minimal-dark", .minimal, "system", .darkAqua, { _ in }),
            ("29-action-panel-glass-light", .liquidGlass, "indigo", .aqua, actions),
            ("30-action-panel-minimal-dark", .minimal, "amber", .darkAqua, actions),
            ("31-typing-ghost-glass-dark", .liquidGlass, "coral", .darkAqua, results),
            ("32-typing-ghost-glass-light", .liquidGlass, "coral", .aqua, results),
            ("33-typing-math-glass-dark", .liquidGlass, "coral", .darkAqua, math),
            ("35-messages-picker", .liquidGlass, "system", .darkAqua, MessageFixtures.scene("picker")),
            ("36-messages-reply", .liquidGlass, "system", .darkAqua, MessageFixtures.scene("reply")),
            ("36b-messages-reply-direct", .liquidGlass, "system", .darkAqua, MessageFixtures.scene("direct")),
            ("37-messages-expanded", .minimal, "system", .aqua, MessageFixtures.scene("expanded")),
            ("34-typing-no-match-glass-dark", .liquidGlass, "coral", .darkAqua, noResults)
        ]
        defer { qaCaffeine.powerManager.deactivate() }
        for (name, style, accent, appearance, configure) in scenes {
            qaCaffeine.powerManager.deactivate()
            prefs.paletteThemeStyle = style.rawValue
            prefs.paletteAccentColor = accent
            let state = PaletteState()
            configure(state)
            // Scenes show the settled (revealed) list unless they are about typing.
            state.isResultListRevealed = !name.contains("typing")
            let image = renderPalette(state: state, style: style, appearance: appearance)
            write(image, to: dir.appendingPathComponent("\(name).png"))
        }

        prefs.paletteThemeStyle = PaletteThemeStyle.liquidGlass.rawValue
        prefs.paletteAccentColor = "violet"
        for (name, appearance) in [("11-settings-light", NSAppearance.Name.aqua), ("12-settings-dark", .darkAqua)] {
            for pane in SettingsPane.allCases {
                let image = renderSettings(pane: pane, appearance: appearance)
                write(image, to: dir.appendingPathComponent("\(name)-\(pane.rawValue).png"))
            }
        }
    }

    // MARK: Scenes

    private static func item(_ id: String, _ title: String, _ subtitle: String?, _ icon: ItemIcon, badge: String? = nil) -> PaletteItem {
        PaletteItem(
            id: id, moduleID: "qa", title: title, subtitle: subtitle, icon: icon, badge: badge,
            frecencyKey: id, primaryActionID: "open",
            actions: [
                PaletteActionDescriptor(id: "open", title: "Open", icon: "arrow.up.forward.app", shortcutHint: "Return"),
                PaletteActionDescriptor(id: "reveal", title: "Show in Finder", icon: "folder", shortcutHint: "⌘↵"),
                PaletteActionDescriptor(id: "copy", title: "Copy Path", icon: "doc.on.doc", shortcutHint: "⌘⇧C"),
                PaletteActionDescriptor(id: "hide", title: "Hide", icon: "eye.slash", shortcutHint: "⌘H"),
                PaletteActionDescriptor(id: "quit", title: "Quit", icon: "xmark.circle", shortcutHint: "⌘Q", role: .destructive)
            ]
        )
    }

    private static func results(_ state: PaletteState) {
        state.query = "saf"
        state.rootItems = [
            item("safari", "Safari", "/Applications", .appBundlePath("/Applications/Safari.app"), badge: "Running"),
            item("stp", "System Settings", "/System/Applications", .appBundlePath("/System/Applications/System Settings.app")),
            item("clip", "Clipboard History", "Search copied text and images", .sfSymbol("doc.on.clipboard")),
            item("caf", "Caffeine", "Keep Mac awake (58m left)", .sfSymbol("cup.and.saucer.fill"), badge: "58m"),
            item("script", "Sync Notes", "Script · ~/.config/jump/scripts", .sfSymbol("terminal"))
        ]
        state.selectedIndex = 0
    }

    private static func math(_ state: PaletteState) {
        state.query = "24 * 18"
        state.inlineResult = InlineResult(
            id: "calc", moduleID: "calculator", expression: "24 × 18", formattedValue: "432", rawValue: "432",
            primaryActionID: "copy", actions: []
        )
        state.rootItems = [
            item("calc-app", "Calculator", "/System/Applications", .appBundlePath("/System/Applications/Calculator.app"))
        ]
        state.selectedIndex = -1
    }

    private static func actions(_ state: PaletteState) {
        results(state)
        state.isActionPanelOpen = true
        state.actionSelectedIndex = 1
    }

    private static func resultsSelected(_ index: Int) -> (PaletteState) -> Void {
        { state in
            results(state)
            state.selectedIndex = index
        }
    }

    private static func twoRows(_ state: PaletteState) {
        results(state)
        state.query = "sa"
        state.rootItems = Array(state.rootItems.prefix(2))
        state.selectedIndex = 1
    }

    /// ↓ on the empty capsule: pinned Jump options, then every app.
    private static func browseAll(_ state: PaletteState) {
        state.isBrowseAllExpanded = true
        state.rootItems = [
            item("clip", "Clipboard History", "Search copied text and images", .sfSymbol("doc.on.clipboard")),
            item("caf", "Caffeine", "Keep Mac awake", .sfSymbol("cup.and.saucer.fill")),
            item("settings", "Jump Settings", "Theme, modules and hotkey", .sfSymbol("gearshape")),
            item("safari", "Safari", "/Applications", .appBundlePath("/Applications/Safari.app"), badge: "Running"),
            item("cal", "Calendar", "/System/Applications", .appBundlePath("/System/Applications/Calendar.app")),
            item("finder", "Finder", "/System/Library/CoreServices", .appBundlePath("/System/Library/CoreServices/Finder.app"), badge: "Running"),
            item("mail", "Mail", "/System/Applications", .appBundlePath("/System/Applications/Mail.app")),
            item("notes", "Notes", "/System/Applications", .appBundlePath("/System/Applications/Notes.app")),
            item("music", "Music", "/System/Applications", .appBundlePath("/System/Applications/Music.app"))
        ]
        state.selectedIndex = 0
    }

    private static func caffeineActions(_ state: PaletteState) {
        caffeineSearch(active: false)(state)
        state.isActionPanelOpen = true
        state.actionSelectedIndex = 1
    }

    private static func confirmation(_ state: PaletteState) {
        results(state)
        state.confirmationState = PendingConfirmation(
            title: "Quit Safari?",
            message: "Safari has unsaved windows. Quitting closes them.",
            confirmLabel: "Quit",
            moduleID: "qa", actionID: "quit", itemID: "safari"
        )
    }

    private static func noResults(_ state: PaletteState) {
        state.query = "zzqx"
    }

    /// Real module so QA shows exactly what users get (one row, live badge).
    private static let qaCaffeine = CaffeineModule()

    private static func caffeineSearch(active: Bool) -> (PaletteState) -> Void {
        { state in
            if active { qaCaffeine.powerManager.activate(duration: 42 * 60) }
            state.query = "caf"
            state.rootItems = qaCaffeine.rootItems(for: "caf")
            state.selectedIndex = 0
        }
    }

    private static func caffeineDuration(input: String, active: Bool, attempted: Bool = false) -> (PaletteState) -> Void {
        { state in
            if active { qaCaffeine.powerManager.activate(duration: 42 * 60) }
            state.query = "caf"
            let route = ModuleRoute(moduleID: "caffeine", screenID: CaffeineModule.durationScreenID)
            let screen = CaffeineDurationScreenController(route: route, powerManager: qaCaffeine.powerManager)
            screen.input = input
            screen.attemptedSubmit = attempted
            state.screenStack = [screen]
        }
    }

    // MARK: Rendering

    private static func renderPalette(state: PaletteState, style: PaletteThemeStyle, appearance: NSAppearance.Name) -> NSImage {
        let size = PaletteTheme.canvasSize
        let root = PaletteRootContainerView(
            state: state,
            searchFields: SearchFieldRegistry(),
            iconCache: .shared,
            thumbnailPNG: { _ in nil },
            callbacks: PaletteViewCallbacks(
                onQueryChange: {}, onActivate: {}, onBack: {}, onConfirm: {},
                onCancelConfirmation: {}, onRunActionAt: { _ in }, onRefocus: {}
            )
        )
        let content = snapshot(of: NSHostingView(rootView: root), size: size, appearance: appearance)
        return compose(content: content, bubbles: bubbleRects(state: state, style: style), style: style, appearance: appearance)
    }

    /// One approximated glass backdrop. `clip` limits it to the visible pill
    /// column; `fade` fades it out toward the column's bottom edge to match
    /// the SwiftUI edge mask over the partially visible last pill.
    private struct Bubble {
        var rect: NSRect
        var radius: CGFloat
        var clip: NSRect? = nil
        var fade: CGFloat = 0
    }

    /// Bubble rects in canvas coordinates (origin bottom-left, like AppKit).
    private static func bubbleRects(state: PaletteState, style: PaletteThemeStyle) -> [Bubble] {
        let canvas = PaletteTheme.canvasSize
        let x = PaletteTheme.canvasHorizontalInset
        let width = PaletteTheme.panelWidth
        let top = canvas.height - PaletteTheme.canvasTopInset
        switch style {
        case .minimal:
            let height = state.panelHeight
            return [Bubble(rect: NSRect(x: x, y: top - height, width: width, height: height), radius: PaletteTheme.minimalRadius)]
        case .liquidGlass:
            let m = LiquidMetrics.self
            let layout = LiquidLayout(state: state)
            let midX = canvas.width / 2
            let capsuleHeight = m.capsuleHeight
            var rects = [Bubble(
                rect: NSRect(x: midX - layout.capsuleWidth / 2, y: top - capsuleHeight, width: layout.capsuleWidth, height: capsuleHeight),
                radius: capsuleHeight / 2
            )]
            if layout.isScreen {
                let cardTop = top - layout.cardTop
                rects.append(Bubble(
                    rect: NSRect(x: x, y: cardTop - layout.cardHeight, width: width, height: layout.cardHeight),
                    radius: PaletteTheme.glassExpandedRadius
                ))
            } else {
                // Same frames the SwiftUI column lays out (capsule-relative,
                // y down), flipped into canvas coordinates.
                // The scroll frame extends `listVerticalBleed` past the column.
                let columnBottom = top - layout.pillsTop - layout.listHeight - m.listVerticalBleed
                let column = NSRect(x: 0, y: columnBottom, width: canvas.width, height: layout.listHeight + m.listVerticalBleed * 2)
                for frame in layout.pillFrames(state: state) {
                    let rect = NSRect(x: midX + frame.minX, y: top - frame.maxY, width: frame.width, height: frame.height)
                    let overflows = rect.minY < columnBottom - 0.5
                    rects.append(Bubble(
                        rect: rect,
                        radius: frame.height / 2,
                        clip: overflows ? column : nil,
                        fade: overflows && layout.listOverflows ? 28 : 0
                    ))
                }
            }
            return rects
        }
    }

    private static func renderSettings(pane: SettingsPane, appearance: NSAppearance.Name) -> NSImage {
        let diagnostics = SettingsDiagnostics(
            hotKeyStatus: { .registered }, spotlightConflict: { false }, onTestHotKey: {},
            onOpenSpotlightSettings: {},
            clipboardStatus: { SettingsClipboardStatus(pasteboard: "Watching", keychain: "Unlocked") },
            onResetClipboardKey: {}, onClearClipboardHistory: {}, onRetryClipboardKeychain: {},
            skippedScripts: {
                [SkippedScriptDiagnostic(filename: "backup.sh", path: "~/.config/jump/scripts/backup.sh", reason: "Not executable — run chmod +x to enable")]
            }, onOpenScriptsFolder: {}, onReloadScripts: {}, clipboardCount: { 128 },
            signingSummary: { "Apple Development" }, footprintMB: { 31.4 },
            moduleRows: {
                [
                    SettingsModuleRow(id: "apps", displayName: "Applications", isEnabled: true),
                    SettingsModuleRow(id: "calculator", displayName: "Inline Math", isEnabled: true),
                    SettingsModuleRow(id: "messages", displayName: "Messages Quick Reply", isEnabled: false),
                    SettingsModuleRow(id: "caffeine", displayName: "Caffeine", isEnabled: true),
                    SettingsModuleRow(id: "scripts", displayName: "Scripts", isEnabled: false)
                ]
            },
            onToggleModule: { _, _ in }
        )
        let view = SettingsView(
            preferences: AppCore.shared.preferences,
            diagnostics: diagnostics,
            initialPane: pane
        )
        let size = NSSize(width: 760, height: 560)
        let content = snapshot(of: NSHostingView(rootView: view), size: size, appearance: appearance, opaque: true)
        return content
    }

    private static func snapshot(of view: NSView, size: NSSize, appearance: NSAppearance.Name, opaque: Bool = false) -> NSImage {
        let window = NSWindow(
            contentRect: NSRect(origin: NSPoint(x: -20_000, y: -20_000), size: size),
            styleMask: opaque ? [.titled, .fullSizeContentView] : [.borderless],
            backing: .buffered,
            defer: false
        )
        window.titlebarAppearsTransparent = true
        window.appearance = NSAppearance(named: appearance)
        window.isOpaque = opaque
        window.backgroundColor = opaque ? .windowBackgroundColor : .clear
        view.frame = NSRect(origin: .zero, size: size)
        window.contentView = view
        window.orderFrontRegardless()
        for _ in 0..<6 {
            view.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.08))
        }
        let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
        view.cacheDisplay(in: view.bounds, to: rep)
        window.orderOut(nil)
        let image = NSImage(size: size)
        image.addRepresentation(rep)
        return image
    }

    /// Sample wallpaper + approximated per-bubble backdrop + SwiftUI content.
    ///
    /// Offscreen capture cannot run the Liquid Glass / behind-window shaders,
    /// so each bubble's backdrop is approximated (blurred wallpaper + tint +
    /// specular rim). The SwiftUI layer — layout, the bubbles' own shadows,
    /// tinted floating ⌘K glass, text and accents — is drawn for real on top.
    private static func compose(content: NSImage, bubbles: [Bubble], style: PaletteThemeStyle, appearance: NSAppearance.Name) -> NSImage {
        let dark = appearance == .darkAqua
        let canvas = content.size
        let wallpaper = makeWallpaper(size: canvas, dark: dark)
        let blur = blurred(wallpaper, radius: style == .liquidGlass ? 14 : 30)

        let output = NSImage(size: canvas)
        output.lockFocus()
        wallpaper.draw(in: NSRect(origin: .zero, size: canvas))

        for bubble in bubbles {
            let rect = bubble.rect
            let radius = bubble.radius
            let shape = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
            NSGraphicsContext.saveGraphicsState()
            if let clip = bubble.clip {
                NSBezierPath(rect: clip).addClip()
                // Fade the backdrop toward the column's bottom edge, like the
                // SwiftUI edge mask does for the content.
                if bubble.fade > 0, let context = NSGraphicsContext.current?.cgContext {
                    context.beginTransparencyLayer(auxiliaryInfo: nil)
                }
            }
            shape.addClip()
            blur.draw(in: NSRect(origin: .zero, size: canvas))
            let tint: NSColor = switch (style, dark) {
            case (.liquidGlass, false): NSColor.white.withAlphaComponent(0.40)
            case (.liquidGlass, true): NSColor.black.withAlphaComponent(0.36)
            case (.minimal, false): NSColor(white: 0.97, alpha: 0.78)
            case (.minimal, true): NSColor(white: 0.14, alpha: 0.82)
            }
            tint.setFill()
            rect.fill()
            if style == .liquidGlass {
                // Specular rim: bright top lip, faint elsewhere.
                let rim = NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: radius, yRadius: radius)
                rim.lineWidth = 1
                NSColor.white.withAlphaComponent(dark ? 0.20 : 0.65).setStroke()
                rim.stroke()
            }
            if let clip = bubble.clip, bubble.fade > 0, let context = NSGraphicsContext.current?.cgContext {
                // Erase toward the bottom: clear at the edge, opaque `fade` pt up.
                let fadeRect = NSRect(x: clip.minX, y: clip.minY, width: clip.width, height: bubble.fade)
                context.setBlendMode(.destinationOut)
                NSGradient(colors: [NSColor.black, NSColor.black.withAlphaComponent(0)])?
                    .draw(in: fadeRect, angle: 90)
                context.setBlendMode(.normal)
                context.endTransparencyLayer()
            }
            NSGraphicsContext.restoreGraphicsState()
        }
        content.draw(in: NSRect(origin: .zero, size: canvas))
        output.unlockFocus()
        return output
    }

    private static func makeWallpaper(size: NSSize, dark: Bool) -> NSImage {
        let image = NSImage(size: size)
        image.lockFocus()
        let base = dark
            ? NSGradient(colors: [NSColor(srgbRed: 0.08, green: 0.10, blue: 0.20, alpha: 1), NSColor(srgbRed: 0.22, green: 0.10, blue: 0.24, alpha: 1)])
            : NSGradient(colors: [NSColor(srgbRed: 0.62, green: 0.78, blue: 0.98, alpha: 1), NSColor(srgbRed: 0.98, green: 0.78, blue: 0.70, alpha: 1)])
        base?.draw(in: NSRect(origin: .zero, size: size), angle: -35)
        let blobs: [(CGFloat, CGFloat, CGFloat, NSColor)] = [
            (0.18, 0.75, 200, dark ? .systemPurple : .systemTeal),
            (0.82, 0.30, 240, dark ? .systemBlue : .systemPink),
            (0.55, 0.85, 160, .systemOrange)
        ]
        for (x, y, r, color) in blobs {
            let rect = NSRect(x: size.width * x - r, y: size.height * y - r, width: r * 2, height: r * 2)
            NSGradient(colors: [color.withAlphaComponent(dark ? 0.55 : 0.6), color.withAlphaComponent(0)])?
                .draw(in: NSBezierPath(ovalIn: rect), relativeCenterPosition: .zero)
        }
        image.unlockFocus()
        return image
    }

    private static func blurred(_ image: NSImage, radius: Double) -> NSImage {
        guard let tiff = image.tiffRepresentation, let input = CIImage(data: tiff) else { return image }
        let filter = CIFilter(name: "CIGaussianBlur")!
        filter.setValue(input.clampedToExtent(), forKey: kCIInputImageKey)
        filter.setValue(radius, forKey: kCIInputRadiusKey)
        guard let out = filter.outputImage?.cropped(to: input.extent) else { return image }
        let rep = NSCIImageRep(ciImage: out)
        let result = NSImage(size: image.size)
        result.addRepresentation(rep)
        return result
    }

    private static func write(_ image: NSImage, to url: URL) {
        guard let tiff = image.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff),
              let png = rep.representation(using: .png, properties: [:])
        else { return }
        try? png.write(to: url)
        print("wrote \(url.path)")
    }
}
#endif

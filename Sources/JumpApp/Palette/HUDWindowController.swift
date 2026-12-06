import AppKit
import JumpCore

/// One non-activating pill, reused for every toast.
///
/// Auto-hiding toasts and persistent "still running" messages share the panel
/// so a burst of updates cannot leak windows. A newer message cancels the
/// fade that belonged to the previous one.
@MainActor
final class HUDWindowController {
    private var panel: NSPanel?
    private var pill: HUDPillView?
    private var glass: NSGlassEffectView?
    private var hideTask: Task<Void, Never>?
    private var fadeTask: Task<Void, Never>?
    private var animationGeneration: UInt64 = 0
    private var persistentMessages: [UUID: String] = [:]
    private var persistentOrder: [UUID] = []

    func showToast(_ message: String, style: ToastStyle, duration: TimeInterval = 1.6) {
        hideTask?.cancel()
        hideTask = nil
        render(message: message, style: style)
        scheduleHide(after: duration)
    }

    func showPersistent(_ message: String, token: UUID) {
        hideTask?.cancel()
        hideTask = nil
        persistentMessages[token] = message
        persistentOrder.removeAll { $0 == token }
        persistentOrder.append(token)
        render(message: message, style: .info)
    }

    func dismissPersistent(token: UUID) {
        persistentMessages.removeValue(forKey: token)
        persistentOrder.removeAll { $0 == token }
        if let visible = persistentOrder.last, let message = persistentMessages[visible] {
            render(message: message, style: .info)
            return
        }
        if hideTask == nil {
            fadeOut()
        }
    }

    private func scheduleHide(after duration: TimeInterval) {
        hideTask?.cancel()
        let delay = duration.isFinite ? max(duration, 0) : 1.6
        hideTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: .seconds(delay))
            } catch {
                return
            }
            guard let self, !Task.isCancelled else { return }
            self.hideTask = nil
            if let token = self.persistentOrder.last, let message = self.persistentMessages[token] {
                self.render(message: message, style: .info)
            } else {
                self.fadeOut()
            }
        }
    }

    private func render(message: String, style: ToastStyle) {
        let panel = ensurePanel()
        guard let pill else { return }

        animationGeneration &+= 1
        fadeTask?.cancel()
        fadeTask = nil

        applyBackdrop(style: style, to: panel, pill: pill)
        pill.message = message
        pill.style = style
        pill.setAccessibilityLabel(accessibilityLabel(for: message, style: style))

        let size = pill.fittedSize()
        position(panel, size: size)
        pill.needsDisplay = true
        panel.invalidateShadow()

        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let alreadyVisible = panel.isVisible && panel.alphaValue > 0.05
        if alreadyVisible || reduceMotion {
            snapAlpha(of: panel, to: 1)
            if !panel.isVisible {
                panel.orderFrontRegardless()
            }
            return
        }

        panel.alphaValue = 0
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.12
            panel.animator().alphaValue = 1
        }
    }

    private func fadeOut() {
        guard let panel else { return }
        animationGeneration &+= 1
        let generation = animationGeneration
        fadeTask?.cancel()

        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let duration: TimeInterval = reduceMotion ? 0 : 0.18
        if panel.isVisible {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = duration
                panel.animator().alphaValue = 0
            }
        }

        fadeTask = Task { @MainActor [weak self] in
            if duration > 0 {
                try? await Task.sleep(for: .seconds(duration))
            }
            guard let self, !Task.isCancelled, self.animationGeneration == generation else { return }
            self.panel?.orderOut(nil)
            self.panel?.alphaValue = 0
            self.fadeTask = nil
        }
    }

    private func snapAlpha(of panel: NSPanel, to value: CGFloat) {
        NSAnimationContext.beginGrouping()
        NSAnimationContext.current.duration = 0
        panel.animator().alphaValue = value
        NSAnimationContext.endGrouping()
        panel.alphaValue = value
    }

    private func ensurePanel() -> NSPanel {
        if let panel { return panel }
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 120, height: HUDPillView.height),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .statusBar
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isMovableByWindowBackground = false
        panel.isReleasedWhenClosed = false
        panel.isRestorable = false
        panel.animationBehavior = .none

        let pill = HUDPillView(frame: NSRect(x: 0, y: 0, width: 120, height: HUDPillView.height))
        pill.autoresizingMask = [.width, .height]
        panel.contentView = pill
        self.panel = panel
        self.pill = pill
        return panel
    }

    /// Liquid Glass: the pill sits inside a capsule `NSGlassEffectView` tinted
    /// green/red for success/error. Minimal: the pill paints its own solid fill.
    private func applyBackdrop(style: ToastStyle, to panel: NSPanel, pill: HUDPillView) {
        let wantsGlass = PaletteTheme.isGlass
        pill.usesGlass = wantsGlass
        if wantsGlass {
            let glass = self.glass ?? {
                let view = NSGlassEffectView(frame: NSRect(x: 0, y: 0, width: 120, height: HUDPillView.height))
                view.style = .regular
                view.autoresizingMask = [.width, .height]
                self.glass = view
                return view
            }()
            glass.cornerRadius = HUDPillView.height / 2
            glass.tintColor = PaletteTheme.hudGlassTint(for: style)
            if panel.contentView !== glass {
                pill.removeFromSuperview()
                pill.frame = glass.bounds
                glass.contentView = pill
                panel.contentView = glass
            }
        } else if panel.contentView !== pill {
            pill.removeFromSuperview()
            glass?.contentView = nil
            panel.contentView = pill
        }
    }

    private func position(_ panel: NSPanel, size: NSSize) {
        guard let screen = PalettePanel.targetScreenForCurrentCursor() ?? NSScreen.main ?? NSScreen.screens.first else {
            return
        }
        let visible = screen.visibleFrame
        let margin: CGFloat = 12
        let width = min(size.width, max(visible.width - margin * 2, 1))
        let originX = visible.midX - width / 2
        let originY = visible.minY + 28
        panel.setFrame(
            NSRect(x: originX, y: originY, width: width, height: size.height),
            display: true,
            animate: false
        )
    }

    private func accessibilityLabel(for message: String, style: ToastStyle) -> String {
        switch style {
        case .info:
            return message
        case .success:
            return "Success. \(message)"
        case .error:
            return "Error. \(message)"
        }
    }
}

@MainActor
private final class HUDPillView: NSView {
    static let height: CGFloat = 36
    private static let horizontalPadding: CGFloat = 16
    private static let maxTextWidth: CGFloat = 440
    private static let symbolSlot: CGFloat = 22

    var usesGlass = false {
        didSet { if oldValue != usesGlass { needsDisplay = true } }
    }

    var message: String = "" {
        didSet { needsDisplay = true }
    }

    var style: ToastStyle = .info {
        didSet { needsDisplay = true }
    }

    override var isOpaque: Bool { false }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = true
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
    }

    required init?(coder: NSCoder) {
        fatalError("HUDPillView is created in code")
    }

    override func layout() {
        super.layout()
        layer?.cornerRadius = bounds.height / 2
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    func fittedSize() -> NSSize {
        let textWidth = ceil(measuredTextWidth())
        let symbolWidth = Self.symbolSlot
        let raw = textWidth + symbolWidth + Self.horizontalPadding * 2
        let width = min(max(raw, 96), Self.maxTextWidth + symbolWidth + Self.horizontalPadding * 2)
        return NSSize(width: width, height: Self.height)
    }

    override func draw(_ dirtyRect: NSRect) {
        layer?.cornerRadius = bounds.height / 2
        if !usesGlass {
            PaletteTheme.hudBackground(for: style).setFill()
            bounds.fill()
        }

        let foreground = PaletteTheme.hudForeground(for: style, glass: usesGlass)
        let symbolWidth = drawSymbol(tint: PaletteTheme.hudSymbolTint(for: style, glass: usesGlass))
        let textRect = bounds.insetBy(dx: Self.horizontalPadding, dy: 0)
        let drawingRect = NSRect(
            x: textRect.minX + symbolWidth,
            y: textRect.minY,
            width: max(textRect.width - symbolWidth, 0),
            height: textRect.height
        )

        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .left
        paragraph.lineBreakMode = .byTruncatingTail
        let attributes: [NSAttributedString.Key: Any] = [
            .font: PaletteTheme.hudFont,
            .foregroundColor: foreground,
            .paragraphStyle: paragraph
        ]
        let textSize = (message as NSString).size(withAttributes: attributes)
        let textBounds = NSRect(
            x: drawingRect.minX,
            y: floor((bounds.height - textSize.height) / 2),
            width: drawingRect.width,
            height: ceil(textSize.height)
        )
        (message as NSString).draw(in: textBounds, withAttributes: attributes)
    }

    private func measuredTextWidth() -> CGFloat {
        let attributes: [NSAttributedString.Key: Any] = [.font: PaletteTheme.hudFont]
        return (message as NSString).size(withAttributes: attributes).width
    }

    private func drawSymbol(tint: NSColor) -> CGFloat {
        let name = PaletteTheme.hudSymbolName(for: style)
        guard let base = NSImage(systemSymbolName: name, accessibilityDescription: nil) else {
            return 0
        }
        let isDot = style == .info
        let configuration = NSImage.SymbolConfiguration(pointSize: isDot ? 7 : 14, weight: .semibold)
            .applying(NSImage.SymbolConfiguration(paletteColors: [tint]))
        let image = base.withSymbolConfiguration(configuration) ?? base
        // Keep the symbol's own aspect ratio; center it in a 15 pt slot.
        let natural = image.size
        let symbolSize = NSSize(width: ceil(natural.width), height: ceil(natural.height))
        let slotCenterX = Self.horizontalPadding + 7.5
        let symbolRect = NSRect(
            x: floor(slotCenterX - symbolSize.width / 2),
            y: floor((bounds.height - symbolSize.height) / 2),
            width: symbolSize.width,
            height: symbolSize.height
        )
        image.draw(
            in: symbolRect,
            from: .zero,
            operation: .sourceOver,
            fraction: 1,
            respectFlipped: true,
            hints: nil
        )
        return Self.symbolSlot
    }
}

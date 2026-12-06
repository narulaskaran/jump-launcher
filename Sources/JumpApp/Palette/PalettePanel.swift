import AppKit
import QuartzCore
import SwiftUI

/// Borderless, non-activating palette panel that acts as a **stationary
/// transparent canvas**.
///
/// The window is sized once for the tallest palette state plus shadow bleed
/// (`PaletteTheme.canvasSize`) and positioned once per `show()`. It never
/// calls `setFrame` or `invalidateShadow()` while typing, browsing, opening
/// ⌘K, or pushing screens: every grow/shrink, capsule → card morph and
/// floating bubble lives inside SwiftUI and animates on the render server.
///
/// The window itself is clear and shadowless; the SwiftUI bubbles draw their
/// own glass and shadows. The controller routes clicks outside those surfaces
/// through to the app underneath and dismisses the palette.
@MainActor
final class PalettePanel: NSPanel {
    override init(
        contentRect: NSRect,
        styleMask: NSWindow.StyleMask,
        backing backingStoreType: NSWindow.BackingStoreType,
        defer flag: Bool
    ) {
        super.init(
            contentRect: contentRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: backingStoreType,
            defer: flag
        )
        configureChrome()
    }

    convenience init() {
        self.init(
            contentRect: NSRect(origin: .zero, size: PaletteTheme.canvasSize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
    }

    required init?(coder: NSCoder) {
        fatalError("PalettePanel is created in code")
    }

    override var canBecomeKey: Bool { true }

    override var canBecomeMain: Bool { false }

    /// Screen under the cursor, then the main screen, then any attached screen.
    static func targetScreenForCurrentCursor() -> NSScreen? {
        let cursor = NSEvent.mouseLocation
        if let screen = NSScreen.screens.first(where: { NSMouseInRect(cursor, $0.frame, false) }) {
            return screen
        }
        return NSScreen.main ?? NSScreen.screens.first
    }

    /// Canvas frame for `screen`: the search capsule's top edge sits 14% (Liquid Glass) or 22% (Minimal) of
    /// the way down from `visibleFrame.maxY`, centered horizontally. The
    /// canvas extends `canvasTopInset` above that edge for shadow bleed and is
    /// clamped so the capsule itself always stays on the visible frame.
    func computeCanvasFrame(on screen: NSScreen) -> NSRect {
        let visible = screen.visibleFrame
        let size = PaletteTheme.canvasSize
        // Liquid Glass opens high (Liquid Mix); Minimal keeps its v1 spot.
        let capsuleTop = visible.maxY - visible.height * (PaletteTheme.isGlass ? 0.14 : 0.22)
        var originX = visible.midX - size.width / 2
        var originY = capsuleTop + PaletteTheme.canvasTopInset - size.height

        // Keep the 680 pt bubbles inside the visible frame; the clear bleed
        // margins may hang off-screen.
        let inset = PaletteTheme.canvasHorizontalInset
        originX = min(max(originX, visible.minX - inset), visible.maxX - size.width + inset)
        let maxOriginY = visible.maxY - size.height + PaletteTheme.canvasTopInset
        let minOriginY = visible.minY - PaletteTheme.canvasBottomInset
        originY = min(max(originY, minOriginY), maxOriginY)

        return NSRect(origin: NSPoint(x: originX.rounded(), y: originY.rounded()), size: size)
    }

    /// Positions the canvas. Called from `show()` only — never per keystroke.
    func placeCanvas(on screen: NSScreen) {
        let next = computeCanvasFrame(on: screen)
        guard next != frame else { return }
        setFrame(next, display: false, animate: false)
    }

    /// Spotlight-style entrance: a quick fade plus a soft spring "pop" from
    /// 96.5% around the search capsule. Purely presentational: the panel is
    /// already key and the field already focused, so typing is never delayed.
    /// Skipped entirely under Reduce Motion.
    func playEntrance() {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
              let layer = contentView?.layer
        else {
            alphaValue = 1
            return
        }
        alphaValue = 0
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.16
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            animator().alphaValue = 1
        }

        let bounds = layer.bounds
        let scale: CGFloat = 0.965
        let capsuleHeight = PaletteTheme.isGlass ? LiquidMetrics.capsuleHeight : PaletteTheme.compactHeight
        let capsuleCenterFromTop = PaletteTheme.canvasTopInset + capsuleHeight / 2
        let center = CGPoint(
            x: bounds.midX,
            y: layer.isGeometryFlipped ? bounds.minY + capsuleCenterFromTop : bounds.maxY - capsuleCenterFromTop
        )
        let anchor = CGPoint(
            x: bounds.minX + bounds.width * layer.anchorPoint.x,
            y: bounds.minY + bounds.height * layer.anchorPoint.y
        )
        let from = CATransform3DConcat(
            CATransform3DMakeScale(scale, scale, 1),
            CATransform3DMakeTranslation((center.x - anchor.x) * (1 - scale), (center.y - anchor.y) * (1 - scale), 0)
        )
        let spring = CASpringAnimation(keyPath: "transform")
        spring.fromValue = NSValue(caTransform3D: from)
        spring.toValue = NSValue(caTransform3D: CATransform3DIdentity)
        spring.mass = 1
        spring.stiffness = 420
        spring.damping = 28
        spring.duration = spring.settlingDuration
        layer.add(spring, forKey: "jump.entrance")
    }

    /// AppKit would otherwise slide a borderless window back onto the visible
    /// frame and undo the top anchor.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }

    private func configureChrome() {
        styleMask = [.borderless, .nonactivatingPanel]
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        isFloatingPanel = true
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = false
        isOpaque = false
        backgroundColor = .clear
        // The bubbles draw their own shadows; a window shadow would outline
        // the invisible canvas and force `invalidateShadow()` on every change.
        hasShadow = false
        isMovableByWindowBackground = false
        isReleasedWhenClosed = false
        isRestorable = false
        animationBehavior = .none
        tabbingMode = .disallowed
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
    }
}

/// SwiftUI host that never reports a sizing preference back to `NSWindow`.
/// The canvas is fixed-size, so the host only ever fills it.
@MainActor
final class NonSizingHostingView<Content: View>: NSHostingView<Content> {
    required init(rootView: Content) {
        super.init(rootView: rootView)
        sizingOptions = []
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        setContentHuggingPriority(.defaultLow, for: .horizontal)
        setContentHuggingPriority(.defaultLow, for: .vertical)
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        setContentCompressionResistancePriority(.defaultLow, for: .vertical)
    }

    required init?(coder: NSCoder) {
        fatalError("NonSizingHostingView is created in code")
    }

    override var isOpaque: Bool { false }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        sizingOptions = []
    }
}

/// Behind-window frosted backdrop for the Minimal theme, masked to a
/// continuous rounded rect so the blur never bleeds past the card's corners.
struct FrostedBackdrop: NSViewRepresentable {
    var cornerRadius: CGFloat

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .popover
        view.blendingMode = .behindWindow
        view.state = .active
        view.isEmphasized = true
        view.maskImage = Self.roundedMask(radius: cornerRadius)
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {
        view.maskImage = Self.roundedMask(radius: cornerRadius)
    }

    /// Stretchable mask so the frosted material keeps continuous corners at
    /// every content-hugging height.
    static func roundedMask(radius: CGFloat) -> NSImage {
        let edge = radius * 2 + 1
        let image = NSImage(size: NSSize(width: edge, height: edge), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        image.resizingMode = .stretch
        return image
    }
}

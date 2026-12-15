import AppKit
import JumpCore
import Observation
import os
import QuartzCore
import SwiftUI

private let paletteLog = Logger(subsystem: "com.ksn.jump", category: "Palette")
private let paletteSignposter = OSSignposter(subsystem: "com.ksn.jump", category: "Palette")

/// Owns the palette panel, keyboard routing, and `PaletteContext` dispatch.
@MainActor
final class PaletteWindowController: NSObject, NSWindowDelegate, PaletteContext {
    let panel: PalettePanel
    let state: PaletteState
    let searchFields = SearchFieldRegistry()
    let hud: HUDWindowController
    let iconCache: IconCache
    let registry: ModuleRegistry

    /// AppCore refreshes script mtimes and the caffeine badge before results are built.
    var onWillShow: (@MainActor () -> Void)?
    var onOpenSettings: (@MainActor () -> Void)?
    var onRecordFrecencyUse: (@MainActor (String) -> Void)?
    var onReloadApplications: (@MainActor () async -> Int)?
    var onReloadScripts: (@MainActor () async -> Int)?
    /// Per-install pasteboard marker. Empty skips the internal write.
    var internalPasteboardToken: (@MainActor () -> String)?
    /// AppCore performs the pasteboard write so this controller does not depend on PasteboardMonitor.
    var onWritePasteboard: (@MainActor (PasteboardPayload, String?) -> Void)?

    private(set) var isTransitioningToSettings = false
    /// Set while an AppKit modal or save panel is up so resign-key does not dismiss.
    var isPresentingModal = false {
        didSet {
            guard oldValue, !isPresentingModal, panel.isVisible else { return }
            panel.makeKey()
            refocusSearchField()
        }
    }
    private(set) var isInShowTransition = false

    /// The warm-up pass orders the panel in at alpha 0; that is not "visible".
    var isVisible: Bool { panel.isVisible && !isPrewarming }

    private nonisolated(unsafe) var keyMonitorToken: Any?
    private nonisolated(unsafe) var localPointerMonitor: Any?
    private nonisolated(unsafe) var globalPointerMonitor: Any?
    private var isHiding = false
    private var isPerformingAction = false
    private var isApplyingSearchText = false
    private var didPrewarmRendering = false
    private var isPrewarming = false
    private var isHostingViewInstalled = false
    private var showGeneration: UInt64 = 0
    private var idleTeardownTask: Task<Void, Never>?
    private var deferredPillPoolTask: Task<Void, Never>?
    private var pendingPreFocusKeyEvents: [NSEvent] = []
    private var isFlushingPreFocusKeys = false
    private var cachedMinimalPanelHeight: CGFloat = PaletteTheme.compactHeight

    init(
        registry: ModuleRegistry,
        state: PaletteState = PaletteState(),
        iconCache: IconCache = .shared,
        hud: HUDWindowController = HUDWindowController()
    ) {
        self.registry = registry
        self.state = state
        self.iconCache = iconCache
        self.hud = hud
        panel = PalettePanel()
        super.init()
        panel.delegate = self
        installContentView()
        installKeyMonitor()
        state.onPresentationChanged = { [weak self] in
            self?.refreshPointerHitCache()
            self?.updatePointerRouting()
        }
        iconCache.onAppIconLoaded = { [weak self] path in
            self?.state.liquidSurface.notifyAppIconLoaded(path: path)
        }
        searchFields.onActiveFieldAvailable = { [weak self] in
            // A push can still have the outgoing root field mounted. Wait for
            // the replacement field to join the panel before focusing it.
            guard let self, self.isVisible,
                  self.state.activeScreen?.searchPlaceholder != nil || !self.pendingPreFocusKeyEvents.isEmpty else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.isVisible, self.panel.isKeyWindow,
                      self.state.activeScreen?.searchPlaceholder != nil || !self.pendingPreFocusKeyEvents.isEmpty else { return }
                if !self.searchFieldIsFirstResponder {
                    self.searchFields.focusActiveField(in: self.panel)
                }
                self.flushPendingPreFocusKeys()
            }
        }
    }

    deinit {
        if let keyMonitorToken {
            NSEvent.removeMonitor(keyMonitorToken)
        }
        if let localPointerMonitor {
            NSEvent.removeMonitor(localPointerMonitor)
        }
        if let globalPointerMonitor {
            NSEvent.removeMonitor(globalPointerMonitor)
        }
    }

    // MARK: - Show / hide

    func toggle() {
        if isVisible {
            hide()
        } else {
            show()
        }
    }

    func show() {
        let signpostID = paletteSignposter.makeSignpostID()
        let interval = paletteSignposter.beginInterval("ShowPalette", id: signpostID)
        showGeneration &+= 1
        let generation = showGeneration
        isInShowTransition = true
        cancelIdleTeardown()
        cancelDeferredPillPoolMount()
        endPrewarm()

        // Claim WindowServer keyboard focus BEFORE installing/laying out the
        // SwiftUI hosting view or registering pointer monitors. On a cold open
        // (post idle teardown), panel.contentView is a transparent bare NSView,
        // so orderFrontRegardless() + makeKey() completes in ~3 ms and
        // WindowServer queues subsequent keystrokes to Jump instead of leaking
        // them to the previously-key app.
        placeOnTargetScreen()
        panel.orderFrontRegardless()
        panel.makeKey()
        paletteSignposter.emitEvent("PanelMadeKey", id: signpostID)

        installContentViewIfNeeded()
        onWillShow?()
        if state.activeScreen == nil {
            state.refreshRootResults(registry: registry)
        }
        panel.contentView?.layoutSubtreeIfNeeded()
        if !panel.isKeyWindow {
            panel.makeKey()
        }
        searchFields.focusActiveField(in: panel)
        flushPendingPreFocusKeys()
        // Presentational only: focus is already set above, so the first
        // keystroke lands even while the entrance spring is still running.
        panel.playEntrance()
        startMonitoringPointer()
        refreshPointerHitCache()
        updatePointerRouting()
        let focused = searchFieldIsFirstResponder
        paletteSignposter.emitEvent("SearchFieldFirstResponder", id: signpostID)
        paletteSignposter.endInterval("ShowPalette", interval)
        let focusedLabel = focused ? "yes" : "no"
        let itemCount = state.rootItems.count
        paletteLog.log("Palette shown focused=\(focusedLabel, privacy: .public) items=\(itemCount, privacy: .public)")

        DispatchQueue.main.async { [weak self] in
            guard let self, self.showGeneration == generation else { return }
            if self.isVisible {
                if !self.searchFieldIsFirstResponder {
                    self.panel.contentView?.layoutSubtreeIfNeeded()
                    self.searchFields.focusActiveField(in: self.panel)
                }
                self.isInShowTransition = false
                self.flushPendingPreFocusKeys(allowUnfocusedFallback: true)
                self.refreshPointerHitCache()
                self.updatePointerRouting()
                self.scheduleDeferredPillPoolMount(generation: generation)
            } else {
                self.isInShowTransition = false
            }
        }
    }

    /// One-time warm-up so keystroke #1 never pays for a cold SwiftUI build.
    ///
    /// Runs a throwaway browse-all layout once in the real panel — fully
    /// transparent, click-through and never key — then tears down the pill pool
    /// and reclaims transient memory so idle footprint stays lean while type
    /// metadata, font caches, and RenderBox pipelines remain warm.
    func prewarmRendering() {
        guard !panel.isVisible, !didPrewarmRendering else { return }
        didPrewarmRendering = true
        isPrewarming = true
        cancelIdleTeardown()
        installContentViewIfNeeded()
        // Warm static text-width constants (incl. Unicode "↩" fallback font) off the first keystroke.
        _ = LiquidMetrics.returnHintWidth
        _ = LiquidMetrics.restHintsWidth
        _ = LiquidMetrics.noMatchingActionsWidth
        // Composited at alpha 0 in its real spot (off-screen windows skip the
        // render server, which is the part worth warming).
        if let screen = PalettePanel.targetScreenForCurrentCursor() {
            panel.placeCanvas(on: screen)
        }
        panel.alphaValue = 0
        panel.ignoresMouseEvents = true
        panel.orderFrontRegardless()

        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        state.warmBrowseAllCache(registry: registry)
        withTransaction(transaction) {
            state.performBatch {
                state.isBrowseAllExpanded = true
                state.refreshRootResults(registry: registry)
                if let tabRow = state.rootItems.prefix(LiquidSurfaceModel.slotCount).firstIndex(where: { $0.tabAction != nil }) {
                    state.selectedIndex = tabRow
                }
            }
        }
        let warmStart = ContinuousClock.now
        panel.contentView?.layoutSubtreeIfNeeded()
        panel.displayIfNeeded()
        withTransaction(transaction) {
            state.performBatch {
                state.isBrowseAllExpanded = false
                state.query = "a"
                state.refreshRootResults(registry: registry)
            }
        }
        writeFieldString("a")
        panel.contentView?.layoutSubtreeIfNeeded()
        let warmCost = ContinuousClock.now - warmStart
        paletteLog.log("Palette prewarm layout+draw \(String(describing: warmCost), privacy: .public) rows=\(self.state.rootItems.count, privacy: .public)")

        // Prewarm the hot set of app icons off-main in browse-all order.
        iconCache.prewarm(appBundlePaths: state.cachedBrowseAllAppPaths())

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            // A hotkey press during warm-up already took the panel over.
            guard let self, self.isPrewarming else { return }
            self.endPrewarm()
            self.panel.contentView?.layoutSubtreeIfNeeded()
            CATransaction.flush()
            self.panel.orderOut(nil)
            self.panel.alphaValue = 1
            self.iconCache.purgeTransientCachesOnHide()
            LiquidMetrics.purgeTextWidthCache()
            self.scheduleIdleTeardown(after: 1.0)
            ProcessDiagnostics.reclaimIdleMemory(after: 0.4)
        }
    }

    /// Drops warm-up state so a real `show()` always starts clean.
    private func endPrewarm() {
        guard isPrewarming else { return }
        isPrewarming = false
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            state.resetOnHide()
        }
        writeFieldString("")
        panel.alphaValue = 1
        panel.ignoresMouseEvents = false
    }

    func hide() {
        guard !isHiding else { return }
        isHiding = true
        defer { isHiding = false }

        showGeneration &+= 1
        isInShowTransition = false
        cancelDeferredPillPoolMount()
        pendingPreFocusKeyEvents.removeAll(keepingCapacity: false)

        let needsReset = panel.isVisible
            || panel.isKeyWindow
            || state.activeScreen != nil
            || state.inlineResult != nil
            || state.confirmationState != nil
            || state.isActionPanelOpen
            || !state.query.isEmpty
            || !state.rootItems.isEmpty
            || state.liquidSurface.chrome.isPillPoolMounted
        if panel.isVisible {
            panel.orderOut(nil)
            paletteLog.debug("Palette ordered out")
        }
        stopMonitoringPointer()
        panel.alphaValue = 1
        guard needsReset else { return }
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            state.resetOnHide()
        }
        writeFieldString("")
        // Ordered-out windows skip automatic UpdateCycle passes; flush once so
        // SwiftUI tears down the pill pool and any popped sub-screen views now.
        panel.contentView?.layoutSubtreeIfNeeded()
        CATransaction.flush()
        iconCache.purgeTransientCachesOnHide()
        LiquidMetrics.purgeTextWidthCache()
        registry.notifyPaletteDidHide()
        scheduleIdleTeardown(after: 4.0)
        ProcessDiagnostics.reclaimIdleMemory(after: 0.6)
    }

    private func cancelIdleTeardown() {
        idleTeardownTask?.cancel()
        idleTeardownTask = nil
    }

    private func cancelDeferredPillPoolMount() {
        deferredPillPoolTask?.cancel()
        deferredPillPoolTask = nil
    }

    /// Mounts the 9-slot glass pill pool after a short pause so fast
    /// `⌘Space` → query → Return bursts never stall on off-screen pill layout,
    /// while `↓` browse-all and the 450 ms auto-reveal stay warm.
    private func scheduleDeferredPillPoolMount(generation: UInt64) {
        cancelDeferredPillPoolMount()
        guard isVisible, PaletteTheme.isGlass, !state.liquidSurface.chrome.isPillPoolMounted else { return }
        deferredPillPoolTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(160))
            guard let self, !Task.isCancelled, self.showGeneration == generation else { return }
            self.deferredPillPoolTask = nil
            guard self.isVisible, PaletteTheme.isGlass, !self.state.liquidSurface.chrome.isPillPoolMounted else { return }
            var transaction = Transaction(animation: nil)
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                self.state.liquidSurface.setPillPoolMounted(true)
            }
            self.panel.contentView?.layoutSubtreeIfNeeded()
        }
    }

    /// After the palette has stayed hidden for a short grace period, tears down
    /// the SwiftUI hosting view so `AttributeGraph`, `GlassEffectContainer`,
    /// `QuartzCore` layers, and GPU backing surfaces return to macOS.
    private func scheduleIdleTeardown(after delay: TimeInterval) {
        cancelIdleTeardown()
        idleTeardownTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard let self, !Task.isCancelled else { return }
            self.idleTeardownTask = nil
            self.performIdleTeardownNow()
        }
    }

    private func performIdleTeardownNow() {
        guard !panel.isVisible, !isPrewarming, !isInShowTransition else { return }
        guard isHostingViewInstalled else { return }
        isHostingViewInstalled = false
        searchFields.activeTextField = nil
        panel.contentView = NSView(frame: NSRect(origin: .zero, size: panel.frame.size))
        CATransaction.flush()
        ProcessDiagnostics.reclaimIdleMemory(after: 0.5)
    }

    func windowDidResignKey(_ notification: Notification) {
        guard !isTransitioningToSettings, !isPresentingModal, !isInShowTransition else { return }
        hide()
    }

    // MARK: - PaletteContext

    func screenHeightChanged() {
        state.syncLiquidModelsNow()
        refreshPointerHitCache()
        updatePointerRouting()
    }

    func dismiss() {
        hide()
    }

    func push(_ route: ModuleRoute) {
        guard panel.isVisible || isInShowTransition else { return }
        guard let module = registry.module(for: route.moduleID),
              let screen = module.makeScreenController(route: route, context: self)
        else {
            return
        }
        closeActionPanel(refocus: false)
        state.confirmationState = nil
        // Replace ScriptArgs with ScriptOutput so Esc from output returns cleanly to Root Search.
        if route.moduleID == "scripts",
           route.screenID == "output",
           let top = state.screenStack.last,
           top.route.moduleID == "scripts",
           top.route.screenID == "args"
        {
            _ = state.screenStack.popLast()
            top.onDismiss()
        }
        state.cancelReveal()
        PaletteMotion.animate(PaletteMotion.screen) {
            state.screenStack.append(screen)
        }
        refreshPointerHitCache()
        updatePointerRouting()
        if screen.searchPlaceholder != nil {
            refocusSearchField()
        }
    }

    func pop() {
        guard !state.screenStack.isEmpty else { return }
        var popped: (any PaletteScreenController)?
        PaletteMotion.animate(PaletteMotion.screen) {
            popped = state.screenStack.popLast()
        }
        closeActionPanel(refocus: false)
        state.confirmationState = nil
        popped?.onDismiss()
        refreshPointerHitCache()
        updatePointerRouting()
        refocusSearchField()
    }

    func showToast(_ message: String, style: ToastStyle) {
        hud.showToast(message, style: style)
    }

    func showPersistentHUD(_ message: String, token: UUID) {
        hud.showPersistent(message, token: token)
    }

    func dismissPersistentHUD(token: UUID) {
        hud.dismissPersistent(token: token)
    }

    func copyToPasteboard(_ content: PasteboardPayload, markInternal: Bool) {
        let token: String?
        if markInternal {
            let value = internalPasteboardToken?() ?? ""
            token = value.isEmpty ? nil : value
        } else {
            token = nil
        }
        onWritePasteboard?(content, token)
    }

    func recordFrecencyUse(key: String) {
        onRecordFrecencyUse?(key)
    }

    func openSettings() {
        guard !isTransitioningToSettings else { return }
        isTransitioningToSettings = true
        hide()
        onOpenSettings?()
        DispatchQueue.main.async { [weak self] in
            self?.isTransitioningToSettings = false
        }
    }

    func reloadApplications() async -> Int {
        guard let onReloadApplications else { return 0 }
        return await onReloadApplications()
    }

    func reloadScripts() async -> Int {
        guard let onReloadScripts else { return 0 }
        return await onReloadScripts()
    }

    func requestPaletteRefresh() {
        state.invalidateBrowseAllCache()
        state.refreshRootResults(registry: registry, preserveSelectionIfQueryUnchanged: true)
        // Catalog / running-badge changes. Build the browse-all list now, while
        // the palette is compact or hidden — not on the ↓ keystroke.
        if !state.prefersExpandedLayout {
            state.warmBrowseAllCache(registry: registry)
            iconCache.prewarm(appBundlePaths: state.cachedBrowseAllAppPaths())
        }
    }

    func handleOutcome(_ outcome: ActionOutcome, fromScreen: Bool = false) {
        switch outcome {
        case .none:
            break
        case .dismiss:
            hide()
        case .push(let route):
            push(route)
        case .pop:
            pop()
        case .toast(let message, let style, let shouldDismiss):
            hud.showToast(message, style: style)
            if shouldDismiss {
                hide()
            }
        case .requireConfirmation(let title, let message, let confirmLabel, let moduleID, let actionID, let itemID):
            guard panel.isVisible else { return }
            closeActionPanel(refocus: false)
            state.cancelReveal()
            let handledByScreen = fromScreen && (state.activeScreen?.handlesConfirmationAction(actionID) == true)
            let pending = PendingConfirmation(
                title: title,
                message: message,
                confirmLabel: confirmLabel,
                moduleID: moduleID,
                actionID: actionID,
                itemID: itemID,
                screenActionID: handledByScreen ? actionID : nil
            )
            PaletteMotion.animate(PaletteMotion.overlay) {
                state.confirmationState = pending
            }
        }
    }

    // MARK: - Layout

    private func installContentViewIfNeeded() {
        guard !isHostingViewInstalled else { return }
        installContentView()
    }

    private func installContentView() {
        let root = PaletteRootContainerView(
            state: state,
            searchFields: searchFields,
            iconCache: iconCache,
            thumbnailPNG: { @MainActor _ in nil },
            callbacks: PaletteViewCallbacks(
                onQueryChange: { [weak self] in self?.queryDidChange() },
                onActivate: { [weak self] in self?.activateSelection() },
                onBack: { [weak self] in self?.pop() },
                onConfirm: { [weak self] in self?.confirmPending() },
                onCancelConfirmation: { [weak self] in
                    self?.dismissConfirmation()
                    self?.refocusSearchField()
                },
                onRunActionAt: { [weak self] index in self?.runAction(at: index) },
                onRefocus: { [weak self] in self?.refocusSearchField() },
                onSurfaceChanged: { [weak self] in
                    self?.refreshPointerHitCache()
                    self?.updatePointerRouting()
                }
            )
        )
        // The host fills the fixed canvas. Theme switches (Liquid Glass ⇄
        // Minimal) are a SwiftUI branch on the observed preference, so they
        // never touch the window or rebuild AppKit views.
        let host = NonSizingHostingView(rootView: root)
        host.frame = NSRect(origin: .zero, size: panel.frame.size)
        host.autoresizingMask = [.width, .height]
        panel.contentView = host
        isHostingViewInstalled = true
    }

    /// Positions the canvas once per show. Every later size change is SwiftUI.
    private func placeOnTargetScreen() {
        guard let screen = PalettePanel.targetScreenForCurrentCursor()
            ?? NSScreen.main
            ?? NSScreen.screens.first
        else {
            return
        }
        panel.placeCanvas(on: screen)
    }

    private func refocusSearchField() {
        // Field still mounted in this panel (⌘K close, row click): focusing it
        // needs no synchronous layout pass.
        if let field = searchFields.activeTextField, field.window === panel {
            if !searchFieldIsFirstResponder {
                _ = panel.makeFirstResponder(field)
            }
            return
        }
        panel.contentView?.layoutSubtreeIfNeeded()
        searchFields.focusActiveField(in: panel)
        DispatchQueue.main.async { [weak self] in
            guard let self, self.panel.isKeyWindow else { return }
            self.searchFields.focusActiveField(in: self.panel)
        }
    }

    private var searchFieldIsFirstResponder: Bool {
        guard let field = searchFields.activeTextField else { return false }
        if panel.firstResponder === field { return true }
        return field.currentEditor() === panel.firstResponder
    }

    private func queryDidChange() {
        guard !isApplyingSearchText, state.activeScreen == nil, !isHiding else { return }
        state.performBatch {
            state.refreshRootResults(registry: registry)
            state.noteRootQueryEdited(animateCollapse: false)
        }
    }

    // The glass and its shadow can occupy the WindowServer's input region
    // beyond the actual controls. Route those points to the window beneath.
    private func startMonitoringPointer() {
        guard localPointerMonitor == nil else { return }
        panel.acceptsMouseMovedEvents = true
        let events: NSEvent.EventTypeMask = [
            .mouseMoved,
            .leftMouseDown, .rightMouseDown, .otherMouseDown,
            .leftMouseDragged, .rightMouseDragged, .otherMouseDragged,
            .scrollWheel,
        ]
        localPointerMonitor = NSEvent.addLocalMonitorForEvents(matching: events) { @MainActor [weak self] event in
            guard let self, !self.isPresentingModal else { return event }
            switch event.type {
            case .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged, .scrollWheel:
                self.updatePointerRouting()
            case .leftMouseDown, .rightMouseDown, .otherMouseDown:
                if event.window !== self.panel {
                    paletteLog.debug("Pointer down in another Jump window")
                    self.hide()
                } else if !self.panelContainsPointer(at: self.panel.convertPoint(toScreen: event.locationInWindow)) {
                    paletteLog.debug("Pointer down outside the palette surfaces")
                    self.hide()
                    return nil
                }
            default:
                break
            }
            return event
        }
        globalPointerMonitor = NSEvent.addGlobalMonitorForEvents(matching: events) { @MainActor [weak self] event in
            guard let self, !self.isPresentingModal else { return }
            switch event.type {
            case .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged, .scrollWheel:
                self.updatePointerRouting()
            case .leftMouseDown, .rightMouseDown, .otherMouseDown:
                let location = NSEvent.mouseLocation
                if self.panelContainsPointer(at: location) {
                    self.panel.ignoresMouseEvents = false
                } else {
                    paletteLog.debug("Pointer down in another app")
                    self.hide()
                }
            default:
                break
            }
        }
        refreshPointerHitCache()
        updatePointerRouting()
    }

    private func stopMonitoringPointer() {
        if let localPointerMonitor {
            NSEvent.removeMonitor(localPointerMonitor)
            self.localPointerMonitor = nil
        }
        if let globalPointerMonitor {
            NSEvent.removeMonitor(globalPointerMonitor)
            self.globalPointerMonitor = nil
        }
        panel.ignoresMouseEvents = false
    }

    private func updatePointerRouting() {
        guard localPointerMonitor != nil else { return }
        let ignoresMouse = !panelContainsPointer(at: NSEvent.mouseLocation)
        if panel.ignoresMouseEvents != ignoresMouse {
            panel.ignoresMouseEvents = ignoresMouse
        }
    }

    private func refreshPointerHitCache() {
        if !PaletteTheme.isGlass {
            cachedMinimalPanelHeight = state.panelHeight
        }
    }

    private func panelContainsPointer(at location: NSPoint) -> Bool {
        let width = PaletteTheme.panelWidth
        let top = panel.frame.maxY - PaletteTheme.canvasTopInset
        let left = panel.frame.midX - width / 2
        func contains(top: CGFloat, height: CGFloat, radius: CGFloat) -> Bool {
            let bounds = NSRect(x: left, y: top - height, width: width, height: height)
            return bounds.contains(location)
                && NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).contains(location)
        }
        let dx = location.x - panel.frame.midX
        let dy = top - location.y
        if PaletteTheme.isGlass {
            // Always the layout from the latest model sync: a separately
            // cached copy lagged one keystroke behind the drawn capsule.
            return state.cachedLiquidLayout.contains(dx: dx, dy: dy)
        }
        return contains(top: top, height: cachedMinimalPanelHeight, radius: PaletteTheme.minimalRadius)
    }

    // MARK: - Keys

    private func installKeyMonitor() {
        // Local monitors run on the main thread. Annotating the handler keeps
        // NSEvent off a Sendable hop under Swift 6.
        keyMonitorToken = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { @MainActor [weak self] event in
            guard let self else { return event }
            return self.handleKeyDown(event)
        }
    }

    private func handleKeyDown(_ event: NSEvent) -> NSEvent? {
        guard event.window === panel, panel.isKeyWindow else { return event }
        if shouldBufferPreFocusKeyDown() {
            if pendingPreFocusKeyEvents.count < 64 {
                pendingPreFocusKeyEvents.append(event)
            }
            return nil
        }
        if event.isARepeat && (isConfirm(event) || isCancel(event) || isCommand(event, "k") || isCommand(event, ",")) {
            return nil
        }
        if state.confirmationState != nil {
            return handleConfirmationKey(event)
        }
        if state.isActionPanelOpen {
            return handleActionPanelKey(event)
        }
        if shouldPassMarkedTextKeyToIME(event) {
            return event
        }
        if isCommand(event, "k") {
            openActionPanel()
            return nil
        }
        if isCommand(event, ",") {
            openSettings()
            return nil
        }
        if state.activeScreen != nil {
            return handleScreenKey(event)
        }
        return handleRootKey(event)
    }

    private func shouldBufferPreFocusKeyDown() -> Bool {
        guard !isFlushingPreFocusKeys else { return false }
        guard isInShowTransition,
              state.activeScreen == nil,
              state.confirmationState == nil,
              !state.isActionPanelOpen
        else {
            return false
        }
        // Buffer keyDown events that arrive while the panel is already key
        // during a cold show before the search field editor is ready.
        return !isHostingViewInstalled || !searchFieldIsFirstResponder
    }

    private func flushPendingPreFocusKeys(allowUnfocusedFallback: Bool = false) {
        guard !isFlushingPreFocusKeys, !pendingPreFocusKeyEvents.isEmpty else { return }
        guard isVisible, panel.isKeyWindow else { return }
        guard searchFieldIsFirstResponder || allowUnfocusedFallback else { return }
        isFlushingPreFocusKeys = true
        let queued = pendingPreFocusKeyEvents
        pendingPreFocusKeyEvents.removeAll(keepingCapacity: false)
        defer { isFlushingPreFocusKeys = false }
        for event in queued {
            guard isVisible else { break }
            if let passthrough = handleKeyDown(event) {
                panel.sendEvent(passthrough)
            }
        }
    }

    private func handleConfirmationKey(_ event: NSEvent) -> NSEvent? {
        if isConfirm(event) {
            confirmPending()
            return nil
        }
        if isCancel(event) {
            dismissConfirmation()
            refocusSearchField()
            return nil
        }
        return nil
    }

    private func dismissConfirmation() {
        guard state.confirmationState != nil else { return }
        PaletteMotion.animate(PaletteMotion.overlay) {
            state.confirmationState = nil
        }
    }

    private func handleActionPanelKey(_ event: NSEvent) -> NSEvent? {
        if isCancel(event) || isCommand(event, "k") {
            closeActionPanel(refocus: true)
            return nil
        }
        // Liquid Glass root lays the actions out as a row of chips, so ←/→
        // move too.
        let isGlassRoot = PaletteTheme.isGlass && state.activeScreen == nil
        let chips = isGlassRoot
        if isUp(event) || (chips && isPlainArrow(event, keyCode: 123)) {
            if isGlassRoot {
                state.moveActionSelection(by: -1)
            } else {
                PaletteMotion.animateSelection { state.moveActionSelection(by: -1) }
            }
            return nil
        }
        if isDown(event) || (chips && isPlainArrow(event, keyCode: 124)) {
            if isGlassRoot {
                state.moveActionSelection(by: 1)
            } else {
                PaletteMotion.animateSelection { state.moveActionSelection(by: 1) }
            }
            return nil
        }
        if isConfirm(event) {
            runSelectedAction()
            return nil
        }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags.contains(.command) {
            return nil
        }
        if let updated = nextActionFilter(for: event) {
            state.setActionFilter(updated)
            refreshPointerHitCache()
            updatePointerRouting()
        }
        return nil
    }

    private func handleScreenKey(_ event: NSEvent) -> NSEvent? {
        guard let screen = state.activeScreen else { return event }
        if (panel.firstResponder as? NSTextView)?.hasMarkedText() == true { return event }
        if screen.handleKeyEquivalent(event, context: self) {
            return nil
        }
        if isUp(event) {
            guard !screen.rows.isEmpty else { return event }
            PaletteMotion.animateSelection { state.adjustActiveScreenSelection(by: -1) }
            return nil
        }
        if isDown(event) {
            guard !screen.rows.isEmpty else { return event }
            PaletteMotion.animateSelection { state.adjustActiveScreenSelection(by: 1) }
            return nil
        }
        if isConfirm(event) {
            guard !screen.rows.isEmpty || screen.searchPlaceholder == nil else { return event }
            activateSelection()
            return nil
        }
        if isCancel(event) {
            pop()
            return nil
        }
        return routeUnfocusedTyping(event)
    }

    private func handleRootKey(_ event: NSEvent) -> NSEvent? {
        if isPlainTab(event) {
            // Never let Tab reach the field editor: it would walk the key-view
            // loop and drop focus from the only field (e.g. math selected).
            _ = runTabAction()
            return nil
        }
        if isUp(event) {
            // Compact bar still has the previous result models until the collapse
            // spring finishes. Don't move that hidden selection.
            guard state.prefersExpandedLayout else { return nil }
            // Liquid Glass: pills still hidden mid-typing; ↑ has nothing to move to.
            if PaletteTheme.isGlass && !state.showsResultPills { return nil }
            if PaletteTheme.isGlass {
                state.moveRootSelection(by: -1)
            } else {
                PaletteMotion.animateSelection { state.moveRootSelection(by: -1) }
            }
            refreshPointerHitCache()
            updatePointerRouting()
            return nil
        }
        if isDown(event) {
            // Liquid Glass: the first ↓ while typing only reveals the pills.
            if PaletteTheme.isGlass && state.hasQuery && state.revealResultsNow(animated: false) {
                refreshPointerHitCache()
                updatePointerRouting()
                return nil
            }
            if state.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !state.isBrowseAllExpanded {
                // Liquid Glass animates each visual property via explicit `.animation(..., value:)`
                // modifiers; avoid an implicit `withAnimation(surface)` transaction that would
                // attach spring animators to ScrollView contentHeight, Text, and Image nodes.
                let expand = {
                    self.state.performBatch {
                        self.state.isBrowseAllExpanded = true
                        self.state.refreshRootResults(registry: self.registry)
                    }
                }
                if PaletteTheme.isGlass {
                    expand()
                } else {
                    PaletteMotion.animate(PaletteMotion.surface, expand)
                }
                refreshPointerHitCache()
                updatePointerRouting()
                return nil
            }
            if PaletteTheme.isGlass {
                state.moveRootSelection(by: 1)
            } else {
                PaletteMotion.animateSelection { state.moveRootSelection(by: 1) }
            }
            refreshPointerHitCache()
            updatePointerRouting()
            return nil
        }
        if isConfirm(event) {
            activateSelection()
            return nil
        }
        if isCancel(event) {
            if !state.query.isEmpty {
                let clear = {
                    self.state.performBatch {
                        self.state.isBrowseAllExpanded = false
                        self.replaceRootQuery("", animateCollapse: false)
                    }
                }
                if PaletteTheme.isGlass {
                    clear()
                } else {
                    PaletteMotion.animate(PaletteMotion.surface, clear)
                }
                refreshPointerHitCache()
                updatePointerRouting()
                return nil
            }
            if state.isBrowseAllExpanded {
                let collapse = {
                    self.state.performBatch {
                        self.state.isBrowseAllExpanded = false
                        self.state.refreshRootResults(registry: self.registry)
                    }
                }
                if PaletteTheme.isGlass {
                    collapse()
                } else {
                    PaletteMotion.animate(PaletteMotion.surface, collapse)
                }
                refreshPointerHitCache()
                updatePointerRouting()
                return nil
            }
            hide()
            return nil
        }
        return routeUnfocusedTyping(event)
    }

    /// If a click moved first responder off the search field, keep typing in the query.
    private func routeUnfocusedTyping(_ event: NSEvent) -> NSEvent? {
        let fieldIsActive: Bool
        if let screen = state.activeScreen {
            fieldIsActive = screen.searchPlaceholder != nil
        } else {
            fieldIsActive = true
        }
        guard fieldIsActive, !searchFieldIsFirstResponder, let edit = searchEdit(for: event) else {
            return event
        }
        if let screen = state.activeScreen, screen.searchPlaceholder != nil {
            switch edit {
            case .insert(let text):
                screen.searchQuery.append(text)
            case .deleteBackward:
                if !screen.searchQuery.isEmpty {
                    screen.searchQuery.removeLast()
                }
            }
            writeFieldString(screen.searchQuery)
        } else if state.activeScreen == nil {
            var text = state.query
            switch edit {
            case .insert(let extra):
                text.append(extra)
            case .deleteBackward:
                if !text.isEmpty {
                    text.removeLast()
                }
            }
            replaceRootQuery(text)
        }
        refocusSearchField()
        return nil
    }

    private func replaceRootQuery(_ text: String, animateCollapse: Bool = true) {
        isApplyingSearchText = true
        state.performBatch {
            state.query = text
            writeFieldString(text)
            isApplyingSearchText = false
            state.refreshRootResults(registry: registry)
            state.noteRootQueryEdited(animateCollapse: animateCollapse)
        }
    }

    private func writeFieldString(_ text: String) {
        guard let field = searchFields.activeTextField else { return }
        SearchField.applyProgrammaticText(text, to: field)
    }

    // MARK: - Actions

    private func openActionPanel() {
        guard state.activeScreen != nil || state.prefersExpandedLayout else { return }
        guard !state.currentActions().isEmpty else { return }
        state.cancelReveal()
        let open = {
            self.state.performBatch {
                if PaletteTheme.isGlass && self.state.activeScreen == nil && self.state.hasQuery && !self.state.isResultListRevealed {
                    self.state.isResultListRevealed = true
                }
                self.state.actionFilter = ""
                self.state.actionSelectedIndex = 0
                self.state.isActionPanelOpen = true
            }
        }
        if PaletteTheme.isGlass && state.activeScreen == nil {
            open()
        } else {
            PaletteMotion.animate(PaletteMotion.overlay, open)
        }
        refreshPointerHitCache()
        updatePointerRouting()
    }

    private func closeActionPanel(refocus: Bool) {
        let wasOpen = state.isActionPanelOpen
        if wasOpen {
            let close = {
                self.state.performBatch {
                    self.state.isActionPanelOpen = false
                    self.state.actionFilter = ""
                    self.state.actionSelectedIndex = 0
                }
            }
            if PaletteTheme.isGlass && state.activeScreen == nil {
                close()
            } else {
                PaletteMotion.animate(PaletteMotion.overlayExit, close)
            }
            refreshPointerHitCache()
            updatePointerRouting()
        } else {
            state.performBatch {
                state.actionFilter = ""
                state.actionSelectedIndex = 0
            }
        }
        if refocus {
            refocusSearchField()
        }
    }

    private func shouldPassMarkedTextKeyToIME(_ event: NSEvent) -> Bool {
        guard state.activeScreen == nil, state.confirmationState == nil, !state.isActionPanelOpen else {
            return false
        }
        guard searchFieldHasMarkedText() else { return false }
        return isConfirm(event) || isUp(event) || isDown(event) || isCancel(event) || isPlainTab(event)
    }

    private func searchFieldHasMarkedText() -> Bool {
        guard let field = searchFields.activeTextField,
              let editor = field.currentEditor() as? NSTextView
        else { return false }
        return editor.hasMarkedText()
    }

    private func activateSelection() {
        guard !isPerformingAction else { return }
        // Rows linger for the collapse spring; Return must not launch one of them
        // from the compact bar.
        guard state.activeScreen != nil || state.prefersExpandedLayout else { return }
        guard canRunPrimary else { return }
        isPerformingAction = true
        Task { @MainActor [weak self] in
            await self?.performPrimary()
            self?.isPerformingAction = false
        }
    }

    private var canRunPrimary: Bool {
        if let screen = state.activeScreen {
            return !screen.rows.isEmpty || screen.searchPlaceholder == nil
        }
        if state.selectedIndex == -1 {
            return state.inlineResult != nil
        }
        return state.rootItems.indices.contains(state.selectedIndex)
    }

    private func performPrimary() async {
        if let screen = state.activeScreen {
            let outcome = await screen.performSelectedPrimary(context: self)
            handleOutcome(outcome, fromScreen: true)
            return
        }
        if state.selectedIndex == -1, let inline = state.inlineResult {
            await runModule(moduleID: inline.moduleID, actionID: inline.primaryActionID, itemID: inline.id)
            return
        }
        guard state.rootItems.indices.contains(state.selectedIndex) else { return }
        let item = state.rootItems[state.selectedIndex]
        await runModule(moduleID: item.moduleID, actionID: item.primaryActionID, itemID: item.id)
    }

    /// Root `Tab`: runs the selected row's action whose `shortcutHint` is
    /// "Tab" (e.g. Caffeine → Set Duration…). Returns false when none exists.
    private func runTabAction() -> Bool {
        guard state.prefersExpandedLayout else { return false }
        guard state.selectedIndex >= 0,
              state.rootItems.indices.contains(state.selectedIndex)
        else { return false }
        let item = state.rootItems[state.selectedIndex]
        guard let action = item.tabAction else { return false }
        guard !isPerformingAction else { return true }
        isPerformingAction = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            await self.runModule(moduleID: item.moduleID, actionID: action.id, itemID: item.id)
            self.isPerformingAction = false
        }
        return true
    }

    private func runAction(at index: Int) {
        let actions = state.filteredActions()
        guard actions.indices.contains(index) else { return }
        state.actionSelectedIndex = index
        runSelectedAction()
    }

    private func runSelectedAction() {
        let actions = state.filteredActions()
        guard actions.indices.contains(state.actionSelectedIndex) else { return }
        let actionID = actions[state.actionSelectedIndex].id
        let screen = state.activeScreen
        let target = rootActionTarget()
        closeActionPanel(refocus: false)
        guard !isPerformingAction else { return }
        isPerformingAction = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            if let screen {
                let outcome = await screen.performAction(actionID, context: self)
                self.handleOutcome(outcome, fromScreen: true)
            } else if let target {
                await self.runModule(moduleID: target.moduleID, actionID: actionID, itemID: target.itemID)
            }
            self.isPerformingAction = false
            if self.panel.isVisible {
                self.refocusSearchField()
            }
        }
    }

    private func confirmPending() {
        guard let pending = state.confirmationState, !isPerformingAction else { return }
        PaletteMotion.animate(PaletteMotion.overlayExit) {
            state.confirmationState = nil
        }
        isPerformingAction = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            if let screenActionID = pending.screenActionID, let screen = self.state.activeScreen {
                let outcome = await screen.performAction(screenActionID, context: self)
                self.handleOutcome(outcome, fromScreen: true)
            } else {
                await self.runModule(
                    moduleID: pending.moduleID,
                    actionID: pending.actionID,
                    itemID: pending.itemID
                )
            }
            self.isPerformingAction = false
            if self.panel.isVisible {
                self.refocusSearchField()
            }
        }
    }

    private func runModule(moduleID: String, actionID: String, itemID: String) async {
        guard let module = registry.module(for: moduleID) else { return }
        let outcome = await module.perform(actionID: actionID, itemID: itemID, context: self)
        handleOutcome(outcome, fromScreen: false)
    }

    private func rootActionTarget() -> (moduleID: String, itemID: String)? {
        if state.selectedIndex == -1, let inline = state.inlineResult {
            return (inline.moduleID, inline.id)
        }
        guard state.rootItems.indices.contains(state.selectedIndex) else { return nil }
        let item = state.rootItems[state.selectedIndex]
        return (item.moduleID, item.id)
    }

    private func nextActionFilter(for event: NSEvent) -> String? {
        guard let edit = searchEdit(for: event) else { return nil }
        switch edit {
        case .insert(let text):
            return state.actionFilter + text
        case .deleteBackward:
            return String(state.actionFilter.dropLast())
        }
    }

    private func searchEdit(for event: NSEvent) -> SearchEdit? {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags.contains(.command) || flags.contains(.control) {
            return nil
        }
        if event.keyCode == 51 || event.keyCode == 117 {
            return .deleteBackward
        }
        switch event.keyCode {
        case 36, 48, 53, 76, 123, 124, 125, 126:
            return nil
        default:
            break
        }
        guard let raw = event.characters, raw.count == 1, let character = raw.first else { return nil }
        if character.isNewline { return nil }
        if character.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) {
            return nil
        }
        guard character == " " || character.isLetter || character.isNumber || character.isPunctuation || character.isSymbol else {
            return nil
        }
        return .insert(raw)
    }

    private func isUp(_ event: NSEvent) -> Bool {
        isPlainArrow(event, keyCode: 126) || isControlCharacter(event, "p")
    }

    private func isDown(_ event: NSEvent) -> Bool {
        isPlainArrow(event, keyCode: 125) || isControlCharacter(event, "n")
    }

    private func isPlainArrow(_ event: NSEvent, keyCode: UInt16) -> Bool {
        guard event.keyCode == keyCode else { return false }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        return flags.isDisjoint(with: [.command, .control, .option])
    }

    private func isControlCharacter(_ event: NSEvent, _ character: Character) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            .subtracting([.capsLock, .numericPad, .function])
        guard flags == .control else { return false }
        return matches(event, character)
    }

    private func isCommand(_ event: NSEvent, _ character: Character) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            .subtracting([.capsLock, .numericPad, .function])
        guard flags == .command else { return false }
        return matches(event, character)
    }

    private func matches(_ event: NSEvent, _ character: Character) -> Bool {
        guard let raw = event.charactersIgnoringModifiers, raw.count == 1, let found = raw.first else {
            return false
        }
        if found == character { return true }
        return String(found).lowercased() == String(character).lowercased()
    }

    private func isPlainTab(_ event: NSEvent) -> Bool {
        guard event.keyCode == 48 else { return false }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        return flags.isDisjoint(with: [.command, .control, .option, .shift])
    }

    private func isConfirm(_ event: NSEvent) -> Bool {
        guard event.keyCode == 36 || event.keyCode == 76 else { return false }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        return flags.isDisjoint(with: [.command, .control, .option, .shift])
    }

    private func isCancel(_ event: NSEvent) -> Bool {
        guard event.keyCode == 53 else { return false }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        return flags.isDisjoint(with: [.command, .control, .option])
    }
}

@MainActor
enum PaletteMotion {
    /// Search capsule ⇄ results bubble morph and every bubble resize.
    static let surface = Animation.spring(response: 0.28, dampingFraction: 0.82)
    /// Sub-screen push/pop.
    static let screen = Animation.spring(response: 0.32, dampingFraction: 0.86)
    /// Gliding selection capsule (root list, ⌘K, Clipboard).
    static let selection = Animation.spring(response: 0.22, dampingFraction: 0.84)
    /// ⌘K / confirmation bloom in.
    static let overlay = Animation.spring(response: 0.26, dampingFraction: 0.82)
    /// Overlay dismissal: quicker and without overshoot.
    static let overlayExit = Animation.spring(response: 0.18, dampingFraction: 1)

    static var reduceMotion: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    /// Runs `body` animated, or instantly under Reduce Motion.
    static func animate(_ animation: Animation, _ body: () -> Void) {
        if reduceMotion {
            var transaction = Transaction(animation: nil)
            transaction.disablesAnimations = true
            withTransaction(transaction, body)
        } else {
            withAnimation(animation, body)
        }
    }

    static func animateSelection(_ body: () -> Void) {
        animate(selection, body)
    }
}

extension PaletteItem {
    /// Action bound to `Tab` on the root list (`shortcutHint == "Tab"`).
    var tabAction: PaletteActionDescriptor? {
        actions.first { $0.shortcutHint == "Tab" }
    }

    /// Short Return verb for the footer: "Turn On" / "Turn Off" for Caffeine,
    /// "Run" for scripts, "Open" for apps and Clipboard, "Reload"/"Quit" for
    /// commands. Derived from the primary action's title; unknown → "Open".
    var primaryVerb: String {
        guard let title = actions.first(where: { $0.id == primaryActionID })?.title else { return "Open" }
        return Self.shortVerb(fromActionTitle: title)
    }

    static func shortVerb(fromActionTitle title: String) -> String {
        let verbs = [
            "Turn On", "Turn Off", "Open", "Run", "Copy", "Paste", "Reload", "Quit",
            "Restart", "Start", "Stop", "Show", "Reveal", "Toggle", "Switch", "Edit"
        ]
        for verb in verbs where title == verb || title.hasPrefix(verb + " ") {
            return verb
        }
        return "Open"
    }
}

private enum SearchEdit {
    case insert(String)
    case deleteBackward
}

// MARK: - Live smoke test (--qa-live-palette)

/// Largest interval between main-run-loop timer ticks.
@MainActor
private final class GapProbe {
    private var last = ContinuousClock.now
    private(set) var worst = Duration.zero

    func tick() {
        let now = ContinuousClock.now
        worst = max(worst, now - last)
        last = now
    }
}

extension PaletteWindowController {
    /// `Jump --qa-live-palette`: opens the real palette, types, browses with
    /// ↓, opens ⌘K and backs out, then tests cold post-teardown fast typing,
    /// while counting every window move/resize.
    /// The stationary canvas must report zero after the initial `show()`.
    func runLiveSmokeTest() async -> (output: String, passed: Bool) {
        var lines: [String] = []
        let center = NotificationCenter.default
        var resizes = 0
        var moves = 0
        let showStart = ContinuousClock.now
        show()
        let showDuration = ContinuousClock.now - showStart
        let showFocused = searchFieldIsFirstResponder
        try? await Task.sleep(for: .milliseconds(600))
        let initial = panel.frame
        let resizeToken = center.addObserver(forName: NSWindow.didResizeNotification, object: panel, queue: nil) { _ in
            MainActor.assumeIsolated { resizes += 1 }
        }
        let moveToken = center.addObserver(forName: NSWindow.didMoveNotification, object: panel, queue: nil) { _ in
            MainActor.assumeIsolated { moves += 1 }
        }
        defer {
            center.removeObserver(resizeToken)
            center.removeObserver(moveToken)
        }

        func milliseconds(_ duration: Duration) -> Double {
            Double(duration.components.seconds) * 1000 + Double(duration.components.attoseconds) / 1e15
        }

        func step(_ label: String, settleMs: Int = 450, _ body: () -> Void = {}) async {
            let start = ContinuousClock.now
            body()
            let model = ContinuousClock.now
            panel.contentView?.layoutSubtreeIfNeeded()
            panel.displayIfNeeded()
            let end = ContinuousClock.now
            // Hitch probe: a 2 ms main-run-loop timer; the largest gap between
            // ticks while the spring runs is the worst main-thread stall.
            let gaps = GapProbe()
            let probe = Timer(timeInterval: 0.002, repeats: true) { _ in
                MainActor.assumeIsolated { gaps.tick() }
            }
            RunLoop.main.add(probe, forMode: .common)
            try? await Task.sleep(for: .milliseconds(settleMs))
            probe.invalidate()
            let worst = gaps.worst
            let same = panel.frame == initial
            lines.append(String(
                format: "%-24@ pills=%@ capsule=%3.0f model %6.2f ms  layout+draw %6.2f ms  worst-gap-during-anim %5.1f ms  frame-unchanged=%@  expanded=%@  rows=%d",
                label as NSString, state.showsResultPills ? "yes" : "no" as NSString, state.cachedLiquidLayout.capsuleWidth,
                milliseconds(model - start), milliseconds(end - model), milliseconds(worst),
                same ? "yes" : "NO" as NSString,
                state.prefersExpandedLayout ? "yes" : "no" as NSString, state.rootItems.count
            ))
        }

        func type(_ text: String) {
            state.performBatch {
                state.query = text
                writeFieldString(text)
                queryDidChange()
            }
        }

        func makeKeyDown(_ code: UInt16, _ chars: String, flags: NSEvent.ModifierFlags = []) -> NSEvent? {
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: panel.windowNumber, context: nil, characters: chars,
                charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code
            )
        }

        func key(_ code: UInt16, _ chars: String, flags: NSEvent.ModifierFlags = []) {
            guard let event = makeKeyDown(code, chars, flags: flags) else { return }
            _ = handleKeyDown(event)
        }

        lines.append(String(
            format: "key=%@ focused=%@ show=%.2f ms canvas=%@",
            panel.isKeyWindow ? "true" : "false" as NSString,
            showFocused ? "true" : "false" as NSString,
            milliseconds(showDuration),
            NSStringFromRect(initial) as NSString
        ))
        var browseScrollOK = true
        if PaletteTheme.isGlass {
            await step("↓ browse all on open") { key(125, String(UnicodeScalar(NSDownArrowFunctionKey)!)) }
            browseScrollOK = await checkLiquidBrowseScroll()
            lines.append("browse-all scroll ok=\(browseScrollOK)")
            await step("esc (collapse browse)") { key(53, "\u{1b}") }
        }
        await step("type 's' (first char)", settleMs: 200) { type("s") }
        await step("type 'sa'", settleMs: 200) { type("sa") }
        await step("type 'saf'", settleMs: 200) { type("saf") }
        await step("pause auto-reveal", settleMs: 650)
        await step("↓ reveal pills") { key(125, String(UnicodeScalar(NSDownArrowFunctionKey)!)) }
        await step("type 'sa' (revealed)") { type("sa") }
        await step("↓ move selection") { key(125, String(UnicodeScalar(NSDownArrowFunctionKey)!)) }
        await step("⌘K chips") { key(40, "k", flags: .command) }
        await step("→ next chip") { key(124, String(UnicodeScalar(NSRightArrowFunctionKey)!)) }
        await step("esc (close ⌘K)") { key(53, "\u{1b}") }
        await step("esc (clear)") { key(53, "\u{1b}") }
        await step("↓ browse all") { key(125, String(UnicodeScalar(NSDownArrowFunctionKey)!)) }
        await step("↓ move selection") { key(125, String(UnicodeScalar(NSDownArrowFunctionKey)!)) }
        await step("⌘K open actions") { key(40, "k", flags: .command) }
        await step("esc (close ⌘K)") { key(53, "\u{1b}") }
        await step("esc (collapse)") { key(53, "\u{1b}") }
        await step("type 's' again (warm)") { type("s") }
        await step("esc (clear)") { key(53, "\u{1b}") }

        #if DEBUG
        var messagesOK = true
        await step("messages", settleMs: 650) { type("messages") }
        await step("tab to picker") { key(48, "\t") }
        if let picker = state.activeScreen as? ChatPicker, picker.session.store is MessageFixtures {
            lines.append("picker focused=\(searchFieldIsFirstResponder) responder=\(String(describing: Swift.type(of: panel.firstResponder as AnyObject)))")
            await step("filter group") {
                for (code, letter) in zip([UInt16(2), 34, 45, 45, 14, 15], "dinner") {
                    if let event = makeKeyDown(code, String(letter)) { NSApp.sendEvent(event) }
                }
            }
            lines.append("results=\(picker.results.count) query=\(picker.searchQuery == "dinner")")
            messagesOK = picker.results.map(\.id) == [MessageFixtures.group.id]
            await step("open quick reply") { key(36, "\r") }
            if let reply = state.activeScreen as? ReplyScreen, reply.session.store is MessageFixtures {
                let sample = String(repeating: "Dinner on Friday! ", count: 7)
                lines.append("initial expanded=\(reply.expanded) focused=\(panel.firstResponder is NSTextView)")
                messagesOK = messagesOK && !reply.expanded
                await step("wrap reply") {
                    (panel.firstResponder as? NSTextView)?.insertText(sample, replacementRange: NSRange(location: NSNotFound, length: 0))
                }
                lines.append("expanded=\(reply.expanded) draft=\(reply.draft == sample) canSend=\(reply.canSend)")
                messagesOK = messagesOK && reply.expanded && reply.draft == sample && reply.canSend
                await step("shift return") {
                    if let event = makeKeyDown(36, "\r", flags: .shift) { NSApp.sendEvent(event) }
                }
                lines.append("newline=\(reply.draft.hasSuffix("\n"))")
                messagesOK = messagesOK && reply.draft.hasSuffix("\n")
                await step("simulate send") { key(36, "\r") }
                lines.append("cleared=\(reply.draft.isEmpty) focused=\(panel.firstResponder is NSTextView)")
                messagesOK = messagesOK && reply.draft.isEmpty && state.activeScreen === reply && panel.firstResponder is NSTextView
                await step("back to chats") { key(53, "\u{1b}") }
                lines.append("returned=\(state.activeScreen === picker) preserved=\(picker.searchQuery == "dinner")")
                messagesOK = messagesOK && state.activeScreen === picker && picker.searchQuery == "dinner"
            } else { messagesOK = false }
        } else { messagesOK = false }
        lines.append("messages quick reply ok=\(messagesOK)")
        #else
        let messagesOK = true
        #endif

        // Cold post-teardown fast-type check #1:
        // Force idle teardown, call show(), and post synthetic keyDowns for `saf`
        // via NSApp.postEvent in the SAME runloop turn (before show()'s async
        // post-show block runs). Note: local postEvent validates in-process focus,
        // non-clobbering async post-show, and event routing; it cannot fully model
        // WindowServer cross-process routing before panel.makeKey().
        hide()
        performIdleTeardownNow()
        let toreDown1 = !isHostingViewInstalled && searchFields.activeTextField == nil
        let coldStart1 = ContinuousClock.now
        show()
        let coldShowMs1 = milliseconds(ContinuousClock.now - coldStart1)
        let safKeys: [(UInt16, String)] = [(1, "s"), (0, "a"), (3, "f")]
        for (code, ch) in safKeys {
            if let event = makeKeyDown(code, ch) {
                NSApp.postEvent(event, atStart: false)
            }
        }
        try? await Task.sleep(for: .milliseconds(200))
        let coldPostQuery = state.query
        let coldPostField = searchFields.activeTextField?.stringValue ?? ""
        let coldPostOK = toreDown1 && coldPostQuery == "saf" && coldPostField == "saf" && searchFieldIsFirstResponder
        lines.append(String(
            format: "cold-postEvent           tornDown=%@ show=%.2f ms query='%@' field='%@' focused=%@ ok=%@",
            toreDown1 ? "yes" : "NO" as NSString,
            coldShowMs1,
            coldPostQuery as NSString,
            coldPostField as NSString,
            searchFieldIsFirstResponder ? "yes" : "NO" as NSString,
            coldPostOK ? "yes" : "NO" as NSString
        ))

        // Cold post-teardown fast-type check #2 (pre-focus buffer + replay):
        // Force idle teardown, make panel key before content view installation,
        // dispatch `saf` via NSApp.sendEvent while !isHostingViewInstalled so the
        // pre-focus buffer captures them, then finish show() and assert replay.
        hide()
        performIdleTeardownNow()
        let toreDown2 = !isHostingViewInstalled && searchFields.activeTextField == nil
        isInShowTransition = true
        placeOnTargetScreen()
        panel.orderFrontRegardless()
        panel.makeKey()
        for (code, ch) in safKeys {
            if let event = makeKeyDown(code, ch) {
                NSApp.sendEvent(event)
            }
        }
        let bufferedCount = pendingPreFocusKeyEvents.count
        show()
        try? await Task.sleep(for: .milliseconds(200))
        let coldBufQuery = state.query
        let coldBufField = searchFields.activeTextField?.stringValue ?? ""
        let coldBufferOK = toreDown2 && bufferedCount == 3 && pendingPreFocusKeyEvents.isEmpty
            && coldBufQuery == "saf" && coldBufField == "saf" && searchFieldIsFirstResponder
        lines.append(String(
            format: "cold-prefocus-buffer     tornDown=%@ buffered=%d query='%@' field='%@' focused=%@ ok=%@",
            toreDown2 ? "yes" : "NO" as NSString,
            bufferedCount,
            coldBufQuery as NSString,
            coldBufField as NSString,
            searchFieldIsFirstResponder ? "yes" : "NO" as NSString,
            coldBufferOK ? "yes" : "NO" as NSString
        ))

        lines.append("window resizes=\(resizes) moves=\(moves) after show()")
        hide()
        let passed = resizes == 0 && moves == 0 && browseScrollOK && coldPostOK && coldBufferOK && messagesOK
        return (lines.joined(separator: "\n"), passed)
    }

    private func checkLiquidBrowseScroll() async -> Bool {
        func scrollView(in view: NSView) -> NSScrollView? {
            (view as? NSScrollView) ?? view.subviews.lazy.compactMap { scrollView(in: $0) }.first
        }

        guard let host = panel.contentView, let scroll = scrollView(in: host) else { return false }
        let metrics = LiquidMetrics.self
        let maxOffset = state.cachedLiquidLayout.listContentHeight - metrics.maxListHeight
        guard maxOffset >= metrics.listViewportHeight else { return false }
        let selection = state.selectedIndex
        let surface = state.liquidSurface
        guard let selectedSlot = surface.slots.first(where: {
            $0.placement.isActive && $0.itemIndex == selection && $0.glass.isLifted
        }) else { return false }
        let initialReuse = selectedSlot.placement.scrollReuseEpoch

        func scrollTo(_ y: CGFloat) async {
            let clip = scroll.contentView
            clip.scroll(to: CGPoint(x: clip.bounds.minX, y: y))
            scroll.reflectScrolledClipView(clip)
            try? await Task.sleep(for: .milliseconds(32))
        }

        func shows(_ index: Int) -> Bool {
            surface.slots.contains { $0.placement.isActive && $0.itemIndex == index }
        }

        await scrollTo(maxOffset / 2)
        let middle = Int((maxOffset / 2 + metrics.listViewportHeight / 2) / metrics.pillStride)
        let middleOK = shows(middle) && surface.edgeFade.active
            && selectedSlot.placement.scrollReuseEpoch != initialReuse
            && !selectedSlot.glass.isLifted
        await scrollTo(maxOffset)
        let bottomOK = shows(state.rootItems.count - 1) && !surface.edgeFade.active
        await scrollTo(0)
        return middleOK && bottomOK && shows(selection) && selectedSlot.glass.isLifted
            && state.selectedIndex == selection
    }

    /// `Jump --qa-memory [--qa-memory-settings] [--qa-memory-hold]`:
    /// Runs a realistic heavy user session (launch, prewarm, typing, math, ⌘K,
    /// browse-all + ↓×30 scroll, Clipboard History sub-screen, Caffeine sub-screen,
    /// light/dark switch, optional Settings open/close, hide + 10s settle) and prints
    /// live + peak physical footprint after each phase.
    func runMemoryProfile(includeSettings: Bool, holdForInspection: Bool) async {
        func logPhase(_ label: String) {
            let cur = ProcessDiagnostics.currentPhysicalFootprintMB()
            let peak = ProcessDiagnostics.peakPhysicalFootprintMB()
            let line = String(format: "%-34@ footprint=%6.2f MB  peak=%6.2f MB", label as NSString, cur, peak)
            print(line)
            fflush(stdout)
        }

        func type(_ text: String) {
            state.performBatch {
                state.query = text
                writeFieldString(text)
                queryDidChange()
            }
            panel.contentView?.layoutSubtreeIfNeeded()
            panel.displayIfNeeded()
        }

        func key(_ code: UInt16, _ chars: String, flags: NSEvent.ModifierFlags = []) {
            guard let event = NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: panel.windowNumber, context: nil, characters: chars,
                charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code
            ) else { return }
            _ = handleKeyDown(event)
            panel.contentView?.layoutSubtreeIfNeeded()
            panel.displayIfNeeded()
        }

        let mse = ProcessInfo.processInfo.environment["MallocSpaceEfficient"] ?? "unset"
        print("pid=\(ProcessInfo.processInfo.processIdentifier) MallocSpaceEfficient=\(mse)")
        fflush(stdout)

        logPhase("00 launch (t=0s)")
        try? await Task.sleep(for: .milliseconds(500))
        logPhase("01 t=0.5s (during startup)")
        try? await Task.sleep(for: .milliseconds(2500))
        logPhase("02 t=3.0s (post scan+icon prewarm)")
        try? await Task.sleep(for: .milliseconds(3500))
        logPhase("03 t=6.5s (post prewarmRendering)")

        show()
        try? await Task.sleep(for: .milliseconds(400))
        logPhase("04 show()")

        type("s")
        try? await Task.sleep(for: .milliseconds(150))
        type("sa")
        try? await Task.sleep(for: .milliseconds(150))
        type("saf")
        try? await Task.sleep(for: .milliseconds(650))
        logPhase("05 type 'saf' + auto-reveal")

        type("24 * 18")
        key(125, String(UnicodeScalar(NSDownArrowFunctionKey)!))
        try? await Task.sleep(for: .milliseconds(300))
        logPhase("06 math '24 * 18'")

        key(40, "k", flags: .command)
        try? await Task.sleep(for: .milliseconds(250))
        key(124, String(UnicodeScalar(NSRightArrowFunctionKey)!))
        try? await Task.sleep(for: .milliseconds(200))
        key(53, "\u{1b}")
        key(53, "\u{1b}")
        try? await Task.sleep(for: .milliseconds(250))
        logPhase("07 ⌘K + clear")

        key(125, String(UnicodeScalar(NSDownArrowFunctionKey)!))
        try? await Task.sleep(for: .milliseconds(450))
        logPhase("08 ↓ browse-all (rows=\(state.rootItems.count))")

        for _ in 0..<30 {
            key(125, String(UnicodeScalar(NSDownArrowFunctionKey)!))
            try? await Task.sleep(for: .milliseconds(35))
        }
        try? await Task.sleep(for: .milliseconds(400))
        logPhase("09 browse-all ↓×30")

        key(40, "k", flags: .command)
        try? await Task.sleep(for: .milliseconds(250))
        key(53, "\u{1b}")
        try? await Task.sleep(for: .milliseconds(200))
        logPhase("10 browse-all ⌘K + esc")

        push(ModuleRoute(moduleID: "clipboard", screenID: "history"))
        panel.contentView?.layoutSubtreeIfNeeded()
        panel.displayIfNeeded()
        try? await Task.sleep(for: .milliseconds(600))
        logPhase("11a Clipboard History push")
        for _ in 0..<5 {
            key(125, String(UnicodeScalar(NSDownArrowFunctionKey)!))
            try? await Task.sleep(for: .milliseconds(60))
        }
        try? await Task.sleep(for: .milliseconds(300))
        logPhase("11b Clipboard History ↓×5")
        pop()
        panel.contentView?.layoutSubtreeIfNeeded()
        panel.displayIfNeeded()
        try? await Task.sleep(for: .milliseconds(350))
        logPhase("11c Clipboard History pop")

        push(ModuleRoute(moduleID: "caffeine", screenID: "duration"))
        panel.contentView?.layoutSubtreeIfNeeded()
        panel.displayIfNeeded()
        try? await Task.sleep(for: .milliseconds(350))
        logPhase("12a Caffeine sub-screen push")
        pop()
        panel.contentView?.layoutSubtreeIfNeeded()
        panel.displayIfNeeded()
        try? await Task.sleep(for: .milliseconds(350))
        logPhase("12b Caffeine sub-screen pop")

        // Light / dark switch while pills are visible.
        panel.appearance = NSAppearance(named: .aqua)
        panel.contentView?.layoutSubtreeIfNeeded()
        panel.displayIfNeeded()
        try? await Task.sleep(for: .milliseconds(400))
        logPhase("13 light appearance")

        panel.appearance = NSAppearance(named: .darkAqua)
        panel.contentView?.layoutSubtreeIfNeeded()
        panel.displayIfNeeded()
        try? await Task.sleep(for: .milliseconds(400))
        logPhase("14 dark appearance")

        panel.appearance = nil
        panel.contentView?.layoutSubtreeIfNeeded()
        panel.displayIfNeeded()
        try? await Task.sleep(for: .milliseconds(200))

        hide()
        logPhase("15 hide() immediate")
        try? await Task.sleep(for: .seconds(2))
        logPhase("16 hide + 2s")
        try? await Task.sleep(for: .seconds(8))
        logPhase("17 hide + 10s settle")

        if includeSettings {
            openSettings()
            try? await Task.sleep(for: .seconds(2))
            logPhase("18 Settings open (+2s)")
            AppCore.shared.settingsController?.terminateIfRunning()
            try? await Task.sleep(for: .seconds(2))
            logPhase("19 Settings closed (+2s)")
            try? await Task.sleep(for: .seconds(8))
            logPhase("20 Settings closed (+10s settle)")
        }

        if holdForInspection {
            print("HOLDING pid=\(ProcessInfo.processInfo.processIdentifier) for 20s...")
            fflush(stdout)
            try? await Task.sleep(for: .seconds(20))
        }
    }
}

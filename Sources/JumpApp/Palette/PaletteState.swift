import Foundation
import JumpCore
import Observation

/// Keyboard confirmation shown above the palette until Return or Esc.
struct PendingConfirmation: Equatable {
    var title: String
    var message: String
    var confirmLabel: String
    var moduleID: String
    var actionID: String
    var itemID: String
    /// Set when the confirmation must be re-dispatched to the active screen
    /// (`Clipboard` clear-all). `nil` re-dispatches through `JumpModule.perform`.
    var screenActionID: String?
}

/// Root search, navigation stack, action panel, and confirmation for one palette.
@MainActor
@Observable
final class PaletteState {
    // Backing stores with equality guards prevent no-op writes from firing
    // `@Observable` invalidations or flushing conflicting SwiftUI transactions.
    @ObservationIgnored private var _query: String = ""
    /// Unobserved read for `SearchField.UnobservedRoot` so `makeNSView`/`updateNSView`
    /// do not subscribe SwiftUI's `PlatformViewChild` to every keystroke.
    var currentQueryUnobserved: String { _query }
    var query: String {
        get {
            access(keyPath: \.query)
            return _query
        }
        set {
            guard _query != newValue else { return }
            withMutation(keyPath: \.query) { _query = newValue }
            scheduleLiquidSync(queryChanged: true)
        }
    }

    /// True while the field editor has IME marked text (hides ghost completion in Liquid Glass).
    @ObservationIgnored private var _isComposingMarkedText = false
    var isComposingMarkedText: Bool {
        get {
            access(keyPath: \.isComposingMarkedText)
            return _isComposingMarkedText
        }
        set {
            guard _isComposingMarkedText != newValue else { return }
            withMutation(keyPath: \.isComposingMarkedText) { _isComposingMarkedText = newValue }
            scheduleLiquidSync()
        }
    }

    /// False when the caret is not at the end of the query (ghost hidden).
    @ObservationIgnored private var _isCaretAtEnd = true
    var isCaretAtEnd: Bool {
        get {
            access(keyPath: \.isCaretAtEnd)
            return _isCaretAtEnd
        }
        set {
            guard _isCaretAtEnd != newValue else { return }
            withMutation(keyPath: \.isCaretAtEnd) { _isCaretAtEnd = newValue }
            scheduleLiquidSync()
        }
    }

    @ObservationIgnored private var _rootItems: [PaletteItem] = []
    var rootItems: [PaletteItem] {
        get {
            access(keyPath: \.rootItems)
            return _rootItems
        }
        set {
            if _rootItems.isEmpty && newValue.isEmpty { return }
            withMutation(keyPath: \.rootItems) { _rootItems = newValue }
            scheduleLiquidSync()
        }
    }

    @ObservationIgnored private var _inlineResult: InlineResult?
    var inlineResult: InlineResult? {
        get {
            access(keyPath: \.inlineResult)
            return _inlineResult
        }
        set {
            guard _inlineResult != newValue else { return }
            withMutation(keyPath: \.inlineResult) { _inlineResult = newValue }
            scheduleLiquidSync()
        }
    }

    @ObservationIgnored private var _selectedIndex: Int = 0
    var selectedIndex: Int {
        get {
            access(keyPath: \.selectedIndex)
            return _selectedIndex
        }
        set {
            guard _selectedIndex != newValue else { return }
            withMutation(keyPath: \.selectedIndex) { _selectedIndex = newValue }
            scheduleLiquidSync(selectionChanged: true)
        }
    }

    @ObservationIgnored private var _screenStack: [any PaletteScreenController] = []
    var screenStack: [any PaletteScreenController] {
        get {
            access(keyPath: \.screenStack)
            return _screenStack
        }
        set {
            if _screenStack.isEmpty && newValue.isEmpty { return }
            withMutation(keyPath: \.screenStack) { _screenStack = newValue }
            scheduleLiquidSync()
        }
    }

    @ObservationIgnored private var _isActionPanelOpen = false
    var isActionPanelOpen: Bool {
        get {
            access(keyPath: \.isActionPanelOpen)
            return _isActionPanelOpen
        }
        set {
            guard _isActionPanelOpen != newValue else { return }
            withMutation(keyPath: \.isActionPanelOpen) { _isActionPanelOpen = newValue }
            scheduleLiquidSync()
        }
    }

    @ObservationIgnored private var _actionFilter = ""
    var actionFilter: String {
        get {
            access(keyPath: \.actionFilter)
            return _actionFilter
        }
        set {
            guard _actionFilter != newValue else { return }
            withMutation(keyPath: \.actionFilter) { _actionFilter = newValue }
            scheduleLiquidSync()
        }
    }

    @ObservationIgnored private var _actionSelectedIndex = 0
    var actionSelectedIndex: Int {
        get {
            access(keyPath: \.actionSelectedIndex)
            return _actionSelectedIndex
        }
        set {
            guard _actionSelectedIndex != newValue else { return }
            withMutation(keyPath: \.actionSelectedIndex) { _actionSelectedIndex = newValue }
        }
    }

    @ObservationIgnored private var _confirmationState: PendingConfirmation?
    var confirmationState: PendingConfirmation? {
        get {
            access(keyPath: \.confirmationState)
            return _confirmationState
        }
        set {
            guard _confirmationState != newValue else { return }
            withMutation(keyPath: \.confirmationState) { _confirmationState = newValue }
            scheduleLiquidSync()
        }
    }

    var frecency: FrecencySnapshot = .empty
    var pinnedEmptyQueryIDs: [String] = ["clipboard:open", "caffeine:toggle", "core:settings"]

    /// True when the user presses Down Arrow on the empty compact bar to browse all apps & options.
    @ObservationIgnored private var _isBrowseAllExpanded = false
    var isBrowseAllExpanded: Bool {
        get {
            access(keyPath: \.isBrowseAllExpanded)
            return _isBrowseAllExpanded
        }
        set {
            guard _isBrowseAllExpanded != newValue else { return }
            let wasExpanded = _isBrowseAllExpanded
            withMutation(keyPath: \.isBrowseAllExpanded) { _isBrowseAllExpanded = newValue }
            if newValue && !wasExpanded { pillsRevealedAt = .now }
            scheduleLiquidSync()
        }
    }

    /// Liquid Glass theme: result pills stay hidden while the user is typing
    /// and appear after a short pause, ↓, or ⌘K. Once revealed they stay up
    /// (updating live) until the query is cleared, so the list never blinks.
    @ObservationIgnored private var _isResultListRevealed = false
    var isResultListRevealed: Bool {
        get {
            access(keyPath: \.isResultListRevealed)
            return _isResultListRevealed
        }
        set {
            guard _isResultListRevealed != newValue else { return }
            let wasRevealed = _isResultListRevealed
            withMutation(keyPath: \.isResultListRevealed) { _isResultListRevealed = newValue }
            if newValue && !wasRevealed { pillsRevealedAt = .now }
            scheduleLiquidSync()
        }
    }

    /// When the pills last appeared. Rows inserted shortly after drip in with
    /// a stagger; rows that change later while typing just fade.
    @ObservationIgnored private(set) var pillsRevealedAt: ContinuousClock.Instant?
    var isRevealingPills: Bool {
        guard let pillsRevealedAt else { return false }
        return ContinuousClock.now - pillsRevealedAt < .milliseconds(400)
    }
    /// Typing pause before the result pills reveal themselves.
    static var revealDelay: Duration = .milliseconds(450)
    @ObservationIgnored private var revealTask: Task<Void, Never>?

    /// Fine-grained Liquid Glass view models and fixed pill pool. Updated once
    /// per mutation batch so only affected subviews invalidate.
    @ObservationIgnored let liquidSurface = LiquidSurfaceModel()

    /// Most recently computed Liquid Mix geometry, shared by drawing and pointer hit-testing.
    @ObservationIgnored private(set) var cachedLiquidLayout: LiquidLayout = .empty

    @ObservationIgnored private var batchDepth = 0
    @ObservationIgnored private var needsLiquidSync = false
    @ObservationIgnored private var pendingQueryChanged = false
    @ObservationIgnored private var pendingSelectionChanged = false

    /// Optional hook fired after root results change. The palette window no
    /// longer listens: SwiftUI observes `panelHeight` directly.
    @ObservationIgnored var onPresentationChanged: (@MainActor () -> Void)?

    init() {
        syncLiquidModels(queryChanged: false, selectionChanged: false, immediateReset: true)
    }

    /// Coalesces multiple state writes into a single Liquid model diff.
    func performBatch(_ body: () -> Void) {
        batchDepth += 1
        defer {
            batchDepth -= 1
            if batchDepth == 0 && needsLiquidSync {
                let queryChanged = pendingQueryChanged
                let selectionChanged = pendingSelectionChanged
                needsLiquidSync = false
                pendingQueryChanged = false
                pendingSelectionChanged = false
                syncLiquidModels(queryChanged: queryChanged, selectionChanged: selectionChanged)
            }
        }
        body()
    }

    func syncLiquidModelsNow() {
        syncLiquidModels(queryChanged: false, selectionChanged: false)
    }

    private func scheduleLiquidSync(queryChanged: Bool = false, selectionChanged: Bool = false) {
        if batchDepth > 0 {
            needsLiquidSync = true
            if queryChanged { pendingQueryChanged = true }
            if selectionChanged { pendingSelectionChanged = true }
        } else {
            syncLiquidModels(queryChanged: queryChanged, selectionChanged: selectionChanged)
        }
    }

    private func syncLiquidModels(
        queryChanged: Bool,
        selectionChanged: Bool,
        immediateReset: Bool = false
    ) {
        let layout = LiquidLayout(state: self)
        cachedLiquidLayout = layout
        liquidSurface.sync(
            from: self,
            layout: layout,
            queryChanged: queryChanged,
            selectionChanged: selectionChanged,
            immediateReset: immediateReset
        )
        // Re-route the pointer only once the batch's final layout exists, so
        // click-through never tests against a mid-batch capsule.
        if !immediateReset { onPresentationChanged?() }
    }

    var activeScreen: (any PaletteScreenController)? {
        screenStack.last
    }

    var hasQuery: Bool {
        !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Liquid Glass root: whether the result pills are on screen.
    var showsResultPills: Bool {
        guard activeScreen == nil else { return false }
        if hasQuery { return isResultListRevealed || isActionPanelOpen || confirmationState != nil }
        return isBrowseAllExpanded
    }

    /// Call after every user edit of the root query. Empty query hides the
    /// pills; a non-empty one arms the pause timer unless already revealed.
    func noteRootQueryEdited(animateCollapse: Bool = true) {
        guard hasQuery else {
            cancelReveal()
            if isResultListRevealed {
                if animateCollapse {
                    PaletteMotion.animate(PaletteMotion.surface) {
                        isResultListRevealed = false
                    }
                } else {
                    isResultListRevealed = false
                }
            }
            pillsRevealedAt = nil
            return
        }
        if isResultListRevealed {
            pillsRevealedAt = nil
            return
        }
        cancelReveal()
        revealTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.revealDelay)
            guard let self else { return }
            defer { self.revealTask = nil }
            guard !Task.isCancelled, self.hasQuery, !self.isResultListRevealed,
                  self.activeScreen == nil, self.confirmationState == nil else { return }
            if PaletteTheme.isGlass {
                self.isResultListRevealed = true
            } else {
                PaletteMotion.animate(PaletteMotion.surface) {
                    self.isResultListRevealed = true
                }
            }
            self.onPresentationChanged?()
        }
    }

    /// Reveals the pills now (↓, ⌘K). Returns false if they were already up.
    @discardableResult
    func revealResultsNow(animated: Bool = true) -> Bool {
        cancelReveal()
        guard hasQuery, !isResultListRevealed else { return false }
        if animated {
            PaletteMotion.animate(PaletteMotion.surface) {
                isResultListRevealed = true
            }
        } else {
            isResultListRevealed = true
        }
        onPresentationChanged?()
        return true
    }

    func cancelReveal() {
        revealTask?.cancel()
        revealTask = nil
    }

    /// Opens in minimal compact bar when query is empty (Spotlight / Raycast Compact style),
    /// expanding downward as soon as the user types, presses Down Arrow to browse all, or opens a sub-screen.
    var prefersExpandedLayout: Bool {
        if activeScreen != nil || inlineResult != nil || confirmationState != nil || isActionPanelOpen || isBrowseAllExpanded {
            return true
        }
        return !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Window height for the current presentation: compact bar, a root list
    /// that hugs its rows (no dead glass under one result), or a sub-screen's
    /// preferred height. Overlays (⌘K, confirmation) only ever grow it.
    var panelHeight: CGFloat {
        guard prefersExpandedLayout else { return PaletteTheme.compactHeight }
        var height = activeScreen?.preferredPanelHeight
            ?? (activeScreen == nil ? rootContentHeight : PaletteTheme.expandedHeight)
        if isActionPanelOpen {
            height = max(height, actionPanelMinimumPanelHeight)
        }
        if confirmationState != nil {
            height = max(height, PaletteTheme.confirmationMinHeight)
        }
        // The stationary canvas is sized for this ceiling.
        return min(height.rounded(), PaletteTheme.maxPanelHeight)
    }

    /// Search bar + divider + list + divider + footer, clamped to the max.
    /// O(1): row block is `count * rowStride`, matching `RootResultList`'s spacers.
    private var rootContentHeight: CGFloat {
        let chrome = PaletteTheme.searchBarHeight + 1 + 1 + PaletteTheme.footerHeight
        var list = PaletteTheme.listVerticalPadding * 2
        if inlineResult != nil {
            list += PaletteTheme.inlineResultHeight + (rootItems.isEmpty ? 0 : 4)
        }
        let rowCount = rootItems.count
        if rowCount == 0 {
            if inlineResult == nil {
                list += PaletteTheme.noResultsHeight
            }
        } else {
            list += CGFloat(rowCount) * PaletteTheme.rowStride - PaletteTheme.rowSpacing
            if inlineResult != nil {
                list += PaletteTheme.rowSpacing
            }
        }
        return min(chrome + list, PaletteTheme.maxExpandedHeight)
    }

    /// Room for the ⌘K panel between the search divider and the footer.
    /// Sized from the unfiltered list so typing a filter never shrinks the window.
    private var actionPanelMinimumPanelHeight: CGFloat {
        let count = max(currentActions().count, 1)
        let rows = CGFloat(count) * PaletteTheme.actionRowHeight + CGFloat(count - 1) + 10
        let card = PaletteTheme.actionPanelHeaderHeight + 1 + min(rows, PaletteTheme.actionPanelMaxListHeight)
        let top = PaletteTheme.searchBarHeight + 1 + 10
        let bottom = PaletteTheme.footerHeight + 10
        return top + card + bottom
    }

    @ObservationIgnored private var searchGeneration: UInt64 = 0
    @ObservationIgnored private var searchTasks: [Task<Void, Never>] = []
    @ObservationIgnored private var syncItems: [PaletteItem] = []
    @ObservationIgnored private var asyncItemsByModule: [String: [PaletteItem]] = [:]

    @ObservationIgnored private var lastMergedQuery: String?

    /// Sorted browse-all rows. Filled off the ↓ keystroke (catalog updates and
    /// the prewarm pass) so opening the list is an array assign, not a sort.
    @ObservationIgnored private var browseAllCache: [PaletteItem]?
    @ObservationIgnored private var browseAllCacheFrecency: FrecencySnapshot?
    @ObservationIgnored private var browseAllCachePinned: [String]?

    /// Releases `rootItems` after the collapse spring. Clearing them in the
    /// same turn as `prefersExpandedLayout` flips false makes SwiftUI diff
    /// every row while the glass card is morphing shut.
    @ObservationIgnored private var collapsedRootRelease: Task<Void, Never>?

    func invalidateBrowseAllCache() {
        browseAllCache = nil
        browseAllCacheFrecency = nil
        browseAllCachePinned = nil
    }

    /// Builds the browse-all list if the catalog, running badges, frecency, or
    /// pins have changed since the last build. Does not touch `rootItems`.
    func warmBrowseAllCache(registry: ModuleRegistry) {
        _ = resolvedBrowseAllItems(modules: registry.enabledModules)
    }

    /// App bundle paths in browse-all order, so icon prewarm covers the rows
    /// that actually appear at the top of ↓ rather than scan order.
    func cachedBrowseAllAppPaths() -> [String] {
        guard let browseAllCache else { return [] }
        var paths: [String] = []
        paths.reserveCapacity(browseAllCache.count)
        for item in browseAllCache {
            if case .appBundlePath(let path) = item.icon {
                paths.append(path)
            }
        }
        return paths
    }

    func refreshRootResults(registry: ModuleRegistry, preserveSelectionIfQueryUnchanged: Bool = false) {
        performBatch {
            cancelCollapsedRootRelease()
            let wasInlineSelected = _selectedIndex == -1 && _inlineResult != nil
            let previousItemID = _rootItems.indices.contains(_selectedIndex) ? _rootItems[_selectedIndex].id : nil
            let sameQuery = preserveSelectionIfQueryUnchanged && lastMergedQuery == _query

            invalidateSearch()
            let generation = searchGeneration
            let token = SearchToken(generation: generation)
            let query = _query
            lastMergedQuery = query
            let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)

            // Stay minimal (compact search bar only) on empty query unless user pressed Down Arrow to browse all.
            // Keep the current rows mounted: the glass card is leaving in this same
            // turn, and emptying `rootItems` here forces a full ForEach teardown
            // inside that spring. `scheduleCollapsedRootRelease` drops them once
            // the card is gone.
            if trimmed.isEmpty && !_isBrowseAllExpanded {
                inlineResult = nil
                syncItems.removeAll(keepingCapacity: true)
                asyncItemsByModule.removeAll(keepingCapacity: true)
                if _rootItems.isEmpty {
                    selectedIndex = 0
                } else {
                    scheduleCollapsedRootRelease()
                }
                return
            }

            if !trimmed.isEmpty {
                if _isBrowseAllExpanded {
                    isResultListRevealed = true
                    isBrowseAllExpanded = false
                }
            }

            let enabled = registry.enabledModules

            var inline: InlineResult?
            for module in enabled {
                if let found = module.inlineResult(for: query) {
                    inline = found
                    break
                }
            }
            inlineResult = inline

            if trimmed.isEmpty {
                let items = resolvedBrowseAllItems(modules: enabled)
                syncItems = items
                asyncItemsByModule.removeAll(keepingCapacity: true)
                rootItems = items
            } else {
                var collected: [PaletteItem] = []
                collected.reserveCapacity(enabled.count * 8)
                for module in enabled {
                    collected.append(contentsOf: module.rootItems(for: query))
                }
                syncItems = collected
                asyncItemsByModule.removeAll(keepingCapacity: true)
                applyMerge()
            }

            if sameQuery {
                restoreRootSelection(wasInlineSelected: wasInlineSelected, previousItemID: previousItemID)
            } else {
                selectedIndex = _inlineResult == nil ? 0 : -1
            }
            clampRootSelection()
            reconcileActionPanelAfterRootRefresh()

            for module in enabled {
                guard let stream = module.asyncRootUpdates(for: query, token: token) else { continue }
                let moduleID = module.id
                let task = Task { @MainActor [weak self] in
                    for await batch in stream {
                        guard let self else { return }
                        if Task.isCancelled || self.searchGeneration != generation {
                            return
                        }
                        self.asyncItemsByModule[moduleID] = batch
                        self.remergePreservingSelection()
                    }
                }
                searchTasks.append(task)
            }
        }
        onPresentationChanged?()
    }

    func currentActions() -> [PaletteActionDescriptor] {
        if let screen = activeScreen {
            return screen.actionsForSelectedRow()
        }
        if _selectedIndex == -1, let inlineResult = _inlineResult {
            return inlineResult.actions
        }
        guard _rootItems.indices.contains(_selectedIndex) else { return [] }
        return _rootItems[_selectedIndex].actions
    }

    func filteredActions() -> [PaletteActionDescriptor] {
        let actions = currentActions()
        let filter = _actionFilter.trimmingCharacters(in: .whitespacesAndNewlines)
        if filter.isEmpty { return actions }
        return actions.compactMap { action -> (PaletteActionDescriptor, Int)? in
            guard let score = FuzzyMatcher.score(query: filter, title: action.title) else { return nil }
            return (action, score)
        }
        .sorted { lhs, rhs in
            if lhs.1 != rhs.1 { return lhs.1 > rhs.1 }
            return false
        }
        .map(\.0)
    }

    func resetOnHide() {
        guard !isResetting else { return }
        isResetting = true
        defer { isResetting = false }

        invalidateSearch()
        cancelCollapsedRootRelease()
        cancelReveal()
        let screens = _screenStack
        performBatch {
            screenStack = []
            for screen in screens {
                screen.onDismiss()
            }
            isActionPanelOpen = false
            isBrowseAllExpanded = false
            isResultListRevealed = false
            pillsRevealedAt = nil
            actionFilter = ""
            actionSelectedIndex = 0
            confirmationState = nil
            query = ""
            isComposingMarkedText = false
            isCaretAtEnd = true
            inlineResult = nil
            syncItems.removeAll()
            asyncItemsByModule.removeAll()
            rootItems = []
            selectedIndex = 0
        }
        syncLiquidModels(queryChanged: false, selectionChanged: false, immediateReset: true)
    }

    func moveRootSelection(by delta: Int) {
        guard delta != 0 else { return }
        if _inlineResult != nil {
            if _rootItems.isEmpty {
                selectedIndex = -1
                return
            }
            selectedIndex = min(max(_selectedIndex + delta, -1), _rootItems.count - 1)
            return
        }
        guard !_rootItems.isEmpty else {
            selectedIndex = 0
            return
        }
        selectedIndex = min(max(_selectedIndex + delta, 0), _rootItems.count - 1)
    }

    func moveActionSelection(by delta: Int) {
        let count = filteredActions().count
        guard count > 0, delta != 0 else {
            actionSelectedIndex = 0
            return
        }
        actionSelectedIndex = min(max(_actionSelectedIndex + delta, 0), count - 1)
    }

    func adjustActiveScreenSelection(by delta: Int) {
        guard let screen = activeScreen, delta != 0 else { return }
        let count = screen.rows.count
        guard count > 0 else { return }
        let next = min(max(screen.selectedIndex + delta, 0), count - 1)
        if next != screen.selectedIndex {
            screen.selectedIndex = next
        }
    }

    func setActionFilter(_ filter: String) {
        performBatch {
            actionFilter = filter
            actionSelectedIndex = 0
        }
    }

    @ObservationIgnored private var isResetting = false

    private func invalidateSearch() {
        searchGeneration &+= 1
        let pending = searchTasks
        searchTasks.removeAll(keepingCapacity: true)
        for task in pending {
            task.cancel()
        }
    }

    private func remergePreservingSelection() {
        performBatch {
            let wasInlineSelected = _selectedIndex == -1 && _inlineResult != nil
            let previousItemID = _rootItems.indices.contains(_selectedIndex) ? _rootItems[_selectedIndex].id : nil
            applyMerge()
            restoreRootSelection(wasInlineSelected: wasInlineSelected, previousItemID: previousItemID)
            clampRootSelection()
            reconcileActionPanelAfterRootRefresh()
        }
        onPresentationChanged?()
    }

    private func restoreRootSelection(wasInlineSelected: Bool, previousItemID: String?) {
        if wasInlineSelected && _inlineResult != nil {
            selectedIndex = -1
        } else if let previousItemID, let idx = _rootItems.firstIndex(where: { $0.id == previousItemID }) {
            selectedIndex = idx
        } else {
            selectedIndex = _inlineResult == nil ? 0 : -1
        }
    }

    private func reconcileActionPanelAfterRootRefresh() {
        guard _isActionPanelOpen else { return }
        if currentActions().isEmpty {
            isActionPanelOpen = false
            actionFilter = ""
            actionSelectedIndex = 0
            return
        }
        let count = filteredActions().count
        guard count > 0 else {
            isActionPanelOpen = false
            actionFilter = ""
            actionSelectedIndex = 0
            return
        }
        actionSelectedIndex = min(_actionSelectedIndex, count - 1)
    }

    /// How long the collapse spring needs before dropping the hidden row models.
    /// Matches `PaletteMotion.surface` (response 0.28) plus settle time.
    private static let collapsedRootReleaseDelay: Duration = .milliseconds(600)

    private func cancelCollapsedRootRelease() {
        collapsedRootRelease?.cancel()
        collapsedRootRelease = nil
    }

    private func scheduleCollapsedRootRelease() {
        if PaletteMotion.reduceMotion {
            performBatch {
                rootItems = []
                selectedIndex = 0
            }
            return
        }
        cancelCollapsedRootRelease()
        collapsedRootRelease = Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.collapsedRootReleaseDelay)
            guard let self, !Task.isCancelled else { return }
            guard !self.prefersExpandedLayout else { return }
            self.performBatch {
                self.rootItems = []
                self.selectedIndex = 0
            }
            self.collapsedRootRelease = nil
        }
    }

    private func resolvedBrowseAllItems(modules: [any JumpModule]) -> [PaletteItem] {
        if let browseAllCache,
           browseAllCacheFrecency == frecency,
           browseAllCachePinned == pinnedEmptyQueryIDs {
            return browseAllCache
        }
        var collected: [PaletteItem] = []
        collected.reserveCapacity(256)
        for module in modules {
            collected.append(contentsOf: module.rootItems(for: ""))
        }
        let merged = PaletteAggregator.browseAll(
            items: collected,
            frecency: frecency,
            pinnedIDs: pinnedEmptyQueryIDs
        )
        browseAllCache = merged
        browseAllCacheFrecency = frecency
        browseAllCachePinned = pinnedEmptyQueryIDs
        return merged
    }

    private func applyMerge() {
        var combined: [PaletteItem] = []
        combined.reserveCapacity(syncItems.count)
        combined.append(contentsOf: syncItems)
        for batch in asyncItemsByModule.values {
            combined.append(contentsOf: batch)
        }
        if _query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && _isBrowseAllExpanded {
            let merged = PaletteAggregator.browseAll(
                items: combined,
                frecency: frecency,
                pinnedIDs: pinnedEmptyQueryIDs
            )
            rootItems = merged
            browseAllCache = merged
            browseAllCacheFrecency = frecency
            browseAllCachePinned = pinnedEmptyQueryIDs
        } else {
            rootItems = PaletteAggregator.merge(
                query: _query,
                items: combined,
                frecency: frecency,
                pinnedEmptyQueryIDs: pinnedEmptyQueryIDs
            )
        }
    }

    private func clampRootSelection() {
        if _inlineResult != nil {
            if _rootItems.isEmpty {
                selectedIndex = -1
            } else {
                selectedIndex = min(max(_selectedIndex, -1), _rootItems.count - 1)
            }
        } else if _rootItems.isEmpty {
            selectedIndex = 0
        } else {
            selectedIndex = min(max(_selectedIndex, 0), _rootItems.count - 1)
        }
    }
}

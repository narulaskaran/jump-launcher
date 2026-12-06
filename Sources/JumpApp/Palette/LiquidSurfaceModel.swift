import AppKit
import JumpCore
import Observation
import SwiftUI

// MARK: - Isolated observation models & fixed pill pool

/// Fine-grained `@Observable` sub-models driven from `LiquidLayout` + `PaletteState`.
/// Each SwiftUI subview subscribes only to its own tiny model, so `↓` move selection
/// invalidates just the two affected pill slots (and the 24 pt leading icon when typing),
/// and typing/browse/collapse reuse a fixed pool of mounted glass pills with zero
/// `ForEach` subgraph creation or teardown.
@MainActor
final class LiquidSurfaceModel {
    /// 8 rows fit in the 368 pt viewport at offset 0; 9 covers mid-row scrolling
    /// with both top and bottom partially visible rows.
    static let slotCount = 9

    let chrome = LiquidChromeModel()
    let screenChrome = LiquidScreenChromeModel()
    let capsuleWidth = LiquidCapsuleWidthModel()
    let barLayout = LiquidBarLayoutModel()
    let leadingIcon = LiquidLeadingIconModel()
    let searchField = LiquidSearchFieldModel()
    let ghost = LiquidGhostModel()
    let trailing = LiquidTrailingModel()
    let listVisibility = LiquidListVisibilityModel()
    let scrollContent = LiquidScrollContentModel()
    let edgeFade = LiquidEdgeFadeModel()
    let noResults = LiquidNoResultsModel()
    let inlineSlot = LiquidInlinePillSlot()
    let slots: [LiquidPillSlot]
    let scrollCommand = LiquidScrollCommandModel()

    private var wasShowingPills = false
    private var scrollOffset: CGFloat = 0
    private var viewportHeight: CGFloat = LiquidMetrics.maxListHeight + LiquidMetrics.listVerticalBleed * 2
    private var currentRange: Range<Int> = 0..<0
    private var collapseCleanupTask: Task<Void, Never>?

    /// Cached snapshot for scroll-driven slot recycling without touching `PaletteState` observation.
    private var cachedItems: [PaletteItem] = []
    private var cachedHasInline = false
    private var cachedSelectedIndex = 0
    private var cachedConfirming = false
    private var cachedActionsOpen = false

    init() {
        slots = (0..<Self.slotCount).map { LiquidPillSlot(id: $0) }
    }

    func sync(
        from state: PaletteState,
        layout: LiquidLayout,
        queryChanged: Bool,
        selectionChanged: Bool,
        immediateReset: Bool
    ) {
        let m = LiquidMetrics.self

        // 1. Chrome (sub-screen & root confirmation only)
        if chrome.isScreen != layout.isScreen { chrome.isScreen = layout.isScreen }
        if chrome.showsConfirmation != layout.showsConfirmation { chrome.showsConfirmation = layout.showsConfirmation }
        let rootConfirmation = layout.showsConfirmation ? state.confirmationState : nil
        if chrome.confirmation != rootConfirmation { chrome.confirmation = rootConfirmation }

        // 2. Sub-screen card & capsule width (isolated so capsuleWidth changes never re-run GlassEffectContainer body)
        if screenChrome.isScreen != layout.isScreen { screenChrome.isScreen = layout.isScreen }
        if screenChrome.cardHeight != layout.cardHeight { screenChrome.cardHeight = layout.cardHeight }
        let screenActionsOpen = layout.isScreen && state.isActionPanelOpen
        if screenChrome.showsScreenActions != screenActionsOpen { screenChrome.showsScreenActions = screenActionsOpen }
        let screenConfirmation = layout.isScreen ? state.confirmationState : nil
        if screenChrome.screenConfirmation != screenConfirmation { screenChrome.screenConfirmation = screenConfirmation }

        if capsuleWidth.width != layout.capsuleWidth { capsuleWidth.width = layout.capsuleWidth }

        // 3. Root bar inner layout (query block fills remaining capsule width automatically,
        // so capsule width changes when trailing stays constant never re-evaluate RootBar)
        if barLayout.trailingWidth != layout.trailingWidth { barLayout.trailingWidth = layout.trailingWidth }
        if barLayout.trailingGap != layout.trailingGap { barLayout.trailingGap = layout.trailingGap }

        // 4. Leading icon (A/B slot swap without .id teardown)
        leadingIcon.setIcon(state.liquidLeadingIcon)

        // 5. Search field hit-testing only (VoiceOver reads completion lazily from PaletteSearchTextField.accessibilityValue())
        let allowsFieldHit = !state.isActionPanelOpen && state.confirmationState == nil
        if searchField.allowsHitTesting != allowsFieldHit { searchField.allowsHitTesting = allowsFieldHit }

        // 6. Ghost completion overlay (preserve last text when hiding so ↓ never re-shapes Text)
        let ghostVisible = layout.ghost != nil && layout.textWidth + m.fieldSlack <= layout.queryBlockWidth + 1
        if let text = layout.ghost, ghostVisible {
            let ghostOffset = layout.textWidth + m.fieldTextInset
            if ghost.text != text || ghost.leadingOffset != ghostOffset || !ghost.isVisible {
                ghost.text = text
                ghost.leadingOffset = ghostOffset
                ghost.isVisible = true
                ghost.version &+= 1
            }
        } else if ghost.isVisible {
            ghost.isVisible = false
            ghost.version &+= 1
        }

        // 7. Trailing area (⌘K chips / ↩ / ↓ ⌘, / empty)
        let trailingMode: LiquidTrailingMode
        if state.isActionPanelOpen && !layout.isScreen {
            trailingMode = .actions
        } else if state.hasQuery {
            trailingMode = state.liquidShowsReturnHint ? .returnHint : .none
        } else if !state.isBrowseAllExpanded {
            trailingMode = .restHints
        } else {
            trailingMode = .none
        }
        if trailing.mode != trailingMode { trailing.mode = trailingMode }
        if trailing.availableWidth != layout.trailingWidth { trailing.availableWidth = layout.trailingWidth }
        if trailing.naturalWidth != layout.naturalTrailingWidth { trailing.naturalWidth = layout.naturalTrailingWidth }

        // 8. Pill column & fixed slot pool
        syncPillList(
            from: state,
            layout: layout,
            queryChanged: queryChanged,
            selectionChanged: selectionChanged,
            immediateReset: immediateReset
        )
    }

    func setPillPoolMounted(_ mounted: Bool) {
        if chrome.isPillPoolMounted != mounted {
            chrome.isPillPoolMounted = mounted
        }
    }

    func notifyAppIconLoaded(path: String) {
        for slot in slots where slot.placement.isActive {
            if case .appBundlePath(let slotPath) = slot.content.item?.icon, slotPath == path {
                slot.content.version &+= 1
            }
        }
        leadingIcon.notifyAppIconLoaded(path: path)
    }

    func updateScrollOffset(_ offsetY: CGFloat) {
        let clampedOffset = max(0, offsetY)
        guard abs(clampedOffset - self.scrollOffset) > 0.5 else { return }
        self.scrollOffset = clampedOffset
        guard wasShowingPills, !cachedItems.isEmpty else { return }
        let nextRange = pillRange(
            count: cachedItems.count,
            hasInline: cachedHasInline,
            offset: self.scrollOffset,
            selectedIndex: cachedSelectedIndex
        )
        guard nextRange != currentRange else { return }
        currentRange = nextRange
        applySlotsForCurrentRange(
            items: cachedItems,
            hasInline: cachedHasInline,
            selectedIndex: cachedSelectedIndex,
            confirming: cachedConfirming,
            actionsOpen: cachedActionsOpen,
            revealing: false,
            justRevealed: false
        )
    }

    private func syncPillList(
        from state: PaletteState,
        layout: LiquidLayout,
        queryChanged: Bool,
        selectionChanged: Bool,
        immediateReset: Bool
    ) {
        let revealed = layout.showsPills && !layout.isScreen
        let snapshots = PaletteTheme.approximatesGlassForSnapshots

        if immediateReset {
            collapseCleanupTask?.cancel()
            collapseCleanupTask = nil
            wasShowingPills = false
            scrollOffset = 0
            currentRange = 0..<0
            cachedItems = []
            cachedHasInline = false
            cachedSelectedIndex = 0
            cachedConfirming = false
            cachedActionsOpen = false

            if chrome.isPillPoolMounted { chrome.isPillPoolMounted = false }
            if listVisibility.showsPills { listVisibility.showsPills = false }
            if listVisibility.containerOpacity != 0 { listVisibility.containerOpacity = 0 }
            if edgeFade.active { edgeFade.active = false }
            if scrollContent.height != 1 { scrollContent.height = 1 }
            if noResults.isVisible { noResults.isVisible = false }
            searchField.syncToken &+= 1

            inlineSlot.resetHidden(immediate: true)
            for slot in slots {
                slot.resetHidden(immediate: true, defaultStep: min(slot.id, 7))
            }
            return
        }

        let items = revealed ? state.rootItems : []
        let inline = revealed && state.hasQuery ? state.inlineResult : nil
        let hasInline = inline != nil
        let confirming = state.confirmationState != nil
        let actionsOpen = state.isActionPanelOpen
        let selectedIndex = state.selectedIndex

        cachedItems = items
        cachedHasInline = hasInline
        cachedSelectedIndex = selectedIndex
        cachedConfirming = confirming
        cachedActionsOpen = actionsOpen

        let justRevealed = revealed && !wasShowingPills
        let justCollapsed = !revealed && wasShowingPills
        wasShowingPills = revealed

        if revealed {
            collapseCleanupTask?.cancel()
            collapseCleanupTask = nil
            viewportHeight = layout.listHeight + LiquidMetrics.listVerticalBleed * 2

            if !chrome.isPillPoolMounted { chrome.isPillPoolMounted = true }
            if !listVisibility.showsPills { listVisibility.showsPills = true }
            if listVisibility.containerOpacity != 1 { listVisibility.containerOpacity = 1 }
            if edgeFade.active != layout.listOverflows { edgeFade.active = layout.listOverflows }
            let targetContentHeight = max(layout.listContentHeight, 1)
            if scrollContent.height != targetContentHeight { scrollContent.height = targetContentHeight }
            let showNoResults = layout.showsNoResultsOnly
            if noResults.isVisible != showNoResults { noResults.isVisible = showNoResults }

            // Reset scroll to top only when query changed and we are actually scrolled down.
            if (queryChanged || justRevealed) && scrollOffset > 0.5 {
                scrollOffset = 0
                requestScroll(to: 0)
            }

            // Only scroll on selection move when the selected pill is outside the visible band.
            if selectionChanged && layout.listOverflows && !queryChanged {
                ensureSelectionVisible(
                    selectedIndex: selectedIndex,
                    hasInline: hasInline,
                    contentHeight: layout.listContentHeight,
                    listOverflows: layout.listOverflows
                )
            }

            // Inline math pill
            if let inline {
                let isSelected = selectedIndex == -1
                let isDimmed = confirming || (actionsOpen && !isSelected)
                let shouldDrip = justRevealed && state.isRevealingPills && !snapshots
                if inlineSlot.result != inline { inlineSlot.result = inline }
                if inlineSlot.isSelected != isSelected { inlineSlot.isSelected = isSelected }
                if inlineSlot.isDimmed != isDimmed { inlineSlot.isDimmed = isDimmed }
                if !inlineSlot.isActive || inlineSlot.dripHidden {
                    inlineSlot.useDripAnimation = shouldDrip
                    inlineSlot.disableVisibilityAnimation = snapshots
                    inlineSlot.dripHidden = false
                    inlineSlot.isActive = true
                    inlineSlot.visibilityEpoch &+= 1
                }
            } else if inlineSlot.isActive {
                inlineSlot.useDripAnimation = false
                inlineSlot.disableVisibilityAnimation = snapshots
                inlineSlot.isActive = false
                inlineSlot.isSelected = false
                inlineSlot.isDimmed = false
                inlineSlot.visibilityEpoch &+= 1
            } else if justRevealed && inlineSlot.dripHidden {
                inlineSlot.disableVisibilityAnimation = true
                inlineSlot.dripHidden = false
            }

            let range = pillRange(
                count: items.count,
                hasInline: hasInline,
                offset: scrollOffset,
                selectedIndex: selectedIndex
            )
            currentRange = range
            let shouldDrip = justRevealed && state.isRevealingPills && !snapshots
            applySlotsForCurrentRange(
                items: items,
                hasInline: hasInline,
                selectedIndex: selectedIndex,
                confirming: confirming,
                actionsOpen: actionsOpen,
                revealing: shouldDrip,
                justRevealed: justRevealed
            )
        } else {
            // Fade the whole pill column as one layer (zero per-pill invalidations on collapse).
            if listVisibility.showsPills { listVisibility.showsPills = false }
            if noResults.isVisible { noResults.isVisible = false }
            currentRange = 0..<0

            if justCollapsed {
                if listVisibility.containerOpacity != 0 { listVisibility.containerOpacity = 0 }

                // After the 120 ms container opacity fade finishes, arm the invisible
                // slots back at their drip starting position without resizing ScrollView.
                collapseCleanupTask?.cancel()
                if snapshots || PaletteMotion.reduceMotion {
                    armSlotsForNextDrip()
                } else {
                    collapseCleanupTask = Task { @MainActor [weak self] in
                        try? await Task.sleep(for: .milliseconds(160))
                        guard let self, !Task.isCancelled, !self.wasShowingPills else { return }
                        self.armSlotsForNextDrip()
                        self.collapseCleanupTask = nil
                    }
                }
            }
        }
    }

    private func armSlotsForNextDrip() {
        inlineSlot.armForDrip()
        for slot in slots {
            slot.armForDrip(defaultStep: min(slot.id, 7))
        }
        if scrollOffset > 0.5 {
            scrollOffset = 0
            requestScroll(to: 0)
        }
    }

    private func applySlotsForCurrentRange(
        items: [PaletteItem],
        hasInline: Bool,
        selectedIndex: Int,
        confirming: Bool,
        actionsOpen: Bool,
        revealing: Bool,
        justRevealed: Bool
    ) {
        let m = LiquidMetrics.self
        let snapshots = PaletteTheme.approximatesGlassForSnapshots
        let inlineOffset = hasInline ? 1 : 0
        let rowsOrigin: CGFloat = hasInline ? (m.inlinePillHeight + m.pillGap) : 0

        var assignedIndex = [Int](repeating: -1, count: Self.slotCount)
        for index in currentRange where items.indices.contains(index) {
            assignedIndex[index % Self.slotCount] = index
        }

        for slotID in 0..<Self.slotCount {
            let slot = slots[slotID]
            let index = assignedIndex[slotID]
            if index >= 0 {
                let item = items[index]
                let tabHint = item.tabAction.map { PaletteRootContainerView.tabHintLabel(for: $0) }
                let sig = LiquidPillContentSignature(
                    id: item.id,
                    title: item.title,
                    subtitle: item.subtitle,
                    badge: item.badge,
                    icon: item.icon,
                    tabHint: tabHint
                )
                let needsItemWrite: Bool
                if case .clipboardThumbnail = item.icon {
                    needsItemWrite = true
                } else {
                    needsItemWrite = slot.contentSignature != sig
                }
                var contentDirty = false
                if needsItemWrite {
                    slot.contentSignature = sig
                    slot.content.item = item
                    contentDirty = true
                }
                if slot.itemIndex != index { slot.itemIndex = index }

                let yOffset = rowsOrigin + CGFloat(index) * m.pillStride
                if slot.placement.yOffset != yOffset { slot.placement.yOffset = yOffset }

                let selected = selectedIndex == index
                let dimmed = confirming || (actionsOpen && !selected)
                let visibleSubtitle: String? = selected ? (item.subtitle.flatMap { $0.isEmpty ? nil : $0 }) : nil
                let visibleBadge: String? = item.badge.flatMap { $0.isEmpty ? nil : $0 }
                let visibleTabHint: String? = selected ? tabHint : nil
                if slot.content.subtitle != visibleSubtitle {
                    slot.content.subtitle = visibleSubtitle
                    contentDirty = true
                }
                if slot.content.badge != visibleBadge {
                    slot.content.badge = visibleBadge
                    contentDirty = true
                }
                if slot.content.tabHint != visibleTabHint {
                    slot.content.tabHint = visibleTabHint
                    contentDirty = true
                }
                if contentDirty { slot.content.version &+= 1 }

                let lifted = selected && !dimmed
                if slot.glass.isLifted != lifted { slot.glass.isLifted = lifted }
                if slot.dim.isDimmed != dimmed { slot.dim.isDimmed = dimmed }

                if !slot.placement.isActive || slot.placement.dripHidden {
                    let step = min(index + inlineOffset, 7)
                    slot.placement.dripStep = step
                    let wasDripHidden = slot.placement.dripHidden
                    slot.placement.useDripAnimation = revealing
                    slot.placement.disableVisibilityAnimation = snapshots
                    slot.placement.dripHidden = false
                    if wasDripHidden && revealing {
                        slot.placement.dripEpoch &+= 1
                    }
                    slot.placement.isActive = true
                    slot.placement.visibilityEpoch &+= 1
                }
            } else {
                if slot.placement.isActive {
                    slot.placement.useDripAnimation = false
                    slot.placement.disableVisibilityAnimation = snapshots
                    slot.placement.isActive = false
                    var contentDirty = false
                    if slot.content.subtitle != nil { slot.content.subtitle = nil; contentDirty = true }
                    if slot.content.badge != nil { slot.content.badge = nil; contentDirty = true }
                    if slot.content.tabHint != nil { slot.content.tabHint = nil; contentDirty = true }
                    if contentDirty { slot.content.version &+= 1 }
                    if slot.glass.isLifted { slot.glass.isLifted = false }
                    if slot.dim.isDimmed { slot.dim.isDimmed = false }
                    slot.placement.visibilityEpoch &+= 1
                } else if justRevealed && slot.id < 8 && slot.placement.dripHidden {
                    slot.placement.useDripAnimation = false
                    slot.placement.disableVisibilityAnimation = true
                    slot.placement.dripHidden = false
                    slot.placement.visibilityEpoch &+= 1
                }
            }
        }
    }

    private func ensureSelectionVisible(
        selectedIndex: Int,
        hasInline: Bool,
        contentHeight: CGFloat,
        listOverflows: Bool
    ) {
        let m = LiquidMetrics.self
        let effectiveViewport = viewportHeight > 1 ? viewportHeight : (m.maxListHeight + m.listVerticalBleed * 2)
        let rowsOrigin: CGFloat = hasInline ? (m.inlinePillHeight + m.pillGap) : 0
        let rowTop: CGFloat
        let rowHeight: CGFloat
        if selectedIndex == -1 {
            rowTop = m.listVerticalBleed
            rowHeight = m.inlinePillHeight
        } else if selectedIndex >= 0 {
            rowTop = m.listVerticalBleed + rowsOrigin + CGFloat(selectedIndex) * m.pillStride
            rowHeight = m.pillHeight
        } else {
            return
        }
        let rowBottom = rowTop + rowHeight
        let topLimit = scrollOffset + m.listVerticalBleed
        let bottomFade: CGFloat = listOverflows ? 28 : 0
        let bottomLimit = scrollOffset + effectiveViewport - bottomFade

        if rowTop < topLimit {
            let targetY = max(0, rowTop - m.listVerticalBleed)
            if abs(targetY - scrollOffset) > 0.5 {
                scrollOffset = targetY
                requestScroll(to: targetY)
            }
        } else if rowBottom > bottomLimit {
            let maxScroll = max(0, (contentHeight + m.listVerticalBleed * 2) - effectiveViewport)
            let targetY = min(maxScroll, rowBottom - effectiveViewport + bottomFade + m.listVerticalBleed)
            if abs(targetY - scrollOffset) > 0.5 {
                scrollOffset = targetY
                requestScroll(to: targetY)
            }
        }
    }

    private func requestScroll(to y: CGFloat) {
        scrollCommand.targetY = y
        scrollCommand.version &+= 1
    }

    private func pillRange(
        count: Int,
        hasInline: Bool,
        offset: CGFloat,
        selectedIndex: Int
    ) -> Range<Int> {
        guard count > 0 else { return 0..<0 }
        let m = LiquidMetrics.self
        var origin = m.listVerticalBleed
        if hasInline { origin += m.inlinePillHeight + m.pillGap }
        // At scroll offset 0, rows 0..<8 completely fill the 368 pt viewport
        // (row 7 is already clipped under the edge fade); mount a 9th slot only
        // when scrolled mid-row so typing/browse never pays for offscreen pills.
        let maxMount = offset < 1 ? min(8, Self.slotCount) : Self.slotCount
        let firstVisible = max(0, Int(floor((offset - origin) / m.pillStride)))
        var first = firstVisible
        var end = min(count, first + maxMount)
        if end - first < maxMount {
            first = max(0, end - maxMount)
        }
        if (0..<count).contains(selectedIndex) {
            if selectedIndex < first {
                first = selectedIndex
                end = min(count, first + maxMount)
            } else if selectedIndex >= end {
                end = min(count, selectedIndex + 1)
                first = max(0, end - maxMount)
            }
        }
        return first..<end
    }
}

@MainActor
@Observable
final class LiquidChromeModel {
    var isScreen = false
    var showsConfirmation = false
    var confirmation: PendingConfirmation?
    /// True while the palette is on screen (or showing pills) so the 9-slot
    /// glass pool and ScrollView are unmounted when the panel is hidden.
    var isPillPoolMounted = false
}

@MainActor
@Observable
final class LiquidScreenChromeModel {
    var isScreen = false
    var cardHeight: CGFloat = 0
    var showsScreenActions = false
    var screenConfirmation: PendingConfirmation?
}

@MainActor
@Observable
final class LiquidCapsuleWidthModel {
    var width: CGFloat = LiquidMetrics.restWidth
}

@MainActor
@Observable
final class LiquidBarLayoutModel {
    var trailingWidth: CGFloat = LiquidMetrics.restHintsWidth
    var trailingGap: CGFloat = LiquidMetrics.trailingGap
}

@MainActor
@Observable
final class LiquidLeadingMagnifierModel {
    var isVisible = true
}

@MainActor
@Observable
final class LiquidLeadingSlotsModel {
    /// -1 when magnifier is active, 0 for slot A, 1 for slot B.
    var activeSlot: Int = -1
    var iconVersion: UInt64 = 0
    @ObservationIgnored var slotAIcon: LiquidLeadingIcon?
    @ObservationIgnored var slotBIcon: LiquidLeadingIcon?
}

@MainActor
final class LiquidLeadingIconModel {
    private var current: LiquidLeadingIcon = .magnifier
    let magnifier = LiquidLeadingMagnifierModel()
    let slots = LiquidLeadingSlotsModel()

    func notifyAppIconLoaded(path: String) {
        guard case .item(_, .appBundlePath(let currentPath)) = current, currentPath == path else { return }
        slots.iconVersion &+= 1
    }

    func setIcon(_ next: LiquidLeadingIcon) {
        guard current != next else { return }
        current = next
        if case .magnifier = next {
            if !magnifier.isVisible { magnifier.isVisible = true }
            if slots.activeSlot != -1 { slots.activeSlot = -1 }
        } else {
            if slots.activeSlot == 0 {
                if slots.slotBIcon != next { slots.slotBIcon = next }
                slots.activeSlot = 1
            } else {
                if slots.slotAIcon != next { slots.slotAIcon = next }
                slots.activeSlot = 0
            }
            if magnifier.isVisible { magnifier.isVisible = false }
        }
    }
}

@MainActor
@Observable
final class LiquidSearchFieldModel {
    var allowsHitTesting = true
    var syncToken: UInt64 = 0
}

@MainActor
@Observable
final class LiquidGhostModel {
    @ObservationIgnored var text: String = ""
    @ObservationIgnored var leadingOffset: CGFloat = 0
    @ObservationIgnored var isVisible = false
    var version: UInt64 = 0
}

enum LiquidTrailingMode: Equatable {
    case actions
    case returnHint
    case restHints
    case none
}

@MainActor
@Observable
final class LiquidTrailingModel {
    var mode: LiquidTrailingMode = .restHints
    var availableWidth: CGFloat = LiquidMetrics.restHintsWidth
    var naturalWidth: CGFloat = LiquidMetrics.restHintsWidth
}

@MainActor
@Observable
final class LiquidListVisibilityModel {
    var showsPills = false
    var containerOpacity: Double = 0
}

@MainActor
@Observable
final class LiquidScrollContentModel {
    var height: CGFloat = 1
}

@MainActor
@Observable
final class LiquidEdgeFadeModel {
    var active = false
}

@MainActor
@Observable
final class LiquidNoResultsModel {
    var isVisible = false
}

@MainActor
@Observable
final class LiquidScrollCommandModel {
    var targetY: CGFloat = 0
    var version: UInt64 = 0
}

struct LiquidPillContentSignature: Equatable, Sendable {
    var id: String
    var title: String
    var subtitle: String?
    var badge: String?
    var icon: ItemIcon
    var tabHint: String?
}

@MainActor
@Observable
final class LiquidPillContentModel {
    @ObservationIgnored var item: PaletteItem?
    @ObservationIgnored var subtitle: String?
    @ObservationIgnored var badge: String?
    @ObservationIgnored var tabHint: String?
    var version: UInt64 = 0
}

@MainActor
@Observable
final class LiquidPillGlassModel {
    var isLifted = false
}

@MainActor
@Observable
final class LiquidPillDimModel {
    var isDimmed = false
}

@MainActor
@Observable
final class LiquidPillPlacementModel {
    var yOffset: CGFloat
    @ObservationIgnored var isActive = false
    @ObservationIgnored var dripHidden: Bool
    @ObservationIgnored var dripStep: Int
    @ObservationIgnored var useDripAnimation = false
    @ObservationIgnored var disableVisibilityAnimation = true
    var visibilityEpoch: UInt64 = 0
    @ObservationIgnored var dripEpoch: UInt64 = 0

    init(id: Int) {
        self.yOffset = CGFloat(id) * LiquidMetrics.pillStride
        self.dripStep = min(id, 7)
        // Slot 8 is scroll-only (offscreen at offset 0) and never drips in.
        self.dripHidden = id < 8
    }
}

@MainActor
final class LiquidPillSlot: Identifiable {
    let id: Int
    var contentSignature: LiquidPillContentSignature?
    var itemIndex: Int = -1
    let content = LiquidPillContentModel()
    let glass = LiquidPillGlassModel()
    let dim = LiquidPillDimModel()
    let placement: LiquidPillPlacementModel

    init(id: Int) {
        self.id = id
        self.placement = LiquidPillPlacementModel(id: id)
    }

    func resetHidden(immediate: Bool, defaultStep: Int) {
        contentSignature = nil
        itemIndex = -1
        var contentDirty = false
        if content.item != nil { content.item = nil; contentDirty = true }
        if content.subtitle != nil { content.subtitle = nil; contentDirty = true }
        if content.badge != nil { content.badge = nil; contentDirty = true }
        if content.tabHint != nil { content.tabHint = nil; contentDirty = true }
        if contentDirty { content.version &+= 1 }
        if glass.isLifted { glass.isLifted = false }
        if dim.isDimmed { dim.isDimmed = false }
        let defaultY = CGFloat(id) * LiquidMetrics.pillStride
        if placement.yOffset != defaultY { placement.yOffset = defaultY }
        let wantDrip = id < 8
        let placementDirty = placement.isActive || placement.dripHidden != wantDrip
        placement.dripStep = defaultStep
        placement.useDripAnimation = false
        placement.disableVisibilityAnimation = immediate
        placement.isActive = false
        placement.dripHidden = wantDrip
        if placementDirty { placement.visibilityEpoch &+= 1 }
    }

    func armForDrip(defaultStep: Int) {
        var contentDirty = false
        if content.subtitle != nil { content.subtitle = nil; contentDirty = true }
        if content.tabHint != nil { content.tabHint = nil; contentDirty = true }
        if contentDirty { content.version &+= 1 }
        if glass.isLifted { glass.isLifted = false }
        if dim.isDimmed { dim.isDimmed = false }
        let wantDrip = id < 8
        let placementDirty = placement.isActive || placement.dripHidden != wantDrip
        placement.dripStep = defaultStep
        placement.useDripAnimation = false
        placement.disableVisibilityAnimation = true
        placement.isActive = false
        placement.dripHidden = wantDrip
        if placementDirty { placement.visibilityEpoch &+= 1 }
    }
}

@MainActor
@Observable
final class LiquidInlinePillSlot {
    var result: InlineResult?
    var isActive = false
    var isSelected = false
    var isDimmed = false
    var dripHidden = true
    var useDripAnimation = false
    var disableVisibilityAnimation = true
    var visibilityEpoch: UInt64 = 0

    func resetHidden(immediate: Bool) {
        if result != nil { result = nil }
        if isSelected { isSelected = false }
        if isDimmed { isDimmed = false }
        useDripAnimation = false
        disableVisibilityAnimation = immediate
        if isActive { isActive = false }
        if !dripHidden { dripHidden = true }
    }

    func armForDrip() {
        useDripAnimation = false
        disableVisibilityAnimation = true
        if isActive { isActive = false }
        if isSelected { isSelected = false }
        if isDimmed { isDimmed = false }
        if !dripHidden { dripHidden = true }
        if result != nil { result = nil }
    }
}

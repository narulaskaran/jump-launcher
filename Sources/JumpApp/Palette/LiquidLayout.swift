import AppKit
import JumpCore
import SwiftUI

// MARK: - Derived state

/// What the capsule shows in front of the query.
enum LiquidLeadingIcon: Equatable {
    case magnifier
    case math
    case item(id: String, icon: ItemIcon)

    var key: String {
        switch self {
        case .magnifier: "magnifier"
        case .math: "math"
        case .item(let id, _): "item:\(id)"
        }
    }
}

extension PaletteState {
    /// Inline completion after the caret: the rest of the top row's title when
    /// it starts with the query, or ` = value` for inline math. Hidden once
    /// the selection moves off the row it would complete, while ⌘K or a
    /// confirmation is up, while an IME is composing, when the caret is not
    /// at the end of the text, and for multi-line / right-to-left text, where
    /// a suffix drawn after the measured width would land in the wrong place.
    var liquidGhostSuffix: String? {
        guard activeScreen == nil, hasQuery,
              !isActionPanelOpen, confirmationState == nil,
              !isComposingMarkedText, isCaretAtEnd
        else { return nil }
        guard !query.contains(where: { $0 == "\t" || $0.isNewline }),
              !Self.containsStrongRTL(query)
        else { return nil }
        if selectedIndex == -1 {
            guard let inlineResult else { return nil }
            return " = \(inlineResult.formattedValue)"
        }
        guard selectedIndex == 0, let first = rootItems.first else { return nil }
        // Match what the search ran on: leading spaces don't count.
        let needle = String(query.drop(while: \.isWhitespace))
        guard !needle.isEmpty, let range = first.title.range(
            of: needle,
            options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive, .anchored],
            range: nil,
            locale: nil
        ) else { return nil }
        let rest = first.title[range.upperBound...]
        guard !rest.isEmpty, !Self.containsStrongRTL(rest) else { return nil }
        return String(rest)
    }

    /// What VoiceOver hears for the ghost completion ("Safari", "= 432").
    var liquidAccessibilityCompletion: String? {
        guard let ghost = liquidGhostSuffix else { return nil }
        if selectedIndex == -1 {
            return ghost.trimmingCharacters(in: .whitespaces)
        }
        return rootItems.first?.title
    }

    /// Whether Return has something to open right now.
    var liquidHasReturnTarget: Bool {
        !rootItems.isEmpty || inlineResult != nil
    }

    /// The trailing ↩ hint: only with a query, a target, and no confirmation.
    var liquidShowsReturnHint: Bool {
        hasQuery && confirmationState == nil && liquidHasReturnTarget
    }

    /// The magnifier turns into the icon of whatever Return would open.
    var liquidLeadingIcon: LiquidLeadingIcon {
        guard activeScreen == nil, hasQuery else { return .magnifier }
        if selectedIndex == -1 {
            return inlineResult == nil ? .magnifier : .math
        }
        guard rootItems.indices.contains(selectedIndex) else { return .magnifier }
        let item = rootItems[selectedIndex]
        return .item(id: item.id, icon: item.icon)
    }

    /// Hebrew, Arabic, Syriac, Thaana, NKo, Samaritan, Mandaic and their
    /// presentation forms, plus the supplementary RTL blocks.
    nonisolated static func containsStrongRTL<S: StringProtocol>(_ text: S) -> Bool {
        text.unicodeScalars.contains { scalar in
            switch scalar.value {
            case 0x0590...0x08FF, 0xFB1D...0xFDFF, 0xFE70...0xFEFF,
                 0x10800...0x10FFF, 0x1E800...0x1EFFF:
                true
            default:
                false
            }
        }
    }
}

// MARK: - Layout

/// Single source of truth for the Liquid Glass geometry. The SwiftUI surface
/// draws from it and `PaletteWindowController` hit-tests against it, so the
/// clickable region is exactly what is on screen.
///
/// Coordinates are relative to the capsule's top edge, centered horizontally.
@MainActor
struct LiquidLayout: Equatable {
    var isScreen: Bool
    var capsuleWidth: CGFloat
    var textWidth: CGFloat
    var ghost: String?
    /// Width of the field + ghost block between the icon and the trailing hints.
    var queryBlockWidth: CGFloat
    var trailingWidth: CGFloat
    /// Unclamped trailing width (used by ⌘K chips to decide if scrolling is needed).
    var naturalTrailingWidth: CGFloat
    /// Gap between the query block and the trailing hints (0 with no hints).
    var trailingGap: CGFloat
    var showsPills: Bool
    /// Only the narrow "No results" pill is drawn.
    var showsNoResultsOnly: Bool
    /// Visible pill column height.
    var listHeight: CGFloat
    /// Total unscrolled height of the pill column.
    var listContentHeight: CGFloat
    var listOverflows: Bool
    var cardHeight: CGFloat
    var showsConfirmation: Bool

    static let empty = LiquidLayout(
        isScreen: false,
        capsuleWidth: LiquidMetrics.restWidth,
        textWidth: 0,
        ghost: nil,
        queryBlockWidth: LiquidMetrics.fieldSlack,
        trailingWidth: LiquidMetrics.restHintsWidth,
        naturalTrailingWidth: LiquidMetrics.restHintsWidth,
        trailingGap: LiquidMetrics.trailingGap,
        showsPills: false,
        showsNoResultsOnly: false,
        listHeight: 0,
        listContentHeight: 0,
        listOverflows: false,
        cardHeight: 0,
        showsConfirmation: false
    )

    init(
        isScreen: Bool,
        capsuleWidth: CGFloat,
        textWidth: CGFloat,
        ghost: String?,
        queryBlockWidth: CGFloat,
        trailingWidth: CGFloat,
        naturalTrailingWidth: CGFloat,
        trailingGap: CGFloat,
        showsPills: Bool,
        showsNoResultsOnly: Bool,
        listHeight: CGFloat,
        listContentHeight: CGFloat,
        listOverflows: Bool,
        cardHeight: CGFloat,
        showsConfirmation: Bool
    ) {
        self.isScreen = isScreen
        self.capsuleWidth = capsuleWidth
        self.textWidth = textWidth
        self.ghost = ghost
        self.queryBlockWidth = queryBlockWidth
        self.trailingWidth = trailingWidth
        self.naturalTrailingWidth = naturalTrailingWidth
        self.trailingGap = trailingGap
        self.showsPills = showsPills
        self.showsNoResultsOnly = showsNoResultsOnly
        self.listHeight = listHeight
        self.listContentHeight = listContentHeight
        self.listOverflows = listOverflows
        self.cardHeight = cardHeight
        self.showsConfirmation = showsConfirmation
    }

    init(state: PaletteState) {
        let m = LiquidMetrics.self
        isScreen = state.activeScreen != nil
        showsConfirmation = state.confirmationState != nil && state.activeScreen == nil
        cardHeight = isScreen ? PaletteTheme.glassCardHeight(forPanelHeight: state.panelHeight) : 0

        let font = PaletteTheme.searchFont
        let query = isScreen ? "" : state.query
        textWidth = m.textWidth(query, font: font)
        ghost = isScreen ? nil : state.liquidGhostSuffix
        let ghostWidth = ghost.map { m.textWidth($0, font: font) } ?? 0
        let queryBlock = textWidth + max(m.fieldSlack, ghostWidth > 0 ? m.fieldTextInset + ghostWidth + 2 : 0)

        let naturalTrailing: CGFloat
        if state.isActionPanelOpen && !isScreen {
            naturalTrailing = Self.chipsWidth(state: state)
        } else if state.hasQuery {
            naturalTrailing = state.liquidShowsReturnHint ? m.returnHintWidth : 0
        } else if state.isBrowseAllExpanded {
            naturalTrailing = 0
        } else {
            naturalTrailing = m.restHintsWidth
        }
        naturalTrailingWidth = naturalTrailing

        let lead = m.horizontalPadding + m.leadingIconSize + m.leadingIconGap
        let naturalGap: CGFloat = naturalTrailing > 0 ? m.trailingGap : 0
        let natural = lead + queryBlock + naturalGap + naturalTrailing + m.horizontalPadding
        let maxWidth = state.isActionPanelOpen ? PaletteTheme.panelWidth : m.pillWidth
        if isScreen {
            capsuleWidth = PaletteTheme.panelWidth
        } else {
            let minimum = state.hasQuery ? m.minWidth : m.restWidth
            capsuleWidth = min(max(natural, minimum), maxWidth)
        }

        // Room between the icon and the trailing padding. The query keeps a
        // minimum (or all it needs, if less); the hints get what is left, so
        // the ⌘K chips scroll instead of pushing past the capsule.
        let inner = max(0, capsuleWidth - lead - m.horizontalPadding)
        let reservedQuery = state.hasQuery && !isScreen ? min(queryBlock, m.minQueryWidth) : 0
        let trailing = max(0, min(naturalTrailing, inner - reservedQuery - naturalGap))
        trailingWidth = trailing
        trailingGap = trailing > 0 ? m.trailingGap : 0
        queryBlockWidth = max(0, min(queryBlock, inner - trailingGap - trailing))

        showsPills = state.showsResultPills
        showsNoResultsOnly = state.activeScreen == nil && state.hasQuery
            && state.rootItems.isEmpty && state.inlineResult == nil
        let content = Self.listContentHeight(state: state)
        listContentHeight = content
        listHeight = min(content, m.maxListHeight)
        listOverflows = content > m.maxListHeight
    }

    /// Height of every pill stacked, before the scroll clamp.
    static func listContentHeight(state: PaletteState) -> CGFloat {
        let m = LiquidMetrics.self
        guard state.activeScreen == nil else { return 0 }
        let rows = state.rootItems.count
        let hasInline = state.inlineResult != nil && state.hasQuery
        var height: CGFloat = 0
        var count = 0
        if hasInline {
            height += m.inlinePillHeight
            count += 1
        }
        if rows > 0 {
            height += CGFloat(rows) * m.pillHeight
            count += rows
        } else if !hasInline && state.hasQuery {
            height += m.pillHeight
            count += 1
        }
        if count > 1 { height += CGFloat(count - 1) * m.pillGap }
        return height
    }

    static func chipsWidth(state: PaletteState) -> CGFloat {
        let m = LiquidMetrics.self
        let actions = state.filteredActions()
        var width: CGFloat = 0
        if !state.actionFilter.isEmpty {
            width += m.textWidth(state.actionFilter, font: m.chipFont) + 18 + m.chipSpacing
        }
        if actions.isEmpty {
            width += m.noMatchingActionsWidth
        }
        for action in actions {
            width += m.textWidth(action.title, font: m.chipFont) + m.chipHorizontalPadding * 2
        }
        width += CGFloat(max(actions.count - 1, 0)) * m.chipSpacing
        return width
    }

    var pillsTop: CGFloat { LiquidMetrics.capsuleHeight + LiquidMetrics.capsuleToPills }
    var cardTop: CGFloat { LiquidMetrics.capsuleHeight + PaletteTheme.bubbleGap }

    /// Width the pill column actually draws (and so hit-tests).
    var pillHitWidth: CGFloat {
        showsNoResultsOnly
            ? LiquidMetrics.noResultsPillWidth
            : LiquidMetrics.pillWidth * LiquidMetrics.selectedPillScale
    }

    /// Pill frames (unscrolled) that intersect the visible column, in the
    /// same coordinates as `contains`: x centered on the capsule, y down from
    /// the capsule's top edge. The last one may extend past `listHeight`
    /// (the partially visible pill under the edge fade).
    func pillFrames(state: PaletteState) -> [CGRect] {
        let m = LiquidMetrics.self
        guard showsPills, !isScreen, listHeight > 0 else { return [] }
        var frames: [CGRect] = []
        var y = pillsTop
        let bottom = pillsTop + listHeight
        func add(height: CGFloat, width: CGFloat) -> Bool {
            guard y < bottom - 0.5 else { return false }
            frames.append(CGRect(x: -width / 2, y: y, width: width, height: height))
            y += height + m.pillGap
            return true
        }
        if state.inlineResult != nil && state.hasQuery {
            _ = add(height: m.inlinePillHeight, width: m.pillWidth)
        } else if showsNoResultsOnly {
            _ = add(height: m.pillHeight, width: m.noResultsPillWidth)
        }
        for _ in state.rootItems.indices {
            guard add(height: m.pillHeight, width: m.pillWidth) else { break }
        }
        return frames
    }

    /// Hit test. `dx` is the offset from the capsule's center line, `dy` the
    /// distance down from the capsule's top edge.
    func contains(dx: CGFloat, dy: CGFloat) -> Bool {
        let m = LiquidMetrics.self
        let point = CGPoint(x: dx, y: dy)
        let capsule = CGRect(x: -capsuleWidth / 2, y: 0, width: capsuleWidth, height: m.capsuleHeight)
        if Self.roundedRect(capsule, radius: m.capsuleRadius, contains: point) {
            return true
        }
        if isScreen {
            let width = PaletteTheme.panelWidth
            let card = CGRect(x: -width / 2, y: cardTop, width: width, height: cardHeight)
            return Self.roundedRect(card, radius: PaletteTheme.glassExpandedRadius, contains: point)
        }
        // Confirmation card is 380 pt wide; its height depends on the message.
        if showsConfirmation, abs(dx) <= 200, dy >= pillsTop - 4, dy <= pillsTop + 260 {
            return true
        }
        guard showsPills, listHeight > 0 else { return false }
        return abs(dx) <= pillHitWidth / 2
            && dy >= pillsTop - m.listVerticalBleed && dy <= pillsTop + listHeight + m.listVerticalBleed
    }

    /// Pure rounded-rect containment (no path allocation on mouse events).
    nonisolated static func roundedRect(_ rect: CGRect, radius: CGFloat, contains point: CGPoint) -> Bool {
        guard rect.contains(point) else { return false }
        let r = max(0, min(radius, rect.width / 2, rect.height / 2))
        guard r > 0 else { return true }
        let cx = min(max(point.x, rect.minX + r), rect.maxX - r)
        let cy = min(max(point.y, rect.minY + r), rect.maxY - r)
        let dx = point.x - cx
        let dy = point.y - cy
        return dx * dx + dy * dy <= r * r
    }
}

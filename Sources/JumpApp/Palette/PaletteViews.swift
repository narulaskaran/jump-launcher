import AppKit
import JumpCore
import SwiftUI

@MainActor
struct PaletteViewCallbacks {
    var onQueryChange: () -> Void
    var onActivate: () -> Void
    var onBack: () -> Void
    var onConfirm: () -> Void
    var onCancelConfirmation: () -> Void
    var onRunActionAt: (Int) -> Void
    var onRefocus: () -> Void
    var onSurfaceChanged: () -> Void = {}
}

/// Palette surface drawn inside the stationary transparent canvas.
///
/// AppKit never resizes the window; this view lays the bubbles out from the
/// top of the canvas and animates every size change itself.
///
/// - Liquid Glass ("Mix", `LiquidPalette.swift`): a capsule that hugs the
///   query, root results as separate glass pills below it, and sub-screens
///   as a card sharing the capsule's `GlassEffectContainer` so it morphs out
///   of the capsule.
/// - Minimal: one frosted card (search + list + footer) that grows downward.
@MainActor
struct PaletteRootContainerView: View {
    @Bindable var state: PaletteState
    var searchFields: SearchFieldRegistry
    var iconCache: IconCache
    var thumbnailPNG: @MainActor (UUID) -> Data?
    var callbacks: PaletteViewCallbacks
    @Namespace var selectionNamespace
    @Namespace var glassNamespace
    @Environment(\.colorScheme) var colorScheme
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    @Environment(\.accessibilityReduceTransparency) var reduceTransparency
    @Environment(\.colorSchemeContrast) var colorSchemeContrast

    var body: some View {
        surface
            .frame(width: PaletteTheme.panelWidth)
            .padding(.top, PaletteTheme.canvasTopInset)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .tint(PaletteTheme.accentSwiftUI)
            .onChange(of: PaletteTheme.style) {
                state.syncLiquidModelsNow()
                callbacks.onSurfaceChanged()
            }
    }

    @ViewBuilder
    private var surface: some View {
        switch PaletteTheme.style {
        case .liquidGlass: liquidSurface
        case .minimal: minimalSurface
        }
    }

    var surfaceAnimation: Animation? {
        reduceMotion ? nil : PaletteMotion.surface
    }

    var glassCardContent: some View {
        VStack(spacing: 0) {
            bodyContent
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            Rectangle()
                .fill(Color(nsColor: PaletteTheme.divider))
                .frame(height: 1)
                .padding(.horizontal, PaletteTheme.contentHorizontalPadding)
            footer
                .frame(height: PaletteChrome.footerHeight)
        }
        // Laid out once at the target height; only the outer frame springs,
        // so long lists (browse-all) never relayout on every animation frame.
        .frame(height: PaletteTheme.glassCardHeight(forPanelHeight: state.panelHeight), alignment: .top)
    }

    // MARK: Minimal card

    private var minimalSurface: some View {
        let expanded = state.prefersExpandedLayout
        let radius = PaletteTheme.minimalRadius
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let height = state.panelHeight
        return VStack(spacing: 0) {
            topBar
                .frame(height: PaletteTheme.searchBarHeight)
            if expanded {
                Rectangle()
                    .fill(Color(nsColor: PaletteTheme.divider))
                    .frame(height: 1)
                bodyContent
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                Rectangle()
                    .fill(Color(nsColor: PaletteTheme.divider))
                    .frame(height: 1)
                footer
                    .frame(height: PaletteChrome.footerHeight)
                    .background(Color(nsColor: PaletteTheme.badgeFill).opacity(0.7))
            }
        }
        // Fixed layout at the target height; the outer frame + clip springs.
        .frame(height: height, alignment: .top)
        .animation(surfaceAnimation) { $0.frame(height: height, alignment: .top) }
        .overlay(alignment: .bottomTrailing) {
            if state.isActionPanelOpen {
                ActionPanelOverlayView(state: state, onRun: callbacks.onRunActionAt)
                    .padding(.trailing, 12)
                    .padding(.bottom, PaletteChrome.footerHeight + 10)
                    .transition(PaletteTransitions.actionPanel)
            }
        }
        .overlay {
            if state.confirmationState != nil {
                Color.black.opacity(0.22)
                    .contentShape(Rectangle())
                    .onTapGesture(perform: callbacks.onCancelConfirmation)
                    .transition(.opacity)
            }
        }
        .overlay {
            if let pending = state.confirmationState {
                ConfirmationOverlayView(
                    pending: pending,
                    onConfirm: callbacks.onConfirm,
                    onCancel: callbacks.onCancelConfirmation
                )
                .transition(PaletteTransitions.confirmationCard)
            }
        }
        .clipShape(shape)
        .background { FrostedBackdrop(cornerRadius: radius) }
        .overlay {
            shape.strokeBorder(Color(nsColor: PaletteTheme.panelStroke), lineWidth: 1)
        }
        .background { BubbleShadow(shape: shape, dark: colorScheme == .dark) }
        .contentShape(shape)
        .animation(surfaceAnimation, value: expanded)
        .onChange(of: height) { callbacks.onSurfaceChanged() }
    }

    /// Root and sub-screens slide + fade inside the clipped panel: a pushed
    /// screen enters from the trailing edge, Root Search returns from leading.
    var bodyContent: some View {
        ZStack(alignment: .topLeading) {
            if let screen = state.activeScreen {
                screen.makeBodyView()
                    .id(ObjectIdentifier(screen as AnyObject))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .transition(PaletteTransitions.screen)
            } else {
                rootBody
                    .transition(PaletteTransitions.root)
            }
        }
        .clipped()
    }

    var topBar: some View {
        HStack(spacing: 12) {
            if state.activeScreen != nil {
                Button(action: callbacks.onBack) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(.secondary)
                        .frame(width: 26, height: 26)
                        .background(Circle().fill(Color(nsColor: PaletteTheme.keyCapFill)))
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help("Back")
                .accessibilityLabel("Back")
            }

            if let screen = state.activeScreen, screen.searchPlaceholder == nil {
                Text(screen.title)
                    .font(.system(size: 19, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Spacer(minLength: 0)
            } else {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(PaletteTheme.accentSwiftUI)
                    .frame(width: 22)
                    .accessibilityHidden(true)
                SearchField(
                    text: searchBinding,
                    placeholder: searchPlaceholder,
                    registry: searchFields,
                    onTextChange: { _ in
                        guard state.activeScreen == nil else { return }
                        callbacks.onQueryChange()
                    }
                )
                .id(state.activeScreen?.route.screenID ?? "root-search")
                .onAppear {
                    if state.activeScreen?.searchPlaceholder != nil { callbacks.onRefocus() }
                }
                .frame(height: 30)
                if state.activeScreen == nil && !state.prefersExpandedLayout {
                    // Accessory app with no Dock or menu bar icon: surface
                    // browse-all and the only route to Settings while idle.
                    HStack(spacing: 12) {
                        KeyHint(cap: "↓", label: "Browse", prominence: .quiet)
                        KeyHint(cap: "⌘,", label: "Settings", prominence: .quiet)
                    }
                    .fixedSize()
                    .transition(.opacity)
                }
            }
        }
        .padding(.horizontal, PaletteTheme.searchHorizontalPadding)
    }

    var searchPlaceholder: String {
        if let placeholder = state.activeScreen?.searchPlaceholder {
            return placeholder
        }
        return "Search apps, commands, scripts…"
    }

    var searchBinding: Binding<String> {
        if let screen = state.activeScreen, screen.searchPlaceholder != nil {
            return Binding(
                get: { state.activeScreen?.searchQuery ?? "" },
                set: { newValue in
                    guard let screen = state.activeScreen else { return }
                    screen.searchQuery = newValue
                }
            )
        }
        return $state.query
    }

    private var rootBody: some View {
        RootResultList(
            items: state.rootItems,
            selectedIndex: state.selectedIndex,
            inline: state.inlineResult,
            iconCache: iconCache,
            thumbnailPNG: thumbnailPNG,
            selectionNamespace: selectionNamespace,
            isInteractive: state.prefersExpandedLayout,
            onActivateInline: {
                guard !state.isActionPanelOpen, state.confirmationState == nil else { return }
                state.selectedIndex = -1
                callbacks.onActivate()
                callbacks.onRefocus()
            },
            onActivateIndex: { index in
                guard !state.isActionPanelOpen, state.confirmationState == nil else { return }
                PaletteMotion.animateSelection { state.selectedIndex = index }
                callbacks.onActivate()
                callbacks.onRefocus()
            }
        )
    }

    var footer: some View {
        HStack(spacing: 14) {
            HStack(spacing: 6) {
                Circle()
                    .fill(PaletteTheme.accentSwiftUI)
                    .frame(width: 6, height: 6)
                Text(statusText)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            if state.confirmationState == nil {
                if hasSelectableContent {
                    KeyHint(cap: "↵", label: returnHint)
                }
                if state.isActionPanelOpen || !state.currentActions().isEmpty {
                    KeyHint(cap: "⌘K", label: state.isActionPanelOpen ? "Close" : "Actions")
                }
            } else {
                KeyHint(cap: "↵", label: returnHint)
            }
            KeyHint(cap: "esc", label: escapeHint)
        }
        .padding(.horizontal, PaletteTheme.contentHorizontalPadding)
    }

    private var statusText: String {
        if state.confirmationState != nil { return "Confirm" }
        if state.isActionPanelOpen { return "Actions" }
        if let screen = state.activeScreen { return screen.title }
        let trimmed = state.query.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return state.isBrowseAllExpanded ? "Browsing \(state.rootItems.count) items" : "Jump"
        }
        if state.rootItems.isEmpty && state.inlineResult == nil { return "No results" }
        let count = state.rootItems.count + (state.inlineResult == nil ? 0 : 1)
        return count == 1 ? "1 result" : "\(count) results"
    }

    /// "Set Duration…" → "Duration"; "Configure…" → "Configure".
    static func tabHintLabel(for action: PaletteActionDescriptor) -> String {
        var label = action.title
        if label.hasSuffix("…") { label.removeLast() }
        if label.hasSuffix("...") { label.removeLast(3) }
        if label.hasPrefix("Set ") { label.removeFirst(4) }
        return label.isEmpty ? "Configure" : label
    }

    private var hasSelectableContent: Bool {
        if state.isActionPanelOpen || state.activeScreen != nil { return true }
        return !state.rootItems.isEmpty || state.inlineResult != nil
    }

    private var returnHint: String {
        if let pending = state.confirmationState { return pending.confirmLabel }
        if state.isActionPanelOpen { return "Run" }
        if let screen = state.activeScreen { return screen.primaryActionHint ?? "Open" }
        if state.selectedIndex == -1, state.inlineResult != nil { return "Copy" }
        guard state.rootItems.indices.contains(state.selectedIndex) else { return "Open" }
        return state.rootItems[state.selectedIndex].primaryVerb
    }

    private var escapeHint: String {
        if state.confirmationState != nil { return "Cancel" }
        if state.isActionPanelOpen { return "Close" }
        if state.activeScreen != nil { return "Back" }
        if !state.query.isEmpty { return "Clear" }
        return "Close"
    }
}

/// Root rows. Only the viewport plus a short overscan is realized — browse-all
/// is 100+ models, and a `LazyVStack` asked for its ideal height will measure
/// every child on the first layout pass (`layoutSubtreeIfNeeded` in the live QA).
@MainActor
private struct RootResultList: View {
    var items: [PaletteItem]
    var selectedIndex: Int
    var inline: InlineResult?
    var iconCache: IconCache
    var thumbnailPNG: @MainActor (UUID) -> Data?
    var selectionNamespace: Namespace.ID
    /// False while the card is collapsing, so a click on the exiting list can't fire.
    var isInteractive: Bool
    var onActivateInline: () -> Void
    var onActivateIndex: (Int) -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var listScrollOffset: CGFloat = 0
    @State private var listViewportHeight: CGFloat = 0

    private static let defaultVisibleRows = 9
    private static let overscan = 4

    var body: some View {
        let range = rowRange(offset: listScrollOffset, viewport: listViewportHeight)
        let stride = PaletteTheme.rowStride
        let mounted = VirtualRowWindow.mounted(range, in: items)
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: PaletteTheme.rowSpacing) {
                    if let inline {
                        InlineMathBannerView(
                            result: inline,
                            isSelected: selectedIndex == -1,
                            selectionNamespace: selectionNamespace
                        )
                        .id(PaletteChrome.inlineID)
                        .padding(.bottom, items.isEmpty ? 0 : 4)
                        .contentShape(RoundedRectangle(cornerRadius: PaletteTheme.rowCornerRadius, style: .continuous))
                        .onTapGesture {
                            guard isInteractive else { return }
                            onActivateInline()
                        }
                    }

                    if items.isEmpty {
                        if inline == nil {
                            VStack(spacing: 8) {
                                Image(systemName: "sparkle.magnifyingglass")
                                    .font(.system(size: 28, weight: .light))
                                    .foregroundStyle(PaletteTheme.accentSwiftUI.opacity(0.8))
                                Text("No results")
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(.primary)
                                Text("Try an app name, “clip”, or a sum like 24 * 18")
                                    .font(.system(size: 12))
                                    .foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity)
                            .frame(height: PaletteTheme.noResultsHeight)
                        }
                    } else {
                        // One child so the stack spacing doesn't open a gap inside the spacers.
                        VStack(spacing: 0) {
                            if range.lowerBound > 0 {
                                Color.clear
                                    .frame(height: CGFloat(range.lowerBound) * stride)
                                    .accessibilityHidden(true)
                                    .allowsHitTesting(false)
                            }
                            VStack(spacing: PaletteTheme.rowSpacing) {
                                ForEach(mounted) { row in
                                    PaletteRowView(
                                        item: items[row.index],
                                        isSelected: selectedIndex == row.index,
                                        isDark: colorScheme == .dark,
                                        iconCache: iconCache,
                                        thumbnailPNG: thumbnailPNG,
                                        selectionNamespace: selectionNamespace
                                    )
                                    .equatable()
                                    .contentShape(RoundedRectangle(cornerRadius: PaletteTheme.rowCornerRadius, style: .continuous))
                                    .onTapGesture {
                                        guard isInteractive else { return }
                                        onActivateIndex(row.index)
                                    }
                                }
                            }
                            let below = items.count - range.upperBound
                            if below > 0 {
                                Color.clear
                                    .frame(height: CGFloat(below) * stride)
                                    .accessibilityHidden(true)
                                    .allowsHitTesting(false)
                            }
                        }
                    }
                }
                .padding(.horizontal, PaletteTheme.rowHorizontalInset)
                .padding(.vertical, PaletteTheme.listVerticalPadding)
                // The surface spring morphs the card. Animating this stack with it
                // makes SwiftUI measure every row to interpolate the insert.
                .animation(nil, value: items.count)
            }
            .scrollBounceBehavior(.basedOnSize)
            .onScrollGeometryChange(for: VirtualRowWindow.Sample.self) { geo in
                VirtualRowWindow.Sample(offsetY: max(0, geo.contentOffset.y), height: geo.containerSize.height)
            } action: { _, sample in
                let projected = rowRange(offset: sample.offsetY, viewport: sample.height)
                let current = rowRange(offset: listScrollOffset, viewport: listViewportHeight)
                guard projected != current else { return }
                listScrollOffset = sample.offsetY
                listViewportHeight = sample.height
            }
            .onChange(of: selectedIndex) { _, index in
                guard isInteractive else { return }
                scrollSelection(index, proxy: proxy)
            }
            .onChange(of: items.first?.id) { _, _ in
                guard listScrollOffset != 0 else { return }
                listScrollOffset = 0
                guard isInteractive else { return }
                scrollSelection(selectedIndex, proxy: proxy)
            }
        }
    }

    /// Y of row 0 inside the scroll content (top padding, and the inline banner when present).
    private func rowsOrigin(hasInline: Bool) -> CGFloat {
        var origin = PaletteTheme.listVerticalPadding
        if hasInline && !items.isEmpty {
            origin += PaletteTheme.inlineResultHeight + 4 + PaletteTheme.rowSpacing
        } else if hasInline {
            origin += PaletteTheme.inlineResultHeight
        }
        return origin
    }

    private func rowRange(offset: CGFloat, viewport: CGFloat) -> Range<Int> {
        VirtualRowWindow.range(
            count: items.count,
            offset: offset,
            viewport: viewport,
            origin: rowsOrigin(hasInline: inline != nil),
            stride: PaletteTheme.rowStride,
            selectedIndex: selectedIndex,
            defaultVisible: Self.defaultVisibleRows,
            overscan: Self.overscan
        )
    }

    private func scrollSelection(_ index: Int, proxy: ScrollViewProxy) {
        if index == -1 {
            proxy.scrollTo(PaletteChrome.inlineID, anchor: .center)
            return
        }
        guard items.indices.contains(index) else { return }
        proxy.scrollTo(items[index].id, anchor: .center)
    }
}

/// Scroll-window virtualization shared by `RootResultList` and the Liquid
/// pill column: mount only the viewport plus `overscan` rows on each side
/// (and always the selected row), with fixed-stride spacers for the rest.
struct VirtualRowWindow {
    struct Sample: Equatable {
        var offsetY: CGFloat
        var height: CGFloat
    }

    struct Row: Identifiable {
        let index: Int
        let id: String
    }

    /// - Parameters:
    ///   - origin: Y of row 0 inside the scroll content.
    ///   - stride: Row height plus spacing.
    ///   - defaultVisible: Rows assumed visible before the first geometry sample.
    static func range(
        count: Int,
        offset: CGFloat,
        viewport: CGFloat,
        origin: CGFloat,
        stride: CGFloat,
        selectedIndex: Int,
        defaultVisible: Int,
        overscan: Int
    ) -> Range<Int> {
        guard count > 0, stride > 0 else { return 0..<0 }
        let visible = viewport > 1
            ? max(1, Int(ceil(viewport / stride)))
            : defaultVisible
        let maxMount = visible + overscan * 2
        let firstVisible = max(0, Int(floor((offset - origin) / stride)))
        var first = min(max(0, firstVisible - overscan), count)
        var end = min(count, first + maxMount)
        if (0..<count).contains(selectedIndex) {
            if selectedIndex < first {
                first = max(0, selectedIndex - overscan)
                end = min(count, first + maxMount)
            } else if selectedIndex >= end {
                end = min(count, selectedIndex + overscan + 1)
                first = max(0, end - maxMount)
            }
        }
        if first > end { first = end }
        return first..<end
    }

    static func mounted(_ range: Range<Int>, in items: [PaletteItem]) -> [Row] {
        var rows: [Row] = []
        rows.reserveCapacity(range.count)
        for index in range where items.indices.contains(index) {
            rows.append(Row(index: index, id: items[index].id))
        }
        return rows
    }
}

@MainActor
private struct InlineMathBannerView: View {
    var result: InlineResult
    var isSelected: Bool
    var selectionNamespace: Namespace.ID
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let accent = PaletteTheme.accentSwiftUI
        let dark = colorScheme == .dark
        HStack(spacing: 12) {
            AccentGlyphTile(symbol: "equal", size: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text(result.expression)
                    .font(.system(size: 14, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text("Calculator")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.tertiary)
            }
            Spacer(minLength: 12)
            Text(result.formattedValue)
                .font(.system(size: 26, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .textSelection(.disabled)
            KeyHint(cap: "↵", label: "Copy", prominence: isSelected ? .accent : .normal)
        }
        .padding(.leading, 10)
        .padding(.trailing, 12)
        .frame(height: PaletteTheme.inlineResultHeight)
        .background {
            let shape = RoundedRectangle(cornerRadius: PaletteTheme.rowCornerRadius, style: .continuous)
            ZStack {
                // Resting card; the gliding selection capsule lands on top.
                shape.fill(accent.opacity(dark ? 0.10 : 0.06))
                shape.strokeBorder(accent.opacity(dark ? 0.22 : 0.16), lineWidth: 1)
                PaletteSelectionBackground(isSelected: isSelected, namespace: selectionNamespace)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(result.expression) equals \(result.formattedValue)")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// What a row actually draws. Compared instead of `PaletteItem` so ↑/↓ does not
/// walk keywords and action arrays, and so `Equatable` stays nonisolated.
private struct PaletteRowSignature: Equatable, Sendable {
    var id: String
    var title: String
    var subtitle: String?
    var badge: String?
    var icon: ItemIcon
    var actionCount: Int
    var isSelected: Bool
    var isDark: Bool

    init(item: PaletteItem, isSelected: Bool, isDark: Bool) {
        id = item.id
        title = item.title
        subtitle = item.subtitle
        badge = item.badge
        icon = item.icon
        actionCount = item.actions.count
        self.isSelected = isSelected
        self.isDark = isDark
    }
}

@MainActor
private struct PaletteRowView: View, Equatable {
    var item: PaletteItem
    var isSelected: Bool
    var isDark: Bool
    nonisolated let signature: PaletteRowSignature
    var iconCache: IconCache
    var thumbnailPNG: @MainActor (UUID) -> Data?
    var selectionNamespace: Namespace.ID
    @State private var isHovered = false

    init(
        item: PaletteItem,
        isSelected: Bool,
        isDark: Bool,
        iconCache: IconCache,
        thumbnailPNG: @escaping @MainActor (UUID) -> Data?,
        selectionNamespace: Namespace.ID
    ) {
        self.item = item
        self.isSelected = isSelected
        self.isDark = isDark
        self.signature = PaletteRowSignature(item: item, isSelected: isSelected, isDark: isDark)
        self.iconCache = iconCache
        self.thumbnailPNG = thumbnailPNG
        self.selectionNamespace = selectionNamespace
    }

    nonisolated static func == (lhs: PaletteRowView, rhs: PaletteRowView) -> Bool {
        // Thumbnail pixels arrive after the row model. Always redraw those.
        if case .clipboardThumbnail = lhs.signature.icon { return false }
        if case .clipboardThumbnail = rhs.signature.icon { return false }
        return lhs.signature == rhs.signature
    }

    var body: some View {
        HStack(spacing: 12) {
            ItemIconView(icon: item.icon, iconCache: iconCache, thumbnailPNG: thumbnailPNG)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title)
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                if let subtitle = item.subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            if let badge = item.badge, !badge.isEmpty {
                StatusBadge(text: badge)
            }
            if isSelected, let tab = item.tabAction {
                KeyHint(cap: "⇥", label: PaletteRootContainerView.tabHintLabel(for: tab))
                    .transition(.opacity.combined(with: .scale(scale: 0.92, anchor: .trailing)))
            }
            Image(systemName: "return")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
                .opacity(isSelected ? 1 : 0)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, 10)
        // Fixed height so the row stack can place offscreen rows without measuring them.
        .frame(height: PaletteTheme.rowHeight)
        .background(PaletteSelectionBackground(isSelected: isSelected, isHovered: isHovered, namespace: selectionNamespace))
        .onHover { hovering in
            if isHovered != hovering { isHovered = hovering }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var accessibilityText: String {
        var parts = [item.title]
        if let subtitle = item.subtitle, !subtitle.isEmpty {
            parts.append(subtitle)
        }
        if let badge = item.badge, !badge.isEmpty {
            parts.append(badge)
        }
        return parts.joined(separator: ", ")
    }
}

/// Live status (Running, Caffeine time left). Accent-tinted with a dot so it
/// reads as "on" without competing with the selection wash.
@MainActor
struct StatusBadge: View {
    var text: String
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let accent = PaletteTheme.accentSwiftUI
        HStack(spacing: 5) {
            Circle()
                .fill(accent)
                .frame(width: 5, height: 5)
            Text(text)
                .font(.system(size: 11, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(.primary.opacity(0.85))
                .lineLimit(1)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(Capsule(style: .continuous).fill(accent.opacity(colorScheme == .dark ? 0.22 : 0.13)))
        .overlay(Capsule(style: .continuous).strokeBorder(accent.opacity(0.25), lineWidth: 0.5))
        .fixedSize()
    }
}

/// Rounded tile behind SF Symbols so symbol rows align with app icons.
@MainActor
struct AccentGlyphTile: View {
    var symbol: String
    var size: CGFloat = PaletteTheme.rowIconSize
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let accent = PaletteTheme.accentSwiftUI
        RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
            .fill(
                LinearGradient(
                    colors: [accent.opacity(colorScheme == .dark ? 0.34 : 0.20), accent.opacity(colorScheme == .dark ? 0.20 : 0.10)],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
            .overlay {
                RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                    .strokeBorder(accent.opacity(0.22), lineWidth: 0.5)
            }
            .overlay {
                Image(systemName: symbol)
                    .font(.system(size: size * 0.5, weight: .semibold))
                    .symbolRenderingMode(.monochrome)
                    .foregroundStyle(accent)
            }
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

@MainActor
struct ItemIconView: View, Equatable {
    var icon: ItemIcon
    var iconCache: IconCache
    var thumbnailPNG: @MainActor (UUID) -> Data?
    var size: CGFloat = PaletteTheme.rowIconSize
    var neutralSymbols: Bool = false

    nonisolated static func == (lhs: ItemIconView, rhs: ItemIconView) -> Bool {
        if case .clipboardThumbnail = lhs.icon { return false }
        if case .clipboardThumbnail = rhs.icon { return false }
        return lhs.icon == rhs.icon && lhs.size == rhs.size && lhs.neutralSymbols == rhs.neutralSymbols
    }

    var body: some View {
        iconImage
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }

    @ViewBuilder
    private var iconImage: some View {
        switch icon {
        case .sfSymbol(let name):
            if neutralSymbols {
                NeutralGlyphTile(symbol: name, size: size)
            } else {
                AccentGlyphTile(symbol: name, size: size)
            }
        case .appBundlePath(let path):
            // App icons carry ~10% transparent margin; scale up so the
            // visible squircle matches the 28 pt symbol tiles.
            Image(nsImage: iconCache.icon(forAppBundlePath: path))
                .resizable()
                .interpolation(.high)
                .frame(width: size * 8 / 7, height: size * 8 / 7)
        case .clipboardThumbnail(let id):
            if let image = iconCache.thumbnail(for: id, pngDataProvider: { thumbnailPNG(id) }) {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.medium)
                    .scaledToFill()
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            } else if neutralSymbols {
                NeutralGlyphTile(symbol: "photo", size: size)
            } else {
                AccentGlyphTile(symbol: "photo", size: size)
            }
        }
    }
}

@MainActor
struct ActionPanelOverlayView: View {
    @Bindable var state: PaletteState
    var onRun: (Int) -> Void
    @Namespace private var selectionNamespace
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        panel
    }

    private var panel: some View {
        let actions = state.filteredActions()
        return VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(PaletteTheme.accentSwiftUI)
                Text(state.actionFilter.isEmpty ? "Filter actions…" : state.actionFilter)
                    .font(.system(size: 13))
                    .foregroundStyle(state.actionFilter.isEmpty ? Color(nsColor: PaletteTheme.placeholderText) : Color.primary)
                    .lineLimit(1)
                Spacer(minLength: 0)
                Text("⌘K")
                    .font(.system(size: 10, weight: .semibold, design: .rounded))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 12)
            .frame(height: PaletteTheme.actionPanelHeaderHeight)

            Rectangle()
                .fill(Color(nsColor: PaletteTheme.divider))
                .frame(height: 1)

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 1) {
                        if actions.isEmpty {
                            Text("No matching actions")
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 12)
                        } else {
                            ForEach(Array(actions.enumerated()), id: \.element.id) { index, action in
                                ActionRowView(
                                    action: action,
                                    isSelected: state.actionSelectedIndex == index,
                                    selectionNamespace: selectionNamespace
                                )
                                .id(index)
                                .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                                .onTapGesture { onRun(index) }
                            }
                        }
                    }
                    .padding(5)
                }
                .frame(maxHeight: PaletteTheme.actionPanelMaxListHeight)
                .fixedSize(horizontal: false, vertical: true)
                .onChange(of: state.actionSelectedIndex) { _, index in
                    proxy.scrollTo(index, anchor: .center)
                }
            }
        }
        .frame(width: PaletteChrome.actionPanelWidth)
        .floatingCardChrome(cornerRadius: PaletteTheme.actionPanelCornerRadius, dark: colorScheme == .dark)
    }
}

@MainActor
private struct ActionRowView: View {
    var action: PaletteActionDescriptor
    var isSelected: Bool
    var selectionNamespace: Namespace.ID

    var body: some View {
        let destructive = action.role == .destructive
        HStack(spacing: 9) {
            if let symbol = action.icon {
                Image(systemName: symbol)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(destructive
                        ? Color(nsColor: PaletteTheme.destructive)
                        : (isSelected ? PaletteTheme.accentSwiftUI : Color.secondary))
                    .frame(width: 16)
            }
            Text(action.title)
                .font(.system(size: 13, weight: .medium))
                .lineLimit(1)
            Spacer(minLength: 8)
            if let hint = action.shortcutHint, !hint.isEmpty {
                KeyCap(text: hint == "Return" ? "↵" : hint)
            }
        }
        .foregroundStyle(destructive ? Color(nsColor: PaletteTheme.destructive) : Color.primary)
        .padding(.horizontal, 8)
        .frame(height: PaletteTheme.actionRowHeight)
        .background(PaletteSelectionBackground(isSelected: isSelected, cornerRadius: 9, namespace: selectionNamespace))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

@MainActor
struct ConfirmationOverlayView: View {
    var pending: PendingConfirmation
    var onConfirm: () -> Void
    var onCancel: () -> Void
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: isDestructive ? "exclamationmark.triangle.fill" : "questionmark.circle.fill")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(isDestructive ? Color(nsColor: PaletteTheme.destructive) : PaletteTheme.accentSwiftUI)
                Text(pending.title)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(pending.message)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Button("Cancel", action: onCancel)
                    .controlSize(.large)
                Spacer(minLength: 0)
                Button(pending.confirmLabel, role: isDestructive ? .destructive : nil, action: onConfirm)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .tint(isDestructive ? Color(nsColor: PaletteTheme.destructive) : PaletteTheme.accentSwiftUI)
            }
            .padding(.top, 4)
        }
        .padding(18)
        .frame(width: 380, alignment: .leading)
        .floatingCardChrome(cornerRadius: 18, dark: colorScheme == .dark)
    }

    private var isDestructive: Bool {
        let folded = pending.confirmLabel.folding(
            options: [.caseInsensitive, .diacriticInsensitive],
            locale: .current
        )
        return folded.contains("delete")
            || folded.contains("clear")
            || folded.contains("force")
            || folded.contains("quit")
            || folded.contains("reset")
    }
}

@MainActor
struct KeyCap: View {
    var text: String
    var tint: Color? = nil

    var body: some View {
        Text(verbatim: text)
            .font(.system(size: 10.5, weight: .semibold, design: .rounded))
            .foregroundStyle(tint ?? Color.secondary)
            .padding(.horizontal, 5)
            .frame(minWidth: 18, minHeight: 17)
            .background(
                RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                    .fill(tint.map { $0.opacity(0.16) } ?? Color(nsColor: PaletteTheme.keyCapFill))
            )
            .overlay {
                RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                    .strokeBorder(tint.map { $0.opacity(0.28) } ?? Color(nsColor: PaletteTheme.divider), lineWidth: 0.5)
            }
    }
}

@MainActor
struct KeyHint: View {
    enum Prominence { case quiet, normal, accent }

    var cap: String
    var label: String
    var prominence: Prominence = .normal

    var body: some View {
        HStack(spacing: 5) {
            KeyCap(text: cap, tint: prominence == .accent ? PaletteTheme.accentSwiftUI : nil)
            Text(label)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(prominence == .quiet ? Color.primary.opacity(0.85) : Color.secondary)
                .lineLimit(1)
        }
        .accessibilityElement(children: .combine)
    }
}

/// Selected = accent wash + specular accent rim. Hover = neutral wash.
///
/// With a `namespace`, the selected capsule is one matched-geometry view
/// shared by every row in that list, so ↑/↓ (animated by the controller via
/// `PaletteMotion.animateSelection`) glide one liquid pill between rows
/// instead of cross-fading two highlights. Query changes are not animated,
/// so the pill snaps to the top result while typing.
@MainActor
struct PaletteSelectionBackground: View {
    var isSelected: Bool
    var isHovered: Bool = false
    var cornerRadius: CGFloat = PaletteTheme.rowCornerRadius
    var namespace: Namespace.ID? = nil
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        ZStack {
            if isHovered && !isSelected {
                shape.fill(Color(nsColor: PaletteTheme.hoverFill))
            }
            if isSelected {
                if let namespace {
                    pill(shape).matchedGeometryEffect(id: "palette.selection", in: namespace)
                } else {
                    pill(shape)
                }
            }
        }
    }

    private func pill(_ shape: RoundedRectangle) -> some View {
        let dark = colorScheme == .dark
        return ZStack {
            shape.fill(PaletteTheme.selectionFill(dark: dark))
            shape.strokeBorder(PaletteTheme.selectionSpecular(dark: dark), lineWidth: 1)
        }
    }
}

/// Floating overlay card (⌘K actions, confirmation).
///
/// - Liquid Glass: a real `.glassEffect` bubble (rim, refraction, motion)
///   whose interior is backed by thick material, so rows stay crisp where it
///   floats over the results bubble in both Light and Dark. Plain glass over
///   glass would sample the rows beneath and lose contrast.
/// - Minimal: solid-backed thick material with a specular top rim.
private struct FloatingCardChrome: ViewModifier {
    var cornerRadius: CGFloat
    var dark: Bool

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        if PaletteTheme.isGlass {
            content
                .background(shape.fill(.thickMaterial))
                .background(shape.fill(Color(nsColor: .windowBackgroundColor).opacity(dark ? 0.55 : 0.6)))
                .overlay {
                    shape.strokeBorder(
                        LinearGradient(
                            colors: [Color.white.opacity(dark ? 0.22 : 0.70), Color.white.opacity(0)],
                            startPoint: .top,
                            endPoint: .center
                        ),
                        lineWidth: 1
                    )
                }
                .clipShape(shape)
                .paletteGlass(in: shape)
                .background { BubbleShadow(shape: shape, dark: dark, strength: 1.4) }
        } else {
            content
                .background(shape.fill(.thickMaterial))
                .overlay {
                    shape.strokeBorder(
                        LinearGradient(
                            colors: [
                                Color.white.opacity(dark ? 0.24 : 0.80),
                                Color(nsColor: PaletteTheme.panelStroke)
                            ],
                            startPoint: .top,
                            endPoint: .center
                        ),
                        lineWidth: 1
                    )
                }
                .clipShape(shape)
                .shadow(color: .black.opacity(dark ? 0.34 : 0.20), radius: 22, y: 10)
                .shadow(color: .black.opacity(0.08), radius: 2, y: 1)
        }
    }
}

extension View {
    /// `.glassEffect` for palette bubbles. QA snapshots skip the shader and
    /// let the renderer paint an approximated backdrop (see
    /// `PaletteTheme.approximatesGlassForSnapshots`).
    /// `approximation` is painted instead in QA snapshots for small glass
    /// controls the renderer does not know the geometry of (Caffeine pills).
    @ViewBuilder
    func paletteGlass(_ glass: Glass = .regular, in shape: some InsettableShape, approximation: Color? = nil) -> some View {
        if PaletteTheme.approximatesGlassForSnapshots {
            if let approximation {
                background(shape.fill(approximation))
                    .overlay(shape.strokeBorder(Color.white.opacity(0.3), lineWidth: 0.75))
            } else {
                self
            }
        } else {
            glassEffect(glass, in: shape)
        }
    }

    /// Glass shape in a `.background` layer (Liquid Mix pills and quiet surfaces).
    @ViewBuilder
    func paletteGlassBackground(_ glass: Glass = .regular, in shape: some InsettableShape) -> some View {
        background {
            Color.clear.paletteGlass(glass, in: shape)
        }
    }
}

extension View {
    func floatingCardChrome(cornerRadius: CGFloat, dark: Bool) -> some View {
        modifier(FloatingCardChrome(cornerRadius: cornerRadius, dark: dark))
    }
}

/// Soft lift shadow drawn only *outside* a bubble's shape.
///
/// The inside is punched out so a translucent glass or frosted bubble never
/// shows a dark shadow through itself. The panel routes clicks on the halo
/// to the window underneath.
struct BubbleShadow<S: Shape>: View {
    var shape: S
    var dark: Bool
    var strength: Double = 1

    var body: some View {
        shape
            .fill(Color.black)
            .shadow(color: .black.opacity((dark ? 0.42 : 0.18) * strength), radius: 26, y: 14)
            .shadow(color: .black.opacity((dark ? 0.22 : 0.08) * strength), radius: 3, y: 1)
            .mask {
                Rectangle()
                    .padding(-80)
                    .overlay(shape.fill(Color.black).blendMode(.destinationOut))
                    .compositingGroup()
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

extension BubbleShadow: Equatable where S == Capsule {
    nonisolated static func == (lhs: BubbleShadow<Capsule>, rhs: BubbleShadow<Capsule>) -> Bool {
        lhs.dark == rhs.dark && lhs.strength == rhs.strength && lhs.shape.style == rhs.shape.style
    }
}

@MainActor
enum PaletteTransitions {
    static let screen = AnyTransition.asymmetric(
        insertion: .offset(x: 36).combined(with: .opacity),
        removal: .offset(x: 36).combined(with: .opacity)
    )
    static let root = AnyTransition.asymmetric(
        insertion: .offset(x: -28).combined(with: .opacity),
        removal: .offset(x: -28).combined(with: .opacity)
    )
    /// ⌘K blooms out of the footer hint corner.
    static let actionPanel = AnyTransition.asymmetric(
        insertion: .offset(y: 8).combined(with: .opacity),
        removal: .offset(y: 6).combined(with: .opacity)
    )
    /// Results bubble condenses out of the search capsule: the glass shader
    /// does the liquid morph; this adds the slight downward settle.
    static let resultsBubble = AnyTransition.asymmetric(
        insertion: .opacity.combined(with: .offset(y: -8)),
        removal: .opacity.combined(with: .offset(y: -6))
    )
    static let confirmationCard = AnyTransition.asymmetric(
        insertion: .offset(y: -8).combined(with: .opacity),
        removal: .offset(y: -6).combined(with: .opacity)
    )
}

@MainActor
enum PaletteChrome {
    static let footerHeight: CGFloat = PaletteTheme.footerHeight
    static let actionPanelWidth: CGFloat = PaletteTheme.actionPanelWidth
    static let inlineID = "palette.inline"
}

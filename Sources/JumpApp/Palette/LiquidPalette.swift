import AppKit
import JumpCore
import Observation
import SwiftUI

// MARK: - Surface

extension PaletteRootContainerView {
    var liquidSurface: some View {
        LiquidRootSurfaceView(
            state: state,
            model: state.liquidSurface,
            searchFields: searchFields,
            iconCache: iconCache,
            thumbnailPNG: thumbnailPNG,
            callbacks: callbacks,
            glassNamespace: glassNamespace,
            topBar: { topBar },
            glassCardContent: { glassCardContent }
        )
    }
}

@MainActor
private struct LiquidRootSurfaceView<TopBar: View, CardContent: View>: View {
    var state: PaletteState
    var model: LiquidSurfaceModel
    var searchFields: SearchFieldRegistry
    var iconCache: IconCache
    var thumbnailPNG: @MainActor (UUID) -> Data?
    var callbacks: PaletteViewCallbacks
    var glassNamespace: Namespace.ID
    var topBar: () -> TopBar
    var glassCardContent: () -> CardContent

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let chrome = model.chrome
        let m = LiquidMetrics.self
        let pillsTop = m.capsuleHeight + m.capsuleToPills
        let surfaceAnim = reduceMotion ? nil : PaletteMotion.surface

        ZStack(alignment: .top) {
            if !chrome.isScreen && chrome.isPillPoolMounted {
                LiquidPillList(
                    model: model,
                    iconCache: iconCache,
                    thumbnailPNG: thumbnailPNG,
                    onActivateInline: {
                        guard !state.isActionPanelOpen, state.confirmationState == nil else { return }
                        state.selectedIndex = -1
                        callbacks.onActivate()
                        callbacks.onRefocus()
                    },
                    onActivateItem: { id, index in
                        guard !state.isActionPanelOpen, state.confirmationState == nil else { return }
                        // The row may have moved under the pointer (async remerge).
                        let items = state.rootItems
                        let resolved: Int? = items.indices.contains(index) && items[index].id == id
                            ? index
                            : items.firstIndex { $0.id == id }
                        guard let resolved else { return }
                        state.selectedIndex = resolved
                        callbacks.onActivate()
                        callbacks.onRefocus()
                    }
                )
                .padding(.top, pillsTop - m.listVerticalBleed)
                .transition(.opacity)
            }

            LiquidGlassStackView(
                state: state,
                model: model,
                searchFields: searchFields,
                iconCache: iconCache,
                thumbnailPNG: thumbnailPNG,
                callbacks: callbacks,
                glassNamespace: glassNamespace,
                topBar: topBar,
                glassCardContent: glassCardContent
            )

            if chrome.showsConfirmation, let pending = chrome.confirmation {
                ConfirmationOverlayView(
                    pending: pending,
                    onConfirm: callbacks.onConfirm,
                    onCancel: callbacks.onCancelConfirmation
                )
                .padding(.top, pillsTop)
                .transition(PaletteTransitions.confirmationCard)
            }
        }
        .frame(width: PaletteTheme.panelWidth, alignment: .top)
        .animation(surfaceAnim, value: chrome.isScreen)
        .animation(surfaceAnim, value: chrome.showsConfirmation)
    }
}

// MARK: - Capsule + sub-screen card

/// The capsule and the sub-screen card share one container so the
/// `glassEffectID`s morph the card out of the capsule. Only subscribes to
/// `LiquidScreenChromeModel`, so root typing / selection never re-evaluates
/// `GlassEffectContainer`'s body.
@MainActor
private struct LiquidGlassStackView<TopBar: View, CardContent: View>: View {
    var state: PaletteState
    var model: LiquidSurfaceModel
    var searchFields: SearchFieldRegistry
    var iconCache: IconCache
    var thumbnailPNG: @MainActor (UUID) -> Data?
    var callbacks: PaletteViewCallbacks
    var glassNamespace: Namespace.ID
    var topBar: () -> TopBar
    var glassCardContent: () -> CardContent

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let chrome = model.screenChrome
        let dark = colorScheme == .dark
        let m = LiquidMetrics.self
        let cardShape = RoundedRectangle(cornerRadius: PaletteTheme.glassExpandedRadius, style: .continuous)
        let cardTop = m.capsuleHeight + PaletteTheme.bubbleGap
        let surfaceAnim = reduceMotion ? nil : PaletteMotion.surface

        ZStack(alignment: .top) {
            // Pure Liquid Glass shapes in one GlassEffectContainer so the
            // capsule <-> sub-screen card morph via glassEffectID. Keeping
            // content in a sibling layer ABOVE GlassEffectContainer guarantees
            // content always composites on top of the glass layer AND avoids
            // routing sub-screen text/ScrollViews through .glassEffect's
            // CGDrawingLayer vibrancy rasterizer (~16 MB immortal glyph cache).
            GlassEffectContainer(spacing: PaletteTheme.glassContainerSpacing) {
                ZStack(alignment: .top) {
                    LiquidCapsuleGlassView(
                        isScreen: chrome.isScreen,
                        widthModel: model.capsuleWidth,
                        dark: dark,
                        glassNamespace: glassNamespace
                    )

                    if chrome.isScreen {
                        Color.clear
                            .frame(width: PaletteTheme.panelWidth)
                            .animation(surfaceAnim) { $0.frame(height: chrome.cardHeight, alignment: .top) }
                            .paletteGlass(
                                dark ? .regular.tint(Color.black.opacity(LiquidGlassTokens.subScreenDarkTintOpacity)) : .regular,
                                in: cardShape
                            )
                            .glassEffectID("results", in: glassNamespace)
                            .background { BubbleShadow(shape: cardShape, dark: dark) }
                            .padding(.top, cardTop)
                            .transition(PaletteTransitions.resultsBubble)
                    }
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)

            ZStack(alignment: .top) {
                LiquidCapsuleContentView(
                    isScreen: chrome.isScreen,
                    widthModel: model.capsuleWidth
                ) {
                    if chrome.isScreen {
                        topBar()
                    } else {
                        LiquidRootBarView(
                            state: state,
                            model: model,
                            searchFields: searchFields,
                            iconCache: iconCache,
                            thumbnailPNG: thumbnailPNG,
                            callbacks: callbacks
                        )
                    }
                }

                if chrome.isScreen {
                    glassCardContent()
                        .animation(surfaceAnim) { $0.frame(height: chrome.cardHeight, alignment: .top) }
                        .clipShape(cardShape)
                        .contentShape(cardShape)
                        .frame(width: PaletteTheme.panelWidth)
                        .padding(.top, cardTop)
                        .transition(PaletteTransitions.resultsBubble)
                }
            }
        }
        .frame(width: PaletteTheme.panelWidth, alignment: .top)
        // Overlays sit outside the container so their own glass never merges
        // into the card.
        .overlay(alignment: .bottomTrailing) {
            if chrome.showsScreenActions {
                ActionPanelOverlayView(state: state, onRun: callbacks.onRunActionAt)
                    .padding(.trailing, 12)
                    .padding(.bottom, PaletteChrome.footerHeight + 10)
                    .transition(PaletteTransitions.actionPanel)
            }
        }
        .overlay(alignment: .top) {
            if let pending = chrome.screenConfirmation {
                ZStack {
                    cardShape
                        .fill(Color.black.opacity(0.22))
                        .contentShape(cardShape)
                        .onTapGesture(perform: callbacks.onCancelConfirmation)
                        .transition(.opacity)
                    ConfirmationOverlayView(
                        pending: pending,
                        onConfirm: callbacks.onConfirm,
                        onCancel: callbacks.onCancelConfirmation
                    )
                    .transition(PaletteTransitions.confirmationCard)
                }
                .frame(width: PaletteTheme.panelWidth, height: chrome.cardHeight)
                .padding(.top, cardTop)
            }
        }
    }
}

@MainActor
private struct LiquidCapsuleGlassView: View {
    var isScreen: Bool
    var widthModel: LiquidCapsuleWidthModel
    var dark: Bool
    var glassNamespace: Namespace.ID

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let m = LiquidMetrics.self
        let width = isScreen ? PaletteTheme.panelWidth : widthModel.width
        let surfaceAnim = reduceMotion ? nil : PaletteMotion.surface
        let glass: Glass = (isScreen && dark)
            ? .regular.tint(Color.black.opacity(LiquidGlassTokens.subScreenDarkTintOpacity))
            : .regular
        Color.clear
            .frame(width: width, height: m.capsuleHeight)
            .paletteGlass(glass, in: Capsule())
            .glassEffectID("search", in: glassNamespace)
            .background { BubbleShadow(shape: Capsule(), dark: dark).equatable() }
            .animation(surfaceAnim, value: width)
    }
}

@MainActor
private struct LiquidCapsuleContentView<Content: View>: View {
    var isScreen: Bool
    var widthModel: LiquidCapsuleWidthModel
    let content: Content

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(
        isScreen: Bool,
        widthModel: LiquidCapsuleWidthModel,
        @ViewBuilder content: () -> Content
    ) {
        self.isScreen = isScreen
        self.widthModel = widthModel
        self.content = content()
    }

    var body: some View {
        let m = LiquidMetrics.self
        let width = isScreen ? PaletteTheme.panelWidth : widthModel.width
        let surfaceAnim = reduceMotion ? nil : PaletteMotion.surface
        content
            .frame(width: width, height: m.capsuleHeight)
            .contentShape(Capsule())
            .animation(surfaceAnim, value: width)
    }
}

@MainActor
private struct LiquidRootBarView: View {
    var state: PaletteState
    var model: LiquidSurfaceModel
    var searchFields: SearchFieldRegistry
    var iconCache: IconCache
    var thumbnailPNG: @MainActor (UUID) -> Data?
    var callbacks: PaletteViewCallbacks

    var body: some View {
        let bar = model.barLayout
        let m = LiquidMetrics.self
        HStack(spacing: 0) {
            LiquidLeadingIconView(
                model: model.leadingIcon,
                iconCache: iconCache,
                thumbnailPNG: thumbnailPNG
            )
            .equatable()
            .frame(width: m.leadingIconSize, height: m.leadingIconSize)
            .padding(.trailing, m.leadingIconGap)

            LiquidSearchFieldView(
                state: state,
                model: model.searchField,
                searchFields: searchFields,
                onQueryChange: callbacks.onQueryChange
            )
            .equatable()
            .overlay(alignment: .leading) {
                LiquidGhostView(model: model.ghost)
                    .equatable()
            }
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            .clipped()

            Color.clear
                .frame(width: bar.trailingGap, height: 1)
                .allowsHitTesting(false)
                .accessibilityHidden(true)

            LiquidTrailingView(
                state: state,
                model: model.trailing,
                onRunActionAt: callbacks.onRunActionAt
            )
            .equatable()
            .frame(width: bar.trailingWidth, alignment: .trailing)
            .clipped()
        }
        .padding(.horizontal, m.horizontalPadding)
    }
}

/// Static 3-layer leading icon (magnifier + alternating A/B raster slots) so
/// icon swaps animate with the droplet curve without `.id(...)` subgraph teardown,
/// and switching between item icons never touches the magnifier SF Symbol view.
@MainActor
private struct LiquidLeadingIconView: View, Equatable {
    let model: LiquidLeadingIconModel
    let iconCache: IconCache
    let thumbnailPNG: @MainActor (UUID) -> Data?

    nonisolated static func == (lhs: LiquidLeadingIconView, rhs: LiquidLeadingIconView) -> Bool {
        ObjectIdentifier(lhs.model) == ObjectIdentifier(rhs.model)
    }

    var body: some View {
        ZStack {
            LiquidLeadingMagnifierView(model: model.magnifier)
                .equatable()
            LiquidLeadingSlotsView(
                model: model.slots,
                iconCache: iconCache,
                thumbnailPNG: thumbnailPNG
            )
            .equatable()
        }
        .accessibilityHidden(true)
    }
}

@MainActor
private struct LiquidLeadingMagnifierView: View, Equatable {
    let model: LiquidLeadingMagnifierModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    nonisolated static func == (lhs: LiquidLeadingMagnifierView, rhs: LiquidLeadingMagnifierView) -> Bool {
        ObjectIdentifier(lhs.model) == ObjectIdentifier(rhs.model)
    }

    var body: some View {
        let showMag = model.isVisible
        let enterAnim: Animation? = reduceMotion ? nil : LiquidMotion.droplet
        let exitAnim: Animation? = reduceMotion ? nil : .easeOut(duration: 0.12)
        Image(systemName: "magnifyingglass")
            .font(.system(size: 17, weight: .semibold))
            .foregroundStyle(PaletteTheme.accentSwiftUI)
            .scaleEffect(showMag ? 1 : 0.7)
            .opacity(showMag ? 1 : 0)
            .animation(showMag ? enterAnim : exitAnim, value: showMag)
    }
}

@MainActor
private struct LiquidLeadingSlotsView: View, Equatable {
    let model: LiquidLeadingSlotsModel
    let iconCache: IconCache
    let thumbnailPNG: @MainActor (UUID) -> Data?

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    nonisolated static func == (lhs: LiquidLeadingSlotsView, rhs: LiquidLeadingSlotsView) -> Bool {
        ObjectIdentifier(lhs.model) == ObjectIdentifier(rhs.model)
    }

    var body: some View {
        let _ = model.iconVersion
        let dark = colorScheme == .dark
        let size = LiquidMetrics.leadingIconSize
        let slotAActive = model.activeSlot == 0
        let slotBActive = model.activeSlot == 1
        let enterAnim: Animation? = reduceMotion ? nil : LiquidMotion.droplet
        let exitAnim: Animation? = reduceMotion ? nil : .easeOut(duration: 0.12)

        ZStack {
            leadingSlotImage(for: model.slotAIcon, size: size, dark: dark)
                .scaleEffect(slotAActive ? 1 : 0.6)
                .opacity(slotAActive ? 1 : 0)
                .animation(slotAActive ? enterAnim : exitAnim, value: slotAActive)

            leadingSlotImage(for: model.slotBIcon, size: size, dark: dark)
                .scaleEffect(slotBActive ? 1 : 0.6)
                .opacity(slotBActive ? 1 : 0)
                .animation(slotBActive ? enterAnim : exitAnim, value: slotBActive)
        }
    }

    private func leadingSlotImage(for icon: LiquidLeadingIcon?, size: CGFloat, dark: Bool) -> some View {
        let resolved = resolveLeadingIcon(icon, size: size, dark: dark)
        return Image(nsImage: resolved.image)
            .resizable()
            .interpolation(.high)
            .frame(width: resolved.drawSize, height: resolved.drawSize)
    }

    private func resolveLeadingIcon(_ icon: LiquidLeadingIcon?, size: CGFloat, dark: Bool) -> (image: NSImage, drawSize: CGFloat, clipRadius: CGFloat) {
        switch icon {
        case .none, .magnifier:
            return (iconCache.emptyImage, size, 0)
        case .math:
            return (iconCache.glyphTile(symbol: "equal", size: size, dark: dark), size, 0)
        case .item(_, let itemIcon):
            return resolvePillIcon(itemIcon, size: size, dark: dark, iconCache: iconCache, thumbnailPNG: thumbnailPNG)
        }
    }
}

@MainActor
private struct LiquidSearchFieldView: View, Equatable {
    let state: PaletteState
    let model: LiquidSearchFieldModel
    let searchFields: SearchFieldRegistry
    let onQueryChange: () -> Void

    nonisolated static func == (lhs: LiquidSearchFieldView, rhs: LiquidSearchFieldView) -> Bool {
        ObjectIdentifier(lhs.model) == ObjectIdentifier(rhs.model)
            && ObjectIdentifier(lhs.state) == ObjectIdentifier(rhs.state)
    }

    var body: some View {
        LiquidSearchTextFieldHost(
            state: state,
            searchFields: searchFields,
            syncToken: model.syncToken,
            onQueryChange: onQueryChange
        )
        .equatable()
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: 30)
        .allowsHitTesting(model.allowsHitTesting)
    }
}

/// Equatable host for `SearchField.UnobservedRoot`: typing into the live
/// `NSTextField` never triggers a redundant SwiftUI `AppKitPlatformViewHost`
/// update pass.
@MainActor
private struct LiquidSearchTextFieldHost: View, Equatable {
    let state: PaletteState
    let searchFields: SearchFieldRegistry
    let syncToken: UInt64
    let onQueryChange: () -> Void

    nonisolated static func == (lhs: LiquidSearchTextFieldHost, rhs: LiquidSearchTextFieldHost) -> Bool {
        lhs.syncToken == rhs.syncToken
            && ObjectIdentifier(lhs.state) == ObjectIdentifier(rhs.state)
            && ObjectIdentifier(lhs.searchFields) == ObjectIdentifier(rhs.searchFields)
    }

    var body: some View {
        SearchField.UnobservedRoot(
            state: state,
            registry: searchFields,
            syncToken: syncToken,
            onTextChange: { _ in
                guard state.activeScreen == nil else { return }
                onQueryChange()
            }
        )
        .equatable()
        .id("root-search")
    }
}

@MainActor
private struct LiquidGhostView: View, Equatable {
    private static let ghostFont = Font(PaletteTheme.searchFont)
    let model: LiquidGhostModel

    nonisolated static func == (lhs: LiquidGhostView, rhs: LiquidGhostView) -> Bool {
        ObjectIdentifier(lhs.model) == ObjectIdentifier(rhs.model)
    }

    var body: some View {
        let _ = model.version
        Text(verbatim: model.text)
            .font(Self.ghostFont)
            .foregroundStyle(.tertiary)
            .lineLimit(1)
            .fixedSize()
            .padding(.leading, model.leadingOffset)
            .opacity(model.isVisible ? 1 : 0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

@MainActor
private struct LiquidTrailingView: View, Equatable {
    let state: PaletteState
    let model: LiquidTrailingModel
    let onRunActionAt: (Int) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    nonisolated static func == (lhs: LiquidTrailingView, rhs: LiquidTrailingView) -> Bool {
        ObjectIdentifier(lhs.model) == ObjectIdentifier(rhs.model)
            && ObjectIdentifier(lhs.state) == ObjectIdentifier(rhs.state)
    }

    var body: some View {
        let emphasized = reduceTransparency || colorSchemeContrast == .increased
        let hint = Color(nsColor: .secondaryLabelColor).opacity(emphasized ? 1 : 0.7)
        let surfaceAnim = reduceMotion ? nil : PaletteMotion.surface
        Group {
            switch model.mode {
            case .actions:
                LiquidActionChips(
                    state: state,
                    availableWidth: model.availableWidth,
                    naturalWidth: model.naturalWidth,
                    onRun: onRunActionAt
                )
                .transition(.opacity.combined(with: .offset(x: -12)))
            case .returnHint:
                Text(verbatim: "↩")
                    .font(Font(LiquidMetrics.hintFont))
                    .foregroundStyle(hint)
                    .fixedSize()
                    .transition(.opacity)
                    .accessibilityLabel("Return to open")
            case .restHints:
                HStack(spacing: LiquidMetrics.hintSpacing) {
                    Text(verbatim: "↓")
                        .accessibilityLabel("Down Arrow to browse")
                    Text(verbatim: "⌘,")
                        .accessibilityLabel("Command Comma for settings")
                }
                .font(Font(LiquidMetrics.hintFont))
                .foregroundStyle(hint)
                .fixedSize()
                .transition(.opacity)
                .help("↓ browse · ⌘, settings")
            case .none:
                EmptyView()
            }
        }
        .animation(surfaceAnim, value: model.mode)
    }
}

// MARK: - ⌘K chips

/// ⌘K actions laid inline in the capsule. ←/→ and ↑/↓ move, typing filters.
@MainActor
private struct LiquidActionChips: View {
    @Bindable var state: PaletteState
    var availableWidth: CGFloat
    var naturalWidth: CGFloat
    var onRun: (Int) -> Void
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let actions = state.filteredActions()
        let dark = colorScheme == .dark
        let m = LiquidMetrics.self
        let selection = reduceMotion ? nil : PaletteMotion.selection
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: m.chipSpacing) {
                    if !state.actionFilter.isEmpty {
                        Text(verbatim: state.actionFilter)
                            .font(Font(m.chipFont))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 9)
                            .frame(height: 26)
                            .overlay(alignment: .bottom) {
                                Capsule().fill(Color.primary.opacity(0.2)).frame(height: 1).padding(.horizontal, 9).offset(y: -3)
                            }
                            .accessibilityLabel("Filter: \(state.actionFilter)")
                    }
                    if actions.isEmpty {
                        Text(verbatim: "No matching actions")
                            .font(Font(m.chipFont))
                            .foregroundStyle(.tertiary)
                            .padding(.horizontal, m.chipHorizontalPadding)
                    }
                    ForEach(actions.indices, id: \.self) { index in
                        let action = actions[index]
                        let selected = index == state.actionSelectedIndex
                        let destructive = action.role == .destructive
                        Text(verbatim: action.title)
                            .font(Font(m.chipFont))
                            .lineLimit(1)
                            .fixedSize()
                            .foregroundStyle(
                                destructive
                                    ? Color(nsColor: PaletteTheme.destructive)
                                    : (selected ? Color.primary : Color.secondary)
                            )
                            .padding(.horizontal, m.chipHorizontalPadding)
                            .frame(height: 26)
                            .background {
                                if selected {
                                    // A small lens, not a button: soft wash plus a
                                    // top-lit rim that fades out before the sides,
                                    // so it never reads as divider lines.
                                    LiquidLens(dark: dark, strength: 0.9)
                                        .transition(.opacity)
                                }
                            }
                            .contentShape(Capsule())
                            .id(action.id)
                            .onTapGesture { onRun(index) }
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel(action.title)
                            .accessibilityAddTraits(selected ? [.isSelected, .isButton] : .isButton)
                            .accessibilityAction { onRun(index) }
                    }
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            .onChange(of: state.actionSelectedIndex) { _, index in
                guard naturalWidth > availableWidth + 1, actions.indices.contains(index) else { return }
                withAnimation(selection) {
                    proxy.scrollTo(actions[index].id, anchor: .center)
                }
            }
        }
        .animation(selection, value: state.actionSelectedIndex)
    }
}

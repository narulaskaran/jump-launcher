import AppKit
import JumpCore
import SwiftUI

@MainActor
func resolvePillIcon(
    _ icon: ItemIcon?,
    size: CGFloat,
    dark: Bool,
    iconCache: IconCache,
    thumbnailPNG: @MainActor (UUID) -> Data?
) -> (image: NSImage, drawSize: CGFloat, clipRadius: CGFloat) {
    guard let icon else {
        return (iconCache.emptyImage, size, 0)
    }
    switch icon {
    case .sfSymbol(let name):
        return (iconCache.glyphTile(symbol: name, size: size, dark: dark, tint: PaletteTheme.accent), size, 0)
    case .appBundlePath(let path):
        // App icons carry ~10% transparent margin; scale up so the visible squircle matches symbol tiles.
        return (iconCache.icon(forAppBundlePath: path, allowAsync: true), size * 8 / 7, 0)
    case .clipboardThumbnail(let id):
        if let thumb = iconCache.thumbnail(for: id, pngDataProvider: { thumbnailPNG(id) }) {
            return (thumb, size, 6)
        }
        return (iconCache.glyphTile(symbol: "photo", size: size, dark: dark), size, 0)
    }
}

// MARK: - Pills

/// Root results as separate glass pills backed by a fixed pool of reusable
/// slots (`LiquidSurfaceModel.slotCount`). The ScrollView stays at a constant
/// maximum viewport height (pointer hit-testing comes strictly from
/// `LiquidLayout.contains`), so typing/browse/collapse never resize the
/// underlying `NSScrollView`. Each slot observes only its own `@Observable`
/// model and renders its own `.paletteGlass`, so ↑/↓ invalidates just two pills.
@MainActor
struct LiquidPillList: View {
    var model: LiquidSurfaceModel
    var iconCache: IconCache
    var thumbnailPNG: @MainActor (UUID) -> Data?
    var onActivateInline: () -> Void
    var onActivateItem: (_ id: String, _ index: Int) -> Void

    @State private var scrollPosition = ScrollPosition(y: 0)

    var body: some View {
        let m = LiquidMetrics.self

        LiquidPillColumnChrome(visibility: model.listVisibility) {
            ScrollView(.vertical, showsIndicators: false) {
                ZStack(alignment: .top) {
                    LiquidScrollSpacerView(model: model.scrollContent)

                    LiquidInlinePillSlotView(
                        slot: model.inlineSlot,
                        onActivate: onActivateInline
                    )

                    LiquidNoResultsSlotView(model: model.noResults)

                    ForEach(model.slots) { slot in
                        LiquidPillSlotView(
                            slot: slot,
                            iconCache: iconCache,
                            thumbnailPNG: thumbnailPNG
                        )
                        .onTapGesture {
                            guard slot.placement.isActive, let item = slot.content.item else { return }
                            onActivateItem(item.id, slot.itemIndex)
                        }
                        .accessibilityAction {
                            guard slot.placement.isActive, let item = slot.content.item else { return }
                            onActivateItem(item.id, slot.itemIndex)
                        }
                    }
                }
                .padding(.horizontal, m.listBleed)
                .padding(.vertical, m.listVerticalBleed)
            }
            .scrollPosition($scrollPosition)
            .scrollBounceBehavior(.basedOnSize)
            .onScrollGeometryChange(for: CGFloat.self) { geo in
                max(0, geo.contentOffset.y)
            } action: { _, offsetY in
                model.updateScrollOffset(offsetY)
            }
            .frame(width: m.pillWidth + m.listBleed * 2, height: m.listViewportHeight)
            .mask { LiquidEdgeFadeMask(model: model.edgeFade) }
            .background {
                LiquidScrollBridgeView(command: model.scrollCommand, scrollPosition: $scrollPosition)
            }
        }
    }
}

/// Observes only `LiquidListVisibilityModel` so showing/hiding the pill column
/// never re-evaluates `ScrollView` or `ForEach(model.slots)`.
@MainActor
private struct LiquidPillColumnChrome<Content: View>: View {
    var visibility: LiquidListVisibilityModel
    let content: Content
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(visibility: LiquidListVisibilityModel, @ViewBuilder content: () -> Content) {
        self.visibility = visibility
        self.content = content()
    }

    var body: some View {
        content
            .scrollDisabled(!visibility.showsPills)
            .opacity(visibility.containerOpacity)
            .animation(
                reduceMotion ? nil : (visibility.containerOpacity == 0 ? .easeOut(duration: 0.12) : nil),
                value: visibility.containerOpacity
            )
            .allowsHitTesting(visibility.showsPills)
    }
}

@MainActor
private struct LiquidScrollSpacerView: View {
    var model: LiquidScrollContentModel

    var body: some View {
        Color.clear
            .frame(width: LiquidMetrics.pillWidth, height: model.height)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// Subscribes only to `LiquidScrollCommandModel.version` so scrolling programmatically
/// never forces `LiquidPillList.body` to observe selection or query changes.
@MainActor
private struct LiquidScrollBridgeView: View {
    var command: LiquidScrollCommandModel
    @Binding var scrollPosition: ScrollPosition

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onChange(of: command.version) { _, _ in
                scrollPosition.scrollTo(y: command.targetY)
            }
    }
}

/// Bottom edge fade while more pills remain below the viewport.
@MainActor
private struct LiquidEdgeFadeMask: View {
    var model: LiquidEdgeFadeModel

    var body: some View {
        VStack(spacing: 0) {
            Rectangle()
            LinearGradient(colors: [.black, model.active ? .clear : .black], startPoint: .top, endPoint: .bottom)
                .frame(height: LiquidMetrics.listBottomFadeHeight)
        }
    }
}

/// Liquid-specific curves. `droplet` is the mockup's overshoot curve
/// (cubic-bezier(.34,1.45,.5,1)) expressed as a spring: quick, with one
/// small rebound so pills and the leading icon feel poured, not slid.
@MainActor
enum LiquidMotion {
    static let droplet = Animation.spring(response: 0.4, dampingFraction: 0.7)
}

@MainActor
private struct LiquidPillSlotView: View {
    let slot: LiquidPillSlot
    let iconCache: IconCache
    let thumbnailPNG: @MainActor (UUID) -> Data?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let placement = slot.placement
        let active = placement.isActive
        let hiddenForDrip = placement.dripHidden && !reduceMotion && !PaletteTheme.approximatesGlassForSnapshots
        let dripAnimation: Animation? = {
            guard !reduceMotion, !placement.disableVisibilityAnimation, placement.useDripAnimation else { return nil }
            return LiquidMotion.droplet.delay(Double(placement.dripStep) * 0.036)
        }()
        let opacityAnimation: Animation? = {
            guard !reduceMotion, !placement.disableVisibilityAnimation else { return nil }
            if placement.useDripAnimation {
                return LiquidMotion.droplet.delay(Double(placement.dripStep) * 0.036)
            }
            return .easeOut(duration: 0.12)
        }()

        LiquidPillDimView(
            slot: slot,
            iconCache: iconCache,
            thumbnailPNG: thumbnailPNG
        )
        .equatable()
        .offset(y: hiddenForDrip ? -CGFloat(18 + placement.dripStep * 7) : 0)
        .animation(dripAnimation, value: placement.dripEpoch)
        .opacity(active && !hiddenForDrip ? 1 : 0)
        .animation(opacityAnimation, value: placement.visibilityEpoch)
        .offset(y: placement.yOffset)
        .animation(nil, value: placement.yOffset)
        .transaction(value: placement.scrollReuseEpoch) { transaction in
            // A recycled slot changes rows in one frame. Its old row's opacity
            // and selection styling must never animate on the incoming row.
            transaction.animation = nil
            transaction.disablesAnimations = true
        }
        .allowsHitTesting(active)
        .accessibilityHidden(!active)
    }
}

@MainActor
private struct LiquidPillDimView: View, Equatable {
    let slot: LiquidPillSlot
    let iconCache: IconCache
    let thumbnailPNG: @MainActor (UUID) -> Data?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    nonisolated static func == (lhs: LiquidPillDimView, rhs: LiquidPillDimView) -> Bool {
        ObjectIdentifier(lhs.slot) == ObjectIdentifier(rhs.slot)
    }

    var body: some View {
        let isDimmed = slot.dim.isDimmed
        LiquidPillGlassView(
            slot: slot,
            iconCache: iconCache,
            thumbnailPNG: thumbnailPNG
        )
        .equatable()
        .opacity(isDimmed ? 0.35 : 1)
        .animation(reduceMotion ? nil : PaletteMotion.overlay, value: isDimmed)
        .accessibilityHidden(isDimmed)
    }
}

@MainActor
private struct LiquidPillGlassView: View, Equatable {
    let slot: LiquidPillSlot
    let iconCache: IconCache
    let thumbnailPNG: @MainActor (UUID) -> Data?

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    nonisolated static func == (lhs: LiquidPillGlassView, rhs: LiquidPillGlassView) -> Bool {
        ObjectIdentifier(lhs.slot) == ObjectIdentifier(rhs.slot)
    }

    var body: some View {
        let dark = colorScheme == .dark
        let emphasized = reduceTransparency || contrast == .increased
        let lifted = slot.glass.isLifted

        // Keep the text/Canvas at 1:1 scale and swell only the glass capsule
        // background on selection. Animating `.scaleEffect` around a `Canvas`
        // or `Text` forces `RBInterpolatedDisplayListContents` -> `CGDrawingLayer`
        // to rasterize and cache a new CoreGraphics font strike per spring frame.
        LiquidPillCanvasView(
            content: slot.content,
            dark: dark,
            emphasized: emphasized,
            iconCache: iconCache,
            thumbnailPNG: thumbnailPNG
        )
        .equatable()
        .frame(width: LiquidMetrics.pillWidth, height: LiquidMetrics.pillHeight)
        .liquidSelection(isSelected: lifted, dark: dark, emphasized: emphasized)
        .contentShape(Capsule())
        .background {
            Color.clear
                .paletteGlass(LiquidPillHighlight.glass(isSelected: lifted, dark: dark, emphasized: emphasized), in: Capsule())
                .animation(nil, value: lifted)
                .scaleEffect(lifted ? LiquidMetrics.selectedPillScale : 1)
                .animation(reduceMotion ? nil : PaletteMotion.selection, value: lifted)
        }
        .accessibilityAddTraits(lifted ? [.isSelected, .isButton] : .isButton)
    }
}

/// Immediate-mode `Canvas` rendering of one pill's interior (icon, title,
/// optional subtitle, neutral badge, and `⇥` key hint) in a single AttributeGraph
/// node — eliminates `HStack` multi-pass layout negotiation, `DynamicContainerInfo`,
/// and per-row `Text` accessibility subtrees.
@MainActor
private struct LiquidPillCanvasView: View, Equatable {
    private static let titleFont = Font.system(size: 13.5, weight: .medium)
    private static let titleNSFont = NSFont.systemFont(ofSize: 13.5, weight: .medium)
    private static let subtitleFont = Font.system(size: 11.5)
    private static let badgeFont = Font.system(size: 11, weight: .medium).monospacedDigit()
    private static let badgeNSFont = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)
    private static let keyCapFont = Font.system(size: 10.5, weight: .semibold, design: .rounded)
    private static let keyLabelFont = Font.system(size: 11, weight: .medium)
    private static let keyLabelNSFont = NSFont.systemFont(ofSize: 11, weight: .medium)

    let content: LiquidPillContentModel
    let dark: Bool
    let emphasized: Bool
    let iconCache: IconCache
    let thumbnailPNG: @MainActor (UUID) -> Data?

    nonisolated static func == (lhs: LiquidPillCanvasView, rhs: LiquidPillCanvasView) -> Bool {
        ObjectIdentifier(lhs.content) == ObjectIdentifier(rhs.content)
            && lhs.dark == rhs.dark
            && lhs.emphasized == rhs.emphasized
    }

    var body: some View {
        let _ = content.version
        let item = content.item
        let subtitle = content.subtitle
        let badge = content.badge
        let tabHint = content.tabHint
        let resolvedIcon = resolvePillIcon(
            item?.icon,
            size: 26,
            dark: dark,
            iconCache: iconCache,
            thumbnailPNG: thumbnailPNG
        )
        let title = item?.title ?? ""
        // Short titles (≤ 28 chars) always fit inside the ~400–479 pt title column,
        // avoiding a redundant CoreText measurement pass on every newly revealed row.
        let needsTitleMeasure = title.count > 28
        let titleMeasuredWidth = needsTitleMeasure ? LiquidMetrics.textWidth(title, font: Self.titleNSFont) : 0
        let badgeMeasuredWidth = badge.map { LiquidMetrics.textWidth($0, font: Self.badgeNSFont) } ?? 0
        let tabLabelWidth = tabHint.map { LiquidMetrics.textWidth($0, font: Self.keyLabelNSFont) } ?? 0

        Canvas(opaque: false, colorMode: .nonLinear, rendersAsynchronously: false) { ctx, size in
            let midY = size.height / 2

            // 1. Leading icon (26 pt tile centered at x = 9 + 13 = 22)
            if item != nil {
                let drawSize = resolvedIcon.drawSize
                let iconRect = CGRect(
                    x: 22 - drawSize / 2,
                    y: midY - drawSize / 2,
                    width: drawSize,
                    height: drawSize
                )
                if resolvedIcon.clipRadius > 0 {
                    ctx.drawLayer { layer in
                        layer.clip(to: Path(roundedRect: iconRect, cornerRadius: resolvedIcon.clipRadius, style: .continuous))
                        layer.draw(Image(nsImage: resolvedIcon.image), in: iconRect)
                    }
                } else {
                    ctx.draw(Image(nsImage: resolvedIcon.image), in: iconRect)
                }
            }

            // 2. Trailing items laid out right-to-left from x = width - 16
            var rightX = size.width - 16

            if let tab = tabHint {
                let labelText = ctx.resolve(
                    Text(verbatim: tab).font(Self.keyLabelFont).foregroundStyle(.secondary)
                )
                let labelX = rightX - tabLabelWidth
                ctx.draw(labelText, at: CGPoint(x: labelX, y: midY), anchor: .leading)

                let capText = ctx.resolve(
                    Text(verbatim: "⇥").font(Self.keyCapFont).foregroundStyle(.secondary)
                )
                let capWidth: CGFloat = 19
                let capHeight: CGFloat = 17
                let capRect = CGRect(x: labelX - 5 - capWidth, y: midY - capHeight / 2, width: capWidth, height: capHeight)
                let capPath = Path(roundedRect: capRect, cornerRadius: 4.5, style: .continuous)
                ctx.fill(capPath, with: .color(Color(nsColor: PaletteTheme.keyCapFill)))
                ctx.stroke(capPath, with: .color(Color(nsColor: PaletteTheme.divider)), lineWidth: 0.5)
                ctx.draw(capText, at: CGPoint(x: capRect.midX, y: capRect.midY), anchor: .center)

                rightX = capRect.minX - 10
            }

            if let badge {
                let badgeText = ctx.resolve(
                    Text(verbatim: badge).font(Self.badgeFont).foregroundStyle(.secondary)
                )
                let pillWidth = badgeMeasuredWidth + 16
                let pillHeight: CGFloat = 20
                let pillRect = CGRect(x: rightX - pillWidth, y: midY - pillHeight / 2, width: pillWidth, height: pillHeight)
                let pillPath = Path(roundedRect: pillRect, cornerRadius: pillHeight / 2, style: .continuous)
                ctx.fill(pillPath, with: .color(Color.primary.opacity(dark ? 0.10 : 0.06)))
                ctx.draw(badgeText, at: CGPoint(x: pillRect.midX, y: pillRect.midY), anchor: .center)

                rightX = pillRect.minX - 10
            }

            if let subtitle {
                let maxSubWidth = min(200, max(0, rightX - 160))
                if maxSubWidth > 16 {
                    let subStyle: AnyShapeStyle = emphasized ? AnyShapeStyle(.secondary) : AnyShapeStyle(.tertiary)
                    let subText = ctx.resolve(
                        Text(verbatim: subtitle)
                            .font(Self.subtitleFont)
                            .foregroundStyle(subStyle)
                    )
                    let subSize = subText.measure(in: CGSize(width: maxSubWidth, height: 20))
                    let drawWidth = min(subSize.width, maxSubWidth)
                    let subRect = CGRect(x: rightX - drawWidth, y: midY - subSize.height / 2, width: drawWidth, height: subSize.height)
                    ctx.draw(subText, in: subRect)
                    rightX = subRect.minX - 10
                }
            }

            // 3. Title (x = 9 + 26 + 10 = 45 to rightX)
            if !title.isEmpty {
                let titleX: CGFloat = 45
                let maxTitleWidth = max(0, rightX - titleX)
                if maxTitleWidth > 8 {
                    let titleText = ctx.resolve(
                        Text(verbatim: title)
                            .font(Self.titleFont)
                            .foregroundStyle(.primary)
                    )
                    if !needsTitleMeasure || titleMeasuredWidth <= maxTitleWidth {
                        ctx.draw(titleText, at: CGPoint(x: titleX, y: midY), anchor: .leading)
                    } else {
                        let titleRect = CGRect(x: titleX, y: midY - 9, width: maxTitleWidth, height: 18)
                        ctx.draw(titleText, in: titleRect)
                    }
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel(for: item))
    }

    private func accessibilityLabel(for item: PaletteItem?) -> String {
        guard let item else { return "" }
        var result = item.title
        if let subtitle = item.subtitle, !subtitle.isEmpty {
            result += ", " + subtitle
        }
        if let badge = item.badge, !badge.isEmpty {
            result += ", " + badge
        }
        return result
    }
}

/// Neutral lift for the selected pill. On real glass the selection is a
/// tint *inside* the pill's own glass, so there is exactly one edge
/// (a separate wash layer drew a second contour at the capsule ends in live
/// QA). Dark mode lifts with a subtle white tint; light mode shades with a
/// subtle neutral dark tint so the glass rim stays crisp instead of washing
/// out into a white cutout. Offscreen snapshots have no glass, so they get
/// the lens wash instead. With Reduce Transparency or Increase Contrast the
/// selection also gets a crisp 1 pt border and a stronger fill.
@MainActor
private enum LiquidPillHighlight {
    static func glass(isSelected: Bool, dark: Bool, emphasized: Bool = false) -> Glass {
        guard isSelected else { return .regular }
        if dark {
            return .regular.tint(Color.white.opacity(
                emphasized ? LiquidGlassTokens.PillHighlight.darkEmphasized : LiquidGlassTokens.PillHighlight.darkNormal
            ))
        } else {
            return .regular.tint(Color.black.opacity(
                emphasized ? LiquidGlassTokens.PillHighlight.lightEmphasized : LiquidGlassTokens.PillHighlight.lightNormal
            ))
        }
    }
}

private extension View {
    /// Selection extras that are not part of the glass tint. Both branches
    /// are fixed for the process lifetime / accessibility setting, so view
    /// identity is stable while ↑/↓ moves the selection.
    @ViewBuilder
    func liquidSelection(isSelected: Bool, dark: Bool, emphasized: Bool) -> some View {
        let scale: CGFloat = isSelected ? LiquidMetrics.selectedPillScale : 1
        if PaletteTheme.approximatesGlassForSnapshots {
            background {
                LiquidLens(dark: dark, strength: 1, rim: false)
                    .scaleEffect(scale)
                    .opacity(isSelected ? 1 : 0)
            }
        } else if emphasized {
            background {
                Capsule(style: .continuous)
                    .fill(Color.primary.opacity(dark ? 0.16 : 0.10))
                    .scaleEffect(scale)
                    .opacity(isSelected ? 1 : 0)
            }
            .overlay {
                Capsule(style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.55), lineWidth: 1)
                    .scaleEffect(scale)
                    .opacity(isSelected ? 1 : 0)
            }
        } else {
            self
        }
    }
}

/// Neutral "lit glass" capsule used for every selection (pills and ⌘K chips).
/// Top-down wash (brighter at the top, like light caught in a droplet) and a
/// specular rim that is strongest on the top edge and fades along the sides.
/// No accent: selection stays neutral by design.
struct LiquidLens: View {
    var dark: Bool
    var strength: Double
    /// Pills sit on real glass that already draws a rim; a second hairline
    /// just inside it reads as a double edge (live QA). Chips have no glass
    /// of their own, so they keep the rim.
    var rim: Bool = true

    var body: some View {
        let t = LiquidGlassTokens.Lens.self
        let fillColors: [Color] = dark
            ? [Color.white.opacity(t.darkFillTop * strength), Color.white.opacity(t.darkFillBottom * strength)]
            : [Color.black.opacity(t.lightFillTop * strength), Color.black.opacity(t.lightFillBottom * strength)]
        let rimStops: [Gradient.Stop] = dark
            ? [
                .init(color: Color.white.opacity(t.darkRimTop * strength), location: 0),
                .init(color: Color.white.opacity(t.darkRimMid * strength), location: 0.55),
                .init(color: Color.white.opacity(t.darkRimBottom * strength), location: 1),
            ]
            : [
                .init(color: Color.black.opacity(t.lightRimTop * strength), location: 0),
                .init(color: Color.black.opacity(t.lightRimMid * strength), location: 0.55),
                .init(color: Color.black.opacity(t.lightRimBottom * strength), location: 1),
            ]
        Capsule(style: .continuous)
            .fill(LinearGradient(colors: fillColors, startPoint: .top, endPoint: .bottom))
            .overlay {
                if rim {
                    Capsule(style: .continuous)
                        .strokeBorder(
                            LinearGradient(stops: rimStops, startPoint: .top, endPoint: .bottom),
                            lineWidth: 0.75
                        )
                }
            }
    }
}

@MainActor
private struct LiquidInlinePillSlotView: View {
    var slot: LiquidInlinePillSlot
    var onActivate: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let dark = colorScheme == .dark
        let emphasized = reduceTransparency || contrast == .increased
        let active = slot.isActive
        let isSelected = slot.isSelected
        let isDimmed = slot.isDimmed
        let lifted = active && isSelected && !isDimmed
        let hiddenForDrip = slot.dripHidden && !reduceMotion && !PaletteTheme.approximatesGlassForSnapshots
        let visibilityAnimation: Animation? = {
            guard !reduceMotion, !slot.disableVisibilityAnimation else { return nil }
            return slot.useDripAnimation ? LiquidMotion.droplet : .easeOut(duration: 0.12)
        }()

        Group {
            if let result = slot.result {
                HStack(spacing: 12) {
                    NeutralGlyphTile(symbol: "equal", size: 28)
                    Text(verbatim: result.expression)
                        .font(.system(size: 13.5, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 12)
                    Text(verbatim: result.formattedValue)
                        .font(.system(size: 24, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                }
                .padding(.leading, 12)
                .padding(.trailing, 20)
                .frame(width: LiquidMetrics.pillWidth, height: LiquidMetrics.inlinePillHeight)
                .liquidSelection(isSelected: lifted, dark: dark, emphasized: emphasized)
                .contentShape(Capsule())
                .background {
                    Color.clear
                        .paletteGlass(LiquidPillHighlight.glass(isSelected: lifted, dark: dark, emphasized: emphasized), in: Capsule())
                        .animation(nil, value: lifted)
                        .scaleEffect(lifted ? LiquidMetrics.selectedPillScale : 1)
                        .animation(reduceMotion ? nil : PaletteMotion.selection, value: lifted)
                }
                .opacity(isDimmed ? 0.35 : 1)
                .animation(reduceMotion ? nil : PaletteMotion.overlay, value: isDimmed)
                .offset(y: hiddenForDrip ? -18 : 0)
                .opacity(active && !hiddenForDrip ? 1 : 0)
                .animation(visibilityAnimation, value: slot.visibilityEpoch)
                .allowsHitTesting(active)
                .onTapGesture { if slot.isActive { onActivate() } }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(result.expression) equals \(result.formattedValue)")
                .accessibilityAddTraits(isSelected ? [.isSelected, .isButton] : .isButton)
                .accessibilityAction { if slot.isActive { onActivate() } }
                .accessibilityHidden(!active || isDimmed)
            }
        }
    }
}

@MainActor
private struct LiquidNoResultsSlotView: View {
    var model: LiquidNoResultsModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if model.isVisible {
            Text(verbatim: "No results")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: LiquidMetrics.noResultsPillWidth, height: LiquidMetrics.pillHeight)
                .paletteGlassBackground(in: Capsule())
                .frame(maxWidth: .infinity)
                .transition(.opacity.animation(reduceMotion ? nil : .easeOut(duration: 0.12)))
                .accessibilityLabel("No results")
        }
    }
}

/// SF Symbol tile without accent: neutral glass-like square.
struct NeutralGlyphTile: View {
    var symbol: String
    var size: CGFloat
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let dark = colorScheme == .dark
        RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
            .fill(Color.primary.opacity(dark ? 0.14 : 0.08))
            .overlay {
                RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                    .strokeBorder(Color.white.opacity(dark ? 0.18 : 0.6), lineWidth: 0.5)
            }
            .overlay {
                Image(systemName: symbol)
                    .font(.system(size: size * 0.5, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

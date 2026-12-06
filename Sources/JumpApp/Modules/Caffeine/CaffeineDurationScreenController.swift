import AppKit
import Foundation
import JumpCore
import SwiftUI

/// Caffeine "Set Duration" sub-screen: type hours (or pick a preset pill),
/// Return starts Caffeine, Esc pops back to Root Search.
@MainActor
@Observable
final class CaffeineDurationScreenController: PaletteScreenController {
    struct Preset: Identifiable, Hashable {
        let label: String
        let input: String
        var id: String { label }
    }

    static let presets: [Preset] = [
        Preset(label: "0.5h", input: "0.5"),
        Preset(label: "1h", input: "1"),
        Preset(label: "2h", input: "2"),
        Preset(label: "4h", input: "4"),
        Preset(label: "∞", input: "∞"),
    ]

    private enum ActionID {
        static let start = "start"
        static let indefinite = "indefinite"
        static let off = "off"
    }

    let route: ModuleRoute
    let title = "Caffeine"
    let searchPlaceholder: String? = nil
    let primaryActionHint: String? = "Start"
    let preferredPanelHeight: CGFloat? = 360

    var searchQuery: String = ""
    var selectedIndex: Int = 0

    /// Raw hours text bound to the AppKit field.
    var input: String = ""
    /// Bumped to pull first responder back into the hours field.
    var focusRequest = 0
    /// Bumped on an invalid Return to play the shake.
    var shakeTrigger = 0
    /// After a failed submit, empty input shows the parser's reason instead of the hint.
    var attemptedSubmit = false

    @ObservationIgnored let powerManager: PowerAssertionManager

    init(route: ModuleRoute, powerManager: PowerAssertionManager) {
        self.route = route
        self.powerManager = powerManager
    }

    var parseResult: CaffeineDurationParser.ParseResult {
        CaffeineDurationParser.parseHours(input)
    }

    /// Preset whose value matches the typed input (typing "1" lights up `1h`).
    var selectedPresetIndex: Int? {
        let current = parseResult
        if case .invalid = current { return nil }
        return Self.presets.firstIndex { CaffeineDurationParser.parseHours($0.input) == current }
    }

    func selectPreset(_ index: Int) {
        guard Self.presets.indices.contains(index) else { return }
        input = Self.presets[index].input
        attemptedSubmit = false
        focusRequest &+= 1
    }

    // MARK: PaletteScreenController

    func actionsForSelectedRow() -> [PaletteActionDescriptor] {
        var actions = [
            PaletteActionDescriptor(id: ActionID.start, title: "Start Caffeine", icon: "cup.and.saucer.fill", shortcutHint: "Return"),
            PaletteActionDescriptor(id: ActionID.indefinite, title: "Keep Awake Indefinitely", icon: "infinity"),
        ]
        if powerManager.isActive {
            actions.append(PaletteActionDescriptor(id: ActionID.off, title: "Turn Off Caffeine", icon: "moon.zzz"))
        }
        return actions
    }

    func performSelectedPrimary(context: any PaletteContext) async -> ActionOutcome {
        submit()
    }

    func performAction(_ actionID: String, context: any PaletteContext) async -> ActionOutcome {
        switch actionID {
        case ActionID.start:
            return submit()
        case ActionID.indefinite:
            return start(duration: nil)
        case ActionID.off:
            powerManager.deactivate()
            return .toast("Caffeine Off", .success, dismiss: true)
        default:
            return .none
        }
    }

    func handleKeyEquivalent(_ event: NSEvent, context: any PaletteContext) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard flags.isDisjoint(with: [.command, .control, .option]) else { return false }
        switch event.keyCode {
        case 48: // Tab / Shift-Tab cycle presets and keep focus in the field.
            cyclePreset(forward: !flags.contains(.shift))
            return true
        case 123, 124: // ← / →: presets while the field is empty or holds a preset.
            guard !flags.contains(.shift), input.isEmpty || selectedPresetIndex != nil else { return false }
            cyclePreset(forward: event.keyCode == 124)
            return true
        default:
            return false
        }
    }

    func makeBodyView() -> AnyView {
        AnyView(CaffeineDurationBody(controller: self))
    }

    // MARK: Private

    private func cyclePreset(forward: Bool) {
        let count = Self.presets.count
        let next: Int
        if let current = selectedPresetIndex {
            next = (current + (forward ? 1 : -1) + count) % count
        } else {
            next = forward ? 0 : count - 1
        }
        selectPreset(next)
    }

    private func submit() -> ActionOutcome {
        switch parseResult {
        case .duration(let seconds, _):
            return start(duration: seconds)
        case .indefinite:
            return start(duration: nil)
        case .invalid:
            attemptedSubmit = true
            shakeTrigger &+= 1
            focusRequest &+= 1
            return .none
        }
    }

    private func start(duration: TimeInterval?) -> ActionOutcome {
        powerManager.activate(duration: duration)
        guard powerManager.isActive else {
            return .toast("Couldn't keep Mac awake", .error, dismiss: false)
        }
        if let duration {
            return .toast("Caffeine set for \(CaffeineDurationParser.formatDuration(seconds: duration))", .success, dismiss: true)
        }
        return .toast("Caffeine On · Indefinite", .success, dismiss: true)
    }
}

// MARK: - SwiftUI

private enum CaffeineMotion {
    static let pill = Animation.spring(response: 0.28, dampingFraction: 0.78)
    static let preview = Animation.snappy(duration: 0.22)
}

private struct CaffeineDurationBody: View {
    @Bindable var controller: CaffeineDurationScreenController
    @Environment(\.colorScheme) private var colorScheme
    @Namespace private var pillNamespace

    var body: some View {
        TimelineView(.everyMinute) { timeline in
            VStack(alignment: .leading, spacing: 14) {
                hero(now: timeline.date)
                inputCard(now: timeline.date)
                pills
                Spacer(minLength: 0)
                HStack(spacing: 14) {
                    KeyHint(cap: "← →", label: "Presets", prominence: .quiet)
                    KeyHint(cap: "⇥", label: "Next preset", prominence: .quiet)
                    Spacer(minLength: 0)
                    Text("Up to 168 hours")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Color(nsColor: PaletteTheme.tertiaryText))
                }
            }
            .padding(.horizontal, PaletteTheme.contentHorizontalPadding + 2)
            .padding(.top, 14)
            .padding(.bottom, 12)
        }
    }

    private var accent: Color { PaletteTheme.accentSwiftUI }
    private var dark: Bool { colorScheme == .dark }
    /// Amber leaning into the accent so the cup reads warm in every accent.
    private var warmAccent: Color { Color.orange.mix(with: accent, by: 0.3) }

    // MARK: Hero

    private func hero(now: Date) -> some View {
        let active = controller.powerManager.isActive
        return HStack(spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [warmAccent.opacity(dark ? 0.40 : 0.26), accent.opacity(dark ? 0.22 : 0.12)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .strokeBorder(
                        LinearGradient(
                            colors: [Color.white.opacity(dark ? 0.28 : 0.7), warmAccent.opacity(0.25)],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: 1
                    )
                Image(systemName: active ? "cup.and.heat.waves.fill" : "cup.and.saucer.fill")
                    .font(.system(size: 21, weight: .semibold))
                    .foregroundStyle(
                        LinearGradient(colors: [warmAccent, accent], startPoint: .topLeading, endPoint: .bottomTrailing)
                    )
                    .contentTransition(.symbolEffect(.replace))
            }
            .frame(width: 46, height: 46)
            .shadow(color: warmAccent.opacity(active ? 0.35 : 0.15), radius: 10, y: 3)
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 3) {
                Text("Keep Mac Awake")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.primary)
                Text("Prevents display and system sleep for as long as you choose.")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            statusPill(now: now)
        }
    }

    private func statusPill(now: Date) -> some View {
        let active = controller.powerManager.isActive
        let label: String
        if !active {
            label = "Off"
        } else if controller.powerManager.expiresAt == nil {
            label = "Active · Indefinite"
        } else {
            label = "Active · \(controller.powerManager.formattedRemaining(now: now)) left"
        }
        return HStack(spacing: 6) {
            Circle()
                .fill(active ? accent : Color.secondary.opacity(0.6))
                .frame(width: 6, height: 6)
                .shadow(color: active ? accent.opacity(0.8) : .clear, radius: 3)
            Text(label)
                .font(.system(size: 11.5, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(active ? Color.primary.opacity(0.9) : Color.secondary)
                .contentTransition(.numericText())
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(Capsule(style: .continuous).fill(active ? accent.opacity(dark ? 0.24 : 0.14) : Color(nsColor: PaletteTheme.keyCapFill)))
        .overlay(Capsule(style: .continuous).strokeBorder(active ? accent.opacity(0.3) : Color(nsColor: PaletteTheme.divider), lineWidth: 0.5))
        .fixedSize()
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Caffeine \(label)")
    }

    // MARK: Input

    private func inputCard(now: Date) -> some View {
        let preview = Preview(result: controller.parseResult, input: controller.input, attempted: controller.attemptedSubmit, now: now)
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: 10) {
                HoursTextField(text: $controller.input, focusRequest: controller.focusRequest) {
                    controller.attemptedSubmit = false
                }
                .frame(height: 46)
                Text("hours")
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 12)
                    .frame(height: 28)
                    .background(Capsule(style: .continuous).fill(Color(nsColor: PaletteTheme.keyCapFill)))
                    .overlay(Capsule(style: .continuous).strokeBorder(Color(nsColor: PaletteTheme.divider), lineWidth: 0.5))
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 6)

            Rectangle()
                .fill(Color(nsColor: PaletteTheme.divider))
                .frame(height: 1)
                .padding(.horizontal, 16)

            HStack(spacing: 8) {
                Image(systemName: preview.symbol)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(preview.tint(accent: accent))
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: 16)
                Text(preview.text)
                    .font(.system(size: 12.5, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(preview.kind == .invalid ? preview.tint(accent: accent) : (preview.kind == .hint ? Color.secondary : Color.primary.opacity(0.85)))
                    .lineLimit(1)
                    .contentTransition(.numericText())
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)
            .frame(height: 34)
            .animation(CaffeineMotion.preview, value: preview.text)
        }
        .background(shape.fill(dark ? Color.white.opacity(0.06) : Color.white.opacity(0.45)))
        .overlay(
            shape.strokeBorder(
                preview.kind == .invalid
                    ? Color(nsColor: PaletteTheme.destructive).opacity(0.45)
                    : accent.opacity(dark ? 0.45 : 0.38),
                lineWidth: 1
            )
        )
        .shadow(color: accent.opacity(preview.kind == .invalid ? 0 : (dark ? 0.22 : 0.14)), radius: 14, y: 4)
        .modifier(ShakeEffect(animatableData: CGFloat(controller.shakeTrigger)))
        .animation(.linear(duration: 0.34), value: controller.shakeTrigger)
        .animation(CaffeineMotion.preview, value: preview.kind)
    }

    // MARK: Pills

    @ViewBuilder
    private var pills: some View {
        if PaletteTheme.isGlass {
            glassPills
        } else {
            frostedPills
        }
    }

    /// Liquid Glass presets: standalone interactive glass capsules on top of
    /// the Caffeine card (outside the outer `GlassEffectContainer`, so
    /// `.background` glass stays strictly behind button labels while avoiding
    /// `CGDrawingLayer` vibrancy re-rasterization and nested container churn).
    private var glassPills: some View {
        let selected = controller.selectedPresetIndex
        return HStack(spacing: 8) {
            ForEach(Array(CaffeineDurationScreenController.presets.enumerated()), id: \.element.id) { index, preset in
                let isSelected = selected == index
                Button {
                    withAnimation(CaffeineMotion.pill) {
                        controller.selectPreset(index)
                    }
                } label: {
                    Text(preset.label)
                        .font(.system(size: preset.input == "∞" ? 15 : 13, weight: isSelected ? .bold : .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(Color.primary)
                        .frame(minWidth: 54)
                        .frame(height: 32)
                        .padding(.horizontal, 4)
                        .contentShape(Capsule())
                }
                .buttonStyle(PillPressStyle())
                .background {
                    Color.clear
                        .paletteGlass(
                            isSelected
                                ? .regular.tint(accent.opacity(dark ? 0.42 : 0.30)).interactive()
                                : .regular.interactive(),
                            in: Capsule(),
                            approximation: isSelected
                                ? accent.opacity(dark ? 0.42 : 0.26)
                                : Color(nsColor: PaletteTheme.keyCapFill)
                        )
                }
                .overlay {
                    if isSelected {
                        Capsule()
                            .strokeBorder(accent.opacity(dark ? 0.75 : 0.6), lineWidth: 1)
                            .allowsHitTesting(false)
                    }
                }
                .accessibilityLabel(preset.input == "∞" ? "Indefinite" : "\(preset.input) hours")
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
            Spacer(minLength: 0)
        }
        .animation(CaffeineMotion.pill, value: selected)
    }

    private var frostedPills: some View {
        let selected = controller.selectedPresetIndex
        return HStack(spacing: 8) {
            ForEach(Array(CaffeineDurationScreenController.presets.enumerated()), id: \.element.id) { index, preset in
                let isSelected = selected == index
                Button {
                    withAnimation(CaffeineMotion.pill) {
                        controller.selectPreset(index)
                    }
                } label: {
                    Text(preset.label)
                        .font(.system(size: preset.input == "∞" ? 15 : 13, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(isSelected ? Color.primary : Color.secondary)
                        .frame(minWidth: 54)
                        .frame(height: 32)
                        .padding(.horizontal, 4)
                        // Glow room: the selection halo draws inside this inset,
                        // so nothing is clipped at the pill's frame edges.
                        .padding(6)
                        .background {
                            ZStack {
                                Capsule()
                                    .fill(Color(nsColor: PaletteTheme.keyCapFill))
                                    .padding(6)
                                if isSelected {
                                    ZStack {
                                        Capsule()
                                            .fill(accent.opacity(dark ? 0.45 : 0.32))
                                            .padding(2)
                                            .blur(radius: 5)
                                        Capsule()
                                            .fill(dark ? Color.black.opacity(0.25) : Color.white.opacity(0.7))
                                            .padding(6)
                                        Capsule()
                                            .fill(accent.opacity(dark ? 0.36 : 0.22))
                                            .padding(6)
                                    }
                                    .matchedGeometryEffect(id: "caffeine.pill.selection", in: pillNamespace)
                                }
                                Capsule()
                                    .strokeBorder(
                                        isSelected
                                            ? AnyShapeStyle(accent.opacity(0.75))
                                            : AnyShapeStyle(LinearGradient(
                                                colors: [Color.white.opacity(dark ? 0.16 : 0.75), Color.white.opacity(0)],
                                                startPoint: .top,
                                                endPoint: .bottom
                                            )),
                                        lineWidth: 1
                                    )
                                    .padding(6)
                            }
                        }
                        .padding(-6)
                        .contentShape(Capsule())
                }
                .buttonStyle(PillPressStyle())
                .accessibilityLabel(preset.input == "∞" ? "Indefinite" : "\(preset.input) hours")
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
            Spacer(minLength: 0)
        }
        .animation(CaffeineMotion.pill, value: selected)
    }
}

// MARK: - Preview model

private struct Preview {
    enum Kind: Hashable { case hint, duration, indefinite, invalid }

    let kind: Kind
    let text: String

    init(result: CaffeineDurationParser.ParseResult, input: String, attempted: Bool, now: Date) {
        switch result {
        case .duration(let seconds, _):
            kind = .duration
            let end = now.addingTimeInterval(seconds)
            text = "Keeps Mac awake for \(CaffeineDurationParser.formatDuration(seconds: seconds)) — until \(Self.endLabel(end, now: now))"
        case .indefinite:
            kind = .indefinite
            text = "Keeps Mac awake indefinitely — until you turn it off"
        case .invalid(let reason):
            if input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !attempted {
                kind = .hint
                text = "Type a number of hours, or pick a preset"
            } else {
                kind = .invalid
                text = reason
            }
        }
    }

    var symbol: String {
        switch kind {
        case .hint: "keyboard"
        case .duration: "clock.badge.checkmark"
        case .indefinite: "infinity"
        case .invalid: "exclamationmark.circle.fill"
        }
    }

    func tint(accent: Color) -> Color {
        switch kind {
        case .hint: Color.secondary
        case .duration, .indefinite: accent
        case .invalid: Color(nsColor: .systemOrange)
        }
    }

    private static func endLabel(_ end: Date, now: Date) -> String {
        let time = end.formatted(date: .omitted, time: .shortened)
        let calendar = Calendar.current
        if calendar.isDate(end, inSameDayAs: now) { return time }
        if let tomorrow = calendar.date(byAdding: .day, value: 1, to: now), calendar.isDate(end, inSameDayAs: tomorrow) {
            return "tomorrow \(time)"
        }
        return "\(end.formatted(.dateTime.weekday(.abbreviated))) \(time)"
    }
}

// MARK: - Pieces

private struct PillPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.93 : 1)
            .animation(.spring(response: 0.22, dampingFraction: 0.7), value: configuration.isPressed)
    }
}

/// Horizontal damped shake; `animatableData` increments once per invalid submit.
private struct ShakeEffect: GeometryEffect {
    var animatableData: CGFloat

    func effectValue(size: CGSize) -> ProjectionTransform {
        let offset = sin(animatableData * .pi * 6) * 7 * (1 - (animatableData - animatableData.rounded(.down)))
        return ProjectionTransform(CGAffineTransform(translationX: offset, y: 0))
    }
}

/// Large rounded numeric hours field. AppKit-backed so it takes first
/// responder the moment the screen appears: type `2.5`, press Return.
private struct HoursTextField: NSViewRepresentable {
    @Binding var text: String
    var focusRequest: Int
    var onUserEdit: () -> Void

    func makeNSView(context: Context) -> AutoFocusTextField {
        let field = AutoFocusTextField(frame: .zero)
        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.usesSingleLineMode = true
        field.lineBreakMode = .byClipping
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.font = Self.font
        field.textColor = .labelColor
        field.placeholderAttributedString = NSAttributedString(
            string: "e.g. 1.5",
            attributes: [.font: Self.font, .foregroundColor: NSColor.tertiaryLabelColor]
        )
        field.stringValue = text
        field.delegate = context.coordinator
        field.setAccessibilityLabel("Hours")
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        context.coordinator.lastFocusRequest = focusRequest
        return field
    }

    func updateNSView(_ field: AutoFocusTextField, context: Context) {
        context.coordinator.parent = self
        if field.stringValue != text {
            SearchField.applyProgrammaticText(text, to: field)
        }
        if context.coordinator.lastFocusRequest != focusRequest {
            context.coordinator.lastFocusRequest = focusRequest
            DispatchQueue.main.async { [weak field] in
                field?.focusNow()
            }
        }
    }

    static func dismantleNSView(_ field: AutoFocusTextField, coordinator: Coordinator) {
        field.delegate = nil
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    private static let font: NSFont = {
        let base = NSFont.monospacedDigitSystemFont(ofSize: 32, weight: .semibold)
        guard let rounded = base.fontDescriptor.withDesign(.rounded) else { return base }
        return NSFont(descriptor: rounded, size: 32) ?? base
    }()

    @MainActor
    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: HoursTextField
        var lastFocusRequest = 0

        init(parent: HoursTextField) {
            self.parent = parent
        }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            let value = field.stringValue
            if parent.text != value {
                parent.text = value
                parent.onUserEdit()
            }
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            switch commandSelector {
            case #selector(NSResponder.insertNewline(_:)),
                 #selector(NSResponder.cancelOperation(_:)),
                 #selector(NSResponder.insertTab(_:)),
                 #selector(NSResponder.insertBacktab(_:)),
                 #selector(NSResponder.moveUp(_:)),
                 #selector(NSResponder.moveDown(_:)):
                // The palette key monitor already routed these.
                return true
            default:
                return false
            }
        }
    }
}

@MainActor
final class AutoFocusTextField: NSTextField {
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else { return }
        DispatchQueue.main.async { [weak self] in
            self?.focusNow()
        }
    }

    func focusNow() {
        guard let window, window.isVisible else { return }
        if window.firstResponder !== currentEditor() {
            window.makeFirstResponder(self)
        }
        if let editor = currentEditor() as? NSTextView {
            editor.insertionPointColor = PaletteTheme.accent
            let end = (stringValue as NSString).length
            editor.selectedRange = NSRange(location: end, length: 0)
        }
    }
}

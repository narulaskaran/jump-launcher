import AppKit
import SwiftUI

/// Holds the live search field so the palette can make it first responder
/// synchronously inside `show()`, before the next keystroke arrives.
@MainActor
final class SearchFieldRegistry {
    weak var activeTextField: NSTextField? {
        didSet {
            if activeTextField != nil, activeTextField !== oldValue {
                onActiveFieldAvailable?()
            }
        }
    }

    var onActiveFieldAvailable: (@MainActor () -> Void)?

    @discardableResult
    func focusActiveField(in window: NSWindow?) -> Bool {
        guard let field = activeTextField else { return false }
        guard let targetWindow = window ?? field.window else { return false }
        if targetWindow.firstResponder === field {
            return true
        }
        if let editor = field.currentEditor(), targetWindow.firstResponder === editor {
            return true
        }
        guard targetWindow.makeFirstResponder(field) else { return false }
        if let editor = field.currentEditor() as? NSTextView {
            let end = (editor.string as NSString).length
            editor.selectedRange = NSRange(location: end, length: 0)
        }
        return true
    }
}

/// Borderless AppKit search field. Arrow, Return, and Esc are left for the
/// palette's local key monitor; every other field-editor command stays here
/// so editing shortcuts keep working.
struct SearchField: NSViewRepresentable {
    @Binding var text: String
    var placeholder: String
    var registry: SearchFieldRegistry
    var paletteState: PaletteState? = nil
    var onTextChange: ((String) -> Void)? = nil

    func makeNSView(context: Context) -> PaletteSearchTextField {
        let field = PaletteSearchTextField(frame: .zero)
        field.font = PaletteTheme.searchFont
        field.textColor = PaletteTheme.primaryText
        field.placeholderString = placeholder
        field.stringValue = text
        field.delegate = context.coordinator
        context.coordinator.field = field
        registry.activeTextField = field
        return field
    }

    func updateNSView(_ field: PaletteSearchTextField, context: Context) {
        context.coordinator.text = $text
        context.coordinator.onTextChange = onTextChange
        context.coordinator.registry = registry
        context.coordinator.paletteState = paletteState
        if field.delegate !== context.coordinator {
            field.delegate = context.coordinator
        }
        if field.refusesFirstResponder {
            field.refusesFirstResponder = false
        }
        if field.font !== PaletteTheme.searchFont {
            field.font = PaletteTheme.searchFont
        }
        if field.placeholderString != placeholder {
            field.placeholderString = placeholder
        }
        // Never rewrite the editor mid-composition (IME marked text).
        let editor = field.currentEditor() as? NSTextView
        let composing = editor?.hasMarkedText() == true
        let needsTextSync = !composing && (field.stringValue != text || (editor != nil && editor?.string != text))
        if needsTextSync {
            context.coordinator.isProgrammaticUpdate = true
            Self.applyProgrammaticText(text, to: field)
            context.coordinator.isProgrammaticUpdate = false
            context.coordinator.publishEditorState(from: field)
        }
        if registry.activeTextField !== field {
            registry.activeTextField = field
        }
    }

    static func applyProgrammaticText(_ value: String, to field: NSTextField) {
        if field.stringValue != value {
            field.stringValue = value
        }
        if let editor = field.currentEditor() as? NSTextView {
            if editor.string != value {
                editor.string = value
            }
            let end = (value as NSString).length
            editor.selectedRange = NSRange(location: end, length: 0)
        }
    }

    static func dismantleNSView(_ nsView: PaletteSearchTextField, coordinator: Coordinator) {
        coordinator.removeSelectionObserver()
        if coordinator.registry.activeTextField === nsView {
            coordinator.registry.activeTextField = nil
        }
        nsView.delegate = nil
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(text: $text, onTextChange: onTextChange, registry: registry, paletteState: paletteState)
    }

    @MainActor
    final class Coordinator: NSObject, NSTextFieldDelegate {
        var text: Binding<String>
        var onTextChange: ((String) -> Void)?
        var registry: SearchFieldRegistry
        var paletteState: PaletteState?
        weak var field: NSTextField?
        var isProgrammaticUpdate = false
        private var selectionObserver: NSObjectProtocol?

        init(
            text: Binding<String>,
            onTextChange: ((String) -> Void)?,
            registry: SearchFieldRegistry,
            paletteState: PaletteState?
        ) {
            self.text = text
            self.onTextChange = onTextChange
            self.registry = registry
            self.paletteState = paletteState
        }

        func controlTextDidChange(_ notification: Notification) {
            guard !isProgrammaticUpdate,
                  let field = notification.object as? NSTextField
            else { return }
            let value = field.stringValue
            let apply = {
                if self.text.wrappedValue != value {
                    self.text.wrappedValue = value
                }
                self.onTextChange?(value)
                self.publishEditorState(from: field)
            }
            if let paletteState {
                paletteState.performBatch(apply)
            } else {
                apply()
            }
        }

        func controlTextDidBeginEditing(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            installSelectionObserver(on: field)
            publishEditorState(from: field)
        }

        func controlTextDidEndEditing(_ notification: Notification) {
            removeSelectionObserver()
            guard let field = notification.object as? NSTextField else { return }
            publishEditorState(from: field)
        }

        func installSelectionObserver(on field: NSTextField) {
            removeSelectionObserver()
            guard let textView = field.currentEditor() as? NSTextView else { return }
            selectionObserver = NotificationCenter.default.addObserver(
                forName: NSTextView.didChangeSelectionNotification,
                object: textView,
                queue: .main
            ) { [weak self, weak field] _ in
                MainActor.assumeIsolated {
                    guard let self, let field else { return }
                    self.publishEditorState(from: field)
                }
            }
        }

        func removeSelectionObserver() {
            if let selectionObserver {
                NotificationCenter.default.removeObserver(selectionObserver)
                self.selectionObserver = nil
            }
        }

        func publishEditorState(from field: NSTextField) {
            let editor = field.currentEditor() as? NSTextView
            let composing = editor?.hasMarkedText() == true
            let caretAtEnd: Bool
            if let editor {
                let length = (editor.string as NSString).length
                let range = editor.selectedRange
                caretAtEnd = range.length == 0 && range.location == length
            } else {
                caretAtEnd = true
            }
            if let paletteState {
                if paletteState.isComposingMarkedText != composing {
                    paletteState.isComposingMarkedText = composing
                }
                if paletteState.isCaretAtEnd != caretAtEnd {
                    paletteState.isCaretAtEnd = caretAtEnd
                }
            }
        }

        func control(
            _ control: NSControl,
            textView: NSTextView,
            doCommandBy commandSelector: Selector
        ) -> Bool {
            switch commandSelector {
            case #selector(NSResponder.moveUp(_:)),
                 #selector(NSResponder.moveDown(_:)),
                 #selector(NSResponder.insertNewline(_:)),
                 #selector(NSResponder.cancelOperation(_:)):
                // Claim the command so the field editor does not beep or move.
                // The local key monitor already saw the event.
                return true
            default:
                // Leave ⌘C, ⌘V, ⌘A, ⌘X, ⌘Z, horizontal arrows, and Option-Delete
                // to the field editor.
                return false
            }
        }
    }
    /// Root Liquid Glass search field that avoids SwiftUI `AppKitPlatformViewHost`
    /// `updateNSView` churn on keystrokes where `NSTextField` already holds `state.query`.
    /// Programmatic clears/edits sync via `syncToken` (or `SearchFieldRegistry`).
    struct UnobservedRoot: NSViewRepresentable, Equatable {
        let state: PaletteState
        let registry: SearchFieldRegistry
        let syncToken: UInt64
        let onTextChange: (String) -> Void

        nonisolated static func == (lhs: UnobservedRoot, rhs: UnobservedRoot) -> Bool {
            lhs.syncToken == rhs.syncToken
                && ObjectIdentifier(lhs.state) == ObjectIdentifier(rhs.state)
                && ObjectIdentifier(lhs.registry) == ObjectIdentifier(rhs.registry)
        }

        func makeNSView(context: Context) -> PaletteSearchTextField {
            let field = PaletteSearchTextField(frame: .zero)
            field.paletteState = state
            field.font = PaletteTheme.searchFont
            field.textColor = PaletteTheme.primaryText
            field.placeholderString = ""
            field.stringValue = state.currentQueryUnobserved
            field.delegate = context.coordinator
            context.coordinator.field = field
            registry.activeTextField = field
            return field
        }

        func updateNSView(_ field: PaletteSearchTextField, context: Context) {
            context.coordinator.onTextChange = onTextChange
            context.coordinator.registry = registry
            context.coordinator.paletteState = state
            if field.delegate !== context.coordinator {
                field.delegate = context.coordinator
            }
            if field.refusesFirstResponder {
                field.refusesFirstResponder = false
            }
            if field.font !== PaletteTheme.searchFont {
                field.font = PaletteTheme.searchFont
            }
            let target = state.currentQueryUnobserved
            let editor = field.currentEditor() as? NSTextView
            let composing = editor?.hasMarkedText() == true
            let needsTextSync = !composing && (field.stringValue != target || (editor != nil && editor?.string != target))
            if needsTextSync {
                context.coordinator.isProgrammaticUpdate = true
                SearchField.applyProgrammaticText(target, to: field)
                context.coordinator.isProgrammaticUpdate = false
                context.coordinator.publishEditorState(from: field)
            }
            if registry.activeTextField !== field {
                registry.activeTextField = field
            }
        }

        static func dismantleNSView(_ nsView: PaletteSearchTextField, coordinator: Coordinator) {
            SearchField.dismantleNSView(nsView, coordinator: coordinator)
        }

        func makeCoordinator() -> Coordinator {
            let binding = Binding<String>(
                get: { state.currentQueryUnobserved },
                set: { state.query = $0 }
            )
            return Coordinator(text: binding, onTextChange: onTextChange, registry: registry, paletteState: state)
        }
    }
}

@MainActor
final class PaletteSearchTextField: NSTextField {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        isBordered = false
        isBezeled = false
        drawsBackground = false
        isEditable = true
        isSelectable = true
        focusRingType = .none
        font = PaletteTheme.searchFont
        textColor = PaletteTheme.primaryText
        maximumNumberOfLines = 1
        lineBreakMode = .byClipping
        refusesFirstResponder = false
        if let cell = cell as? NSTextFieldCell {
            cell.isScrollable = true
            cell.wraps = false
            cell.isEditable = true
            cell.isSelectable = true
            cell.sendsActionOnEndEditing = false
            cell.focusRingType = .none
            cell.usesSingleLineMode = true
            cell.lineBreakMode = .byClipping
            cell.font = PaletteTheme.searchFont
        }
        setContentHuggingPriority(.defaultLow, for: .horizontal)
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        // The Liquid Glass bead has no placeholder; give VoiceOver a name.
        setAccessibilityLabel("Search")
    }

    required init?(coder: NSCoder) {
        fatalError("PaletteSearchTextField is created in code")
    }

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        guard accepted, let editor = currentEditor() as? NSTextView else { return accepted }
        // Single-line field editor: opt into TextKit 1 to avoid TextKit 2's
        // NSTextViewportLayoutController adding/removing fragment subviews on every keystroke.
        _ = editor.layoutManager
        editor.font = PaletteTheme.searchFont
        editor.textColor = PaletteTheme.primaryText
        editor.insertionPointColor = PaletteTheme.accent
        editor.drawsBackground = false
        editor.isRichText = false
        editor.importsGraphics = false
        editor.usesFindPanel = false
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.isAutomaticDataDetectionEnabled = false
        editor.isAutomaticLinkDetectionEnabled = false
        editor.isAutomaticTextReplacementEnabled = false
        editor.isAutomaticSpellingCorrectionEnabled = false
        editor.isContinuousSpellCheckingEnabled = false
        editor.isGrammarCheckingEnabled = false
        editor.smartInsertDeleteEnabled = false
        return true
    }

    weak var paletteState: PaletteState?

    override func accessibilityValue() -> String? {
        guard let state = paletteState else { return super.accessibilityValue() }
        if let completion = state.liquidAccessibilityCompletion {
            return "\(state.currentQueryUnobserved), completes to \(completion)"
        }
        return super.accessibilityValue()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        textColor = PaletteTheme.primaryText
        (currentEditor() as? NSTextView)?.insertionPointColor = PaletteTheme.accent
    }
}
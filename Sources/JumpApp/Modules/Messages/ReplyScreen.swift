import AppKit
import JumpCore
import SwiftUI

@MainActor @Observable
final class ReplyScreen: PaletteScreenController {
    let route: ModuleRoute
    let session: MessageSession
    let chat: Conversation
    weak var context: (any PaletteContext)?
    var title: String { chat.title }
    var primaryActionHint: String? { "Send" }
    var preferredPanelHeight: CGFloat? { expanded ? PaletteTheme.expandedHeight : 276 }
    var searchQuery = ""
    var selectedIndex = 0
    var expanded = false
    var lines: [ChatLine] = []
    var draft: String {
        get { session.drafts[chat.id] ?? "" }
        set { if session.active { session.drafts[chat.id] = newValue } }
    }
    var focusRequest = 0
    var status = ""
    var readFailed = false
    var dismissed = false
    var sending: Bool { session.pending[chat.id] != nil }
    var needsRetry: Bool { session.uncertain[chat.id] == draft }
    var canSend: Bool {
        session.active && !dismissed && !sending && !readFailed && !needsRetry &&
        session.automationReady && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
    typealias Send = @Sendable (any MessageReading, String, String) async throws -> Void
    private let deliver: Send

    init(route: ModuleRoute, session: MessageSession, chat: Conversation, context: (any PaletteContext)?,
         deliver: Send? = nil) {
        self.route = route
        self.session = session
        self.chat = chat
        self.context = context
        self.deliver = deliver ?? session.deliver
    }

    func expand() {
        guard !expanded, !dismissed else { return }
        expanded = true
        context?.screenHeightChanged()
    }

    func refresh() async {
        do {
            let current = try await session.store.lines(chat.id)
            guard !dismissed, session.active, !Task.isCancelled else { return }
            if current != lines { lines = current }
            readFailed = false
        } catch {
            if !Task.isCancelled { readFailed = true }
        }
    }

    func send() async {
        guard canSend else { return }
        let text = draft
        let task = Task { [store = session.store, guid = chat.id, deliver] in
            try Task.checkCancellation()
            try await deliver(store, guid, text)
        }
        session.pending[chat.id] = task
        status = "Sending…"
        defer {
            session.pending[chat.id] = nil
            focusRequest += 1
        }
        do {
            try await task.value
            guard session.active else { return }
            if draft == text { draft = "" }
            status = ""
            if !dismissed { await refresh() }
        } catch MessageError.automation {
            session.recordPermission(false)
            status = ""
        } catch {
            guard session.active else { return }
            session.uncertain[chat.id] = text
            status = ""
        }
    }

    func handleKeyEquivalent(_ event: NSEvent, context: any PaletteContext) -> Bool {
        guard event.keyCode == 36 || event.keyCode == 76,
              event.modifierFlags.intersection([.shift, .control, .command, .option]) == .shift,
              let editor = event.window?.firstResponder as? NSTextView else { return false }
        editor.insertText("\n", replacementRange: editor.selectedRange())
        return true
    }

    func performSelectedPrimary(context: any PaletteContext) async -> ActionOutcome {
        await send()
        return .none
    }
    func performAction(_ actionID: String, context: any PaletteContext) async -> ActionOutcome { .none }
    func onDismiss() { dismissed = true }
    func makeBodyView() -> AnyView { AnyView(ReplyBody(model: self)) }
}

private struct ReplyBody: View {
    @Bindable var model: ReplyScreen
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 8) {
            HStack {
                Image(systemName: model.chat.group ? "person.2.fill" : "message.fill")
                    .foregroundStyle(.secondary)
                if let name = model.chat.contactName {
                    Text(verbatim: name).foregroundStyle(.primary).lineLimit(1)
                        .layoutPriority(1)
                }
                Text(verbatim: model.chat.detail).lineLimit(1).truncationMode(.middle)
                Spacer()
                if !model.expanded {
                    Button("Expand", systemImage: "arrow.up.left.and.arrow.down.right") {
                        model.expand()
                        focused = true
                    }.buttonStyle(.plain)
                }
            }.font(.callout).foregroundStyle(.secondary)
            transcript
            if model.readFailed {
                Text("Can’t refresh this conversation. Sending paused.").foregroundStyle(.orange)
            } else if !model.session.automationReady {
                Text("Go back and select Allow Replies to send.").foregroundStyle(.secondary)
            } else if model.needsRetry {
                HStack {
                    Text("Unconfirmed. Check Messages before retrying.")
                    Button("Send Again") {
                        model.session.uncertain[model.chat.id] = nil
                        Task { await model.send() }
                    }.controlSize(.small)
                }.font(.callout)
            } else if !model.status.isEmpty {
                Text(model.status).font(.callout).foregroundStyle(.secondary)
            }
            HStack(alignment: .bottom, spacing: 8) {
                TextField("iMessage", text: $model.draft, axis: .vertical)
                    .textFieldStyle(.plain).font(.system(size: 16))
                    .lineLimit(1...5).focused($focused)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                        if height > 28 { model.expand() }
                    }
                    .padding(.vertical, 5)
                Button {
                    Task { await model.send() }
                } label: {
                    Image(systemName: "arrow.up.circle.fill").font(.system(size: 28))
                        .foregroundStyle(model.canSend ? Color.blue : Color.secondary.opacity(0.5))
                }
                .buttonStyle(.plain).disabled(!model.canSend).accessibilityLabel("Send")
            }
            .padding(.leading, 14).padding(.trailing, 5).padding(.vertical, 4)
            .background(.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 20))
            .overlay(RoundedRectangle(cornerRadius: 20).stroke(focused ? Color.blue.opacity(0.65) : .secondary.opacity(0.4)))
        }
        .padding(.horizontal, 18).padding(.vertical, 10)
        .onChange(of: model.focusRequest) { focused = true }
        .task {
            focused = true
            while !Task.isCancelled && !model.dismissed && model.session.active {
                await model.refresh()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private var transcript: some View {
        ScrollViewReader { reader in
            ScrollView {
                LazyVStack(spacing: 5) {
                    ForEach(model.lines.suffix(model.expanded ? 60 : 2)) { line in
                        VStack(alignment: line.mine ? .trailing : .leading, spacing: 2) {
                            if model.chat.group && !line.mine {
                                Text(verbatim: line.sender).font(.caption).foregroundStyle(.secondary)
                            }
                            Text(verbatim: line.text)
                                .font(.system(size: 15))
                                .foregroundStyle(line.mine ? Color.white : .primary)
                                .lineLimit(model.expanded ? nil : 2)
                                .padding(.horizontal, 13).padding(.vertical, 6)
                                .background(line.mine ? Color.blue : .secondary.opacity(0.17),
                                            in: RoundedRectangle(cornerRadius: 17))
                            if line.failed && line.mine { Text("Not delivered").font(.caption).foregroundStyle(.red) }
                        }
                        .frame(maxWidth: 475, alignment: line.mine ? .trailing : .leading)
                        .frame(maxWidth: .infinity, alignment: line.mine ? .trailing : .leading)
                        .id(line.id)
                    }
                }
            }
            .defaultScrollAnchor(.bottom)
            .onChange(of: model.lines.last?.id) { _, id in
                if let id { reader.scrollTo(id, anchor: .bottom) }
            }
        }
    }
}

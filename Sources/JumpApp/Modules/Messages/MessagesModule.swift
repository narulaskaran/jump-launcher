import AppKit
import Contacts
import JumpCore
import SwiftUI

@MainActor
final class MessagesModule: JumpModule {
    static let bundleID = MessageSender.bundleID
    let id = "messages"
    let displayName = "Messages Quick Reply"
    let requiredPermissions: [PermissionKind] = [.fullDiskAccess, .automation]
    var isEnabled = false
    var onAvailability: ((Bool) -> Void)?
    private var session: MessageSession?
    var makeSession: () -> MessageSession = { MessageSession() }

    func start() async { onAvailability?(true) }
    func stop() async {
        onAvailability?(false)
        handlePaletteDidHide()
    }
    func handlePaletteDidHide() {
        session?.invalidate()
        session = nil
    }

    // The application result owns the shortcut and keeps its native Return action.
    func rootItems(for query: String) -> [PaletteItem] { [] }
    func perform(actionID: String, itemID: String, context: any PaletteContext) async -> ActionOutcome { .none }

    func makeScreenController(route: ModuleRoute, context: any PaletteContext) -> (any PaletteScreenController)? {
        guard isEnabled else { return nil }
        if route.screenID == "picker" {
            let current = session ?? makeSession()
            session = current
            return ChatPicker(route: route, session: current, context: context)
        }
        guard route.screenID == "thread", let session, let data = route.payload,
              let guid = String(data: data, encoding: .utf8),
              let chat = session.chats.first(where: { $0.id == guid }) else { return nil }
        return ReplyScreen(route: route, session: session, chat: chat, context: context)
    }
}

@MainActor @Observable
final class MessageSession {
    let store: any MessageReading
    let deliver: ReplyScreen.Send
    var chats: [Conversation] = []
    var drafts: [String: String] = [:]
    var active = true
    var pending: [String: Task<Void, Error>] = [:]
    var uncertain: [String: String] = [:]
    var automationReady: Bool

    init(store: any MessageReading = MessageStore(),
         automationReady: Bool = UserDefaults.standard.bool(forKey: "messagesAutomationReady"),
         deliver: @escaping ReplyScreen.Send = MessageSender.send) {
        self.store = store
        self.automationReady = automationReady
        self.deliver = deliver
    }

    func recordPermission(_ ready: Bool) {
        automationReady = ready
        UserDefaults.standard.set(ready, forKey: "messagesAutomationReady")
    }

    func invalidate() {
        active = false
        for task in pending.values { task.cancel() }
        pending.removeAll()
        uncertain.removeAll()
        drafts.removeAll()
        chats.removeAll()
    }
}

@MainActor @Observable
final class ChatPicker: PaletteScreenController {
    let route: ModuleRoute
    let title = "Messages"
    let searchPlaceholder: String? = "Find a person or group…"
    let primaryActionHint: String? = "Reply"
    var preferredPanelHeight: CGFloat? {
        guard !loading, !results.isEmpty else { return 330 }
        return min(PaletteTheme.expandedHeight, CGFloat(151 + 52 * results.count))
    }
    var searchQuery = "" { didSet { filter(preserveSelection: false) } }
    var selectedIndex = 0
    var rows: [PaletteItem] = []
    var results: [Conversation] = []
    var loading = true
    var loadingContacts = false
    var problem: MessageError?
    var requesting = false
    var contactsFailed = false
    var contactsStatus = CNContactStore.authorizationStatus(for: .contacts)
    let session: MessageSession
    weak var context: (any PaletteContext)?
    private var dismissed = false
    private var loadTask: Task<Void, Never>?
    private var loadGeneration = 0

    init(route: ModuleRoute, session: MessageSession, context: (any PaletteContext)?) {
        self.route = route
        self.session = session
        self.context = context
    }

    func load() async {
        guard !dismissed, session.active else { return }
        loadTask?.cancel()
        loadGeneration += 1
        let generation = loadGeneration
        loading = true
        loadingContacts = false
        problem = nil

        let task = Task { [weak self] in
            guard let self else { return }
            defer {
                if !self.dismissed, self.loadGeneration == generation {
                    self.loading = false
                    self.loadingContacts = false
                    self.context?.screenHeightChanged()
                }
            }
            do {
                try await self.session.store.loadConversationsProgressively(contacts: true) { [weak self] chats, stillLoadingContacts in
                    await MainActor.run {
                        guard let self, !Task.isCancelled, !self.dismissed, self.session.active,
                              self.loadGeneration == generation else { return }
                        self.loading = false
                        self.loadingContacts = stillLoadingContacts
                        self.contactsStatus = CNContactStore.authorizationStatus(for: .contacts)
                        self.session.chats = chats
                        self.filter(preserveSelection: true)
                    }
                }
                guard !Task.isCancelled, !self.dismissed, self.session.active,
                      self.loadGeneration == generation else { return }
                self.contactsFailed = await self.session.store.contactsFailed
                self.contactsStatus = CNContactStore.authorizationStatus(for: .contacts)
            } catch is CancellationError {
                return
            } catch {
                guard !self.dismissed, self.session.active, self.loadGeneration == generation else { return }
                self.rows = []
                self.results = []
                self.problem = error as? MessageError ?? .database
            }
        }
        loadTask = task
        await task.value
    }

    func filter(preserveSelection: Bool = false) {
        let previousHeight = preferredPanelHeight
        let previousID = (preserveSelection && results.indices.contains(selectedIndex)) ? results[selectedIndex].id : nil
        results = Conversation.search(session.chats, for: searchQuery)
        if let previousID, let preserved = results.firstIndex(where: { $0.id == previousID }) {
            selectedIndex = preserved
        } else {
            selectedIndex = 0
        }
        rows = results.enumerated().map { index, chat in
            PaletteItem(id: String(index), moduleID: route.moduleID, title: chat.title,
                        icon: .sfSymbol(chat.group ? "person.2.fill" : "person.fill"),
                        frecencyKey: "", primaryActionID: "reply", actions: [])
        }
        if previousHeight != preferredPanelHeight { context?.screenHeightChanged() }
    }

    func request(contacts: Bool) async {
        guard let context, !requesting, !dismissed else { return }
        requesting = true
        context.isPresentingModal = true
        defer {
            context.isPresentingModal = false
            requesting = false
        }
        if contacts {
            _ = try? await CNContactStore().requestAccess(for: .contacts)
            contactsStatus = CNContactStore.authorizationStatus(for: .contacts)
            await load()
        } else {
            do {
                let pid = try await MessageSender.prepare()
                try await MessageSender.performBlocking { try MessageSender.permission(pid: pid, prompt: true) }
                session.recordPermission(true)
                problem = nil
            } catch { problem = .automation }
        }
    }

    func destination(_ index: Int) -> ModuleRoute? {
        guard !dismissed, session.active, !loading, !requesting, results.indices.contains(index) else { return nil }
        selectedIndex = index
        return ModuleRoute(moduleID: route.moduleID, screenID: "thread", payload: Data(results[index].id.utf8))
    }

    func performSelectedPrimary(context: any PaletteContext) async -> ActionOutcome {
        destination(selectedIndex).map(ActionOutcome.push) ?? .none
    }
    func performAction(_ actionID: String, context: any PaletteContext) async -> ActionOutcome { .none }
    func onDismiss() {
        dismissed = true
        loadTask?.cancel()
        loadTask = nil
    }
    func makeBodyView() -> AnyView { AnyView(PickerBody(model: self)) }
}

private struct PickerBody: View {
    let model: ChatPicker

    var body: some View {
        VStack(spacing: 8) {
            if model.loading {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if model.problem == .access || model.problem == .database {
                ContentUnavailableView {
                    Label("Can’t read Messages", systemImage: "lock.bubble")
                } description: {
                    Text(model.problem == .access
                         ? "Give Jump Full Disk Access in Privacy & Security, then reopen Jump. This permission allows access beyond Messages."
                         : "The Messages database is busy or unsupported. Try again after opening Messages.")
                } actions: {
                    Button("Try Again") { Task { await model.load() } }
                    if model.problem == .access {
                        Link("Full Disk Access", destination: URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!)
                    }
                }
            } else {
                HStack {
                    Text(model.problem == .automation ? "Check Automation in Privacy & Security." :
                            model.loadingContacts ? "Loading contact names…" :
                            model.contactsFailed ? "Couldn’t load contact names" :
                            model.contactsStatus != .authorized ? "Contact name search is off" :
                            model.searchQuery.isEmpty ? "Recent conversations" : "Conversations")
                        .foregroundStyle(.secondary)
                    Spacer()
                    if model.contactsFailed {
                        Button("Retry Contact Names") { Task { await model.load() } }
                    } else if model.contactsStatus == .notDetermined {
                        Button("Use Contact Names") { Task { await model.request(contacts: true) } }
                    }
                    if model.contactsStatus == .denied || model.contactsStatus == .restricted {
                        Link("Enable Contacts", destination: URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Contacts")!)
                    }
                    if !model.session.automationReady {
                        Button("Allow Replies") { Task { await model.request(contacts: false) } }
                    }
                }
                .font(.callout).controlSize(.small).disabled(model.requesting)
                .padding(.horizontal, 12)
                if model.results.isEmpty {
                    if model.loadingContacts {
                        ProgressView("Loading contact names…")
                            .controlSize(.small)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        ContentUnavailableView("No matching iMessage conversations", systemImage: "bubble.left.and.text.bubble.right")
                    }
                } else {
                    let results = model.results
                    ScrollViewReader { reader in
                        ScrollView {
                            LazyVStack(spacing: 3) {
                                ForEach(Array(results.enumerated()), id: \.element.id) { index, chat in
                                    PickerRowView(
                                        chat: chat,
                                        isSelected: model.selectedIndex == index,
                                        hasDraft: model.session.drafts[chat.id]?.isEmpty == false
                                    ) {
                                        guard model.results.indices.contains(index), model.results[index].id == chat.id,
                                              let route = model.destination(index) else { return }
                                        model.context?.push(route)
                                    }
                                    .id(chat.id)
                                }
                            }
                        }
                        .onChange(of: model.selectedIndex) { _, i in
                            guard results.indices.contains(i) else { return }
                            reader.scrollTo(results[i].id)
                        }
                        .onChange(of: model.searchQuery) {
                            if let first = model.results.first {
                                reader.scrollTo(first.id, anchor: .top)
                            }
                        }
                    }
                }
            }
        }.padding(12)
        .task { if model.loading { await model.load() } }
    }
}

private struct PickerRowView: View {
    let chat: Conversation
    let isSelected: Bool
    let hasDraft: Bool
    let onSelect: () -> Void

    var body: some View {
        Button(action: onSelect) {
            HStack(spacing: 12) {
                Image(systemName: chat.group ? "person.2.fill" : "person.fill")
                    .frame(width: 32, height: 32).background(.secondary.opacity(0.14), in: Circle())
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: chat.title).font(.system(size: 15, weight: .medium))
                    if chat.title != chat.detail {
                        Text(verbatim: chat.detail).foregroundStyle(.secondary).font(.caption)
                    }
                }.lineLimit(1)
                Spacer()
                if hasDraft {
                    Text("Draft").foregroundStyle(.orange)
                }
                if isSelected { Image(systemName: "return").foregroundStyle(.secondary) }
            }
            .padding(.horizontal, 12).frame(height: 49)
            .background(isSelected ? Color.accentColor.opacity(0.2) : .clear,
                        in: RoundedRectangle(cornerRadius: 14))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

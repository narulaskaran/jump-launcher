import AppKit
import SQLite3
import Testing
@testable import JumpApp
import JumpCore

@Test func messageDatabase() async throws {
    let path = URL.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: path) }
    var db: OpaquePointer?
    guard sqlite3_open(path.path, &db) == SQLITE_OK else { throw MessageError.database }
    defer { sqlite3_close(db) }
    let sql = """
        PRAGMA journal_mode=WAL;
        CREATE TABLE chat(guid, display_name, chat_identifier, service_name);
        CREATE TABLE chat_message_join(chat_id, message_id, message_date);
        CREATE TABLE chat_handle_join(chat_id, handle_id);
        CREATE TABLE handle(id);
        CREATE TABLE message(text, attributedBody, handle_id, is_from_me, error, cache_has_attachments, item_type, associated_message_type);
        INSERT INTO chat VALUES ('iMessage;-;a',NULL,'a','iMessage'),('any;+;b','Dinner Club','b','iMessage'),('SMS;-;c',NULL,'c','SMS');
        INSERT INTO handle VALUES ('nina@example.com');
        INSERT INTO chat_handle_join VALUES (2,1);
        INSERT INTO message VALUES ('private',NULL,1,0,0,0,0,0),('hello',NULL,1,0,0,0,0,0),('reaction',NULL,1,0,0,0,0,2000);
        INSERT INTO chat_message_join VALUES (1,1,1),(2,2,2),(2,3,3);
        """
    guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw MessageError.database }
    let store = MessageStore(path: path.path)
    let chats = try await store.conversations(contacts: false)
    #expect(chats.map(\.title) == ["Dinner Club","a"])
    let group = try #require(chats.first)
    #expect(group.matches("nina DIN"))
    #expect(!group.matches("missing"))
    #expect(try await store.lines(group.id).map(\.text) == ["hello"])
    sqlite3_exec(db, "INSERT INTO message VALUES ('reply',NULL,0,1,0,0,0,0); INSERT INTO chat_message_join VALUES (2,4,4)", nil, nil, nil)
    #expect(try await store.lines(group.id).map(\.text) == ["hello","reply"])
    #expect(try await store.outgoingBaseline(group.id) == 4)
    sqlite3_exec(db, "UPDATE chat SET service_name='SMS'", nil, nil, nil)
    await #expect(throws: MessageError.unavailable) { _ = try await store.outgoingBaseline(group.id) }
}

@Test func eventUsesExactChatAndLiteralText() throws {
    let guid = "iMessage;+;chat123"
    let text = "Hi \"there\"\n🌎"
    let event = try MessageSender.event(pid: getpid(), guid: guid, text: text)
    #expect(event.paramDescriptor(forKeyword: keyDirectObject)?.stringValue == text)
    let chat = try #require(event.paramDescriptor(forKeyword: MessageSender.recipient))
    #expect(chat.descriptorType == typeObjectSpecifier)
    #expect(chat.forKeyword(AEKeyword(keyAEKeyData))?.stringValue == guid)
    #expect(chat.forKeyword(AEKeyword(keyAEKeyForm))?.enumCodeValue == OSType(formUniqueID))
    #expect(throws: MessageError.unavailable) {
        try MessageSender.event(pid: getpid(), guid: "SMS;-;a", text: text)
    }
}

@MainActor @Test func draftsAndFailure() async {
    let session = MessageSession(store: MessageStore(path: ":memory:"), automationReady: true)
    let chat = Conversation(id: "iMessage;-;a", title: "A", detail: "a", members: [])
    let route = ModuleRoute(moduleID: "messages", screenID: "thread")
    let reply = ReplyScreen(route: route, session: session, chat: chat, context: nil) { _, _, _ in
        throw MessageError.uncertain
    }
    reply.lines = [.init(id: 1, text: "Hi", sender: "a", mine: false, failed: false)]
    reply.draft = " "
    #expect(!reply.canSend)
    reply.draft = "test"
    await reply.send()
    #expect(reply.draft == "test" && !reply.sending && reply.needsRetry && !reply.canSend)
    reply.onDismiss()
    let reopen = ReplyScreen(route: route, session: session, chat: chat, context: nil) { _, guid, text in
        #expect(guid == "iMessage;-;a" && text == "test")
    }
    reopen.lines = reply.lines
    #expect(reopen.draft == "test")
    #expect(reopen.needsRetry && !reopen.canSend)
    session.uncertain[chat.id] = nil
    await reopen.send()
    #expect(reopen.draft.isEmpty)
    reopen.draft = "another"
    session.invalidate()
    #expect(session.drafts.isEmpty && !reopen.canSend)
}

@Test func outgoingConfirmationRejectsStaleIncomingAndFailedRows() {
    let rows = [
        ChatLine(id: 10, text: "OK", sender: "", mine: true, failed: false),
        ChatLine(id: 11, text: "OK", sender: "A", mine: false, failed: false),
        ChatLine(id: 12, text: "OK", sender: "", mine: true, failed: true),
        ChatLine(id: 13, text: "Different", sender: "", mine: true, failed: false)
    ]
    #expect(!MessageSender.confirmed(rows, after: 10, text: "OK"))
    #expect(MessageSender.confirmed(rows, after: 9, text: "OK"))
}

@MainActor @Test func hidingCancelsPendingWork() async {
    let session = MessageSession(store: MessageStore(path: ":memory:"), automationReady: true)
    let chat = Conversation(id: "iMessage;-;a", title: "A", detail: "a", members: [])
    let reply = ReplyScreen(route: .init(moduleID: "messages", screenID: "thread"),
                            session: session, chat: chat, context: nil) { _, _, _ in
        try await Task.sleep(for: .seconds(5))
        Issue.record("Pending operation was not cancelled")
    }
    reply.draft = "A"
    let task = Task { await reply.send() }
    await Task.yield()
    session.invalidate()
    await task.value
    #expect(session.pending.isEmpty && session.uncertain.isEmpty && session.drafts.isEmpty)
}

@Test func searchByContactNameAndNickname() {
    var names = MessageContacts()
    names.add("415-555-0123", name: "Maya Chen", nickname: "May")
    names.add("alex@example.com", name: "Alex García", nickname: "Lex")
    let direct = Conversation.resolved(guid: "any;-;+14155550123", label: "Old Name",
                                       handle: "+14155550123", members: [], contacts: names)
    let email = Conversation.resolved(guid: "iMessage;-;other", label: "", handle: "other",
                                     members: ["Alex@example.com"], contacts: names)
    let group = Conversation.resolved(guid: "any;+;demo", label: "Dinner Club", handle: "demo",
                                     members: ["+14155550123", "alex@example.com"], contacts: names)
    let recent = [group, email, direct]
    #expect(direct.title == "Maya Chen")
    #expect(direct.contactName == "Maya Chen" && direct.detail == "+14155550123")
    #expect(group.contactName == nil)
    let unknown = Conversation.resolved(guid: "iMessage;-;+12025550199", label: "", handle: "+12025550199",
                                        members: [], contacts: names)
    #expect(unknown.contactName == nil && unknown.title == unknown.detail)
    #expect(email.title == "Alex García")
    #expect(Conversation.search(recent, for: "chen MAY").map(\.id) == [direct.id, group.id])
    #expect(Conversation.search(recent, for: "lex garcia").map(\.id) == [email.id, group.id])
    #expect(Conversation.search(recent, for: "dinner").map(\.id) == [group.id])
    #expect(Conversation.search(recent, for: "").map(\.id) == recent.map(\.id))
    #expect(Conversation.search(recent, for: "(415) 555-0123").map(\.id) == [direct.id, group.id])
    #expect(Conversation.search(recent, for: "mc").map(\.id) == [direct.id, group.id])
}

@MainActor @Test func progressiveLoadPreservesSelectionAndUpdatesContacts() async {
    struct ProgressiveMockStore: MessageReading {
        let contactsFailed = false
        let raw: [Conversation]
        let resolved: [Conversation]

        func conversations(contacts: Bool) async throws -> [Conversation] { resolved }
        func loadConversationsProgressively(
            contacts: Bool,
            onUpdate: @Sendable ([Conversation], Bool) async -> Void
        ) async throws {
            await onUpdate(raw, true)
            await Task.yield()
            await onUpdate(resolved, false)
        }
        func lines(_ guid: String) async throws -> [ChatLine] { [] }
        func outgoingBaseline(_ guid: String) async throws -> Int64 { 0 }
    }

    var names = MessageContacts()
    names.add("+14155550123", name: "Maya Chen")
    names.add("+14155550199", name: "Sam Lee")

    let raw = [
        Conversation.resolved(guid: "iMessage;-;+14155550123", label: "", handle: "+14155550123", members: [], contacts: MessageContacts()),
        Conversation.resolved(guid: "iMessage;-;+14155550199", label: "", handle: "+14155550199", members: [], contacts: MessageContacts())
    ]
    let resolved = [
        Conversation.resolved(guid: "iMessage;-;+14155550123", label: "", handle: "+14155550123", members: [], contacts: names),
        Conversation.resolved(guid: "iMessage;-;+14155550199", label: "", handle: "+14155550199", members: [], contacts: names)
    ]

    let session = MessageSession(store: ProgressiveMockStore(raw: raw, resolved: resolved), automationReady: true)
    let picker = ChatPicker(route: ModuleRoute(moduleID: "messages", screenID: "picker"), session: session, context: nil)
    await picker.load()
    #expect(!picker.loading && !picker.loadingContacts)
    #expect(picker.results.map(\.title) == ["Maya Chen", "Sam Lee"])
    picker.selectedIndex = 1
    picker.filter(preserveSelection: true)
    #expect(picker.selectedIndex == 1)
    picker.searchQuery = "maya"
    #expect(picker.results.map(\.title) == ["Maya Chen"])
    #expect(picker.selectedIndex == 0)
}

import Contacts
import Foundation
import JumpCore
import os
import SQLite3

struct Conversation: Identifiable, Sendable {
    let id: String
    let title: String
    let detail: String
    let members: [String]
    let searchIndex: MessageSearchIndex
    var group: Bool { id.contains(";+;") }
    /// Contact name shown beside the handle in a direct chat; nil when unresolved or a group.
    var contactName: String? { !group && title != detail ? title : nil }

    init(id: String, title: String, detail: String, members: [String], searchIndex: MessageSearchIndex? = nil) {
        self.id = id
        self.title = title
        self.detail = detail
        self.members = members
        let isGroup = id.contains(";+;")
        if let searchIndex {
            self.searchIndex = searchIndex
        } else {
            let aliasMembers = members.filter { !$0.contains("@") && MessageText.phoneDigits($0).count < 7 }
            let handleMembers = [detail] + members.filter { $0.contains("@") || MessageText.phoneDigits($0).count >= 7 }
            self.searchIndex = MessageSearchIndex(
                isGroup: isGroup,
                title: title,
                aliases: aliasMembers,
                handles: handleMembers
            )
        }
    }

    static func resolved(guid: String, label: String, handle: String, members: [String],
                         contacts: MessageContacts) -> Conversation {
        let group = guid.contains(";+;")
        let people = members.map { contacts[$0]?.name ?? $0 }.joined(separator: ", ")
        let direct = contacts[handle]?.name ?? (members.count == 1 ? contacts[members[0]]?.name : nil)
        let fallback = group && !people.isEmpty ? people : handle
        let title = group ? (label.isEmpty ? fallback : label) : direct ?? (label.isEmpty ? handle : label)

        var aliases: [String] = []
        aliases.reserveCapacity((members.count + 1) * 2 + 1)
        for address in members + [handle] {
            if let entry = contacts[address] {
                if !entry.name.isEmpty { aliases.append(entry.name) }
                if !entry.nickname.isEmpty { aliases.append(entry.nickname) }
            }
        }
        if !label.isEmpty { aliases.append(label) }

        let handles = group ? members : ([handle] + members)
        let index = MessageSearchIndex(
            isGroup: group,
            title: title,
            aliases: aliases,
            handles: handles
        )
        return Conversation(
            id: guid,
            title: title,
            detail: group ? people : handle,
            members: members + aliases + (label.isEmpty ? [] : [label]),
            searchIndex: index
        )
    }

    static func search(_ chats: [Conversation], for query: String) -> [Conversation] {
        MessageMatcher.rank(chats, for: query, limit: 100, indexOf: \.searchIndex)
    }

    func matches(_ query: String) -> Bool {
        searchIndex.score(for: MessageSearchQuery(query)) != nil
    }
}

struct ChatLine: Identifiable, Sendable, Equatable {
    let id: Int64
    let text: String
    let sender: String
    let mine: Bool
    let failed: Bool
}

enum MessageError: Error { case access, database, automation, uncertain, unavailable }

protocol MessageReading: Sendable {
    var contactsFailed: Bool { get async }
    func conversations(contacts: Bool) async throws -> [Conversation]
    func loadConversationsProgressively(
        contacts: Bool,
        onUpdate: @Sendable ([Conversation], Bool) async -> Void
    ) async throws
    func lines(_ guid: String) async throws -> [ChatLine]
    func outgoingBaseline(_ guid: String) async throws -> Int64
}

extension MessageReading {
    func loadConversationsProgressively(
        contacts: Bool,
        onUpdate: @Sendable ([Conversation], Bool) async -> Void
    ) async throws {
        let chats = try await conversations(contacts: contacts)
        await onUpdate(chats, false)
    }
}

/// Session-scoped. No connection or read transaction survives a refresh.
actor MessageStore: MessageReading {
    private struct RawChat: Sendable {
        let guid: String
        let label: String
        let handle: String
        let members: [String]
    }

    private let path: String
    private var names = MessageContacts()
    private(set) var contactsFailed = false

    init(path: String = URL.homeDirectory.appending(path: "Library/Messages/chat.db").path) {
        self.path = path
    }

    /// Runs blocking SQLite or Contacts work on a GCD utility/userInitiated thread
    /// so Swift's cooperative pool is never stalled and Task cancellation stops loops promptly.
    private static func runBlocking<T: Sendable>(
        _ work: @escaping @Sendable (@escaping @Sendable () -> Bool) throws -> T
    ) async throws -> T {
        let cancelled = OSAllocatedUnfairLock(initialState: false)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    if cancelled.withLock({ $0 }) {
                        continuation.resume(throwing: CancellationError())
                        return
                    }
                    do {
                        let value = try work { cancelled.withLock { $0 } }
                        if cancelled.withLock({ $0 }) {
                            continuation.resume(throwing: CancellationError())
                        } else {
                            continuation.resume(returning: value)
                        }
                    } catch {
                        continuation.resume(throwing: error)
                    }
                }
            }
        } onCancel: {
            cancelled.withLock { $0 = true }
        }
    }

    private static func query<T: Sendable>(
        path: String,
        sql: String,
        guid: String? = nil,
        map: @escaping @Sendable (OpaquePointer) -> T?
    ) async throws -> [T] {
        try await runBlocking { isCancelled in
            if isCancelled() { throw CancellationError() }
            var db: OpaquePointer?
            defer { sqlite3_close(db) }
            guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK else {
                throw MessageError.access
            }
            sqlite3_busy_timeout(db, 250)
            var stmt: OpaquePointer?
            defer { sqlite3_finalize(stmt) }
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
                throw MessageError.database
            }
            if let guid {
                guard MessageText.isChat(guid),
                      sqlite3_bind_text(stmt, 1, guid, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self)) == SQLITE_OK
                else { throw MessageError.unavailable }
            }
            var result: [T] = []
            while true {
                if isCancelled() { throw CancellationError() }
                switch sqlite3_step(stmt) {
                case SQLITE_ROW:
                    if let value = map(stmt) { result.append(value) }
                case SQLITE_DONE:
                    return result
                default:
                    throw MessageError.database
                }
            }
        }
    }

    private static func string(_ row: OpaquePointer, _ index: Int32) -> String {
        sqlite3_column_text(row, index).map { String(cString: $0) } ?? ""
    }

    private static func fetchRawChats(path: String) async throws -> [RawChat] {
        try await query(
            path: path,
            sql: """
                SELECT c.guid, c.display_name, c.chat_identifier,
                  (SELECT group_concat(h.id, char(31)) FROM chat_handle_join j
                   JOIN handle h ON h.ROWID=j.handle_id WHERE j.chat_id=c.ROWID)
                FROM chat c WHERE c.service_name='iMessage'
                ORDER BY (SELECT max(j.message_date) FROM chat_message_join j WHERE j.chat_id=c.ROWID) DESC
                """
        ) { row in
            let guid = Self.string(row, 0)
            guard MessageText.isChat(guid) else { return nil }
            let members = Self.string(row, 3).split(separator: "\u{1f}").map(String.init)
            return RawChat(guid: guid, label: Self.string(row, 1), handle: Self.string(row, 2), members: members)
        }
    }

    private static func resolveChats(_ raw: [RawChat], contacts: MessageContacts) -> [Conversation] {
        raw.map { chat in
            Conversation.resolved(
                guid: chat.guid,
                label: chat.label,
                handle: chat.handle,
                members: chat.members,
                contacts: contacts
            )
        }
    }

    private static func fetchContactNames() async -> (contacts: MessageContacts, failed: Bool) {
        let status = CNContactStore.authorizationStatus(for: .contacts)
        guard status == .authorized else { return (MessageContacts(), false) }
        do {
            let contacts: MessageContacts = try await runBlocking { isCancelled in
                let request = CNContactFetchRequest(keysToFetch: [
                    CNContactFormatter.descriptorForRequiredKeys(for: .fullName),
                    CNContactNicknameKey as CNKeyDescriptor,
                    CNContactPhoneNumbersKey as CNKeyDescriptor,
                    CNContactEmailAddressesKey as CNKeyDescriptor
                ])
                let formatter = CNContactFormatter()
                formatter.style = .fullName
                var result = MessageContacts()
                try CNContactStore().enumerateContacts(with: request) { person, stop in
                    if isCancelled() {
                        stop.pointee = true
                        return
                    }
                    // Skip contacts that cannot match any chat handle before formatting names.
                    if person.phoneNumbers.isEmpty && person.emailAddresses.isEmpty {
                        return
                    }
                    autoreleasepool {
                        let formatted = formatter.string(from: person)?
                            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                        let nickname = person.nickname.trimmingCharacters(in: .whitespacesAndNewlines)
                        let name = formatted.isEmpty ? nickname : formatted
                        guard !name.isEmpty else { return }
                        for phone in person.phoneNumbers {
                            result.add(phone.value.stringValue, name: name, nickname: nickname)
                        }
                        for email in person.emailAddresses {
                            result.add(email.value as String, name: name, nickname: nickname)
                        }
                    }
                }
                if isCancelled() { throw CancellationError() }
                return result
            }
            return (contacts, false)
        } catch is CancellationError {
            return (MessageContacts(), false)
        } catch {
            return (MessageContacts(), true)
        }
    }

    func conversations(contacts: Bool) async throws -> [Conversation] {
        let dbPath = path
        let shouldLoadContacts = contacts && CNContactStore.authorizationStatus(for: .contacts) == .authorized
        async let rawTask = Self.fetchRawChats(path: dbPath)
        async let contactsTask: (contacts: MessageContacts, failed: Bool) = shouldLoadContacts
            ? Self.fetchContactNames()
            : (MessageContacts(), false)

        let raw = try await rawTask
        let loaded = await contactsTask
        try Task.checkCancellation()
        self.names = loaded.contacts
        self.contactsFailed = loaded.failed
        return Self.resolveChats(raw, contacts: loaded.contacts)
    }

    func loadConversationsProgressively(
        contacts: Bool,
        onUpdate: @Sendable ([Conversation], Bool) async -> Void
    ) async throws {
        let dbPath = path
        let shouldLoadContacts = contacts && CNContactStore.authorizationStatus(for: .contacts) == .authorized
        guard shouldLoadContacts else {
            let chats = try await conversations(contacts: false)
            await onUpdate(chats, false)
            return
        }

        // Start SQLite and Contacts concurrently off the cooperative pool.
        async let rawTask = Self.fetchRawChats(path: dbPath)
        async let contactsTask = Self.fetchContactNames()

        // SQLite typically finishes in ~5-15ms; emit chats immediately while Contacts resolves.
        let raw = try await rawTask
        try Task.checkCancellation()
        if !raw.isEmpty {
            let preliminary = Self.resolveChats(raw, contacts: MessageContacts())
            await onUpdate(preliminary, true)
        }

        let loaded = await contactsTask
        try Task.checkCancellation()
        self.names = loaded.contacts
        self.contactsFailed = loaded.failed
        let resolved = Self.resolveChats(raw, contacts: loaded.contacts)
        await onUpdate(resolved, false)
    }

    func lines(_ guid: String) async throws -> [ChatLine] {
        let currentNames = names
        let result: [ChatLine] = try await Self.query(
            path: path,
            sql: """
                SELECT m.ROWID, m.text, m.attributedBody, h.id, m.is_from_me, m.error, m.cache_has_attachments
                FROM chat c JOIN chat_message_join j ON j.chat_id=c.ROWID
                JOIN message m ON m.ROWID=j.message_id LEFT JOIN handle h ON h.ROWID=m.handle_id
                WHERE c.guid=? AND c.service_name='iMessage' AND m.item_type=0
                AND coalesce(m.associated_message_type,0) NOT BETWEEN 2000 AND 3999
                ORDER BY j.message_date DESC, m.ROWID DESC LIMIT 60
                """,
            guid: guid
        ) { row in
            var text = Self.string(row, 1)
            let size = Int(sqlite3_column_bytes(row, 2))
            if text.isEmpty, size > 0, size <= 1_048_576, let blob = sqlite3_column_blob(row, 2) {
                text = MessageText.decode(Data(bytes: blob, count: size)) ?? ""
            }
            text = text.replacingOccurrences(of: "\u{fffc}", with: "Attachment")
            if text.isEmpty { text = sqlite3_column_int(row, 6) != 0 ? "Attachment" : "View in Messages" }
            let handle = Self.string(row, 3)
            return ChatLine(
                id: sqlite3_column_int64(row, 0),
                text: text,
                sender: currentNames[handle]?.name ?? handle,
                mine: sqlite3_column_int(row, 4) != 0,
                failed: sqlite3_column_int(row, 5) != 0
            )
        }
        return result.reversed()
    }

    func outgoingBaseline(_ guid: String) async throws -> Int64 {
        let rows = try await Self.query(
            path: path,
            sql: """
                SELECT (SELECT max(ROWID) FROM message) FROM chat WHERE guid=? AND service_name='iMessage'
                """,
            guid: guid
        ) { sqlite3_column_int64($0, 0) }
        guard rows.count == 1 else { throw MessageError.unavailable }
        return rows[0]
    }
}

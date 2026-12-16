import Contacts
import Foundation
import JumpCore
import SQLite3

struct Conversation: Identifiable, Sendable {
    let id: String
    let title: String
    let detail: String
    let members: [String]
    var group: Bool { id.contains(";+;") }
    /// Contact name shown beside the handle in a direct chat; nil when unresolved or a group.
    var contactName: String? { !group && title != detail ? title : nil }

    static func resolved(guid: String, label: String, handle: String, members: [String],
                         contacts: MessageContacts) -> Conversation {
        let group = guid.contains(";+;")
        let people = members.map { contacts[$0]?.name ?? $0 }.joined(separator: ", ")
        let direct = contacts[handle]?.name ?? (members.count == 1 ? contacts[members[0]]?.name : nil)
        let fallback = group && !people.isEmpty ? people : handle
        let title = group ? (label.isEmpty ? fallback : label) : direct ?? (label.isEmpty ? handle : label)
        let aliases = (members + [handle]).compactMap { contacts[$0] }.flatMap { [$0.name, $0.nickname] }
        return Conversation(id: guid, title: title, detail: group ? people : handle,
                            members: members + aliases + [label])
    }

    static func search(_ chats: [Conversation], for query: String) -> [Conversation] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return Array(chats.prefix(100)) }
        var direct: [Conversation] = []
        var groups: [Conversation] = []
        for chat in chats where chat.matches(trimmed) {
            if chat.group {
                if groups.count < 100 { groups.append(chat) }
            } else {
                direct.append(chat)
                if direct.count == 100 { break }
            }
        }
        return Array((direct + groups).prefix(100))
    }

    func matches(_ query: String) -> Bool {
        query.split(whereSeparator: \.isWhitespace).allSatisfy { word in
            ([title, detail] + members).contains { $0.localizedStandardContains(String(word)) }
        }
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
    func lines(_ guid: String) async throws -> [ChatLine]
    func outgoingBaseline(_ guid: String) async throws -> Int64
}

/// Session-scoped. No connection or read transaction survives a refresh.
actor MessageStore: MessageReading {
    private let path: String
    private var names = MessageContacts()
    private(set) var contactsFailed = false

    init(path: String = URL.homeDirectory.appending(path: "Library/Messages/chat.db").path) {
        self.path = path
    }

    private func query<T>(_ sql: String, guid: String? = nil, map: (OpaquePointer) -> T?) throws -> [T] {
        try Task.checkCancellation()
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { throw MessageError.access }
        sqlite3_busy_timeout(db, 250)
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { throw MessageError.database }
        if let guid {
            guard MessageText.isChat(guid),
                  sqlite3_bind_text(stmt, 1, guid, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self)) == SQLITE_OK
            else { throw MessageError.unavailable }
        }
        var result: [T] = []
        while true {
            try Task.checkCancellation()
            switch sqlite3_step(stmt) {
            case SQLITE_ROW: if let value = map(stmt) { result.append(value) }
            case SQLITE_DONE: return result
            default: throw MessageError.database
            }
        }
    }

    private func string(_ row: OpaquePointer, _ index: Int32) -> String {
        sqlite3_column_text(row, index).map { String(cString: $0) } ?? ""
    }

    func conversations(contacts: Bool) throws -> [Conversation] {
        let chats: [(String, String, String, [String])] = try query("""
            SELECT c.guid, c.display_name, c.chat_identifier,
              (SELECT group_concat(h.id, char(31)) FROM chat_handle_join j
               JOIN handle h ON h.ROWID=j.handle_id WHERE j.chat_id=c.ROWID)
            FROM chat c WHERE c.service_name='iMessage'
            ORDER BY (SELECT max(j.message_date) FROM chat_message_join j WHERE j.chat_id=c.ROWID) DESC
            """) { row in
                let guid = string(row, 0)
                guard MessageText.isChat(guid) else { return nil }
                return (guid, string(row, 1), string(row, 2), string(row, 3).components(separatedBy: "\u{1f}").filter { !$0.isEmpty })
            }
        contactsFailed = false
        names = MessageContacts()
        if contacts {
            do { names = try contactNames() }
            catch { contactsFailed = true }
        }
        return chats.map { guid, label, handle, members in
            Conversation.resolved(guid: guid, label: label, handle: handle, members: members, contacts: names)
        }
    }

    func lines(_ guid: String) throws -> [ChatLine] {
        let result: [ChatLine] = try query("""
            SELECT m.ROWID, m.text, m.attributedBody, h.id, m.is_from_me, m.error, m.cache_has_attachments
            FROM chat c JOIN chat_message_join j ON j.chat_id=c.ROWID
            JOIN message m ON m.ROWID=j.message_id LEFT JOIN handle h ON h.ROWID=m.handle_id
            WHERE c.guid=? AND c.service_name='iMessage' AND m.item_type=0
            AND coalesce(m.associated_message_type,0) NOT BETWEEN 2000 AND 3999
            ORDER BY j.message_date DESC, m.ROWID DESC LIMIT 60
            """, guid: guid) { row in
                var text = string(row, 1)
                let size = Int(sqlite3_column_bytes(row, 2))
                if text.isEmpty, size > 0, size <= 1_048_576, let blob = sqlite3_column_blob(row, 2) {
                    text = MessageText.decode(Data(bytes: blob, count: size)) ?? ""
                }
                text = text.replacingOccurrences(of: "\u{fffc}", with: "Attachment")
                if text.isEmpty { text = sqlite3_column_int(row, 6) != 0 ? "Attachment" : "View in Messages" }
                let handle = string(row, 3)
                return ChatLine(id: sqlite3_column_int64(row, 0), text: text,
                                sender: names[handle]?.name ?? handle,
                                mine: sqlite3_column_int(row, 4) != 0, failed: sqlite3_column_int(row, 5) != 0)
            }
        return result.reversed()
    }

    func outgoingBaseline(_ guid: String) throws -> Int64 {
        let rows = try query("""
            SELECT (SELECT max(ROWID) FROM message) FROM chat WHERE guid=? AND service_name='iMessage'
            """, guid: guid) { sqlite3_column_int64($0, 0) }
        guard rows.count == 1 else { throw MessageError.unavailable }
        return rows[0]
    }

    private func contactNames() throws -> MessageContacts {
        let status = CNContactStore.authorizationStatus(for: .contacts)
        guard status == .authorized else { return MessageContacts() }
        let request = CNContactFetchRequest(keysToFetch: [
            CNContactFormatter.descriptorForRequiredKeys(for: .fullName),
            CNContactNicknameKey as CNKeyDescriptor, CNContactPhoneNumbersKey as CNKeyDescriptor, CNContactEmailAddressesKey as CNKeyDescriptor
        ])
        var result = MessageContacts()
        try CNContactStore().enumerateContacts(with: request) { person, _ in
            let name = CNContactFormatter.string(from: person, style: .fullName) ?? person.nickname
            for phone in person.phoneNumbers { result.add(phone.value.stringValue, name: name, nickname: person.nickname) }
            for email in person.emailAddresses { result.add(email.value as String, name: name, nickname: person.nickname) }
        }
        return result
    }
}

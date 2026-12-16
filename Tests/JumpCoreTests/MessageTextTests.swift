import Foundation
import Testing
import JumpCore

@Test func typedStreamLengths() {
    let header = Data([4,11]) + Data("streamtyped".utf8) + Data("NSString".utf8) + Data([0x01,0x94,0x84,1,43])
    let value = "Hi 🌎"
    #expect(MessageText.decode(header + Data([7]) + Data(value.utf8) + Data([0x86])) == value)
    for prefix: [UInt8] in [[129, 44, 1], [130, 44, 1, 0, 0]] {
        let text = String(repeating: "x", count: 300)
        #expect(MessageText.decode(header + Data(prefix) + Data(text.utf8)) == text)
        #expect(MessageText.decode(header + Data(prefix)) == nil)
    }
    #expect(MessageText.decode(Data("NSString".utf8)) == nil)
}

@Test func messageAddresses() {
    #expect(MessageText.isChat("iMessage;+;chat12"))
    #expect(MessageText.isChat("iMessage;-;+15550001234"))
    for id in ["SMS;-;123", "RCS;+;chat", "iMessage;-;", "iMessage;+;a;b", "iMessage;-;a\0b"] {
        #expect(!MessageText.isChat(id))
    }
    #expect(MessageText.key("+1 (555) 000-1234") == "15550001234")
    #expect(MessageText.key("Test@Example.com") == "test@example.com")
}

@Test func messageContactAddressMatching() {
    var contacts = MessageContacts()
    contacts.add("(415) 555-0123", name: "Maya Chen")
    contacts.add("  Maya@Example.com ", name: "Maya Chen")
    #expect(contacts["+14155550123"]?.name == "Maya Chen")
    #expect(contacts["maya@example.com"]?.name == "Maya Chen")
    #expect(contacts["+444155550123"] == nil)
    contacts.add("maya@example.com", name: "Maya Chen", nickname: "May")
    #expect(contacts["MAYA@example.com"]?.nickname == "May")
    contacts.add("+1 415 555 0123", name: "Another Person")
    #expect(contacts["4155550123"] == nil)
}

@Test func messageContactNormalizationAndExtensions() {
    var contacts = MessageContacts()
    contacts.add("(415) 555-0123 ext. 42", name: "Maya Chen")
    contacts.add("+1 415 555 0123,123", name: "maya  chen", nickname: "May")
    #expect(contacts["+14155550123"]?.name == "Maya Chen")
    #expect(contacts["+14155550123"]?.nickname == "May")

    contacts.add("alex@example.com", name: "Alex Garcia")
    contacts.add("ALEX@example.com", name: "Alex García", nickname: "Lex")
    #expect(contacts["alex@example.com"]?.name == "Alex García")
    #expect(contacts["alex@example.com"]?.nickname == "Lex")

    contacts.add("+1 (202) 555-0199;ext=5", name: "Sam Lee")
    #expect(contacts["+12025550199"]?.name == "Sam Lee")
}

@Test func messageMatcherRankingAndReliability() {
    struct Entry {
        let id: String
        let index: MessageSearchIndex
    }

    let entries: [Entry] = [
        // Recency 0: recent chat whose email contains "al"
        Entry(id: "email-al", index: MessageSearchIndex(isGroup: false, title: "Bob Ross", aliases: [], handles: ["bob.al@gmail.com"])),
        // Recency 1: recent mid-word substring "al"
        Entry(id: "natalie", index: MessageSearchIndex(isGroup: false, title: "Natalie", aliases: [], handles: ["+14155550001"])),
        // Recency 2: recent prefix "Al"
        Entry(id: "alex-recent", index: MessageSearchIndex(isGroup: false, title: "Alex García", aliases: ["Lex"], handles: ["alex@example.com"])),
        // Recency 3: older prefix "Al"
        Entry(id: "alex-older", index: MessageSearchIndex(isGroup: false, title: "Alex Chen", aliases: [], handles: ["+14155550123"])),
        // Recency 4: exact match "Al"
        Entry(id: "al-exact", index: MessageSearchIndex(isGroup: false, title: "Al", aliases: [], handles: ["+14155550002"])),
        // Recency 5: group with Maya Patel + Leo Chen (scattered tokens for "maya chen")
        Entry(id: "group-scattered", index: MessageSearchIndex(isGroup: true, title: "Project Team", aliases: ["Maya Patel", "Leo Chen"], handles: ["+14155550003", "+14155550004"])),
        // Recency 6: direct Maya Chen
        Entry(id: "maya-direct", index: MessageSearchIndex(isGroup: false, title: "Maya Chen", aliases: ["May"], handles: ["+14155550199"])),
        // Recency 7: group Dinner Club
        Entry(id: "dinner-group", index: MessageSearchIndex(isGroup: true, title: "Dinner Club", aliases: ["Maya Chen", "Alex García"], handles: ["+14155550199", "alex@example.com"]))
    ]

    // Exact > prefix (recency tie-break) > group member prefix > mid-word substring > handle match
    let alIDs = MessageMatcher.rank(entries, for: "al", indexOf: \.index).map(\.id)
    #expect(alIDs.prefix(6) == ["al-exact", "alex-recent", "alex-older", "dinner-group", "natalie", "email-al"])

    // Initials fuzzy match ("mc" -> Maya Chen, "dclub" -> Dinner Club) without matching "@gmail.com"
    let mcIDs = MessageMatcher.rank(entries, for: "mc", indexOf: \.index).map(\.id)
    #expect(mcIDs.first == "maya-direct")
    #expect(!mcIDs.contains("email-al"))

    let dclubIDs = MessageMatcher.rank(entries, for: "dclub", indexOf: \.index).map(\.id)
    #expect(dclubIDs == ["dinner-group"])

    // Full-title multi-word match outranks scattered group members
    let mayaChenIDs = MessageMatcher.rank(entries, for: "maya chen", indexOf: \.index).map(\.id)
    #expect(mayaChenIDs.first == "maya-direct")

    // Formatted phone number search matches "+14155550123"
    for phoneQuery in ["415-555-0123", "(415) 555-0123", "415 555 0123", "+1 415-555-0123"] {
        let phoneIDs = MessageMatcher.rank(entries, for: phoneQuery, indexOf: \.index).map(\.id)
        #expect(phoneIDs == ["alex-older"])
    }

    // Numeric title prefix ("2026 Trip") outranks a phone number merely containing "2026"
    let numericEntries = [
        Entry(id: "phone-2026", index: MessageSearchIndex(isGroup: false, title: "Sam", aliases: [], handles: ["+14155552026"])),
        Entry(id: "trip-2026", index: MessageSearchIndex(isGroup: true, title: "2026 Trip", aliases: ["Sam"], handles: ["+14155552026"]))
    ]
    #expect(MessageMatcher.rank(numericEntries, for: "2026", indexOf: \.index).map(\.id) == ["trip-2026", "phone-2026"])
}

@Test func messageMatcherDoesNotDropMatchesPastOneHundredRecentChats() {
    var items: [(id: String, index: MessageSearchIndex)] = []
    for i in 0..<150 {
        items.append((
            id: "recent-\(i)",
            index: MessageSearchIndex(isGroup: false, title: "User \(i)", aliases: [], handles: ["user\(i)@gmail.com"])
        ))
    }
    items.append((
        id: "target-al",
        index: MessageSearchIndex(isGroup: false, title: "Al", aliases: [], handles: ["+14155559999"])
    ))
    let ranked = MessageMatcher.rank(items, for: "al", limit: 100, indexOf: \.index)
    #expect(ranked.first?.id == "target-al")
}

@Test func messageMatcherRanksTwoThousandChatsQuickly() {
    var items: [(id: String, index: MessageSearchIndex)] = []
    items.reserveCapacity(2000)
    for i in 0..<2000 {
        let isGroup = i % 5 == 0
        items.append((
            id: "chat-\(i)",
            index: MessageSearchIndex(
                isGroup: isGroup,
                title: isGroup ? "Weekend Group \(i)" : "Contact Person \(i)",
                aliases: isGroup ? ["Alex García", "Maya Chen", "Sam Lee"] : ["Nick\(i)"],
                handles: ["+1415555\(String(format: "%04d", i % 10000))", "person\(i)@gmail.com"]
            )
        ))
    }
    let clock = ContinuousClock()
    let elapsed = clock.measure {
        for q in ["al", "maya chen", "415-555", "wg", "contact 1999"] {
            let results = MessageMatcher.rank(items, for: q, limit: 100, indexOf: \.index)
            #expect(!results.isEmpty)
        }
    }
    #expect(elapsed < .milliseconds(50))
}

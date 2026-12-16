#if DEBUG
import Foundation
import JumpCore

/// Live QA and snapshots must never read the user's chats or dispatch Apple events.
struct MessageFixtures: MessageReading {
    let contactsFailed = false
    static let group = Conversation(id: "iMessage;+;demo", title: "Dinner Club",
                                    detail: "Nina, Leo, Maya", members: ["Nina", "Leo", "Maya"])
    static let people = [Conversation(id: "iMessage;-;demo", title: "Maya Chen",
                                      detail: "maya@example.com", members: ["Maya"]), group]
    static let history: [ChatLine] = [
        .init(id: 1, text: "Friday night still good?", sender: "Nina", mine: false, failed: false),
        .init(id: 2, text: "Yep, I’m free after 7.", sender: "", mine: true, failed: false),
        .init(id: 3, text: "I found a table at Lilia!", sender: "Leo", mine: false, failed: false),
        .init(id: 4, text: "For all five of us?", sender: "", mine: true, failed: false),
        .init(id: 5, text: "Yes! Does 7:30 work?", sender: "Nina", mine: false, failed: false)
    ]
    func conversations(contacts: Bool) -> [Conversation] { Self.people }
    func lines(_ guid: String) -> [ChatLine] { Self.history }
    func outgoingBaseline(_ guid: String) throws -> Int64 { throw MessageError.unavailable }

    @MainActor static func session() -> MessageSession {
        MessageSession(store: Self(), automationReady: true, deliver: { _, _, _ in })
    }

    @MainActor static func scene(_ screen: String) -> (PaletteState) -> Void {
        { state in
            let data = session()
            data.chats = people
            let route = ModuleRoute(moduleID: "messages", screenID: screen)
            if screen == "picker" {
                let picker = ChatPicker(route: route, session: data, context: nil)
                picker.loading = false
                picker.filter()
                state.screenStack = [picker]
            } else {
                let reply = ReplyScreen(route: route, session: data, chat: screen == "direct" ? people[0] : group, context: nil)
                reply.lines = history
                if screen == "expanded" {
                    reply.expand()
                    reply.draft = "That works! I’ll meet you all at the restaurant after work. Should I bring anything?"
                }
                state.screenStack = [reply]
            }
        }
    }
}
#endif

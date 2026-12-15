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

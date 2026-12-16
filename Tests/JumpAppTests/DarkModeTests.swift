import AppKit
import Testing
@testable import JumpApp

private func code(_ string: String) -> UInt32 {
    string.utf8.reduce(0) { $0 << 8 | UInt32($1) }
}

private func expectDarkModeProperty(_ event: NSAppleEventDescriptor) throws {
    let object = try #require(event.paramDescriptor(forKeyword: code("----"))?.coerce(toDescriptorType: code("reco")))
    #expect(object.forKeyword(code("seld"))?.typeCodeValue == code("thme"))
    let container = try #require(object.forKeyword(code("from"))?.coerce(toDescriptorType: code("reco")))
    #expect(container.forKeyword(code("seld"))?.typeCodeValue == code("aprp"))
}

@Test func darkModeGetEvent() throws {
    let event = try SystemAppearance.event(pid: 1, set: nil)
    #expect(event.eventClass == code("core"))
    #expect(event.eventID == code("getd"))
    try expectDarkModeProperty(event)
}

@Test(arguments: [true, false]) func darkModeSetEvent(value: Bool) throws {
    let event = try SystemAppearance.event(pid: 1, set: value)
    #expect(event.eventID == code("setd"))
    #expect(event.paramDescriptor(forKeyword: code("data"))?.booleanValue == value)
    try expectDarkModeProperty(event)
}

@MainActor @Test func darkModeRowOnlyMatchesTypedQueries() {
    let module = DarkModeModule()
    #expect(module.rootItems(for: "").isEmpty)
    #expect(module.rootItems(for: "dark").map(\.title) == ["Toggle Dark Mode"])
    #expect(module.rootItems(for: "light").map(\.title) == ["Toggle Dark Mode"])
    #expect(module.rootItems(for: "zzzzqqq").isEmpty)
}

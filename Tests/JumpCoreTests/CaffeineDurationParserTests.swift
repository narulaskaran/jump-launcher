import Foundation
import JumpCore
import Testing

@Test func caffeineParserHandlesValidHoursAndSuffixes() {
    #expect(CaffeineDurationParser.parseHours("1") == .duration(seconds: 3600, hours: 1))
    #expect(CaffeineDurationParser.parseHours("0.5") == .duration(seconds: 1800, hours: 0.5))
    #expect(CaffeineDurationParser.parseHours("2.5") == .duration(seconds: 9000, hours: 2.5))
    #expect(CaffeineDurationParser.parseHours(" 1.5h ") == .duration(seconds: 5400, hours: 1.5))
    #expect(CaffeineDurationParser.parseHours("2 hrs") == .duration(seconds: 7200, hours: 2))
}

@Test func caffeineParserHandlesIndefinite() {
    #expect(CaffeineDurationParser.parseHours("∞") == .indefinite)
    #expect(CaffeineDurationParser.parseHours("indefinite") == .indefinite)
}

@Test func caffeineParserRejectsInvalidValues() {
    if case .invalid = CaffeineDurationParser.parseHours("") {} else { Issue.record("Expected invalid for empty") }
    if case .invalid = CaffeineDurationParser.parseHours("0") {} else { Issue.record("Expected invalid for zero") }
    if case .invalid = CaffeineDurationParser.parseHours("-2") {} else { Issue.record("Expected invalid for negative") }
    if case .invalid = CaffeineDurationParser.parseHours("200") {} else { Issue.record("Expected invalid for > 168h") }
    if case .invalid = CaffeineDurationParser.parseHours("abc") {} else { Issue.record("Expected invalid for text") }
}

@Test func caffeineDurationFormattingIsClean() {
    #expect(CaffeineDurationParser.formatDuration(seconds: 1800) == "30m")
    #expect(CaffeineDurationParser.formatDuration(seconds: 3600) == "1 hour")
    #expect(CaffeineDurationParser.formatDuration(seconds: 9000) == "2h 30m")
}

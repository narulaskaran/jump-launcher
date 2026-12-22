import Foundation
import JumpCore
import Testing

private struct Cases: Decodable {
    struct Match: Decodable {
        let query, title: String
        let score: Int?
    }

    struct Ranking: Decodable {
        struct Entry: Decodable {
            let key: String
            let score, ageSeconds: Double
        }

        let entries: [Entry]
        let order: [String]
    }

    struct Math: Decodable {
        let query: String
        let raw: String?
    }

    let matching: [Match]
    let ranking: [Ranking]
    let math: [Math]

    static func load() throws -> Cases {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let data = try Data(contentsOf: root.appendingPathComponent("Conformance/cases.json"))
        return try JSONDecoder().decode(Self.self, from: data)
    }
}

@Test func sharedMatching() throws {
    let cases = try Cases.load().matching
    try #require(!cases.isEmpty)
    for item in cases {
        #expect(FuzzyMatcher.score(query: item.query, title: item.title) == item.score)
    }
}

@Test func sharedRanking() throws {
    let cases = try Cases.load().ranking
    try #require(!cases.isEmpty)
    let now = Date(timeIntervalSince1970: 1_700_000_000)
    for item in cases {
        let entries = item.entries.map {
            (key: $0.key, score: $0.score, lastUsedAt: now.addingTimeInterval(-$0.ageSeconds))
        }
        #expect(FrecencyScorer.snapshot(entries: entries, now: now).topKeys == item.order)
    }
}

@Test func sharedMath() throws {
    let cases = try Cases.load().math
    try #require(!cases.isEmpty)
    for item in cases {
        #expect(MathEngine.evaluate(item.query)?.rawValue == item.raw)
    }
}

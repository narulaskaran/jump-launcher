import Foundation

/// Pre-folded UTF-8 byte sequence for fast, allocation-free substring and subsequence matching.
public struct FoldedField: Sendable, Hashable {
    let bytes: [UInt8]

    public init(_ source: String) {
        self.bytes = Self.fold(source)
    }

    public var isEmpty: Bool { bytes.isEmpty }

    static func fold(_ source: String) -> [UInt8] {
        guard !source.isEmpty else { return [] }
        if !source.utf8.contains(where: { $0 >= 0x80 }) {
            var out = [UInt8]()
            out.reserveCapacity(source.utf8.count)
            for byte in source.utf8 {
                out.append(byte >= 65 && byte <= 90 ? byte &+ 32 : byte)
            }
            return out
        }
        let folded = source
            .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .lowercased()
        return Array(folded.utf8)
    }
}

/// Pre-parsed query for searching conversations without per-row allocations or ICU calls.
public struct MessageSearchQuery: Sendable {
    public struct Token: Sendable {
        let bytes: [UInt8]
        let phoneDigits: [UInt8]?
    }

    public let isEmpty: Bool
    let fullBytes: [UInt8]
    let tokens: [Token]
    /// Non-nil when the entire query looks like a formatted phone number (e.g. `(415) 555-0123`).
    let phoneQueryDigits: [UInt8]?

    public init(_ raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            self.isEmpty = true
            self.fullBytes = []
            self.tokens = []
            self.phoneQueryDigits = nil
            return
        }
        self.isEmpty = false
        self.fullBytes = FoldedField.fold(trimmed)
        let parts = trimmed.split(whereSeparator: \.isWhitespace)
        self.tokens = parts.compactMap { part in
            let text = String(part)
            let folded = FoldedField.fold(text)
            guard !folded.isEmpty else { return nil }
            let digits = Self.extractPhoneQueryDigits(folded)
            return Token(bytes: folded, phoneDigits: digits)
        }
        let combinedDigits = Self.extractPhoneQueryDigits(fullBytes)
        self.phoneQueryDigits = (combinedDigits?.count ?? 0) >= 2 ? combinedDigits : nil
    }

    private static func extractPhoneQueryDigits(_ bytes: [UInt8]) -> [UInt8]? {
        var digits = [UInt8]()
        digits.reserveCapacity(bytes.count)
        for byte in bytes {
            if byte >= 48 && byte <= 57 {
                digits.append(byte)
            } else if byte == 43 || byte == 45 || byte == 40 || byte == 41 || byte == 46 || byte == 32 || byte == 9 {
                // +, -, (, ), ., space, tab
                continue
            } else {
                return nil
            }
        }
        return digits.isEmpty ? nil : digits
    }
}

/// Pre-indexed search fields for a single conversation, built once off the main actor.
public struct MessageSearchIndex: Sendable {
    public let isGroup: Bool
    let title: FoldedField
    let aliases: [FoldedField]
    let handles: [FoldedField]
    let phoneDigits: [[UInt8]]

    public init(
        isGroup: Bool,
        title: String,
        aliases: [String],
        handles: [String]
    ) {
        self.isGroup = isGroup
        let foldedTitle = FoldedField(title)
        self.title = foldedTitle

        var seenAliases = Set<FoldedField>()
        if !foldedTitle.isEmpty { seenAliases.insert(foldedTitle) }
        var uniqueAliases: [FoldedField] = []
        uniqueAliases.reserveCapacity(aliases.count)
        for raw in aliases {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let folded = FoldedField(trimmed)
            guard !folded.isEmpty, seenAliases.insert(folded).inserted else { continue }
            uniqueAliases.append(folded)
        }
        self.aliases = uniqueAliases

        var seenHandles = Set<FoldedField>()
        var uniqueHandles: [FoldedField] = []
        uniqueHandles.reserveCapacity(handles.count)
        var seenDigits = Set<[UInt8]>()
        var uniqueDigits: [[UInt8]] = []
        for raw in handles {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let folded = FoldedField(trimmed)
            if !folded.isEmpty, seenHandles.insert(folded).inserted {
                uniqueHandles.append(folded)
            }
            if !trimmed.contains("@") {
                let digits = Array(MessageText.phoneDigits(trimmed).utf8)
                if digits.count >= 3, seenDigits.insert(digits).inserted {
                    uniqueDigits.append(digits)
                }
            }
        }
        self.handles = uniqueHandles
        self.phoneDigits = uniqueDigits
    }

    /// Returns a relevance score for `query`, or `nil` if the conversation does not match.
    /// Higher scores rank first; ties break by conversation recency.
    public func score(for query: MessageSearchQuery) -> Int? {
        guard !query.isEmpty, !query.tokens.isEmpty else { return 0 }

        // Whole-query phone number search (e.g. "(415) 555-0123" or "415 555").
        let wholePhoneScore: Int?
        if let queryDigits = query.phoneQueryDigits,
           let phoneScore = bestPhoneScore(queryDigits) {
            wholePhoneScore = phoneScore + (isGroup ? 100 : 250)
        } else {
            wholePhoneScore = nil
        }

        var totalScore = 0
        var allTokensMatched = true
        for token in query.tokens {
            guard let tokenScore = score(token: token) else {
                allTokensMatched = false
                break
            }
            totalScore += tokenScore
        }

        var tokenResult: Int?
        if allTokensMatched {
            var value = totalScore / query.tokens.count
            // Full-query bonus: a multi-word query that matches the title as a whole
            // (e.g. "maya chen" on "Maya Chen") outranks scattered matches across group members.
            if query.tokens.count > 1,
               let fullTitleScore = Self.matchField(query.fullBytes, in: title.bytes, allowFuzzy: false) {
                value += fullTitleScore >= 900 ? 250 : 150
            }
            tokenResult = value
        }

        switch (wholePhoneScore, tokenResult) {
        case let (p?, t?): return max(p, t)
        case let (p?, nil): return p
        case let (nil, t?): return t
        case (nil, nil): return nil
        }
    }

    private func score(token: MessageSearchQuery.Token) -> Int? {
        var best: Int?

        func consider(_ candidate: Int?) {
            guard let candidate else { return }
            if let current = best {
                if candidate > current { best = candidate }
            } else {
                best = candidate
            }
        }

        // 1. Title (highest priority)
        let titleBonus = isGroup ? 350 : 400
        if let raw = Self.matchField(token.bytes, in: title.bytes, allowFuzzy: true) {
            consider(raw + titleBonus)
        }

        // 2. Aliases (nicknames / member names / legacy label)
        let aliasBonus = isGroup ? 150 : 300
        for alias in aliases {
            if let raw = Self.matchField(token.bytes, in: alias.bytes, allowFuzzy: true) {
                consider(raw + aliasBonus)
            }
        }

        // 3. Phone digits (supports formatted input like "415-555" against "+14155550123")
        if let digits = token.phoneDigits, let raw = bestPhoneScore(digits) {
            consider(raw + (isGroup ? 100 : 250))
        }

        // 4. Raw handles (emails / phone strings; no fuzzy subsequence to avoid "@gmail.com" noise)
        let handleBonus = isGroup ? -50 : 0
        for handle in handles {
            if let raw = Self.matchField(token.bytes, in: handle.bytes, allowFuzzy: false) {
                consider(raw + handleBonus)
            }
        }

        return best
    }

    private func bestPhoneScore(_ queryDigits: [UInt8]) -> Int? {
        guard !queryDigits.isEmpty, !phoneDigits.isEmpty else { return nil }
        var best: Int?
        for target in phoneDigits {
            guard queryDigits.count <= target.count else { continue }
            let score: Int?
            if target == queryDigits {
                score = 1000
            } else if Self.hasPrefix(queryDigits, in: target) {
                score = 900
            } else if target.count == 11, target[0] == 49 /* '1' */,
                      Self.hasPrefix(queryDigits, in: target, offset: 1) {
                // North American "+1" country code prefix: "415555" matches "14155550123" as a prefix.
                score = 900
            } else if Self.containsContiguous(queryDigits, in: target) != nil {
                score = 750
            } else {
                score = nil
            }
            if let score, best == nil || score > best! {
                best = score
            }
        }
        return best
    }

    /// Tiered byte-level matcher:
    /// - `1000`: exact
    /// - `900`: prefix
    /// - `800`: word-boundary contiguous match
    /// - `550`: mid-word contiguous substring
    /// - `400`: initials subsequence (every char at a word boundary)
    /// - `250...350`: boundary-anchored fuzzy subsequence
    static func matchField(_ token: [UInt8], in field: [UInt8], allowFuzzy: Bool) -> Int? {
        let tCount = token.count
        let fCount = field.count
        guard tCount > 0, tCount <= fCount else { return nil }

        if tCount == fCount, hasPrefix(token, in: field) {
            return 1000
        }
        if hasPrefix(token, in: field) {
            return 900
        }

        if let bestContiguous = bestContiguousMatch(token, in: field) {
            return bestContiguous
        }

        if allowFuzzy, tCount >= 2 {
            return fuzzySubsequenceScore(token, in: field)
        }
        return nil
    }

    private static func hasPrefix(_ token: [UInt8], in field: [UInt8], offset: Int = 0) -> Bool {
        let tCount = token.count
        guard offset + tCount <= field.count else { return false }
        for i in 0..<tCount where field[offset + i] != token[i] {
            return false
        }
        return true
    }

    private static func containsContiguous(_ token: [UInt8], in field: [UInt8]) -> Int? {
        let tCount = token.count
        let fCount = field.count
        guard tCount > 0, tCount <= fCount else { return nil }
        let first = token[0]
        let limit = fCount - tCount
        var pos = 0
        while pos <= limit {
            if field[pos] == first {
                var matched = true
                var j = 1
                while j < tCount {
                    if field[pos + j] != token[j] {
                        matched = false
                        break
                    }
                    j += 1
                }
                if matched { return pos }
            }
            pos += 1
        }
        return nil
    }

    /// Returns `800` if any contiguous occurrence starts on a word boundary, else `550` if mid-word, else `nil`.
    private static func bestContiguousMatch(_ token: [UInt8], in field: [UInt8]) -> Int? {
        let tCount = token.count
        let fCount = field.count
        let first = token[0]
        let limit = fCount - tCount
        var foundMidWord = false
        var pos = 1 // pos == 0 was already handled by prefix check
        while pos <= limit {
            if field[pos] == first {
                var matched = true
                var j = 1
                while j < tCount {
                    if field[pos + j] != token[j] {
                        matched = false
                        break
                    }
                    j += 1
                }
                if matched {
                    if isBoundary(at: pos, in: field) {
                        return 800
                    }
                    foundMidWord = true
                }
            }
            pos += 1
        }
        return foundMidWord ? 550 : nil
    }

    /// Boundary-anchored subsequence matcher for initials ("mc" -> "Maya Chen")
    /// and compact abbreviations ("dclub" -> "Dinner Club", "jdoe" -> "John Doe").
    private static func fuzzySubsequenceScore(_ token: [UInt8], in field: [UInt8]) -> Int? {
        let tCount = token.count
        let fCount = field.count
        let first = token[0]

        // Find the first word-boundary occurrence of token[0].
        var start = 0
        while start < fCount {
            if field[start] == first && isBoundary(at: start, in: field) {
                break
            }
            start += 1
        }
        guard start < fCount else { return nil }

        // Check if every token character can match at a word boundary (initials match).
        var boundaryPos = start + 1
        var allBoundaries = true
        for ti in 1..<tCount {
            let wanted = token[ti]
            var found = false
            while boundaryPos < fCount {
                if field[boundaryPos] == wanted && isBoundary(at: boundaryPos, in: field) {
                    found = true
                    boundaryPos += 1
                    break
                }
                boundaryPos += 1
            }
            if !found {
                allBoundaries = false
                break
            }
        }
        if allBoundaries {
            return 400
        }

        // Otherwise, greedy subsequence from `start`, counting boundary hits and consecutive runs.
        var pos = start + 1
        var lastMatch = start
        var boundaryHits = 1
        var consecutiveHits = 0
        for ti in 1..<tCount {
            let wanted = token[ti]
            var found = false
            while pos < fCount {
                if field[pos] == wanted {
                    if pos == lastMatch + 1 { consecutiveHits += 1 }
                    if isBoundary(at: pos, in: field) { boundaryHits += 1 }
                    lastMatch = pos
                    pos += 1
                    found = true
                    break
                }
                pos += 1
            }
            if !found { return nil }
        }
        // Favor matches with multiple word-boundary hits (e.g. "jdoe" -> "John Doe")
        // or contiguous runs over scattered characters.
        if boundaryHits >= 2 { return 350 }
        if consecutiveHits >= max(1, tCount / 2) { return 300 }
        return 250
    }

    private static func isBoundary(at index: Int, in field: [UInt8]) -> Bool {
        if index == 0 { return true }
        let prev = field[index - 1]
        // Non-ASCII-alphanumeric separator (space, punctuation, @, -, ., _, +, etc.)
        let isAlphaNum = (prev >= 48 && prev <= 57) || (prev >= 97 && prev <= 122) || prev >= 0x80
        return !isAlphaNum
    }
}

/// Ranks conversations by relevance score descending, breaking ties by recency.
public enum MessageMatcher: Sendable {
    public static func rank<Item>(
        _ items: [Item],
        for query: String,
        limit: Int = 100,
        indexOf: (Item) -> MessageSearchIndex
    ) -> [Item] {
        guard limit > 0, !items.isEmpty else { return [] }
        let parsed = MessageSearchQuery(query)
        guard !parsed.isEmpty else {
            return Array(items.prefix(limit))
        }

        var scored: [(score: Int, recency: Int)] = []
        scored.reserveCapacity(min(items.count, limit * 2))
        for recency in items.indices {
            if let value = indexOf(items[recency]).score(for: parsed) {
                scored.append((value, recency))
            }
        }
        scored.sort { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            return lhs.recency < rhs.recency
        }
        let count = min(scored.count, limit)
        var result: [Item] = []
        result.reserveCapacity(count)
        for i in 0..<count {
            result.append(items[scored[i].recency])
        }
        return result
    }
}

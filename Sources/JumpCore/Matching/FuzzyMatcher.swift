import Foundation

private func foldedLowerASCII(_ byte: UInt8) -> UInt8 {
    if byte >= 65, byte <= 90 { return byte &+ 32 }
    return byte
}

private func foldedLowercasedASCIIBytes<Bytes: Collection>(_ bytes: Bytes) -> [UInt8] where Bytes.Element == UInt8 {
    var lowered = [UInt8]()
    lowered.reserveCapacity(bytes.count)
    for byte in bytes {
        lowered.append(foldedLowerASCII(byte))
    }
    return lowered
}

/// Case-insensitive subsequence scorer for palette titles.
///
/// Bands:
/// - `1000` — folded exact match
/// - `850...979` — folded prefix (longer coverage scores higher)
/// - `500...849` — contiguous match (word / camelCase boundary above mid-word)
/// - `1...499` — gapped subsequence, with boundary bonuses and gap penalties
///
/// `nil` means the query is not a subsequence of the title, any alternate
/// name, or any keyword.
public enum FuzzyMatcher: Sendable {
    public static func score(
        query: String,
        title: String,
        alternateNames: [String] = [],
        keywords: [String] = []
    ) -> Int? {
        if query.isEmpty { return nil }
        if query.utf8.contains(where: { $0 >= 0x80 }) {
            return scoreUnicode(
                query: query,
                title: title,
                alternateNames: alternateNames,
                keywords: keywords
            )
        }
        let queryBytes = lowercasedASCIIBytes(query)
        var best: Int?
        func consider(_ candidate: String) {
            let value: Int?
            if candidate.utf8.contains(where: { $0 >= 0x80 }) {
                value = score(query: FoldedString(query), candidate: FoldedString(candidate))
            } else {
                var storage = candidate
                value = storage.withUTF8 { target in
                    queryBytes.withUnsafeBufferPointer { queryBuffer in
                        scoreASCII(query: queryBuffer, target: target)
                    }
                }
            }
            guard let value else { return }
            if let best, value <= best { return }
            best = value
        }
        consider(title)
        if best == 1000 { return best }
        for name in alternateNames {
            consider(name)
            if best == 1000 { return best }
        }
        for keyword in keywords {
            consider(keyword)
            if best == 1000 { return best }
        }
        return best
    }

    private static func scoreUnicode(
        query: String,
        title: String,
        alternateNames: [String],
        keywords: [String]
    ) -> Int? {
        let foldedQuery = FoldedString(query)
        if foldedQuery.units.isEmpty { return nil }
        var best: Int?
        func consider(_ candidate: String) {
            guard let value = score(query: foldedQuery, candidate: FoldedString(candidate)) else { return }
            if let best, value <= best { return }
            best = value
        }
        consider(title)
        if best == 1000 { return best }
        for name in alternateNames {
            consider(name)
            if best == 1000 { return best }
        }
        for keyword in keywords {
            consider(keyword)
            if best == 1000 { return best }
        }
        return best
    }

    private static func score(query: FoldedString, candidate: FoldedString) -> Int? {
        let queryUnits = query.units
        let target = candidate.units
        if queryUnits.isEmpty || target.isEmpty { return nil }
        if queryUnits.count > target.count { return nil }
        if queryUnits == target { return 1000 }
        if target.starts(with: queryUnits) {
            return prefixScore(matched: queryUnits.count, total: target.count)
        }
        if let contiguous = contiguousUnits(queryUnits, target, boundary: candidate.boundary) {
            return contiguous
        }
        return subsequenceScore(query: queryUnits, target: target, boundary: candidate.boundary)
    }

    private static func scoreASCII(query: UnsafeBufferPointer<UInt8>, target: UnsafeBufferPointer<UInt8>) -> Int? {
        let queryCount = query.count
        let targetCount = target.count
        if queryCount == 0 || targetCount == 0 || queryCount > targetCount { return nil }
        if equalLowercased(query, target) { return 1000 }
        if hasLowercasedPrefix(query, target) {
            return prefixScore(matched: queryCount, total: targetCount)
        }
        if let contiguous = contiguousASCII(query, target) { return contiguous }
        return subsequenceASCII(query, target)
    }

    private static func equalLowercased(_ query: UnsafeBufferPointer<UInt8>, _ target: UnsafeBufferPointer<UInt8>) -> Bool {
        guard query.count == target.count else { return false }
        for index in query.indices where lowerASCII(query[index]) != lowerASCII(target[index]) {
            return false
        }
        return true
    }

    private static func hasLowercasedPrefix(_ query: UnsafeBufferPointer<UInt8>, _ target: UnsafeBufferPointer<UInt8>) -> Bool {
        guard query.count < target.count else { return false }
        for index in query.indices where lowerASCII(query[index]) != lowerASCII(target[index]) {
            return false
        }
        return true
    }

    private static func contiguousASCII(_ query: UnsafeBufferPointer<UInt8>, _ target: UnsafeBufferPointer<UInt8>) -> Int? {
        let queryCount = query.count
        let targetCount = target.count
        guard queryCount > 0, queryCount <= targetCount else { return nil }
        let first = lowerASCII(query[0])
        var best: Int?
        var start = 0
        while start + queryCount <= targetCount {
            if lowerASCII(target[start]) == first {
                var matches = true
                var offset = 1
                while offset < queryCount {
                    if lowerASCII(target[start + offset]) != lowerASCII(query[offset]) {
                        matches = false
                        break
                    }
                    offset += 1
                }
                if matches {
                    let value = contiguousScore(
                        start: start,
                        queryLength: queryCount,
                        targetLength: targetCount,
                        atBoundary: isASCIIBoundary(at: start, bytes: target)
                    )
                    if best == nil || value > best! { best = value }
                }
            }
            start += 1
        }
        return best
    }

    private static func subsequenceASCII(_ query: UnsafeBufferPointer<UInt8>, _ target: UnsafeBufferPointer<UInt8>) -> Int? {
        var search = 0
        for index in query.indices {
            let wanted = lowerASCII(query[index])
            var found = false
            while search < target.count {
                if lowerASCII(target[search]) == wanted {
                    found = true
                    search += 1
                    break
                }
                search += 1
            }
            if !found { return nil }
        }

        var queryUnits = [UInt32]()
        var targetUnits = [UInt32]()
        var boundary = [Bool]()
        queryUnits.reserveCapacity(query.count)
        targetUnits.reserveCapacity(target.count)
        boundary.reserveCapacity(target.count)
        for byte in lowercasedASCIIBytes(query) {
            queryUnits.append(UInt32(byte))
        }
        for index in target.indices {
            let current = target[index]
            let previous: UInt8? = index > 0 ? target[index - 1] : nil
            let next: UInt8? = index + 1 < target.count ? target[index + 1] : nil
            targetUnits.append(UInt32(lowerASCII(current)))
            boundary.append(FoldedString.isASCIIBoundary(previous: previous, current: current, next: next))
        }
        return subsequenceScore(query: queryUnits, target: targetUnits, boundary: boundary)
    }

    private static func contiguousUnits(_ query: [UInt32], _ target: [UInt32], boundary: [Bool]) -> Int? {
        let queryCount = query.count
        let targetCount = target.count
        guard queryCount > 0, queryCount <= targetCount else { return nil }
        var best: Int?
        var start = 0
        while start + queryCount <= targetCount {
            var matches = true
            for offset in 0..<queryCount where query[offset] != target[start + offset] {
                matches = false
                break
            }
            if matches {
                let atBoundary = start < boundary.count && boundary[start]
                let value = contiguousScore(
                    start: start,
                    queryLength: queryCount,
                    targetLength: targetCount,
                    atBoundary: atBoundary
                )
                if best == nil || value > best! { best = value }
            }
            start += 1
        }
        return best
    }

    /// Contiguous hits stay below prefixes and above gapped subsequences.
    private static func contiguousScore(start: Int, queryLength: Int, targetLength: Int, atBoundary: Bool) -> Int {
        let coverage = (queryLength * 40) / max(targetLength, 1)
        let lead = min(start, 36)
        let base = atBoundary ? 790 : 560
        return min(849, max(500, base - lead + coverage))
    }

    private static func lowerASCII(_ byte: UInt8) -> UInt8 {
        foldedLowerASCII(byte)
    }

    private static func lowercasedASCIIBytes(_ string: String) -> [UInt8] {
        var mutable = string
        return mutable.withUTF8 { lowercasedASCIIBytes($0) }
    }

    private static func lowercasedASCIIBytes(_ bytes: UnsafeBufferPointer<UInt8>) -> [UInt8] {
        foldedLowercasedASCIIBytes(bytes)
    }

    private static func isASCIIBoundary(at index: Int, bytes: UnsafeBufferPointer<UInt8>) -> Bool {
        if index == 0 { return true }
        let previous = bytes[index - 1]
        let current = bytes[index]
        let next: UInt8? = index + 1 < bytes.count ? bytes[index + 1] : nil
        return FoldedString.isASCIIBoundary(previous: previous, current: current, next: next)
    }

    /// Prefixes that are not exact land in `850...979`.
    private static func prefixScore(matched: Int, total: Int) -> Int {
        guard total > 0 else { return 850 }
        let bonus = (matched * 129) / total
        return min(979, 850 + bonus)
    }

    private static func subsequenceScore(query: [UInt32], target: [UInt32], boundary: [Bool]) -> Int? {
        let queryCount = query.count
        let targetCount = target.count
        if queryCount == 0 || queryCount > targetCount { return nil }

        let base = 15
        let boundaryBonus = 70
        let consecutiveBonus = 40
        let streakBonus = 6
        let gapPenalty = 8
        let leadPenalty = 3
        let startBonus = 20
        let maxLeadPenalty = 36

        var previousScore = [Int](repeating: 0, count: targetCount)
        var nextScore = [Int](repeating: 0, count: targetCount)
        var previousStreak = [Int](repeating: 0, count: targetCount)
        var nextStreak = [Int](repeating: 0, count: targetCount)
        var previousValid = [Bool](repeating: false, count: targetCount)
        var nextValid = [Bool](repeating: false, count: targetCount)

        var foundFirst = false
        for index in 0..<targetCount where target[index] == query[0] {
            var value = base
            if boundary[index] { value += boundaryBonus }
            if index == 0 { value += startBonus }
            value -= min(index * leadPenalty, maxLeadPenalty)
            previousScore[index] = value
            previousStreak[index] = 1
            previousValid[index] = true
            foundFirst = true
        }
        if !foundFirst { return nil }
        if queryCount == 1 {
            return normalize(best(previousScore, valid: previousValid), queryLength: queryCount, targetLength: targetCount)
        }

        for queryIndex in 1..<queryCount {
            for index in 0..<targetCount {
                nextValid[index] = false
                nextStreak[index] = 0
                nextScore[index] = 0
            }

            var bestAdjusted = 0
            var hasAdjusted = false
            var matched = false
            let wanted = query[queryIndex]

            for index in 0..<targetCount {
                if target[index] == wanted, hasAdjusted {
                    let fromGap = bestAdjusted - index * gapPenalty
                    var chosen = fromGap
                    var streak = 1
                    if index > 0, previousValid[index - 1] {
                        let continued = previousStreak[index - 1] + 1
                        let fromConsecutive = previousScore[index - 1]
                            + consecutiveBonus
                            + min(previousStreak[index - 1], 8) * streakBonus
                        if fromConsecutive >= chosen {
                            chosen = fromConsecutive
                            streak = continued
                        }
                    }
                    var value = chosen + base
                    if boundary[index] { value += boundaryBonus }
                    nextScore[index] = value
                    nextStreak[index] = streak
                    nextValid[index] = true
                    matched = true
                }

                if previousValid[index] {
                    let adjusted = previousScore[index] + (index + 1) * gapPenalty
                    if !hasAdjusted || adjusted > bestAdjusted {
                        bestAdjusted = adjusted
                        hasAdjusted = true
                    }
                }
            }

            if !matched { return nil }
            swap(&previousScore, &nextScore)
            swap(&previousStreak, &nextStreak)
            swap(&previousValid, &nextValid)
        }

        return normalize(best(previousScore, valid: previousValid), queryLength: queryCount, targetLength: targetCount)
    }

    private static func best(_ scores: [Int], valid: [Bool]) -> Int {
        var bestScore: Int?
        for index in scores.indices where valid[index] {
            let value = scores[index]
            if let bestScore, value <= bestScore { continue }
            bestScore = value
        }
        return bestScore ?? 0
    }

    /// Maps a raw gapped score into `1...499`, below every contiguous match.
    private static func normalize(_ raw: Int, queryLength: Int, targetLength: Int) -> Int {
        guard queryLength > 0 else { return 1 }
        let coverage = queryLength * 36 / max(targetLength, 1)
        let adjusted = raw + coverage
        let perCharacter = Double(max(0, adjusted)) / Double(queryLength)
        let scaled = Int((perCharacter / 80.0) * 499.0)
        return min(499, max(1, scaled))
    }
}

/// Case-folded match units plus word / camelCase boundary flags.
private struct FoldedString {
    var units: [UInt32]
    var boundary: [Bool]

    init(units: [UInt32], boundary: [Bool]) {
        self.units = units
        self.boundary = boundary
    }

    init(_ source: String) {
        if let ascii = Self.ascii(source) {
            self = ascii
            return
        }
        self = Self.unicode(source)
    }

    private static func ascii(_ source: String) -> FoldedString? {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(source.utf8.underestimatedCount)
        for byte in source.utf8 {
            if byte >= 0x80 { return nil }
            bytes.append(byte)
        }

        var units: [UInt32] = []
        var boundary: [Bool] = []
        units.reserveCapacity(bytes.count)
        boundary.reserveCapacity(bytes.count)
        let lowered = foldedLowercasedASCIIBytes(bytes)
        for index in bytes.indices {
            let current = bytes[index]
            let previous: UInt8? = index > 0 ? bytes[index - 1] : nil
            let next: UInt8? = index + 1 < bytes.count ? bytes[index + 1] : nil
            units.append(UInt32(lowered[index]))
            boundary.append(isASCIIBoundary(previous: previous, current: current, next: next))
        }
        return FoldedString(units: units, boundary: boundary)
    }

    private static func unicode(_ source: String) -> FoldedString {
        let normalized = source.precomposedStringWithCanonicalMapping
        let characters = Array(normalized)
        var units: [UInt32] = []
        var boundary: [Bool] = []
        units.reserveCapacity(characters.count)
        boundary.reserveCapacity(characters.count)

        for index in characters.indices {
            let piece = String(characters[index])
                .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
                .lowercased()
            let startsBoundary = isUnicodeBoundary(characters, index)
            var first = true
            for scalar in piece.unicodeScalars {
                units.append(scalar.value)
                boundary.append(first && startsBoundary)
                first = false
            }
        }
        return FoldedString(units: units, boundary: boundary)
    }

    private static func isASCIIAlphanumeric(_ byte: UInt8) -> Bool {
        (byte >= 48 && byte <= 57) || (byte >= 65 && byte <= 90) || (byte >= 97 && byte <= 122)
    }

    private static func isASCIIDigit(_ byte: UInt8) -> Bool {
        byte >= 48 && byte <= 57
    }

    private static func isASCIIUpper(_ byte: UInt8) -> Bool {
        byte >= 65 && byte <= 90
    }

    private static func isASCIILower(_ byte: UInt8) -> Bool {
        byte >= 97 && byte <= 122
    }

    fileprivate static func isASCIIBoundary(previous: UInt8?, current: UInt8, next: UInt8?) -> Bool {
        guard let previous else { return true }
        if !isASCIIAlphanumeric(previous) { return true }
        if isASCIILower(previous), isASCIIUpper(current) { return true }
        if isASCIIDigit(previous) != isASCIIDigit(current),
           isASCIIAlphanumeric(previous),
           isASCIIAlphanumeric(current) {
            return true
        }
        if isASCIIUpper(previous), isASCIIUpper(current), let next, isASCIILower(next) {
            return true
        }
        return false
    }

    private static func isUnicodeBoundary(_ characters: [Character], _ index: Int) -> Bool {
        if index == 0 { return true }
        let previous = characters[index - 1]
        let current = characters[index]
        if !isUnicodeAlphanumeric(previous) { return true }
        if previous.isLowercase, current.isUppercase { return true }
        if previous.isNumber != current.isNumber,
           isUnicodeAlphanumeric(previous),
           isUnicodeAlphanumeric(current) {
            return true
        }
        if previous.isUppercase, current.isUppercase,
           index + 1 < characters.count, characters[index + 1].isLowercase {
            return true
        }
        return false
    }

    private static func isUnicodeAlphanumeric(_ character: Character) -> Bool {
        character.isLetter || character.isNumber
    }
}

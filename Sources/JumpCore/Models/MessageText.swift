import Foundation

public enum MessageText {
    /// Read just the first length-prefixed UTF-8 string in a Messages typedstream.
    /// Never instantiate archived classes or display trailing archive metadata.
    public static func decode(_ data: Data) -> String? {
        guard data.starts(with: [4, 11] + Array("streamtyped".utf8)),
              let name = data.range(of: Data("NSString".utf8)),
              let marker = data.range(of: Data([0x01, 0x2b]), in: name.upperBound..<min(data.endIndex, name.upperBound + 24))
        else { return nil }
        var bytes = data[marker.upperBound...]
        guard let tag = bytes.popFirst() else { return nil }
        let count: Int
        switch tag {
        case 0...127: count = Int(tag)
        case 0x81, 0x82:
            let size = tag == 0x81 ? 2 : 4
            guard bytes.count >= size else { return nil }
            count = bytes.prefix(size).reversed().reduce(0) { ($0 << 8) | Int($1) }
            bytes = bytes.dropFirst(size)
        default: return nil
        }
        guard count > 0, count <= bytes.count else { return nil }
        return String(bytes: bytes.prefix(count), encoding: .utf8)
    }

    public static func isChat(_ guid: String) -> Bool {
        let parts = guid.split(separator: ";", omittingEmptySubsequences: false)
        return parts.count == 3 && ["iMessage", "any"].contains(parts[0]) && ["+", "-"].contains(parts[1])
            && !parts[2].isEmpty && !guid.utf8.contains(0)
    }

    public static func key(_ handle: String) -> String {
        if handle.contains("@") { return handle.lowercased() }
        let digits = phoneDigits(handle)
        return digits.isEmpty ? handle.lowercased() : digits
    }

    /// Extract ASCII digits from a phone handle, stopping before dial pauses or extensions
    /// such as `,123`, `;ext=4`, or `ext. 4` so contact numbers still match chat.db handles.
    public static func phoneDigits(_ value: String) -> String {
        let lower = value.lowercased()
        var end = lower.endIndex
        for marker in [";", ",", "ext"] {
            if let range = lower.range(of: marker), range.lowerBound < end {
                end = range.lowerBound
            }
        }
        var digits = ""
        digits.reserveCapacity(16)
        for byte in lower[..<end].utf8 where byte >= 48 && byte <= 57 {
            digits.append(Character(UnicodeScalar(byte)))
        }
        return digits
    }
}

/// Contact aliases are for lookup only. Sending always uses the original chat GUID.
public struct MessageContacts: Sendable {
    public struct Entry: Sendable, Equatable {
        public let name: String
        public let nickname: String
    }

    private var entries: [String: Entry] = [:]
    private var ambiguous: Set<String> = []

    public init() {}

    private static func key(_ address: String) -> String {
        let value = address.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = MessageText.key(value)
        guard !key.contains("@") else { return key }
        // North American numbers are often saved without the calling code.
        // Never suffix-match arbitrary international numbers.
        if key.count == 10, !value.hasPrefix("+"), key.first != "0", key.first != "1" {
            return "1" + key
        }
        return key
    }

    private static func normalizedName(_ name: String) -> String {
        name.split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
            .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .lowercased()
    }

    public mutating func add(_ address: String, name: String, nickname: String = "") {
        let key = Self.key(address)
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedNickname = nickname.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty, !trimmedName.isEmpty, !ambiguous.contains(key) else { return }
        guard let existing = entries[key] else {
            entries[key] = Entry(name: trimmedName, nickname: trimmedNickname)
            return
        }
        // Duplicate cards for one person (e.g. iCloud + Google) share a name: merge them,
        // tolerating case, diacritic, and whitespace differences.
        if Self.normalizedName(existing.name) == Self.normalizedName(trimmedName) {
            let prefersNew = !existing.name.utf8.contains(where: { $0 >= 0x80 })
                && trimmedName.utf8.contains(where: { $0 >= 0x80 })
            let preferredName = prefersNew ? trimmedName : existing.name
            let preferredNickname = existing.nickname.isEmpty ? trimmedNickname : existing.nickname
            entries[key] = Entry(name: preferredName, nickname: preferredNickname)
        } else {
            entries[key] = nil
            ambiguous.insert(key)
        }
    }

    public subscript(_ address: String) -> Entry? { entries[Self.key(address)] }
}

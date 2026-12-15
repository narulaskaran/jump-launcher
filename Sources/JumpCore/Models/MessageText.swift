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
        let digits = handle.filter(\.isNumber)
        return digits.isEmpty ? handle.lowercased() : digits
    }
}

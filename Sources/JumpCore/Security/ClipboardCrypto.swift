import CryptoKit
import Foundation

public enum ClipboardCryptoError: Error, Equatable, Sendable {
    case sealFailed
}

/// Two purpose-bound keys derived from the 256-bit clipboard master key.
/// `payloadKey` encrypts row bytes. `dedupKey` is only used for HMAC dedup.
public struct DerivedClipboardKeys: Sendable {
    public let payloadKey: SymmetricKey
    public let dedupKey: SymmetricKey

    public init(masterKey: SymmetricKey) {
        self.payloadKey = HKDF<SHA256>.deriveKey(
            inputKeyMaterial: masterKey,
            salt: Data(),
            info: Data("jump-clipboard-aesgcm-v1".utf8),
            outputByteCount: 32
        )
        self.dedupKey = HKDF<SHA256>.deriveKey(
            inputKeyMaterial: masterKey,
            salt: Data(),
            info: Data("jump-clipboard-hmac-v1".utf8),
            outputByteCount: 32
        )
    }
}

public enum ClipboardCipher: Sendable {
    /// AES-GCM with a fresh random nonce. Additional authenticated data is
    /// `v1|<recordID>|<kind>|<field>` so ciphertext cannot be swapped across rows or columns.
    public static func seal(
        _ plaintext: Data,
        using key: SymmetricKey,
        recordID: UUID,
        kind: ClipboardItemKind,
        field: String
    ) throws -> Data {
        let sealed = try AES.GCM.seal(
            plaintext,
            using: key,
            authenticating: authenticatedData(recordID: recordID, kind: kind, field: field)
        )
        guard let combined = sealed.combined else {
            throw ClipboardCryptoError.sealFailed
        }
        return combined
    }

    public static func open(
        _ combined: Data,
        using key: SymmetricKey,
        recordID: UUID,
        kind: ClipboardItemKind,
        field: String
    ) throws -> Data {
        let box = try AES.GCM.SealedBox(combined: combined)
        return try AES.GCM.open(
            box,
            using: key,
            authenticating: authenticatedData(recordID: recordID, kind: kind, field: field)
        )
    }

    static func authenticatedData(recordID: UUID, kind: ClipboardItemKind, field: String) -> Data {
        Data("v1|\(recordID.uuidString)|\(kind.rawValue)|\(field)".utf8)
    }
}

public enum ContentHasher: Sendable {
    /// Unicode NFC, with `\r\n` and `\r` folded to `\n`. Whitespace is preserved.
    public static func normalizeText(_ text: String) -> String {
        text.precomposedStringWithCanonicalMapping
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
    }

    public static func makePreview(_ text: String, maxChars: Int = 512) -> String {
        let normalized = normalizeText(text)
        if maxChars <= 0 { return "" }
        if normalized.count <= maxChars { return normalized }
        return String(normalized.prefix(maxChars))
    }

    /// Base64 HMAC-SHA256. This is a keyed MAC, not a plaintext hash.
    public static func computeMAC(data: Data, using dedupKey: SymmetricKey) -> String {
        let code = HMAC<SHA256>.authenticationCode(for: data, using: dedupKey)
        return Data(code).base64EncodedString()
    }

    public static func computeTextMAC(_ text: String, using dedupKey: SymmetricKey) -> String {
        computeMAC(data: Data(normalizeText(text).utf8), using: dedupKey)
    }
}

import CryptoKit
import Foundation
import JumpCore
import Testing

private func keyBytes(_ key: SymmetricKey) -> Data {
    key.withUnsafeBytes { Data($0) }
}

@Test func clipboardHKDFSeparatesPayloadAndDedupKeys() {
    let master = SymmetricKey(size: .bits256)
    let derived = DerivedClipboardKeys(masterKey: master)
    let again = DerivedClipboardKeys(masterKey: master)
    let other = DerivedClipboardKeys(masterKey: SymmetricKey(size: .bits256))
    #expect(keyBytes(derived.payloadKey) != keyBytes(derived.dedupKey))
    #expect(keyBytes(derived.payloadKey) == keyBytes(again.payloadKey))
    #expect(keyBytes(derived.dedupKey) == keyBytes(again.dedupKey))
    #expect(keyBytes(derived.payloadKey) != keyBytes(other.payloadKey))
    #expect(keyBytes(derived.payloadKey).count == 32)
    #expect(keyBytes(derived.dedupKey).count == 32)
}

@Test func clipboardCipherRoundTripsAndRejectsTamperingAndAADSwaps() throws {
    let keys = DerivedClipboardKeys(masterKey: SymmetricKey(size: .bits256))
    let record = UUID()
    let other = UUID()
    let plaintext = Data("secret token".utf8)
    let sealed = try ClipboardCipher.seal(plaintext, using: keys.payloadKey, recordID: record, kind: .text, field: "payload")
    let opened = try ClipboardCipher.open(sealed, using: keys.payloadKey, recordID: record, kind: .text, field: "payload")
    #expect(opened == plaintext)

    var tampered = sealed
    tampered[tampered.index(before: tampered.endIndex)] ^= 0x01
    #expect(throws: (any Error).self) {
        try ClipboardCipher.open(tampered, using: keys.payloadKey, recordID: record, kind: .text, field: "payload")
    }
    #expect(throws: (any Error).self) {
        try ClipboardCipher.open(sealed, using: keys.dedupKey, recordID: record, kind: .text, field: "payload")
    }
    #expect(throws: (any Error).self) {
        try ClipboardCipher.open(sealed, using: keys.payloadKey, recordID: other, kind: .text, field: "payload")
    }
    #expect(throws: (any Error).self) {
        try ClipboardCipher.open(sealed, using: keys.payloadKey, recordID: record, kind: .image, field: "payload")
    }
    #expect(throws: (any Error).self) {
        try ClipboardCipher.open(sealed, using: keys.payloadKey, recordID: record, kind: .text, field: "preview")
    }
    #expect(throws: (any Error).self) {
        try ClipboardCipher.open(Data([0, 1, 2]), using: keys.payloadKey, recordID: record, kind: .text, field: "payload")
    }
}

@Test func contentHasherNormalizesBeforeKeyedMACAndPreview() {
    let key = DerivedClipboardKeys(masterKey: SymmetricKey(size: .bits256)).dedupKey
    let other = DerivedClipboardKeys(masterKey: SymmetricKey(size: .bits256)).dedupKey
    #expect(ContentHasher.normalizeText("a\r\nb\rc") == "a\nb\nc")
    #expect(ContentHasher.normalizeText("  a  ") == "  a  ")
    let composed = "\u{00e9}"
    let decomposed = "e\u{0301}"
    #expect(ContentHasher.normalizeText(composed) == ContentHasher.normalizeText(decomposed))
    let mac = ContentHasher.computeTextMAC("a\r\nb", using: key)
    #expect(mac == ContentHasher.computeTextMAC("a\nb", using: key))
    #expect(ContentHasher.computeTextMAC(composed, using: key) == ContentHasher.computeTextMAC(decomposed, using: key))
    #expect(ContentHasher.computeTextMAC("  pin  ", using: key) != ContentHasher.computeTextMAC("pin", using: key))
    #expect(ContentHasher.computeTextMAC("pin", using: key) != ContentHasher.computeTextMAC("pin", using: other))
    #expect(mac.count == 44)

    let preview = ContentHasher.makePreview(String(repeating: "é", count: 600))
    #expect(preview.count == 512)
    #expect(ContentHasher.makePreview("  hi \r\n") == "  hi \n")
    #expect(ContentHasher.makePreview("abcdef", maxChars: 0) == "")
    #expect(ContentHasher.computeMAC(data: Data("abc".utf8), using: key) == ContentHasher.computeTextMAC("abc", using: key))
}

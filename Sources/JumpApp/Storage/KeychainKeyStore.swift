import CryptoKit
import Foundation
import Security

enum KeychainKeyState: Sendable {
    case ready(SymmetricKey)
    case locked
    case aclDenied
    case missingKeyWithExistingData
    case error(OSStatus)
}

enum KeychainKeyStoreError: Error, Sendable {
    case storeFailed(OSStatus)
    case unexpectedKeyLength(Int)
}

final class KeychainKeyStore: @unchecked Sendable {
    private let service: String
    private let account: String

    init(service: String, account: String = "master-key") {
        self.service = service
        self.account = account
    }

    func loadOrCreateKey(hasExistingEncryptedRecords: Bool) -> KeychainKeyState {
        switch queryExistingKey() {
        case .success(let data):
            guard data.count == 32 else {
                return .error(errSecDecode)
            }
            return .ready(SymmetricKey(data: data))
        case .locked:
            return .locked
        case .aclDenied:
            return .aclDenied
        case .notFound:
            guard !hasExistingEncryptedRecords else {
                return .missingKeyWithExistingData
            }
            let key = SymmetricKey(size: .bits256)
            do {
                try storeKey(key)
                return .ready(key)
            } catch let KeychainKeyStoreError.storeFailed(status) {
                return .error(status)
            } catch {
                return .error(errSecInternalComponent)
            }
        case .failure(let status):
            return .error(status)
        }
    }

    func resetAndCreateNewKey() throws -> SymmetricKey {
        deleteExistingItem()
        let key = SymmetricKey(size: .bits256)
        try storeKey(key)
        return key
    }

    // MARK: - Private

    private enum QueryOutcome {
        case success(Data)
        case notFound
        case locked
        case aclDenied
        case failure(OSStatus)
    }

    private func queryExistingKey() -> QueryOutcome {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
            kSecUseDataProtectionKeychain as String: false,
        ]

        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)

        switch status {
        case errSecSuccess:
            guard let data = item as? Data else {
                return .failure(errSecInternalComponent)
            }
            return .success(data)
        case errSecItemNotFound:
            return .notFound
        case errSecInteractionNotAllowed:
            return .locked
        case errSecAuthFailed, errSecUserCanceled:
            return .aclDenied
        default:
            return .failure(status)
        }
    }

    private func storeKey(_ key: SymmetricKey) throws {
        let keyData = symmetricKeyBytes(key)
        guard keyData.count == 32 else {
            throw KeychainKeyStoreError.unexpectedKeyLength(keyData.count)
        }

        let addQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecValueData as String: keyData,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock,
            kSecUseDataProtectionKeychain as String: false,
        ]

        let status = SecItemAdd(addQuery as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw KeychainKeyStoreError.storeFailed(status)
        }
    }

    private func deleteExistingItem() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecUseDataProtectionKeychain as String: false,
        ]
        let status = SecItemDelete(query as CFDictionary)
        if status != errSecSuccess, status != errSecItemNotFound {
            // Best-effort delete before recreating the master key.
        }
    }

    private func symmetricKeyBytes(_ key: SymmetricKey) -> Data {
        key.withUnsafeBytes { buffer in
            Data(buffer)
        }
    }
}
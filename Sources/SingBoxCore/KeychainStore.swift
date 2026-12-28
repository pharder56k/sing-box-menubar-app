import Foundation
import Security

public enum KeychainError: Error, LocalizedError, Equatable, Sendable {
    case unexpectedStatus(OSStatus)
    case encodingFailed

    public var errorDescription: String? {
        switch self {
        case .unexpectedStatus(let status):
            if let message = SecCopyErrorMessageString(status, nil) as String? {
                return L10n.f("core_error.keychain_status_detail", Int(status), message)
            }
            return L10n.f("core_error.keychain_status", Int(status))
        case .encodingFailed:
            return L10n.t("core_error.keychain_encoding_failed")
        }
    }
}

public enum KeychainAccount: String, Sendable {
    case apiSecret = "api-bearer-secret"
    case subscriptionToken = "subscription-token"
    case webdavPassword = "webdav-password"
    case syncPassphrase = "sync-passphrase"
}

internal protocol KeychainOperations: Sendable {
    func update(query: [String: Any], attributes: [String: Any]) -> OSStatus
    func add(query: [String: Any]) -> OSStatus
    func copyData(query: [String: Any]) -> (OSStatus, Data?)
    func delete(query: [String: Any]) -> OSStatus
    func hasMatch(query: [String: Any]) -> OSStatus
}

private struct SystemKeychainOperations: KeychainOperations {
    func update(query: [String: Any], attributes: [String: Any]) -> OSStatus {
        SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
    }

    func add(query: [String: Any]) -> OSStatus {
        SecItemAdd(query as CFDictionary, nil)
    }

    func copyData(query: [String: Any]) -> (OSStatus, Data?) {
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        return (status, item as? Data)
    }

    func delete(query: [String: Any]) -> OSStatus {
        SecItemDelete(query as CFDictionary)
    }

    func hasMatch(query: [String: Any]) -> OSStatus {
        var item: CFTypeRef?
        return SecItemCopyMatching(query as CFDictionary, &item)
    }
}

public final class KeychainStore: Sendable {
    public static let defaultService = "com.harder.sing-box-menubar"

    public let service: String
    private let ops: any KeychainOperations

    public init(service: String = KeychainStore.defaultService) {
        self.service = service
        self.ops = SystemKeychainOperations()
    }

    internal init(service: String = KeychainStore.defaultService, ops: any KeychainOperations) {
        self.service = service
        self.ops = ops
    }

    private static func isACLConflictStatus(_ status: OSStatus) -> Bool {
        status == errSecAuthFailed || status == errSecInteractionNotAllowed
    }

    public func save(_ secret: String, for account: KeychainAccount) throws {
        guard let encoded = secret.data(using: .utf8) else {
            throw KeychainError.encodingFailed
        }

        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account.rawValue
        ]

        let attributes: [String: Any] = [
            kSecValueData as String: encoded,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]

        let updateStatus = ops.update(query: query, attributes: attributes)
        if updateStatus == errSecSuccess {
            return
        }

        var addQuery = query
        addQuery[kSecValueData as String] = encoded
        addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly

        if updateStatus == errSecItemNotFound {
            let addStatus = ops.add(query: addQuery)
            guard addStatus == errSecSuccess else {
                throw KeychainError.unexpectedStatus(addStatus)
            }
            return
        }

        // Ad-hoc signed upgrades have a new CDHash; updating an item created by an older build
        // can fail with errSecAuthFailed (-25293) or errSecInteractionNotAllowed (-25308).
        // Recreate the entry under the current binary's ownership via delete + add.
        if Self.isACLConflictStatus(updateStatus) {
            let deleteStatus = ops.delete(query: query)
            guard deleteStatus == errSecSuccess || deleteStatus == errSecItemNotFound else {
                throw KeychainError.unexpectedStatus(deleteStatus)
            }
            let addStatus = ops.add(query: addQuery)
            guard addStatus == errSecSuccess else {
                throw KeychainError.unexpectedStatus(addStatus)
            }
            return
        }

        throw KeychainError.unexpectedStatus(updateStatus)
    }

    public func read(for account: KeychainAccount) throws -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account.rawValue,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]

        let (status, data) = ops.copyData(query: query)
        if status == errSecItemNotFound {
            return nil
        }
        guard status == errSecSuccess else {
            throw KeychainError.unexpectedStatus(status)
        }
        guard let data, let value = String(data: data, encoding: .utf8) else {
            throw KeychainError.encodingFailed
        }
        return value
    }

    public func delete(for account: KeychainAccount) throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account.rawValue
        ]
        let status = ops.delete(query: query)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw KeychainError.unexpectedStatus(status)
        }
    }

    public func hasValue(for account: KeychainAccount) -> Bool {
        // Query attributes only so checking existence never triggers a macOS Keychain ACL prompt
        // on ad-hoc signed binaries reading CLI-created items.
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account.rawValue,
            kSecReturnAttributes as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        let status = ops.hasMatch(query: query)
        return status == errSecSuccess
    }
}

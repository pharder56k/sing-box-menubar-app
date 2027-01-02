import Foundation
import Security

public enum KeychainError: Error, LocalizedError, Equatable, Sendable {
    case unexpectedStatus(OSStatus)
    case encodingFailed

    public var statusCode: OSStatus? {
        switch self {
        case .unexpectedStatus(let status):
            return status
        case .encodingFailed:
            return nil
        }
    }

    /// True when macOS Keychain denied reading/updating due to ACL or code-signing mismatch
    /// (`errSecAuthFailed` -25293), non-interactive denial (`errSecInteractionNotAllowed` -25308),
    /// or user canceling the Keychain prompt (`errSecUserCanceled` -128).
    public var isAccessDenied: Bool {
        switch self {
        case .unexpectedStatus(let status):
            return status == errSecAuthFailed
                || status == errSecInteractionNotAllowed
                || status == errSecUserCanceled
        case .encodingFailed:
            return false
        }
    }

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

/// Outcome of the most recent Keychain read attempt for `api-bearer-secret`,
/// preserving ACL/permission denial semantics so callers never confuse an
/// unreadable Keychain entry with a missing or empty secret.
public enum APISecretReadState: Equatable, Sendable {
    case unread
    case found
    case notFound
    case accessDenied(KeychainError)
    case failed(KeychainError)

    public var isAccessDenied: Bool {
        if case .accessDenied = self { return true }
        return false
    }

    public var error: KeychainError? {
        switch self {
        case .accessDenied(let err), .failed(let err):
            return err
        case .unread, .found, .notFound:
            return nil
        }
    }
}

/// High-level API authentication issue surfaced to the dashboard banner and connection tests.
public enum APIAuthIssue: Equatable, Sendable {
    /// macOS Keychain denied reading `api-bearer-secret` (e.g., new ad-hoc signed build CDHash mismatch).
    case keychainAccessDenied(status: OSStatus?)
    /// Reading `api-bearer-secret` from Keychain failed with a non-ACL error.
    case keychainReadFailed(KeychainError)
    /// Local sing-box core rejected the API Bearer secret (missing or mismatched).
    case secretMismatch(detail: String)

    public var bannerMessage: String {
        switch self {
        case .keychainAccessDenied:
            return L10n.t("panel.banner.auth_keychain_denied")
        case .keychainReadFailed(let err):
            return L10n.f("panel.banner.auth_keychain_failed", err.localizedDescription)
        case .secretMismatch:
            return L10n.t("panel.banner.auth_secret_mismatch")
        }
    }

    /// Classifies a connection/RPC error combined with the secret provider's latest read state.
    /// Returns `nil` for non-auth errors (such as connection refused or transport offline).
    public static func classify(error: Error, secretReadState: APISecretReadState) -> APIAuthIssue? {
        if let keychainError = error as? KeychainError {
            return keychainError.isAccessDenied
                ? .keychainAccessDenied(status: keychainError.statusCode)
                : .keychainReadFailed(keychainError)
        }
        guard case ProxyBackendError.unauthorized(let detail) = error else {
            return nil
        }
        switch secretReadState {
        case .accessDenied(let err):
            return .keychainAccessDenied(status: err.statusCode)
        case .failed(let err):
            return .keychainReadFailed(err)
        case .unread, .found, .notFound:
            return .secretMismatch(detail: detail)
        }
    }

    /// Produces a retryable `APIAuthIssue` when saving a newly rotated secret to Keychain fails,
    /// keeping the dashboard repair action available for one-click self-healing.
    public static func fromKeychainSaveFailure(_ error: Error) -> APIAuthIssue {
        if let keychainError = error as? KeychainError {
            return keychainError.isAccessDenied
                ? .keychainAccessDenied(status: keychainError.statusCode)
                : .keychainReadFailed(keychainError)
        }
        return .secretMismatch(detail: error.localizedDescription)
    }
}

/// Per-connection Keychain reader that loads `api-bearer-secret` once off the MainActor
/// and reuses it across all RPCs/streams of that client to avoid repeated Keychain ACL prompts.
/// Caches successful reads (`.found` or `.notFound`), while recording ACL/auth read errors
/// in `lastReadState` without caching them so subsequent calls can retry after re-saving or authorization.
public final class CachedAPISecretProvider: @unchecked Sendable {
    private let lock = NSLock()
    private let keychain: KeychainStore
    private var hasLoaded = false
    private var cachedSecret: String?
    private var _lastReadState: APISecretReadState = .unread

    public init(keychain: KeychainStore) {
        self.keychain = keychain
    }

    public var lastReadState: APISecretReadState {
        lock.lock()
        defer { lock.unlock() }
        return _lastReadState
    }

    public func readSecret() -> String? {
        lock.lock()
        if hasLoaded {
            let value = cachedSecret
            lock.unlock()
            return value
        }
        lock.unlock()

        do {
            let loaded = try keychain.read(for: .apiSecret)
            lock.lock()
            if !hasLoaded {
                cachedSecret = loaded
                hasLoaded = true
                if let loaded, !loaded.isEmpty {
                    _lastReadState = .found
                } else {
                    _lastReadState = .notFound
                }
            }
            let result = cachedSecret
            lock.unlock()
            return result
        } catch let keychainError as KeychainError {
            // Do not cache transient or ACL/auth errors (anything other than errSecItemNotFound,
            // which KeychainStore.read returns as `nil` without throwing), but record exact state
            // so auth failures are never misreported as a missing/empty secret.
            lock.lock()
            if !hasLoaded {
                _lastReadState = keychainError.isAccessDenied
                    ? .accessDenied(keychainError)
                    : .failed(keychainError)
            }
            lock.unlock()
            return nil
        } catch {
            lock.lock()
            if !hasLoaded {
                _lastReadState = .failed(.encodingFailed)
            }
            lock.unlock()
            return nil
        }
    }

    public func invalidate() {
        lock.lock()
        hasLoaded = false
        cachedSecret = nil
        _lastReadState = .unread
        lock.unlock()
    }
}

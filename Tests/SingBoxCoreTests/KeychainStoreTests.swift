import Foundation
import Security
import Testing
@testable import SingBoxCore

private final class MockKeychainOperations: KeychainOperations, @unchecked Sendable {
    private let lock = NSLock()
    var updateStatus: OSStatus = errSecSuccess
    var addStatus: OSStatus = errSecSuccess
    var deleteStatus: OSStatus = errSecSuccess
    var copyResult: (OSStatus, Data?) = (errSecItemNotFound, nil)
    var hasMatchStatus: OSStatus = errSecItemNotFound

    private(set) var events: [String] = []
    private(set) var storedData: Data?

    func update(query: [String: Any], attributes: [String: Any]) -> OSStatus {
        lock.lock()
        defer { lock.unlock() }
        events.append("update")
        if updateStatus == errSecSuccess {
            storedData = attributes[kSecValueData as String] as? Data
        }
        return updateStatus
    }

    func add(query: [String: Any]) -> OSStatus {
        lock.lock()
        defer { lock.unlock() }
        events.append("add")
        if addStatus == errSecSuccess {
            storedData = query[kSecValueData as String] as? Data
        }
        return addStatus
    }

    func copyData(query: [String: Any]) -> (OSStatus, Data?) {
        lock.lock()
        defer { lock.unlock() }
        events.append("copyData")
        return copyResult
    }

    func delete(query: [String: Any]) -> OSStatus {
        lock.lock()
        defer { lock.unlock() }
        events.append("delete")
        if deleteStatus == errSecSuccess {
            storedData = nil
        }
        return deleteStatus
    }

    func hasMatch(query: [String: Any]) -> OSStatus {
        lock.lock()
        defer { lock.unlock() }
        events.append("hasMatch")
        return hasMatchStatus
    }
}

@Suite("KeychainStore ACL Recovery & Error Semantics")
struct KeychainStoreTests {
    @Test("save recovers via SecItemDelete + SecItemAdd on errSecAuthFailed (-25293) and errSecInteractionNotAllowed (-25308)")
    func saveRecoversFromACLConflictStatuses() throws {
        for conflictStatus in [errSecAuthFailed, errSecInteractionNotAllowed] {
            let mock = MockKeychainOperations()
            mock.updateStatus = conflictStatus
            mock.deleteStatus = errSecSuccess
            mock.addStatus = errSecSuccess

            let store = KeychainStore(service: "com.harder.test", ops: mock)
            try store.save("fresh-secret-value", for: .apiSecret)

            #expect(mock.events == ["update", "delete", "add"])
            #expect(mock.storedData == Data("fresh-secret-value".utf8))
        }
    }

    @Test("save adds directly when SecItemUpdate returns errSecItemNotFound")
    func saveAddsWhenItemNotFound() throws {
        let mock = MockKeychainOperations()
        mock.updateStatus = errSecItemNotFound
        mock.addStatus = errSecSuccess

        let store = KeychainStore(service: "com.harder.test", ops: mock)
        try store.save("initial-secret", for: .apiSecret)

        #expect(mock.events == ["update", "add"])
        #expect(mock.storedData == Data("initial-secret".utf8))
    }

    @Test("save does not delete existing item on unrelated update error and never leaks secret in error description")
    func saveDoesNotDeleteOnNonACLStatus() {
        let mock = MockKeychainOperations()
        mock.updateStatus = errSecUserCanceled

        let store = KeychainStore(service: "com.harder.test", ops: mock)
        let secret = "super-sensitive-do-not-leak-9876"
        do {
            try store.save(secret, for: .apiSecret)
            Issue.record("Expected save to throw on errSecUserCanceled")
        } catch let error as KeychainError {
            #expect(error == .unexpectedStatus(errSecUserCanceled))
            #expect(mock.events == ["update"])
            #expect(error.localizedDescription.contains(secret) == false)
        } catch {
            Issue.record("Unexpected error type: \(error)")
        }
    }

    @Test("read returns nil on errSecItemNotFound and throws KeychainError on errSecAuthFailed")
    func readDistinguishesMissingFromACLAuthFailure() throws {
        let missingMock = MockKeychainOperations()
        missingMock.copyResult = (errSecItemNotFound, nil)
        let missingStore = KeychainStore(service: "com.harder.test", ops: missingMock)
        #expect(try missingStore.read(for: .apiSecret) == nil)

        let authFailMock = MockKeychainOperations()
        authFailMock.copyResult = (errSecAuthFailed, nil)
        let authFailStore = KeychainStore(service: "com.harder.test", ops: authFailMock)
        do {
            _ = try authFailStore.read(for: .apiSecret)
            Issue.record("Expected read to throw on errSecAuthFailed")
        } catch let error as KeychainError {
            #expect(error == .unexpectedStatus(errSecAuthFailed))
            #expect(error.isAccessDenied == true)
            #expect(error.statusCode == errSecAuthFailed)
        }
    }

    @Test("KeychainError.isAccessDenied distinguishes ACL denials (-25293, -25308, -128) from missing or unrelated statuses")
    func keychainErrorAccessDeniedClassification() {
        for deniedStatus in [errSecAuthFailed, errSecInteractionNotAllowed, errSecUserCanceled] {
            let err = KeychainError.unexpectedStatus(deniedStatus)
            #expect(err.isAccessDenied == true)
            #expect(err.statusCode == deniedStatus)
        }

        for nonDeniedStatus in [errSecItemNotFound, errSecDuplicateItem, errSecParam, errSecIO] {
            let err = KeychainError.unexpectedStatus(nonDeniedStatus)
            #expect(err.isAccessDenied == false)
            #expect(err.statusCode == nonDeniedStatus)
        }

        #expect(KeychainError.encodingFailed.isAccessDenied == false)
        #expect(KeychainError.encodingFailed.statusCode == nil)
    }

    @Test("CachedAPISecretProvider distinguishes found, notFound, and ACL accessDenied without swallowing errors")
    func cachedAPISecretProviderPreservesAccessDeniedAndRetriesAfterRecovery() {
        // 1. Missing item caches .notFound and classifies unauthorized as secretMismatch
        let missingMock = MockKeychainOperations()
        missingMock.copyResult = (errSecItemNotFound, nil)
        let missingProvider = CachedAPISecretProvider(
            keychain: KeychainStore(service: "com.harder.test", ops: missingMock)
        )
        #expect(missingProvider.lastReadState == .unread)
        #expect(missingProvider.readSecret() == nil)
        #expect(missingProvider.lastReadState == .notFound)
        // Second call hits cache without another Keychain read
        #expect(missingProvider.readSecret() == nil)
        #expect(missingMock.events == ["copyData"])

        let missingAuthIssue = APIAuthIssue.classify(
            error: ProxyBackendError.unauthorized("invalid authorization"),
            secretReadState: missingProvider.lastReadState
        )
        #expect(missingAuthIssue == .secretMismatch(detail: "invalid authorization"))

        // 2. ACL denial (-25293 / -25308 / -128) is recorded without caching and classifies as keychainAccessDenied
        for deniedStatus in [errSecAuthFailed, errSecInteractionNotAllowed, errSecUserCanceled] {
            let deniedMock = MockKeychainOperations()
            deniedMock.copyResult = (deniedStatus, nil)
            let deniedProvider = CachedAPISecretProvider(
                keychain: KeychainStore(service: "com.harder.test", ops: deniedMock)
            )
            #expect(deniedProvider.readSecret() == nil)
            #expect(deniedProvider.lastReadState == .accessDenied(.unexpectedStatus(deniedStatus)))
            #expect(deniedProvider.lastReadState.isAccessDenied == true)

            let issue = APIAuthIssue.classify(
                error: ProxyBackendError.unauthorized("invalid authorization"),
                secretReadState: deniedProvider.lastReadState
            )
            #expect(issue == .keychainAccessDenied(status: deniedStatus))
            #expect(issue?.bannerMessage.isEmpty == false)

            // Non-auth transport error must not be misclassified as an auth issue
            let transportIssue = APIAuthIssue.classify(
                error: ProxyBackendError.transport("connection refused"),
                secretReadState: deniedProvider.lastReadState
            )
            #expect(transportIssue == nil)

            // Because ACL errors are not cached, recovery succeeds on the next read
            deniedMock.copyResult = (errSecSuccess, Data("recovered-secret-42".utf8))
            #expect(deniedProvider.readSecret() == "recovered-secret-42")
            #expect(deniedProvider.lastReadState == .found)
            // Subsequent read uses cache (total 2 copyData calls)
            #expect(deniedProvider.readSecret() == "recovered-secret-42")
            #expect(deniedMock.events == ["copyData", "copyData"])
        }
    }

    @Test("Keychain save failure after secret rotation preserves retryable APIAuthIssue and recovers on retry")
    func keychainSaveFailurePreservesRetryableAuthIssueAndRecovers() throws {
        let mock = MockKeychainOperations()
        let store = KeychainStore(service: "com.harder.test", ops: mock)

        // 1. User cancels Keychain prompt during save -> retryable .keychainAccessDenied
        mock.updateStatus = errSecUserCanceled
        let firstRotatedSecret = "first-rotated-secret-never-leak-aaaa"
        do {
            try store.save(firstRotatedSecret, for: .apiSecret)
            Issue.record("Expected save to throw on errSecUserCanceled")
        } catch {
            let issue = APIAuthIssue.fromKeychainSaveFailure(error)
            #expect(issue == .keychainAccessDenied(status: errSecUserCanceled))
            #expect(issue.bannerMessage.isEmpty == false)
            #expect(!error.localizedDescription.contains(firstRotatedSecret))
        }

        // 2. Transient Keychain I/O error -> retryable .keychainReadFailed
        mock.updateStatus = errSecIO
        do {
            try store.save(firstRotatedSecret, for: .apiSecret)
            Issue.record("Expected save to throw on errSecIO")
        } catch {
            let issue = APIAuthIssue.fromKeychainSaveFailure(error)
            #expect(issue == .keychainReadFailed(.unexpectedStatus(errSecIO)))
        }

        // 3. User clicks one-click repair again -> ACL conflict delete+add takeover succeeds and provider reads new secret
        mock.updateStatus = errSecAuthFailed
        mock.deleteStatus = errSecSuccess
        mock.addStatus = errSecSuccess
        let secondRotatedSecret = "second-rotated-secret-recovered-bbbb"
        try store.save(secondRotatedSecret, for: .apiSecret)
        mock.copyResult = (errSecSuccess, mock.storedData)

        let provider = CachedAPISecretProvider(keychain: store)
        #expect(provider.readSecret() == secondRotatedSecret)
        #expect(provider.lastReadState == .found)
    }
}

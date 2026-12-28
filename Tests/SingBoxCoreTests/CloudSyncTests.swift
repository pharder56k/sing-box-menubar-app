import Foundation
import Testing
@testable import SingBoxCore

// MARK: - Mock WebDAV URLProtocol

final class WebDAVMockProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var handler: (@Sendable (URLRequest) -> (Int, Data))?
    nonisolated(unsafe) static var responseHeaders: (@Sendable (URLRequest) -> [String: String])?
    nonisolated(unsafe) static var requests: [URLRequest] = []

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.requests.append(request)
        let (status, body) = Self.handler?(request) ?? (500, Data())
        var headers = Self.responseHeaders?(request) ?? [:]
        if headers["Content-Type"] == nil {
            headers["Content-Type"] = "application/octet-stream"
        }
        let resp = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
        client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

private func mockSession() -> URLSession {
    let cfg = URLSessionConfiguration.ephemeral
    cfg.protocolClasses = [WebDAVMockProtocol.self]
    return URLSession(configuration: cfg)
}

@Suite("SyncCrypto")
struct SyncCryptoTests {
    @Test("encrypt/decrypt round-trip")
    func roundTrip() throws {
        let plain = Data("{\"hello\":\"world\"}".utf8)
        let enc = try SyncCrypto.encrypt(plain, passphrase: "correct horse battery staple")
        #expect(try SyncCrypto.decrypt(enc, passphrase: "correct horse battery staple") == plain)
        let env = try JSONDecoder().decode(SyncCryptoEnvelope.self, from: enc)
        #expect(env.format == "sbmbsync-aes256gcm-v1")
        #expect(env.kdf == "pbkdf2-hmac-sha256")
        #expect(env.iterations == 100_000)
    }

    @Test("random salt/nonce differ")
    func randomness() throws {
        let plain = Data("same".utf8)
        let a = try SyncCrypto.encrypt(plain, passphrase: "pw123456")
        let b = try SyncCrypto.encrypt(plain, passphrase: "pw123456")
        #expect(a != b)
    }

    @Test("wrong passphrase fails")
    func wrongPassphrase() throws {
        let enc = try SyncCrypto.encrypt(Data("x".utf8), passphrase: "right")
        #expect(throws: CloudSyncError.decryptionFailed) { try SyncCrypto.decrypt(enc, passphrase: "wrong") }
    }

    @Test("tampered ciphertext/tag fails")
    func tampered() throws {
        let enc = try SyncCrypto.encrypt(Data("payload".utf8), passphrase: "pw123456")
        var obj = try JSONSerialization.jsonObject(with: enc) as! [String: Any]
        obj["ciphertext"] = Data([0,1,2]).base64EncodedString()
        let bad = try JSONSerialization.data(withJSONObject: obj)
        #expect(throws: CloudSyncError.decryptionFailed) { try SyncCrypto.decrypt(bad, passphrase: "pw123456") }
        var obj2 = try JSONSerialization.jsonObject(with: enc) as! [String: Any]
        obj2["tag"] = Data(repeating: 9, count: 16).base64EncodedString()
        let bad2 = try JSONSerialization.data(withJSONObject: obj2)
        #expect(throws: CloudSyncError.decryptionFailed) { try SyncCrypto.decrypt(bad2, passphrase: "pw123456") }
    }

    @Test("empty passphrase throws missingPassphrase")
    func emptyPassphrase() {
        #expect(throws: CloudSyncError.missingPassphrase) { try SyncCrypto.encrypt(Data("x".utf8), passphrase: "") }
        #expect(throws: CloudSyncError.missingPassphrase) { try SyncCrypto.decrypt(Data("{}".utf8), passphrase: "") }
    }

    @Test("random source errors fail closed")
    func randomFailure() {
        #expect(throws: SyncCryptoError.randomGenerationFailed(-1)) {
            try SyncCrypto.randomBytes(16) { _, _ in -1 }
        }
    }

    @Test("sha256Hex known vector")
    func sha256() {
        #expect(SyncCrypto.sha256Hex(Data("abc".utf8)) == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        #expect(SyncCrypto.sha256Hex(Data()).count == 64)
    }
}

@Suite("AppSettings sync defaults & profile")
struct AppSettingsSyncTests {
    private func make() -> (AppSettings, UserDefaults, String) {
        let name = "com.harder.sync.\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!
        return (AppSettings(defaults: d), d, name)
    }

    @Test("defaults")
    func defaults() {
        let (s, d, name) = make(); defer { d.removePersistentDomain(forName: name) }
        #expect(s.syncBackendKind == .disabled)
        #expect(s.syncICloudDirectoryPath == AppSettings.defaultICloudSyncPath)
        #expect(s.syncWebDAVURL == "")
        #expect(s.syncWebDAVUsername == "")
        #expect(s.syncEncryptionEnabled == true)
        #expect(s.syncIncludeAppProfile == true)
        #expect(s.syncIncludeCoreConfig == true)
        #expect(s.syncAutoApplyAppProfile == true)
        #expect(s.syncAutoCheckEnabled == true)
        #expect(s.syncDeviceName.isEmpty == false)
        #expect(s.lastSyncedRevision == 0)
        #expect(s.lastSyncedAt == nil)
        #expect(s.lastSyncedAppProfileHash == "")
        #expect(s.lastSyncedCoreConfigHash == "")
    }

    @Test("round-trip persistence")
    func roundTrip() {
        let (s, d, name) = make(); defer { d.removePersistentDomain(forName: name) }
        s.syncBackendKind = .webdav; s.syncWebDAVURL = "https://nas.local/dav"; s.syncWebDAVUsername = "alice"
        s.syncEncryptionEnabled = false; s.lastSyncedRevision = 7
        s.lastSyncedAt = Date(timeIntervalSince1970: 1_700_000_000)
        s.syncDeviceName = "MacBook Air"
        let s2 = AppSettings(defaults: d)
        #expect(s2.syncBackendKind == .webdav)
        #expect(s2.syncWebDAVURL == "https://nas.local/dav")
        #expect(s2.syncEncryptionEnabled == false)
        #expect(s2.lastSyncedRevision == 7)
        #expect(s2.lastSyncedAt == Date(timeIntervalSince1970: 1_700_000_000))
        #expect(s2.syncDeviceName == "MacBook Air")
        #expect(SyncBackendKind.allCases.count == 3)
        #expect(SyncBackendKind.icloudDrive.displayName == "iCloud Drive")
    }

    @Test("export/apply round-trip without secrets")
    func exportApply() throws {
        let (s, d, name) = make(); defer { d.removePersistentDomain(forName: name) }
        s.panelTheme = .classic; s.showMenuBarSpeed = false; s.groupOrder = ["a","b"]
        s.hiddenGroupTags = ["x"]; s.proxyEnvTemplate = "export X=1"
        s.subscriptionSources = [SubscriptionSourceConfig(name: "n", urlString: "https://example.com/sub")]
        let snap = s.exportSyncAppProfile()
        let encoded = String(decoding: try JSONEncoder().encode(snap), as: UTF8.self)
        #expect(!encoded.localizedCaseInsensitiveContains("apiSecret"))
        #expect(!encoded.localizedCaseInsensitiveContains("webdav-password"))
        #expect(!encoded.localizedCaseInsensitiveContains("sync-passphrase"))
        #expect(!encoded.localizedCaseInsensitiveContains("Authorization"))

        let (s2, d2, name2) = make(); defer { d2.removePersistentDomain(forName: name2) }
        s2.applySyncAppProfile(snap)
        #expect(s2.panelTheme == .classic)
        #expect(s2.showMenuBarSpeed == false)
        #expect(s2.groupOrder == ["a","b"])
        #expect(s2.hiddenGroupTags == ["x"])
        #expect(s2.proxyEnvTemplate == "export X=1")
        #expect(s2.subscriptionSources.first?.urlString == "https://example.com/sub")
        #expect(s2.exportSyncAppProfile() == snap)
    }

    @Test("snapshot decodes missing fields with defaults")
    func snapshotDefaults() throws {
        let snap = try JSONDecoder().decode(SyncAppProfileSnapshot.self, from: Data("{}".utf8))
        #expect(snap.schemaVersion == 1)
        #expect(snap.panelTheme == .liquidKinetic)
    }
}

@Suite("ICloudDriveSyncBackend")
struct ICloudBackendTests {
    @Test("testConnection + CRUD in temp dir")
    func crud() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("sbmb-sync-\(UUID().uuidString)").path
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let backend = ICloudDriveSyncBackend(directoryPath: dir)
        let msg = try await L10n.withLanguage(.zhHans) {
            try await backend.testConnection()
        }
        #expect(msg.contains("可用"))
        try await backend.writeFile(named: "a.txt", data: Data("hi".utf8))
        #expect(try await backend.readFile(named: "a.txt") == Data("hi".utf8))
        #expect(try await backend.readFile(named: "missing.txt") == nil)
        try await backend.deleteFile(named: "a.txt")
        #expect(try await backend.readFile(named: "a.txt") == nil)
        try await backend.deleteFile(named: "a.txt") // silent success
    }

    @Test("manifest compare-and-swap rejects a stale concurrent writer")
    func conditionalManifestCommit() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("sbmb-cas-\(UUID().uuidString)").path
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let backend = ICloudDriveSyncBackend(directoryPath: dir)
        let first = SyncManifest(revision: 1, updatedAt: Date(), deviceName: "Mac A", encrypted: true)
        try await backend.commitManifest(data: CloudSyncCoordinator.manifestEncoder.encode(first), expectedRevision: nil)
        let second = SyncManifest(revision: 2, updatedAt: Date(), deviceName: "Mac B", encrypted: true)
        do {
            try await backend.commitManifest(data: CloudSyncCoordinator.manifestEncoder.encode(second), expectedRevision: nil)
            Issue.record("stale manifest writer must conflict")
        } catch let error as CloudSyncError {
            if case .conflictDetected = error {} else { Issue.record("unexpected error: \\(error)") }
        }
    }

    @Test("path traversal rejected")
    func traversal() async {
        let backend = ICloudDriveSyncBackend(directoryPath: "/tmp/sbmb-test")
        do { _ = try await backend.readFile(named: "../evil"); Issue.record("should throw") }
        catch let e as CloudSyncError { #expect(e == .invalidFilename("../evil")) }
        catch { Issue.record("wrong error \(error)") }
        do { try await backend.writeFile(named: "a/b", data: Data()); Issue.record("should throw") }
        catch let e as CloudSyncError { #expect(e == .invalidFilename("a/b")) }
        catch { Issue.record("wrong error \(error)") }
    }
}

@Suite("WebDAVSyncBackend", .serialized)
struct WebDAVBackendTests {
    private func reset(_ handler: @escaping @Sendable (URLRequest) -> (Int, Data)) {
        WebDAVMockProtocol.handler = handler
        WebDAVMockProtocol.responseHeaders = nil
        WebDAVMockProtocol.requests = []
    }

    @Test("init rejects non-http scheme, allows LAN http")
    func schemeValidation() {
        #expect(throws: CloudSyncError.unsupportedScheme("ftp")) {
            try WebDAVSyncBackend(baseURL: URL(string: "ftp://nas/dav")!, username: "u", password: "p")
        }
        #expect(throws: CloudSyncError.invalidWebDAVURL) {
            try WebDAVSyncBackend(baseURL: URL(string: "noscheme")!, username: "u", password: "p")
        }
        let ok = try? WebDAVSyncBackend(baseURL: URL(string: "http://192.168.1.10:5005/dav/SingBoxMenuBar")!, username: "u", password: "p")
        #expect(ok != nil)
    }

    @Test("PROPFIND 207 success")
    func propfind207() async throws {
        reset { _ in (207, Data()) }
        let b = try WebDAVSyncBackend(baseURL: URL(string: "https://nas.local/dav")!, username: "u", password: "secretpw", session: mockSession())
        let msg = try await L10n.withLanguage(.zhHans) {
            try await b.testConnection()
        }
        #expect(msg.contains("成功"))
        #expect(WebDAVMockProtocol.requests.first?.httpMethod == "PROPFIND")
        let auth = WebDAVMockProtocol.requests.first?.value(forHTTPHeaderField: "Authorization") ?? ""
        #expect(auth.hasPrefix("Basic "))
        #expect(!auth.contains("secretpw"))
    }

    @Test("PROPFIND 404 auto MKCOL")
    func propfind404Mkcol() async throws {
        reset { req in
            if req.httpMethod == "MKCOL" { return (201, Data()) }
            // first PROPFIND 404, subsequent 207: track via request count
            return (WebDAVMockProtocol.requests.count <= 1 ? 404 : 207, Data())
        }
        let b = try WebDAVSyncBackend(baseURL: URL(string: "https://nas.local/dav")!, username: "u", password: "p", session: mockSession())
        _ = try await b.testConnection()
        #expect(WebDAVMockProtocol.requests.map(\.httpMethod).contains("MKCOL"))
    }

    @Test("GET 404 nil, PUT, DELETE")
    func getPutDelete() async throws {
        reset { req in
            switch req.httpMethod {
            case "GET": return (404, Data())
            case "PUT": return (201, Data())
            case "DELETE": return (404, Data())
            default: return (500, Data())
            }
        }
        let b = try WebDAVSyncBackend(baseURL: URL(string: "https://nas.local/dav")!, username: "u", password: "p", session: mockSession())
        #expect(try await b.readFile(named: "x.json") == nil)
        try await b.writeFile(named: "x.json", data: Data("data".utf8))
        try await b.deleteFile(named: "x.json") // 404 treated success
    }

    @Test("401 throws authenticationFailed without leaking password")
    func auth401() async throws {
        reset { _ in (401, Data("unauthorized".utf8)) }
        let b = try WebDAVSyncBackend(baseURL: URL(string: "https://nas.local/dav")!, username: "u", password: "TOPSECRET", session: mockSession())
        do { _ = try await b.testConnection(); Issue.record("should throw") }
        catch let e as CloudSyncError {
            #expect(e == .authenticationFailed)
            #expect(!(e.errorDescription ?? "").contains("TOPSECRET"))
        }
    }

    @Test("PUT 409 triggers MKCOL then retry")
    func put409MkcolRetry() async throws {
        reset { req in
            if req.httpMethod == "MKCOL" { return (201, Data()) }
            if req.httpMethod == "PUT" {
                return (WebDAVMockProtocol.requests.filter { $0.httpMethod == "PUT" }.count <= 1 ? 409 : 201, Data())
            }
            return (500, Data())
        }
        let b = try WebDAVSyncBackend(baseURL: URL(string: "https://nas.local/dav")!, username: "u", password: "p", session: mockSession())
        try await b.writeFile(named: "x.json", data: Data("d".utf8))
        #expect(WebDAVMockProtocol.requests.map(\.httpMethod) == ["PUT", "MKCOL", "PUT"])
    }

    @Test("existing manifest without an ETag is refused and never forged as If-Match")
    func refusesManifestCommitWithoutETag() async throws {
        let current = SyncManifest(revision: 3, updatedAt: Date(timeIntervalSince1970: 1_700_000_000), deviceName: "Mac A", encrypted: true)
        let body = try CloudSyncCoordinator.manifestEncoder.encode(current)
        reset { request in
            if request.httpMethod == "GET" { return (200, body) }
            return (204, Data())
        }
        WebDAVMockProtocol.responseHeaders = { _ in [:] }
        let backend = try WebDAVSyncBackend(baseURL: URL(string: "https://nas.local/dav")!, username: "u", password: "p", session: mockSession())
        let next = SyncManifest(revision: 4, updatedAt: Date(timeIntervalSince1970: 1_700_000_100), deviceName: "Mac A", encrypted: true)
        do {
            try await backend.commitManifest(data: CloudSyncCoordinator.manifestEncoder.encode(next), expectedRevision: 3)
            Issue.record("missing ETag must refuse the commit")
        } catch let error as CloudSyncError {
            #expect(error == .remoteETagRequired)
        }
        #expect(WebDAVMockProtocol.requests.map(\.httpMethod) == ["GET"])
        for request in WebDAVMockProtocol.requests {
            let match = request.value(forHTTPHeaderField: "If-Match") ?? ""
            #expect(!match.contains("sbmb-rev"))
        }
        let zh = L10n.withLanguage(.zhHans) { CloudSyncError.remoteETagRequired.errorDescription ?? "" }
        let en = L10n.withLanguage(.en) { CloudSyncError.remoteETagRequired.errorDescription ?? "" }
        #expect(zh.contains("ETag"))
        #expect(en.contains("ETag"))
        #expect(zh != "sync_error.remote_etag_required")
        #expect(en != "sync_error.remote_etag_required")
    }
}

@Suite("CloudSyncCoordinator")
struct CoordinatorTests {
    private func tempBackend() -> (ICloudDriveSyncBackend, String) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("sbmb-coord-\(UUID().uuidString)").path
        return (ICloudDriveSyncBackend(directoryPath: dir), dir)
    }
    private func cleanup(_ dir: String) { try? FileManager.default.removeItem(atPath: dir) }

    private func sampleProfile() -> SyncAppProfileSnapshot {
        SyncAppProfileSnapshot(panelTheme: .tactileHardware, showMenuBarSpeed: false, groupOrder: ["g1"])
    }
    private func sampleCore() -> Data { Data("{\"log\":{\"level\":\"info\"}}".utf8) }

    @Test("core config cannot be pushed without encryption")
    func plaintextCoreConfigRejected() async throws {
        let (backend, dir) = tempBackend(); defer { cleanup(dir) }
        do {
            _ = try await CloudSyncCoordinator().push(backend: backend, deviceName: "MacA", passphrase: nil, encrypt: false,
                                                        appProfile: nil, coreConfigData: sampleCore(), expectedBaseRevision: 0)
            Issue.record("core config must require encryption")
        } catch let error as CloudSyncError {
            #expect(error == .encryptionRequiredForCoreConfig)
        }
    }

    @Test("sanitizer strips all local API secrets from sync payload")
    func sanitizeCoreConfig() throws {
        let raw = Data(#"{"services":[{"type":"api","secret":"local"},{"type":"dns","tag":"dns"}],"experimental":{"clash_api":{"secret":"legacy"},"cache_file":{"enabled":true}}}"#.utf8)
        let sanitized = try CloudSyncCoordinator.sanitizeCoreConfigForSync(raw)
        let root = try #require(JSONSerialization.jsonObject(with: sanitized) as? [String: Any])
        #expect((root["services"] as? [[String: Any]])?.map { $0["type"] as? String } == ["dns"])
        let experimental = try #require(root["experimental"] as? [String: Any])
        #expect(experimental["clash_api"] == nil)
        #expect(String(decoding: sanitized, as: UTF8.self).contains("local") == false)
    }

    @Test("plain push → inspect → pull (two machines)")
    func plainTwoMachine() async throws {
        let (backend, dir) = tempBackend(); defer { cleanup(dir) }
        let coord = CloudSyncCoordinator()
        let profile = sampleProfile(); let core = sampleCore()
        let manifest = try await coord.push(backend: backend, deviceName: "MacA", passphrase: "sync-passphrase", encrypt: true,
                                            appProfile: profile, coreConfigData: core, expectedBaseRevision: 0)
        #expect(manifest.revision == 1)
        #expect(manifest.encrypted == true)
        #expect(manifest.appProfileFile?.hasPrefix("app-profile-r1-") == true)
        #expect(manifest.appProfileFile?.hasSuffix(".sbmbsync") == true)

        let plainProfileData = try JSONEncoder().encode(profile) // not needed; use hashes from manifest
        _ = plainProfileData
        let insp = try await coord.inspect(backend: backend, lastSyncedRevision: 0,
                                           localAppProfileHash: "", localCoreConfigHash: "")
        #expect(insp.comparison == .remoteNewer)
        #expect(insp.hasRemoteAppProfileUpdate == true)
        // Date precision through ISO8601 manifest may differ; compare semantic fields
        #expect(insp.remoteManifest?.revision == manifest.revision)
        #expect(insp.remoteManifest?.appProfileSHA256 == manifest.appProfileSHA256)
        #expect(insp.remoteManifest?.coreConfigSHA256 == manifest.coreConfigSHA256)

        let pulled = try await coord.pullAppProfile(backend: backend, manifest: manifest, passphrase: "sync-passphrase")
        #expect(pulled == profile)
        let sanitizedCore = try CloudSyncCoordinator.sanitizeCoreConfigForSync(core)
        #expect(try await coord.pullCoreConfig(backend: backend, manifest: manifest, passphrase: "sync-passphrase") == sanitizedCore)
    }

    @Test("encrypted push → pull, wrong passphrase fails")
    func encryptedTwoMachine() async throws {
        let (backend, dir) = tempBackend(); defer { cleanup(dir) }
        let coord = CloudSyncCoordinator()
        let profile = sampleProfile()
        let manifest = try await coord.push(backend: backend, deviceName: "MacA", passphrase: "sync-secret-123", encrypt: true,
                                            appProfile: profile, coreConfigData: sampleCore(), expectedBaseRevision: 0)
        #expect(manifest.encrypted == true)
        #expect(manifest.appProfileFile?.hasPrefix("app-profile-r1-") == true)
        #expect(manifest.appProfileFile?.hasSuffix(".sbmbsync") == true)
        // plain file must not exist
        #expect(try await backend.readFile(named: "app-profile.json") == nil)
        let pulled = try await coord.pullAppProfile(backend: backend, manifest: manifest, passphrase: "sync-secret-123")
        #expect(pulled == profile)
        do { _ = try await coord.pullAppProfile(backend: backend, manifest: manifest, passphrase: "wrong"); Issue.record("should throw") }
        catch let e as CloudSyncError { #expect(e == .decryptionFailed) }
        catch { Issue.record("wrong error \(error)") }
    }

    @Test("conflict: stale expectedBaseRevision rejected, forceOverwrite allowed")
    func conflict() async throws {
        let (backend, dir) = tempBackend(); defer { cleanup(dir) }
        let coord = CloudSyncCoordinator()
        _ = try await coord.push(backend: backend, deviceName: "MacA", passphrase: nil, encrypt: false,
                                 appProfile: sampleProfile(), coreConfigData: nil, expectedBaseRevision: 0)
        // MacB still at revision 0 tries to push → conflict (remote 1 > 0)
        do {
            _ = try await coord.push(backend: backend, deviceName: "MacB", passphrase: nil, encrypt: false,
                                     appProfile: sampleProfile(), coreConfigData: nil, expectedBaseRevision: 0)
            Issue.record("should throw conflict")
        } catch let e as CloudSyncError {
            if case .conflictDetected(let dev, _, let rev) = e {
                #expect(dev == "MacA"); #expect(rev == 1)
            } else { Issue.record("wrong case \(e)") }
            #expect(!(e.errorDescription ?? "").contains("password"))
        }
        let forced = try await coord.push(backend: backend, deviceName: "MacB", passphrase: nil, encrypt: false,
                                          appProfile: sampleProfile(), coreConfigData: nil, expectedBaseRevision: 0, forceOverwrite: true)
        #expect(forced.revision == 2)
    }

    @Test("inspect noRemote + hash tamper detection")
    func noRemoteAndTamper() async throws {
        let (backend, dir) = tempBackend(); defer { cleanup(dir) }
        let coord = CloudSyncCoordinator()
        let insp = try await coord.inspect(backend: backend, lastSyncedRevision: 0, localAppProfileHash: "", localCoreConfigHash: "")
        #expect(insp.comparison == .noRemote)
        #expect(insp.remoteManifest == nil)

        let manifest = try await coord.push(backend: backend, deviceName: "MacA", passphrase: "sync-passphrase", encrypt: true,
                                            appProfile: sampleProfile(), coreConfigData: sampleCore(), expectedBaseRevision: 0)
        // Tamper remote core config file
        try await backend.writeFile(named: manifest.coreConfigFile!, data: try SyncCrypto.encrypt(Data("{\"evil\":1}".utf8), passphrase: "sync-passphrase"))
        do { _ = try await coord.pullCoreConfig(backend: backend, manifest: manifest, passphrase: "sync-passphrase"); Issue.record("should throw hash mismatch") }
        catch let e as CloudSyncError {
            if case .hashMismatch = e {} else { Issue.record("wrong case \(e)") }
        }
    }

    @Test("inSync when hashes match last synced revision")
    func inSync() async throws {
        let (backend, dir) = tempBackend(); defer { cleanup(dir) }
        let coord = CloudSyncCoordinator()
        let manifest = try await coord.push(backend: backend, deviceName: "MacA", passphrase: "sync-passphrase", encrypt: true,
                                            appProfile: sampleProfile(), coreConfigData: sampleCore(), expectedBaseRevision: 0)
        let insp = try await coord.inspect(backend: backend, lastSyncedRevision: manifest.revision,
                                           localAppProfileHash: manifest.appProfileSHA256 ?? "",
                                           localCoreConfigHash: manifest.coreConfigSHA256 ?? "")
        #expect(insp.comparison == .inSync)
        #expect(insp.hasRemoteAppProfileUpdate == false)
    }

    @Test("preserveExistingRemoteCoreConfig keeps remote core config when pushing app profile only")
    func preserveRemoteCoreConfigOnProfileOnlyPush() async throws {
        let (backend, dir) = tempBackend(); defer { cleanup(dir) }
        let coord = CloudSyncCoordinator()
        let initialCore = sampleCore()
        let passphrase = "shared-passphrase-123"

        // MacA pushes both encrypted App profile and encrypted sing-box core config.
        let m1 = try await coord.push(
            backend: backend,
            deviceName: "MacStudio",
            passphrase: passphrase,
            encrypt: true,
            appProfile: sampleProfile(),
            coreConfigData: initialCore,
            expectedBaseRevision: 0
        )
        #expect(m1.revision == 1)
        #expect(m1.coreConfigFile?.hasPrefix("sing-box-config-r1-") == true)
        #expect(m1.coreConfigFile?.hasSuffix(".sbmbsync") == true)
        #expect(m1.coreConfigSHA256 != nil)

        // MacB updates only App profile with preserveExistingRemoteCoreConfig = true.
        let updatedProfile = SyncAppProfileSnapshot(panelTheme: .classic, showMenuBarSpeed: true, groupOrder: ["hk", "jp"])
        let m2 = try await coord.push(
            backend: backend,
            deviceName: "MacBookAir",
            passphrase: passphrase,
            encrypt: true,
            appProfile: updatedProfile,
            coreConfigData: nil,
            expectedBaseRevision: m1.revision,
            forceOverwrite: false,
            preserveExistingRemoteCoreConfig: true
        )
        #expect(m2.revision == 2)
        #expect(m2.appProfileSHA256 != m1.appProfileSHA256)
        #expect(m2.coreConfigFile == m1.coreConfigFile)
        #expect(m2.coreConfigSHA256 == m1.coreConfigSHA256)

        // Both updated profile and preserved core config pull cleanly.
        #expect(try await coord.pullAppProfile(backend: backend, manifest: m2, passphrase: passphrase) == updatedProfile)
        #expect(try await coord.pullCoreConfig(backend: backend, manifest: m2, passphrase: passphrase) == (try CloudSyncCoordinator.sanitizeCoreConfigForSync(initialCore)))

        // Encryption-mode mismatch must NOT inherit encrypted core config metadata into a plaintext manifest.
        let m3 = try await coord.push(
            backend: backend,
            deviceName: "MacBookAir",
            passphrase: nil,
            encrypt: false,
            appProfile: updatedProfile,
            coreConfigData: nil,
            expectedBaseRevision: m2.revision,
            forceOverwrite: false,
            preserveExistingRemoteCoreConfig: true
        )
        #expect(m3.revision == 3)
        #expect(m3.encrypted == false)
        #expect(m3.coreConfigFile == nil)
        #expect(m3.coreConfigSHA256 == nil)
    }
}

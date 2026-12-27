import Foundation
import Testing
@testable import SingBoxCore

private final class MockSubscriptionHandlerRegistry: @unchecked Sendable {
    typealias Handler = @Sendable (URLRequest) throws -> (HTTPURLResponse, Data)

    private let lock = NSLock()
    private var handlers: [String: Handler] = [:]

    func register(host: String, handler: @escaping Handler) {
        lock.lock()
        handlers[host] = handler
        lock.unlock()
    }

    func unregister(host: String) {
        lock.lock()
        handlers.removeValue(forKey: host)
        lock.unlock()
    }

    func handler(for host: String) -> Handler? {
        lock.lock()
        defer { lock.unlock() }
        return handlers[host]
    }
}

private final class MockSubscriptionURLProtocol: URLProtocol, @unchecked Sendable {
    static let registry = MockSubscriptionHandlerRegistry()

    override class func canInit(with request: URLRequest) -> Bool {
        guard let host = request.url?.host else { return false }
        return registry.handler(for: host) != nil
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        guard let host = request.url?.host else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        guard let handler = Self.registry.handler(for: host) else {
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }

        do {
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            if !data.isEmpty {
                client?.urlProtocol(self, didLoad: data)
            }
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

@Suite("Subscription Traffic Quota Parser & Service")
struct SubscriptionQuotaTests {
    @Test("Parses standard Subscription-Userinfo header accurately including edge cases")
    func parsesSubscriptionUserinfoHeader() {
        let now = Date(timeIntervalSince1970: 1_766_640_000)
        let expireTs = now.timeIntervalSince1970 + 12.5 * 86_400

        let raw = "upload=1073741824; download=2147483648; total=107374182400; expire=\(Int(expireTs));"
        let parsed = SubscriptionQuotaService.parseUserinfoHeader(raw, now: now)
        #expect(parsed != nil)
        #expect(parsed?.uploadBytes == 1_073_741_824)
        #expect(parsed?.downloadBytes == 2_147_483_648)
        #expect(parsed?.usedBytes == 3_221_225_472)
        #expect(parsed?.totalBytes == 107_374_182_400)
        #expect(parsed?.remainingDays(relativeTo: now) == 13)
        #expect(parsed?.source == .headerUserinfo)

        // Case-insensitive keys, missing upload defaults to 0, expire=0 yields nil expiry.
        let minimal = SubscriptionQuotaService.parseUserinfoHeader("DOWNLOAD=536870912; TOTAL=10737418240; EXPIRE=0", now: now)
        #expect(minimal?.uploadBytes == 0)
        #expect(minimal?.downloadBytes == 536_870_912)
        #expect(minimal?.totalBytes == 10_737_418_240)
        #expect(minimal?.expireDate == nil)
        #expect(minimal?.remainingDays(relativeTo: now) == nil)

        // Invalid or total=0 must return nil (never fake quota).
        #expect(SubscriptionQuotaService.parseUserinfoHeader("upload=10; download=20; total=0") == nil)
        #expect(SubscriptionQuotaService.parseUserinfoHeader("not-a-header") == nil)
        #expect(SubscriptionQuotaService.parseUserinfoHeader("") == nil)
    }

    @Test("Parses JSON fallback schemas and returns nil for unsupported payloads")
    func parsesJSONFallbackSchemas() {
        let now = Date(timeIntervalSince1970: 1_766_640_000)

        let directUsedJSON = Data("""
        {
          "used": 16106127360,
          "total": 107374182400,
          "expire": 1798761600
        }
        """.utf8)
        let parsed1 = SubscriptionQuotaService.parseJSONFallback(directUsedJSON, now: now)
        #expect(parsed1?.usedBytes == 16_106_127_360)
        #expect(parsed1?.totalBytes == 107_374_182_400)
        #expect(parsed1?.source == .jsonBody)

        let nestedPanelJSON = Data("""
        {
          "data": {
            "u": 1000000000,
            "d": 4000000000,
            "transfer_enable": 50000000000,
            "expired_at": 1798761600000
          }
        }
        """.utf8)
        let parsed2 = SubscriptionQuotaService.parseJSONFallback(nestedPanelJSON, now: now)
        #expect(parsed2?.uploadBytes == 1_000_000_000)
        #expect(parsed2?.downloadBytes == 4_000_000_000)
        #expect(parsed2?.usedBytes == 5_000_000_000)
        #expect(parsed2?.totalBytes == 50_000_000_000)
        // Millisecond timestamp normalized to seconds.
        #expect(parsed2?.expireTimestamp == 1_798_761_600)

        // Plain YAML / unsupported JSON degrades cleanly to nil.
        #expect(SubscriptionQuotaService.parseJSONFallback(Data("proxies:\n  - name: HK".utf8)) == nil)
        #expect(SubscriptionQuotaService.parseJSONFallback(Data("{\"status\":\"ok\"}".utf8)) == nil)
    }

    @Test("Fetches via HEAD header, falls back to GET JSON, degrades honestly to unavailable, and rejects non-HTTP schemes")
    func serviceFetchWorkflowAndDegradation() async {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockSubscriptionURLProtocol.self]
        let session = URLSession(configuration: config)
        let service = SubscriptionQuotaService(session: session)

        // 1. Empty URL -> .unconfigured; non-HTTP scheme -> .failed.
        #expect(await service.fetchQuota(urlString: "   ") == .unconfigured)
        if case .failed = await service.fetchQuota(urlString: "file:///etc/passwd") {
            // expected
        } else {
            Issue.record("Expected non-HTTP scheme rejection")
        }

        // 2. HEAD returns Subscription-Userinfo and verifies Bearer header is sent.
        let host1 = "sub-header-\(UUID().uuidString.lowercased()).test"
        defer { MockSubscriptionURLProtocol.registry.unregister(host: host1) }
        MockSubscriptionURLProtocol.registry.register(host: host1) { req in
            #expect(req.value(forHTTPHeaderField: "Authorization") == "Bearer test-sub-token")
            let resp = HTTPURLResponse(
                url: req.url!,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: [
                    "Subscription-Userinfo": "upload=1048576; download=2097152; total=10737418240; expire=1798761600"
                ]
            )!
            return (resp, Data())
        }

        let res1 = await service.fetchQuota(urlString: "https://\(host1)/sub", bearerToken: "test-sub-token")
        guard case .available(let info1) = res1 else {
            Issue.record("Expected .available from HEAD header, got \(res1)")
            return
        }
        #expect(info1.source == .headerUserinfo)
        #expect(info1.usedBytes == 3_145_728)
        #expect(info1.totalBytes == 10_737_418_240)

        // 3. HEAD lacks header -> GET returns JSON quota fallback.
        let host2 = "sub-json-\(UUID().uuidString.lowercased()).test"
        defer { MockSubscriptionURLProtocol.registry.unregister(host: host2) }
        MockSubscriptionURLProtocol.registry.register(host: host2) { req in
            if req.httpMethod == "HEAD" {
                let resp = HTTPURLResponse(url: req.url!, statusCode: 405, httpVersion: "HTTP/1.1", headerFields: nil)!
                return (resp, Data())
            }
            let body = Data("{\"used\": 2147483648, \"total\": 21474836480}".utf8)
            let resp = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
            return (resp, body)
        }

        let res2 = await service.fetchQuota(urlString: "https://\(host2)/quota")
        guard case .available(let info2) = res2 else {
            Issue.record("Expected .available from GET JSON fallback, got \(res2)")
            return
        }
        #expect(info2.source == .jsonBody)
        #expect(info2.usedBytes == 2_147_483_648)
        #expect(info2.totalBytes == 21_474_836_480)

        // 4. Endpoint returns neither header nor quota JSON -> .unavailable.
        let host3 = "sub-plain-\(UUID().uuidString.lowercased()).test"
        defer { MockSubscriptionURLProtocol.registry.unregister(host: host3) }
        MockSubscriptionURLProtocol.registry.register(host: host3) { req in
            let resp = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
            return (resp, Data("outbounds: []".utf8))
        }

        let res3 = await service.fetchQuota(urlString: "https://\(host3)/plain")
        if case .unavailable = res3 {
            // expected honest degradation
        } else {
            Issue.record("Expected .unavailable for plain subscription endpoint, got \(res3)")
        }
    }

    @Test("AppSettings persists subscriptionSourcesJSON, defaults empty, and migrates legacy single subscriptionURL")
    func multiSourcePersistenceAndLegacyMigration() {
        let suiteName = "com.harder.sing-box-menubar.subtests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        // Fresh install defaults to empty [] (no hardcoded private IPs/URLs)
        let settings = AppSettings(defaults: defaults)
        #expect(settings.subscriptionSources.isEmpty)

        // Legacy single subscriptionURL migrates seamlessly when subscriptionSourcesJSON is absent
        settings.subscriptionURLString = "https://legacy.example.test/sub"
        #expect(settings.subscriptionSources.count == 1)
        #expect(settings.subscriptionSources[0].urlString == "https://legacy.example.test/sub")
        #expect(settings.subscriptionSources[0].enabled == true)

        // Persisting multi-source JSON array overrides legacy single URL cleanly
        let sources = [
            SubscriptionSourceConfig(id: "vps-a", name: "VPS-A", urlString: "https://a.example.test/sub", enabled: true),
            SubscriptionSourceConfig(id: "vps-b", name: "VPS-B", urlString: "https://b.example.test/sub", enabled: false),
        ]
        settings.subscriptionSources = sources
        #expect(AppSettings(defaults: defaults).subscriptionSources == sources)

        // CLI-style direct JSON string write into `subscriptionSourcesJSON` decodes identically
        let cliJSON = """
        [{"id":"cli-1","name":"Node-1","urlString":"https://one.example.test/sub","enabled":true}]
        """
        defaults.set(cliJSON, forKey: "subscriptionSourcesJSON")
        let reloaded = AppSettings(defaults: defaults).subscriptionSources
        #expect(reloaded.count == 1)
        #expect(reloaded[0].id == "cli-1")
        #expect(reloaded[0].name == "Node-1")
    }

    @Test("fetchQuotas queries enabled sources concurrently via HEAD-first, preserves order, and omits expire=0")
    func concurrentMultiSourceFetchWithZeroExpire() async {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockSubscriptionURLProtocol.self]
        let session = URLSession(configuration: config)
        let service = SubscriptionQuotaService(session: session)

        let hostA = "multi-a-\(UUID().uuidString.lowercased()).test"
        let hostB = "multi-b-\(UUID().uuidString.lowercased()).test"
        defer {
            MockSubscriptionURLProtocol.registry.unregister(host: hostA)
            MockSubscriptionURLProtocol.registry.unregister(host: hostB)
        }

        // Source A: HEAD succeeds with Subscription-Userinfo + expire=0 (no expiry)
        MockSubscriptionURLProtocol.registry.register(host: hostA) { req in
            #expect(req.httpMethod == "HEAD")
            let resp = HTTPURLResponse(
                url: req.url!,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: [
                    "Subscription-Userinfo": "upload=10737418240; download=48640504627; total=500041695232; expire=0"
                ]
            )!
            return (resp, Data())
        }

        // Source B: HEAD returns 405, falls back to GET reading Subscription-Userinfo header (ignoring config body)
        MockSubscriptionURLProtocol.registry.register(host: hostB) { req in
            if req.httpMethod == "HEAD" {
                let resp = HTTPURLResponse(url: req.url!, statusCode: 405, httpVersion: "HTTP/1.1", headerFields: nil)!
                return (resp, Data())
            }
            let resp = HTTPURLResponse(
                url: req.url!,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: [
                    "Subscription-Userinfo": "upload=5368709120; download=16106127360; total=214748364800; expire=0"
                ]
            )!
            return (resp, Data("secret-proxy-config-body-ignored".utf8))
        }

        let sources = [
            SubscriptionSourceConfig(id: "s1", name: "US-West-01", urlString: "https://\(hostA)/sub", enabled: true),
            SubscriptionSourceConfig(id: "s-off", name: "已停用", urlString: "https://disabled.example.test/sub", enabled: false),
            SubscriptionSourceConfig(id: "s2", name: "SG-Auto", urlString: "https://\(hostB)/sub", enabled: true),
        ]

        let snapshots = await service.fetchQuotas(sources: sources)
        #expect(snapshots.count == 2)
        #expect(snapshots[0].sourceID == "s1")
        #expect(snapshots[0].sourceName == "US-West-01")
        #expect(snapshots[0].quota?.source == .headerUserinfo)
        #expect(snapshots[0].quota?.expireDate == nil)
        #expect(snapshots[0].quota?.remainingDays() == nil)
        #expect(SubscriptionQuotaInfo.formatCompactGigabytes(snapshots[0].quota?.usedBytes ?? 0) == "55.3G")
        #expect(SubscriptionQuotaInfo.formatCompactGigabytes(snapshots[0].quota?.totalBytes ?? 0) == "465.7G")

        #expect(snapshots[1].sourceID == "s2")
        #expect(snapshots[1].sourceName == "SG-Auto")
        #expect(snapshots[1].quota?.source == .headerUserinfo)
        #expect(snapshots[1].quota?.expireDate == nil)
        #expect(snapshots[1].quota?.remainingDays() == nil)
        #expect(SubscriptionQuotaInfo.formatCompactGigabytes(snapshots[1].quota?.usedBytes ?? 0) == "20.0G")
        #expect(SubscriptionQuotaInfo.formatCompactGigabytes(snapshots[1].quota?.totalBytes ?? 0) == "200.0G")
    }
}

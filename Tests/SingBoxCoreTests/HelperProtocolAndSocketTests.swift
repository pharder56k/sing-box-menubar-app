import Darwin
import Foundation
import Testing
@testable import SingBoxCore

@Suite("Helper Protocol, Whitelist & Unix Socket Round-Trip")
struct HelperProtocolAndSocketTests {
    @Test("Encodes and decodes JSON-line requests and responses cleanly")
    func wireCodecRoundTrip() throws {
        let req = HelperRequest(command: .updateCore, targetVersion: "v1.14.9")
        let encodedReq = try HelperWireCodec.encodeLine(req)
        #expect(encodedReq.last == 0x0A)
        let decodedReq = try HelperWireCodec.decodeLine(HelperRequest.self, from: encodedReq)
        #expect(decodedReq == req)

        let status = HelperStatusPayload(
            running: true,
            pid: 4242,
            coreVersion: "1.14.8",
            backupVersion: "1.14.7",
            externalConflictPIDs: [],
            configPath: "/Library/Application Support/sing-box-menubar/core/config.json",
            cacheDBModifiedAt: Date(timeIntervalSince1970: 1_766_640_000),
            helperVersion: HelperConstants.helperVersion
        )
        let resp = HelperResponse.success(
            message: "ok",
            status: status,
            steps: ["step1_sha256_verified:v1.14.9"]
        )
        let encodedResp = try HelperWireCodec.encodeLine(resp)
        #expect(encodedResp.last == 0x0A)
        let decodedResp = try HelperWireCodec.decodeLine(HelperResponse.self, from: encodedResp)
        #expect(decodedResp == resp)
    }

    @Test("Rejects unknown commands and path traversal arguments")
    func whitelistAndPathTraversalRejection() {
        for badCmd in ["exec", "shell", "../start", "start;rm", "status/extra", ""] {
            let req = HelperRequest(rawCommand: badCmd)
            if case .success = req.validate() {
                Issue.record("Expected rejection for command '\(badCmd)'")
            }
        }

        for badVersion in ["../1.14.9", "1.14.9/bin", "1.14.9;whoami", "v1.14.9\\foo", "not-a-version"] {
            let req = HelperRequest(command: .updateCore, targetVersion: badVersion)
            switch req.validate() {
            case .failure(.invalidTargetVersion):
                break
            default:
                Issue.record("Expected invalidTargetVersion for '\(badVersion)'")
            }
        }

        for goodVersion in ["1.14.9", "v1.14.9", "v1.15.0-beta.6"] {
            let req = HelperRequest(command: .updateCore, targetVersion: goodVersion)
            switch req.validate() {
            case .success(.updateCore):
                break
            default:
                Issue.record("Expected valid version '\(goodVersion)'")
            }
        }
    }

    @Test("Reports helperNotInstalled gracefully when socket file is absent")
    func missingSocketReportsHelperNotInstalled() async {
        let missingPath = "/tmp/singbox-helper-nonexistent-\(UUID().uuidString).sock"
        let client = HelperSocketClient(socketPath: missingPath)
        #expect(client.isHelperInstalled() == false)

        do {
            _ = try await client.getStatus()
            Issue.record("Expected helperNotInstalled error")
        } catch let error as HelperClientError {
            #expect(error == .helperNotInstalled(socketPath: missingPath))
            #expect(error.isNotInstalled == true)
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }

    @Test("Performs real Unix Domain Socket round-trip, whitelist rejection, and UID enforcement")
    func realUnixSocketRoundTripAndSecurity() async throws {
        // Keep socket path short (< 104 bytes sun_path limit on macOS).
        let shortID = String(UUID().uuidString.prefix(8))
        let sockPath = "/tmp/sb-hlp-\(shortID).sock"
        defer { _ = Darwin.unlink(sockPath) }

        let mockStatus = HelperStatusPayload(
            running: true,
            pid: 9001,
            coreVersion: "1.14.8",
            backupVersion: "1.14.7",
            externalConflictPIDs: [],
            configPath: "/tmp/test/config.json",
            cacheDBModifiedAt: nil
        )

        let server = HelperUnixSocketServer(
            socketPath: sockPath,
            allowedUID: getuid(),
            handler: { request in
                if request.command == HelperCommand.status.rawValue {
                    return .success(message: "alive", status: mockStatus)
                }
                return .failure(code: .unknownCommand, message: "unexpected")
            }
        )
        try server.start()
        defer { server.stop() }

        // Verify socket file permissions are strictly 0600.
        let attrs = try FileManager.default.attributesOfItem(atPath: sockPath)
        let perms = (attrs[.posixPermissions] as? NSNumber)?.uint16Value ?? 0
        #expect((perms & 0o777) == 0o600)

        let client = HelperSocketClient(socketPath: sockPath)
        #expect(client.isHelperInstalled() == true)

        // 1. Valid status round-trip
        let receivedStatus = try await client.getStatus()
        #expect(receivedStatus == mockStatus)

        // 2. Unknown command rejected cleanly by server whitelist
        let badResp = try await client.send(HelperRequest(rawCommand: "drop-tables"), timeout: 5)
        #expect(badResp.ok == false)
        #expect(badResp.code == HelperErrorCode.unknownCommand.rawValue)

        // 3. Unauthorized UID rejected via getpeereid (skip if running tests as root since uid 0 is always allowed)
        if geteuid() != 0 {
            let unauthSock = "/tmp/sb-unauth-\(shortID).sock"
            defer { _ = Darwin.unlink(unauthSock) }
            let unauthServer = HelperUnixSocketServer(
                socketPath: unauthSock,
                allowedUID: getuid() + 12345,
                handler: { _ in .success(status: mockStatus) }
            )
            try unauthServer.start()
            defer { unauthServer.stop() }

            let unauthClient = HelperSocketClient(socketPath: unauthSock)
            let denied = try await unauthClient.send(HelperRequest(command: .status), timeout: 5)
            #expect(denied.ok == false)
            #expect(denied.code == HelperErrorCode.unauthorized.rawValue)
            // 4. Read-only rule-set summary over real UDS (`status` + `inspect-rulesets`)
            let tmpDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("sb-uds-rs-\(shortID)", isDirectory: true)
            try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: tmpDir) }

            let cfgJSON = """
            {
              "experimental": {
                "cache_file": { "enabled": true, "path": "cache.db" }
              },
              "route": {
                "rule_set": [
                  {
                    "tag": "geosite-cn",
                    "type": "remote",
                    "format": "binary",
                    "url": "https://rules.example.com/geosite-cn.srs?token=secret123",
                    "update_interval": "1d"
                  },
                  {
                    "tag": "local-direct",
                    "type": "local",
                    "format": "source",
                    "path": "direct.json"
                  }
                ]
              }
            }
            """
            let cfgURL = tmpDir.appendingPathComponent("config.json")
            try Data(cfgJSON.utf8).write(to: cfgURL)
            try Data("cache".utf8).write(to: tmpDir.appendingPathComponent("cache.db"))

            let rsSock = "/tmp/sb-rs-\(shortID).sock"
            defer { _ = Darwin.unlink(rsSock) }

            let engineCfg = HelperDaemonConfig(
                coreDir: tmpDir,
                configPath: cfgURL,
                socketPath: rsSock,
                allowedUID: getuid(),
                healthGraceSeconds: 0.1
            )
            let engine = HelperDaemonEngine(config: engineCfg, tunDNSManager: StubTunDNSManager())
            let rsServer = HelperUnixSocketServer(engine: engine)
            try rsServer.start()
            defer { rsServer.stop() }

            let rsClient = HelperSocketClient(socketPath: rsSock)
            let statusWithSummary = try await rsClient.getStatus()
            let summaryFromStatus = try #require(statusWithSummary.ruleSetSummary)
            #expect(summaryFromStatus.remoteCount == 1)
            #expect(summaryFromStatus.localCount == 1)
            #expect(summaryFromStatus.entries.first(where: { $0.tag == "geosite-cn" })?.sourceDisplay == "rules.example.com/geosite-cn.srs")
            #expect(summaryFromStatus.cacheFile.exists == true)

            let summaryDirect = try #require(try await rsClient.inspectRuleSets())
            #expect(summaryDirect.entries.count == 2)
            #expect(summaryDirect.cacheFile.enabled == true)
        }
    }

    @Test("Validates and round-trips set-ruleset-update-interval requests and helper version gating")
    func setRuleSetUpdateIntervalProtocolAndVersionGating() throws {
        // Factory + Codable round-trip
        let req = HelperRequest.setRuleSetUpdateInterval("7d")
        #expect(req.command == HelperCommand.setRuleSetUpdateInterval.rawValue)
        #expect(req.updateInterval == "7d")
        #expect(req.validate() == .success(.setRuleSetUpdateInterval))

        let encoded = try HelperWireCodec.encodeLine(req)
        let decoded = try HelperWireCodec.decodeLine(HelperRequest.self, from: encoded)
        #expect(decoded == req)

        // Legacy request JSON without `updateInterval` remains backward compatible
        let legacyStatus = Data("{\"command\":\"status\"}\n".utf8)
        let decodedLegacy = try HelperWireCodec.decodeLine(HelperRequest.self, from: legacyStatus)
        #expect(decodedLegacy.command == "status")
        #expect(decodedLegacy.updateInterval == nil)

        // Invalid intervals rejected at protocol validation layer
        for bad in [nil, "", " ", " 7d", "7d ", "0d", "-1d", "100d", "30m", "7d;whoami"] {
            let invalidReq = HelperRequest(command: .setRuleSetUpdateInterval, updateInterval: bad)
            #expect(invalidReq.validate() == .failure(.invalidUpdateInterval(bad ?? "")))
        }
        #expect(HelperProtocolValidationError.invalidUpdateInterval("0d").code == .invalidArgument)

        // Semantic version gating (>= 0.6.12)
        #expect(HelperConstants.helperSupportsRuleSetIntervalUpdate(installedVersion: nil) == false)
        #expect(HelperConstants.helperSupportsRuleSetIntervalUpdate(installedVersion: "") == false)
        #expect(HelperConstants.helperSupportsRuleSetIntervalUpdate(installedVersion: "legacy") == false)
        #expect(HelperConstants.helperSupportsRuleSetIntervalUpdate(installedVersion: "0.6.11") == false)
        #expect(HelperConstants.helperSupportsRuleSetIntervalUpdate(installedVersion: "v0.6.11") == false)
        #expect(HelperConstants.helperSupportsRuleSetIntervalUpdate(installedVersion: "0.6.12") == true)
        #expect(HelperConstants.helperSupportsRuleSetIntervalUpdate(installedVersion: "v0.6.12") == true)
        #expect(HelperConstants.helperSupportsRuleSetIntervalUpdate(installedVersion: "0.7.0") == true)
    }

    @Test("Validates and round-trips rotate-api-secret protocol, backward compatibility, redaction, and version gating")
    func rotateAPISecretProtocolAndBackwardCompatibility() throws {
        // Request validation & wire round-trip
        let req = HelperRequest(command: .rotateAPISecret)
        #expect(req.command == "rotate-api-secret")
        #expect(req.validate() == .success(.rotateAPISecret))

        let encodedReq = try HelperWireCodec.encodeLine(req)
        let decodedReq = try HelperWireCodec.decodeLine(HelperRequest.self, from: encodedReq)
        #expect(decodedReq == req)

        // Response wire round-trip with rotatedAPISecret & redacted descriptions
        let secretValue = "deadbeef0123456789abcdef0123456789abcdef0123456789abcdef01234567"
        let resp = HelperResponse.success(
            message: "rotated",
            steps: ["api_secret_atomic_swapped"],
            wasCoreRunning: true,
            rotatedAPISecret: secretValue
        )
        let encodedResp = try HelperWireCodec.encodeLine(resp)
        let decodedResp = try HelperWireCodec.decodeLine(HelperResponse.self, from: encodedResp)
        #expect(decodedResp == resp)
        #expect(decodedResp.rotatedAPISecret == secretValue)
        #expect(!String(describing: resp).contains(secretValue))
        #expect(!String(reflecting: resp).contains(secretValue))
        #expect(resp.description.contains("[REDACTED]"))

        // Backward-compatible decoding of legacy HelperResponse JSON without rotatedAPISecret
        let legacyRespJSON = Data("{\"ok\":true,\"message\":\"ok\"}\n".utf8)
        let decodedLegacy = try HelperWireCodec.decodeLine(HelperResponse.self, from: legacyRespJSON)
        #expect(decodedLegacy.ok == true)
        #expect(decodedLegacy.message == "ok")
        #expect(decodedLegacy.rotatedAPISecret == nil)

        // Semantic version gating (>= 0.6.15)
        #expect(HelperConstants.helperVersion == "0.6.15")
        #expect(HelperConstants.helperSupportsRotateAPISecret(installedVersion: nil) == false)
        #expect(HelperConstants.helperSupportsRotateAPISecret(installedVersion: "") == false)
        #expect(HelperConstants.helperSupportsRotateAPISecret(installedVersion: "0.6.12") == false)
        #expect(HelperConstants.helperSupportsRotateAPISecret(installedVersion: "0.6.14") == false)
        #expect(HelperConstants.helperSupportsRotateAPISecret(installedVersion: "0.6.15") == true)
        #expect(HelperConstants.helperSupportsRotateAPISecret(installedVersion: "v0.6.15") == true)
        #expect(HelperConstants.helperSupportsRotateAPISecret(installedVersion: "0.7.0") == true)

        // Unknown command detection helper on HelperClientError
        let unknownErr = HelperClientError.daemonError(code: HelperErrorCode.unknownCommand.rawValue, message: "unknown")
        #expect(unknownErr.isUnknownCommand == true)
        let otherErr = HelperClientError.daemonError(code: HelperErrorCode.configCheckFailed.rawValue, message: "bad")
        #expect(otherErr.isUnknownCommand == false)
    }
}

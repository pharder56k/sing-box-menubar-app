import Foundation
import Testing
@testable import SingBoxCore

@Suite("Cloud Auto-Sync (Anti-Ping-Pong, Policy, DirectoryMonitor & Settings)")
struct CloudAutoSyncTests {
    private func makeDefaults() -> (UserDefaults, String) {
        let suiteName = "com.harder.sing-box-menubar.cloudautosync.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        return (defaults, suiteName)
    }

    // MARK: - 1. Normalized core config fingerprint (anti-ping-pong)

    @Test("normalizedCoreConfigHash ignores experimental.clash_api and JSON key order, detects real routing/outbound changes")
    func normalizedCoreConfigHashStability() {
        let studioConfig = Data("""
        {
          "route": { "final": "proxy", "auto_detect_interface": true },
          "outbounds": [
            { "type": "selector", "tag": "proxy", "outbounds": ["hk-01", "jp-01"] },
            { "type": "direct", "tag": "direct" }
          ],
          "experimental": {
            "clash_api": {
              "external_controller": "127.0.0.1:20124",
              "secret": "studio-only-secret-AAA"
            },
            "cache_file": { "enabled": true, "path": "cache.db" }
          }
        }
        """.utf8)

        let airConfigDifferentKeyOrderAndSecret = Data("""
        {
          "experimental": {
            "cache_file": { "path": "cache.db", "enabled": true },
            "clash_api": {
              "secret": "macbook-air-secret-BBB",
              "external_controller": "127.0.0.1:20199"
            }
          },
          "outbounds": [
            { "tag": "proxy", "type": "selector", "outbounds": ["hk-01", "jp-01"] },
            { "tag": "direct", "type": "direct" }
          ],
          "route": { "auto_detect_interface": true, "final": "proxy" }
        }
        """.utf8)

        let hashStudio = CloudSyncCoordinator.normalizedCoreConfigHash(from: studioConfig)
        let hashAir = CloudSyncCoordinator.normalizedCoreConfigHash(from: airConfigDifferentKeyOrderAndSecret)
        #expect(hashStudio == hashAir)
        #expect(hashStudio.count == 64)

        // When experimental ONLY contains clash_api, stripping it yields the same hash as omitting experimental.
        let withOnlyClashAPI = Data("""
        {
          "log": { "level": "info" },
          "experimental": { "clash_api": { "secret": "xyz" } }
        }
        """.utf8)
        let withoutExperimental = Data("""
        {
          "log": { "level": "info" }
        }
        """.utf8)
        #expect(
            CloudSyncCoordinator.normalizedCoreConfigHash(from: withOnlyClashAPI)
                == CloudSyncCoordinator.normalizedCoreConfigHash(from: withoutExperimental)
        )

        // Modifying outbounds or route immediately changes the normalized hash.
        let modifiedOutbounds = Data("""
        {
          "route": { "final": "proxy", "auto_detect_interface": true },
          "outbounds": [
            { "type": "selector", "tag": "proxy", "outbounds": ["hk-01", "sg-02"] },
            { "type": "direct", "tag": "direct" }
          ],
          "experimental": {
            "clash_api": { "external_controller": "127.0.0.1:20124", "secret": "studio-only-secret-AAA" },
            "cache_file": { "enabled": true, "path": "cache.db" }
          }
        }
        """.utf8)
        let modifiedRoute = Data("""
        {
          "route": { "final": "direct", "auto_detect_interface": true },
          "outbounds": [
            { "type": "selector", "tag": "proxy", "outbounds": ["hk-01", "jp-01"] },
            { "type": "direct", "tag": "direct" }
          ],
          "experimental": {
            "clash_api": { "external_controller": "127.0.0.1:20124", "secret": "studio-only-secret-AAA" },
            "cache_file": { "enabled": true, "path": "cache.db" }
          }
        }
        """.utf8)
        #expect(CloudSyncCoordinator.normalizedCoreConfigHash(from: modifiedOutbounds) != hashStudio)
        #expect(CloudSyncCoordinator.normalizedCoreConfigHash(from: modifiedRoute) != hashStudio)

        // Non-object fallback returns deterministic raw SHA-256 without crashing.
        let nonObject = Data("not-json".utf8)
        #expect(CloudSyncCoordinator.normalizedCoreConfigHash(from: nonObject) == SyncCrypto.sha256Hex(nonObject))
    }

    @Test("normalizedCoreConfigHash ignores sing-box 1.14 services[type==api] differences and detects non-api service or routing changes")
    func normalizedCoreConfigHashIgnores114APIService() {
        let studioConfig = Data("""
        {
          "route": { "final": "proxy" },
          "outbounds": [{ "type": "direct", "tag": "direct" }],
          "services": [
            {
              "type": "api",
              "tag": "studio-api",
              "listen": "127.0.0.1",
              "listen_port": 20124,
              "secret": "studio-114-secret-AAA",
              "dashboard": { "enabled": true }
            },
            {
              "type": "resolved",
              "tag": "shared-resolved",
              "listen": "127.0.0.1",
              "listen_port": 5353
            }
          ]
        }
        """.utf8)

        let airConfigDifferentAPISecretPortAndOrder = Data("""
        {
          "services": [
            {
              "listen_port": 5353,
              "listen": "127.0.0.1",
              "tag": "shared-resolved",
              "type": "resolved"
            },
            {
              "type": "api",
              "tag": "air-api",
              "listen": "::1",
              "listen_port": 20199,
              "secret": "air-114-secret-BBB",
              "dashboard": { "enabled": false }
            }
          ],
          "outbounds": [{ "tag": "direct", "type": "direct" }],
          "route": { "final": "proxy" }
        }
        """.utf8)

        let hashStudio = CloudSyncCoordinator.normalizedCoreConfigHash(from: studioConfig)
        let hashAir = CloudSyncCoordinator.normalizedCoreConfigHash(from: airConfigDifferentAPISecretPortAndOrder)
        #expect(hashStudio == hashAir)

        // services containing ONLY type=="api" hashes identically to omitting services altogether.
        let onlyAPIService = Data("""
        {
          "log": { "level": "info" },
          "services": [
            { "type": "api", "listen": "127.0.0.1", "listen_port": 20124, "secret": "only-api-secret" }
          ]
        }
        """.utf8)
        let noServices = Data("""
        {
          "log": { "level": "info" }
        }
        """.utf8)
        #expect(
            CloudSyncCoordinator.normalizedCoreConfigHash(from: onlyAPIService)
                == CloudSyncCoordinator.normalizedCoreConfigHash(from: noServices)
        )

        // Changing a non-api service changes the normalized hash.
        let modifiedNonAPIService = Data("""
        {
          "route": { "final": "proxy" },
          "outbounds": [{ "type": "direct", "tag": "direct" }],
          "services": [
            {
              "type": "api",
              "tag": "studio-api",
              "listen": "127.0.0.1",
              "listen_port": 20124,
              "secret": "studio-114-secret-AAA"
            },
            {
              "type": "resolved",
              "tag": "shared-resolved",
              "listen": "127.0.0.1",
              "listen_port": 5354
            }
          ]
        }
        """.utf8)
        #expect(CloudSyncCoordinator.normalizedCoreConfigHash(from: modifiedNonAPIService) != hashStudio)

        // Changing route/outbounds also changes the normalized hash.
        let modifiedRoute = Data("""
        {
          "route": { "final": "direct" },
          "outbounds": [{ "type": "direct", "tag": "direct" }],
          "services": [
            {
              "type": "api",
              "tag": "studio-api",
              "listen": "127.0.0.1",
              "listen_port": 20124,
              "secret": "studio-114-secret-AAA"
            },
            {
              "type": "resolved",
              "tag": "shared-resolved",
              "listen": "127.0.0.1",
              "listen_port": 5353
            }
          ]
        }
        """.utf8)
        #expect(CloudSyncCoordinator.normalizedCoreConfigHash(from: modifiedRoute) != hashStudio)
    }

    // MARK: - 2. SyncManifest backward-compatible coding

    @Test("SyncManifest encodes/decodes coreConfigNormalizedSHA256 and stays compatible with legacy manifests")
    func manifestBackwardCompatibility() throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        let modern = SyncManifest(
            revision: 5,
            updatedAt: Date(timeIntervalSince1970: 1_766_880_000),
            deviceName: "Mac Studio",
            encrypted: true,
            appProfileFile: "app-profile.sbmbsync",
            appProfileSHA256: "aaa",
            coreConfigFile: "sing-box-config.sbmbsync",
            coreConfigSHA256: "raw-hash",
            coreConfigNormalizedSHA256: "normalized-hash"
        )
        let encoded = try encoder.encode(modern)
        let decoded = try decoder.decode(SyncManifest.self, from: encoded)
        #expect(decoded == modern)
        #expect(decoded.coreConfigNormalizedSHA256 == "normalized-hash")

        // Legacy JSON written by v0.5.1 omits coreConfigNormalizedSHA256.
        let legacyJSON = Data("""
        {
          "schemaVersion": 1,
          "revision": 3,
          "updatedAt": "2026-12-26T10:00:00Z",
          "deviceName": "MacBook Air",
          "encrypted": false,
          "coreConfigFile": "sing-box-config.json",
          "coreConfigSHA256": "legacy-raw-hash"
        }
        """.utf8)
        let legacyDecoded = try decoder.decode(SyncManifest.self, from: legacyJSON)
        #expect(legacyDecoded.revision == 3)
        #expect(legacyDecoded.coreConfigSHA256 == "legacy-raw-hash")
        #expect(legacyDecoded.coreConfigNormalizedSHA256 == nil)
    }

    // MARK: - 3. Two-Mac anti-ping-pong end-to-end simulation

    @Test("Two Macs with distinct clash_api secrets stay inSync after apply without ping-pong push")
    func twoMacAntiPingPongEndToEnd() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("sbmb-antipingpong-\(UUID().uuidString)").path
        defer { try? FileManager.default.removeItem(atPath: dir) }

        let backend = ICloudDriveSyncBackend(directoryPath: dir)
        let coord = CloudSyncCoordinator()
        let passphrase = "two-mac-passphrase-2026"
        let profile = SyncAppProfileSnapshot(panelTheme: .liquidKinetic)

        let studioCore = Data("""
        {
          "outbounds": [{ "type": "direct", "tag": "direct" }],
          "route": { "final": "direct" },
          "experimental": {
            "clash_api": { "external_controller": "127.0.0.1:20124", "secret": "studio-secret" }
          }
        }
        """.utf8)

        // 1. Studio pushes config with Studio's clash_api secret.
        let m1 = try await coord.push(
            backend: backend,
            deviceName: "Mac Studio",
            passphrase: passphrase,
            encrypt: true,
            appProfile: profile,
            coreConfigData: studioCore,
            expectedBaseRevision: 0
        )
        #expect(m1.coreConfigNormalizedSHA256 == CloudSyncCoordinator.normalizedCoreConfigHash(from: studioCore))

        // 2. Air pulls core config and writes it locally while preserving Air's own clash_api secret.
        let pulled = try await coord.pullCoreConfig(backend: backend, manifest: m1, passphrase: passphrase)
        #expect(pulled == (try CloudSyncCoordinator.sanitizeCoreConfigForSync(studioCore)))

        let airLocalConfigAfterPreserveAPI = Data("""
        {
          "route": { "final": "direct" },
          "outbounds": [{ "tag": "direct", "type": "direct" }],
          "experimental": {
            "clash_api": { "external_controller": "127.0.0.1:20199", "secret": "air-secret-different" }
          }
        }
        """.utf8)
        let airNormalizedHash = CloudSyncCoordinator.normalizedCoreConfigHash(from: airLocalConfigAfterPreserveAPI)
        #expect(airNormalizedHash == m1.coreConfigNormalizedSHA256)

        // 3. Air inspects cloud with its normalized hash: must report inSync & no core update (zero ping-pong).
        let airInspect = try await coord.inspect(
            backend: backend,
            backendKind: .icloudDrive,
            lastSyncedRevision: m1.revision,
            localAppProfileHash: m1.appProfileSHA256 ?? "",
            localCoreConfigHash: airNormalizedHash
        )
        #expect(airInspect.comparison == .inSync)
        #expect(airInspect.hasRemoteCoreConfigUpdate == false)

        // 4. Air pushes a profile-only update with preserveExistingRemoteCoreConfig=true;
        //    coreConfigNormalizedSHA256 must be preserved so Studio also stays inSync for core config.
        let airNewProfile = SyncAppProfileSnapshot(panelTheme: .tactileHardware)
        let m2 = try await coord.push(
            backend: backend,
            deviceName: "MacBook Air",
            passphrase: passphrase,
            encrypt: true,
            appProfile: airNewProfile,
            coreConfigData: nil,
            expectedBaseRevision: m1.revision,
            forceOverwrite: false,
            preserveExistingRemoteCoreConfig: true
        )
        #expect(m2.coreConfigNormalizedSHA256 == m1.coreConfigNormalizedSHA256)
        let studioInspect = try await coord.inspect(
            backend: backend,
            backendKind: .icloudDrive,
            lastSyncedRevision: m1.revision,
            localAppProfileHash: m1.appProfileSHA256 ?? "",
            localCoreConfigHash: m1.coreConfigNormalizedSHA256 ?? ""
        )
        #expect(studioInspect.hasRemoteAppProfileUpdate == true)
        #expect(studioInspect.hasRemoteCoreConfigUpdate == false)
    }

    @Test("Two Macs with distinct sing-box 1.14 services[type==api] secrets stay inSync after preserveLocalAPI apply with zero ping-pong")
    func twoMac114APIServiceAntiPingPongEndToEnd() async throws {
        let fm = FileManager.default
        let rootDir = fm.temporaryDirectory
            .appendingPathComponent("sbmb-114-antipingpong-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: rootDir) }

        let cloudDir = rootDir.appendingPathComponent("cloud", isDirectory: true)
        let airCoreDir = rootDir.appendingPathComponent("air-core", isDirectory: true)
        let airStagingDir = rootDir.appendingPathComponent("air-staging", isDirectory: true)
        try fm.createDirectory(at: cloudDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: airCoreDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: airStagingDir, withIntermediateDirectories: true)

        // Seed MacBook Air's initial config with its own 1.14 services[type=="api"].secret.
        let airConfigURL = airCoreDir.appendingPathComponent("config.json")
        let initialAirConfig = Data("""
        {
          "services": [
            {
              "type": "api",
              "tag": "air-api",
              "listen": "127.0.0.1",
              "listen_port": 20124,
              "secret": "air-unique-keychain-secret-114",
              "dashboard": { "enabled": true }
            }
          ],
          "outbounds": [{ "type": "direct", "tag": "old-direct" }],
          "route": { "final": "old-direct" }
        }
        """.utf8)
        try initialAirConfig.write(to: airConfigURL)

        let backend = ICloudDriveSyncBackend(directoryPath: cloudDir.path)
        let coord = CloudSyncCoordinator()
        let passphrase = "two-mac-114-passphrase"
        let profile = SyncAppProfileSnapshot(panelTheme: .liquidKinetic)

        // 1. Mac Studio pushes updated routing/outbounds along with Studio's own API secret.
        let studioCore = Data("""
        {
          "services": [
            {
              "type": "api",
              "tag": "studio-api",
              "listen": "127.0.0.1",
              "listen_port": 20124,
              "secret": "studio-unique-keychain-secret-114",
              "dashboard": { "enabled": true }
            }
          ],
          "outbounds": [
            { "type": "direct", "tag": "studio-direct" },
            { "type": "block", "tag": "studio-block" }
          ],
          "route": { "final": "studio-direct" }
        }
        """.utf8)

        let m1 = try await coord.push(
            backend: backend,
            deviceName: "Mac Studio",
            passphrase: passphrase,
            encrypt: true,
            appProfile: profile,
            coreConfigData: studioCore,
            expectedBaseRevision: 0
        )
        #expect(m1.coreConfigNormalizedSHA256 == CloudSyncCoordinator.normalizedCoreConfigHash(from: studioCore))

        // 2. MacBook Air pulls from cloud and applies through HelperDaemonEngine with preserveLocalAPI: true.
        let pulledFromCloud = try await coord.pullCoreConfig(backend: backend, manifest: m1, passphrase: passphrase)
        let stagedFile = airStagingDir.appendingPathComponent("pulled.json")
        try pulledFromCloud.write(to: stagedFile)

        let airEngine = HelperDaemonEngine(
            config: HelperDaemonConfig(
                coreDir: airCoreDir,
                binaryPath: airCoreDir.appendingPathComponent("bin/sing-box-absent"),
                backupsDir: airCoreDir.appendingPathComponent("backups", isDirectory: true),
                configPath: airConfigURL,
                logFilePath: airCoreDir.appendingPathComponent("sing-box.log"),
                socketPath: "/tmp/sb-114-\(String(UUID().uuidString.prefix(8))).sock",
                allowedUID: getuid(),
                healthGraceSeconds: 0.1,
                syncStagingDir: airStagingDir
            ),
            tunDNSManager: StubTunDNSManager()
        )
        let applyResp = await airEngine.handle(HelperRequest(
            command: .applyConfig,
            stagedConfigPath: stagedFile.path,
            preserveLocalAPI: true
        ))
        #expect(applyResp.ok == true)
        #expect(applyResp.steps?.contains("preserved_local_api_service") == true)

        // Verify Air's local API secret survived while Studio's route/outbounds were applied.
        let airAppliedData = try Data(contentsOf: airConfigURL)
        let airAppliedJSON = try JSONSerialization.jsonObject(with: airAppliedData) as? [String: Any]
        let airAPIService = (airAppliedJSON?["services"] as? [[String: Any]])?.first { ($0["type"] as? String) == "api" }
        #expect(airAPIService?["secret"] as? String == "air-unique-keychain-secret-114")
        #expect((airAppliedJSON?["route"] as? [String: Any])?["final"] as? String == "studio-direct")

        // 3. Air inspects cloud using its normalized hash: must be .inSync with zero ping-pong push.
        let airNormalizedHash = CloudSyncCoordinator.normalizedCoreConfigHash(from: airAppliedData)
        #expect(airNormalizedHash == m1.coreConfigNormalizedSHA256)
        let airInspect = try await coord.inspect(
            backend: backend,
            backendKind: .icloudDrive,
            lastSyncedRevision: m1.revision,
            localAppProfileHash: m1.appProfileSHA256 ?? "",
            localCoreConfigHash: airNormalizedHash
        )
        #expect(airInspect.comparison == .inSync)
        #expect(airInspect.hasRemoteCoreConfigUpdate == false)
    }

    // MARK: - 4. CloudAutoSyncPolicy full branch coverage

    @Test("CloudAutoSyncPolicy.evaluateAutoCorePush covers all 7 decisions and priority")
    func evaluateAutoCorePushAllStates() {
        func ctx(
            syncEnabled: Bool = true,
            includeCoreConfig: Bool = true,
            isHelperReady: Bool = true,
            isEncryptionReady: Bool = true,
            hasConflict: Bool = false,
            isBusy: Bool = false,
            hasCoreConfigChange: Bool = true
        ) -> CloudAutoCorePushContext {
            CloudAutoCorePushContext(
                syncEnabled: syncEnabled,
                includeCoreConfig: includeCoreConfig,
                isHelperReady: isHelperReady,
                isEncryptionReady: isEncryptionReady,
                hasConflict: hasConflict,
                isBusy: isBusy,
                hasCoreConfigChange: hasCoreConfigChange
            )
        }

        #expect(CloudAutoSyncPolicy.evaluateAutoCorePush(ctx(syncEnabled: false)) == .disabled)
        #expect(CloudAutoSyncPolicy.evaluateAutoCorePush(ctx(includeCoreConfig: false)) == .disabled)
        #expect(CloudAutoSyncPolicy.evaluateAutoCorePush(ctx(hasCoreConfigChange: false)) == .noChange)
        #expect(CloudAutoSyncPolicy.evaluateAutoCorePush(ctx(isHelperReady: false, hasConflict: true)) == .blockedConflict)
        #expect(CloudAutoSyncPolicy.evaluateAutoCorePush(ctx(isHelperReady: false)) == .blockedHelperUnavailable)
        #expect(CloudAutoSyncPolicy.evaluateAutoCorePush(ctx(isEncryptionReady: false)) == .blockedEncryptionMissing)
        #expect(CloudAutoSyncPolicy.evaluateAutoCorePush(ctx(isBusy: true)) == .busy)
        #expect(CloudAutoSyncPolicy.evaluateAutoCorePush(ctx()) == .proceed)
    }

    @Test("CloudAutoSyncPolicy.evaluateAutoCoreApply covers all 9 decisions and priority")
    func evaluateAutoCoreApplyAllStates() {
        func ctx(
            syncEnabled: Bool = true,
            includeCoreConfig: Bool = true,
            autoApplyEnabled: Bool = true,
            hasRemoteCoreUpdate: Bool = true,
            remoteRevision: Int? = 8,
            isHelperReady: Bool = true,
            isEncryptionReady: Bool = true,
            hasExternalConflict: Bool = false,
            hasConflict: Bool = false,
            isBusy: Bool = false,
            isPanelVisible: Bool = false,
            isSettingsVisible: Bool = false,
            failedRevisionInSession: Int? = nil
        ) -> CloudAutoCoreApplyContext {
            CloudAutoCoreApplyContext(
                syncEnabled: syncEnabled,
                includeCoreConfig: includeCoreConfig,
                autoApplyEnabled: autoApplyEnabled,
                hasRemoteCoreUpdate: hasRemoteCoreUpdate,
                remoteRevision: remoteRevision,
                isHelperReady: isHelperReady,
                isEncryptionReady: isEncryptionReady,
                hasExternalConflict: hasExternalConflict,
                hasConflict: hasConflict,
                isBusy: isBusy,
                isPanelVisible: isPanelVisible,
                isSettingsVisible: isSettingsVisible,
                failedRevisionInSession: failedRevisionInSession
            )
        }

        #expect(CloudAutoSyncPolicy.evaluateAutoCoreApply(ctx(syncEnabled: false)) == .disabled)
        #expect(CloudAutoSyncPolicy.evaluateAutoCoreApply(ctx(includeCoreConfig: false)) == .disabled)
        #expect(CloudAutoSyncPolicy.evaluateAutoCoreApply(ctx(autoApplyEnabled: false)) == .disabled)
        #expect(CloudAutoSyncPolicy.evaluateAutoCoreApply(ctx(hasRemoteCoreUpdate: false)) == .noUpdate)
        #expect(CloudAutoSyncPolicy.evaluateAutoCoreApply(ctx(remoteRevision: nil)) == .noUpdate)
        #expect(CloudAutoSyncPolicy.evaluateAutoCoreApply(ctx(remoteRevision: 0)) == .noUpdate)
        #expect(
            CloudAutoSyncPolicy.evaluateAutoCoreApply(
                ctx(remoteRevision: 8, hasConflict: true, failedRevisionInSession: 8)
            ) == .circuitBroken(revision: 8)
        )
        // Newer revision bypasses older failed revision
        #expect(
            CloudAutoSyncPolicy.evaluateAutoCoreApply(
                ctx(remoteRevision: 9, failedRevisionInSession: 8)
            ) == .proceed(revision: 9)
        )
        #expect(CloudAutoSyncPolicy.evaluateAutoCoreApply(ctx(isHelperReady: false, hasConflict: true)) == .blockedConflict)
        #expect(CloudAutoSyncPolicy.evaluateAutoCoreApply(ctx(isHelperReady: false)) == .blockedHelperUnavailable)
        #expect(CloudAutoSyncPolicy.evaluateAutoCoreApply(ctx(isEncryptionReady: false)) == .blockedEncryptionMissing)
        #expect(CloudAutoSyncPolicy.evaluateAutoCoreApply(ctx(hasExternalConflict: true)) == .blockedExternalConflict)
        #expect(CloudAutoSyncPolicy.evaluateAutoCoreApply(ctx(isBusy: true)) == .deferredUntilIdle(revision: 8))
        #expect(CloudAutoSyncPolicy.evaluateAutoCoreApply(ctx(isPanelVisible: true)) == .deferredUntilIdle(revision: 8))
        #expect(CloudAutoSyncPolicy.evaluateAutoCoreApply(ctx(isSettingsVisible: true)) == .deferredUntilIdle(revision: 8))
        #expect(CloudAutoSyncPolicy.evaluateAutoCoreApply(ctx()) == .proceed(revision: 8))
    }

    // MARK: - 5. DirectoryChangeMonitor kqueue test

    @Test("DirectoryChangeMonitor triggers debounced callback on file write and stops cleanly")
    func directoryChangeMonitorTriggersAndStops() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("sbmb-kqueue-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let monitor = DirectoryChangeMonitor(label: "com.harder.test.dir-monitor")
        #expect(monitor.start(directoryPath: dir.appendingPathComponent("does-not-exist").path, onChange: {}) == false)

        final class Counter: @unchecked Sendable {
            private let lock = NSLock()
            private var value = 0
            func increment() {
                lock.lock()
                value += 1
                lock.unlock()
            }
            var count: Int {
                lock.lock()
                defer { lock.unlock() }
                return value
            }
        }

        let counter = Counter()
        let started = monitor.start(directoryPath: dir.path, debounceSeconds: 0.12) {
            counter.increment()
        }
        #expect(started == true)
        #expect(monitor.isRunning == true)

        // Rapidly write twice inside the debounce window -> should coalesce into 1 callback.
        try Data("v1".utf8).write(to: dir.appendingPathComponent("a.json"))
        try Data("v2".utf8).write(to: dir.appendingPathComponent("b.json"))

        let deadline = Date().addingTimeInterval(2.5)
        while counter.count == 0 && Date() < deadline {
            try await Task.sleep(for: .milliseconds(40))
        }
        #expect(counter.count >= 1)

        monitor.stop()
        #expect(monitor.isRunning == false)

        let countAfterStop = counter.count
        try Data("v3".utf8).write(to: dir.appendingPathComponent("c.json"))
        try await Task.sleep(for: .milliseconds(250))
        #expect(counter.count == countAfterStop)
    }

    // MARK: - 6. AppSettings.syncAutoApplyCoreConfig default & persistence

    @Test("AppSettings.syncAutoApplyCoreConfig defaults to true and round-trips")
    func syncAutoApplyCoreConfigPersistence() {
        let (defaults, suiteName) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = AppSettings(defaults: defaults)
        #expect(settings.syncAutoApplyCoreConfig == true)

        settings.syncAutoApplyCoreConfig = false
        #expect(defaults.bool(forKey: "syncAutoApplyCoreConfig") == false)
        #expect(AppSettings(defaults: defaults).syncAutoApplyCoreConfig == false)

        settings.syncAutoApplyCoreConfig = true
        #expect(AppSettings(defaults: defaults).syncAutoApplyCoreConfig == true)
    }
}

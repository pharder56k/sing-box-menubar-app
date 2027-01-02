import Darwin
import Foundation
import Testing
@testable import SingBoxCore

private struct RotateSecretTestProcessDetector: ExternalProcessDetecting {
    let externalPIDs: [Int32]

    init(externalPIDs: [Int32] = []) {
        self.externalPIDs = externalPIDs
    }

    func findExternalSingBoxPIDs(excludingManagedPID: Int32?) throws -> [Int32] {
        externalPIDs.filter { $0 != excludingManagedPID }
    }
}

private final class ScriptedRotateProcessDetector: ExternalProcessDetecting, @unchecked Sendable {
    enum Outcome: Sendable {
        case pids([Int32])
        case failure(String)
    }

    private let lock = NSLock()
    private var defaultOutcome: Outcome
    private var queuedOutcomes: [Outcome] = []

    init(defaultOutcome: Outcome = .pids([])) {
        self.defaultOutcome = defaultOutcome
    }

    func setDefault(_ outcome: Outcome) {
        lock.lock()
        defaultOutcome = outcome
        queuedOutcomes.removeAll()
        lock.unlock()
    }

    func enqueue(_ outcomes: [Outcome]) {
        lock.lock()
        queuedOutcomes.append(contentsOf: outcomes)
        lock.unlock()
    }

    func findExternalSingBoxPIDs(excludingManagedPID: Int32?) throws -> [Int32] {
        let outcome: Outcome
        lock.lock()
        if !queuedOutcomes.isEmpty {
            outcome = queuedOutcomes.removeFirst()
        } else {
            outcome = defaultOutcome
        }
        lock.unlock()

        switch outcome {
        case .pids(let pids):
            return pids.filter { $0 != excludingManagedPID }
        case .failure(let message):
            throw NSError(
                domain: "RotateSecretTestProcessDetector",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: message]
            )
        }
    }
}

private final class RecordingRotateSystemProxyManager: SystemProxyManaging, @unchecked Sendable {
    private let lock = NSLock()
    private var _enabledEndpoints: [(host: String, port: Int)] = []
    private var _disableCount: Int = 0
    private var _isEnabled: Bool = false

    var enabledEndpoints: [(host: String, port: Int)] {
        lock.lock()
        defer { lock.unlock() }
        return _enabledEndpoints
    }

    var enableCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return _enabledEndpoints.count
    }

    var disableCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return _disableCount
    }

    var isCurrentlyEnabled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return _isEnabled
    }

    func enableLoopbackProxy(host: String, port: Int, bypassDomains: [String]) throws {
        lock.lock()
        _enabledEndpoints.append((host, port))
        _isEnabled = true
        lock.unlock()
    }

    func disableAll() throws {
        lock.lock()
        _disableCount += 1
        _isEnabled = false
        lock.unlock()
    }

    func recoverIfNeeded() throws {}
}

private func makeRotateSecretFakeSingBoxScript(
    version: String = "1.14.9",
    checkExitCode: Int32 = 0,
    echoSecretOnCheckFailure: Bool = false,
    crashRunUnlessConfigContains: String? = nil
) -> String {
    let checkClause: String
    if checkExitCode != 0 {
        if echoSecretOnCheckFailure {
            checkClause = """
            cfg_file=""
            while [ $# -gt 0 ]; do
              if [ "$1" = "-c" ]; then
                shift
                cfg_file="$1"
              fi
              shift
            done
            if [ -n "$cfg_file" ]; then
              cat "$cfg_file" >&2
            fi
            echo "FATAL: mock check failed" >&2
            exit \(checkExitCode)
            """
        } else {
            checkClause = """
            echo "FATAL: mock sing-box check failed" >&2
            exit \(checkExitCode)
            """
        }
    } else {
        checkClause = "exit 0"
    }

    let crashClause: String
    if let requiredMarker = crashRunUnlessConfigContains {
        crashClause = """
        cfg_file=""
        while [ $# -gt 0 ]; do
          if [ "$1" = "-c" ]; then
            shift
            cfg_file="$1"
          fi
          shift
        done
        if [ -n "$cfg_file" ] && ! grep -q '\(requiredMarker)' "$cfg_file"; then
          echo "mock runtime crash on rotated config" >&2
          exit 2
        fi
        """
    } else {
        crashClause = ""
    }

    return """
    #!/bin/sh
    cmd="$1"
    shift
    case "$cmd" in
      version)
        echo "sing-box version \(version)"
        exit 0
        ;;
      check)
        \(checkClause)
        ;;
      run)
        \(crashClause)
        trap 'kill "$child" 2>/dev/null; exit 0' TERM INT
        sleep 60 &
        child=$!
        wait "$child"
        ;;
      *)
        exit 1
        ;;
    esac
    """
}

private struct RotateSecretSandbox {
    let rootDir: URL
    let coreDir: URL
    let daemonConfig: HelperDaemonConfig

    func cleanup() {
        _ = Darwin.unlink(daemonConfig.socketPath)
        try? FileManager.default.removeItem(at: rootDir)
    }
}

private let sampleDualAPIConfigJSON = """
{
  "services": [
    {
      "type": "api",
      "tag": "local-api",
      "listen": "127.0.0.1",
      "listen_port": 20124,
      "secret": "old-api-secret-token"
    },
    {
      "type": "resolved",
      "tag": "dns-resolved",
      "listen": "127.0.0.1",
      "listen_port": 5353
    }
  ],
  "experimental": {
    "clash_api": {
      "external_controller": "127.0.0.1:9090",
      "secret": "old-clash-secret-token"
    },
    "cache_file": {
      "enabled": true,
      "path": "cache.db"
    }
  },
  "outbounds": [
    { "type": "direct", "tag": "direct" }
  ],
  "route": {
    "final": "direct"
  }
}
"""

private func makeRotateSecretSandbox(
    initialConfigJSON: String = sampleDualAPIConfigJSON,
    checkExitCode: Int32 = 0,
    echoSecretOnCheckFailure: Bool = false,
    crashRunUnlessConfigContains: String? = nil
) throws -> RotateSecretSandbox {
    let fm = FileManager.default
    let rootDir = fm.temporaryDirectory
        .appendingPathComponent("sb-rotsec-\(UUID().uuidString)", isDirectory: true)
    let coreDir = rootDir.appendingPathComponent("core", isDirectory: true)
    let binDir = coreDir.appendingPathComponent("bin", isDirectory: true)
    let backupsDir = coreDir.appendingPathComponent("backups", isDirectory: true)
    try fm.createDirectory(at: binDir, withIntermediateDirectories: true)
    try fm.createDirectory(at: backupsDir, withIntermediateDirectories: true)
    for dir in [rootDir, coreDir, binDir, backupsDir] {
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path)
    }

    let binaryURL = binDir.appendingPathComponent("sing-box")
    let script = makeRotateSecretFakeSingBoxScript(
        checkExitCode: checkExitCode,
        echoSecretOnCheckFailure: echoSecretOnCheckFailure,
        crashRunUnlessConfigContains: crashRunUnlessConfigContains
    )
    try Data(script.utf8).write(to: binaryURL)
    try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: binaryURL.path)

    let configURL = coreDir.appendingPathComponent("config.json")
    try Data(initialConfigJSON.utf8).write(to: configURL)
    try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: configURL.path)

    let daemonConfig = HelperDaemonConfig(
        coreDir: coreDir,
        binaryPath: binaryURL,
        backupsDir: backupsDir,
        configPath: configURL,
        logFilePath: coreDir.appendingPathComponent("sing-box.log"),
        socketPath: "/tmp/sb-rot-\(String(UUID().uuidString.prefix(8))).sock",
        allowedUID: getuid(),
        healthGraceSeconds: 0.25,
        stopTimeoutSeconds: 2.0
    )
    return RotateSecretSandbox(rootDir: rootDir, coreDir: coreDir, daemonConfig: daemonConfig)
}

@Suite("HelperDaemonEngine Rotate API Secret E2E", .serialized)
struct RotateAPISecretEngineTests {
    private static func isHex64(_ value: String) -> Bool {
        value.count == 64 && value.unicodeScalars.allSatisfy { scalar in
            (scalar >= "0" && scalar <= "9") || (scalar >= "a" && scalar <= "f")
        }
    }

    @Test("Rotates services[type==api] and experimental.clash_api atomically with 0600 backup and zero secret leakage in logs/steps/message")
    func rotatesDualAPIServicesAtomicallyWithoutLeakingSecret() async throws {
        let sandbox = try makeRotateSecretSandbox()
        defer { sandbox.cleanup() }

        let engine = HelperDaemonEngine(
            config: sandbox.daemonConfig,
            processDetector: RotateSecretTestProcessDetector(),
            tunDNSManager: StubTunDNSManager()
        )
        defer { Task { await engine.shutdown() } }

        let originalBytes = try Data(contentsOf: sandbox.daemonConfig.configPath)
        let resp = await engine.handle(HelperRequest(command: .rotateAPISecret))

        #expect(resp.ok == true)
        #expect(resp.wasCoreRunning == false)
        let newSecret = try #require(resp.rotatedAPISecret)
        #expect(Self.isHex64(newSecret))
        #expect(newSecret != "old-api-secret-token")
        #expect(newSecret != "old-clash-secret-token")

        // Verify zero secret leakage in message, steps, or description
        #expect((resp.message ?? "").contains(newSecret) == false)
        for step in resp.steps ?? [] {
            #expect(step.contains(newSecret) == false)
        }
        #expect(resp.description.contains(newSecret) == false)
        #expect(resp.debugDescription.contains(newSecret) == false)

        // Verify updated config.json permissions (0600) and content
        let cfgAttrs = try FileManager.default.attributesOfItem(atPath: sandbox.daemonConfig.configPath.path)
        let cfgPerms = (cfgAttrs[.posixPermissions] as? NSNumber)?.uint16Value ?? 0
        #expect((cfgPerms & 0o777) == 0o600)

        let updatedRoot = try #require(
            JSONSerialization.jsonObject(with: Data(contentsOf: sandbox.daemonConfig.configPath)) as? [String: Any]
        )
        let services = try #require(updatedRoot["services"] as? [[String: Any]])
        #expect(services.count == 2)
        let apiService = try #require(services.first(where: { ($0["type"] as? String) == "api" }))
        #expect(apiService["secret"] as? String == newSecret)
        #expect(apiService["listen"] as? String == "127.0.0.1")
        let nonAPIService = try #require(services.first(where: { ($0["type"] as? String) == "resolved" }))
        #expect(nonAPIService["secret"] == nil)

        let experimental = try #require(updatedRoot["experimental"] as? [String: Any])
        let clashAPI = try #require(experimental["clash_api"] as? [String: Any])
        #expect(clashAPI["secret"] as? String == newSecret)
        #expect(clashAPI["external_controller"] as? String == "127.0.0.1:9090")

        // Verify 0600 backup preserves exact original bytes and no temp files remain
        let backups = try FileManager.default.contentsOfDirectory(
            at: sandbox.daemonConfig.backupsDir,
            includingPropertiesForKeys: nil
        )
        #expect(backups.count == 1)
        #expect(try Data(contentsOf: backups[0]) == originalBytes)
        let backupAttrs = try FileManager.default.attributesOfItem(atPath: backups[0].path)
        let backupPerms = (backupAttrs[.posixPermissions] as? NSNumber)?.uint16Value ?? 0
        #expect((backupPerms & 0o777) == 0o600)

        let coreItems = try FileManager.default.contentsOfDirectory(atPath: sandbox.coreDir.path)
        #expect(coreItems.filter { $0.contains(".rotate-secret-") }.isEmpty)

        await engine.shutdown()
    }

    @Test("Rotates running core smoothly over real UDS via HelperSocketClient.rotateAPISecret")
    func runningCoreRotatesAndReloadsOverRealUDS() async throws {
        let sandbox = try makeRotateSecretSandbox()
        defer { sandbox.cleanup() }

        let engine = HelperDaemonEngine(
            config: sandbox.daemonConfig,
            processDetector: RotateSecretTestProcessDetector(),
            tunDNSManager: StubTunDNSManager()
        )
        let server = HelperUnixSocketServer(engine: engine)
        try server.start()
        defer { server.stop() }

        let client = HelperSocketClient(socketPath: sandbox.daemonConfig.socketPath)
        let startStatus = try await client.startCore()
        #expect(startStatus.running == true)
        let oldPID = try #require(startStatus.pid)

        let rotated = try await client.rotateAPISecret()
        #expect(Self.isHex64(rotated.secret))
        let newStatus = try #require(rotated.status)
        #expect(newStatus.running == true)
        let newPID = try #require(newStatus.pid)
        #expect(newPID != oldPID)

        let updatedRoot = try #require(
            JSONSerialization.jsonObject(with: Data(contentsOf: sandbox.daemonConfig.configPath)) as? [String: Any]
        )
        let services = try #require(updatedRoot["services"] as? [[String: Any]])
        #expect(services.first(where: { ($0["type"] as? String) == "api" })?["secret"] as? String == rotated.secret)

        await engine.shutdown()
    }

    @Test("Rejects non-loopback services[type==api] and non-loopback clash_api without touching config.json")
    func rejectsNonLoopbackAPIConfigs() async throws {
        let badConfigs = [
            // Non-loopback services[type==api].listen
            """
            {
              "services": [
                { "type": "api", "listen": "0.0.0.0", "listen_port": 20124, "secret": "old" }
              ],
              "outbounds": [{ "type": "direct", "tag": "direct" }]
            }
            """,
            // Missing listen on services[type==api]
            """
            {
              "services": [
                { "type": "api", "listen_port": 20124, "secret": "old" }
              ],
              "outbounds": [{ "type": "direct", "tag": "direct" }]
            }
            """,
            // Non-loopback experimental.clash_api.external_controller
            """
            {
              "experimental": {
                "clash_api": { "external_controller": "0.0.0.0:9090", "secret": "old" }
              },
              "outbounds": [{ "type": "direct", "tag": "direct" }]
            }
            """
        ]

        for badJSON in badConfigs {
            let sandbox = try makeRotateSecretSandbox(initialConfigJSON: badJSON)
            defer { sandbox.cleanup() }

            let originalBytes = try Data(contentsOf: sandbox.daemonConfig.configPath)
            let engine = HelperDaemonEngine(
                config: sandbox.daemonConfig,
                processDetector: RotateSecretTestProcessDetector(),
                tunDNSManager: StubTunDNSManager()
            )
            let resp = await engine.handle(HelperRequest(command: .rotateAPISecret))
            #expect(resp.ok == false)
            #expect(resp.code == HelperErrorCode.invalidArgument.rawValue)
            #expect(resp.rotatedAPISecret == nil)
            #expect(try Data(contentsOf: sandbox.daemonConfig.configPath) == originalBytes)
            await engine.shutdown()
        }
    }

    @Test("Rejects config.json with no API service block")
    func rejectsConfigWithoutAPIServiceBlock() async throws {
        let noAPIJSON = """
        {
          "outbounds": [{ "type": "direct", "tag": "direct" }],
          "route": { "final": "direct" }
        }
        """
        let sandbox = try makeRotateSecretSandbox(initialConfigJSON: noAPIJSON)
        defer { sandbox.cleanup() }

        let originalBytes = try Data(contentsOf: sandbox.daemonConfig.configPath)
        let engine = HelperDaemonEngine(
            config: sandbox.daemonConfig,
            processDetector: RotateSecretTestProcessDetector(),
            tunDNSManager: StubTunDNSManager()
        )
        let resp = await engine.handle(HelperRequest(command: .rotateAPISecret))
        #expect(resp.ok == false)
        #expect(resp.code == HelperErrorCode.invalidArgument.rawValue)
        #expect(resp.rotatedAPISecret == nil)
        #expect(try Data(contentsOf: sandbox.daemonConfig.configPath) == originalBytes)
        await engine.shutdown()
    }

    @Test("Rejects symlink config.json without modifying victim file")
    func rejectsSymlinkConfigPath() async throws {
        let sandbox = try makeRotateSecretSandbox()
        defer { sandbox.cleanup() }

        let fm = FileManager.default
        let victimURL = sandbox.rootDir.appendingPathComponent("victim.json")
        try Data(sampleDualAPIConfigJSON.utf8).write(to: victimURL)
        try fm.removeItem(at: sandbox.daemonConfig.configPath)
        try fm.createSymbolicLink(atPath: sandbox.daemonConfig.configPath.path, withDestinationPath: victimURL.path)

        let engine = HelperDaemonEngine(
            config: sandbox.daemonConfig,
            processDetector: RotateSecretTestProcessDetector(),
            tunDNSManager: StubTunDNSManager()
        )
        let resp = await engine.handle(HelperRequest(command: .rotateAPISecret))
        #expect(resp.ok == false)
        #expect(resp.code == HelperErrorCode.invalidArgument.rawValue)
        #expect(resp.rotatedAPISecret == nil)
        #expect(try String(contentsOf: victimURL, encoding: .utf8) == sampleDualAPIConfigJSON)
        await engine.shutdown()
    }

    @Test("Leaves config.json untouched and scrubs secret from diagnostics when sing-box check fails")
    func checkFailurePreservesConfigAndScrubsSecret() async throws {
        let sandbox = try makeRotateSecretSandbox(
            checkExitCode: 1,
            echoSecretOnCheckFailure: true
        )
        defer { sandbox.cleanup() }

        let originalBytes = try Data(contentsOf: sandbox.daemonConfig.configPath)
        let engine = HelperDaemonEngine(
            config: sandbox.daemonConfig,
            processDetector: RotateSecretTestProcessDetector(),
            tunDNSManager: StubTunDNSManager()
        )
        let resp = await engine.handle(HelperRequest(command: .rotateAPISecret))
        #expect(resp.ok == false)
        #expect(resp.code == HelperErrorCode.configCheckFailed.rawValue)
        #expect(resp.rotatedAPISecret == nil)
        #expect(try Data(contentsOf: sandbox.daemonConfig.configPath) == originalBytes)

        // Ensure echoed candidate JSON secret in stderr was redacted
        let msg = resp.message ?? ""
        #expect(msg.contains("[REDACTED]"))
        let hex64Regex = try NSRegularExpression(pattern: #"[0-9a-f]{64}"#)
        let matches = hex64Regex.matches(in: msg, range: NSRange(msg.startIndex..<msg.endIndex, in: msg))
        #expect(matches.isEmpty)

        // Ensure no temp file or backup was left behind
        let coreItems = try FileManager.default.contentsOfDirectory(atPath: sandbox.coreDir.path)
        #expect(coreItems.filter { $0.contains(".rotate-secret-") }.isEmpty)
        let backups = try FileManager.default.contentsOfDirectory(atPath: sandbox.daemonConfig.backupsDir.path)
        #expect(backups.isEmpty)

        await engine.shutdown()
    }

    @Test("Rolls back config.json and resumes old core when restart fails after rotation")
    func restartFailureRollsBackConfigAndResumesOldCore() async throws {
        // Fake sing-box refuses to run unless original secret marker is still present
        let sandbox = try makeRotateSecretSandbox(
            crashRunUnlessConfigContains: "old-api-secret-token"
        )
        defer { sandbox.cleanup() }

        let originalBytes = try Data(contentsOf: sandbox.daemonConfig.configPath)
        let engine = HelperDaemonEngine(
            config: sandbox.daemonConfig,
            processDetector: RotateSecretTestProcessDetector(),
            tunDNSManager: StubTunDNSManager()
        )

        let startResp = await engine.handle(HelperRequest(command: .start))
        #expect(startResp.ok == true)
        #expect(startResp.status?.running == true)

        let failResp = await engine.handle(HelperRequest(command: .rotateAPISecret))
        #expect(failResp.ok == false)
        #expect(failResp.code == HelperErrorCode.startupFailedRolledBack.rawValue)
        #expect(failResp.rotatedAPISecret == nil)
        #expect(failResp.wasCoreRunning == true)
        #expect(failResp.status?.running == true)

        // Original config.json restored byte-for-byte
        let restoredBytes = try Data(contentsOf: sandbox.daemonConfig.configPath)
        #expect(restoredBytes == originalBytes)

        await engine.shutdown()
    }

    @Test("Aborts before mutating config.json and omits rotatedAPISecret on pre-swap external sing-box conflict")
    func rejectsPreSwapExternalConflictWithoutMutatingConfig() async throws {
        let sandbox = try makeRotateSecretSandbox()
        defer { sandbox.cleanup() }

        let detector = ScriptedRotateProcessDetector(defaultOutcome: .pids([]))
        let engine = HelperDaemonEngine(
            config: sandbox.daemonConfig,
            processDetector: detector,
            tunDNSManager: StubTunDNSManager()
        )

        let startResp = await engine.handle(HelperRequest(command: .start))
        #expect(startResp.ok == true)
        let originalPID = try #require(startResp.status?.pid)
        let originalBytes = try Data(contentsOf: sandbox.daemonConfig.configPath)

        // Simulate external sing-box appearing before rotation
        detector.setDefault(.pids([88888]))

        let conflictResp = await engine.handle(HelperRequest(command: .rotateAPISecret))
        #expect(conflictResp.ok == false)
        #expect(conflictResp.code == HelperErrorCode.externalConflict.rawValue)
        #expect(conflictResp.rotatedAPISecret == nil)
        #expect(conflictResp.wasCoreRunning == true)
        #expect(conflictResp.status?.pid == originalPID)

        // Active config.json untouched byte-for-byte and no backup created
        #expect(try Data(contentsOf: sandbox.daemonConfig.configPath) == originalBytes)
        let backups = try FileManager.default.contentsOfDirectory(atPath: sandbox.daemonConfig.backupsDir.path)
        #expect(backups.isEmpty)

        // No 64-char hex secret leaked in message or steps
        let hex64Regex = try NSRegularExpression(pattern: #"[0-9a-f]{64}"#)
        let msg = conflictResp.message ?? ""
        #expect(hex64Regex.matches(in: msg, range: NSRange(msg.startIndex..<msg.endIndex, in: msg)).isEmpty)

        await engine.shutdown()
    }

    @Test("Rolls back config.json and returns failure without rotatedAPISecret on post-swap TOCTOU external conflict")
    func rollsBackOnPostSwapExternalConflictTOCTOU() async throws {
        let sandbox = try makeRotateSecretSandbox()
        defer { sandbox.cleanup() }

        let detector = ScriptedRotateProcessDetector(defaultOutcome: .pids([]))
        let engine = HelperDaemonEngine(
            config: sandbox.daemonConfig,
            processDetector: detector,
            tunDNSManager: StubTunDNSManager()
        )

        let startResp = await engine.handle(HelperRequest(command: .start))
        #expect(startResp.ok == true)
        let originalPID = try #require(startResp.status?.pid)
        let originalBytes = try Data(contentsOf: sandbox.daemonConfig.configPath)

        // Pre-swap check sees no conflict; post-swap TOCTOU check sees external PID 99999.
        detector.enqueue([.pids([]), .pids([99999]), .pids([99999])])

        let conflictResp = await engine.handle(HelperRequest(command: .rotateAPISecret))
        #expect(conflictResp.ok == false)
        #expect(conflictResp.code == HelperErrorCode.externalConflict.rawValue)
        #expect(conflictResp.rotatedAPISecret == nil)
        #expect(conflictResp.wasCoreRunning == true)
        #expect(conflictResp.status?.running == true)
        #expect(conflictResp.status?.pid == originalPID)

        let steps = conflictResp.steps ?? []
        #expect(steps.contains(where: { $0.hasPrefix("api_secret_rolled_back:") }))
        #expect(try Data(contentsOf: sandbox.daemonConfig.configPath) == originalBytes)

        let hex64Regex = try NSRegularExpression(pattern: #"[0-9a-f]{64}"#)
        let msg = conflictResp.message ?? ""
        #expect(hex64Regex.matches(in: msg, range: NSRange(msg.startIndex..<msg.endIndex, in: msg)).isEmpty)

        await engine.shutdown()
    }

    @Test("Fails closed on process detector failure (both pre-swap rejection and post-swap rollback) without returning rotatedAPISecret")
    func failsClosedOnProcessDetectorFailure() async throws {
        let sandbox = try makeRotateSecretSandbox()
        defer { sandbox.cleanup() }

        let detector = ScriptedRotateProcessDetector(defaultOutcome: .pids([]))
        let engine = HelperDaemonEngine(
            config: sandbox.daemonConfig,
            processDetector: detector,
            tunDNSManager: StubTunDNSManager()
        )

        let startResp = await engine.handle(HelperRequest(command: .start))
        #expect(startResp.ok == true)
        let originalBytes = try Data(contentsOf: sandbox.daemonConfig.configPath)

        // 1. Pre-swap detector throws -> config.json untouched, no backup, failure without rotatedAPISecret
        detector.setDefault(.failure("mock /bin/ps execution error"))
        let preFailResp = await engine.handle(HelperRequest(command: .rotateAPISecret))
        #expect(preFailResp.ok == false)
        #expect(preFailResp.code == HelperErrorCode.externalConflict.rawValue)
        #expect(preFailResp.rotatedAPISecret == nil)
        #expect(try Data(contentsOf: sandbox.daemonConfig.configPath) == originalBytes)
        let backupsAfterPreFail = try FileManager.default.contentsOfDirectory(atPath: sandbox.daemonConfig.backupsDir.path)
        #expect(backupsAfterPreFail.isEmpty)

        // 2. Post-swap TOCTOU detector throws -> config.json rolled back byte-for-byte, failure without rotatedAPISecret
        detector.setDefault(.pids([]))
        detector.enqueue([.pids([]), .failure("mock post-swap /bin/ps failure")])
        let postFailResp = await engine.handle(HelperRequest(command: .rotateAPISecret))
        #expect(postFailResp.ok == false)
        #expect(postFailResp.code == HelperErrorCode.externalConflict.rawValue)
        #expect(postFailResp.rotatedAPISecret == nil)
        #expect((postFailResp.steps ?? []).contains(where: { $0.hasPrefix("api_secret_rolled_back:") }))
        #expect(try Data(contentsOf: sandbox.daemonConfig.configPath) == originalBytes)

        await engine.shutdown()
    }

    @Test("Rejects symlink in parent directory chain without modifying real config.json")
    func rejectsSymlinkParentDirectoryChain() async throws {
        let sandbox = try makeRotateSecretSandbox()
        defer { sandbox.cleanup() }

        let fm = FileManager.default
        let symlinkParent = sandbox.rootDir.appendingPathComponent("core-link", isDirectory: true)
        try fm.createSymbolicLink(atPath: symlinkParent.path, withDestinationPath: sandbox.coreDir.path)

        let originalBytes = try Data(contentsOf: sandbox.daemonConfig.configPath)
        let symlinkDaemonConfig = HelperDaemonConfig(
            coreDir: symlinkParent,
            binaryPath: sandbox.daemonConfig.binaryPath,
            backupsDir: sandbox.daemonConfig.backupsDir,
            configPath: symlinkParent.appendingPathComponent("config.json"),
            logFilePath: sandbox.daemonConfig.logFilePath,
            socketPath: sandbox.daemonConfig.socketPath,
            allowedUID: getuid(),
            healthGraceSeconds: 0.25,
            stopTimeoutSeconds: 2.0
        )

        let engine = HelperDaemonEngine(
            config: symlinkDaemonConfig,
            processDetector: RotateSecretTestProcessDetector(),
            tunDNSManager: StubTunDNSManager()
        )

        let resp = await engine.handle(HelperRequest(command: .rotateAPISecret))
        #expect(resp.ok == false)
        #expect(resp.code == HelperErrorCode.invalidArgument.rawValue)
        #expect(resp.rotatedAPISecret == nil)
        #expect(try Data(contentsOf: sandbox.daemonConfig.configPath) == originalBytes)

        await engine.shutdown()
    }

    @Test("Preserves TUN DNS adoption state across rotation restart and failed-restart rollback")
    func preservesTunDNSOnRotationRestartAndRollback() async throws {
        // 1. Successful rotation restart in TUN mode keeps TUN DNS adopted and system proxy disabled
        do {
            let sandbox = try makeRotateSecretSandbox()
            defer { sandbox.cleanup() }

            let tunDNS = StubTunDNSManager()
            let proxy = RecordingRotateSystemProxyManager()
            let engine = HelperDaemonEngine(
                config: sandbox.daemonConfig,
                processDetector: RotateSecretTestProcessDetector(),
                systemProxyManager: proxy,
                tunDNSManager: tunDNS
            )

            let startResp = await engine.handle(HelperRequest(command: .start))
            #expect(startResp.ok == true)
            #expect(startResp.status?.takeoverMode == .tun)
            #expect(startResp.status?.tunDNSManaged == true)
            #expect(tunDNS.adoptCount == 1)
            #expect(tunDNS.restoreCount == 0)

            let rotateResp = await engine.handle(HelperRequest(command: .rotateAPISecret))
            #expect(rotateResp.ok == true)
            #expect(rotateResp.rotatedAPISecret != nil)
            #expect(rotateResp.status?.running == true)
            #expect(rotateResp.status?.takeoverMode == .tun)
            #expect(rotateResp.status?.tunDNSManaged == true)
            #expect(tunDNS.hasBackup() == true)
            #expect(tunDNS.restoreCount == 0)
            #expect(proxy.enableCount == 0)
            #expect(proxy.isCurrentlyEnabled == false)

            await engine.shutdown()
        }

        // 2. Failed rotation restart with rollback in TUN mode keeps TUN DNS adopted once old core resumes
        do {
            let sandbox = try makeRotateSecretSandbox(
                crashRunUnlessConfigContains: "old-api-secret-token"
            )
            defer { sandbox.cleanup() }

            let tunDNS = StubTunDNSManager()
            let proxy = RecordingRotateSystemProxyManager()
            let engine = HelperDaemonEngine(
                config: sandbox.daemonConfig,
                processDetector: RotateSecretTestProcessDetector(),
                systemProxyManager: proxy,
                tunDNSManager: tunDNS
            )

            let startResp = await engine.handle(HelperRequest(command: .start))
            #expect(startResp.ok == true)
            #expect(tunDNS.hasBackup() == true)

            let failResp = await engine.handle(HelperRequest(command: .rotateAPISecret))
            #expect(failResp.ok == false)
            #expect(failResp.code == HelperErrorCode.startupFailedRolledBack.rawValue)
            #expect(failResp.rotatedAPISecret == nil)
            #expect(failResp.status?.running == true)
            #expect(failResp.status?.takeoverMode == .tun)
            #expect(failResp.status?.tunDNSManaged == true)
            #expect(tunDNS.hasBackup() == true)
            // If the crashing candidate triggered anti-blackhole DNS restore, rollback must re-adopt TUN DNS.
            if tunDNS.restoreCount > 0 {
                #expect(tunDNS.adoptCount >= 2)
            }
            #expect(proxy.enableCount == 0)

            await engine.shutdown()
        }
    }

    @Test("Preserves System Proxy mode across rotation restart and failed-restart rollback")
    func preservesSystemProxyOnRotationRestartAndRollback() async throws {
        let systemProxyAPIConfig = """
        {
          "services": [
            {
              "type": "api",
              "tag": "local-api",
              "listen": "127.0.0.1",
              "listen_port": 20124,
              "secret": "old-api-secret-token"
            }
          ],
          "inbounds": [
            {
              "type": "mixed",
              "tag": "mixed-in",
              "listen": "127.0.0.1",
              "listen_port": 20122
            }
          ],
          "outbounds": [
            { "type": "direct", "tag": "direct" }
          ],
          "route": {
            "final": "direct"
          }
        }
        """

        // 1. Successful rotation restart in System Proxy mode re-enables loopback proxy and leaves TUN DNS untouched
        do {
            let sandbox = try makeRotateSecretSandbox(initialConfigJSON: systemProxyAPIConfig)
            defer { sandbox.cleanup() }
            try TakeoverConfigDeriver.saveState(HelperPersistentState(takeoverMode: .systemProxy), in: sandbox.coreDir)

            let tunDNS = StubTunDNSManager()
            let proxy = RecordingRotateSystemProxyManager()
            let engine = HelperDaemonEngine(
                config: sandbox.daemonConfig,
                processDetector: RotateSecretTestProcessDetector(),
                systemProxyManager: proxy,
                tunDNSManager: tunDNS
            )

            let startResp = await engine.handle(HelperRequest(command: .start))
            #expect(startResp.ok == true)
            #expect(startResp.status?.takeoverMode == .systemProxy)
            #expect(proxy.enableCount == 1)
            #expect(proxy.enabledEndpoints.last?.host == "127.0.0.1")
            #expect(proxy.enabledEndpoints.last?.port == 20122)
            #expect(tunDNS.adoptCount == 0)

            let rotateResp = await engine.handle(HelperRequest(command: .rotateAPISecret))
            #expect(rotateResp.ok == true)
            #expect(rotateResp.rotatedAPISecret != nil)
            #expect(rotateResp.status?.running == true)
            #expect(rotateResp.status?.takeoverMode == .systemProxy)
            #expect(proxy.enableCount == 2)
            #expect(proxy.isCurrentlyEnabled == true)
            #expect(proxy.enabledEndpoints.last?.port == 20122)
            #expect(tunDNS.adoptCount == 0)

            await engine.shutdown()
        }

        // 2. Failed rotation restart with rollback in System Proxy mode restores config, resumes core, and re-enables proxy
        do {
            let sandbox = try makeRotateSecretSandbox(
                initialConfigJSON: systemProxyAPIConfig,
                crashRunUnlessConfigContains: "old-api-secret-token"
            )
            defer { sandbox.cleanup() }
            try TakeoverConfigDeriver.saveState(HelperPersistentState(takeoverMode: .systemProxy), in: sandbox.coreDir)

            let originalBytes = try Data(contentsOf: sandbox.daemonConfig.configPath)
            let tunDNS = StubTunDNSManager()
            let proxy = RecordingRotateSystemProxyManager()
            let engine = HelperDaemonEngine(
                config: sandbox.daemonConfig,
                processDetector: RotateSecretTestProcessDetector(),
                systemProxyManager: proxy,
                tunDNSManager: tunDNS
            )

            let startResp = await engine.handle(HelperRequest(command: .start))
            #expect(startResp.ok == true)
            #expect(proxy.isCurrentlyEnabled == true)

            let failResp = await engine.handle(HelperRequest(command: .rotateAPISecret))
            #expect(failResp.ok == false)
            #expect(failResp.code == HelperErrorCode.startupFailedRolledBack.rawValue)
            #expect(failResp.rotatedAPISecret == nil)
            #expect(failResp.status?.running == true)
            #expect(failResp.status?.takeoverMode == .systemProxy)
            #expect(try Data(contentsOf: sandbox.daemonConfig.configPath) == originalBytes)
            #expect(proxy.disableCount >= 1)
            #expect(proxy.enableCount == 2)
            #expect(proxy.isCurrentlyEnabled == true)
            #expect(proxy.enabledEndpoints.last?.port == 20122)
            #expect(tunDNS.adoptCount == 0)

            await engine.shutdown()
        }
    }
}

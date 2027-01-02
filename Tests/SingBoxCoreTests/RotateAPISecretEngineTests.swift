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
}

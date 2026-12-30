import Darwin
import Foundation
import Testing
@testable import SingBoxCore

private struct RuleSetIntervalTestProcessDetector: ExternalProcessDetecting {
    let externalPIDs: [Int32]

    init(externalPIDs: [Int32] = []) {
        self.externalPIDs = externalPIDs
    }

    func findExternalSingBoxPIDs(excludingManagedPID: Int32?) throws -> [Int32] {
        externalPIDs.filter { $0 != excludingManagedPID }
    }
}

private func makeRuleSetIntervalFakeSingBoxScript(
    version: String = "1.14.9",
    checkExitCode: Int32 = 0,
    checkStderr: String = "mock sing-box check failed",
    crashRunIfConfigContains: String? = nil,
    deleteBackupsOnCrashDir: String? = nil
) -> String {
    let deleteBackupsOnCrashCmd: String
    if let dir = deleteBackupsOnCrashDir {
        deleteBackupsOnCrashCmd = "rm -f \"\(dir)\"/config.json.sync-backup-*"
    } else {
        deleteBackupsOnCrashCmd = ""
    }

    let crashClause: String
    if let marker = crashRunIfConfigContains {
        crashClause = """
        cfg_file=""
        while [ $# -gt 0 ]; do
          if [ "$1" = "-c" ]; then
            shift
            cfg_file="$1"
          fi
          shift
        done
        if [ -n "$cfg_file" ] && grep -q '\(marker)' "$cfg_file"; then
          \(deleteBackupsOnCrashCmd)
          echo "mock runtime crash on bad interval config" >&2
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
        if [ "\(checkExitCode)" != "0" ]; then
          echo "\(checkStderr)" >&2
          exit \(checkExitCode)
        fi
        exit 0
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

private struct RuleSetIntervalSandbox {
    let rootDir: URL
    let coreDir: URL
    let daemonConfig: HelperDaemonConfig

    func cleanup() {
        _ = Darwin.unlink(daemonConfig.socketPath)
        try? FileManager.default.removeItem(at: rootDir)
    }
}

private let sampleRuleSetConfigJSON = """
{
  "services": [
    {
      "type": "api",
      "tag": "local-api",
      "listen": "127.0.0.1",
      "listen_port": 20124,
      "secret": "sandbox-secret-token"
    }
  ],
  "experimental": {
    "cache_file": {
      "enabled": true,
      "path": "cache.db"
    }
  },
  "outbounds": [
    { "type": "direct", "tag": "direct" }
  ],
  "route": {
    "final": "direct",
    "rule_set": [
      {
        "tag": "geosite-cn",
        "type": "remote",
        "format": "binary",
        "url": "https://cdn.example.org/geosite-cn.srs",
        "update_interval": "1d"
      },
      {
        "tag": "geoip-cn",
        "type": "remote",
        "format": "binary",
        "url": "https://cdn.example.org/geoip-cn.srs",
        "update_interval": "3d"
      },
      {
        "tag": "local-direct",
        "type": "local",
        "format": "source",
        "path": "local.json"
      }
    ]
  }
}
"""

private func makeRuleSetIntervalSandbox(
    initialConfigJSON: String = sampleRuleSetConfigJSON,
    checkExitCode: Int32 = 0,
    checkStderr: String = "mock sing-box check failed",
    crashRunIfConfigContains: String? = nil,
    deleteBackupsOnCrash: Bool = false
) throws -> RuleSetIntervalSandbox {
    let fm = FileManager.default
    let rootDir = fm.temporaryDirectory
        .appendingPathComponent("sb-rsint-\(UUID().uuidString)", isDirectory: true)
    let coreDir = rootDir.appendingPathComponent("core", isDirectory: true)
    let binDir = coreDir.appendingPathComponent("bin", isDirectory: true)
    let backupsDir = coreDir.appendingPathComponent("backups", isDirectory: true)
    try fm.createDirectory(at: binDir, withIntermediateDirectories: true)
    try fm.createDirectory(at: backupsDir, withIntermediateDirectories: true)

    let binaryURL = binDir.appendingPathComponent("sing-box")
    let script = makeRuleSetIntervalFakeSingBoxScript(
        checkExitCode: checkExitCode,
        checkStderr: checkStderr,
        crashRunIfConfigContains: crashRunIfConfigContains,
        deleteBackupsOnCrashDir: deleteBackupsOnCrash ? backupsDir.path : nil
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
        socketPath: "/tmp/sb-rsi-\(String(UUID().uuidString.prefix(8))).sock",
        allowedUID: getuid(),
        healthGraceSeconds: 0.25,
        stopTimeoutSeconds: 2.0
    )
    return RuleSetIntervalSandbox(rootDir: rootDir, coreDir: coreDir, daemonConfig: daemonConfig)
}

@Suite("HelperDaemonEngine Set Rule-Set Update Interval E2E", .serialized)
struct RuleSetUpdateIntervalEngineTests {
    @Test("Updates stopped core config atomically with backup, 0600 perms, and updated ruleSetSummary")
    func updatesStoppedConfigAtomicallyWithBackup() async throws {
        let sandbox = try makeRuleSetIntervalSandbox()
        defer { sandbox.cleanup() }

        let engine = HelperDaemonEngine(
            config: sandbox.daemonConfig,
            processDetector: RuleSetIntervalTestProcessDetector(),
            tunDNSManager: StubTunDNSManager()
        )
        defer { Task { await engine.shutdown() } }

        let originalBytes = try Data(contentsOf: sandbox.daemonConfig.configPath)
        let resp = await engine.handle(HelperRequest.setRuleSetUpdateInterval("7d"))

        #expect(resp.ok == true)
        #expect(resp.wasCoreRunning == false)
        #expect(resp.status?.running == false)
        #expect(resp.status?.pid == nil)

        let summary = try #require(resp.status?.ruleSetSummary)
        #expect(summary.remoteCount == 2)
        #expect(summary.localCount == 1)
        #expect(summary.dominantRemoteUpdateInterval == "7d")
        #expect(summary.hasUniformRemoteUpdateInterval == true)

        // Verify config.json permissions are 0600 and backup contains original bytes
        let cfgAttrs = try FileManager.default.attributesOfItem(atPath: sandbox.daemonConfig.configPath.path)
        let cfgPerms = (cfgAttrs[.posixPermissions] as? NSNumber)?.uint16Value ?? 0
        #expect((cfgPerms & 0o777) == 0o600)

        let backups = try FileManager.default.contentsOfDirectory(
            at: sandbox.daemonConfig.backupsDir,
            includingPropertiesForKeys: nil
        )
        #expect(backups.count == 1)
        let backupBytes = try Data(contentsOf: backups[0])
        #expect(backupBytes == originalBytes)

        // Ensure no leftover temporary files remain in coreDir
        let coreItems = try FileManager.default.contentsOfDirectory(atPath: sandbox.coreDir.path)
        #expect(coreItems.filter { $0.contains(".ruleset-interval-") }.isEmpty)

        // Ensure services/experimental/outbounds were preserved intact
        let updatedRoot = try #require(
            JSONSerialization.jsonObject(with: Data(contentsOf: sandbox.daemonConfig.configPath)) as? [String: Any]
        )
        let services = try #require(updatedRoot["services"] as? [[String: Any]])
        #expect(services.first?["secret"] as? String == "sandbox-secret-token")

        await engine.shutdown()
    }

    @Test("Preserves config.json byte-for-byte when sing-box check fails")
    func checkFailureLeavesOriginalConfigUntouched() async throws {
        let sandbox = try makeRuleSetIntervalSandbox(
            checkExitCode: 1,
            checkStderr: "FATAL: invalid route rule_set syntax"
        )
        defer { sandbox.cleanup() }

        let engine = HelperDaemonEngine(
            config: sandbox.daemonConfig,
            processDetector: RuleSetIntervalTestProcessDetector(),
            tunDNSManager: StubTunDNSManager()
        )
        defer { Task { await engine.shutdown() } }

        let originalBytes = try Data(contentsOf: sandbox.daemonConfig.configPath)
        let resp = await engine.handle(HelperRequest.setRuleSetUpdateInterval("14d"))

        #expect(resp.ok == false)
        #expect(resp.code == HelperErrorCode.configCheckFailed.rawValue)

        let afterBytes = try Data(contentsOf: sandbox.daemonConfig.configPath)
        #expect(afterBytes == originalBytes)

        // Ensure temp file was cleaned up
        let coreItems = try FileManager.default.contentsOfDirectory(atPath: sandbox.coreDir.path)
        #expect(coreItems.filter { $0.contains(".ruleset-interval-") }.isEmpty)

        // Ensure no backup was written when check failed
        let backups = try FileManager.default.contentsOfDirectory(atPath: sandbox.daemonConfig.backupsDir.path)
        #expect(backups.isEmpty)

        await engine.shutdown()
    }

    @Test("Smoothly reloads running core over real UDS and returns new ruleSetSummary")
    func runningCoreSmoothReloadOverRealUDS() async throws {
        let sandbox = try makeRuleSetIntervalSandbox()
        defer { sandbox.cleanup() }

        let engine = HelperDaemonEngine(
            config: sandbox.daemonConfig,
            processDetector: RuleSetIntervalTestProcessDetector(),
            tunDNSManager: StubTunDNSManager()
        )
        let server = HelperUnixSocketServer(engine: engine)
        try server.start()
        defer { server.stop() }

        let client = HelperSocketClient(socketPath: sandbox.daemonConfig.socketPath)
        let startStatus = try await client.startCore()
        #expect(startStatus.running == true)
        let oldPID = try #require(startStatus.pid)

        let updateResp = try await client.setRuleSetUpdateInterval("14d")
        #expect(updateResp.ok == true)
        #expect(updateResp.wasCoreRunning == true)

        let newStatus = try #require(updateResp.status)
        #expect(newStatus.running == true)
        let newPID = try #require(newStatus.pid)
        #expect(newPID != oldPID)

        let summary = try #require(newStatus.ruleSetSummary)
        #expect(summary.dominantRemoteUpdateInterval == "14d")
        #expect(summary.hasUniformRemoteUpdateInterval == true)

        await engine.shutdown()
    }

    @Test("Rolls back config.json and resumes old core when restart fails health check")
    func restartFailureRollsBackConfigAndResumesOldCore() async throws {
        let sandbox = try makeRuleSetIntervalSandbox(
            crashRunIfConfigContains: "\"30d\""
        )
        defer { sandbox.cleanup() }

        let engine = HelperDaemonEngine(
            config: sandbox.daemonConfig,
            processDetector: RuleSetIntervalTestProcessDetector(),
            tunDNSManager: StubTunDNSManager()
        )
        let originalBytes = try Data(contentsOf: sandbox.daemonConfig.configPath)

        let startResp = await engine.handle(HelperRequest(command: .start))
        #expect(startResp.ok == true)
        #expect(startResp.status?.running == true)

        let failResp = await engine.handle(HelperRequest.setRuleSetUpdateInterval("30d"))
        #expect(failResp.ok == false)
        #expect(failResp.code == HelperErrorCode.startupFailedRolledBack.rawValue)
        #expect(failResp.wasCoreRunning == true)
        #expect(failResp.status?.running == true)

        // Original config.json restored byte-for-byte
        let restoredBytes = try Data(contentsOf: sandbox.daemonConfig.configPath)
        #expect(restoredBytes == originalBytes)

        // Summary reflects original mixed intervals (dominant 1d, non-uniform)
        let summary = try #require(failResp.status?.ruleSetSummary)
        #expect(summary.dominantRemoteUpdateInterval == "1d")
        #expect(summary.hasUniformRemoteUpdateInterval == false)

        await engine.shutdown()
    }

    @Test("Rejects symlink config.json without modifying target file")
    func rejectsSymlinkConfigPath() async throws {
        let sandbox = try makeRuleSetIntervalSandbox()
        defer { sandbox.cleanup() }

        let fm = FileManager.default
        let victimURL = sandbox.rootDir.appendingPathComponent("victim.json")
        try Data(sampleRuleSetConfigJSON.utf8).write(to: victimURL)
        try fm.removeItem(at: sandbox.daemonConfig.configPath)
        try fm.createSymbolicLink(atPath: sandbox.daemonConfig.configPath.path, withDestinationPath: victimURL.path)

        let engine = HelperDaemonEngine(
            config: sandbox.daemonConfig,
            processDetector: RuleSetIntervalTestProcessDetector(),
            tunDNSManager: StubTunDNSManager()
        )
        let resp = await engine.handle(HelperRequest.setRuleSetUpdateInterval("7d"))
        #expect(resp.ok == false)
        #expect(resp.code == HelperErrorCode.invalidArgument.rawValue)

        // Victim file untouched
        #expect(try String(contentsOf: victimURL, encoding: .utf8) == sampleRuleSetConfigJSON)
        await engine.shutdown()
    }

    @Test("Reports explicit rollback failure without false rolled_back step when restart and backup restore both fail")
    func restartFailureWithMissingBackupReportsRollbackFailure() async throws {
        let sandbox = try makeRuleSetIntervalSandbox(
            crashRunIfConfigContains: "\"30d\"",
            deleteBackupsOnCrash: true
        )
        defer { sandbox.cleanup() }

        let engine = HelperDaemonEngine(
            config: sandbox.daemonConfig,
            processDetector: RuleSetIntervalTestProcessDetector(),
            tunDNSManager: StubTunDNSManager()
        )

        let startResp = await engine.handle(HelperRequest(command: .start))
        #expect(startResp.ok == true)
        #expect(startResp.status?.running == true)

        let failResp = await engine.handle(HelperRequest.setRuleSetUpdateInterval("30d"))
        #expect(failResp.ok == false)
        #expect(failResp.code == HelperErrorCode.startupFailed.rawValue)
        #expect(failResp.wasCoreRunning == true)

        let steps = failResp.steps ?? []
        #expect(steps.contains(where: { $0.hasPrefix("ruleset_interval_rollback_failed:") }))
        #expect(!steps.contains(where: { $0.hasPrefix("ruleset_interval_rolled_back:") }))
        #expect(!steps.contains("rollback_old_core_restarted"))

        let message = try #require(failResp.message)
        #expect(message.contains(sandbox.daemonConfig.backupsDir.path))
        #expect(message.contains("config.json.sync-backup-"))

        await engine.shutdown()
    }

    @Test("Reports explicit rollback failure without false rolled_back step when derived check and backup restore both fail")
    func derivedCheckFailureWithMissingBackupReportsRollbackFailure() async throws {
        let systemProxyCapableConfig = """
        {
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
            "final": "direct",
            "rule_set": [
              {
                "tag": "geosite-cn",
                "type": "remote",
                "format": "binary",
                "url": "https://cdn.example.org/geosite-cn.srs",
                "update_interval": "1d"
              }
            ]
          }
        }
        """

        let sandbox = try makeRuleSetIntervalSandbox(
            initialConfigJSON: systemProxyCapableConfig
        )
        defer { sandbox.cleanup() }

        // Persist system_proxy takeover mode state before engine init
        try TakeoverConfigDeriver.saveState(HelperPersistentState(takeoverMode: .systemProxy), in: sandbox.coreDir)

        let engine = HelperDaemonEngine(
            config: sandbox.daemonConfig,
            processDetector: RuleSetIntervalTestProcessDetector(),
            systemProxyManager: MockRollbackSystemProxyManager(),
            tunDNSManager: StubTunDNSManager()
        )
        // Re-write fake binary so derived check (.runtime/active-config.json) passes on initial "1d" start
        // and fails + deletes backup when checking the derived "14d" config.
        let selectiveScript = """
        #!/bin/sh
        cmd="$1"
        shift
        case "$cmd" in
          version)
            echo "sing-box version 1.14.9"
            exit 0
            ;;
          check)
            check_cfg=""
            prev=""
            for arg in "$@"; do
              if [ "$prev" = "-c" ]; then
                check_cfg="$arg"
              fi
              prev="$arg"
            done
            case "$check_cfg" in
              */.runtime/active-config.json)
                if [ -n "$check_cfg" ] && grep -q '"14d"' "$check_cfg"; then
                  rm -f "\(sandbox.daemonConfig.backupsDir.path)"/config.json.sync-backup-*
                  echo "mock derived config check failed on 14d" >&2
                  exit 1
                fi
                ;;
            esac
            exit 0
            ;;
          run)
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
        try Data(selectiveScript.utf8).write(to: sandbox.daemonConfig.binaryPath)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: sandbox.daemonConfig.binaryPath.path)

        let startResp = await engine.handle(HelperRequest(command: .start))
        #expect(startResp.ok == true)
        #expect(startResp.status?.running == true)
        #expect(startResp.status?.takeoverMode == .systemProxy)

        let failResp = await engine.handle(HelperRequest.setRuleSetUpdateInterval("14d"))
        #expect(failResp.ok == false)
        #expect(failResp.code == HelperErrorCode.startupFailed.rawValue)
        #expect(failResp.wasCoreRunning == true)

        let steps = failResp.steps ?? []
        #expect(steps.contains(where: { $0.hasPrefix("ruleset_interval_rollback_failed:") }))
        #expect(!steps.contains(where: { $0.hasPrefix("ruleset_interval_rolled_back:") }))

        let message = try #require(failResp.message)
        #expect(message.contains(sandbox.daemonConfig.backupsDir.path))
        #expect(message.contains("config.json.sync-backup-"))

        await engine.shutdown()
    }
}

private final class MockRollbackSystemProxyManager: SystemProxyManaging, @unchecked Sendable {
    func enableLoopbackProxy(host: String, port: Int, bypassDomains: [String]) throws {}
    func disableAll() throws {}
    func recoverIfNeeded() throws {}
}

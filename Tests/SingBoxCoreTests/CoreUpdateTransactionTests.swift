import Foundation
import Testing
@testable import SingBoxCore

private struct MockProcessDetector: ExternalProcessDetecting {
    let externalPIDs: [Int32]
    func findExternalSingBoxPIDs(excludingManagedPID: Int32?) -> [Int32] {
        externalPIDs.filter { $0 != excludingManagedPID }
    }
}

private struct MockReleaseFetcher: CoreReleaseFetching {
    let versionTag: String
    let scriptBody: String
    let forcedError: CoreReleaseFetchError?

    init(versionTag: String, scriptBody: String, forcedError: CoreReleaseFetchError? = nil) {
        self.versionTag = versionTag
        self.scriptBody = scriptBody
        self.forcedError = forcedError
    }

    func fetchAndStageRelease(targetVersion: String?, stagingDirectory: URL) async throws -> StagedCoreRelease {
        if let forcedError {
            throw forcedError
        }
        let staged = stagingDirectory.appendingPathComponent("sing-box-staged")
        try Data(scriptBody.utf8).write(to: staged)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: staged.path)
        let hash = GitHubCoreReleaseFetcher.sha256Hex(of: Data(scriptBody.utf8))
        return StagedCoreRelease(versionTag: versionTag, stagedBinaryURL: staged, sha256Hex: hash)
    }
}

private func makeFakeSingBoxScript(
    version: String,
    checkExitCode: Int32 = 0,
    runCrashesImmediately: Bool = false,
    failRunWhenCacheMissing: Bool = false
) -> String {
    """
    #!/bin/sh
    cmd="$1"
    case "$cmd" in
      version)
        echo "sing-box version \(version)"
        exit 0
        ;;
      check)
        if [ "\(checkExitCode)" != "0" ]; then
          echo "mock config check failed for \(version)" >&2
          exit \(checkExitCode)
        fi
        exit 0
        ;;
      run)
        if [ "\(failRunWhenCacheMissing ? "1" : "0")" = "1" ] && [ ! -f "cache.db" ]; then
          echo "mock crash when cache.db missing" >&2
          exit 2
        fi
        if [ "\(runCrashesImmediately ? "1" : "0")" = "1" ]; then
          echo "mock startup crash for \(version)" >&2
          exit 1
        fi
        trap 'exit 0' TERM INT
        while true; do sleep 1; done
        ;;
      *)
        exit 1
        ;;
    esac
    """
}

private func makeTempCoreSandbox(
    initialVersion: String = "1.14.8",
    useConfigDirectory: Bool = false
) throws -> (rootDir: URL, config: HelperDaemonConfig) {
    let fm = FileManager.default
    let rootDir = fm.temporaryDirectory
        .appendingPathComponent("sb-txn-\(UUID().uuidString)", isDirectory: true)
    let binDir = rootDir.appendingPathComponent("bin", isDirectory: true)
    let backupsDir = rootDir.appendingPathComponent("backups", isDirectory: true)
    try fm.createDirectory(at: binDir, withIntermediateDirectories: true)
    try fm.createDirectory(at: backupsDir, withIntermediateDirectories: true)

    let binaryURL = binDir.appendingPathComponent("sing-box")
    let initialScript = makeFakeSingBoxScript(version: initialVersion)
    try Data(initialScript.utf8).write(to: binaryURL)
    try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: binaryURL.path)

    let configJSON = """
    {
      "experimental": {
        "cache_file": {
          "enabled": true,
          "path": "cache.db"
        }
      }
    }
    """

    let configPath: URL
    if useConfigDirectory {
        let configD = rootDir.appendingPathComponent("config.d", isDirectory: true)
        try fm.createDirectory(at: configD, withIntermediateDirectories: true)
        try Data(configJSON.utf8).write(to: configD.appendingPathComponent("config.json"))
        configPath = configD
    } else {
        let cfgFile = rootDir.appendingPathComponent("config.json")
        try Data(configJSON.utf8).write(to: cfgFile)
        configPath = cfgFile
    }

    let cacheFile = rootDir.appendingPathComponent("cache.db")
    try Data("initial-cache-data".utf8).write(to: cacheFile)

    let daemonConfig = HelperDaemonConfig(
        coreDir: rootDir,
        binaryPath: binaryURL,
        backupsDir: backupsDir,
        configPath: configPath,
        socketPath: "/tmp/sb-unused-\(String(UUID().uuidString.prefix(8))).sock",
        allowedUID: getuid(),
        healthGraceSeconds: 0.25,
        stopTimeoutSeconds: 2.0
    )
    return (rootDir, daemonConfig)
}

@Suite("Core Update Transaction, Rollback, Conflict & Rule-Set Refresh")
struct CoreUpdateTransactionTests {
    @Test("Refuses to start when external sing-box process conflict exists (Red Line 1)")
    func refusesStartOnExternalConflict() async throws {
        let (rootDir, config) = try makeTempCoreSandbox()
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let engine = HelperDaemonEngine(
            config: config,
            releaseFetcher: MockReleaseFetcher(versionTag: "v1.14.9", scriptBody: ""),
            processDetector: MockProcessDetector(externalPIDs: [55555])
        )
        defer { Task { await engine.shutdown() } }

        let resp = await engine.handle(HelperRequest(command: .start))
        #expect(resp.ok == false)
        #expect(resp.code == HelperErrorCode.externalConflict.rawValue)
        #expect(resp.status?.running == false)
        #expect(resp.status?.externalConflictPIDs == [55555])
    }

    @Test("Executes 4-step update cleanly and supports manual rollback-core")
    func happyPathFourStepUpdateAndRollback() async throws {
        let (rootDir, config) = try makeTempCoreSandbox(initialVersion: "1.14.8")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let fetcher = MockReleaseFetcher(
            versionTag: "v1.14.9",
            scriptBody: makeFakeSingBoxScript(version: "1.14.9")
        )
        let engine = HelperDaemonEngine(
            config: config,
            releaseFetcher: fetcher,
            processDetector: MockProcessDetector(externalPIDs: [])
        )

        // Start v1.14.8
        let startResp = await engine.handle(HelperRequest(command: .start))
        #expect(startResp.ok == true)
        #expect(startResp.status?.running == true)
        #expect(startResp.status?.coreVersion == "1.14.8")
        let oldPID = try #require(startResp.status?.pid)

        // Run 4-step update to v1.14.9
        let updateResp = await engine.handle(HelperRequest(command: .updateCore, targetVersion: "v1.14.9"))
        #expect(updateResp.ok == true)
        #expect(updateResp.status?.running == true)
        #expect(updateResp.status?.coreVersion == "1.14.9")
        #expect(updateResp.status?.backupVersion == "1.14.8")
        #expect(updateResp.status?.pid != oldPID)
        #expect(updateResp.steps?.contains(where: { $0.hasPrefix("step1_sha256_verified:") }) == true)
        #expect(updateResp.steps?.contains(where: { $0.hasPrefix("step3_backup_created:") }) == true)
        #expect(updateResp.steps?.contains("step4a_config_check_passed") == true)
        #expect(updateResp.steps?.contains("step4b_atomic_swap_done") == true)

        // Manual rollback to v1.14.8
        let rollbackResp = await engine.handle(HelperRequest(command: .rollbackCore))
        #expect(rollbackResp.ok == true)
        #expect(rollbackResp.status?.running == true)
        #expect(rollbackResp.status?.coreVersion == "1.14.8")

        _ = await engine.handle(HelperRequest(command: .stop))
        let finalStatus = await engine.currentStatus()
        #expect(finalStatus.running == false)
    }

    @Test("Aborts update cleanly without touching running core when sing-box check fails")
    func abortsOnConfigCheckFailure() async throws {
        let (rootDir, config) = try makeTempCoreSandbox(initialVersion: "1.14.8")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let badCheckFetcher = MockReleaseFetcher(
            versionTag: "v1.14.9",
            scriptBody: makeFakeSingBoxScript(version: "1.14.9", checkExitCode: 1)
        )
        let engine = HelperDaemonEngine(
            config: config,
            releaseFetcher: badCheckFetcher,
            processDetector: MockProcessDetector(externalPIDs: [])
        )

        let startResp = await engine.handle(HelperRequest(command: .start))
        #expect(startResp.ok == true)
        let originalPID = try #require(startResp.status?.pid)

        let updateResp = await engine.handle(HelperRequest(command: .updateCore, targetVersion: "v1.14.9"))
        #expect(updateResp.ok == false)
        #expect(updateResp.code == HelperErrorCode.configCheckFailed.rawValue)
        // Running core must remain untouched with the exact same PID and version!
        #expect(updateResp.status?.running == true)
        #expect(updateResp.status?.pid == originalPID)
        #expect(updateResp.status?.coreVersion == "1.14.8")

        await engine.shutdown()
    }

    @Test("Auto-rolls back to backup binary and restarts old core when new binary crashes on startup")
    func autoRollbackOnStartupCrash() async throws {
        let (rootDir, config) = try makeTempCoreSandbox(initialVersion: "1.14.8")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let crashingFetcher = MockReleaseFetcher(
            versionTag: "v1.14.9",
            scriptBody: makeFakeSingBoxScript(version: "1.14.9", checkExitCode: 0, runCrashesImmediately: true)
        )
        let engine = HelperDaemonEngine(
            config: config,
            releaseFetcher: crashingFetcher,
            processDetector: MockProcessDetector(externalPIDs: [])
        )

        let startResp = await engine.handle(HelperRequest(command: .start))
        #expect(startResp.ok == true)
        #expect(startResp.status?.coreVersion == "1.14.8")

        let updateResp = await engine.handle(HelperRequest(command: .updateCore, targetVersion: "v1.14.9"))
        #expect(updateResp.ok == false)
        #expect(updateResp.code == HelperErrorCode.startupFailedRolledBack.rawValue)
        #expect(updateResp.status?.running == true)
        #expect(updateResp.status?.coreVersion == "1.14.8")
        #expect(updateResp.steps?.contains("rollback_old_core_restarted") == true)

        await engine.shutdown()
    }

    @Test("Rejects update when SHA256 checksum is missing or mismatched")
    func rejectsChecksumMismatch() async throws {
        let (rootDir, config) = try makeTempCoreSandbox(initialVersion: "1.14.8")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let mismatchFetcher = MockReleaseFetcher(
            versionTag: "v1.14.9",
            scriptBody: "",
            forcedError: .checksumMismatch(expected: String(repeating: "a", count: 64), actual: String(repeating: "b", count: 64))
        )
        let engine = HelperDaemonEngine(
            config: config,
            releaseFetcher: mismatchFetcher,
            processDetector: MockProcessDetector(externalPIDs: [])
        )

        let resp = await engine.handle(HelperRequest(command: .updateCore, targetVersion: "v1.14.9"))
        #expect(resp.ok == false)
        #expect(resp.code == HelperErrorCode.checksumMismatch.rawValue)

        // Verify SHA256 parsing helpers directly
        let sampleHash = GitHubCoreReleaseFetcher.sha256Hex(of: Data("hello".utf8))
        #expect(sampleHash == "2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824")
        #expect(
            GitHubCoreReleaseFetcher.extractSHA256(
                forAssetName: "sing-box-1.14.9-darwin-arm64.tar.gz",
                fromDigestField: "sha256:\(sampleHash)"
            ) == sampleHash
        )
        let checksumText = """
        0000000000000000000000000000000000000000000000000000000000000000  other-asset.tar.gz
        \(sampleHash)  sing-box-1.14.9-darwin-arm64.tar.gz
        """
        #expect(
            GitHubCoreReleaseFetcher.extractSHA256(
                forAssetName: "sing-box-1.14.9-darwin-arm64.tar.gz",
                fromChecksumText: checksumText
            ) == sampleHash
        )
    }

    @Test("Backs up cache.db, clears it, restarts cleanly, and restores cache.db if restart fails")
    func refreshRuleSetBackupAndRollback() async throws {
        // 1. Happy path with config.d directory mode as well!
        let (rootDir, config) = try makeTempCoreSandbox(initialVersion: "1.14.8", useConfigDirectory: true)
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let engine = HelperDaemonEngine(
            config: config,
            releaseFetcher: MockReleaseFetcher(versionTag: "v1.14.9", scriptBody: ""),
            processDetector: MockProcessDetector(externalPIDs: [])
        )

        _ = await engine.handle(HelperRequest(command: .start))
        let refreshResp = await engine.handle(HelperRequest(command: .refreshRuleset))
        #expect(refreshResp.ok == true)
        #expect(refreshResp.status?.running == true)
        #expect(refreshResp.steps?.contains(where: { $0.hasPrefix("cache_db_backed_up:") }) == true)
        #expect(refreshResp.steps?.contains("cache_db_cleared") == true)
        #expect(!FileManager.default.fileExists(atPath: rootDir.appendingPathComponent("cache.db").path))
        let backups = try FileManager.default.contentsOfDirectory(atPath: config.backupsDir.path)
        #expect(backups.contains(where: { $0.hasPrefix("cache.db-") }))
        await engine.shutdown()

        // 2. Failure path: if core fails to restart after cache removal, cache.db is restored automatically!
        let (failRoot, failConfig) = try makeTempCoreSandbox(initialVersion: "1.14.8")
        defer { try? FileManager.default.removeItem(at: failRoot) }

        let strictScript = makeFakeSingBoxScript(version: "1.14.8", failRunWhenCacheMissing: true)
        try Data(strictScript.utf8).write(to: failConfig.binaryPath)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: failConfig.binaryPath.path)

        let failEngine = HelperDaemonEngine(
            config: failConfig,
            releaseFetcher: MockReleaseFetcher(versionTag: "v1.14.9", scriptBody: ""),
            processDetector: MockProcessDetector(externalPIDs: [])
        )

        _ = await failEngine.handle(HelperRequest(command: .start))
        let failResp = await failEngine.handle(HelperRequest(command: .refreshRuleset))
        #expect(failResp.ok == false)
        #expect(failResp.code == HelperErrorCode.startupFailedRolledBack.rawValue)
        #expect(failResp.status?.running == true)
        #expect(FileManager.default.fileExists(atPath: failRoot.appendingPathComponent("cache.db").path))
        let restoredContent = try String(contentsOf: failRoot.appendingPathComponent("cache.db"), encoding: .utf8)
        #expect(restoredContent == "initial-cache-data")

        await failEngine.shutdown()
    }
}

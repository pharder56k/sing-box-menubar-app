import Foundation
import Testing
@testable import SingBoxCore

private struct MockProcessDetector: ExternalProcessDetecting {
    let externalPIDs: [Int32]
    let forcedError: Error?

    init(externalPIDs: [Int32], forcedError: Error? = nil) {
        self.externalPIDs = externalPIDs
        self.forcedError = forcedError
    }

    func findExternalSingBoxPIDs(excludingManagedPID: Int32?) throws -> [Int32] {
        if let forcedError {
            throw forcedError
        }
        return externalPIDs.filter { $0 != excludingManagedPID }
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
    failRunWhenCacheMissing: Bool = false,
    writePartialCacheBeforeCrash: Bool = false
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
          if [ "\(writePartialCacheBeforeCrash ? "1" : "0")" = "1" ]; then
            printf "partial-corrupt-cache" > cache.db
            printf "partial-wal" > cache.db-wal
          fi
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
        logFilePath: rootDir.appendingPathComponent("sing-box.log"),
        socketPath: "/tmp/sb-unused-\(String(UUID().uuidString.prefix(8))).sock",
        allowedUID: getuid(),
        healthGraceSeconds: 0.25,
        stopTimeoutSeconds: 2.0
    )
    return (rootDir, daemonConfig)
}

@Suite("Core Update Transaction, Rollback, Conflict & Rule-Set Refresh")
struct CoreUpdateTransactionTests {
    @Test("Refuses to start when external sing-box process conflict exists or ps fails closed (Red Line 1)")
    func refusesStartOnExternalConflictAndFailClosed() async throws {
        let (rootDir, config) = try makeTempCoreSandbox()
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let engine = HelperDaemonEngine(
            config: config,
            releaseFetcher: MockReleaseFetcher(versionTag: "v1.14.9", scriptBody: ""),
            processDetector: MockProcessDetector(externalPIDs: [55555]),
            tunDNSManager: StubTunDNSManager()
        )
        let resp = await engine.handle(HelperRequest(command: .start))
        #expect(resp.ok == false)
        #expect(resp.code == HelperErrorCode.externalConflict.rawValue)
        #expect(resp.status?.running == false)
        #expect(resp.status?.externalConflictPIDs == [55555])
        await engine.shutdown()

        // Fail closed when /bin/ps errors
        let failingEngine = HelperDaemonEngine(
            config: config,
            releaseFetcher: MockReleaseFetcher(versionTag: "v1.14.9", scriptBody: ""),
            processDetector: MockProcessDetector(externalPIDs: [], forcedError: ProcessDetectionError.psFailed("simulated")),
            tunDNSManager: StubTunDNSManager()
        )
        let failClosedResp = await failingEngine.handle(HelperRequest(command: .start))
        #expect(failClosedResp.ok == false)
        #expect(failClosedResp.code == HelperErrorCode.externalConflict.rawValue)
        await failingEngine.shutdown()
    }

    @Test("SystemSingBoxProcessDetector matches sing-box and sing-box-latest while excluding helper/app")
    func processDetectorMatchingRules() {
        let samplePS = """
          101 /usr/local/bin/sing-box
          202 /Users/example/Library/Application Support/GUI.for.SingBox/sing-box/sing-box-latest
          303 /opt/homebrew/bin/sing-box-1.14.8
          404 /Library/Application Support/sing-box-menubar/bin/SingBoxHelper
          505 /Applications/SingBoxMenuBar.app/Contents/MacOS/SingBoxMenuBar
          606 /usr/bin/sing-box
          707 /usr/bin/sing-box
        """
        let matched = SystemSingBoxProcessDetector.parseSingBoxPIDs(
            fromPsOutput: samplePS,
            selfPID: 606,
            excludingManagedPID: 707
        )
        #expect(matched == [101, 202, 303])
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
            processDetector: MockProcessDetector(externalPIDs: []),
            tunDNSManager: StubTunDNSManager()
        )

        let startResp = await engine.handle(HelperRequest(command: .start))
        #expect(startResp.ok == true)
        #expect(startResp.status?.running == true)
        #expect(startResp.status?.coreVersion == "1.14.8")
        let oldPID = try #require(startResp.status?.pid)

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

        let rollbackResp = await engine.handle(HelperRequest(command: .rollbackCore))
        #expect(rollbackResp.ok == true)
        #expect(rollbackResp.status?.running == true)
        #expect(rollbackResp.status?.coreVersion == "1.14.8")

        _ = await engine.handle(HelperRequest(command: .stop))
        let finalStatus = await engine.currentStatus()
        #expect(finalStatus.running == false)
    }

    @Test("Aborts update cleanly without touching running core or creating redundant backup when check fails")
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
            processDetector: MockProcessDetector(externalPIDs: []),
            tunDNSManager: StubTunDNSManager()
        )

        let startResp = await engine.handle(HelperRequest(command: .start))
        #expect(startResp.ok == true)
        let originalPID = try #require(startResp.status?.pid)

        let updateResp = await engine.handle(HelperRequest(command: .updateCore, targetVersion: "v1.14.9"))
        #expect(updateResp.ok == false)
        #expect(updateResp.code == HelperErrorCode.configCheckFailed.rawValue)
        #expect(updateResp.status?.running == true)
        #expect(updateResp.status?.pid == originalPID)
        #expect(updateResp.status?.coreVersion == "1.14.8")
        let backups = try FileManager.default.contentsOfDirectory(atPath: config.backupsDir.path)
        #expect(backups.isEmpty)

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
            processDetector: MockProcessDetector(externalPIDs: []),
            tunDNSManager: StubTunDNSManager()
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

        // Verify startup diagnostic log was written to sing-box.log (not discarded to /dev/null).
        let logContent = try String(contentsOf: config.logFilePath, encoding: .utf8)
        #expect(logContent.contains("mock startup crash for 1.14.9"))

        await engine.shutdown()
    }

    @Test("Rejects checksum mismatch and gates single-token hashes strictly to exact <archive>.sha256")
    func checksumMatchingAndExactGating() async throws {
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
            processDetector: MockProcessDetector(externalPIDs: []),
            tunDNSManager: StubTunDNSManager()
        )

        let resp = await engine.handle(HelperRequest(command: .updateCore, targetVersion: "v1.14.9"))
        #expect(resp.ok == false)
        #expect(resp.code == HelperErrorCode.checksumMismatch.rawValue)

        let sampleHash = GitHubCoreReleaseFetcher.sha256Hex(of: Data("hello".utf8))
        #expect(sampleHash == "2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824")

        // Single-token hash MUST be rejected when allowSingleTokenHash == false (prevents unrelated .sha256 poisoning)
        #expect(
            GitHubCoreReleaseFetcher.extractSHA256(
                forAssetName: "sing-box-1.14.9-darwin-arm64.tar.gz",
                fromChecksumText: sampleHash,
                allowSingleTokenHash: false
            ) == nil
        )
        // Single-token hash accepted ONLY when allowSingleTokenHash == true (exact <archive>.sha256 match)
        #expect(
            GitHubCoreReleaseFetcher.extractSHA256(
                forAssetName: "sing-box-1.14.9-darwin-arm64.tar.gz",
                fromChecksumText: sampleHash,
                allowSingleTokenHash: true
            ) == sampleHash
        )

        // Prioritization puts exact match first and drops unrelated single-asset .sha256 files
        let assets = [
            "sing-box-1.14.9-linux-amd64.tar.gz.sha256",
            "checksums.txt",
            "sing-box-1.14.9-darwin-arm64.tar.gz.sha256"
        ]
        let prioritized = GitHubCoreReleaseFetcher.prioritizedChecksumAssetNames(
            allAssetNames: assets,
            forArchive: "sing-box-1.14.9-darwin-arm64.tar.gz"
        )
        #expect(prioritized.count == 2)
        #expect(prioritized[0].name == "sing-box-1.14.9-darwin-arm64.tar.gz.sha256")
        #expect(prioritized[0].allowSingleTokenHash == true)
        #expect(prioritized[1].name == "checksums.txt")
        #expect(prioritized[1].allowSingleTokenHash == false)
    }

    @Test("Rejects tarballs containing symlinks or hardlinks via tar -tvzf pre-inspection (P0-1)")
    func rejectsTarballSymlinksAndHardlinks() throws {
        let fm = FileManager.default
        let workDir = fm.temporaryDirectory
            .appendingPathComponent("sb-tar-sec-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: workDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: workDir) }

        // 1. Archive with symlink
        let symSrc = workDir.appendingPathComponent("sym-src", isDirectory: true)
        try fm.createDirectory(at: symSrc, withIntermediateDirectories: true)
        try fm.createSymbolicLink(atPath: symSrc.appendingPathComponent("sing-box").path, withDestinationPath: "/etc/hosts")
        let symTar = workDir.appendingPathComponent("symlink.tar.gz")
        let symBuild = try ProcessRunner.run(executable: "/usr/bin/tar", arguments: ["-czf", symTar.path, "-C", symSrc.path, "sing-box"])
        #expect(symBuild.exitCode == 0)

        let stage1 = workDir.appendingPathComponent("stage1", isDirectory: true)
        try fm.createDirectory(at: stage1, withIntermediateDirectories: true)
        #expect(throws: CoreReleaseFetchError.self) {
            _ = try GitHubCoreReleaseFetcher.verifyAndExtractTarGz(archiveURL: symTar, into: stage1)
        }

        // 2. Archive with hardlink
        let hardSrc = workDir.appendingPathComponent("hard-src", isDirectory: true)
        try fm.createDirectory(at: hardSrc, withIntermediateDirectories: true)
        let origFile = hardSrc.appendingPathComponent("real-bin")
        try Data("#!/bin/sh\necho ok\n".utf8).write(to: origFile)
        try fm.linkItem(at: origFile, to: hardSrc.appendingPathComponent("sing-box"))
        let hardTar = workDir.appendingPathComponent("hardlink.tar.gz")
        let hardBuild = try ProcessRunner.run(executable: "/usr/bin/tar", arguments: ["-czf", hardTar.path, "-C", hardSrc.path, "real-bin", "sing-box"])
        #expect(hardBuild.exitCode == 0)

        let stage2 = workDir.appendingPathComponent("stage2", isDirectory: true)
        try fm.createDirectory(at: stage2, withIntermediateDirectories: true)
        #expect(throws: CoreReleaseFetchError.self) {
            _ = try GitHubCoreReleaseFetcher.verifyAndExtractTarGz(archiveURL: hardTar, into: stage2)
        }

        // 3. Clean regular-file archive succeeds
        let cleanSrc = workDir.appendingPathComponent("clean-src", isDirectory: true)
        try fm.createDirectory(at: cleanSrc, withIntermediateDirectories: true)
        let cleanBin = cleanSrc.appendingPathComponent("sing-box")
        try Data("#!/bin/sh\necho sing-box version 1.14.9\n".utf8).write(to: cleanBin)
        let cleanTar = workDir.appendingPathComponent("clean.tar.gz")
        let cleanBuild = try ProcessRunner.run(executable: "/usr/bin/tar", arguments: ["-czf", cleanTar.path, "-C", cleanSrc.path, "sing-box"])
        #expect(cleanBuild.exitCode == 0)

        let stage3 = workDir.appendingPathComponent("stage3", isDirectory: true)
        try fm.createDirectory(at: stage3, withIntermediateDirectories: true)
        let extracted = try GitHubCoreReleaseFetcher.verifyAndExtractTarGz(archiveURL: cleanTar, into: stage3)
        #expect(fm.isExecutableFile(atPath: extracted.path))
    }

    @Test("resolveCacheDBURL rejects absolute paths, traversals, directories, and symlinks outside coreDir (P0-2)")
    func cacheDBBoundaryValidation() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory
            .appendingPathComponent("sb-cache-sec-\(UUID().uuidString)", isDirectory: true)
        let coreDir = root.appendingPathComponent("core", isDirectory: true)
        let outsideDir = root.appendingPathComponent("outside", isDirectory: true)
        try fm.createDirectory(at: coreDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: outsideDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        let outsideTarget = outsideDir.appendingPathComponent("victim.db")
        try Data("do-not-delete".utf8).write(to: outsideTarget)

        func writeConfig(cachePath: String) throws -> URL {
            let cfg = coreDir.appendingPathComponent("config.json")
            let json = """
            {"experimental":{"cache_file":{"enabled":true,"path":"\(cachePath)"}}}
            """
            try Data(json.utf8).write(to: cfg)
            return cfg
        }

        // 1. Absolute path outside coreDir
        let absCfg = try writeConfig(cachePath: outsideTarget.path)
        #expect(throws: CacheDBPathError.self) {
            _ = try HelperDaemonEngine.resolveAndValidateCacheDBURL(configPath: absCfg, coreDir: coreDir)
        }

        // 2. Relative traversal
        let travCfg = try writeConfig(cachePath: "../outside/victim.db")
        #expect(throws: CacheDBPathError.self) {
            _ = try HelperDaemonEngine.resolveAndValidateCacheDBURL(configPath: travCfg, coreDir: coreDir)
        }

        // 3. Symlink file inside coreDir pointing outside
        let symCache = coreDir.appendingPathComponent("sym-cache.db")
        try fm.createSymbolicLink(atPath: symCache.path, withDestinationPath: outsideTarget.path)
        let symCfg = try writeConfig(cachePath: "sym-cache.db")
        #expect(throws: CacheDBPathError.self) {
            _ = try HelperDaemonEngine.resolveAndValidateCacheDBURL(configPath: symCfg, coreDir: coreDir)
        }

        // 4. Symlink parent directory escaping coreDir
        let symDir = coreDir.appendingPathComponent("escape-dir")
        try fm.createSymbolicLink(atPath: symDir.path, withDestinationPath: outsideDir.path)
        let symDirCfg = try writeConfig(cachePath: "escape-dir/victim.db")
        #expect(throws: CacheDBPathError.self) {
            _ = try HelperDaemonEngine.resolveAndValidateCacheDBURL(configPath: symDirCfg, coreDir: coreDir)
        }

        // 5. Valid regular cache.db inside coreDir passes
        let validCache = coreDir.appendingPathComponent("cache.db")
        try Data("ok".utf8).write(to: validCache)
        let okCfg = try writeConfig(cachePath: "cache.db")
        let resolved = try HelperDaemonEngine.resolveAndValidateCacheDBURL(configPath: okCfg, coreDir: coreDir)
        #expect(resolved.lastPathComponent == "cache.db")
    }

    @Test("latestBackup sorts by embedded filename timestamp independent of filesystem mtime (P1-4)")
    func latestBackupSortsByFilenameTimestamp() async throws {
        let (rootDir, config) = try makeTempCoreSandbox(initialVersion: "1.14.10")
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let fm = FileManager.default
        let olderBackup = config.backupsDir.appendingPathComponent("sing-box-1.14.8-20261225-100000-000")
        let newerBackup = config.backupsDir.appendingPathComponent("sing-box-1.14.9-20261225-120000-000")

        try Data(makeFakeSingBoxScript(version: "1.14.8").utf8).write(to: olderBackup)
        try Data(makeFakeSingBoxScript(version: "1.14.9").utf8).write(to: newerBackup)
        // Deliberately invert filesystem mtimes: older filename gets newer mtime!
        try fm.setAttributes([.posixPermissions: 0o755, .modificationDate: Date()], ofItemAtPath: olderBackup.path)
        try fm.setAttributes([.posixPermissions: 0o755, .modificationDate: Date().addingTimeInterval(-86_400)], ofItemAtPath: newerBackup.path)

        let engine = HelperDaemonEngine(
            config: config,
            releaseFetcher: MockReleaseFetcher(versionTag: "v1.14.10", scriptBody: ""),
            processDetector: MockProcessDetector(externalPIDs: []),
            tunDNSManager: StubTunDNSManager()
        )
        let status = await engine.currentStatus()
        #expect(status.backupVersion == "1.14.9")
    }

    @Test("Backs up cache.db after stop, clears it, restarts, and rolls back even if partial cache.db recreated (P1-3)")
    func refreshRuleSetBackupAndPartialRecreationRollback() async throws {
        // 1. Happy path with config.d directory mode
        let (rootDir, config) = try makeTempCoreSandbox(initialVersion: "1.14.8", useConfigDirectory: true)
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let engine = HelperDaemonEngine(
            config: config,
            releaseFetcher: MockReleaseFetcher(versionTag: "v1.14.9", scriptBody: ""),
            processDetector: MockProcessDetector(externalPIDs: []),
            tunDNSManager: StubTunDNSManager()
        )

        _ = await engine.handle(HelperRequest(command: .start))
        let refreshResp = await engine.handle(HelperRequest(command: .refreshRuleset))
        #expect(refreshResp.ok == true)
        #expect(refreshResp.status?.running == true)
        let steps = refreshResp.steps ?? []
        let stopIdx = try #require(steps.firstIndex(of: "core_stopped_for_consistent_backup"))
        let backupIdx = try #require(steps.firstIndex(where: { $0.hasPrefix("cache_db_backed_up:") }))
        let clearIdx = try #require(steps.firstIndex(of: "cache_db_cleared"))
        // Verify strict ordering: stop -> backup -> clear
        #expect(stopIdx < backupIdx)
        #expect(backupIdx < clearIdx)
        #expect(!FileManager.default.fileExists(atPath: rootDir.appendingPathComponent("cache.db").path))
        await engine.shutdown()

        // 2. Failure path: child writes a partial cache.db + cache.db-wal before crashing; rollback must still succeed!
        let (failRoot, failConfig) = try makeTempCoreSandbox(initialVersion: "1.14.8")
        defer { try? FileManager.default.removeItem(at: failRoot) }

        let strictScript = makeFakeSingBoxScript(
            version: "1.14.8",
            failRunWhenCacheMissing: true,
            writePartialCacheBeforeCrash: true
        )
        try Data(strictScript.utf8).write(to: failConfig.binaryPath)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: failConfig.binaryPath.path)

        let failEngine = HelperDaemonEngine(
            config: failConfig,
            releaseFetcher: MockReleaseFetcher(versionTag: "v1.14.9", scriptBody: ""),
            processDetector: MockProcessDetector(externalPIDs: []),
            tunDNSManager: StubTunDNSManager()
        )

        _ = await failEngine.handle(HelperRequest(command: .start))
        let failResp = await failEngine.handle(HelperRequest(command: .refreshRuleset))
        #expect(failResp.ok == false)
        #expect(failResp.code == HelperErrorCode.startupFailedRolledBack.rawValue)
        #expect(failResp.status?.running == true)

        let restoredContent = try String(contentsOf: failRoot.appendingPathComponent("cache.db"), encoding: .utf8)
        #expect(restoredContent == "initial-cache-data")
        // Verify partial -wal companion file was cleaned up before restoring backup.
        #expect(!FileManager.default.fileExists(atPath: failRoot.appendingPathComponent("cache.db-wal").path))

        await failEngine.shutdown()
    }
}

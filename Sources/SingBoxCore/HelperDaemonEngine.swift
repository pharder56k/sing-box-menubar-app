import Darwin
import Foundation

public struct HelperDaemonConfig: Sendable {
    public let coreDir: URL
    public let binaryPath: URL
    public let backupsDir: URL
    public let configPath: URL
    public let socketPath: String
    public let allowedUID: uid_t
    public let healthGraceSeconds: TimeInterval
    public let stopTimeoutSeconds: TimeInterval

    public init(
        coreDir: URL = URL(fileURLWithPath: HelperConstants.defaultCoreDir, isDirectory: true),
        binaryPath: URL? = nil,
        backupsDir: URL? = nil,
        configPath: URL? = nil,
        socketPath: String = HelperConstants.defaultSocketPath,
        allowedUID: uid_t = getuid(),
        healthGraceSeconds: TimeInterval = 2.0,
        stopTimeoutSeconds: TimeInterval = 5.0
    ) {
        self.coreDir = coreDir
        self.binaryPath = binaryPath ?? coreDir.appendingPathComponent("bin/sing-box")
        self.backupsDir = backupsDir ?? coreDir.appendingPathComponent("backups", isDirectory: true)
        self.configPath = configPath ?? coreDir.appendingPathComponent("config.json")
        self.socketPath = socketPath
        self.allowedUID = allowedUID
        self.healthGraceSeconds = max(0.05, healthGraceSeconds)
        self.stopTimeoutSeconds = max(0.5, stopTimeoutSeconds)
    }
}

public protocol ExternalProcessDetecting: Sendable {
    func findExternalSingBoxPIDs(excludingManagedPID: Int32?) -> [Int32]
}

public struct SystemSingBoxProcessDetector: ExternalProcessDetecting {
    public init() {}

    public func findExternalSingBoxPIDs(excludingManagedPID: Int32?) -> [Int32] {
        guard let result = try? ProcessRunner.run(executable: "/bin/ps", arguments: ["-Ao", "pid=,comm="]),
              result.exitCode == 0 else {
            return []
        }

        let selfPID = getpid()
        var conflicts: [Int32] = []
        for rawLine in result.stdout.split(whereSeparator: \.isNewline) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { continue }
            let parts = trimmed.split(maxSplits: 1, whereSeparator: { $0 == " " || $0 == "\t" })
            guard parts.count == 2, let pid = Int32(parts[0]) else { continue }
            if pid == selfPID || pid == excludingManagedPID { continue }

            let comm = String(parts[1]).trimmingCharacters(in: .whitespacesAndNewlines)
            let baseName = URL(fileURLWithPath: comm).lastPathComponent
            if baseName == "sing-box" {
                conflicts.append(pid)
            }
        }
        return conflicts.sorted()
    }
}

/// Serialized lifecycle, update, rollback, and rule-set refresh coordinator for `SingBoxHelper`.
public actor HelperDaemonEngine {
    public let config: HelperDaemonConfig
    private let releaseFetcher: any CoreReleaseFetching
    private let processDetector: any ExternalProcessDetecting

    private var managedProcess: Process?
    private var intentionallyStopped: Bool = false
    private var isMutatingOperationInProgress: Bool = false

    public init(
        config: HelperDaemonConfig,
        releaseFetcher: any CoreReleaseFetching = GitHubCoreReleaseFetcher(),
        processDetector: any ExternalProcessDetecting = SystemSingBoxProcessDetector()
    ) {
        self.config = config
        self.releaseFetcher = releaseFetcher
        self.processDetector = processDetector
    }

    // MARK: - RPC Dispatcher

    public func handle(_ request: HelperRequest) async -> HelperResponse {
        switch request.validate() {
        case .failure(let error):
            return .failure(code: error.code, message: error.localizedDescription)
        case .success(let command):
            if command == .status {
                return .success(status: currentStatus())
            }
            guard !isMutatingOperationInProgress else {
                return .failure(
                    code: .internalError,
                    message: "另一项守护操作正在进行中，请稍候重试",
                    status: currentStatus()
                )
            }
            isMutatingOperationInProgress = true
            defer { isMutatingOperationInProgress = false }

            switch command {
            case .status:
                return .success(status: currentStatus())
            case .start:
                return await startCore()
            case .stop:
                return await stopCore()
            case .restart:
                return await restartCore()
            case .updateCore:
                return await updateCore(targetVersion: request.targetVersion)
            case .rollbackCore:
                return await rollbackCore()
            case .refreshRuleset:
                return await refreshRuleSet()
            }
        }
    }

    // MARK: - Status & Inspection

    public func currentStatus() -> HelperStatusPayload {
        let activePID = runningManagedPID()
        let externalPIDs = processDetector.findExternalSingBoxPIDs(excludingManagedPID: activePID)
        let resolvedConfig = resolveConfigArgument()
        let coreVer = readBinaryVersion(at: config.binaryPath)
        let backupVer = latestBackup()?.version
        let cacheMod = cacheDBModificationDate()

        return HelperStatusPayload(
            running: activePID != nil,
            pid: activePID,
            coreVersion: coreVer,
            backupVersion: backupVer,
            externalConflictPIDs: externalPIDs,
            configPath: resolvedConfig.path,
            cacheDBModifiedAt: cacheMod,
            helperVersion: HelperConstants.helperVersion
        )
    }

    // MARK: - Start / Stop / Restart

    public func startCore() async -> HelperResponse {
        if let existingPID = runningManagedPID() {
            return .success(message: "sing-box 核心已在运行（PID \(existingPID)）", status: currentStatus())
        }

        let externalPIDs = processDetector.findExternalSingBoxPIDs(excludingManagedPID: nil)
        if !externalPIDs.isEmpty {
            let pidList = externalPIDs.map(String.init).joined(separator: ", ")
            return .failure(
                code: .externalConflict,
                message: "检测到外部 sing-box 进程正在运行（PID: \(pidList)），请先退出 GUI.for.SingBox 或停止旧核心后再启动。",
                status: currentStatus()
            )
        }

        guard FileManager.default.isExecutableFile(atPath: config.binaryPath.path) else {
            return .failure(
                code: .binaryNotFound,
                message: "未找到可执行 sing-box 核心：\(config.binaryPath.path)",
                status: currentStatus()
            )
        }

        if let checkFailure = runConfigCheck(binaryURL: config.binaryPath) {
            return .failure(
                code: .configCheckFailed,
                message: "配置校验失败（sing-box check）：\(checkFailure)",
                status: currentStatus()
            )
        }

        do {
            try await launchManagedChild(graceSeconds: min(0.35, config.healthGraceSeconds))
            intentionallyStopped = false
            return .success(message: "sing-box 核心已启动", status: currentStatus())
        } catch {
            return .failure(
                code: .startupFailed,
                message: "启动 sing-box 核心失败：\(error.localizedDescription)",
                status: currentStatus()
            )
        }
    }

    public func stopCore() async -> HelperResponse {
        intentionallyStopped = true
        await terminateManagedChild()
        return .success(message: "sing-box 核心已停止", status: currentStatus())
    }

    public func restartCore() async -> HelperResponse {
        guard FileManager.default.isExecutableFile(atPath: config.binaryPath.path) else {
            return .failure(
                code: .binaryNotFound,
                message: "未找到可执行 sing-box 核心：\(config.binaryPath.path)",
                status: currentStatus()
            )
        }

        // Red Line 2: validate config BEFORE stopping currently running core!
        if let checkFailure = runConfigCheck(binaryURL: config.binaryPath) {
            return .failure(
                code: .configCheckFailed,
                message: "重启前配置校验失败，已保持当前进程运行：\(checkFailure)",
                status: currentStatus()
            )
        }

        await terminateManagedChild()

        let externalPIDs = processDetector.findExternalSingBoxPIDs(excludingManagedPID: nil)
        if !externalPIDs.isEmpty {
            let pidList = externalPIDs.map(String.init).joined(separator: ", ")
            return .failure(
                code: .externalConflict,
                message: "检测到外部 sing-box 进程正在运行（PID: \(pidList)），已阻止启动以避免双 TUN 冲突。",
                status: currentStatus()
            )
        }

        do {
            try await launchManagedChild(graceSeconds: min(0.35, config.healthGraceSeconds))
            intentionallyStopped = false
            return .success(message: "sing-box 核心已重启", status: currentStatus())
        } catch {
            return .failure(
                code: .startupFailed,
                message: "重启后启动失败：\(error.localizedDescription)",
                status: currentStatus()
            )
        }
    }

    // MARK: - 4-Step Safe Core Update

    public func updateCore(targetVersion: String?) async -> HelperResponse {
        var steps: [String] = []
        let fm = FileManager.default

        let stagingDir = fm.temporaryDirectory
            .appendingPathComponent("sing-box-update-\(UUID().uuidString)", isDirectory: true)
        do {
            try fm.createDirectory(at: stagingDir, withIntermediateDirectories: true)
        } catch {
            return .failure(
                code: .internalError,
                message: "无法创建临时更新目录：\(error.localizedDescription)",
                status: currentStatus(),
                steps: steps
            )
        }
        defer { try? fm.removeItem(at: stagingDir) }

        // Step 1: Download release & verify SHA256 strictly.
        let staged: StagedCoreRelease
        do {
            staged = try await releaseFetcher.fetchAndStageRelease(
                targetVersion: targetVersion,
                stagingDirectory: stagingDir
            )
            steps.append("step1_sha256_verified:\(staged.versionTag)")
        } catch let fetchError as CoreReleaseFetchError {
            return .failure(
                code: fetchError.errorCode,
                message: fetchError.localizedDescription,
                status: currentStatus(),
                steps: steps
            )
        } catch {
            return .failure(
                code: .downloadFailed,
                message: "下载核心失败：\(error.localizedDescription)",
                status: currentStatus(),
                steps: steps
            )
        }

        // Step 2: Verify staged binary is executable and parse its version.
        guard fm.isExecutableFile(atPath: staged.stagedBinaryURL.path),
              let stagedVersion = readBinaryVersion(at: staged.stagedBinaryURL) else {
            return .failure(
                code: .downloadFailed,
                message: "下载的新核心无法执行或无法解析版本号，已中止更新",
                status: currentStatus(),
                steps: steps
            )
        }
        steps.append("step2_staged_verified:\(stagedVersion)")

        // Step 3: Create timestamped backup of current binary.
        var backupURL: URL?
        if fm.fileExists(atPath: config.binaryPath.path) {
            do {
                let currentVer = readBinaryVersion(at: config.binaryPath) ?? "unknown"
                let created = try createBinaryBackup(version: currentVer)
                backupURL = created
                steps.append("step3_backup_created:\(created.lastPathComponent)")
            } catch {
                return .failure(
                    code: .internalError,
                    message: "备份旧核心失败，已中止更新：\(error.localizedDescription)",
                    status: currentStatus(),
                    steps: steps
                )
            }
        } else {
            steps.append("step3_backup_skipped:no_existing_binary")
        }

        // Step 4a: Run `<staged-new-sing-box> check` BEFORE stopping current process or swapping binary!
        if let checkFailure = runConfigCheck(binaryURL: staged.stagedBinaryURL) {
            return .failure(
                code: .configCheckFailed,
                message: "新核心配置校验失败，已中止更新且未影响当前运行进程：\(checkFailure)",
                status: currentStatus(),
                steps: steps
            )
        }
        steps.append("step4a_config_check_passed")

        // Step 4b: Stop old child, atomically swap binary, start new child, verify health grace window.
        let wasRunning = runningManagedPID() != nil
        if wasRunning {
            await terminateManagedChild()
        }

        let externalPIDs = processDetector.findExternalSingBoxPIDs(excludingManagedPID: nil)
        if !externalPIDs.isEmpty {
            let pidList = externalPIDs.map(String.init).joined(separator: ", ")
            return .failure(
                code: .externalConflict,
                message: "检测到外部 sing-box 进程正在运行（PID: \(pidList)），已中止切换。",
                status: currentStatus(),
                steps: steps
            )
        }

        do {
            try atomicInstallBinary(from: staged.stagedBinaryURL, to: config.binaryPath)
            steps.append("step4b_atomic_swap_done")
        } catch {
            if wasRunning {
                try? await launchManagedChild(graceSeconds: min(0.35, config.healthGraceSeconds))
            }
            return .failure(
                code: .internalError,
                message: "原子替换核心二进制失败：\(error.localizedDescription)",
                status: currentStatus(),
                steps: steps
            )
        }

        do {
            try await launchManagedChild(graceSeconds: config.healthGraceSeconds)
            intentionallyStopped = false
            steps.append("step4c_health_verified:\(stagedVersion)")
            return .success(
                message: "核心已安全更新至 v\(stagedVersion) 并通过健康校验",
                status: currentStatus(),
                steps: steps
            )
        } catch let startError {
            steps.append("step4c_startup_failed_triggering_rollback")
            await terminateManagedChild()

            if let backupURL {
                do {
                    try atomicInstallBinary(from: backupURL, to: config.binaryPath)
                    steps.append("rollback_binary_restored:\(backupURL.lastPathComponent)")
                    if wasRunning {
                        try await launchManagedChild(graceSeconds: min(0.5, config.healthGraceSeconds))
                        intentionallyStopped = false
                        steps.append("rollback_old_core_restarted")
                    }
                    return .failure(
                        code: .startupFailedRolledBack,
                        message: "新核心 v\(stagedVersion) 启动健康检查失败（\(startError.localizedDescription)），已自动回滚至备份版本。",
                        status: currentStatus(),
                        steps: steps
                    )
                } catch let rollbackError {
                    return .failure(
                        code: .internalError,
                        message: "新核心启动失败且自动回滚异常：\(rollbackError.localizedDescription)",
                        status: currentStatus(),
                        steps: steps
                    )
                }
            }

            return .failure(
                code: .startupFailed,
                message: "新核心启动失败且无旧版备份可回滚：\(startError.localizedDescription)",
                status: currentStatus(),
                steps: steps
            )
        }
    }

    // MARK: - Rollback Core

    public func rollbackCore() async -> HelperResponse {
        var steps: [String] = []
        guard let backup = latestBackup() else {
            return .failure(
                code: .noBackupAvailable,
                message: "backups 目录中没有可用的历史核心备份",
                status: currentStatus(),
                steps: steps
            )
        }

        // Validate backup binary against current config BEFORE stopping current core.
        if let checkFailure = runConfigCheck(binaryURL: backup.url) {
            return .failure(
                code: .configCheckFailed,
                message: "备份版本（\(backup.version)）配置校验失败，已取消回滚：\(checkFailure)",
                status: currentStatus(),
                steps: steps
            )
        }
        steps.append("rollback_check_passed:\(backup.version)")

        await terminateManagedChild()

        let externalPIDs = processDetector.findExternalSingBoxPIDs(excludingManagedPID: nil)
        if !externalPIDs.isEmpty {
            let pidList = externalPIDs.map(String.init).joined(separator: ", ")
            return .failure(
                code: .externalConflict,
                message: "检测到外部 sing-box 进程正在运行（PID: \(pidList)），已阻止回滚启动。",
                status: currentStatus(),
                steps: steps
            )
        }

        do {
            try atomicInstallBinary(from: backup.url, to: config.binaryPath)
            steps.append("rollback_swapped:\(backup.url.lastPathComponent)")
            try await launchManagedChild(graceSeconds: config.healthGraceSeconds)
            intentionallyStopped = false
            steps.append("rollback_restarted:\(backup.version)")
            return .success(
                message: "已回滚至备份核心 v\(backup.version) 并重启运行",
                status: currentStatus(),
                steps: steps
            )
        } catch {
            return .failure(
                code: .startupFailed,
                message: "回滚核心后启动失败：\(error.localizedDescription)",
                status: currentStatus(),
                steps: steps
            )
        }
    }

    // MARK: - Refresh Rule-Set (cache.db backup + clean + restart + rollback)

    public func refreshRuleSet() async -> HelperResponse {
        var steps: [String] = []
        let fm = FileManager.default

        guard FileManager.default.isExecutableFile(atPath: config.binaryPath.path) else {
            return .failure(
                code: .binaryNotFound,
                message: "未找到可执行 sing-box 核心：\(config.binaryPath.path)",
                status: currentStatus(),
                steps: steps
            )
        }

        if let checkFailure = runConfigCheck(binaryURL: config.binaryPath) {
            return .failure(
                code: .configCheckFailed,
                message: "刷新规则集前配置校验失败，已保持当前进程运行：\(checkFailure)",
                status: currentStatus(),
                steps: steps
            )
        }

        let cacheURL = resolveCacheDBURL()
        var backupCacheURL: URL?

        if fm.fileExists(atPath: cacheURL.path) {
            do {
                try fm.createDirectory(at: config.backupsDir, withIntermediateDirectories: true)
                let backupName = "cache.db-\(timestampString())"
                let destination = config.backupsDir.appendingPathComponent(backupName)
                try fm.copyItem(at: cacheURL, to: destination)
                backupCacheURL = destination
                steps.append("cache_db_backed_up:\(backupName)")
            } catch {
                return .failure(
                    code: .internalError,
                    message: "备份 cache.db 失败，已中止刷新：\(error.localizedDescription)",
                    status: currentStatus(),
                    steps: steps
                )
            }
        } else {
            steps.append("cache_db_not_present_before_refresh")
        }

        await terminateManagedChild()

        let externalPIDs = processDetector.findExternalSingBoxPIDs(excludingManagedPID: nil)
        if !externalPIDs.isEmpty {
            let pidList = externalPIDs.map(String.init).joined(separator: ", ")
            return .failure(
                code: .externalConflict,
                message: "检测到外部 sing-box 进程正在运行（PID: \(pidList)），已中止规则集刷新。",
                status: currentStatus(),
                steps: steps
            )
        }

        // Remove cache.db and any SQLite/bbolt companion files.
        for suffix in ["", "-wal", "-shm", "-journal"] {
            let candidate = URL(fileURLWithPath: cacheURL.path + suffix)
            if fm.fileExists(atPath: candidate.path) {
                try? fm.removeItem(at: candidate)
            }
        }
        steps.append("cache_db_cleared")

        do {
            try await launchManagedChild(graceSeconds: config.healthGraceSeconds)
            intentionallyStopped = false
            steps.append("core_restarted_ruleset_refresh_triggered")
            return .success(
                message: "已备份并清理 cache.db，核心已重启以拉取最新远程规则集",
                status: currentStatus(),
                steps: steps
            )
        } catch let startError {
            steps.append("restart_failed_restoring_cache_db")
            await terminateManagedChild()
            if let backupCacheURL {
                try? fm.copyItem(at: backupCacheURL, to: cacheURL)
                steps.append("cache_db_restored:\(backupCacheURL.lastPathComponent)")
                try? await launchManagedChild(graceSeconds: min(0.5, config.healthGraceSeconds))
                return .failure(
                    code: .startupFailedRolledBack,
                    message: "清理缓存后重启失败（\(startError.localizedDescription)），已恢复备份的 cache.db 并尝试重启。",
                    status: currentStatus(),
                    steps: steps
                )
            }
            return .failure(
                code: .startupFailed,
                message: "清理缓存后重启失败：\(startError.localizedDescription)",
                status: currentStatus(),
                steps: steps
            )
        }
    }

    // MARK: - Shutdown Hook

    public func shutdown() async {
        intentionallyStopped = true
        await terminateManagedChild()
    }

    // MARK: - Process & Filesystem Internals

    private func runningManagedPID() -> Int32? {
        guard let proc = managedProcess else { return nil }
        if proc.isRunning {
            return proc.processIdentifier
        }
        managedProcess = nil
        return nil
    }

    private func resolveConfigArgument() -> (flag: String, path: String) {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        if fm.fileExists(atPath: config.configPath.path, isDirectory: &isDir) {
            return isDir.boolValue ? ("-C", config.configPath.path) : ("-c", config.configPath.path)
        }
        let configD = config.coreDir.appendingPathComponent("config.d", isDirectory: true)
        var configDIsDir: ObjCBool = false
        if fm.fileExists(atPath: configD.path, isDirectory: &configDIsDir), configDIsDir.boolValue {
            return ("-C", configD.path)
        }
        return ("-c", config.configPath.path)
    }

    private func resolveCacheDBURL() -> URL {
        let defaultCache = config.coreDir.appendingPathComponent("cache.db")
        let resolvedConfig = resolveConfigArgument()
        let configJSONURL: URL
        if resolvedConfig.flag == "-C" {
            configJSONURL = URL(fileURLWithPath: resolvedConfig.path).appendingPathComponent("config.json")
        } else {
            configJSONURL = URL(fileURLWithPath: resolvedConfig.path)
        }

        guard let data = try? Data(contentsOf: configJSONURL),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let experimental = root["experimental"] as? [String: Any],
              let cacheDict = experimental["cache_file"] as? [String: Any],
              let configuredPath = cacheDict["path"] as? String else {
            return defaultCache
        }

        let trimmed = configuredPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains("..") else {
            return defaultCache
        }
        if trimmed.hasPrefix("/") {
            return URL(fileURLWithPath: trimmed).standardizedFileURL
        }
        return config.coreDir.appendingPathComponent(trimmed).standardizedFileURL
    }

    private func cacheDBModificationDate() -> Date? {
        let url = resolveCacheDBURL()
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path) else {
            return nil
        }
        return attrs[.modificationDate] as? Date
    }

    private func runConfigCheck(binaryURL: URL) -> String? {
        let resolved = resolveConfigArgument()
        do {
            let output = try ProcessRunner.run(
                executable: binaryURL.path,
                arguments: ["check", "-D", config.coreDir.path, resolved.flag, resolved.path],
                workingDirectory: config.coreDir
            )
            if output.exitCode == 0 {
                return nil
            }
            let detail = output.combinedOutput
            return detail.isEmpty ? "exit code \(output.exitCode)" : detail
        } catch {
            return error.localizedDescription
        }
    }

    private func readBinaryVersion(at binaryURL: URL) -> String? {
        guard FileManager.default.isExecutableFile(atPath: binaryURL.path) else { return nil }
        guard let output = try? ProcessRunner.run(
            executable: binaryURL.path,
            arguments: ["version"],
            workingDirectory: config.coreDir
        ), output.exitCode == 0 else {
            return nil
        }
        return Self.parseSingBoxVersion(from: output.combinedOutput)
    }

    public static func parseSingBoxVersion(from rawOutput: String) -> String? {
        for rawLine in rawOutput.split(whereSeparator: \.isNewline) {
            let line = String(rawLine).trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty { continue }
            for token in line.split(whereSeparator: { $0 == " " || $0 == "\t" }) {
                let candidate = String(token)
                if let parsed = SemanticVersion(parsing: candidate) {
                    return parsed.description
                }
            }
        }
        return nil
    }

    private func launchManagedChild(graceSeconds: TimeInterval) async throws {
        try FileManager.default.createDirectory(at: config.coreDir, withIntermediateDirectories: true)
        let resolved = resolveConfigArgument()

        let process = Process()
        process.executableURL = config.binaryPath
        process.arguments = ["run", "-D", config.coreDir.path, resolved.flag, resolved.path]
        process.currentDirectoryURL = config.coreDir

        let nullOut = FileHandle.nullDevice
        process.standardInput = nullOut
        process.standardOutput = nullOut
        process.standardError = nullOut

        try process.run()
        managedProcess = process

        // Verify the child stays alive across the health grace window.
        let deadline = Date().addingTimeInterval(graceSeconds)
        while Date() < deadline {
            if !process.isRunning {
                let code = process.terminationStatus
                managedProcess = nil
                throw NSError(
                    domain: "SingBoxHelper",
                    code: Int(code),
                    userInfo: [NSLocalizedDescriptionKey: "sing-box 进程在启动健康窗口内提前退出（exit code \(code)）"]
                )
            }
            try? await Task.sleep(for: .milliseconds(50))
        }

        if !process.isRunning {
            let code = process.terminationStatus
            managedProcess = nil
            throw NSError(
                domain: "SingBoxHelper",
                code: Int(code),
                userInfo: [NSLocalizedDescriptionKey: "sing-box 进程退出（exit code \(code)）"]
            )
        }
    }

    private func terminateManagedChild() async {
        guard let process = managedProcess else { return }
        if !process.isRunning {
            managedProcess = nil
            return
        }

        let pid = process.processIdentifier
        process.terminate() // SIGTERM

        let deadline = Date().addingTimeInterval(config.stopTimeoutSeconds)
        while process.isRunning && Date() < deadline {
            try? await Task.sleep(for: .milliseconds(50))
        }

        if process.isRunning {
            _ = Darwin.kill(pid, SIGKILL)
            let killDeadline = Date().addingTimeInterval(2.0)
            while process.isRunning && Date() < killDeadline {
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
        managedProcess = nil
    }

    private func createBinaryBackup(version: String) throws -> URL {
        let fm = FileManager.default
        try fm.createDirectory(at: config.backupsDir, withIntermediateDirectories: true)
        let safeVersion = version.replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "..", with: "_")
        let name = "sing-box-\(safeVersion)-\(timestampString())"
        let dest = config.backupsDir.appendingPathComponent(name)
        if fm.fileExists(atPath: dest.path) {
            try fm.removeItem(at: dest)
        }
        try fm.copyItem(at: config.binaryPath, to: dest)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dest.path)
        return dest
    }

    private func atomicInstallBinary(from sourceURL: URL, to destinationURL: URL) throws {
        let fm = FileManager.default
        let binDir = destinationURL.deletingLastPathComponent()
        try fm.createDirectory(at: binDir, withIntermediateDirectories: true)

        let tempDest = binDir.appendingPathComponent(".sing-box.swap.\(UUID().uuidString)")
        if fm.fileExists(atPath: tempDest.path) {
            try fm.removeItem(at: tempDest)
        }
        try fm.copyItem(at: sourceURL, to: tempDest)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tempDest.path)

        let renameResult = Darwin.rename(tempDest.path, destinationURL.path)
        if renameResult != 0 {
            let errMsg = String(cString: strerror(errno))
            try? fm.removeItem(at: tempDest)
            throw NSError(
                domain: "SingBoxHelper",
                code: Int(errno),
                userInfo: [NSLocalizedDescriptionKey: "原子替换 rename 失败：\(errMsg)"]
            )
        }
    }

    private struct BackupBinaryEntry {
        let url: URL
        let version: String
        let modifiedAt: Date
    }

    private func latestBackup() -> BackupBinaryEntry? {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(
            at: config.backupsDir,
            includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            return nil
        }

        var entries: [BackupBinaryEntry] = []
        for url in items {
            let name = url.lastPathComponent
            guard name.hasPrefix("sing-box-") else { continue }
            let vals = try? url.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey])
            guard vals?.isRegularFile == true else { continue }
            let version = Self.extractVersionFromBackupFilename(name) ?? "unknown"
            entries.append(BackupBinaryEntry(
                url: url,
                version: version,
                modifiedAt: vals?.contentModificationDate ?? .distantPast
            ))
        }

        return entries.sorted { lhs, rhs in
            if lhs.modifiedAt != rhs.modifiedAt {
                return lhs.modifiedAt > rhs.modifiedAt
            }
            return lhs.url.lastPathComponent > rhs.url.lastPathComponent
        }.first
    }

    public static func extractVersionFromBackupFilename(_ filename: String) -> String? {
        guard filename.hasPrefix("sing-box-") else { return nil }
        let remainder = String(filename.dropFirst("sing-box-".count))
        // Expected pattern: <version>-yyyyMMdd-HHmmss (or <version>-yyyyMMdd-HHmmss-SSS)
        let parts = remainder.split(separator: "-")
        guard parts.count >= 3 else {
            return remainder.isEmpty ? nil : remainder
        }
        // Drop trailing date + time segments (8-digit date, 6-digit time, optional suffix)
        if let dateIdx = parts.lastIndex(where: { $0.count == 8 && $0.allSatisfy(\.isNumber) }), dateIdx > 0 {
            return parts[0..<dateIdx].joined(separator: "-")
        }
        return String(parts[0])
    }

    private func timestampString() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone.current
        formatter.dateFormat = "yyyyMMdd-HHmmss-SSS"
        return formatter.string(from: Date())
    }
}

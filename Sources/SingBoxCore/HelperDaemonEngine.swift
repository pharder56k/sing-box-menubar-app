import Darwin
import Foundation

public struct HelperDaemonConfig: Sendable {
    public let coreDir: URL
    public let binaryPath: URL
    public let backupsDir: URL
    public let configPath: URL
    public let logFilePath: URL
    public let socketPath: String
    public let allowedUID: uid_t
    public let healthGraceSeconds: TimeInterval
    public let stopTimeoutSeconds: TimeInterval
    public let syncStagingDir: URL?

    public init(
        coreDir: URL = URL(fileURLWithPath: HelperConstants.defaultCoreDir, isDirectory: true),
        binaryPath: URL? = nil,
        backupsDir: URL? = nil,
        configPath: URL? = nil,
        logFilePath: URL? = nil,
        socketPath: String = HelperConstants.defaultSocketPath,
        allowedUID: uid_t = getuid(),
        healthGraceSeconds: TimeInterval = 2.0,
        stopTimeoutSeconds: TimeInterval = 5.0,
        syncStagingDir: URL? = nil
    ) {
        self.coreDir = coreDir
        self.binaryPath = binaryPath ?? coreDir.appendingPathComponent("bin/sing-box")
        self.backupsDir = backupsDir ?? coreDir.appendingPathComponent("backups", isDirectory: true)
        self.configPath = configPath ?? coreDir.appendingPathComponent("config.json")
        if let logFilePath {
            self.logFilePath = logFilePath
        } else if geteuid() == 0 && FileManager.default.fileExists(atPath: "/var/log/sing-box-menubar") {
            self.logFilePath = URL(fileURLWithPath: "/var/log/sing-box-menubar/sing-box.log")
        } else {
            self.logFilePath = coreDir.appendingPathComponent("sing-box.log")
        }
        self.socketPath = socketPath
        self.allowedUID = allowedUID
        self.healthGraceSeconds = max(0.05, healthGraceSeconds)
        self.stopTimeoutSeconds = max(0.5, stopTimeoutSeconds)
        self.syncStagingDir = syncStagingDir
    }
}

public enum ProcessDetectionError: Error, LocalizedError, Sendable {
    case psFailed(String)

    public var errorDescription: String? {
        switch self {
        case .psFailed(let detail):
            return "无法执行进程冲突检测（/bin/ps 失败：\(detail)），为防止双 TUN 冲突已拒绝操作"
        }
    }
}

public protocol ExternalProcessDetecting: Sendable {
    /// Returns PIDs of any running external `sing-box` processes, excluding `excludingManagedPID`.
    /// Must throw (fail closed) if process enumeration fails.
    func findExternalSingBoxPIDs(excludingManagedPID: Int32?) throws -> [Int32]
}

public struct SystemSingBoxProcessDetector: ExternalProcessDetecting {
    public init() {}

    public func findExternalSingBoxPIDs(excludingManagedPID: Int32?) throws -> [Int32] {
        let result: ProcessRunOutput
        do {
            result = try ProcessRunner.run(executable: "/bin/ps", arguments: ["-Ao", "pid=,comm="])
        } catch {
            throw ProcessDetectionError.psFailed(error.localizedDescription)
        }
        guard result.exitCode == 0 else {
            throw ProcessDetectionError.psFailed(
                result.truncatedCombinedOutput(maxBytes: 1024).isEmpty
                    ? "exit code \(result.exitCode)"
                    : result.truncatedCombinedOutput(maxBytes: 1024)
            )
        }
        return Self.parseSingBoxPIDs(
            fromPsOutput: result.stdout,
            selfPID: getpid(),
            excludingManagedPID: excludingManagedPID
        )
    }

    /// Parses `/bin/ps -Ao pid=,comm=` output matching `sing-box` and `sing-box-*` binaries
    /// while strictly excluding `SingBoxHelper` and `SingBoxMenuBar`.
    public static func parseSingBoxPIDs(
        fromPsOutput output: String,
        selfPID: Int32,
        excludingManagedPID: Int32?
    ) -> [Int32] {
        var conflicts: [Int32] = []
        for rawLine in output.split(whereSeparator: \.isNewline) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { continue }
            let parts = trimmed.split(maxSplits: 1, whereSeparator: { $0 == " " || $0 == "\t" })
            guard parts.count == 2, let pid = Int32(parts[0]) else { continue }
            if pid == selfPID || pid == excludingManagedPID { continue }

            let comm = String(parts[1]).trimmingCharacters(in: .whitespacesAndNewlines)
            let baseName = URL(fileURLWithPath: comm).lastPathComponent
            if baseName == "sing-box" || baseName.hasPrefix("sing-box-") {
                conflicts.append(pid)
            }
        }
        return conflicts.sorted()
    }
}

public enum CacheDBPathError: Error, LocalizedError, Equatable, Sendable {
    case unsafePath(String)
    case notRegularFile(String)

    public var errorDescription: String? {
        switch self {
        case .unsafePath(let detail):
            return "cache.db 路径未通过安全边界校验（必须位于 coreDir 内）：\(detail)"
        case .notRegularFile(let detail):
            return "cache.db 目标不是普通文件（拒绝符号链接或目录）：\(detail)"
        }
    }
}

public enum StagedAppPathError: Error, LocalizedError, Equatable, Sendable {
    case unsafePath(String)
    case notDirectory(String)
    case bundleInfoMissing(String)
    case bundleIdentifierMismatch(String)
    case bundleVersionMismatch(expected: String, actual: String)
    case versionNotNewer(current: String, target: String)

    public var errorDescription: String? {
        switch self {
        case .unsafePath(let detail):
            return "暂存应用路径未通过安全边界校验（必须位于用户主目录下 Updates/Staged/ 内）：\(detail)"
        case .notDirectory(let detail):
            return "暂存应用路径不是目录或不存在：\(detail)"
        case .bundleInfoMissing(let detail):
            return "暂存应用 Info.plist 缺失或无效（\(detail)）"
        case .bundleIdentifierMismatch(let actual):
            return "暂存应用 Bundle ID 不符（期望 \(AppUpdateService.bundleIdentifier)，实际 \(actual)），已拒绝"
        case .bundleVersionMismatch(let expected, let actual):
            return "暂存应用版本不符（期望 \(expected)，实际 \(actual)），已拒绝"
        case .versionNotNewer(let current, let target):
            return "新版本未严格高于当前已安装版本（当前 \(current)，目标 \(target)），已拒绝"
        }
    }
}

public enum StagedConfigPathError: Error, LocalizedError, Equatable, Sendable {
    case unsafePath(String)
    case symlinkRejected(String)
    case notRegularFile(String)
    case invalidSize(Int64)

    public var errorDescription: String? {
        switch self {
        case .unsafePath(let detail):
            return "暂存配置路径未通过安全边界校验（必须为 SyncStaging 目录下直接的 .json 文件）：\(detail)"
        case .symlinkRejected(let detail):
            return "暂存配置路径或父目录包含符号链接，已拒绝：\(detail)"
        case .notRegularFile(let detail):
            return "暂存配置目标不是普通文件：\(detail)"
        case .invalidSize(let bytes):
            return "暂存配置文件大小超出允许范围（1B–10MB，实际 \(bytes)B）"
        }
    }
}

/// Serialized lifecycle, update, rollback, and rule-set refresh coordinator for `SingBoxHelper`.
public actor HelperDaemonEngine {
    public let config: HelperDaemonConfig
    private let releaseFetcher: any CoreReleaseFetching
    private let processDetector: any ExternalProcessDetecting
    private let systemProxyManager: any SystemProxyManaging
    private let tunDNSManager: any TunDNSManaging

    private var managedProcess: Process?
    private var takeoverMode: TakeoverMode
    private var intentionallyStopped: Bool = false
    private var isMutatingOperationInProgress: Bool = false
    /// Bumped on every intentional termination so stale crash callbacks can
    /// never restore DNS adopted by a newer TUN run.
    private var dnsGeneration: Int = 0
    /// True between successful TUN DNS adoption and its restore.
    private var tunDNSAdopted: Bool = false

    public init(
        config: HelperDaemonConfig,
        releaseFetcher: any CoreReleaseFetching = GitHubCoreReleaseFetcher(),
        processDetector: any ExternalProcessDetecting = SystemSingBoxProcessDetector(),
        systemProxyManager: any SystemProxyManaging = NetworkSetupSystemProxyManager(),
        tunDNSManager: (any TunDNSManaging)? = nil
    ) {
        self.config = config
        self.releaseFetcher = releaseFetcher
        self.processDetector = processDetector
        self.systemProxyManager = systemProxyManager
        self.takeoverMode = TakeoverConfigDeriver.loadState(in: config.coreDir).takeoverMode
        if let tunDNSManager {
            self.tunDNSManager = tunDNSManager
        } else {
            self.tunDNSManager = TunDNSManager(coreDir: config.coreDir, logger: { message in
                fputs("[SingBoxHelper] \(message)\n", stderr)
            })
        }
        // Startup recovery: a leftover TUN DNS backup with no TUN core running
        // means a previous helper died without restoring (crash/kill/power
        // loss). Restore it now; when the persisted mode is TUN we still
        // restore first because no core is running yet — the next successful
        // TUN start will re-adopt from the then-current values.
        if self.takeoverMode == .systemProxy, self.tunDNSManager.hasBackup() {
            let restored = self.tunDNSManager.restore()
            fputs("[SingBoxHelper] TUN DNS 启动恢复：已按残留备份还原 \(restored.count) 个网卡\n", stderr)
        } else if self.tunDNSManager.hasBackup() {
            // TUN mode but no core running at engine birth: same reasoning —
            // restore leaked DNS before anything else. Best-effort, logged.
            let restored = self.tunDNSManager.restore()
            fputs("[SingBoxHelper] TUN DNS 启动恢复：已按残留备份还原 \(restored.count) 个网卡（核心未运行）\n", stderr)
        }
    }

    // MARK: - TUN DNS adoption helpers

    /// Adopt managed DNS for a TUN run. Best-effort: listing/adoption failures
    /// are logged and never block core startup (DNS stays whatever it was).
    /// - Returns: a `steps` token to append, or nil.
    private func adoptTunDNSIfNeeded() -> String? {
        do {
            let adopted = try tunDNSManager.adoptForTUN()
            if tunDNSManager.hasBackup() {
                tunDNSAdopted = true
            }
            return adopted.isEmpty ? nil : "tun_dns_adopted:\(adopted.joined(separator: ","))"
        } catch {
            fputs("[SingBoxHelper] TUN DNS 托管失败（继续启动核心）：\(error.localizedDescription)\n", stderr)
            return nil
        }
    }

    /// Restore managed DNS exactly once per adoption. Safe to call anywhere.
    /// - Returns: a `steps` token to append, or nil.
    private func restoreTunDNSIfAdopted() -> String? {
        guard tunDNSAdopted || tunDNSManager.hasBackup() else { return nil }
        let restored = tunDNSManager.restore()
        tunDNSAdopted = false
        return restored.isEmpty ? nil : "tun_dns_restored:\(restored.joined(separator: ","))"
    }

    // MARK: - RPC Dispatcher

    public func handle(_ request: HelperRequest) async -> HelperResponse {
        switch request.validate() {
        case .failure(let error):
            return .failure(code: error.code, message: error.localizedDescription)
        case .success(let command):
            if command == .status || command == .inspectRulesets {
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
            case .status, .inspectRulesets:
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
            case .setTakeoverMode:
                guard let mode = request.mode else {
                    return .failure(
                        code: .invalidArgument,
                        message: HelperProtocolValidationError.missingTakeoverMode.localizedDescription,
                        status: currentStatus()
                    )
                }
                return await setTakeoverMode(mode)
            case .installAppUpdate:
                return await installAppUpdate(
                    stagedAppPath: request.stagedAppPath,
                    expectedVersion: request.expectedVersion
                )
            case .exportConfig:
                return await handleExportConfig(stagedPath: request.stagedConfigPath)
            case .applyConfig:
                return await handleApplyConfig(
                    stagedPath: request.stagedConfigPath,
                    preserveLocalAPI: request.preserveLocalAPI ?? true
                )
            }
        }
    }

    // MARK: - Status & Inspection

    public func currentStatus() -> HelperStatusPayload {
        let activePID = runningManagedPID()
        let externalPIDs = (try? processDetector.findExternalSingBoxPIDs(excludingManagedPID: activePID)) ?? []
        let resolvedConfig = resolveConfigArgument()
        let coreVer = readBinaryVersion(at: config.binaryPath)
        let backupVer = latestBackup()?.version
        let cacheMod = cacheDBModificationDate()
        let ruleSetSummary = readOnlyRuleSetSummary(configPath: resolvedConfig.path)
        let mixedPort = TakeoverConfigDeriver.detectLoopbackProxyInbound(
            at: URL(fileURLWithPath: resolvedConfig.path)
        )?.port

        return HelperStatusPayload(
            running: activePID != nil,
            pid: activePID,
            coreVersion: coreVer,
            backupVersion: backupVer,
            externalConflictPIDs: externalPIDs,
            configPath: resolvedConfig.path,
            cacheDBModifiedAt: cacheMod,
            helperVersion: HelperConstants.helperVersion,
            ruleSetSummary: ruleSetSummary,
            takeoverMode: takeoverMode,
            mixedInboundPort: mixedPort,
            tunDNSManaged: tunDNSManager.hasBackup()
        )
    }

    private func readOnlyRuleSetSummary(configPath: String) -> RuleSetInspectionReport? {
        guard let report = try? RuleSetInspector.inspect(path: configPath) else {
            return nil
        }
        // Cap entries serialized over the 64KB UDS wire frame to keep status responses compact and safe.
        if report.entries.count <= 120 {
            return report
        }
        return RuleSetInspectionReport(
            configPath: report.configPath,
            entries: Array(report.entries.prefix(120)),
            cacheFile: report.cacheFile,
            inspectedAt: report.inspectedAt
        )
    }

    // MARK: - Conflict Helper (Fail-Closed)

    private func checkExternalConflicts(excludingManagedPID: Int32?) -> HelperResponse? {
        let externalPIDs: [Int32]
        do {
            externalPIDs = try processDetector.findExternalSingBoxPIDs(excludingManagedPID: excludingManagedPID)
        } catch {
            return .failure(
                code: .externalConflict,
                message: error.localizedDescription,
                status: currentStatus()
            )
        }
        if !externalPIDs.isEmpty {
            let pidList = externalPIDs.map(String.init).joined(separator: ", ")
            return .failure(
                code: .externalConflict,
                message: "检测到外部 sing-box 进程正在运行（PID: \(pidList)），请先退出 GUI.for.SingBox 或停止旧核心后再操作。",
                status: currentStatus()
            )
        }
        return nil
    }

    // MARK: - Start / Stop / Restart / Takeover Mode

    public func startCore() async -> HelperResponse {
        if let existingPID = runningManagedPID() {
            if takeoverMode == .tun && !tunDNSAdopted {
                _ = adoptTunDNSIfNeeded()
            }
            return .success(message: "sing-box 核心已在运行（PID \(existingPID)）", status: currentStatus())
        }

        if let conflictResp = checkExternalConflicts(excludingManagedPID: nil) {
            return conflictResp
        }

        guard FileManager.default.isExecutableFile(atPath: config.binaryPath.path) else {
            return .failure(
                code: .binaryNotFound,
                message: "未找到可执行 sing-box 核心：\(config.binaryPath.path)",
                status: currentStatus()
            )
        }

        if takeoverMode == .tun {
            // Mutually exclusive guarantee: clear macOS system proxies before starting TUN core.
            try? systemProxyManager.disableAll()
        }

        let prepared: PreparedLaunchConfig
        do {
            prepared = try prepareConfig(for: takeoverMode)
        } catch let cfgErr as TakeoverConfigError {
            return .failure(
                code: cfgErr == .noLoopbackProxyInbound ? .noLoopbackProxyInbound : .configCheckFailed,
                message: cfgErr.localizedDescription,
                status: currentStatus()
            )
        } catch {
            return .failure(
                code: .internalError,
                message: "准备运行配置失败：\(error.localizedDescription)",
                status: currentStatus()
            )
        }

        if let checkFailure = runConfigCheck(binaryURL: config.binaryPath, configArg: prepared.configArg) {
            return .failure(
                code: .configCheckFailed,
                message: "配置校验失败（sing-box check）：\(checkFailure)",
                status: currentStatus()
            )
        }

        do {
            try await launchManagedChild(
                graceSeconds: min(0.35, config.healthGraceSeconds),
                configArg: prepared.configArg
            )
            if takeoverMode == .systemProxy, let inbound = prepared.inbound {
                do {
                    try systemProxyManager.enableLoopbackProxy(
                        host: inbound.host,
                        port: inbound.port,
                        bypassDomains: NetworkSetupSystemProxyManager.defaultBypassDomains
                    )
                } catch {
                    try? systemProxyManager.disableAll()
                    dnsGeneration += 1
                    managedProcess?.terminationHandler = nil
                    await terminateManagedChild()
                    return .failure(
                        code: .systemProxyFailed,
                        message: "已启动核心但开启 macOS 系统代理失败，已自动清理代理并停止核心：\(error.localizedDescription)",
                        status: currentStatus()
                    )
                }
            }
            if takeoverMode == .tun {
                _ = adoptTunDNSIfNeeded()
            }
            intentionallyStopped = false
            let msg = takeoverMode == .systemProxy
                ? "sing-box 核心已启动（系统代理模式）"
                : "sing-box 核心已启动（TUN 模式）"
            return .success(message: msg, status: currentStatus())
        } catch {
            try? systemProxyManager.disableAll()
            _ = restoreTunDNSIfAdopted()
            return .failure(
                code: .startupFailed,
                message: "启动 sing-box 核心失败：\(error.localizedDescription)",
                status: currentStatus()
            )
        }
    }

    public func stopCore() async -> HelperResponse {
        intentionallyStopped = true
        dnsGeneration += 1
        await terminateManagedChild()
        // Anti-blackhole guarantee: unconditionally disable macOS system proxies whenever core stops.
        try? systemProxyManager.disableAll()
        _ = restoreTunDNSIfAdopted()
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

        // Check external conflicts (excluding our own managed child) BEFORE stopping current core.
        if let conflictResp = checkExternalConflicts(excludingManagedPID: runningManagedPID()) {
            return conflictResp
        }

        let prepared: PreparedLaunchConfig
        do {
            prepared = try prepareConfig(for: takeoverMode)
        } catch let cfgErr as TakeoverConfigError {
            return .failure(
                code: cfgErr == .noLoopbackProxyInbound ? .noLoopbackProxyInbound : .configCheckFailed,
                message: cfgErr.localizedDescription,
                status: currentStatus()
            )
        } catch {
            return .failure(
                code: .internalError,
                message: "准备重启配置失败：\(error.localizedDescription)",
                status: currentStatus()
            )
        }

        // Red Line 2: validate config BEFORE stopping currently running core!
        if let checkFailure = runConfigCheck(binaryURL: config.binaryPath, configArg: prepared.configArg) {
            return .failure(
                code: .configCheckFailed,
                message: "重启前配置校验失败，已保持当前进程运行：\(checkFailure)",
                status: currentStatus()
            )
        }

        if takeoverMode == .tun {
            try? systemProxyManager.disableAll()
        }

        dnsGeneration += 1
        await terminateManagedChild()

        if let conflictResp = checkExternalConflicts(excludingManagedPID: nil) {
            try? systemProxyManager.disableAll()
            _ = restoreTunDNSIfAdopted()
            return conflictResp
        }

        do {
            try await launchManagedChild(
                graceSeconds: min(0.35, config.healthGraceSeconds),
                configArg: prepared.configArg
            )
            if takeoverMode == .systemProxy, let inbound = prepared.inbound {
                do {
                    try systemProxyManager.enableLoopbackProxy(
                        host: inbound.host,
                        port: inbound.port,
                        bypassDomains: NetworkSetupSystemProxyManager.defaultBypassDomains
                    )
                } catch {
                    try? systemProxyManager.disableAll()
                    dnsGeneration += 1
                    managedProcess?.terminationHandler = nil
                    await terminateManagedChild()
                    return .failure(
                        code: .systemProxyFailed,
                        message: "重启后设置系统代理失败，已自动清除系统代理：\(error.localizedDescription)",
                        status: currentStatus()
                    )
                }
            }
            if takeoverMode == .tun {
                _ = adoptTunDNSIfNeeded()
            }
            intentionallyStopped = false
            return .success(message: "sing-box 核心已重启", status: currentStatus())
        } catch {
            try? systemProxyManager.disableAll()
            _ = restoreTunDNSIfAdopted()
            return .failure(
                code: .startupFailed,
                message: "重启后启动失败：\(error.localizedDescription)",
                status: currentStatus()
            )
        }
    }

    public func setTakeoverMode(_ newMode: TakeoverMode) async -> HelperResponse {
        var steps: [String] = []
        let previousMode = takeoverMode
        let wasRunning = runningManagedPID() != nil

        if let conflictResp = checkExternalConflicts(excludingManagedPID: runningManagedPID()) {
            return conflictResp
        }

        guard FileManager.default.isExecutableFile(atPath: config.binaryPath.path) else {
            return .failure(
                code: .binaryNotFound,
                message: "未找到可执行 sing-box 核心：\(config.binaryPath.path)",
                status: currentStatus()
            )
        }

        if newMode == .tun {
            // Unconditionally disable macOS system proxies first when switching to TUN.
            try? systemProxyManager.disableAll()
            steps.append("system_proxy_disabled")

            let sourceArg = resolveConfigArgument()
            if let checkFailure = runConfigCheck(binaryURL: config.binaryPath, configArg: sourceArg) {
                return .failure(
                    code: .configCheckFailed,
                    message: "切换至 TUN 前源配置校验失败：\(checkFailure)",
                    status: currentStatus(),
                    steps: steps
                )
            }
            steps.append("source_config_check_passed")

            takeoverMode = .tun
            try? TakeoverConfigDeriver.saveState(HelperPersistentState(takeoverMode: .tun), in: config.coreDir)

            if wasRunning {
                dnsGeneration += 1
                await terminateManagedChild()
                if let conflictResp = checkExternalConflicts(excludingManagedPID: nil) {
                    if let step = restoreTunDNSIfAdopted() { steps.append(step) }
                    return conflictResp
                }
                do {
                    try await launchManagedChild(graceSeconds: config.healthGraceSeconds, configArg: sourceArg)
                    if let step = adoptTunDNSIfNeeded() { steps.append(step) }
                    intentionallyStopped = false
                    steps.append("tun_core_started")
                } catch {
                    try? systemProxyManager.disableAll()
                    if let step = restoreTunDNSIfAdopted() { steps.append(step) }
                    return .failure(
                        code: .startupFailed,
                        message: "切换至 TUN 模式启动失败：\(error.localizedDescription)",
                        status: currentStatus(),
                        steps: steps
                    )
                }
            }
            return .success(
                message: wasRunning ? "已切换至 TUN 接管模式并重启核心" : "已切换至 TUN 接管模式（下次启动生效）",
                status: currentStatus(),
                steps: steps
            )
        }

        // Switching to `.systemProxy`:
        // 1. Parse source config read-only, detect loopback proxy inbound, write derived config.
        let prepared: PreparedLaunchConfig
        do {
            prepared = try prepareConfig(for: .systemProxy)
            steps.append("derived_config_written")
        } catch let cfgErr as TakeoverConfigError {
            return .failure(
                code: cfgErr == .noLoopbackProxyInbound ? .noLoopbackProxyInbound : .configCheckFailed,
                message: cfgErr.localizedDescription,
                status: currentStatus(),
                steps: steps
            )
        } catch {
            return .failure(
                code: .internalError,
                message: "派生系统代理运行配置失败：\(error.localizedDescription)",
                status: currentStatus(),
                steps: steps
            )
        }

        // 2. Run `sing-box check -c <derivedConfig>` BEFORE stopping running core!
        if let checkFailure = runConfigCheck(binaryURL: config.binaryPath, configArg: prepared.configArg) {
            return .failure(
                code: .configCheckFailed,
                message: "派生去 TUN 配置校验失败，已保持原模式运行：\(checkFailure)",
                status: currentStatus(),
                steps: steps
            )
        }
        steps.append("derived_config_check_passed")

        guard let inbound = prepared.inbound else {
            return .failure(
                code: .noLoopbackProxyInbound,
                message: TakeoverConfigError.noLoopbackProxyInbound.localizedDescription,
                status: currentStatus(),
                steps: steps
            )
        }

        if !wasRunning {
            // Anti-blackhole: never turn on macOS system proxy while core is stopped.
            try? systemProxyManager.disableAll()
            if let step = restoreTunDNSIfAdopted() { steps.append(step) }
            takeoverMode = .systemProxy
            try? TakeoverConfigDeriver.saveState(HelperPersistentState(takeoverMode: .systemProxy), in: config.coreDir)
            steps.append("persisted_system_proxy_mode_stopped")
            return .success(
                message: "已设为系统代理模式（127.0.0.1:\(inbound.port)，启动核心后自动开启系统代理）",
                status: currentStatus(),
                steps: steps
            )
        }

        // 3. Restart managed sing-box using derived config and enable macOS system proxy.
        dnsGeneration += 1
        await terminateManagedChild()
        if let step = restoreTunDNSIfAdopted() { steps.append(step) }
        if let conflictResp = checkExternalConflicts(excludingManagedPID: nil) {
            try? systemProxyManager.disableAll()
            return conflictResp
        }

        do {
            try await launchManagedChild(graceSeconds: config.healthGraceSeconds, configArg: prepared.configArg)
            steps.append("derived_core_started")
        } catch let startError {
            // Anti-blackhole + rollback: clear system proxies immediately and restore previous mode.
            try? systemProxyManager.disableAll()
            dnsGeneration += 1
            managedProcess?.terminationHandler = nil
            await terminateManagedChild()
            steps.append("startup_failed_proxies_cleared")
            takeoverMode = previousMode
            try? TakeoverConfigDeriver.saveState(HelperPersistentState(takeoverMode: previousMode), in: config.coreDir)

            if previousMode == .tun {
                let sourceArg = resolveConfigArgument()
                if (try? await launchManagedChild(graceSeconds: min(0.5, config.healthGraceSeconds), configArg: sourceArg)) != nil {
                    if let step = adoptTunDNSIfNeeded() { steps.append(step) }
                    intentionallyStopped = false
                    steps.append("rolled_back_to_tun")
                    return .failure(
                        code: .startupFailedRolledBack,
                        message: "系统代理模式启动健康检查失败（\(startError.localizedDescription)），已清除系统代理并自动回滚至 TUN 模式。",
                        status: currentStatus(),
                        steps: steps
                    )
                }
            }
            return .failure(
                code: .startupFailed,
                message: "系统代理模式启动失败，已清除系统代理：\(startError.localizedDescription)",
                status: currentStatus(),
                steps: steps
            )
        }

        do {
            try systemProxyManager.enableLoopbackProxy(
                host: inbound.host,
                port: inbound.port,
                bypassDomains: NetworkSetupSystemProxyManager.defaultBypassDomains
            )
            steps.append("system_proxy_enabled:\(inbound.host):\(inbound.port)")
        } catch let proxyError {
            try? systemProxyManager.disableAll()
            dnsGeneration += 1
            managedProcess?.terminationHandler = nil
            await terminateManagedChild()
            steps.append("system_proxy_enable_failed_rolled_back")
            takeoverMode = previousMode
            try? TakeoverConfigDeriver.saveState(HelperPersistentState(takeoverMode: previousMode), in: config.coreDir)
            if previousMode == .tun {
                let sourceArg = resolveConfigArgument()
                if (try? await launchManagedChild(graceSeconds: min(0.5, config.healthGraceSeconds), configArg: sourceArg)) != nil {
                    if let step = adoptTunDNSIfNeeded() { steps.append(step) }
                    intentionallyStopped = false
                }
            }
            return .failure(
                code: .systemProxyFailed,
                message: "开启 macOS 系统代理失败，已清除系统代理并回滚：\(proxyError.localizedDescription)",
                status: currentStatus(),
                steps: steps
            )
        }

        takeoverMode = .systemProxy
        intentionallyStopped = false
        try? TakeoverConfigDeriver.saveState(HelperPersistentState(takeoverMode: .systemProxy), in: config.coreDir)
        return .success(
            message: "已切换至系统代理模式（\(inbound.host):\(inbound.port)）",
            status: currentStatus(),
            steps: steps
        )
    }

    // MARK: - 4-Step Safe Core Update

    public func updateCore(targetVersion: String?) async -> HelperResponse {
        var steps: [String] = []
        let fm = FileManager.default

        // P0-1: Create root-owned 0700 staging directory under coreDir (NEVER shared /tmp).
        let stagingRoot = config.coreDir.appendingPathComponent(".staging", isDirectory: true)
        let stagingDir = stagingRoot.appendingPathComponent("update-\(UUID().uuidString)", isDirectory: true)
        do {
            try fm.createDirectory(at: stagingDir, withIntermediateDirectories: true)
            if geteuid() == 0 {
                if Darwin.chown(stagingRoot.path, 0, 0) != 0 || Darwin.chown(stagingDir.path, 0, 0) != 0 {
                    throw NSError(
                        domain: "SingBoxHelper",
                        code: Int(errno),
                        userInfo: [NSLocalizedDescriptionKey: "无法将临时更新目录属主设为 root:wheel"]
                    )
                }
            }
            if Darwin.chmod(stagingRoot.path, 0o700) != 0 || Darwin.chmod(stagingDir.path, 0o700) != 0 {
                throw NSError(
                    domain: "SingBoxHelper",
                    code: Int(errno),
                    userInfo: [NSLocalizedDescriptionKey: "无法将临时更新目录权限设为 0700"]
                )
            }
        } catch {
            return .failure(
                code: .internalError,
                message: "无法创建受保护的临时更新目录：\(error.localizedDescription)",
                status: currentStatus(),
                steps: steps
            )
        }
        defer { try? fm.removeItem(at: stagingDir) }

        // Check external conflicts BEFORE stopping or mutating anything.
        if let conflictResp = checkExternalConflicts(excludingManagedPID: runningManagedPID()) {
            return conflictResp
        }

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

        // Step 3 (pre-check): Run `<staged-new-sing-box> check` BEFORE creating redundant backup or stopping core!
        if let checkFailure = runConfigCheck(binaryURL: staged.stagedBinaryURL) {
            return .failure(
                code: .configCheckFailed,
                message: "新核心配置校验失败，已中止更新且未影响当前运行进程：\(checkFailure)",
                status: currentStatus(),
                steps: steps
            )
        }
        steps.append("step4a_config_check_passed")

        // Create timestamped backup of current binary right before swap.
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

        // Step 4b: Stop old child, atomically swap binary, start new child, verify health grace window.
        let wasRunning = runningManagedPID() != nil
        if wasRunning {
            dnsGeneration += 1
            managedProcess?.terminationHandler = nil
            await terminateManagedChild()
        }

        if let conflictResp = checkExternalConflicts(excludingManagedPID: nil) {
            return conflictResp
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
            if takeoverMode == .tun {
                if let step = adoptTunDNSIfNeeded() { steps.append(step) }
            }
            intentionallyStopped = false
            steps.append("step4c_health_verified:\(stagedVersion)")
            return .success(
                message: "核心已安全更新至 v\(stagedVersion) 并通过健康校验",
                status: currentStatus(),
                steps: steps
            )
        } catch let startError {
            steps.append("step4c_startup_failed_triggering_rollback")
            dnsGeneration += 1
            managedProcess?.terminationHandler = nil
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
                    try? systemProxyManager.disableAll()
                    return .failure(
                        code: .internalError,
                        message: "新核心启动失败且自动回滚异常：\(rollbackError.localizedDescription)",
                        status: currentStatus(),
                        steps: steps
                    )
                }
            }

            try? systemProxyManager.disableAll()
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

        if let conflictResp = checkExternalConflicts(excludingManagedPID: runningManagedPID()) {
            return conflictResp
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

        dnsGeneration += 1
        managedProcess?.terminationHandler = nil
        await terminateManagedChild()

        if let conflictResp = checkExternalConflicts(excludingManagedPID: nil) {
            return conflictResp
        }

        do {
            try atomicInstallBinary(from: backup.url, to: config.binaryPath)
            steps.append("rollback_swapped:\(backup.url.lastPathComponent)")
            try await launchManagedChild(graceSeconds: config.healthGraceSeconds)
            if takeoverMode == .tun {
                if let step = adoptTunDNSIfNeeded() { steps.append(step) }
            }
            intentionallyStopped = false
            steps.append("rollback_restarted:\(backup.version)")
            return .success(
                message: "已回滚至备份核心 v\(backup.version) 并重启运行",
                status: currentStatus(),
                steps: steps
            )
        } catch {
            try? systemProxyManager.disableAll()
            return .failure(
                code: .startupFailed,
                message: "回滚核心后启动失败：\(error.localizedDescription)",
                status: currentStatus(),
                steps: steps
            )
        }
    }

    // MARK: - Refresh Rule-Set (stop -> crash-consistent backup -> clear -> restart -> atomic rollback)

    public func refreshRuleSet() async -> HelperResponse {
        var steps: [String] = []
        let fm = FileManager.default

        guard fm.isExecutableFile(atPath: config.binaryPath.path) else {
            return .failure(
                code: .binaryNotFound,
                message: "未找到可执行 sing-box 核心：\(config.binaryPath.path)",
                status: currentStatus(),
                steps: steps
            )
        }

        if let conflictResp = checkExternalConflicts(excludingManagedPID: runningManagedPID()) {
            return conflictResp
        }

        if let checkFailure = runConfigCheck(binaryURL: config.binaryPath) {
            return .failure(
                code: .configCheckFailed,
                message: "刷新规则集前配置校验失败，已保持当前进程运行：\(checkFailure)",
                status: currentStatus(),
                steps: steps
            )
        }

        // P0-2: Validate cache.db path is strictly inside coreDir and is a regular file (never symlink/dir).
        let cacheURL: URL
        do {
            cacheURL = try resolveCacheDBURL()
        } catch {
            return .failure(
                code: .invalidArgument,
                message: error.localizedDescription,
                status: currentStatus(),
                steps: steps
            )
        }

        // P1-3: Stop managed sing-box child FIRST so cache.db is cleanly closed (crash-consistent backup).
        dnsGeneration += 1
        managedProcess?.terminationHandler = nil
        await terminateManagedChild()
        steps.append("core_stopped_for_consistent_backup")

        if let conflictResp = checkExternalConflicts(excludingManagedPID: nil) {
            return conflictResp
        }

        // Re-validate cache.db right before backup & deletion.
        do {
            try Self.verifyCacheTargetIsRegularFileIfExists(at: cacheURL)
        } catch {
            return .failure(
                code: .invalidArgument,
                message: error.localizedDescription,
                status: currentStatus(),
                steps: steps
            )
        }

        var backupCacheURL: URL?
        if fm.fileExists(atPath: cacheURL.path) {
            do {
                try fm.createDirectory(at: config.backupsDir, withIntermediateDirectories: true)
                let backupName = "cache.db-\(timestampString())"
                let destination = config.backupsDir.appendingPathComponent(backupName)
                try fm.copyItem(at: cacheURL, to: destination)
                try fm.setAttributes([.posixPermissions: 0o600, .modificationDate: Date()], ofItemAtPath: destination.path)
                backupCacheURL = destination
                steps.append("cache_db_backed_up:\(backupName)")
            } catch {
                return .failure(
                    code: .internalError,
                    message: "备份 cache.db 失败，已中止清理：\(error.localizedDescription)",
                    status: currentStatus(),
                    steps: steps
                )
            }
        } else {
            steps.append("cache_db_not_present_before_refresh")
        }

        // Remove cache.db and any SQLite/bbolt companion files (regular files only, never follow symlinks).
        do {
            try Self.removeCacheAndCompanions(at: cacheURL)
            steps.append("cache_db_cleared")
        } catch {
            return .failure(
                code: .internalError,
                message: "清理 cache.db 失败：\(error.localizedDescription)",
                status: currentStatus(),
                steps: steps
            )
        }

        do {
            try await launchManagedChild(graceSeconds: config.healthGraceSeconds)
            intentionallyStopped = false
            steps.append("core_restarted_ruleset_refresh_triggered")
            return .success(
                message: "已停核备份并清理 cache.db，核心已重启以拉取最新远程规则集",
                status: currentStatus(),
                steps: steps
            )
        } catch let startError {
            steps.append("restart_failed_restoring_cache_db")
            dnsGeneration += 1
            managedProcess?.terminationHandler = nil
            await terminateManagedChild()

            if let backupCacheURL {
                do {
                    // P1-3: Remove any partially recreated cache.db/companions and atomically rename restored backup.
                    try Self.removeCacheAndCompanions(at: cacheURL)
                    try atomicInstallDataFile(from: backupCacheURL, to: cacheURL, mode: 0o600)
                    steps.append("cache_db_restored:\(backupCacheURL.lastPathComponent)")
                    try await launchManagedChild(graceSeconds: min(0.5, config.healthGraceSeconds))
                    intentionallyStopped = false
                    steps.append("core_restarted_with_restored_cache_db")
                    return .failure(
                        code: .startupFailedRolledBack,
                        message: "清理缓存后重启失败（\(startError.localizedDescription)），已原子恢复备份的 cache.db 并重启核心。",
                        status: currentStatus(),
                        steps: steps
                    )
                } catch let rollbackError {
                    try? systemProxyManager.disableAll()
                    return .failure(
                        code: .internalError,
                        message: "清理缓存后重启失败（\(startError.localizedDescription)），且恢复 cache.db 或重启失败：\(rollbackError.localizedDescription)",
                        status: currentStatus(),
                        steps: steps
                    )
                }
            }
            try? systemProxyManager.disableAll()
            return .failure(
                code: .startupFailed,
                message: "清理缓存后重启失败：\(startError.localizedDescription)",
                status: currentStatus(),
                steps: steps
            )
        }
    }

    // MARK: - Privileged Config Export & Validated Apply (Cloud Sync)

    public static let maxStagedConfigBytes: Int64 = 10 * 1024 * 1024
    private static let maxSyncConfigBackups: Int = 10
    private static let macOSSystemRootSymlinks: Set<String> = ["/var", "/tmp", "/etc"]

    private func resolvedSyncStagingDir() -> URL {
        if let configured = config.syncStagingDir {
            return configured
        }
        let homeURL = URL(fileURLWithPath: Self.homeDirectory(forUID: config.allowedUID), isDirectory: true)
        return HelperConstants.defaultSyncStagingDir(homeDirectory: homeURL)
    }

    public func validateStagedConfigPath(_ rawPath: String, mustExist: Bool) throws -> URL {
        try Self.validateStagedConfigPath(
            rawPath,
            allowedSyncStagingDir: resolvedSyncStagingDir(),
            mustExist: mustExist
        )
    }

    public static func validateStagedConfigPath(
        _ rawPath: String,
        allowedSyncStagingDir: URL,
        mustExist: Bool
    ) throws -> URL {
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw StagedConfigPathError.unsafePath("空路径")
        }
        guard !trimmed.contains("\0") else {
            throw StagedConfigPathError.unsafePath("包含非法空字符")
        }
        guard trimmed.hasPrefix("/") else {
            throw StagedConfigPathError.unsafePath("必须为绝对路径")
        }
        guard !trimmed.hasSuffix("/") else {
            throw StagedConfigPathError.unsafePath("目标不能是目录")
        }

        let rawComponents = trimmed.split(separator: "/", omittingEmptySubsequences: false)
        if rawComponents.contains("..") || rawComponents.contains(".") {
            throw StagedConfigPathError.unsafePath("禁止包含路径穿越组件")
        }

        // Verify no symlinks in allowedSyncStagingDir chain.
        try verifyNoSymlinksInDirectoryChain(allowedSyncStagingDir.path, allowMissingTail: !mustExist)

        let candidateURL = URL(fileURLWithPath: trimmed)
        let fileName = candidateURL.lastPathComponent
        guard fileName.hasSuffix(".json"),
              fileName.count > ".json".count,
              !fileName.contains("/"),
              fileName != ".",
              fileName != ".." else {
            throw StagedConfigPathError.unsafePath("文件名必须以 .json 结尾")
        }

        let candidateParent = candidateURL.deletingLastPathComponent()
        try verifyNoSymlinksInDirectoryChain(candidateParent.path, allowMissingTail: !mustExist)

        let canonicalAllowedDir = canonicalizePathResolvingExistingPrefix(allowedSyncStagingDir)
        let canonicalParent = canonicalizePathResolvingExistingPrefix(candidateParent)
        guard canonicalParent.path == canonicalAllowedDir.path else {
            throw StagedConfigPathError.unsafePath("路径必须直接位于 SyncStaging 目录内")
        }

        let canonicalTarget = canonicalAllowedDir.appendingPathComponent(fileName, isDirectory: false)

        var st = stat()
        let statResult = Darwin.lstat(canonicalTarget.path, &st)
        if statResult == 0 {
            let fileType = st.st_mode & S_IFMT
            if fileType == S_IFLNK {
                throw StagedConfigPathError.symlinkRejected(fileName)
            }
            if fileType != S_IFREG {
                throw StagedConfigPathError.notRegularFile(fileName)
            }
            if mustExist {
                let size = Int64(st.st_size)
                guard size >= 1 && size <= maxStagedConfigBytes else {
                    throw StagedConfigPathError.invalidSize(size)
                }
            }
        } else {
            let err = errno
            if err == ENOENT {
                if mustExist {
                    throw StagedConfigPathError.notRegularFile("文件不存在")
                }
            } else {
                throw StagedConfigPathError.unsafePath(String(cString: strerror(err)))
            }
        }

        return canonicalTarget
    }

    /// Strict loopback-only check for `experimental.clash_api.external_controller`.
    /// Empty string is allowed (disables listener); non-empty values must bind strictly to
    /// `127.0.0.1`, `localhost`, or `::1` / `[::1]` with an optional valid port (1...65535).
    /// Bare `:port` and wildcard binds (`0.0.0.0`, `::`) are explicitly rejected.
    public static func isLoopbackExternalController(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }
        if trimmed.contains(where: { $0.isWhitespace || $0 == "/" || $0 == "\\" }) {
            return false
        }

        let host: String
        let portString: String?
        if trimmed.hasPrefix("[") {
            guard let closeIdx = trimmed.firstIndex(of: "]") else { return false }
            host = String(trimmed[trimmed.index(after: trimmed.startIndex)..<closeIdx]).lowercased()
            let remainder = trimmed[trimmed.index(after: closeIdx)...]
            if remainder.isEmpty {
                portString = nil
            } else if remainder.hasPrefix(":") {
                portString = String(remainder.dropFirst())
            } else {
                return false
            }
        } else if trimmed == "::1" {
            host = "::1"
            portString = nil
        } else if let colonIdx = trimmed.lastIndex(of: ":") {
            let hostPart = String(trimmed[..<colonIdx]).lowercased()
            if hostPart.isEmpty || hostPart.contains(":") {
                return false
            }
            host = hostPart
            portString = String(trimmed[trimmed.index(after: colonIdx)...])
        } else {
            host = trimmed.lowercased()
            portString = nil
        }

        if let portString {
            guard let port = Int(portString), (1...65535).contains(port) else {
                return false
            }
        }
        return host == "127.0.0.1" || host == "localhost" || host == "::1"
    }

    public func handleExportConfig(stagedPath: String?) async -> HelperResponse {
        guard let stagedPath else {
            return .failure(
                code: .invalidArgument,
                message: HelperProtocolValidationError.missingStagedConfigPath.localizedDescription,
                status: currentStatus()
            )
        }

        let validatedTarget: URL
        do {
            validatedTarget = try validateStagedConfigPath(stagedPath, mustExist: false)
        } catch {
            return .failure(
                code: .stagedConfigRejected,
                message: error.localizedDescription,
                status: currentStatus()
            )
        }

        let fm = FileManager.default
        var isConfigDir: ObjCBool = false
        guard fm.fileExists(atPath: config.configPath.path, isDirectory: &isConfigDir) else {
            return .failure(
                code: .configCheckFailed,
                message: "未找到现行 sing-box 配置文件：\(config.configPath.path)",
                status: currentStatus()
            )
        }
        guard !isConfigDir.boolValue else {
            return .failure(
                code: .stagedConfigRejected,
                message: "当前使用目录模式配置（config.d），暂不支持单文件同步导出",
                status: currentStatus()
            )
        }

        let configData: Data
        do {
            configData = try Data(contentsOf: config.configPath)
        } catch {
            return .failure(
                code: .internalError,
                message: "读取现行 sing-box 配置失败：\(error.localizedDescription)",
                status: currentStatus()
            )
        }

        do {
            try ensureSyncStagingDirectoryExists(at: validatedTarget.deletingLastPathComponent())
            try atomicWriteExportFile(data: configData, to: validatedTarget)
        } catch let pathErr as StagedConfigPathError {
            return .failure(
                code: .stagedConfigRejected,
                message: pathErr.localizedDescription,
                status: currentStatus()
            )
        } catch {
            return .failure(
                code: .internalError,
                message: "安全导出配置失败：\(error.localizedDescription)",
                status: currentStatus()
            )
        }

        return .success(message: "当前配置已安全导出", status: currentStatus())
    }

    public func handleApplyConfig(stagedPath: String?, preserveLocalAPI: Bool = true) async -> HelperResponse {
        var steps: [String] = []
        guard let stagedPath else {
            return .failure(
                code: .invalidArgument,
                message: HelperProtocolValidationError.missingStagedConfigPath.localizedDescription,
                status: currentStatus(),
                steps: steps
            )
        }

        let validatedTarget: URL
        let stagedData: Data
        do {
            validatedTarget = try validateStagedConfigPath(stagedPath, mustExist: true)
            stagedData = try Self.readStagedRegularFile(at: validatedTarget)
        } catch {
            return .failure(
                code: .stagedConfigRejected,
                message: error.localizedDescription,
                status: currentStatus(),
                steps: steps
            )
        }

        let parsedObject: Any
        do {
            parsedObject = try JSONSerialization.jsonObject(with: stagedData)
        } catch {
            return .failure(
                code: .stagedConfigRejected,
                message: "暂存配置文件不是有效的 JSON 格式",
                status: currentStatus(),
                steps: steps
            )
        }
        guard var candidateRoot = parsedObject as? [String: Any] else {
            return .failure(
                code: .stagedConfigRejected,
                message: "暂存配置文件根节点必须是 JSON 对象",
                status: currentStatus(),
                steps: steps
            )
        }

        let fm = FileManager.default
        var isConfigDir: ObjCBool = false
        let existingConfigExists = fm.fileExists(atPath: config.configPath.path, isDirectory: &isConfigDir)
        if existingConfigExists && isConfigDir.boolValue {
            return .failure(
                code: .stagedConfigRejected,
                message: "当前使用目录模式配置（config.d），暂不支持单文件同步覆盖",
                status: currentStatus(),
                steps: steps
            )
        }

        // Preserve local experimental.clash_api (port, dashboard path, secret) when requested.
        if preserveLocalAPI,
           existingConfigExists,
           let existingData = try? Data(contentsOf: config.configPath),
           let existingRoot = try? JSONSerialization.jsonObject(with: existingData) as? [String: Any],
           let existingExperimental = existingRoot["experimental"] as? [String: Any],
           let existingClashAPI = existingExperimental["clash_api"],
           !(existingClashAPI is NSNull) {
            var candidateExperimental = (candidateRoot["experimental"] as? [String: Any]) ?? [:]
            candidateExperimental["clash_api"] = existingClashAPI
            candidateRoot["experimental"] = candidateExperimental
            steps.append("preserved_local_clash_api")
        }

        // Mandatory loopback security check on experimental.clash_api.external_controller (regardless of preserveLocalAPI).
        if let candidateExperimental = candidateRoot["experimental"] as? [String: Any],
           let candidateClashAPI = candidateExperimental["clash_api"] as? [String: Any],
           let rawController = candidateClashAPI["external_controller"],
           !(rawController is NSNull) {
            guard let controllerString = rawController as? String,
                  Self.isLoopbackExternalController(controllerString) else {
                return .failure(
                    code: .stagedConfigRejected,
                    message: "已拒绝非回环地址的 experimental.clash_api.external_controller（仅允许 127.0.0.1 / localhost / ::1）",
                    status: currentStatus(),
                    steps: steps
                )
            }
        }
        steps.append("loopback_api_check_passed")

        let serializedCandidate: Data
        do {
            serializedCandidate = try JSONSerialization.data(
                withJSONObject: candidateRoot,
                options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            )
        } catch {
            return .failure(
                code: .stagedConfigRejected,
                message: "序列化候选配置 JSON 失败",
                status: currentStatus(),
                steps: steps
            )
        }

        // Stage candidate into root-owned 0700 coreDir/.staging (never shared /tmp).
        let stagingRoot = config.coreDir.appendingPathComponent(".staging", isDirectory: true)
        let candidateURL = stagingRoot.appendingPathComponent("sync-candidate-\(UUID().uuidString).json")
        do {
            try fm.createDirectory(at: stagingRoot, withIntermediateDirectories: true)
            if geteuid() == 0 {
                if Darwin.chown(stagingRoot.path, 0, 0) != 0 {
                    throw NSError(
                        domain: "SingBoxHelper",
                        code: Int(errno),
                        userInfo: [NSLocalizedDescriptionKey: "无法将临时暂存目录属主设为 root:wheel"]
                    )
                }
            }
            if Darwin.chmod(stagingRoot.path, 0o700) != 0 {
                throw NSError(
                    domain: "SingBoxHelper",
                    code: Int(errno),
                    userInfo: [NSLocalizedDescriptionKey: "无法将临时暂存目录权限设为 0700"]
                )
            }
            try Self.writePrivateFileNoFollow(data: serializedCandidate, to: candidateURL, mode: 0o600)
        } catch {
            return .failure(
                code: .internalError,
                message: "写入校验候选配置失败：\(error.localizedDescription)",
                status: currentStatus(),
                steps: steps
            )
        }
        defer { try? fm.removeItem(at: candidateURL) }

        // Mandatory `sing-box check -D <coreDir> -c <candidate>` before mutating current config.
        if fm.isExecutableFile(atPath: config.binaryPath.path) {
            if let checkFailure = runConfigCheck(binaryURL: config.binaryPath, configArg: ("-c", candidateURL.path)) {
                return .failure(
                    code: .configCheckFailed,
                    message: "同步配置校验失败（sing-box check），现行配置未改动：\(Self.sanitizeDiagnosticOutput(checkFailure))",
                    status: currentStatus(),
                    steps: steps
                )
            }
            steps.append("sync_config_check_passed")
        }

        // Mandatory backup of existing config.json before atomic replacement (retain latest 10).
        var backupURL: URL?
        if existingConfigExists {
            do {
                let created = try createSyncConfigBackup()
                backupURL = created
                steps.append("sync_config_backed_up:\(created.lastPathComponent)")
            } catch {
                return .failure(
                    code: .internalError,
                    message: "备份现行 config.json 失败，已中止应用：\(error.localizedDescription)",
                    status: currentStatus(),
                    steps: steps
                )
            }
        }

        let activePID = runningManagedPID()
        let wasRunning = activePID != nil

        // Atomically replace config.json (0600, root:wheel when root).
        do {
            try atomicInstallDataFile(from: candidateURL, to: config.configPath, mode: 0o600)
            steps.append("sync_config_atomic_swapped")
        } catch {
            return .failure(
                code: .internalError,
                message: "原子替换 config.json 失败：\(error.localizedDescription)",
                status: currentStatus(),
                steps: steps
            )
        }

        guard wasRunning else {
            return .success(
                message: "同步配置已校验并写入（核心未运行，下次启动生效）",
                status: currentStatus(),
                steps: steps
            )
        }

        // Restart managed core only when there is no external sing-box process conflict.
        let externalPIDs = try? processDetector.findExternalSingBoxPIDs(excludingManagedPID: activePID)
        guard let externalPIDs, externalPIDs.isEmpty else {
            return .success(
                message: "同步配置已校验并写入，检测到外部 sing-box 进程冲突，已跳过核心重启",
                status: currentStatus(),
                steps: steps
            )
        }

        // Prepare launch config for current takeover mode (derives systemProxy config if needed).
        let prepared: PreparedLaunchConfig
        do {
            prepared = try prepareConfig(for: takeoverMode)
            if takeoverMode == .systemProxy,
               fm.isExecutableFile(atPath: config.binaryPath.path),
               let derivedFailure = runConfigCheck(binaryURL: config.binaryPath, configArg: prepared.configArg) {
                throw NSError(
                    domain: "SingBoxHelper",
                    code: 1,
                    userInfo: [NSLocalizedDescriptionKey: Self.sanitizeDiagnosticOutput(derivedFailure)]
                )
            }
        } catch let prepError {
            if let backupURL {
                try? atomicInstallDataFile(from: backupURL, to: config.configPath, mode: 0o600)
                steps.append("sync_config_rolled_back:\(backupURL.lastPathComponent)")
                return .failure(
                    code: .startupFailedRolledBack,
                    message: "派生运行配置校验失败（\(Self.sanitizeDiagnosticOutput(prepError.localizedDescription))），已自动回滚至原配置并保持当前核心运行。",
                    status: currentStatus(),
                    steps: steps
                )
            }
            return .failure(
                code: .startupFailed,
                message: "派生运行配置校验失败：\(Self.sanitizeDiagnosticOutput(prepError.localizedDescription))",
                status: currentStatus(),
                steps: steps
            )
        }

        // Stop old child, launch with new config, verify health grace window; rollback on failure.
        dnsGeneration += 1
        managedProcess?.terminationHandler = nil
        await terminateManagedChild()
        if takeoverMode == .tun {
            try? systemProxyManager.disableAll()
        }

        do {
            try await launchManagedChild(graceSeconds: config.healthGraceSeconds, configArg: prepared.configArg)
            if takeoverMode == .systemProxy, let inbound = prepared.inbound {
                try systemProxyManager.enableLoopbackProxy(
                    host: inbound.host,
                    port: inbound.port,
                    bypassDomains: NetworkSetupSystemProxyManager.defaultBypassDomains
                )
            }
            if takeoverMode == .tun {
                if let step = adoptTunDNSIfNeeded() { steps.append(step) }
            }
            intentionallyStopped = false
            steps.append("sync_core_restarted_healthy")
            return .success(
                message: "同步配置已校验并生效，sing-box 核心已平滑重启",
                status: currentStatus(),
                steps: steps
            )
        } catch let startError {
            steps.append("sync_restart_failed_triggering_rollback")
            try? systemProxyManager.disableAll()
            dnsGeneration += 1
            managedProcess?.terminationHandler = nil
            await terminateManagedChild()

            if let backupURL {
                do {
                    try atomicInstallDataFile(from: backupURL, to: config.configPath, mode: 0o600)
                    steps.append("sync_config_rolled_back:\(backupURL.lastPathComponent)")

                    let rollbackPrepared = try? prepareConfig(for: takeoverMode)
                    try await launchManagedChild(
                        graceSeconds: min(0.5, config.healthGraceSeconds),
                        configArg: rollbackPrepared?.configArg
                    )
                    if takeoverMode == .systemProxy, let inbound = rollbackPrepared?.inbound {
                        try? systemProxyManager.enableLoopbackProxy(
                            host: inbound.host,
                            port: inbound.port,
                            bypassDomains: NetworkSetupSystemProxyManager.defaultBypassDomains
                        )
                    }
                    if takeoverMode == .tun {
                        if let step = adoptTunDNSIfNeeded() { steps.append(step) }
                    }
                    intentionallyStopped = false
                    steps.append("rollback_old_core_restarted")
                    return .failure(
                        code: .startupFailedRolledBack,
                        message: "应用同步配置后核心启动健康检查失败（\(Self.sanitizeDiagnosticOutput(startError.localizedDescription))），已自动回滚至备份配置并恢复运行。",
                        status: currentStatus(),
                        steps: steps
                    )
                } catch let rollbackError {
                    try? systemProxyManager.disableAll()
                    _ = restoreTunDNSIfAdopted()
                    return .failure(
                        code: .startupFailedRolledBack,
                        message: "应用同步配置后核心启动失败，已回滚配置文件但恢复核心异常：\(Self.sanitizeDiagnosticOutput(rollbackError.localizedDescription))",
                        status: currentStatus(),
                        steps: steps
                    )
                }
            }

            try? systemProxyManager.disableAll()
            _ = restoreTunDNSIfAdopted()
            return .failure(
                code: .startupFailed,
                message: "应用同步配置后核心启动失败且无旧配置备份可回滚：\(Self.sanitizeDiagnosticOutput(startError.localizedDescription))",
                status: currentStatus(),
                steps: steps
            )
        }
    }

    // MARK: - Config Sync Path, File & Backup Internals

    private static func userGID(forUID uid: uid_t) -> gid_t {
        var pwd = passwd()
        var result: UnsafeMutablePointer<passwd>?
        let bufSize = 4096
        let buf = UnsafeMutablePointer<Int8>.allocate(capacity: bufSize)
        defer { buf.deallocate() }
        if Darwin.getpwuid_r(uid, &pwd, buf, bufSize, &result) == 0, let result {
            return result.pointee.pw_gid
        }
        return getgid()
    }

    private static func verifyNoSymlinksInDirectoryChain(_ rawPath: String, allowMissingTail: Bool) throws {
        let parts = rawPath.split(separator: "/").map(String.init)
        guard !parts.isEmpty else {
            throw StagedConfigPathError.unsafePath("无效目录路径")
        }
        var current = ""
        for part in parts {
            current += "/\(part)"
            if macOSSystemRootSymlinks.contains(current) {
                continue
            }
            var st = stat()
            let res = Darwin.lstat(current, &st)
            if res == 0 {
                let fileType = st.st_mode & S_IFMT
                if fileType == S_IFLNK {
                    throw StagedConfigPathError.symlinkRejected(part)
                }
                if fileType != S_IFDIR {
                    throw StagedConfigPathError.unsafePath("路径中间节点不是目录：\(part)")
                }
            } else {
                let err = errno
                if err == ENOENT {
                    if allowMissingTail {
                        return
                    }
                    throw StagedConfigPathError.unsafePath("目录不存在：\(part)")
                }
                throw StagedConfigPathError.unsafePath(String(cString: strerror(err)))
            }
        }
    }

    private static func canonicalizePathResolvingExistingPrefix(_ url: URL) -> URL {
        let fm = FileManager.default
        var probe = url.standardizedFileURL
        var trailing: [String] = []
        while !fm.fileExists(atPath: probe.path) && probe.path != "/" {
            trailing.append(probe.lastPathComponent)
            probe = probe.deletingLastPathComponent()
        }
        var resolved = probe.resolvingSymlinksInPath().standardizedFileURL
        for component in trailing.reversed() {
            resolved.appendPathComponent(component, isDirectory: false)
        }
        return resolved.standardizedFileURL
    }

    private func ensureSyncStagingDirectoryExists(at dirURL: URL) throws {
        let fm = FileManager.default
        let gid = Self.userGID(forUID: config.allowedUID)
        var toCreate: [URL] = []
        var probe = dirURL.standardizedFileURL
        while !fm.fileExists(atPath: probe.path) && probe.path != "/" {
            toCreate.append(probe)
            probe = probe.deletingLastPathComponent()
        }
        for dir in toCreate.reversed() {
            try fm.createDirectory(at: dir, withIntermediateDirectories: false)
            if geteuid() == 0 {
                if Darwin.chown(dir.path, config.allowedUID, gid) != 0 {
                    throw NSError(
                        domain: "SingBoxHelper",
                        code: Int(errno),
                        userInfo: [NSLocalizedDescriptionKey: "chown SyncStaging 目录失败：\(String(cString: strerror(errno)))"]
                    )
                }
            }
        }

        var st = stat()
        guard Darwin.lstat(dirURL.path, &st) == 0,
              (st.st_mode & S_IFMT) == S_IFDIR else {
            throw StagedConfigPathError.symlinkRejected(dirURL.lastPathComponent)
        }
        if geteuid() == 0 {
            if Darwin.chown(dirURL.path, config.allowedUID, gid) != 0 {
                throw NSError(
                    domain: "SingBoxHelper",
                    code: Int(errno),
                    userInfo: [NSLocalizedDescriptionKey: "chown SyncStaging 目录失败：\(String(cString: strerror(errno)))"]
                )
            }
        }
        if Darwin.chmod(dirURL.path, 0o700) != 0 {
            throw NSError(
                domain: "SingBoxHelper",
                code: Int(errno),
                userInfo: [NSLocalizedDescriptionKey: "chmod SyncStaging 0700 失败：\(String(cString: strerror(errno)))"]
            )
        }
    }

    private func atomicWriteExportFile(data: Data, to destinationURL: URL) throws {
        let parentDir = destinationURL.deletingLastPathComponent()
        let tempURL = parentDir.appendingPathComponent(".export-\(UUID().uuidString).tmp")
        let fd = Darwin.open(tempURL.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard fd >= 0 else {
            throw NSError(
                domain: "SingBoxHelper",
                code: Int(errno),
                userInfo: [NSLocalizedDescriptionKey: "创建导出临时文件失败：\(String(cString: strerror(errno)))"]
            )
        }
        var closed = false
        defer {
            if !closed { _ = Darwin.close(fd) }
        }

        do {
            try Self.writeAllBytes(data, toFD: fd)
            if Darwin.fchmod(fd, 0o600) != 0 {
                throw NSError(
                    domain: "SingBoxHelper",
                    code: Int(errno),
                    userInfo: [NSLocalizedDescriptionKey: "设置导出文件权限 0600 失败：\(String(cString: strerror(errno)))"]
                )
            }
            if geteuid() == 0 {
                let gid = Self.userGID(forUID: config.allowedUID)
                if Darwin.fchown(fd, config.allowedUID, gid) != 0 {
                    throw NSError(
                        domain: "SingBoxHelper",
                        code: Int(errno),
                        userInfo: [NSLocalizedDescriptionKey: "设置导出文件属主失败：\(String(cString: strerror(errno)))"]
                    )
                }
            }
            _ = Darwin.close(fd)
            closed = true

            var st = stat()
            if Darwin.lstat(destinationURL.path, &st) == 0 {
                let fileType = st.st_mode & S_IFMT
                if fileType == S_IFLNK {
                    throw StagedConfigPathError.symlinkRejected(destinationURL.lastPathComponent)
                }
                if fileType != S_IFREG {
                    throw StagedConfigPathError.notRegularFile(destinationURL.lastPathComponent)
                }
            }

            if Darwin.rename(tempURL.path, destinationURL.path) != 0 {
                throw NSError(
                    domain: "SingBoxHelper",
                    code: Int(errno),
                    userInfo: [NSLocalizedDescriptionKey: "原子落盘导出文件失败：\(String(cString: strerror(errno)))"]
                )
            }
        } catch {
            if !closed {
                _ = Darwin.close(fd)
                closed = true
            }
            _ = Darwin.unlink(tempURL.path)
            throw error
        }
    }

    private static func writePrivateFileNoFollow(data: Data, to url: URL, mode: mode_t) throws {
        let fd = Darwin.open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, mode)
        guard fd >= 0 else {
            throw NSError(
                domain: "SingBoxHelper",
                code: Int(errno),
                userInfo: [NSLocalizedDescriptionKey: "创建私有暂存文件失败：\(String(cString: strerror(errno)))"]
            )
        }
        var closed = false
        defer {
            if !closed { _ = Darwin.close(fd) }
        }
        do {
            try writeAllBytes(data, toFD: fd)
            if Darwin.fchmod(fd, mode) != 0 {
                throw NSError(
                    domain: "SingBoxHelper",
                    code: Int(errno),
                    userInfo: [NSLocalizedDescriptionKey: "设置文件权限失败：\(String(cString: strerror(errno)))"]
                )
            }
            if geteuid() == 0, Darwin.fchown(fd, 0, 0) != 0 {
                throw NSError(
                    domain: "SingBoxHelper",
                    code: Int(errno),
                    userInfo: [NSLocalizedDescriptionKey: "设置文件 root 属主失败：\(String(cString: strerror(errno)))"]
                )
            }
            _ = Darwin.close(fd)
            closed = true
        } catch {
            if !closed {
                _ = Darwin.close(fd)
                closed = true
            }
            _ = Darwin.unlink(url.path)
            throw error
        }
    }

    private static func writeAllBytes(_ data: Data, toFD fd: Int32) throws {
        try data.withUnsafeBytes { rawBuffer in
            guard let base = rawBuffer.baseAddress else { return }
            var offset = 0
            while offset < rawBuffer.count {
                let written = Darwin.write(fd, base.advanced(by: offset), rawBuffer.count - offset)
                if written < 0 {
                    if errno == EINTR { continue }
                    throw NSError(
                        domain: "SingBoxHelper",
                        code: Int(errno),
                        userInfo: [NSLocalizedDescriptionKey: "写入文件失败：\(String(cString: strerror(errno)))"]
                    )
                }
                offset += written
            }
        }
    }

    private static func readStagedRegularFile(at url: URL) throws -> Data {
        let fd = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW)
        guard fd >= 0 else {
            let err = errno
            if err == ELOOP {
                throw StagedConfigPathError.symlinkRejected(url.lastPathComponent)
            }
            if err == ENOENT {
                throw StagedConfigPathError.notRegularFile("文件不存在")
            }
            throw StagedConfigPathError.unsafePath(String(cString: strerror(err)))
        }
        defer { _ = Darwin.close(fd) }

        var st = stat()
        guard Darwin.fstat(fd, &st) == 0 else {
            throw StagedConfigPathError.unsafePath(String(cString: strerror(errno)))
        }
        guard (st.st_mode & S_IFMT) == S_IFREG else {
            throw StagedConfigPathError.notRegularFile(url.lastPathComponent)
        }
        let expectedSize = Int64(st.st_size)
        guard expectedSize >= 1 && expectedSize <= maxStagedConfigBytes else {
            throw StagedConfigPathError.invalidSize(expectedSize)
        }

        var data = Data()
        data.reserveCapacity(Int(expectedSize))
        var buffer = [UInt8](repeating: 0, count: 65_536)
        while true {
            let count = Darwin.read(fd, &buffer, buffer.count)
            if count < 0 {
                if errno == EINTR { continue }
                throw StagedConfigPathError.unsafePath(String(cString: strerror(errno)))
            }
            if count == 0 { break }
            if Int64(data.count + count) > maxStagedConfigBytes {
                throw StagedConfigPathError.invalidSize(Int64(data.count + count))
            }
            data.append(contentsOf: buffer[0..<count])
        }
        guard !data.isEmpty else {
            throw StagedConfigPathError.invalidSize(0)
        }
        return data
    }

    private func createSyncConfigBackup() throws -> URL {
        let fm = FileManager.default
        try fm.createDirectory(at: config.backupsDir, withIntermediateDirectories: true)
        if geteuid() == 0 {
            _ = Darwin.chown(config.backupsDir.path, 0, 0)
        }
        let backupName = "config.json.sync-backup-\(timestampString())-\(UUID().uuidString)"
        let backupURL = config.backupsDir.appendingPathComponent(backupName)
        let existingData = try Data(contentsOf: config.configPath)
        try Self.writePrivateFileNoFollow(data: existingData, to: backupURL, mode: 0o600)
        pruneOldSyncConfigBackups(keeping: Self.maxSyncConfigBackups)
        return backupURL
    }

    private func pruneOldSyncConfigBackups(keeping limit: Int) {
        let fm = FileManager.default
        guard limit > 0,
              let items = try? fm.contentsOfDirectory(
                  at: config.backupsDir,
                  includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
                  options: [.skipsHiddenFiles]
              ) else {
            return
        }
        let backups = items.filter { url in
            guard url.lastPathComponent.hasPrefix("config.json.sync-backup-") else { return false }
            let vals = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            return vals?.isRegularFile == true && vals?.isSymbolicLink != true
        }.sorted { lhs, rhs in
            lhs.lastPathComponent > rhs.lastPathComponent
        }
        if backups.count > limit {
            for stale in backups.dropFirst(limit) {
                try? fm.removeItem(at: stale)
            }
        }
    }

    /// Truncates and scrubs potential secret/password/token patterns from diagnostic output
    /// before returning it over the helper wire protocol.
    private static func sanitizeDiagnosticOutput(_ raw: String, maxChars: Int = 800) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let patterns = [
            #"(?i)("(?:secret|password|passphrase|token|uuid|private_key|auth)"\s*:\s*)"[^"]*""#,
            #"(?i)((?:authorization|secret|password|token)\s*[:=]\s*)[^\s,;\"']+"#
        ]
        for (idx, pattern) in patterns.enumerated() {
            if let regex = try? NSRegularExpression(pattern: pattern) {
                let template = idx == 0 ? "$1\"[REDACTED]\"" : "$1[REDACTED]"
                let range = NSRange(text.startIndex..<text.endIndex, in: text)
                text = regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: template)
            }
        }
        if text.count > maxChars {
            text = String(text.prefix(maxChars)) + "…"
        }
        return text
    }

    // MARK: - App Self-Update (install-app-update)

    public func installAppUpdate(stagedAppPath: String?, expectedVersion: String?) async -> HelperResponse {
        let fm = FileManager.default
        var steps: [String] = []

        let trimmedPath = (stagedAppPath ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedVersion = (expectedVersion ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedPath.isEmpty, !trimmedVersion.isEmpty else {
            return .failure(
                code: .invalidArgument,
                message: "install-app-update 缺少 stagedAppPath 或 expectedVersion",
                status: currentStatus()
            )
        }

        // 1. Resolve the allowed UID's home directory and validate the staged app location strictly.
        let homeDir = Self.homeDirectory(forUID: config.allowedUID)
        let stagedAppURL: URL
        do {
            stagedAppURL = try Self.validateStagedAppLocation(stagedAppPath: trimmedPath, homeDirectory: homeDir)
        } catch {
            return .failure(
                code: .stagedAppRejected,
                message: error.localizedDescription,
                status: currentStatus()
            )
        }

        // 2. Validate bundle identity + version equality + strictly-newer-than-installed (pure, testable).
        let currentAppURL = URL(fileURLWithPath: "/Applications/SingBoxMenuBar.app", isDirectory: true)
        do {
            _ = try Self.validateStagedAppBundle(
                stagedAppURL: stagedAppURL,
                expectedVersion: trimmedVersion,
                currentAppURL: currentAppURL
            )
        } catch {
            return .failure(code: .stagedAppRejected, message: error.localizedDescription, status: currentStatus())
        }

        // 2b. Verify code signature.
        let codesignCheck = try? ProcessRunner.run(
            executable: "/usr/bin/codesign",
            arguments: ["--verify", "--deep", "--strict", stagedAppURL.path]
        )
        guard codesignCheck?.exitCode == 0 else {
            return .failure(
                code: .stagedAppRejected,
                message: "暂存应用代码签名校验失败：\(codesignCheck?.truncatedCombinedOutput() ?? "无法执行 codesign")",
                status: currentStatus()
            )
        }

        // 4. Determine whether the bundled helper differs from the installed one.
        let newHelperURL = stagedAppURL.appendingPathComponent("Contents/MacOS/SingBoxHelper")
        guard fm.isExecutableFile(atPath: newHelperURL.path) else {
            return .failure(
                code: .stagedAppRejected,
                message: "暂存应用缺少可执行 SingBoxHelper",
                status: currentStatus()
            )
        }
        let installedHelperURL = URL(fileURLWithPath: HelperConstants.installedHelperPath)
        let helperChanged: Bool
        if let newHelperHash = sha256OfFile(at: newHelperURL) {
            helperChanged = sha256OfFile(at: installedHelperURL) != newHelperHash
        } else {
            helperChanged = true
        }

        // 5. Stop the managed core before replacing the app: the new app relaunches and
        //    the helper may restart (orphaning the child), and the App may be replaced
        //    underneath a running core. wasCoreRunning lets the new App resume it.
        let wasCoreRunning = runningManagedPID() != nil
        // TUN DNS continuity across the helper restart: restore now; the new
        // app/helper re-adopts on TUN start (resume flow). Never leave the
        // machine pointing at 223.5.5.5 with no core/helper managing it.
        if takeoverMode == .tun {
            _ = restoreTunDNSIfAdopted()
        }
        if wasCoreRunning {
            dnsGeneration += 1
            managedProcess?.terminationHandler = nil
            await terminateManagedChild()
            try? systemProxyManager.disableAll()
            guard runningManagedPID() == nil else {
                return .failure(
                    code: .appUpdateFailed,
                    message: "停止核心失败，已中止应用更新",
                    status: currentStatus(),
                    steps: steps,
                    wasCoreRunning: wasCoreRunning
                )
            }
            steps.append("core_stopped_for_app_update")
        }

        // 6. Backup current app (keep exactly 1 previous copy).
        let appBackupsDir = URL(fileURLWithPath: "/Library/Application Support/sing-box-menubar/app-backups", isDirectory: true)
        let backupAppURL = appBackupsDir.appendingPathComponent("SingBoxMenuBar-previous.app", isDirectory: true)
        var didBackupApp = false
        do {
            try fm.createDirectory(at: appBackupsDir, withIntermediateDirectories: true)
            if geteuid() == 0 {
                _ = Darwin.chown(appBackupsDir.path, 0, 0)
            }
            _ = Darwin.chmod(appBackupsDir.path, 0o700)
            if fm.fileExists(atPath: currentAppURL.path) {
                if fm.fileExists(atPath: backupAppURL.path) {
                    try fm.removeItem(at: backupAppURL)
                }
                try dittoCopyRootOwned(from: currentAppURL, to: backupAppURL)
                didBackupApp = true
                steps.append("app_backed_up")
            }
        } catch {
            return .failure(
                code: .appUpdateFailed,
                message: "备份当前应用失败：\(error.localizedDescription)",
                status: currentStatus(),
                steps: steps,
                wasCoreRunning: wasCoreRunning
            )
        }

        // 7. Stage new app into /Applications/.SingBoxMenuBar.app.staging (root:wheel 0755, xattr cleared).
        let stagingAppURL = URL(fileURLWithPath: "/Applications/.SingBoxMenuBar.app.staging", isDirectory: true)
        do {
            if fm.fileExists(atPath: stagingAppURL.path) {
                try fm.removeItem(at: stagingAppURL)
            }
            try dittoCopyRootOwned(from: stagedAppURL, to: stagingAppURL)
        } catch {
            if didBackupApp {
                _ = try? restoreAppFromBackup(backupAppURL, to: currentAppURL)
            }
            return .failure(
                code: .appUpdateFailed,
                message: "暂存新应用到 /Applications 失败：\(error.localizedDescription)",
                status: currentStatus(),
                steps: steps,
                wasCoreRunning: wasCoreRunning
            )
        }

        // 8. Atomically swap the new app into place; rollback from backup on failure.
        do {
            try atomicSwapApp(newAppURL: stagingAppURL, currentAppURL: currentAppURL)
            steps.append("app_swapped")
        } catch {
            if didBackupApp {
                _ = try? restoreAppFromBackup(backupAppURL, to: currentAppURL)
            }
            return .failure(
                code: .appUpdateFailed,
                message: "原子替换应用失败：\(error.localizedDescription)",
                status: currentStatus(),
                steps: steps,
                wasCoreRunning: wasCoreRunning
            )
        }

        // 9. Replace the helper binary only when it changed; back up the old helper first.
        var helperBackupURL: URL?
        if helperChanged {
            do {
                let backupHelperURL = installedHelperURL.deletingLastPathComponent()
                    .appendingPathComponent("SingBoxHelper.previous")
                if fm.fileExists(atPath: installedHelperURL.path) {
                    if fm.fileExists(atPath: backupHelperURL.path) {
                        try fm.removeItem(at: backupHelperURL)
                    }
                    try dittoCopyRootOwned(from: installedHelperURL, to: backupHelperURL)
                    helperBackupURL = backupHelperURL
                }
                try installHelperBinary(from: newHelperURL)
                steps.append("helper_installed")
            } catch {
                if didBackupApp {
                    _ = try? restoreAppFromBackup(backupAppURL, to: currentAppURL)
                }
                if let helperBackupURL, fm.fileExists(atPath: helperBackupURL.path) {
                    _ = try? installHelperBinary(from: helperBackupURL)
                }
                return .failure(
                    code: .appUpdateFailed,
                    message: "安装新守护服务失败：\(error.localizedDescription)",
                    status: currentStatus(),
                    steps: steps,
                    wasCoreRunning: wasCoreRunning
                )
            }
        }

        // 9b. Best-effort cleanup of the staged app (and its per-attempt session
        //     directory) now that the install committed; failure is non-fatal.
        AppUpdateService.removeStagedSession(at: stagedAppURL)

        // 10. Schedule a delayed daemon restart AFTER the response is written (never block the reply).
        if helperChanged {
            scheduleDelayedDaemonRestart()
            steps.append("daemon_restart_scheduled")
        }

        return .success(
            message: helperChanged
                ? "应用已更新，守护服务将自动重启"
                : "应用已更新（守护服务无变化）",
            status: currentStatus(),
            steps: steps,
            helperRestarted: helperChanged,
            wasCoreRunning: wasCoreRunning
        )
    }

    // MARK: - App Update Pure Validation Helpers (unit-testable)

    public static func homeDirectory(forUID uid: uid_t) -> String {
        var pwd = passwd()
        var result: UnsafeMutablePointer<passwd>?
        let bufSize = 4096
        let buf = UnsafeMutablePointer<Int8>.allocate(capacity: bufSize)
        defer { buf.deallocate() }
        if Darwin.getpwuid_r(uid, &pwd, buf, bufSize, &result) == 0, let result {
            return String(cString: result.pointee.pw_dir)
        }
        return NSHomeDirectory()
    }

    public static func validateStagedAppLocation(stagedAppPath: String, homeDirectory: String) throws -> URL {
        let fm = FileManager.default
        let trimmed = stagedAppPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw StagedAppPathError.unsafePath("空路径")
        }
        if trimmed.contains("\0") || trimmed.split(separator: "/").contains("..") {
            throw StagedAppPathError.unsafePath(trimmed)
        }

        let stagedRoot = URL(fileURLWithPath: homeDirectory, isDirectory: true)
            .appendingPathComponent("Library/Application Support/SingBoxMenuBar/Updates/Staged", isDirectory: true)
        let canonicalRoot = stagedRoot.resolvingSymlinksInPath().standardizedFileURL
        let rootPrefix = canonicalRoot.path.hasSuffix("/") ? canonicalRoot.path : canonicalRoot.path + "/"

        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: trimmed, isDirectory: &isDir), isDir.boolValue else {
            throw StagedAppPathError.notDirectory(trimmed)
        }
        let canonicalTarget = URL(fileURLWithPath: trimmed).resolvingSymlinksInPath().standardizedFileURL
        guard canonicalTarget.path.hasPrefix(rootPrefix), canonicalTarget.path != canonicalRoot.path else {
            throw StagedAppPathError.unsafePath(trimmed)
        }
        guard canonicalTarget.lastPathComponent == "SingBoxMenuBar.app" else {
            throw StagedAppPathError.unsafePath("非 SingBoxMenuBar.app：\(canonicalTarget.lastPathComponent)")
        }
        return canonicalTarget
    }

    public static func bundleInfo(atAppURL appURL: URL) throws -> (identifier: String, shortVersion: String, buildVersion: String) {
        // Parse Contents/Info.plist directly instead of Bundle(path:).
        //
        // This daemon is long-lived, and Foundation caches a bundle's info
        // dictionary by path for the whole process lifetime: after the first
        // successful update staged 0.4.1 at Staged/SingBoxMenuBar.app, a second
        // update replacing that same path with 0.4.2 still read "0.4.1" here and
        // was rejected with "暂存应用版本不符（期望 0.4.2，实际 0.4.1），已拒绝".
        // PropertyListSerialization always reflects the current on-disk plist.
        guard let info = AppUpdateService.readBundleInfo(atAppURL: appURL) else {
            throw StagedAppPathError.bundleInfoMissing(appURL.path)
        }
        return (info.identifier, info.shortVersion, info.buildVersion)
    }

    /// Pure validation of a staged app bundle: bundle id must match the app, short version must equal
    /// `expectedVersion`, and it must be strictly newer than `currentAppURL` when one is installed.
    public static func validateStagedAppBundle(
        stagedAppURL: URL,
        expectedVersion: String,
        currentAppURL: URL?
    ) throws -> (identifier: String, shortVersion: String, buildVersion: String) {
        let info = try bundleInfo(atAppURL: stagedAppURL)
        guard info.identifier == AppUpdateService.bundleIdentifier else {
            throw StagedAppPathError.bundleIdentifierMismatch(info.identifier)
        }
        guard info.shortVersion == expectedVersion else {
            throw StagedAppPathError.bundleVersionMismatch(expected: expectedVersion, actual: info.shortVersion)
        }
        if let currentAppURL,
           FileManager.default.fileExists(atPath: currentAppURL.path),
           let currentInfo = try? bundleInfo(atAppURL: currentAppURL) {
            guard isStrictlyNewerVersion(
                info.shortVersion,
                newBuildVersion: info.buildVersion,
                than: currentInfo.shortVersion,
                currentBuildVersion: currentInfo.buildVersion
            ) else {
                throw StagedAppPathError.versionNotNewer(current: currentInfo.shortVersion, target: info.shortVersion)
            }
        }
        return info
    }

    public static func isStrictlyNewerVersion(
        _ newShortVersion: String,
        newBuildVersion: String,
        than currentShortVersion: String,
        currentBuildVersion: String
    ) -> Bool {
        if let newSem = SemanticVersion(parsing: newShortVersion),
           let currentSem = SemanticVersion(parsing: currentShortVersion) {
            return newSem > currentSem
        }
        let newBuild = Int(newBuildVersion) ?? 0
        let currentBuild = Int(currentBuildVersion) ?? 0
        return newBuild > currentBuild
    }

    // MARK: - App Update Filesystem Internals

    private func sha256OfFile(at url: URL) -> String? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return GitHubCoreReleaseFetcher.sha256Hex(of: data)
    }

    private func dittoCopyRootOwned(from source: URL, to destination: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        if fm.fileExists(atPath: destination.path) {
            try fm.removeItem(at: destination)
        }
        let ditto = try ProcessRunner.run(executable: "/usr/bin/ditto", arguments: [source.path, destination.path])
        guard ditto.exitCode == 0 else {
            throw NSError(
                domain: "SingBoxHelper",
                code: Int(ditto.exitCode),
                userInfo: [NSLocalizedDescriptionKey: "ditto 失败：\(ditto.truncatedCombinedOutput())"]
            )
        }
        if geteuid() == 0 {
            let chown = try ProcessRunner.run(executable: "/usr/sbin/chown", arguments: ["-R", "root:wheel", destination.path])
            guard chown.exitCode == 0 else {
                throw NSError(
                    domain: "SingBoxHelper",
                    code: Int(chown.exitCode),
                    userInfo: [NSLocalizedDescriptionKey: "chown 失败：\(chown.truncatedCombinedOutput())"]
                )
            }
        }
        _ = try? ProcessRunner.run(executable: "/usr/bin/xattr", arguments: ["-cr", destination.path])
        if Darwin.chmod(destination.path, 0o755) != 0 {
            throw NSError(
                domain: "SingBoxHelper",
                code: Int(errno),
                userInfo: [NSLocalizedDescriptionKey: "chmod 失败：\(String(cString: strerror(errno)))"]
            )
        }
        let binariesDir = destination.appendingPathComponent("Contents/MacOS", isDirectory: true)
        if let items = try? fm.contentsOfDirectory(at: binariesDir, includingPropertiesForKeys: nil) {
            for item in items {
                _ = Darwin.chmod(item.path, 0o755)
            }
        }
    }

    private func installHelperBinary(from source: URL) throws {
        let fm = FileManager.default
        let destURL = URL(fileURLWithPath: HelperConstants.installedHelperPath)
        let parent = destURL.deletingLastPathComponent()
        try fm.createDirectory(at: parent, withIntermediateDirectories: true)
        let tempURL = parent.appendingPathComponent(".SingBoxHelper.new.\(UUID().uuidString)")
        if fm.fileExists(atPath: tempURL.path) { try fm.removeItem(at: tempURL) }

        let ditto = try ProcessRunner.run(executable: "/usr/bin/ditto", arguments: [source.path, tempURL.path])
        guard ditto.exitCode == 0 else {
            throw NSError(
                domain: "SingBoxHelper",
                code: Int(ditto.exitCode),
                userInfo: [NSLocalizedDescriptionKey: "ditto 失败：\(ditto.truncatedCombinedOutput())"]
            )
        }
        if geteuid() == 0 {
            let chown = try ProcessRunner.run(executable: "/usr/sbin/chown", arguments: ["root:wheel", tempURL.path])
            guard chown.exitCode == 0 else {
                try? fm.removeItem(at: tempURL)
                throw NSError(
                    domain: "SingBoxHelper",
                    code: Int(chown.exitCode),
                    userInfo: [NSLocalizedDescriptionKey: "chown 失败：\(chown.truncatedCombinedOutput())"]
                )
            }
        }
        _ = try? ProcessRunner.run(executable: "/usr/bin/xattr", arguments: ["-cr", tempURL.path])
        if Darwin.chmod(tempURL.path, 0o755) != 0 {
            try? fm.removeItem(at: tempURL)
            throw NSError(
                domain: "SingBoxHelper",
                code: Int(errno),
                userInfo: [NSLocalizedDescriptionKey: "chmod 失败：\(String(cString: strerror(errno)))"]
            )
        }
        let renameResult = Darwin.rename(tempURL.path, destURL.path)
        if renameResult != 0 {
            try? fm.removeItem(at: tempURL)
            throw NSError(
                domain: "SingBoxHelper",
                code: Int(errno),
                userInfo: [NSLocalizedDescriptionKey: "原子替换守护失败：\(String(cString: strerror(errno)))"]
            )
        }
    }

    private func restoreAppFromBackup(_ backup: URL, to destination: URL) throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: destination.path) {
            try fm.removeItem(at: destination)
        }
        try dittoCopyRootOwned(from: backup, to: destination)
    }

    private func atomicSwapApp(newAppURL: URL, currentAppURL: URL) throws {
        let fm = FileManager.default
        let parentDir = currentAppURL.deletingLastPathComponent()
        let newPath = newAppURL.path
        let currentPath = currentAppURL.path

        if fm.fileExists(atPath: currentPath) {
            let oldPath = parentDir.appendingPathComponent(".SingBoxMenuBar.app.old.\(UUID().uuidString)").path
            guard Darwin.rename(currentPath, oldPath) == 0 else {
                throw NSError(
                    domain: "SingBoxHelper",
                    code: Int(errno),
                    userInfo: [NSLocalizedDescriptionKey: "移出当前应用失败：\(String(cString: strerror(errno)))"]
                )
            }
            guard Darwin.rename(newPath, currentPath) == 0 else {
                _ = Darwin.rename(oldPath, currentPath)
                throw NSError(
                    domain: "SingBoxHelper",
                    code: Int(errno),
                    userInfo: [NSLocalizedDescriptionKey: "替换应用失败：\(String(cString: strerror(errno)))"]
                )
            }
            try? fm.removeItem(atPath: oldPath)
        } else {
            guard Darwin.rename(newPath, currentPath) == 0 else {
                throw NSError(
                    domain: "SingBoxHelper",
                    code: Int(errno),
                    userInfo: [NSLocalizedDescriptionKey: "安装应用失败：\(String(cString: strerror(errno)))"]
                )
            }
        }
    }

    private func scheduleDelayedDaemonRestart() {
        let script = "sleep 0.5; /bin/launchctl kickstart -k system/\(HelperConstants.launchDaemonLabel)"
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", script]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try? process.run()
    }

    // MARK: - Shutdown Hook

    public func shutdown() async {
        intentionallyStopped = true
        dnsGeneration += 1
        await terminateManagedChild()
        // Anti-blackhole guarantee: unconditionally disable macOS system proxies on daemon exit (SIGTERM/SIGINT).
        try? systemProxyManager.disableAll()
        _ = restoreTunDNSIfAdopted()
    }

    // MARK: - Cache DB Path Boundary Validation (P0-2)

    public static func resolveAndValidateCacheDBURL(configPath: URL, coreDir: URL) throws -> URL {
        let canonicalCoreDir = coreDir.resolvingSymlinksInPath().standardizedFileURL
        let corePrefix = canonicalCoreDir.path.hasSuffix("/")
            ? canonicalCoreDir.path
            : canonicalCoreDir.path + "/"

        var configuredPath: String?
        let fm = FileManager.default
        var isDir: ObjCBool = false
        let configJSONURL: URL
        if fm.fileExists(atPath: configPath.path, isDirectory: &isDir), isDir.boolValue {
            configJSONURL = configPath.appendingPathComponent("config.json")
        } else {
            configJSONURL = configPath
        }

        if let data = try? Data(contentsOf: configJSONURL),
           let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let experimental = root["experimental"] as? [String: Any],
           let cacheDict = experimental["cache_file"] as? [String: Any],
           let raw = cacheDict["path"] as? String {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                configuredPath = trimmed
            }
        }

        let candidateURL: URL
        if let configuredPath {
            if configuredPath.contains("\0") || configuredPath.split(separator: "/").contains("..") {
                throw CacheDBPathError.unsafePath(configuredPath)
            }
            if configuredPath.hasPrefix("/") {
                candidateURL = URL(fileURLWithPath: configuredPath).standardizedFileURL
            } else {
                candidateURL = canonicalCoreDir.appendingPathComponent(configuredPath).standardizedFileURL
            }
        } else {
            candidateURL = canonicalCoreDir.appendingPathComponent("cache.db").standardizedFileURL
        }

        // Verify target itself (via lstat without following symlink) is NOT a symlink or directory.
        try verifyCacheTargetIsRegularFileIfExists(at: candidateURL)

        // Verify parent directory realpath is inside (or equal to) coreDir.
        let parentDir = candidateURL.deletingLastPathComponent()
        let canonicalParent = parentDir.resolvingSymlinksInPath().standardizedFileURL
        guard canonicalParent.path == canonicalCoreDir.path || canonicalParent.path.hasPrefix(corePrefix) else {
            throw CacheDBPathError.unsafePath(candidateURL.path)
        }

        // Verify final symlink-resolved realpath is strictly inside coreDir and never equal to coreDir.
        let canonicalTarget = candidateURL.resolvingSymlinksInPath().standardizedFileURL
        guard canonicalTarget.path.hasPrefix(corePrefix), canonicalTarget.path != canonicalCoreDir.path else {
            throw CacheDBPathError.unsafePath(candidateURL.path)
        }

        return canonicalTarget
    }

    public static func verifyCacheTargetIsRegularFileIfExists(at url: URL) throws {
        var st = stat()
        let res = Darwin.lstat(url.path, &st)
        if res != 0 {
            if errno == ENOENT { return }
            throw CacheDBPathError.unsafePath("\(url.path): \(String(cString: strerror(errno)))")
        }
        let fileType = st.st_mode & S_IFMT
        if fileType == S_IFLNK {
            throw CacheDBPathError.notRegularFile("符号链接 \(url.path)")
        }
        if fileType == S_IFDIR {
            throw CacheDBPathError.notRegularFile("目录 \(url.path)")
        }
        if fileType != S_IFREG {
            throw CacheDBPathError.notRegularFile("非常规文件 \(url.path)")
        }
    }

    private static func removeCacheAndCompanions(at cacheURL: URL) throws {
        let fm = FileManager.default
        for suffix in ["", "-wal", "-shm", "-journal"] {
            let candidate = URL(fileURLWithPath: cacheURL.path + suffix)
            try verifyCacheTargetIsRegularFileIfExists(at: candidate)
            if fm.fileExists(atPath: candidate.path) {
                try fm.removeItem(at: candidate)
            }
        }
    }

    private func resolveCacheDBURL() throws -> URL {
        let resolvedConfig = resolveConfigArgument()
        return try Self.resolveAndValidateCacheDBURL(
            configPath: URL(fileURLWithPath: resolvedConfig.path),
            coreDir: config.coreDir
        )
    }

    private func cacheDBModificationDate() -> Date? {
        guard let url = try? resolveCacheDBURL(),
              let attrs = try? FileManager.default.attributesOfItem(atPath: url.path) else {
            return nil
        }
        return attrs[.modificationDate] as? Date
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

    private struct PreparedLaunchConfig {
        let configArg: (flag: String, path: String)
        let inbound: DetectedProxyInbound?
    }

    private func prepareConfig(for mode: TakeoverMode) throws -> PreparedLaunchConfig {
        let sourceArg = resolveConfigArgument()
        if mode == .tun {
            return PreparedLaunchConfig(configArg: sourceArg, inbound: nil)
        }
        guard sourceArg.flag == "-c" else {
            throw TakeoverConfigError.directoryConfigUnsupportedForSystemProxy
        }
        let sourceURL = URL(fileURLWithPath: sourceArg.path)
        let sourceData: Data
        do {
            sourceData = try Data(contentsOf: sourceURL)
        } catch {
            throw TakeoverConfigError.configReadFailed(error.localizedDescription)
        }
        let (derivedData, inbound) = try TakeoverConfigDeriver.deriveSystemProxyConfig(from: sourceData)
        let derivedURL = try TakeoverConfigDeriver.writeDerivedRuntimeConfig(derivedData, coreDir: config.coreDir)
        return PreparedLaunchConfig(configArg: ("-c", derivedURL.path), inbound: inbound)
    }

    private func activeConfigArgForCurrentMode() -> (flag: String, path: String) {
        if takeoverMode == .systemProxy, let prepared = try? prepareConfig(for: .systemProxy) {
            return prepared.configArg
        }
        return resolveConfigArgument()
    }

    private func runConfigCheck(binaryURL: URL, configArg: (flag: String, path: String)? = nil) -> String? {
        let resolved = configArg ?? activeConfigArgForCurrentMode()
        do {
            let output = try ProcessRunner.run(
                executable: binaryURL.path,
                arguments: ["check", "-D", config.coreDir.path, resolved.flag, resolved.path],
                workingDirectory: config.coreDir
            )
            if output.exitCode == 0 {
                return nil
            }
            let detail = output.truncatedCombinedOutput()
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

    private func openCoreLogFileHandle() -> FileHandle? {
        let fm = FileManager.default
        let logDir = config.logFilePath.deletingLastPathComponent()
        try? fm.createDirectory(at: logDir, withIntermediateDirectories: true)
        if !fm.fileExists(atPath: config.logFilePath.path) {
            fm.createFile(atPath: config.logFilePath.path, contents: nil, attributes: [.posixPermissions: 0o640])
        }
        guard let handle = try? FileHandle(forWritingTo: config.logFilePath) else {
            return nil
        }
        _ = try? handle.seekToEnd()
        return handle
    }

    private func launchManagedChild(
        graceSeconds: TimeInterval,
        configArg: (flag: String, path: String)? = nil
    ) async throws {
        try FileManager.default.createDirectory(at: config.coreDir, withIntermediateDirectories: true)
        let resolved = configArg ?? activeConfigArgForCurrentMode()

        let process = Process()
        process.executableURL = config.binaryPath
        process.arguments = ["run", "-D", config.coreDir.path, resolved.flag, resolved.path]
        process.currentDirectoryURL = config.coreDir

        process.standardInput = FileHandle.nullDevice
        let logHandle = openCoreLogFileHandle()
        if let logHandle {
            process.standardOutput = logHandle
            process.standardError = logHandle
        } else {
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
        }

        try process.run()
        // Parent process can close its copy of the log descriptor immediately after spawn.
        try? logHandle?.close()
        managedProcess = process
        installCrashTerminationHandler(for: process)

        // Verify the child stays alive across the health grace window.
        let deadline = Date().addingTimeInterval(graceSeconds)
        while Date() < deadline {
            if !process.isRunning {
                let code = process.terminationStatus
                managedProcess = nil
                throw NSError(
                    domain: "SingBoxHelper",
                    code: Int(code),
                    userInfo: [NSLocalizedDescriptionKey: "sing-box 进程在启动健康窗口内提前退出（exit code \(code)，详情见 \(config.logFilePath.path)）"]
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
                userInfo: [NSLocalizedDescriptionKey: "sing-box 进程退出（exit code \(code)，详情见 \(config.logFilePath.path)）"]
            )
        }
    }

    private func installCrashTerminationHandler(for process: Process) {
        let generation = dnsGeneration
        let pid = process.processIdentifier
        process.terminationHandler = { [weak self] _ in
            Task { [weak self] in
                guard let self else { return }
                await self.handleManagedProcessTermination(pid: pid, generation: generation)
            }
        }
    }

    private func handleManagedProcessTermination(pid: Int32, generation: Int) async {
        // Intentional terminations bump the generation first; stale callbacks
        // (and the handler of an old, already-replaced process) are ignored —
        // DNS ownership belongs to the current run only.
        guard generation == dnsGeneration, !intentionallyStopped else { return }
        guard managedProcess?.processIdentifier == pid, managedProcess?.isRunning == false else { return }
        managedProcess = nil
        guard takeoverMode == .tun, tunDNSAdopted || tunDNSManager.hasBackup() else { return }
        fputs("[SingBoxHelper] 检测到 sing-box 核心异常退出（PID \(pid)），正在还原 TUN 托管 DNS\n", stderr)
        _ = restoreTunDNSIfAdopted()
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
        // P1-4: Set current modificationDate so filesystem mtime reflects backup creation time.
        try fm.setAttributes(
            [.posixPermissions: 0o755, .modificationDate: Date()],
            ofItemAtPath: dest.path
        )
        return dest
    }

    private func atomicInstallBinary(from sourceURL: URL, to destinationURL: URL) throws {
        try atomicInstallDataFile(from: sourceURL, to: destinationURL, mode: 0o755)
    }

    /// Atomically installs a binary or data file into `destinationURL` using sibling temp copy + chown(0:0) + chmod + rename.
    private func atomicInstallDataFile(from sourceURL: URL, to destinationURL: URL, mode: mode_t) throws {
        let fm = FileManager.default
        let parentDir = destinationURL.deletingLastPathComponent()
        try fm.createDirectory(at: parentDir, withIntermediateDirectories: true)

        let tempDest = parentDir.appendingPathComponent(".\(destinationURL.lastPathComponent).swap.\(UUID().uuidString)")
        if fm.fileExists(atPath: tempDest.path) {
            try fm.removeItem(at: tempDest)
        }
        try fm.copyItem(at: sourceURL, to: tempDest)

        // P0-1: When running as root, explicitly chown to root:wheel (0:0) and fail closed on error.
        if geteuid() == 0 {
            if Darwin.chown(tempDest.path, 0, 0) != 0 {
                let errMsg = String(cString: strerror(errno))
                try? fm.removeItem(at: tempDest)
                throw NSError(
                    domain: "SingBoxHelper",
                    code: Int(errno),
                    userInfo: [NSLocalizedDescriptionKey: "chown root:wheel 失败：\(errMsg)"]
                )
            }
        }

        if Darwin.chmod(tempDest.path, mode) != 0 {
            let errMsg = String(cString: strerror(errno))
            try? fm.removeItem(at: tempDest)
            throw NSError(
                domain: "SingBoxHelper",
                code: Int(errno),
                userInfo: [NSLocalizedDescriptionKey: "chmod 失败：\(errMsg)"]
            )
        }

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
        let embeddedTimestamp: String?
        let modifiedAt: Date
    }

    private func latestBackup() -> BackupBinaryEntry? {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(
            at: config.backupsDir,
            includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles]
        ) else {
            return nil
        }

        var entries: [BackupBinaryEntry] = []
        for url in items {
            let name = url.lastPathComponent
            guard name.hasPrefix("sing-box-") else { continue }
            let vals = try? url.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey, .isSymbolicLinkKey])
            guard vals?.isRegularFile == true, vals?.isSymbolicLink != true else { continue }
            let version = Self.extractVersionFromBackupFilename(name) ?? "unknown"
            let embeddedTS = Self.extractTimestampFromBackupFilename(name)
            entries.append(BackupBinaryEntry(
                url: url,
                version: version,
                embeddedTimestamp: embeddedTS,
                modifiedAt: vals?.contentModificationDate ?? .distantPast
            ))
        }

        // P1-4: Sort primarily by embedded yyyyMMdd-HHmmss(-SSS) filename timestamp (independent of filesystem mtime).
        return entries.sorted { lhs, rhs in
            switch (lhs.embeddedTimestamp, rhs.embeddedTimestamp) {
            case let (lTS?, rTS?) where lTS != rTS:
                return lTS > rTS
            case (.some, nil):
                return true
            case (nil, .some):
                return false
            default:
                if lhs.modifiedAt != rhs.modifiedAt {
                    return lhs.modifiedAt > rhs.modifiedAt
                }
                return lhs.url.lastPathComponent > rhs.url.lastPathComponent
            }
        }.first
    }

    public static func extractVersionFromBackupFilename(_ filename: String) -> String? {
        guard filename.hasPrefix("sing-box-") else { return nil }
        let remainder = String(filename.dropFirst("sing-box-".count))
        let parts = remainder.split(separator: "-")
        guard parts.count >= 3 else {
            return remainder.isEmpty ? nil : remainder
        }
        if let dateIdx = parts.lastIndex(where: { $0.count == 8 && $0.allSatisfy(\.isNumber) }), dateIdx > 0 {
            return parts[0..<dateIdx].joined(separator: "-")
        }
        return String(parts[0])
    }

    /// Extracts normalized sortable timestamp (`yyyyMMdd-HHmmss-SSS` or `yyyyMMdd-HHmmss-000`) from backup filename.
    public static func extractTimestampFromBackupFilename(_ filename: String) -> String? {
        guard filename.hasPrefix("sing-box-") else { return nil }
        let remainder = String(filename.dropFirst("sing-box-".count))
        let parts = remainder.split(separator: "-")
        guard let dateIdx = parts.lastIndex(where: { $0.count == 8 && $0.allSatisfy(\.isNumber) }),
              dateIdx + 1 < parts.count else {
            return nil
        }
        let datePart = String(parts[dateIdx])
        let timePart = String(parts[dateIdx + 1])
        guard timePart.count == 6, timePart.allSatisfy(\.isNumber) else {
            return nil
        }
        let millisPart: String
        if dateIdx + 2 < parts.count, parts[dateIdx + 2].count == 3, parts[dateIdx + 2].allSatisfy(\.isNumber) {
            millisPart = String(parts[dateIdx + 2])
        } else {
            millisPart = "000"
        }
        return "\(datePart)-\(timePart)-\(millisPart)"
    }

    private func timestampString() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone.current
        formatter.dateFormat = "yyyyMMdd-HHmmss-SSS"
        return formatter.string(from: Date())
    }
}

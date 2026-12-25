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

    public init(
        coreDir: URL = URL(fileURLWithPath: HelperConstants.defaultCoreDir, isDirectory: true),
        binaryPath: URL? = nil,
        backupsDir: URL? = nil,
        configPath: URL? = nil,
        logFilePath: URL? = nil,
        socketPath: String = HelperConstants.defaultSocketPath,
        allowedUID: uid_t = getuid(),
        healthGraceSeconds: TimeInterval = 2.0,
        stopTimeoutSeconds: TimeInterval = 5.0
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

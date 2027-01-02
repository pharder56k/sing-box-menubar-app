import CryptoKit
import Darwin
import Foundation
import Security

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

public protocol AppReleaseDigestFetching: Sendable {
    func officialDigest(version: String) async throws -> String
}

public struct GitHubAppReleaseDigestFetcher: AppReleaseDigestFetching {
    public init() {}

    public func officialDigest(version: String) async throws -> String {
        guard HelperRequest.isValidVersionTag(version) else { throw CloudSyncError.invalidData("invalid version") }
        let endpoint = URL(string: "https://api.github.com/repos/pharder56k/sing-box-menubar-app/releases/tags/v\(version)")!
        var request = URLRequest(url: endpoint)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("sing-box-menubar-helper/\(HelperConstants.helperVersion)", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
              let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              object["tag_name"] as? String == "v\(version)",
              object["draft"] as? Bool != true, object["prerelease"] as? Bool != true,
              let assets = object["assets"] as? [[String: Any]] else { throw CloudSyncError.invalidManifest }
        let expectedName = "SingBoxMenuBar-\(version).dmg"
        guard let asset = assets.first(where: { ($0["name"] as? String) == expectedName }) else {
            throw CloudSyncError.invalidManifest
        }
        let apiDigest = (asset["digest"] as? String).map { $0.lowercased().replacingOccurrences(of: "sha256:", with: "") }
        let checksumURL = URL(string: "https://github.com/pharder56k/sing-box-menubar-app/releases/download/v\(version)/\(expectedName).sha256")!
        var checksumRequest = URLRequest(url: checksumURL)
        checksumRequest.setValue("sing-box-menubar-helper/\(HelperConstants.helperVersion)", forHTTPHeaderField: "User-Agent")
        let (checksumData, checksumResponse) = try await URLSession.shared.data(for: checksumRequest)
        let checksumDigest: String? = {
            guard let response = checksumResponse as? HTTPURLResponse,
                  (200...299).contains(response.statusCode), let text = String(data: checksumData, encoding: .utf8) else { return nil }
            return text.split(whereSeparator: \.isWhitespace).first.map(String.init)?.lowercased()
        }()
        if let apiDigest, let checksumDigest, apiDigest != checksumDigest { throw CloudSyncError.hashMismatch(field: expectedName) }
        guard let digest = apiDigest ?? checksumDigest, digest.count == 64,
              digest.allSatisfy({ $0.isHexDigit }) else { throw CloudSyncError.invalidManifest }
        return digest
    }
}

public enum ProcessDetectionError: Error, LocalizedError, Sendable {
    case psFailed(String)

    public var errorDescription: String? {
        switch self {
        case .psFailed(let detail):
            return L10n.f("helper_daemon.ps_failed", detail)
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
            return L10n.f("helper_daemon.cache_unsafe_path", detail)
        case .notRegularFile(let detail):
            return L10n.f("helper_daemon.cache_not_regular", detail)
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
            return L10n.f("helper_daemon.staged_app_unsafe_path", detail)
        case .notDirectory(let detail):
            return L10n.f("helper_daemon.staged_app_not_dir", detail)
        case .bundleInfoMissing(let detail):
            return L10n.f("helper_daemon.staged_app_info_missing", detail)
        case .bundleIdentifierMismatch(let actual):
            return L10n.f("helper_daemon.staged_app_id_mismatch", AppUpdateService.bundleIdentifier, actual)
        case .bundleVersionMismatch(let expected, let actual):
            return L10n.f("helper_daemon.staged_app_version_mismatch", expected, actual)
        case .versionNotNewer(let current, let target):
            return L10n.f("helper_daemon.staged_app_not_newer", current, target)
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
            return L10n.f("helper_daemon.staged_config_unsafe_path", detail)
        case .symlinkRejected(let detail):
            return L10n.f("helper_daemon.staged_config_symlink", detail)
        case .notRegularFile(let detail):
            return L10n.f("helper_daemon.staged_config_not_regular", detail)
        case .invalidSize(let bytes):
            return L10n.f("helper_daemon.staged_config_invalid_size", bytes)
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
    private let appReleaseDigestFetcher: any AppReleaseDigestFetching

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
        systemProxyManager: (any SystemProxyManaging)? = nil,
        tunDNSManager: (any TunDNSManaging)? = nil,
        appReleaseDigestFetcher: any AppReleaseDigestFetching = GitHubAppReleaseDigestFetcher()
    ) {
        self.config = config
        self.releaseFetcher = releaseFetcher
        self.processDetector = processDetector
        self.systemProxyManager = systemProxyManager ?? NetworkSetupSystemProxyManager(coreDir: config.coreDir)
        self.appReleaseDigestFetcher = appReleaseDigestFetcher
        self.takeoverMode = TakeoverConfigDeriver.loadState(in: config.coreDir).takeoverMode
        try? self.systemProxyManager.recoverIfNeeded()
        Self.recoverInterruptedAppSwapIfNeeded()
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
            fputs("[SingBoxHelper] TUN DNS startup recovery: restored \(restored.restoredServices.count) interface(s), \(restored.failedServices.count) pending\n", stderr)
        } else if self.tunDNSManager.hasBackup() {
            // TUN mode but no core running at engine birth: same reasoning —
            // restore leaked DNS before anything else. Best-effort, logged.
            let restored = self.tunDNSManager.restore()
            fputs("[SingBoxHelper] TUN DNS startup recovery: restored \(restored.restoredServices.count) interface(s), \(restored.failedServices.count) pending (core stopped)\n", stderr)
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
            fputs("[SingBoxHelper] TUN DNS adoption failed (continuing core start): \(error.localizedDescription)\n", stderr)
            return nil
        }
    }

    /// Restore managed DNS exactly once per adoption. Safe to call anywhere.
    /// - Returns: a `steps` token to append, or nil.
    private func restoreTunDNSIfAdopted() -> String? {
        guard tunDNSAdopted || tunDNSManager.hasBackup() else { return nil }
        let result = tunDNSManager.restore()
        tunDNSAdopted = !result.isComplete || tunDNSManager.hasBackup()
        return result.restoredServices.isEmpty ? nil : "tun_dns_restored:\(result.restoredServices.joined(separator: ","))"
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
                    message: L10n.t("helper_daemon.busy"),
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
            case .setRuleSetUpdateInterval:
                guard let updateInterval = request.updateInterval else {
                    return .failure(
                        code: .invalidArgument,
                        message: HelperProtocolValidationError.invalidUpdateInterval("").localizedDescription,
                        status: currentStatus()
                    )
                }
                return await handleSetRuleSetUpdateInterval(updateInterval)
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
                    stagedDMGPath: request.stagedDMGPath,
                    expectedVersion: request.expectedVersion
                )
            case .exportConfig:
                return await handleExportConfig(stagedPath: request.stagedConfigPath)
            case .applyConfig:
                return await handleApplyConfig(
                    stagedPath: request.stagedConfigPath,
                    preserveLocalAPI: request.preserveLocalAPI ?? true
                )
            case .rotateAPISecret:
                return await handleRotateAPISecret()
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
                message: L10n.f("helper_daemon.external_conflict", pidList),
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
            return .success(message: L10n.f("helper_daemon.already_running", Int(existingPID)), status: currentStatus())
        }

        if let conflictResp = checkExternalConflicts(excludingManagedPID: nil) {
            return conflictResp
        }

        guard FileManager.default.isExecutableFile(atPath: config.binaryPath.path) else {
            return .failure(
                code: .binaryNotFound,
                message: L10n.f("helper_daemon.binary_not_found", config.binaryPath.path),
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
                message: L10n.f("helper_daemon.prepare_config_failed", error.localizedDescription),
                status: currentStatus()
            )
        }

        if let checkFailure = runConfigCheck(binaryURL: config.binaryPath, configArg: prepared.configArg) {
            return .failure(
                code: .configCheckFailed,
                message: L10n.f("helper_daemon.config_check_failed", checkFailure),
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
                        message: L10n.f("helper_daemon.start_proxy_failed_cleaned", error.localizedDescription),
                        status: currentStatus()
                    )
                }
            }
            if takeoverMode == .tun {
                _ = adoptTunDNSIfNeeded()
            }
            intentionallyStopped = false
            let msg = takeoverMode == .systemProxy
                ? L10n.t("helper_daemon.started_system_proxy")
                : L10n.t("helper_daemon.started_tun")
            return .success(message: msg, status: currentStatus())
        } catch {
            try? systemProxyManager.disableAll()
            _ = restoreTunDNSIfAdopted()
            return .failure(
                code: .startupFailed,
                message: L10n.f("helper_daemon.start_failed", error.localizedDescription),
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
        return .success(message: L10n.t("helper_daemon.stopped"), status: currentStatus())
    }

    public func restartCore() async -> HelperResponse {
        guard FileManager.default.isExecutableFile(atPath: config.binaryPath.path) else {
            return .failure(
                code: .binaryNotFound,
                message: L10n.f("helper_daemon.binary_not_found", config.binaryPath.path),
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
                message: L10n.f("helper_daemon.prepare_restart_config_failed", error.localizedDescription),
                status: currentStatus()
            )
        }

        // Red Line 2: validate config BEFORE stopping currently running core!
        if let checkFailure = runConfigCheck(binaryURL: config.binaryPath, configArg: prepared.configArg) {
            return .failure(
                code: .configCheckFailed,
                message: L10n.f("helper_daemon.restart_check_failed", checkFailure),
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
                        message: L10n.f("helper_daemon.restart_proxy_failed_cleaned", error.localizedDescription),
                        status: currentStatus()
                    )
                }
            }
            if takeoverMode == .tun {
                _ = adoptTunDNSIfNeeded()
            }
            intentionallyStopped = false
            return .success(message: L10n.t("helper_daemon.restarted"), status: currentStatus())
        } catch {
            try? systemProxyManager.disableAll()
            _ = restoreTunDNSIfAdopted()
            return .failure(
                code: .startupFailed,
                message: L10n.f("helper_daemon.restart_failed", error.localizedDescription),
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
                message: L10n.f("helper_daemon.binary_not_found", config.binaryPath.path),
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
                    message: L10n.f("helper_daemon.tun_source_check_failed", checkFailure),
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
                        message: L10n.f("helper_daemon.tun_switch_start_failed", error.localizedDescription),
                        status: currentStatus(),
                        steps: steps
                    )
                }
            }
            return .success(
                message: wasRunning ? L10n.t("helper_daemon.switched_tun_restarted") : L10n.t("helper_daemon.switched_tun_next_start"),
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
                message: L10n.f("helper_daemon.derive_proxy_config_failed", error.localizedDescription),
                status: currentStatus(),
                steps: steps
            )
        }

        // 2. Run `sing-box check -c <derivedConfig>` BEFORE stopping running core!
        if let checkFailure = runConfigCheck(binaryURL: config.binaryPath, configArg: prepared.configArg) {
            return .failure(
                code: .configCheckFailed,
                message: L10n.f("helper_daemon.derived_config_check_failed", checkFailure),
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
                message: L10n.f("helper_daemon.set_system_proxy_stopped", inbound.port),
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
                        message: L10n.f("helper_daemon.system_proxy_health_failed_rolled_back", startError.localizedDescription),
                        status: currentStatus(),
                        steps: steps
                    )
                }
            }
            return .failure(
                code: .startupFailed,
                message: L10n.f("helper_daemon.system_proxy_start_failed", startError.localizedDescription),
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
                message: L10n.f("helper_daemon.system_proxy_enable_rolled_back", proxyError.localizedDescription),
                status: currentStatus(),
                steps: steps
            )
        }

        takeoverMode = .systemProxy
        intentionallyStopped = false
        try? TakeoverConfigDeriver.saveState(HelperPersistentState(takeoverMode: .systemProxy), in: config.coreDir)
        return .success(
            message: L10n.f("helper_daemon.switched_system_proxy", inbound.host, inbound.port),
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
                        userInfo: [NSLocalizedDescriptionKey: L10n.t("helper_daemon.staging_chown_failed")]
                    )
                }
            }
            if Darwin.chmod(stagingRoot.path, 0o700) != 0 || Darwin.chmod(stagingDir.path, 0o700) != 0 {
                throw NSError(
                    domain: "SingBoxHelper",
                    code: Int(errno),
                    userInfo: [NSLocalizedDescriptionKey: L10n.t("helper_daemon.staging_chmod_failed")]
                )
            }
        } catch {
            return .failure(
                code: .internalError,
                message: L10n.f("helper_daemon.staging_create_failed", error.localizedDescription),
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
                message: L10n.f("helper_daemon.download_core_failed", error.localizedDescription),
                status: currentStatus(),
                steps: steps
            )
        }

        // Step 2: Verify staged binary is executable and parse its version.
        guard fm.isExecutableFile(atPath: staged.stagedBinaryURL.path),
              let stagedVersion = readBinaryVersion(at: staged.stagedBinaryURL) else {
            return .failure(
                code: .downloadFailed,
                message: L10n.t("helper_daemon.new_core_not_executable"),
                status: currentStatus(),
                steps: steps
            )
        }
        steps.append("step2_staged_verified:\(stagedVersion)")

        // Step 3 (pre-check): Run `<staged-new-sing-box> check` BEFORE creating redundant backup or stopping core!
        if let checkFailure = runConfigCheck(binaryURL: staged.stagedBinaryURL) {
            return .failure(
                code: .configCheckFailed,
                message: L10n.f("helper_daemon.new_core_check_failed", checkFailure),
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
                    message: L10n.f("helper_daemon.backup_old_core_failed", error.localizedDescription),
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
                message: L10n.f("helper_daemon.atomic_swap_core_failed", error.localizedDescription),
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
                message: L10n.f("helper_daemon.core_updated_verified", stagedVersion),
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
                        message: L10n.f("helper_daemon.new_core_health_failed_rolled_back", stagedVersion, startError.localizedDescription),
                        status: currentStatus(),
                        steps: steps
                    )
                } catch let rollbackError {
                    try? systemProxyManager.disableAll()
                    return .failure(
                        code: .internalError,
                        message: L10n.f("helper_daemon.new_core_failed_rollback_failed", rollbackError.localizedDescription),
                        status: currentStatus(),
                        steps: steps
                    )
                }
            }

            try? systemProxyManager.disableAll()
            return .failure(
                code: .startupFailed,
                message: L10n.f("helper_daemon.new_core_failed_no_backup", startError.localizedDescription),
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
                message: L10n.t("helper_daemon.no_backup_available"),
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
                message: L10n.f("helper_daemon.backup_check_failed", backup.version, checkFailure),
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
                message: L10n.f("helper_daemon.rollback_succeeded", backup.version),
                status: currentStatus(),
                steps: steps
            )
        } catch {
            try? systemProxyManager.disableAll()
            return .failure(
                code: .startupFailed,
                message: L10n.f("helper_daemon.rollback_start_failed", error.localizedDescription),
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
                message: L10n.f("helper_daemon.binary_not_found", config.binaryPath.path),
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
                message: L10n.f("helper_daemon.ruleset_check_failed", checkFailure),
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
                    message: L10n.f("helper_daemon.cache_backup_failed", error.localizedDescription),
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
                message: L10n.f("helper_daemon.cache_clear_failed", error.localizedDescription),
                status: currentStatus(),
                steps: steps
            )
        }

        do {
            try await launchManagedChild(graceSeconds: config.healthGraceSeconds)
            intentionallyStopped = false
            steps.append("core_restarted_ruleset_refresh_triggered")
            return .success(
                message: L10n.t("helper_daemon.ruleset_refreshed"),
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
                        message: L10n.f("helper_daemon.cache_clear_restart_failed_rolled_back", startError.localizedDescription),
                        status: currentStatus(),
                        steps: steps
                    )
                } catch let rollbackError {
                    try? systemProxyManager.disableAll()
                    return .failure(
                        code: .internalError,
                        message: L10n.f("helper_daemon.cache_clear_restart_and_restore_failed", startError.localizedDescription, rollbackError.localizedDescription),
                        status: currentStatus(),
                        steps: steps
                    )
                }
            }
            try? systemProxyManager.disableAll()
            return .failure(
                code: .startupFailed,
                message: L10n.f("helper_daemon.cache_clear_restart_failed", startError.localizedDescription),
                status: currentStatus(),
                steps: steps
            )
        }
    }

    // MARK: - Set Remote Rule-Set Update Interval (validate -> check -> backup -> atomic swap -> smooth reload/rollback)

    public func handleSetRuleSetUpdateInterval(_ interval: String) async -> HelperResponse {
        var steps: [String] = []
        let fm = FileManager.default

        // 1. Secondary strict interval validation
        guard RuleSetInspector.isValidUpdateInterval(interval) else {
            return .failure(
                code: .invalidArgument,
                message: HelperProtocolValidationError.invalidUpdateInterval(interval).localizedDescription,
                status: currentStatus(),
                steps: steps
            )
        }

        // 2. Verify config.json exists, parent chain has no symlinks, and target is a regular file (never symlink/dir)
        let parentDir = config.configPath.deletingLastPathComponent()
        do {
            try Self.verifyNoSymlinksInDirectoryChain(parentDir.path, allowMissingTail: false)
        } catch {
            return .failure(
                code: .invalidArgument,
                message: error.localizedDescription,
                status: currentStatus(),
                steps: steps
            )
        }

        var st = stat()
        guard Darwin.lstat(config.configPath.path, &st) == 0 else {
            let err = errno
            let message = err == ENOENT
                ? RuleSetInspectorError.fileNotFound(config.configPath.path).localizedDescription
                : String(cString: strerror(err))
            return .failure(
                code: .invalidArgument,
                message: message,
                status: currentStatus(),
                steps: steps
            )
        }
        let fileType = st.st_mode & S_IFMT
        if fileType == S_IFLNK {
            return .failure(
                code: .invalidArgument,
                message: StagedConfigPathError.symlinkRejected(config.configPath.lastPathComponent).localizedDescription,
                status: currentStatus(),
                steps: steps
            )
        }
        if fileType == S_IFDIR {
            return .failure(
                code: .invalidArgument,
                message: L10n.t("helper_daemon.dir_config_ruleset_interval_unsupported"),
                status: currentStatus(),
                steps: steps
            )
        }
        guard fileType == S_IFREG else {
            return .failure(
                code: .invalidArgument,
                message: StagedConfigPathError.notRegularFile(config.configPath.lastPathComponent).localizedDescription,
                status: currentStatus(),
                steps: steps
            )
        }

        let originalData: Data
        do {
            originalData = try Self.readStagedRegularFile(at: config.configPath)
        } catch {
            return .failure(
                code: .invalidArgument,
                message: error.localizedDescription,
                status: currentStatus(),
                steps: steps
            )
        }

        // 3. Pure, lossless JSON rewrite of remote rule_set entries
        let updatedData: Data
        let updatedCount: Int
        do {
            let rewritten = try RuleSetInspector.updatingRemoteUpdateInterval(in: originalData, to: interval)
            updatedData = rewritten.data
            updatedCount = rewritten.updatedCount
            steps.append("ruleset_interval_prepared:\(interval):\(updatedCount)")
        } catch {
            return .failure(
                code: .invalidArgument,
                message: error.localizedDescription,
                status: currentStatus(),
                steps: steps
            )
        }

        // 4. Write candidate to sibling temp file (O_WRONLY|O_CREAT|O_EXCL|O_NOFOLLOW, 0600, root:wheel)
        let tempURL = parentDir.appendingPathComponent(".config.json.ruleset-interval-\(UUID().uuidString).tmp")
        do {
            try Self.writePrivateFileNoFollow(data: updatedData, to: tempURL, mode: 0o600)
        } catch {
            return .failure(
                code: .internalError,
                message: L10n.f("helper_daemon.write_candidate_failed", error.localizedDescription),
                status: currentStatus(),
                steps: steps
            )
        }
        defer { try? fm.removeItem(at: tempURL) }

        // 5. Mandatory `sing-box check -D <coreDir> -c <tmp>` pre-validation before mutating config.json
        guard fm.isExecutableFile(atPath: config.binaryPath.path) else {
            return .failure(
                code: .binaryNotFound,
                message: L10n.f("helper_daemon.binary_not_found", config.binaryPath.path),
                status: currentStatus(),
                steps: steps
            )
        }
        if let checkFailure = runConfigCheck(binaryURL: config.binaryPath, configArg: ("-c", tempURL.path)) {
            return .failure(
                code: .configCheckFailed,
                message: L10n.f("helper_daemon.ruleset_interval_check_failed", Self.sanitizeDiagnosticOutput(checkFailure)),
                status: currentStatus(),
                steps: steps
            )
        }
        steps.append("ruleset_interval_check_passed")

        // 6. Backup current config.json (0600, rotated) and atomically rename temp file over config.json
        let backupURL: URL
        do {
            backupURL = try createSyncConfigBackup()
            steps.append("ruleset_interval_backed_up:\(backupURL.lastPathComponent)")
        } catch {
            return .failure(
                code: .internalError,
                message: L10n.f("helper_daemon.backup_current_config_failed", error.localizedDescription),
                status: currentStatus(),
                steps: steps
            )
        }

        let activePID = runningManagedPID()
        let wasCoreRunning = activePID != nil

        if Darwin.rename(tempURL.path, config.configPath.path) != 0 {
            let errMsg = String(cString: strerror(errno))
            return .failure(
                code: .internalError,
                message: L10n.f("helper_error.atomic_rename_failed", errMsg),
                status: currentStatus(),
                steps: steps,
                wasCoreRunning: wasCoreRunning
            )
        }
        steps.append("ruleset_interval_atomic_swapped")

        let formattedInterval = RuleSetInspector.formatUpdateInterval(interval)

        // 7. If core was stopped, do not start it unexpectedly
        guard wasCoreRunning else {
            return .success(
                message: L10n.f("helper_daemon.ruleset_interval_updated_stopped", updatedCount, formattedInterval),
                status: currentStatus(),
                steps: steps,
                wasCoreRunning: false
            )
        }

        // Skip restart when external sing-box process conflict is detected
        let externalPIDs = try? processDetector.findExternalSingBoxPIDs(excludingManagedPID: activePID)
        guard let externalPIDs, externalPIDs.isEmpty else {
            return .success(
                message: L10n.f("helper_daemon.ruleset_interval_updated_conflict_skipped", updatedCount, formattedInterval),
                status: currentStatus(),
                steps: steps,
                wasCoreRunning: true
            )
        }

        // Prepare launch config for current takeover mode (and check derived systemProxy config if needed)
        let prepared: PreparedLaunchConfig
        do {
            prepared = try prepareConfig(for: takeoverMode)
            if takeoverMode == .systemProxy,
               let derivedFailure = runConfigCheck(binaryURL: config.binaryPath, configArg: prepared.configArg) {
                throw NSError(
                    domain: "SingBoxHelper",
                    code: 1,
                    userInfo: [NSLocalizedDescriptionKey: Self.sanitizeDiagnosticOutput(derivedFailure)]
                )
            }
        } catch let prepError {
            do {
                try atomicInstallDataFile(from: backupURL, to: config.configPath, mode: 0o600)
                steps.append("ruleset_interval_rolled_back:\(backupURL.lastPathComponent)")
                return .failure(
                    code: .startupFailedRolledBack,
                    message: L10n.f("helper_daemon.ruleset_interval_derived_check_failed_rolled_back", Self.sanitizeDiagnosticOutput(prepError.localizedDescription)),
                    status: currentStatus(),
                    steps: steps,
                    wasCoreRunning: true
                )
            } catch let restoreError {
                steps.append("ruleset_interval_rollback_failed:\(backupURL.lastPathComponent)")
                return .failure(
                    code: .startupFailed,
                    message: L10n.f(
                        "helper_daemon.ruleset_interval_derived_check_rollback_failed",
                        Self.sanitizeDiagnosticOutput(prepError.localizedDescription),
                        Self.sanitizeDiagnosticOutput(restoreError.localizedDescription),
                        backupURL.path
                    ),
                    status: currentStatus(),
                    steps: steps,
                    wasCoreRunning: true
                )
            }
        }

        // Smooth stop -> relaunch -> health grace check; atomically roll back on failure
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
            steps.append("ruleset_interval_core_restarted_healthy")
            return .success(
                message: L10n.f("helper_daemon.ruleset_interval_updated_restarted", updatedCount, formattedInterval),
                status: currentStatus(),
                steps: steps,
                wasCoreRunning: true
            )
        } catch let startError {
            steps.append("ruleset_interval_restart_failed_triggering_rollback")
            try? systemProxyManager.disableAll()
            dnsGeneration += 1
            managedProcess?.terminationHandler = nil
            await terminateManagedChild()

            do {
                try atomicInstallDataFile(from: backupURL, to: config.configPath, mode: 0o600)
                steps.append("ruleset_interval_rolled_back:\(backupURL.lastPathComponent)")
            } catch let restoreError {
                steps.append("ruleset_interval_rollback_failed:\(backupURL.lastPathComponent)")
                try? systemProxyManager.disableAll()
                _ = restoreTunDNSIfAdopted()
                return .failure(
                    code: .startupFailed,
                    message: L10n.f(
                        "helper_daemon.ruleset_interval_start_failed_config_rollback_failed",
                        Self.sanitizeDiagnosticOutput(startError.localizedDescription),
                        Self.sanitizeDiagnosticOutput(restoreError.localizedDescription),
                        backupURL.path
                    ),
                    status: currentStatus(),
                    steps: steps,
                    wasCoreRunning: true
                )
            }

            do {
                let rollbackPrepared = try prepareConfig(for: takeoverMode)
                try await launchManagedChild(
                    graceSeconds: min(0.5, config.healthGraceSeconds),
                    configArg: rollbackPrepared.configArg
                )
                if takeoverMode == .systemProxy, let inbound = rollbackPrepared.inbound {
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
                steps.append("rollback_old_core_restarted")
                return .failure(
                    code: .startupFailedRolledBack,
                    message: L10n.f("helper_daemon.ruleset_interval_start_failed_rolled_back", Self.sanitizeDiagnosticOutput(startError.localizedDescription)),
                    status: currentStatus(),
                    steps: steps,
                    wasCoreRunning: true
                )
            } catch let resumeError {
                try? systemProxyManager.disableAll()
                _ = restoreTunDNSIfAdopted()
                return .failure(
                    code: .startupFailedRolledBack,
                    message: L10n.f("helper_daemon.ruleset_interval_start_failed_restore_error", Self.sanitizeDiagnosticOutput(resumeError.localizedDescription)),
                    status: currentStatus(),
                    steps: steps,
                    wasCoreRunning: true
                )
            }
        }
    }

    // MARK: - Rotate Local API Secret (symlink check -> loopback check -> SecRandom -> sing-box check -> backup -> atomic swap -> reload/rollback)

    private static func generateHighEntropyAPISecret() throws -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        guard status == errSecSuccess else {
            throw NSError(
                domain: "SingBoxHelper",
                code: Int(status),
                userInfo: [NSLocalizedDescriptionKey: L10n.f("helper_daemon.rotate_secret_rng_failed", Int(status))]
            )
        }
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    public func handleRotateAPISecret() async -> HelperResponse {
        var steps: [String] = []
        let fm = FileManager.default

        // 1. Verify config.json exists, parent directory chain has no symlinks, and target is a regular file.
        let parentDir = config.configPath.deletingLastPathComponent()
        do {
            try Self.verifyNoSymlinksInDirectoryChain(parentDir.path, allowMissingTail: false)
        } catch {
            return .failure(
                code: .invalidArgument,
                message: error.localizedDescription,
                status: currentStatus(),
                steps: steps
            )
        }

        var st = stat()
        guard Darwin.lstat(config.configPath.path, &st) == 0 else {
            let err = errno
            let message = err == ENOENT
                ? RuleSetInspectorError.fileNotFound(config.configPath.path).localizedDescription
                : String(cString: strerror(err))
            return .failure(
                code: .invalidArgument,
                message: message,
                status: currentStatus(),
                steps: steps
            )
        }
        let fileType = st.st_mode & S_IFMT
        if fileType == S_IFLNK {
            return .failure(
                code: .invalidArgument,
                message: StagedConfigPathError.symlinkRejected(config.configPath.lastPathComponent).localizedDescription,
                status: currentStatus(),
                steps: steps
            )
        }
        if fileType == S_IFDIR {
            return .failure(
                code: .invalidArgument,
                message: L10n.t("helper_daemon.dir_config_rotate_secret_unsupported"),
                status: currentStatus(),
                steps: steps
            )
        }
        guard fileType == S_IFREG else {
            return .failure(
                code: .invalidArgument,
                message: StagedConfigPathError.notRegularFile(config.configPath.lastPathComponent).localizedDescription,
                status: currentStatus(),
                steps: steps
            )
        }

        let originalData: Data
        do {
            originalData = try Self.readStagedRegularFile(at: config.configPath)
        } catch {
            return .failure(
                code: .invalidArgument,
                message: error.localizedDescription,
                status: currentStatus(),
                steps: steps
            )
        }

        // 2. Parse JSON and enforce strict loopback-only checks on all API surfaces.
        let parsedObject: Any
        do {
            parsedObject = try JSONSerialization.jsonObject(with: originalData)
        } catch {
            return .failure(
                code: .invalidArgument,
                message: L10n.t("helper_daemon.staged_config_invalid_json"),
                status: currentStatus(),
                steps: steps
            )
        }
        guard var root = parsedObject as? [String: Any] else {
            return .failure(
                code: .invalidArgument,
                message: L10n.t("helper_daemon.staged_config_not_object"),
                status: currentStatus(),
                steps: steps
            )
        }

        guard Self.hasOnlyLoopbackAPIServices(in: root) else {
            return .failure(
                code: .invalidArgument,
                message: L10n.t("helper_daemon.non_loopback_api_service_rejected"),
                status: currentStatus(),
                steps: steps
            )
        }
        if let existingExperimental = root["experimental"] as? [String: Any],
           let existingClashAPI = existingExperimental["clash_api"] as? [String: Any],
           let rawController = existingClashAPI["external_controller"],
           !(rawController is NSNull) {
            guard let controllerString = rawController as? String,
                  Self.isLoopbackExternalController(controllerString) else {
                return .failure(
                    code: .invalidArgument,
                    message: L10n.t("helper_daemon.non_loopback_controller_rejected"),
                    status: currentStatus(),
                    steps: steps
                )
            }
        }

        // 3. Verify at least one API service block (`services[type=="api"]` or `experimental.clash_api`) exists.
        var existingAPIServiceCount = 0
        if let services = root["services"] as? [Any] {
            for item in services {
                if let dict = item as? [String: Any], (dict["type"] as? String) == "api" {
                    existingAPIServiceCount += 1
                }
            }
        }
        let hasClashAPI = (root["experimental"] as? [String: Any])?["clash_api"] is [String: Any]

        guard existingAPIServiceCount > 0 || hasClashAPI else {
            return .failure(
                code: .invalidArgument,
                message: L10n.t("helper_daemon.rotate_secret_no_api_service"),
                status: currentStatus(),
                steps: steps
            )
        }

        // 4. Generate 32-byte (64-char hex) high-entropy random secret via SecRandomCopyBytes.
        let newSecret: String
        do {
            newSecret = try Self.generateHighEntropyAPISecret()
        } catch {
            return .failure(
                code: .internalError,
                message: error.localizedDescription,
                status: currentStatus(),
                steps: steps
            )
        }

        // Update all `services[type=="api"]` entries and `experimental.clash_api` (if present).
        var updatedAPIServiceCount = 0
        if var services = root["services"] as? [Any] {
            for idx in services.indices {
                if var dict = services[idx] as? [String: Any],
                   (dict["type"] as? String) == "api" {
                    dict["secret"] = newSecret
                    services[idx] = dict
                    updatedAPIServiceCount += 1
                }
            }
            root["services"] = services
        }

        var updatedClashAPI = false
        if var experimental = root["experimental"] as? [String: Any],
           var clashAPI = experimental["clash_api"] as? [String: Any] {
            clashAPI["secret"] = newSecret
            experimental["clash_api"] = clashAPI
            root["experimental"] = experimental
            updatedClashAPI = true
        }

        // Defense-in-depth: re-verify loopback invariants on the mutated object before serialization.
        guard Self.hasOnlyLoopbackAPIServices(in: root) else {
            return .failure(
                code: .invalidArgument,
                message: L10n.t("helper_daemon.non_loopback_api_service_rejected"),
                status: currentStatus(),
                steps: steps
            )
        }
        if let finalExperimental = root["experimental"] as? [String: Any],
           let finalClashAPI = finalExperimental["clash_api"] as? [String: Any],
           let rawController = finalClashAPI["external_controller"],
           !(rawController is NSNull) {
            guard let controllerString = rawController as? String,
                  Self.isLoopbackExternalController(controllerString) else {
                return .failure(
                    code: .invalidArgument,
                    message: L10n.t("helper_daemon.non_loopback_controller_rejected"),
                    status: currentStatus(),
                    steps: steps
                )
            }
        }
        steps.append("api_secret_prepared:services=\(updatedAPIServiceCount),clash_api=\(updatedClashAPI ? 1 : 0)")

        let updatedData: Data
        do {
            updatedData = try JSONSerialization.data(
                withJSONObject: root,
                options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            )
        } catch {
            return .failure(
                code: .internalError,
                message: L10n.t("helper_daemon.serialize_candidate_failed"),
                status: currentStatus(),
                steps: steps
            )
        }

        // 5. Write candidate to 0600 sibling temp file (O_NOFOLLOW) and validate with `sing-box check`.
        let tempURL = parentDir.appendingPathComponent(".config.json.rotate-secret-\(UUID().uuidString).tmp")
        do {
            try Self.writePrivateFileNoFollow(data: updatedData, to: tempURL, mode: 0o600)
        } catch {
            return .failure(
                code: .internalError,
                message: L10n.f(
                    "helper_daemon.write_candidate_failed",
                    Self.sanitizeDiagnosticOutput(error.localizedDescription, redactingSecret: newSecret)
                ),
                status: currentStatus(),
                steps: steps
            )
        }
        defer { try? fm.removeItem(at: tempURL) }

        guard fm.isExecutableFile(atPath: config.binaryPath.path) else {
            return .failure(
                code: .binaryNotFound,
                message: L10n.f("helper_daemon.binary_not_found", config.binaryPath.path),
                status: currentStatus(),
                steps: steps
            )
        }
        if let checkFailure = runConfigCheck(binaryURL: config.binaryPath, configArg: ("-c", tempURL.path)) {
            return .failure(
                code: .configCheckFailed,
                message: L10n.f(
                    "helper_daemon.rotate_secret_check_failed",
                    Self.sanitizeDiagnosticOutput(checkFailure, redactingSecret: newSecret)
                ),
                status: currentStatus(),
                steps: steps
            )
        }
        steps.append("api_secret_check_passed")

        // 6. Fail-closed external sing-box conflict check BEFORE mutating config.json when core is running.
        let preSwapPID = runningManagedPID()
        if preSwapPID != nil, let preSwapConflict = checkExternalConflicts(excludingManagedPID: preSwapPID) {
            return .failure(
                code: .externalConflict,
                message: Self.sanitizeDiagnosticOutput(
                    preSwapConflict.message ?? L10n.t("helper_daemon.rotate_secret_conflict_aborted"),
                    redactingSecret: newSecret
                ),
                status: currentStatus(),
                steps: steps,
                wasCoreRunning: true
            )
        }

        // 7. Create 0600 rotated backup of current config.json and atomically rename temp file over it.
        let backupURL: URL
        do {
            backupURL = try createSyncConfigBackup()
            steps.append("api_secret_backed_up:\(backupURL.lastPathComponent)")
        } catch {
            return .failure(
                code: .internalError,
                message: L10n.f(
                    "helper_daemon.backup_current_config_failed",
                    Self.sanitizeDiagnosticOutput(error.localizedDescription, redactingSecret: newSecret)
                ),
                status: currentStatus(),
                steps: steps
            )
        }

        let activePID = runningManagedPID()
        let wasCoreRunning = activePID != nil

        if Darwin.rename(tempURL.path, config.configPath.path) != 0 {
            let errMsg = String(cString: strerror(errno))
            return .failure(
                code: .internalError,
                message: L10n.f("helper_error.atomic_rename_failed", errMsg),
                status: currentStatus(),
                steps: steps,
                wasCoreRunning: wasCoreRunning
            )
        }
        steps.append("api_secret_atomic_swapped")

        // 8. If core was stopped, return the new secret without starting core unexpectedly.
        guard wasCoreRunning else {
            return .success(
                message: L10n.t("helper_daemon.rotate_secret_updated_stopped"),
                status: currentStatus(),
                steps: steps,
                wasCoreRunning: false,
                rotatedAPISecret: newSecret
            )
        }

        // Re-check external conflicts after atomic swap (TOCTOU defense):
        // never leave config.json rotated without restarting the running core, and never return
        // rotatedAPISecret on conflict or process-detection failure.
        if let postSwapConflict = checkExternalConflicts(excludingManagedPID: activePID) {
            let conflictDetail = Self.sanitizeDiagnosticOutput(
                postSwapConflict.message ?? L10n.t("helper_daemon.rotate_secret_conflict_aborted"),
                redactingSecret: newSecret
            )
            do {
                try atomicInstallDataFile(from: backupURL, to: config.configPath, mode: 0o600)
                steps.append("api_secret_rolled_back:\(backupURL.lastPathComponent)")
                return .failure(
                    code: .externalConflict,
                    message: L10n.f("helper_daemon.rotate_secret_conflict_rolled_back", conflictDetail),
                    status: currentStatus(),
                    steps: steps,
                    wasCoreRunning: true
                )
            } catch let restoreError {
                steps.append("api_secret_rollback_failed:\(backupURL.lastPathComponent)")
                return .failure(
                    code: .externalConflict,
                    message: L10n.f(
                        "helper_daemon.rotate_secret_conflict_rollback_failed",
                        conflictDetail,
                        Self.sanitizeDiagnosticOutput(restoreError.localizedDescription, redactingSecret: newSecret),
                        backupURL.path
                    ),
                    status: currentStatus(),
                    steps: steps,
                    wasCoreRunning: true
                )
            }
        }

        // Prepare launch config for current takeover mode (including derived systemProxy check).
        let prepared: PreparedLaunchConfig
        do {
            prepared = try prepareConfig(for: takeoverMode)
            if takeoverMode == .systemProxy,
               let derivedFailure = runConfigCheck(binaryURL: config.binaryPath, configArg: prepared.configArg) {
                throw NSError(
                    domain: "SingBoxHelper",
                    code: 1,
                    userInfo: [NSLocalizedDescriptionKey: Self.sanitizeDiagnosticOutput(derivedFailure, redactingSecret: newSecret)]
                )
            }
        } catch let prepError {
            do {
                try atomicInstallDataFile(from: backupURL, to: config.configPath, mode: 0o600)
                steps.append("api_secret_rolled_back:\(backupURL.lastPathComponent)")
                return .failure(
                    code: .startupFailedRolledBack,
                    message: L10n.f(
                        "helper_daemon.rotate_secret_derived_check_failed_rolled_back",
                        Self.sanitizeDiagnosticOutput(prepError.localizedDescription, redactingSecret: newSecret)
                    ),
                    status: currentStatus(),
                    steps: steps,
                    wasCoreRunning: true
                )
            } catch let restoreError {
                steps.append("api_secret_rollback_failed:\(backupURL.lastPathComponent)")
                return .failure(
                    code: .startupFailed,
                    message: L10n.f(
                        "helper_daemon.rotate_secret_derived_check_rollback_failed",
                        Self.sanitizeDiagnosticOutput(prepError.localizedDescription, redactingSecret: newSecret),
                        Self.sanitizeDiagnosticOutput(restoreError.localizedDescription, redactingSecret: newSecret),
                        backupURL.path
                    ),
                    status: currentStatus(),
                    steps: steps,
                    wasCoreRunning: true
                )
            }
        }

        // Smooth stop -> relaunch -> health check, keeping TUN DNS / systemProxy mode intact; rollback on failure.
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
            steps.append("api_secret_core_restarted_healthy")
            return .success(
                message: L10n.t("helper_daemon.rotate_secret_updated_restarted"),
                status: currentStatus(),
                steps: steps,
                wasCoreRunning: true,
                rotatedAPISecret: newSecret
            )
        } catch let startError {
            steps.append("api_secret_restart_failed_triggering_rollback")
            try? systemProxyManager.disableAll()
            dnsGeneration += 1
            managedProcess?.terminationHandler = nil
            await terminateManagedChild()

            do {
                try atomicInstallDataFile(from: backupURL, to: config.configPath, mode: 0o600)
                steps.append("api_secret_rolled_back:\(backupURL.lastPathComponent)")
            } catch let restoreError {
                steps.append("api_secret_rollback_failed:\(backupURL.lastPathComponent)")
                try? systemProxyManager.disableAll()
                _ = restoreTunDNSIfAdopted()
                return .failure(
                    code: .startupFailed,
                    message: L10n.f(
                        "helper_daemon.rotate_secret_start_failed_config_rollback_failed",
                        Self.sanitizeDiagnosticOutput(startError.localizedDescription, redactingSecret: newSecret),
                        Self.sanitizeDiagnosticOutput(restoreError.localizedDescription, redactingSecret: newSecret),
                        backupURL.path
                    ),
                    status: currentStatus(),
                    steps: steps,
                    wasCoreRunning: true
                )
            }

            do {
                let rollbackPrepared = try prepareConfig(for: takeoverMode)
                try await launchManagedChild(
                    graceSeconds: min(0.5, config.healthGraceSeconds),
                    configArg: rollbackPrepared.configArg
                )
                if takeoverMode == .systemProxy, let inbound = rollbackPrepared.inbound {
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
                steps.append("rollback_old_core_restarted")
                return .failure(
                    code: .startupFailedRolledBack,
                    message: L10n.f(
                        "helper_daemon.rotate_secret_start_failed_rolled_back",
                        Self.sanitizeDiagnosticOutput(startError.localizedDescription, redactingSecret: newSecret)
                    ),
                    status: currentStatus(),
                    steps: steps,
                    wasCoreRunning: true
                )
            } catch let resumeError {
                try? systemProxyManager.disableAll()
                _ = restoreTunDNSIfAdopted()
                return .failure(
                    code: .startupFailedRolledBack,
                    message: L10n.f(
                        "helper_daemon.rotate_secret_start_failed_restore_error",
                        Self.sanitizeDiagnosticOutput(resumeError.localizedDescription, redactingSecret: newSecret)
                    ),
                    status: currentStatus(),
                    steps: steps,
                    wasCoreRunning: true
                )
            }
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
            throw StagedConfigPathError.unsafePath(L10n.t("helper_daemon.path_empty"))
        }
        guard !trimmed.contains("\0") else {
            throw StagedConfigPathError.unsafePath(L10n.t("helper_daemon.path_null_byte"))
        }
        guard trimmed.hasPrefix("/") else {
            throw StagedConfigPathError.unsafePath(L10n.t("helper_daemon.path_must_be_absolute"))
        }
        guard !trimmed.hasSuffix("/") else {
            throw StagedConfigPathError.unsafePath(L10n.t("helper_daemon.path_not_dir"))
        }

        let rawComponents = trimmed.split(separator: "/", omittingEmptySubsequences: false)
        if rawComponents.contains("..") || rawComponents.contains(".") {
            throw StagedConfigPathError.unsafePath(L10n.t("helper_daemon.path_traversal_forbidden"))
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
            throw StagedConfigPathError.unsafePath(L10n.t("helper_daemon.path_must_end_json"))
        }

        let candidateParent = candidateURL.deletingLastPathComponent()
        try verifyNoSymlinksInDirectoryChain(candidateParent.path, allowMissingTail: !mustExist)

        let canonicalAllowedDir = canonicalizePathResolvingExistingPrefix(allowedSyncStagingDir)
        let canonicalParent = canonicalizePathResolvingExistingPrefix(candidateParent)
        guard canonicalParent.path == canonicalAllowedDir.path else {
            throw StagedConfigPathError.unsafePath(L10n.t("helper_daemon.path_must_be_in_sync_staging"))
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
                    throw StagedConfigPathError.notRegularFile(L10n.t("helper_daemon.file_not_found"))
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

    /// Strict loopback-only check for sing-box 1.14 `services[type=="api"].listen`.
    /// Unlike `experimental.clash_api.external_controller`, `listen` must be explicitly
    /// present and non-empty (only `127.0.0.1`, `localhost`, `::1`, or `[::1]` are allowed).
    public static func isLoopbackAPIServiceListen(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return trimmed == "127.0.0.1"
            || trimmed == "localhost"
            || trimmed == "::1"
            || trimmed == "[::1]"
    }

    private static func hasOnlyLoopbackAPIServices(in root: [String: Any]) -> Bool {
        guard let services = root["services"] as? [Any] else {
            return true
        }
        for item in services {
            guard let serviceDict = item as? [String: Any],
                  (serviceDict["type"] as? String) == "api" else {
                continue
            }
            guard let listenString = serviceDict["listen"] as? String,
                  isLoopbackAPIServiceListen(listenString) else {
                return false
            }
        }
        return true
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
                message: L10n.f("helper_daemon.current_config_not_found", config.configPath.path),
                status: currentStatus()
            )
        }
        guard !isConfigDir.boolValue else {
            return .failure(
                code: .stagedConfigRejected,
                message: L10n.t("helper_daemon.dir_config_export_unsupported"),
                status: currentStatus()
            )
        }

        let configData: Data
        do {
            configData = try Data(contentsOf: config.configPath)
        } catch {
            return .failure(
                code: .internalError,
                message: L10n.f("helper_daemon.read_current_config_failed", error.localizedDescription),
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
                message: L10n.f("helper_daemon.export_config_failed", error.localizedDescription),
                status: currentStatus()
            )
        }

        return .success(message: L10n.t("helper_daemon.config_exported"), status: currentStatus())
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
                message: L10n.t("helper_daemon.staged_config_invalid_json"),
                status: currentStatus(),
                steps: steps
            )
        }
        guard var candidateRoot = parsedObject as? [String: Any] else {
            return .failure(
                code: .stagedConfigRejected,
                message: L10n.t("helper_daemon.staged_config_not_object"),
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
                message: L10n.t("helper_daemon.dir_config_apply_unsupported"),
                status: currentStatus(),
                steps: steps
            )
        }

        // Mandatory loopback security check on incoming sing-box 1.14 services[type=="api"].listen
        // (enforced regardless of preserveLocalAPI so non-loopback staged configs are always rejected).
        guard Self.hasOnlyLoopbackAPIServices(in: candidateRoot) else {
            return .failure(
                code: .stagedConfigRejected,
                message: L10n.t("helper_daemon.non_loopback_api_service_rejected"),
                status: currentStatus(),
                steps: steps
            )
        }

        // Preserve local API configuration when requested:
        // - sing-box 1.14 native `services[type=="api"]` (listen, listen_port, secret, dashboard)
        // - legacy `experimental.clash_api` (port, dashboard path, secret)
        if preserveLocalAPI,
           existingConfigExists,
           let existingData = try? Data(contentsOf: config.configPath),
           let existingRoot = try? JSONSerialization.jsonObject(with: existingData) as? [String: Any] {
            if let existingServices = existingRoot["services"] as? [Any] {
                let localAPIServices = existingServices.compactMap { item -> [String: Any]? in
                    guard let dict = item as? [String: Any],
                          (dict["type"] as? String) == "api" else {
                        return nil
                    }
                    return dict
                }
                if !localAPIServices.isEmpty {
                    let candidateNonAPIServices = (candidateRoot["services"] as? [Any] ?? []).filter { item in
                        guard let dict = item as? [String: Any],
                              (dict["type"] as? String) == "api" else {
                            return true
                        }
                        return false
                    }
                    candidateRoot["services"] = candidateNonAPIServices + localAPIServices
                    steps.append("preserved_local_api_service")
                } else if candidateRoot["services"] == nil {
                    candidateRoot["services"] = existingServices
                }
            }

            if let existingExperimental = existingRoot["experimental"] as? [String: Any],
               let existingClashAPI = existingExperimental["clash_api"],
               !(existingClashAPI is NSNull) {
                var candidateExperimental = (candidateRoot["experimental"] as? [String: Any]) ?? [:]
                candidateExperimental["clash_api"] = existingClashAPI
                candidateRoot["experimental"] = candidateExperimental
                steps.append("preserved_local_clash_api")
            }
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
                    message: L10n.t("helper_daemon.non_loopback_controller_rejected"),
                    status: currentStatus(),
                    steps: steps
                )
            }
        }

        // Re-verify final candidate services[type=="api"].listen after any local preservation.
        guard Self.hasOnlyLoopbackAPIServices(in: candidateRoot) else {
            return .failure(
                code: .stagedConfigRejected,
                message: L10n.t("helper_daemon.non_loopback_api_service_rejected"),
                status: currentStatus(),
                steps: steps
            )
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
                message: L10n.t("helper_daemon.serialize_candidate_failed"),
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
                        userInfo: [NSLocalizedDescriptionKey: L10n.t("helper_daemon.staging_chown_failed")]
                    )
                }
            }
            if Darwin.chmod(stagingRoot.path, 0o700) != 0 {
                throw NSError(
                    domain: "SingBoxHelper",
                    code: Int(errno),
                    userInfo: [NSLocalizedDescriptionKey: L10n.t("helper_daemon.staging_chmod_failed")]
                )
            }
            try Self.writePrivateFileNoFollow(data: serializedCandidate, to: candidateURL, mode: 0o600)
        } catch {
            return .failure(
                code: .internalError,
                message: L10n.f("helper_daemon.write_candidate_failed", error.localizedDescription),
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
                    message: L10n.f("helper_daemon.sync_config_check_failed", Self.sanitizeDiagnosticOutput(checkFailure)),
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
                    message: L10n.f("helper_daemon.backup_current_config_failed", error.localizedDescription),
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
                message: L10n.f("helper_daemon.atomic_swap_config_failed", error.localizedDescription),
                status: currentStatus(),
                steps: steps
            )
        }

        guard wasRunning else {
            return .success(
                message: L10n.t("helper_daemon.sync_config_applied_stopped"),
                status: currentStatus(),
                steps: steps
            )
        }

        // Restart managed core only when there is no external sing-box process conflict.
        let externalPIDs = try? processDetector.findExternalSingBoxPIDs(excludingManagedPID: activePID)
        guard let externalPIDs, externalPIDs.isEmpty else {
            return .success(
                message: L10n.t("helper_daemon.sync_config_applied_conflict_skipped"),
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
                    message: L10n.f("helper_daemon.sync_derived_check_failed_rolled_back", Self.sanitizeDiagnosticOutput(prepError.localizedDescription)),
                    status: currentStatus(),
                    steps: steps
                )
            }
            return .failure(
                code: .startupFailed,
                message: L10n.f("helper_daemon.sync_derived_check_failed", Self.sanitizeDiagnosticOutput(prepError.localizedDescription)),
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
                message: L10n.t("helper_daemon.sync_config_applied_restarted"),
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
                        message: L10n.f("helper_daemon.sync_start_failed_rolled_back", Self.sanitizeDiagnosticOutput(startError.localizedDescription)),
                        status: currentStatus(),
                        steps: steps
                    )
                } catch let rollbackError {
                    try? systemProxyManager.disableAll()
                    _ = restoreTunDNSIfAdopted()
                    return .failure(
                        code: .startupFailedRolledBack,
                        message: L10n.f("helper_daemon.sync_start_failed_restore_error", Self.sanitizeDiagnosticOutput(rollbackError.localizedDescription)),
                        status: currentStatus(),
                        steps: steps
                    )
                }
            }

            try? systemProxyManager.disableAll()
            _ = restoreTunDNSIfAdopted()
            return .failure(
                code: .startupFailed,
                message: L10n.f("helper_daemon.sync_start_failed_no_backup", Self.sanitizeDiagnosticOutput(startError.localizedDescription)),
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
            throw StagedConfigPathError.unsafePath(L10n.t("helper_daemon.invalid_dir_path"))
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
                    throw StagedConfigPathError.unsafePath(L10n.f("helper_daemon.path_component_not_dir", part))
                }
            } else {
                let err = errno
                if err == ENOENT {
                    if allowMissingTail {
                        return
                    }
                    throw StagedConfigPathError.unsafePath(L10n.f("helper_daemon.dir_not_found", part))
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
                        userInfo: [NSLocalizedDescriptionKey: L10n.f("helper_daemon.chown_sync_staging_failed", String(cString: strerror(errno)))]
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
                    userInfo: [NSLocalizedDescriptionKey: L10n.f("helper_daemon.chown_sync_staging_failed", String(cString: strerror(errno)))]
                )
            }
        }
        if Darwin.chmod(dirURL.path, 0o700) != 0 {
            throw NSError(
                domain: "SingBoxHelper",
                code: Int(errno),
                userInfo: [NSLocalizedDescriptionKey: L10n.f("helper_daemon.chmod_sync_staging_failed", String(cString: strerror(errno)))]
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
                userInfo: [NSLocalizedDescriptionKey: L10n.f("helper_daemon.create_export_temp_failed", String(cString: strerror(errno)))]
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
                    userInfo: [NSLocalizedDescriptionKey: L10n.f("helper_daemon.chmod_export_failed", String(cString: strerror(errno)))]
                )
            }
            if geteuid() == 0 {
                let gid = Self.userGID(forUID: config.allowedUID)
                if Darwin.fchown(fd, config.allowedUID, gid) != 0 {
                    throw NSError(
                        domain: "SingBoxHelper",
                        code: Int(errno),
                        userInfo: [NSLocalizedDescriptionKey: L10n.f("helper_daemon.chown_export_failed", String(cString: strerror(errno)))]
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
                    userInfo: [NSLocalizedDescriptionKey: L10n.f("helper_daemon.rename_export_failed", String(cString: strerror(errno)))]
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
                userInfo: [NSLocalizedDescriptionKey: L10n.f("helper_error.create_temp_file_failed", String(cString: strerror(errno)))]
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
                    userInfo: [NSLocalizedDescriptionKey: L10n.f("helper_error.chmod_failed", String(cString: strerror(errno)))]
                )
            }
            if geteuid() == 0, Darwin.fchown(fd, 0, 0) != 0 {
                throw NSError(
                    domain: "SingBoxHelper",
                    code: Int(errno),
                    userInfo: [NSLocalizedDescriptionKey: L10n.f("helper_error.chown_root_failed", String(cString: strerror(errno)))]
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
                        userInfo: [NSLocalizedDescriptionKey: L10n.f("helper_error.write_file_failed", String(cString: strerror(errno)))]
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
                throw StagedConfigPathError.notRegularFile(L10n.t("helper_daemon.file_not_found"))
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
    private static func sanitizeDiagnosticOutput(
        _ raw: String,
        redactingSecret secret: String? = nil,
        maxChars: Int = 800
    ) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let secret, !secret.isEmpty {
            text = text.replacingOccurrences(of: secret, with: "[REDACTED]")
        }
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

    public func installAppUpdate(stagedAppPath: String?, stagedDMGPath: String? = nil, expectedVersion: String?) async -> HelperResponse {
        let fm = FileManager.default
        var steps: [String] = []

        let trimmedAppPath = (stagedAppPath ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedDMGPath = (stagedDMGPath ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedVersion = (expectedVersion ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedAppPath.isEmpty || !trimmedDMGPath.isEmpty, !trimmedVersion.isEmpty,
              HelperRequest.isValidVersionTag(trimmedVersion) else {
            return .failure(
                code: .invalidArgument,
                message: L10n.t("helper_daemon.install_app_missing_args"),
                status: currentStatus()
            )
        }

        let currentAppURL = URL(fileURLWithPath: "/Applications/SingBoxMenuBar.app", isDirectory: true)
        let rootStagingDir = URL(fileURLWithPath: "/Library/Application Support/sing-box-menubar/app-staging/\(UUID().uuidString)", isDirectory: true)
        let stagedAppURL = Self.rootStagedAppURL(in: rootStagingDir)
        defer { try? fm.removeItem(at: rootStagingDir) }
        do {
            guard !trimmedDMGPath.isEmpty else { throw StagedAppPathError.unsafePath("official DMG path required") }
            let userHome = Self.homeDirectory(forUID: config.allowedUID)
            let dmgURL = try Self.validateStagedDMGLocation(path: trimmedDMGPath, homeDirectory: userHome)
            let inputFD = Darwin.open(dmgURL.path, O_RDONLY | O_NOFOLLOW)
            guard inputFD >= 0 else { throw StagedAppPathError.unsafePath(trimmedDMGPath) }
            defer { _ = Darwin.close(inputFD) }
            var sourceStat = stat()
            guard Darwin.fstat(inputFD, &sourceStat) == 0, (sourceStat.st_mode & S_IFMT) == S_IFREG,
                  sourceStat.st_size > 0, sourceStat.st_size <= 2_000_000_000 else { throw StagedAppPathError.unsafePath(trimmedDMGPath) }
            try fm.createDirectory(at: rootStagingDir, withIntermediateDirectories: true)
            _ = Darwin.chown(rootStagingDir.path, 0, 0)
            _ = Darwin.chmod(rootStagingDir.path, 0o700)
            let rootDMGURL = rootStagingDir.appendingPathComponent("release.dmg")
            let outputFD = Darwin.open(rootDMGURL.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
            guard outputFD >= 0 else { throw StagedAppPathError.unsafePath(rootDMGURL.path) }
            defer { _ = Darwin.close(outputFD) }
            if geteuid() == 0, Darwin.fchown(outputFD, 0, 0) != 0 { throw StagedAppPathError.unsafePath("cannot set root ownership") }
            var buffer = [UInt8](repeating: 0, count: 1024 * 1024)
            var copied: Int64 = 0
            while true {
                let bytesRead = buffer.withUnsafeMutableBytes { raw in
                    Darwin.read(inputFD, raw.baseAddress!, raw.count)
                }
                if bytesRead == 0 { break }
                if bytesRead < 0 { if errno == EINTR { continue }; throw StagedAppPathError.unsafePath("DMG read failed") }
                copied += Int64(bytesRead)
                guard copied <= 2_000_000_000 else { throw StagedAppPathError.unsafePath("DMG exceeds size limit") }
                var offset = 0
                while offset < bytesRead {
                    let written = buffer.withUnsafeBytes { raw in
                        Darwin.write(outputFD, raw.baseAddress!.advanced(by: offset), bytesRead - offset)
                    }
                    if written < 0 { if errno == EINTR { continue }; throw StagedAppPathError.unsafePath("DMG staging write failed") }
                    offset += written
                }
            }
            guard Darwin.fchmod(outputFD, 0o600) == 0 else { throw StagedAppPathError.unsafePath("cannot protect staged DMG") }
            let officialDigest = try await appReleaseDigestFetcher.officialDigest(version: trimmedVersion)
            guard sha256OfFile(at: rootDMGURL)?.caseInsensitiveCompare(officialDigest) == .orderedSame else {
                throw CloudSyncError.hashMismatch(field: "official DMG")
            }
            let mountPoint = rootStagingDir.appendingPathComponent("mount", isDirectory: true)
            try fm.createDirectory(at: mountPoint, withIntermediateDirectories: false)
            _ = Darwin.chmod(mountPoint.path, 0o700)
            let attach = try ProcessRunner.run(executable: "/usr/bin/hdiutil", arguments: ["attach", rootDMGURL.path, "-readonly", "-nobrowse", "-noautoopen", "-mountpoint", mountPoint.path])
            guard attach.exitCode == 0 else { throw StagedAppPathError.unsafePath(attach.truncatedCombinedOutput()) }
            defer {
                _ = try? ProcessRunner.run(executable: "/usr/bin/hdiutil", arguments: ["detach", mountPoint.path])
            }
            let appCandidates = (try? fm.contentsOfDirectory(at: mountPoint, includingPropertiesForKeys: nil)) ?? []
            guard let mountedApp = appCandidates.first(where: { $0.lastPathComponent == "SingBoxMenuBar.app" }) else {
                throw StagedAppPathError.bundleInfoMissing(mountPoint.path)
            }
            try Self.dittoCopyRootOwned(from: mountedApp, to: stagedAppURL)
            _ = try Self.validateStagedAppBundle(stagedAppURL: stagedAppURL, expectedVersion: trimmedVersion, currentAppURL: currentAppURL)
            let codesignCheck = try ProcessRunner.run(executable: "/usr/bin/codesign", arguments: ["--verify", "--deep", "--strict", stagedAppURL.path])
            guard codesignCheck.exitCode == 0 else { throw StagedAppPathError.unsafePath(codesignCheck.truncatedCombinedOutput()) }
        } catch {
            return .failure(code: .stagedAppRejected, message: error.localizedDescription, status: currentStatus())
        }

        // The only source for privileged installation is now root-owned staging.
        let newHelperURL = stagedAppURL.appendingPathComponent("Contents/MacOS/SingBoxHelper")
        guard fm.isExecutableFile(atPath: newHelperURL.path) else {
            return .failure(
                code: .stagedAppRejected,
                message: L10n.t("helper_daemon.staged_app_missing_helper"),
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
                    message: L10n.t("helper_daemon.app_update_stop_core_failed"),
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
                message: L10n.f("helper_daemon.app_update_backup_failed", error.localizedDescription),
                status: currentStatus(),
                steps: steps,
                wasCoreRunning: wasCoreRunning
            )
        }

        // 7. Stage new app into /Applications/.SingBoxMenuBar.app.staging (root:wheel 0755, xattr cleared).
        let stagingAppURL = Self.targetStagingAppURL(for: currentAppURL)
        defer { try? fm.removeItem(at: stagingAppURL) }
        do {
            if fm.fileExists(atPath: stagingAppURL.path) {
                try fm.removeItem(at: stagingAppURL)
            }
            try Self.dittoCopyRootOwned(from: stagedAppURL, to: stagingAppURL)
        } catch {
            try? fm.removeItem(at: stagingAppURL)
            if didBackupApp {
                _ = try? restoreAppFromBackup(backupAppURL, to: currentAppURL)
            }
            return .failure(
                code: .appUpdateFailed,
                message: L10n.f("helper_daemon.app_update_stage_failed", error.localizedDescription),
                status: currentStatus(),
                steps: steps,
                wasCoreRunning: wasCoreRunning
            )
        }

        // 8. Atomically swap the new app into place; defer cleanup of `.old` bundles
        //    and `app-swap-state.json` until step 9 (helper install) also commits.
        do {
            try atomicSwapApp(newAppURL: stagingAppURL, currentAppURL: currentAppURL, deferCleanup: true)
            steps.append("app_swapped")
        } catch {
            try? fm.removeItem(at: stagingAppURL)
            // A successful phase rollback already put the previous bundle back.
            // ditto-restore only when that rollback did not leave a trusted app,
            // so a failed copy cannot delete the restored bundle first.
            if didBackupApp, !Self.isTrustedMenuBarApp(at: currentAppURL) {
                _ = try? restoreAppFromBackup(backupAppURL, to: currentAppURL)
            }
            return .failure(
                code: .appUpdateFailed,
                message: L10n.f("helper_daemon.app_update_swap_failed", error.localizedDescription),
                status: currentStatus(),
                steps: steps,
                wasCoreRunning: wasCoreRunning
            )
        }

        // 9. Replace the helper binary only when it changed; back up the old helper first.
        //    `newHelperURL` lives inside root-owned `rootStagingDir`, which is kept intact
        //    until the outer `defer` runs on function exit.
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
                // Only clean up `.SingBoxMenuBar.app.old.*` and `app-swap-state.json`
                // if rollback left a trusted live app; otherwise keep them so startup
                // recovery can restore the previous bundle on next daemon launch.
                Self.cleanupAppSwapArtifacts(currentAppURL: currentAppURL, stateDirectory: appBackupsDir)
                return .failure(
                    code: .appUpdateFailed,
                    message: L10n.f("helper_daemon.app_update_helper_failed", error.localizedDescription),
                    status: currentStatus(),
                    steps: steps,
                    wasCoreRunning: wasCoreRunning
                )
            }
        }

        // 9b. Both app swap and (if needed) helper replacement have committed;
        //     now remove displaced `.SingBoxMenuBar.app.old.*` bundles and swap state.
        Self.cleanupAppSwapArtifacts(currentAppURL: currentAppURL, stateDirectory: appBackupsDir)

        // 10. Schedule a delayed daemon restart AFTER the response is written (never block the reply).
        //     `installHelperBinary(from: newHelperURL)` already persisted the binary synchronously
        //     via `ditto` + atomic `rename` to `HelperConstants.installedHelperPath`, so the
        //     launchd kickstart does not depend on `rootStagingDir` (cleaned by the outer `defer`).
        if helperChanged {
            scheduleDelayedDaemonRestart()
            steps.append("daemon_restart_scheduled")
        }

        return .success(
            message: helperChanged
                ? L10n.t("helper_daemon.app_updated_helper_restarting")
                : L10n.t("helper_daemon.app_updated_helper_unchanged"),
            status: currentStatus(),
            steps: steps,
            helperRestarted: helperChanged,
            wasCoreRunning: wasCoreRunning
        )
    }

    // MARK: - App Update Pure Validation Helpers (unit-testable)

    public static func verifyOfficialDMGDigest(data: Data, officialDigest: String) -> Bool {
        let normalized = officialDigest.lowercased().replacingOccurrences(of: "sha256:", with: "")
        guard normalized.count == 64, normalized.allSatisfy({ $0.isHexDigit }) else { return false }
        return GitHubCoreReleaseFetcher.sha256Hex(of: data).caseInsensitiveCompare(normalized) == .orderedSame
    }

    public static func validateStagedDMGLocation(path: String, homeDirectory: String) throws -> URL {
        let root = URL(fileURLWithPath: homeDirectory).appendingPathComponent("Library/Application Support/SingBoxMenuBar/Updates", isDirectory: true).standardizedFileURL.path + "/"
        let url = URL(fileURLWithPath: path).standardizedFileURL
        var st = stat()
        let rootURL = URL(fileURLWithPath: root, isDirectory: true).standardizedFileURL
        var rootStat = stat()
        guard url.path.hasPrefix(root), Darwin.lstat(rootURL.path, &rootStat) == 0,
              (rootStat.st_mode & S_IFMT) == S_IFDIR,
              Darwin.lstat(url.path, &st) == 0,
              (st.st_mode & S_IFMT) == S_IFREG, st.st_size > 0, st.st_size <= 2_000_000_000,
              url.pathExtension.lowercased() == "dmg" else {
            throw StagedAppPathError.unsafePath(path)
        }
        return url
    }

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
            throw StagedAppPathError.unsafePath(L10n.t("helper_daemon.path_empty"))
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
            throw StagedAppPathError.unsafePath(L10n.f("helper_daemon.not_singbox_app", canonicalTarget.lastPathComponent))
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
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        var hasher = SHA256()
        do {
            while true {
                let chunk = try handle.read(upToCount: 1024 * 1024) ?? Data()
                if chunk.isEmpty { break }
                hasher.update(data: chunk)
            }
            return hasher.finalize().map { String(format: "%02x", $0) }.joined()
        } catch {
            return nil
        }
    }

    static func rootStagedAppURL(in rootStagingDir: URL) -> URL {
        rootStagingDir.appendingPathComponent("SingBoxMenuBar.app", isDirectory: true)
    }

    static func targetStagingAppURL(for currentAppURL: URL) -> URL {
        currentAppURL.deletingLastPathComponent()
            .appendingPathComponent(".SingBoxMenuBar.app.staging", isDirectory: true)
    }

    private func dittoCopyRootOwned(from source: URL, to destination: URL) throws {
        try Self.dittoCopyRootOwned(from: source, to: destination)
    }

    static func dittoCopyRootOwned(from source: URL, to destination: URL) throws {
        let standardizedSource = source.standardizedFileURL
        let standardizedDestination = destination.standardizedFileURL
        let resolvedSource = standardizedSource.resolvingSymlinksInPath()
        let resolvedDestination = standardizedDestination.resolvingSymlinksInPath()
        guard standardizedSource != standardizedDestination,
              resolvedSource != resolvedDestination else {
            throw NSError(
                domain: "SingBoxHelper",
                code: Int(EINVAL),
                userInfo: [
                    NSLocalizedDescriptionKey: "Refusing to ditto-copy a path onto itself: \(standardizedSource.path)"
                ]
            )
        }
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
                userInfo: [NSLocalizedDescriptionKey: L10n.f("helper_daemon.ditto_failed", ditto.truncatedCombinedOutput())]
            )
        }
        if geteuid() == 0 {
            let chown = try ProcessRunner.run(executable: "/usr/sbin/chown", arguments: ["-R", "root:wheel", destination.path])
            guard chown.exitCode == 0 else {
                throw NSError(
                    domain: "SingBoxHelper",
                    code: Int(chown.exitCode),
                    userInfo: [NSLocalizedDescriptionKey: L10n.f("helper_error.chown_failed", chown.truncatedCombinedOutput())]
                )
            }
        }
        _ = try? ProcessRunner.run(executable: "/usr/bin/xattr", arguments: ["-cr", destination.path])
        if Darwin.chmod(destination.path, 0o755) != 0 {
            throw NSError(
                domain: "SingBoxHelper",
                code: Int(errno),
                userInfo: [NSLocalizedDescriptionKey: L10n.f("helper_error.chmod_failed", String(cString: strerror(errno)))]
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
                userInfo: [NSLocalizedDescriptionKey: L10n.f("helper_daemon.ditto_failed", ditto.truncatedCombinedOutput())]
            )
        }
        if geteuid() == 0 {
            let chown = try ProcessRunner.run(executable: "/usr/sbin/chown", arguments: ["root:wheel", tempURL.path])
            guard chown.exitCode == 0 else {
                try? fm.removeItem(at: tempURL)
                throw NSError(
                    domain: "SingBoxHelper",
                    code: Int(chown.exitCode),
                    userInfo: [NSLocalizedDescriptionKey: L10n.f("helper_error.chown_failed", chown.truncatedCombinedOutput())]
                )
            }
        }
        _ = try? ProcessRunner.run(executable: "/usr/bin/xattr", arguments: ["-cr", tempURL.path])
        if Darwin.chmod(tempURL.path, 0o755) != 0 {
            try? fm.removeItem(at: tempURL)
            throw NSError(
                domain: "SingBoxHelper",
                code: Int(errno),
                userInfo: [NSLocalizedDescriptionKey: L10n.f("helper_error.chmod_failed", String(cString: strerror(errno)))]
            )
        }
        let renameResult = Darwin.rename(tempURL.path, destURL.path)
        if renameResult != 0 {
            try? fm.removeItem(at: tempURL)
            throw NSError(
                domain: "SingBoxHelper",
                code: Int(errno),
                userInfo: [NSLocalizedDescriptionKey: L10n.f("helper_daemon.atomic_swap_helper_failed", String(cString: strerror(errno)))]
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

    private func atomicSwapApp(newAppURL: URL, currentAppURL: URL, deferCleanup: Bool = false) throws {
        let backupDir = URL(fileURLWithPath: "/Library/Application Support/sing-box-menubar/app-backups", isDirectory: true)
        let backupAppURL = backupDir.appendingPathComponent("SingBoxMenuBar-previous.app", isDirectory: true)
        try Self.swapInstalledApp(
            newAppURL: newAppURL,
            currentAppURL: currentAppURL,
            backupAppURL: backupAppURL,
            stateDirectory: backupDir,
            deferCleanup: deferCleanup
        )
    }

    /// Swaps `newAppURL` into `currentAppURL` through `prepared → oldMoved → newMoved → verified`.
    /// When `deferCleanup` is `false` (default), state and the displaced bundle are removed as soon
    /// as the swap is verified. When `deferCleanup` is `true`, callers defer cleanup via
    /// `cleanupAppSwapArtifacts(currentAppURL:stateDirectory:)` until post-swap steps (e.g. helper
    /// binary replacement) also commit. A failed rollback always leaves the state file, the displaced
    /// previous bundle, and `backupAppURL` in place.
    static func swapInstalledApp(
        newAppURL: URL,
        currentAppURL: URL,
        backupAppURL: URL,
        stateDirectory: URL,
        deferCleanup: Bool = false
    ) throws {
        let fm = FileManager.default
        if !fm.fileExists(atPath: currentAppURL.path) {
            guard Darwin.rename(newAppURL.path, currentAppURL.path) == 0 else {
                let err = errno
                throw NSError(
                    domain: "SingBoxHelper",
                    code: Int(err),
                    userInfo: [NSLocalizedDescriptionKey: L10n.f("helper_daemon.install_app_failed", String(cString: strerror(err)))]
                )
            }
            return
        }

        try fm.createDirectory(at: stateDirectory, withIntermediateDirectories: true)
        _ = Darwin.chown(stateDirectory.path, 0, 0)
        _ = Darwin.chmod(stateDirectory.path, 0o700)
        let oldURL = currentAppURL.deletingLastPathComponent()
            .appendingPathComponent(".SingBoxMenuBar.app.old.\(UUID().uuidString)")
        let stateURL = stateDirectory.appendingPathComponent("app-swap-state.json")

        func writePhase(_ phase: String) throws {
            let state: [String: String] = [
                "phase": phase,
                "currentAppPath": currentAppURL.path,
                "oldAppPath": oldURL.path,
                "newAppPath": newAppURL.path,
                "backupAppPath": backupAppURL.path
            ]
            let data = try JSONSerialization.data(withJSONObject: state, options: [.sortedKeys])
            try SecureFileWriter.atomicWrite(data: data, to: stateURL, mode: 0o600)
        }

        try writePhase("prepared")
        guard Darwin.rename(currentAppURL.path, oldURL.path) == 0 else {
            let err = errno
            throw NSError(
                domain: "SingBoxHelper",
                code: Int(err),
                userInfo: [NSLocalizedDescriptionKey: L10n.f("helper_daemon.move_current_app_failed", String(cString: strerror(err)))]
            )
        }
        try writePhase("oldMoved")
        guard Darwin.rename(newAppURL.path, currentAppURL.path) == 0 else {
            let err = errno
            if restoreDisplacedApp(from: oldURL, to: currentAppURL) {
                try? fm.removeItem(at: stateURL)
            }
            throw NSError(
                domain: "SingBoxHelper",
                code: Int(err),
                userInfo: [NSLocalizedDescriptionKey: L10n.f("helper_daemon.replace_app_failed", String(cString: strerror(err)))]
            )
        }
        try writePhase("newMoved")
        guard isTrustedMenuBarApp(at: currentAppURL) else {
            if restoreDisplacedApp(from: oldURL, to: currentAppURL) {
                try? fm.removeItem(at: stateURL)
            }
            throw StagedAppPathError.bundleInfoMissing(currentAppURL.path)
        }
        try writePhase("verified")
        if !deferCleanup {
            try? fm.removeItem(at: oldURL)
            try? fm.removeItem(at: stateURL)
        }
    }

    /// Removes displaced `.SingBoxMenuBar.app.old.*` bundles and `app-swap-state.json`
    /// only when `currentAppURL` holds a trusted SingBoxMenuBar bundle.
    static func cleanupAppSwapArtifacts(
        currentAppURL: URL,
        stateDirectory: URL
    ) {
        guard isTrustedMenuBarApp(at: currentAppURL) else { return }
        let fm = FileManager.default
        let applicationsDir = currentAppURL.deletingLastPathComponent()
        let oldApps = ((try? fm.contentsOfDirectory(at: applicationsDir, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.lastPathComponent.hasPrefix(".SingBoxMenuBar.app.old.") }
        for old in oldApps {
            try? fm.removeItem(at: old)
        }
        try? fm.removeItem(at: stateDirectory.appendingPathComponent("app-swap-state.json"))
    }

    static func isTrustedMenuBarApp(at appURL: URL) -> Bool {
        guard FileManager.default.fileExists(atPath: appURL.path),
              let info = AppUpdateService.readBundleInfo(atAppURL: appURL) else {
            return false
        }
        return info.identifier == AppUpdateService.bundleIdentifier
    }

    /// Moves `source` onto `destination`. When `destination` is occupied it is displaced first
    /// and put back if the second rename fails, so a failed rollback never deletes the old bundle.
    @discardableResult
    private static func restoreDisplacedApp(from source: URL, to destination: URL) -> Bool {
        let fm = FileManager.default
        guard fm.fileExists(atPath: source.path), isTrustedMenuBarApp(at: source) else { return false }
        if fm.fileExists(atPath: destination.path) {
            let displaced = destination.deletingLastPathComponent()
                .appendingPathComponent(".SingBoxMenuBar.app.displaced.\(UUID().uuidString)")
            guard Darwin.rename(destination.path, displaced.path) == 0 else { return false }
            if Darwin.rename(source.path, destination.path) != 0 {
                _ = Darwin.rename(displaced.path, destination.path)
                return false
            }
            try? fm.removeItem(at: displaced)
        } else if Darwin.rename(source.path, destination.path) != 0 {
            return false
        }
        return isTrustedMenuBarApp(at: destination)
    }

    public static func recoverInterruptedAppSwapIfNeeded(applicationsDir: URL = URL(fileURLWithPath: "/Applications", isDirectory: true),
                                                         backupDir: URL = URL(fileURLWithPath: "/Library/Application Support/sing-box-menubar/app-backups", isDirectory: true)) {
        let fm = FileManager.default
        let defaultCurrent = applicationsDir.appendingPathComponent("SingBoxMenuBar.app", isDirectory: true)
        let stateURL = backupDir.appendingPathComponent("app-swap-state.json")
        guard fm.fileExists(atPath: stateURL.path) else {
            // No in-progress swap. Drop displaced bundles left after a finished install.
            if isTrustedMenuBarApp(at: defaultCurrent) {
                let oldApps = ((try? fm.contentsOfDirectory(at: applicationsDir, includingPropertiesForKeys: nil)) ?? [])
                    .filter { $0.lastPathComponent.hasPrefix(".SingBoxMenuBar.app.old.") }
                for old in oldApps { try? fm.removeItem(at: old) }
            }
            return
        }

        let state = (try? Data(contentsOf: stateURL)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: String] } ?? [:]
        let current = URL(fileURLWithPath: state["currentAppPath"] ?? defaultCurrent.path)
        let old = state["oldAppPath"].map { URL(fileURLWithPath: $0) }
        let backup = state["backupAppPath"].map { URL(fileURLWithPath: $0) }

        func clearState() {
            try? fm.removeItem(at: stateURL)
        }

        func restoreFirstAvailable() -> Bool {
            for candidate in [old, backup].compactMap({ $0 }) {
                if restoreDisplacedApp(from: candidate, to: current) { return true }
            }
            let discovered = ((try? fm.contentsOfDirectory(at: applicationsDir, includingPropertiesForKeys: nil)) ?? [])
                .filter { $0.lastPathComponent.hasPrefix(".SingBoxMenuBar.app.old.") }
            for candidate in discovered where restoreDisplacedApp(from: candidate, to: current) {
                return true
            }
            return false
        }

        switch state["phase"] {
        case "verified":
            if isTrustedMenuBarApp(at: current) {
                if let old { try? fm.removeItem(at: old) }
                clearState()
            } else if restoreFirstAvailable() {
                clearState()
            }
        case "prepared":
            // Crash before the first rename: the live app is still the original.
            if isTrustedMenuBarApp(at: current) {
                clearState()
                return
            }
            if restoreFirstAvailable() { clearState() }
        case "oldMoved", "newMoved":
            // oldMoved: the original is parked and the new bundle is not in place yet.
            // newMoved: the new bundle is in place but was not verified; roll it back.
            // State, the old bundle, and the backup stay when every restore attempt fails.
            if restoreFirstAvailable() { clearState() }
        default:
            if !fm.fileExists(atPath: current.path) || !isTrustedMenuBarApp(at: current) {
                if restoreFirstAvailable() { clearState() }
                return
            }
            if let old, fm.fileExists(atPath: old.path) {
                if restoreDisplacedApp(from: old, to: current) { clearState() }
                return
            }
            clearState()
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
            throw CacheDBPathError.notRegularFile(L10n.f("helper_daemon.file_type_symlink", url.path))
        }
        if fileType == S_IFDIR {
            throw CacheDBPathError.notRegularFile(L10n.f("helper_daemon.file_type_directory", url.path))
        }
        if fileType != S_IFREG {
            throw CacheDBPathError.notRegularFile(L10n.f("helper_daemon.file_type_non_regular", url.path))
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
                    userInfo: [NSLocalizedDescriptionKey: L10n.f("helper_daemon.process_exited_early", Int(code), config.logFilePath.path)]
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
                userInfo: [NSLocalizedDescriptionKey: L10n.f("helper_daemon.process_exited", Int(code), config.logFilePath.path)]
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
        fputs("[SingBoxHelper] Detected unexpected sing-box exit (PID \(pid)); restoring managed TUN DNS\n", stderr)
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
                    userInfo: [NSLocalizedDescriptionKey: L10n.f("helper_error.chown_root_failed", errMsg)]
                )
            }
        }

        if Darwin.chmod(tempDest.path, mode) != 0 {
            let errMsg = String(cString: strerror(errno))
            try? fm.removeItem(at: tempDest)
            throw NSError(
                domain: "SingBoxHelper",
                code: Int(errno),
                userInfo: [NSLocalizedDescriptionKey: L10n.f("helper_error.chmod_failed", errMsg)]
            )
        }

        let renameResult = Darwin.rename(tempDest.path, destinationURL.path)
        if renameResult != 0 {
            let errMsg = String(cString: strerror(errno))
            try? fm.removeItem(at: tempDest)
            throw NSError(
                domain: "SingBoxHelper",
                code: Int(errno),
                userInfo: [NSLocalizedDescriptionKey: L10n.f("helper_error.atomic_rename_failed", errMsg)]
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

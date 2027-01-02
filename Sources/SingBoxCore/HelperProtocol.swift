import Foundation

public enum HelperConstants {
    /// Version of the privileged LaunchDaemon shipped inside this App build.
    /// Bump this whenever the helper binary / protocol changes (e.g. 0.4.0 added
    /// the `install-app-update` command; 0.4.2 added TUN-mode system-DNS
    /// adoption/restore; 0.4.3 fixed repeated self-update staging; 0.4.4
    /// excludes virtual/tunnel/bridge services from TUN DNS adoption; 0.5.1
    /// added privileged `export-config` / `apply-config` for cloud config sync;
    /// 0.6.8 preserves sing-box 1.14 `services[type=="api"]` during config sync
    /// and enforces loopback validation on API service `listen`; 0.6.9 validates
    /// self-updates from official release DMGs and adds takeover recovery;
    /// 0.6.11 isolates root app staging from `/Applications/.SingBoxMenuBar.app.staging`
    /// and guards `dittoCopyRootOwned` against same-path self-deletion;
    /// 0.6.12 adds privileged `set-ruleset-update-interval` to safely update remote
    /// rule-set `update_interval` values with validation, backup, and smooth reload;
    /// 0.6.15 adds privileged `rotate-api-secret` to rotate local loopback API secrets
    /// atomically with validation, backup, and safe core reload.
    /// the App compares the installed daemon's reported version against it to
    /// offer a one-click daemon upgrade.
    public static let helperVersion = "0.6.15"

    /// Minimum helper version that supports the `set-ruleset-update-interval` RPC command.
    public static let minimumRuleSetIntervalHelperVersion = SemanticVersion(major: 0, minor: 6, patch: 12)

    /// Minimum helper version that supports the `rotate-api-secret` RPC command.
    public static let minimumRotateAPISecretHelperVersion = SemanticVersion(major: 0, minor: 6, patch: 15)

    /// Returns `true` when `installedVersion` parses as a semantic version `>= 0.6.12`.
    public static func helperSupportsRuleSetIntervalUpdate(installedVersion: String?) -> Bool {
        guard let installedVersion else { return false }
        let trimmed = installedVersion.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let parsed = SemanticVersion(parsing: trimmed) else {
            return false
        }
        return parsed >= minimumRuleSetIntervalHelperVersion
    }

    /// Returns `true` when `installedVersion` parses as a semantic version `>= 0.6.15`.
    public static func helperSupportsRotateAPISecret(installedVersion: String?) -> Bool {
        guard let installedVersion else { return false }
        let trimmed = installedVersion.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let parsed = SemanticVersion(parsing: trimmed) else {
            return false
        }
        return parsed >= minimumRotateAPISecretHelperVersion
    }

    /// Whether an installed helper reporting `1.0.0`-style versions `needsUpgrade`
    /// relative to the helper bundled in this App. An uninstalled helper (nil)
    /// is not an upgrade candidate — it needs a fresh one-click install instead.
    /// Comparison is semantic when both sides parse, with a plain inequality
    /// fallback so an unparseable legacy version string still counts as outdated
    /// rather than silently matching.
    public static func helperNeedsUpgrade(installedVersion: String?) -> Bool {
        guard let installedVersion else { return false }
        let trimmed = installedVersion.trimmingCharacters(in: .whitespacesAndNewlines)
        if let installed = SemanticVersion(parsing: trimmed),
           let current = SemanticVersion(parsing: helperVersion) {
            return installed < current
        }
        return trimmed != helperVersion
    }
    public static let defaultCoreDir = "/Library/Application Support/sing-box-menubar/core"
    public static let defaultSocketPath = "/var/run/com.harder.sing-box-helper.sock"
    public static let launchDaemonLabel = "com.harder.sing-box-daemon"
    public static let launchDaemonPlistPath = "/Library/LaunchDaemons/com.harder.sing-box-daemon.plist"
    public static let installedHelperPath = "/Library/Application Support/sing-box-menubar/bin/SingBoxHelper"
    public static let maxMessageBytes = 65_536

    /// Shared staging directory under the user's Application Support folder used
    /// by both the App and `SingBoxHelper` for `export-config` / `apply-config`.
    public static func defaultSyncStagingDir(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> URL {
        homeDirectory
            .appendingPathComponent("Library/Application Support/SingBoxMenuBar/SyncStaging", isDirectory: true)
    }
}

public enum TakeoverMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case tun
    case systemProxy = "system_proxy"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .tun: return L10n.t("takeover.tun")
        case .systemProxy: return L10n.t("takeover.system_proxy")
        }
    }

    public var runningBadgeTitle: String {
        switch self {
        case .tun: return "TUN RUNNING"
        case .systemProxy: return "PROXY RUNNING"
        }
    }
}

public enum HelperCommand: String, Codable, CaseIterable, Sendable {
    case status
    case start
    case stop
    case restart
    case updateCore = "update-core"
    case rollbackCore = "rollback-core"
    case refreshRuleset = "refresh-ruleset"
    case inspectRulesets = "inspect-rulesets"
    case setRuleSetUpdateInterval = "set-ruleset-update-interval"
    case setTakeoverMode = "set-takeover-mode"
    case installAppUpdate = "install-app-update"
    case exportConfig = "export-config"
    case applyConfig = "apply-config"
    case rotateAPISecret = "rotate-api-secret"
}

public enum HelperErrorCode: String, Codable, Sendable {
    case unknownCommand = "unknown_command"
    case invalidArgument = "invalid_argument"
    case unauthorized = "unauthorized"
    case externalConflict = "external_conflict"
    case binaryNotFound = "binary_not_found"
    case configCheckFailed = "config_check_failed"
    case checksumMismatch = "checksum_mismatch"
    case downloadFailed = "download_failed"
    case noBackupAvailable = "no_backup_available"
    case startupFailed = "startup_failed"
    case startupFailedRolledBack = "startup_failed_rolled_back"
    case noLoopbackProxyInbound = "no_loopback_proxy_inbound"
    case systemProxyFailed = "system_proxy_failed"
    case stagedAppRejected = "staged_app_rejected"
    case stagedConfigRejected = "staged_config_rejected"
    case appUpdateFailed = "app_update_failed"
    case internalError = "internal_error"
}

public enum HelperProtocolValidationError: Error, LocalizedError, Equatable, Sendable {
    case unknownCommand(String)
    case invalidTargetVersion(String)
    case invalidUpdateInterval(String)
    case missingTakeoverMode
    case missingStagedConfigPath
    case messageTooLarge(Int)
    case invalidFraming(String)

    public var code: HelperErrorCode {
        switch self {
        case .unknownCommand:
            return .unknownCommand
        case .invalidTargetVersion, .invalidUpdateInterval, .missingTakeoverMode, .missingStagedConfigPath, .messageTooLarge, .invalidFraming:
            return .invalidArgument
        }
    }

    public var errorDescription: String? {
        switch self {
        case .unknownCommand(let cmd):
            return L10n.f("helper_error.unknown_command", cmd)
        case .invalidTargetVersion(let ver):
            return L10n.f("helper_error.invalid_target_version", ver)
        case .invalidUpdateInterval(let raw):
            return L10n.f("helper_error.invalid_update_interval", raw)
        case .missingTakeoverMode:
            return L10n.t("helper_error.missing_takeover_mode")
        case .missingStagedConfigPath:
            return L10n.t("helper_error.missing_staged_config_path")
        case .messageTooLarge(let bytes):
            return L10n.f("helper_error.message_too_large", bytes)
        case .invalidFraming(let reason):
            return L10n.f("helper_error.invalid_framing", reason)
        }
    }
}

public struct HelperRequest: Codable, Equatable, Sendable {
    public let command: String
    public let targetVersion: String?
    public let mode: TakeoverMode?
    public let stagedAppPath: String?
    public let stagedDMGPath: String?
    public let expectedVersion: String?
    public let stagedConfigPath: String?
    public let preserveLocalAPI: Bool?
    public let updateInterval: String?

    public init(
        command: HelperCommand,
        targetVersion: String? = nil,
        mode: TakeoverMode? = nil,
        stagedAppPath: String? = nil,
        stagedDMGPath: String? = nil,
        expectedVersion: String? = nil,
        stagedConfigPath: String? = nil,
        preserveLocalAPI: Bool? = nil,
        updateInterval: String? = nil
    ) {
        self.command = command.rawValue
        self.targetVersion = targetVersion
        self.mode = mode
        self.stagedAppPath = stagedAppPath
        self.stagedDMGPath = stagedDMGPath
        self.expectedVersion = expectedVersion
        self.stagedConfigPath = stagedConfigPath
        self.preserveLocalAPI = preserveLocalAPI
        self.updateInterval = updateInterval
    }

    public init(
        rawCommand: String,
        targetVersion: String? = nil,
        mode: TakeoverMode? = nil,
        stagedAppPath: String? = nil,
        stagedDMGPath: String? = nil,
        expectedVersion: String? = nil,
        stagedConfigPath: String? = nil,
        preserveLocalAPI: Bool? = nil,
        updateInterval: String? = nil
    ) {
        self.command = rawCommand
        self.targetVersion = targetVersion
        self.mode = mode
        self.stagedAppPath = stagedAppPath
        self.stagedDMGPath = stagedDMGPath
        self.expectedVersion = expectedVersion
        self.stagedConfigPath = stagedConfigPath
        self.preserveLocalAPI = preserveLocalAPI
        self.updateInterval = updateInterval
    }

    public static func setRuleSetUpdateInterval(_ interval: String) -> HelperRequest {
        HelperRequest(command: .setRuleSetUpdateInterval, updateInterval: interval)
    }

    /// Strict semver-like version tag validator that rejects any path traversal or shell metacharacters.
    public static func isValidVersionTag(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 64 else { return false }
        if trimmed.contains("..") || trimmed.contains("/") || trimmed.contains("\\") || trimmed.contains("\0") {
            return false
        }
        guard SemanticVersion(parsing: trimmed) != nil else { return false }
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.-")
        return trimmed.unicodeScalars.allSatisfy { allowed.contains($0) }
    }

    public func validate() -> Result<HelperCommand, HelperProtocolValidationError> {
        let trimmedCmd = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedCmd.contains(".."),
              !trimmedCmd.contains("/"),
              !trimmedCmd.contains("\\"),
              let parsed = HelperCommand(rawValue: trimmedCmd) else {
            return .failure(.unknownCommand(command))
        }

        if let targetVersion {
            let trimmedVer = targetVersion.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedVer.isEmpty && !Self.isValidVersionTag(trimmedVer) {
                return .failure(.invalidTargetVersion(targetVersion))
            }
        }
        if parsed == .setTakeoverMode && mode == nil {
            return .failure(.missingTakeoverMode)
        }
        if parsed == .installAppUpdate {
            let trimmedAppPath = (stagedAppPath ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let trimmedDMGPath = (stagedDMGPath ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let trimmedVersion = (expectedVersion ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmedAppPath.isEmpty && trimmedDMGPath.isEmpty {
                return .failure(.invalidTargetVersion(trimmedVersion))
            }
            if !trimmedVersion.isEmpty && !Self.isValidVersionTag(trimmedVersion) {
                return .failure(.invalidTargetVersion(trimmedVersion))
            }
        }
        if parsed == .exportConfig || parsed == .applyConfig {
            let trimmedPath = (stagedConfigPath ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmedPath.isEmpty {
                return .failure(.missingStagedConfigPath)
            }
        }
        if parsed == .setRuleSetUpdateInterval {
            guard let updateInterval,
                  RuleSetInspector.isValidUpdateInterval(updateInterval) else {
                return .failure(.invalidUpdateInterval(updateInterval ?? ""))
            }
        }
        return .success(parsed)
    }
}

public struct HelperStatusPayload: Codable, Equatable, Sendable {
    public let running: Bool
    public let pid: Int32?
    public let coreVersion: String?
    public let backupVersion: String?
    public let externalConflictPIDs: [Int32]
    public let configPath: String
    public let cacheDBModifiedAt: Date?
    public let helperVersion: String
    public let ruleSetSummary: RuleSetInspectionReport?
    public let takeoverMode: TakeoverMode?
    public let mixedInboundPort: Int?
    /// True when TUN DNS adoption is active (a `tun-dns-backup.json` exists).
    /// Optional + custom-decoded so older/newer App and helper builds stay
    /// wire-compatible in both directions.
    public let tunDNSManaged: Bool?

    public init(
        running: Bool,
        pid: Int32?,
        coreVersion: String?,
        backupVersion: String?,
        externalConflictPIDs: [Int32],
        configPath: String,
        cacheDBModifiedAt: Date?,
        helperVersion: String = HelperConstants.helperVersion,
        ruleSetSummary: RuleSetInspectionReport? = nil,
        takeoverMode: TakeoverMode? = nil,
        mixedInboundPort: Int? = nil,
        tunDNSManaged: Bool? = nil
    ) {
        self.running = running
        self.pid = pid
        self.coreVersion = coreVersion
        self.backupVersion = backupVersion
        self.externalConflictPIDs = externalConflictPIDs
        self.configPath = configPath
        self.cacheDBModifiedAt = cacheDBModifiedAt
        self.helperVersion = helperVersion
        self.ruleSetSummary = ruleSetSummary
        self.takeoverMode = takeoverMode
        self.mixedInboundPort = mixedInboundPort
        self.tunDNSManaged = tunDNSManaged
    }

    private enum CodingKeys: String, CodingKey {
        case running, pid, coreVersion, backupVersion, externalConflictPIDs
        case configPath, cacheDBModifiedAt, helperVersion
        case ruleSetSummary, takeoverMode, mixedInboundPort, tunDNSManaged
    }

    /// Custom decoder: older payloads without `tunDNSManaged` (and any field
    /// added after a payload was produced) decode as nil instead of failing,
    /// keeping the wire protocol backward/forward compatible.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.running = try container.decode(Bool.self, forKey: .running)
        self.pid = try container.decodeIfPresent(Int32.self, forKey: .pid)
        self.coreVersion = try container.decodeIfPresent(String.self, forKey: .coreVersion)
        self.backupVersion = try container.decodeIfPresent(String.self, forKey: .backupVersion)
        self.externalConflictPIDs = try container.decodeIfPresent([Int32].self, forKey: .externalConflictPIDs) ?? []
        self.configPath = try container.decode(String.self, forKey: .configPath)
        self.cacheDBModifiedAt = try container.decodeIfPresent(Date.self, forKey: .cacheDBModifiedAt)
        self.helperVersion = try container.decodeIfPresent(String.self, forKey: .helperVersion)
            ?? HelperConstants.helperVersion
        self.ruleSetSummary = try container.decodeIfPresent(RuleSetInspectionReport.self, forKey: .ruleSetSummary)
        self.takeoverMode = try container.decodeIfPresent(TakeoverMode.self, forKey: .takeoverMode)
        self.mixedInboundPort = try container.decodeIfPresent(Int.self, forKey: .mixedInboundPort)
        self.tunDNSManaged = try container.decodeIfPresent(Bool.self, forKey: .tunDNSManaged)
    }
}

public struct HelperResponse: Codable, Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    public let ok: Bool
    public let code: String?
    public let message: String?
    public let status: HelperStatusPayload?
    public let steps: [String]?
    /// True when the update installed a new SingBoxHelper and scheduled a daemon restart.
    public let helperRestarted: Bool?
    /// True when the managed sing-box core was running before the update began (so the App can resume it).
    public let wasCoreRunning: Bool?
    /// Newly generated local API secret returned exclusively by `rotate-api-secret` over same-UID UDS.
    /// Never logged or exposed in `description` / `debugDescription`.
    public let rotatedAPISecret: String?

    public init(
        ok: Bool,
        code: String? = nil,
        message: String? = nil,
        status: HelperStatusPayload? = nil,
        steps: [String]? = nil,
        helperRestarted: Bool? = nil,
        wasCoreRunning: Bool? = nil,
        rotatedAPISecret: String? = nil
    ) {
        self.ok = ok
        self.code = code
        self.message = message
        self.status = status
        self.steps = steps
        self.helperRestarted = helperRestarted
        self.wasCoreRunning = wasCoreRunning
        self.rotatedAPISecret = rotatedAPISecret
    }

    private enum CodingKeys: String, CodingKey {
        case ok, code, message, status, steps, helperRestarted, wasCoreRunning, rotatedAPISecret
    }

    /// Custom decoder ensuring backward/forward compatibility when optional fields
    /// (such as `rotatedAPISecret`) are omitted by older helper builds.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.ok = try container.decode(Bool.self, forKey: .ok)
        self.code = try container.decodeIfPresent(String.self, forKey: .code)
        self.message = try container.decodeIfPresent(String.self, forKey: .message)
        self.status = try container.decodeIfPresent(HelperStatusPayload.self, forKey: .status)
        self.steps = try container.decodeIfPresent([String].self, forKey: .steps)
        self.helperRestarted = try container.decodeIfPresent(Bool.self, forKey: .helperRestarted)
        self.wasCoreRunning = try container.decodeIfPresent(Bool.self, forKey: .wasCoreRunning)
        self.rotatedAPISecret = try container.decodeIfPresent(String.self, forKey: .rotatedAPISecret)
    }

    public var description: String {
        let secretMarker = rotatedAPISecret == nil ? "nil" : "[REDACTED]"
        return "HelperResponse(ok: \(ok), code: \(code ?? "nil"), message: \(message ?? "nil"), steps: \(steps?.count ?? 0), helperRestarted: \(String(describing: helperRestarted)), wasCoreRunning: \(String(describing: wasCoreRunning)), rotatedAPISecret: \(secretMarker))"
    }

    public var debugDescription: String {
        description
    }

    public static func success(
        message: String? = nil,
        status: HelperStatusPayload? = nil,
        steps: [String]? = nil,
        helperRestarted: Bool? = nil,
        wasCoreRunning: Bool? = nil,
        rotatedAPISecret: String? = nil
    ) -> HelperResponse {
        HelperResponse(
            ok: true,
            code: nil,
            message: message,
            status: status,
            steps: steps,
            helperRestarted: helperRestarted,
            wasCoreRunning: wasCoreRunning,
            rotatedAPISecret: rotatedAPISecret
        )
    }

    public static func failure(
        code: HelperErrorCode,
        message: String,
        status: HelperStatusPayload? = nil,
        steps: [String]? = nil,
        helperRestarted: Bool? = nil,
        wasCoreRunning: Bool? = nil
    ) -> HelperResponse {
        HelperResponse(
            ok: false,
            code: code.rawValue,
            message: message,
            status: status,
            steps: steps,
            helperRestarted: helperRestarted,
            wasCoreRunning: wasCoreRunning,
            rotatedAPISecret: nil
        )
    }
}

public enum HelperWireCodec {
    private static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }

    private static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    public static func encodeLine<T: Encodable>(_ value: T) throws -> Data {
        var data = try makeEncoder().encode(value)
        guard data.count < HelperConstants.maxMessageBytes else {
            throw HelperProtocolValidationError.messageTooLarge(data.count)
        }
        // JSONEncoder without .prettyPrinted produces single-line JSON; append LF delimiter.
        data.append(0x0A)
        return data
    }

    public static func decodeLine<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        guard data.count <= HelperConstants.maxMessageBytes else {
            throw HelperProtocolValidationError.messageTooLarge(data.count)
        }
        var slice = data
        while let last = slice.last, last == 0x0A || last == 0x0D {
            slice.removeLast()
        }
        guard !slice.isEmpty else {
            throw HelperProtocolValidationError.invalidFraming(L10n.t("helper_error.empty_message"))
        }
        do {
            return try makeDecoder().decode(type, from: slice)
        } catch {
            throw HelperProtocolValidationError.invalidFraming(error.localizedDescription)
        }
    }
}

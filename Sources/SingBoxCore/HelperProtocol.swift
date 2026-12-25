import Foundation

public enum HelperConstants {
    public static let helperVersion = "0.3.0"
    public static let defaultCoreDir = "/Library/Application Support/sing-box-menubar/core"
    public static let defaultSocketPath = "/var/run/com.harder.sing-box-helper.sock"
    public static let launchDaemonLabel = "com.harder.sing-box-daemon"
    public static let launchDaemonPlistPath = "/Library/LaunchDaemons/com.harder.sing-box-daemon.plist"
    public static let installedHelperPath = "/Library/Application Support/sing-box-menubar/bin/SingBoxHelper"
    public static let maxMessageBytes = 65_536
}

public enum TakeoverMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case tun
    case systemProxy = "system_proxy"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .tun: return "TUN"
        case .systemProxy: return "系统代理"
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
    case setTakeoverMode = "set-takeover-mode"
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
    case internalError = "internal_error"
}

public enum HelperProtocolValidationError: Error, LocalizedError, Equatable, Sendable {
    case unknownCommand(String)
    case invalidTargetVersion(String)
    case missingTakeoverMode
    case messageTooLarge(Int)
    case invalidFraming(String)

    public var code: HelperErrorCode {
        switch self {
        case .unknownCommand:
            return .unknownCommand
        case .invalidTargetVersion, .missingTakeoverMode, .messageTooLarge, .invalidFraming:
            return .invalidArgument
        }
    }

    public var errorDescription: String? {
        switch self {
        case .unknownCommand(let cmd):
            return "不支持的守护命令：\(cmd)"
        case .invalidTargetVersion(let ver):
            return "非法版本号参数（已拒绝）：\(ver)"
        case .missingTakeoverMode:
            return "切换接管模式缺少有效的 mode 参数（需为 tun 或 system_proxy）"
        case .messageTooLarge(let bytes):
            return "请求消息超出大小限制（\(bytes) bytes）"
        case .invalidFraming(let reason):
            return "协议帧格式无效：\(reason)"
        }
    }
}

public struct HelperRequest: Codable, Equatable, Sendable {
    public let command: String
    public let targetVersion: String?
    public let mode: TakeoverMode?

    public init(command: HelperCommand, targetVersion: String? = nil, mode: TakeoverMode? = nil) {
        self.command = command.rawValue
        self.targetVersion = targetVersion
        self.mode = mode
    }

    public init(rawCommand: String, targetVersion: String? = nil, mode: TakeoverMode? = nil) {
        self.command = rawCommand
        self.targetVersion = targetVersion
        self.mode = mode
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
        mixedInboundPort: Int? = nil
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
    }
}

public struct HelperResponse: Codable, Equatable, Sendable {
    public let ok: Bool
    public let code: String?
    public let message: String?
    public let status: HelperStatusPayload?
    public let steps: [String]?

    public init(
        ok: Bool,
        code: String? = nil,
        message: String? = nil,
        status: HelperStatusPayload? = nil,
        steps: [String]? = nil
    ) {
        self.ok = ok
        self.code = code
        self.message = message
        self.status = status
        self.steps = steps
    }

    public static func success(
        message: String? = nil,
        status: HelperStatusPayload? = nil,
        steps: [String]? = nil
    ) -> HelperResponse {
        HelperResponse(ok: true, code: nil, message: message, status: status, steps: steps)
    }

    public static func failure(
        code: HelperErrorCode,
        message: String,
        status: HelperStatusPayload? = nil,
        steps: [String]? = nil
    ) -> HelperResponse {
        HelperResponse(ok: false, code: code.rawValue, message: message, status: status, steps: steps)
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
            throw HelperProtocolValidationError.invalidFraming("空消息")
        }
        do {
            return try makeDecoder().decode(type, from: slice)
        } catch {
            throw HelperProtocolValidationError.invalidFraming(error.localizedDescription)
        }
    }
}

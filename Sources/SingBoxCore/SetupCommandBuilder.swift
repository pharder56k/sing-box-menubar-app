import Darwin
import Foundation

public enum SetupCommandBuilderError: Error, LocalizedError, Equatable, Sendable {
    case invalidPath(String)
    case invalidUsername(String)
    case containsNullByte

    public var errorDescription: String? {
        switch self {
        case .invalidPath(let desc):
            return L10n.f("core_error.setup_invalid_path", desc)
        case .invalidUsername(let name):
            return L10n.f("core_error.setup_invalid_username", name)
        case .containsNullByte:
            return L10n.t("core_error.setup_null_byte")
        }
    }
}

public struct OneClickSetupPlan: Equatable, Sendable {
    public let prepareScriptPath: String
    public let installScriptPath: String
    public let sourceConfigPath: String
    public let helperBinaryPath: String
    public let coreBinaryPath: String?
    public let allowedUID: uid_t
    public let targetUsername: String

    public init(
        prepareScriptPath: String,
        installScriptPath: String,
        sourceConfigPath: String,
        helperBinaryPath: String,
        coreBinaryPath: String?,
        allowedUID: uid_t,
        targetUsername: String
    ) {
        self.prepareScriptPath = prepareScriptPath
        self.installScriptPath = installScriptPath
        self.sourceConfigPath = sourceConfigPath
        self.helperBinaryPath = helperBinaryPath
        self.coreBinaryPath = coreBinaryPath
        self.allowedUID = allowedUID
        self.targetUsername = targetUsername
    }
}

/// Builds strictly escaped shell & AppleScript commands for one-click admin privilege escalation
/// (`do shell script ... with administrator privileges`) without `sudoers` or command injection risks.
public enum SetupCommandBuilder {
    /// Strict POSIX sh single-quote escaping: wraps value in `'...'` and encodes every `'` as `'\''`.
    public static func shellSingleQuote(_ value: String) throws -> String {
        guard !value.contains("\0") else {
            throw SetupCommandBuilderError.containsNullByte
        }
        let escaped = value.replacingOccurrences(of: "'", with: "'\\''")
        return "'\(escaped)'"
    }

    /// Escapes a string for safe embedding inside an AppleScript double-quoted string literal.
    public static func appleScriptStringLiteral(_ value: String) throws -> String {
        guard !value.contains("\0") else {
            throw SetupCommandBuilderError.containsNullByte
        }
        var out = ""
        out.reserveCapacity(value.count + 16)
        for ch in value {
            switch ch {
            case "\\":
                out += "\\\\"
            case "\"":
                out += "\\\""
            case "\n":
                out += "\\n"
            case "\r":
                out += "\\r"
            case "\t":
                out += "\\t"
            default:
                out.append(ch)
            }
        }
        return "\"\(out)\""
    }

    private static func validateAbsolutePath(_ raw: String, label: String) throws -> String {
        guard !raw.contains("\0") else {
            throw SetupCommandBuilderError.containsNullByte
        }
        guard !raw.isEmpty, raw.hasPrefix("/") else {
            throw SetupCommandBuilderError.invalidPath("\(label): \(raw)")
        }
        return raw
    }

    private static func validateUsername(_ raw: String) throws -> String {
        guard !raw.isEmpty, raw.count <= 64 else {
            throw SetupCommandBuilderError.invalidUsername(raw)
        }
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-")
        guard raw.unicodeScalars.allSatisfy({ allowed.contains($0) }) else {
            throw SetupCommandBuilderError.invalidUsername(raw)
        }
        return raw
    }

    public static func buildShellCommand(plan: OneClickSetupPlan) throws -> String {
        let preparePath = try validateAbsolutePath(plan.prepareScriptPath, label: "prepareScriptPath")
        let installPath = try validateAbsolutePath(plan.installScriptPath, label: "installScriptPath")
        let sourceConfig = try validateAbsolutePath(plan.sourceConfigPath, label: "sourceConfigPath")
        let helperBin = try validateAbsolutePath(plan.helperBinaryPath, label: "helperBinaryPath")
        let username = try validateUsername(plan.targetUsername)
        let uidString = String(plan.allowedUID)

        let qUID = try shellSingleQuote(uidString)
        let qUser = try shellSingleQuote(username)
        let qPrepare = try shellSingleQuote(preparePath)
        let qSource = try shellSingleQuote(sourceConfig)
        let qInstall = try shellSingleQuote(installPath)
        let qHelper = try shellSingleQuote(helperBin)

        var installArgs = [
            "/bin/bash",
            qInstall,
            "--helper-bin",
            qHelper,
            "--allowed-uid",
            qUID
        ]

        if let corePath = plan.coreBinaryPath, !corePath.isEmpty {
            let validCore = try validateAbsolutePath(corePath, label: "coreBinaryPath")
            installArgs.append("--core-bin")
            installArgs.append(try shellSingleQuote(validCore))
        }

        let prepareCmd = "SUDO_UID=\(qUID) SUDO_USER=\(qUser) /usr/bin/python3 \(qPrepare) --source \(qSource) --store-keychain"
        let installCmd = installArgs.joined(separator: " ")
        return "\(prepareCmd) && \(installCmd)"
    }

    public static func buildAppleScriptSource(plan: OneClickSetupPlan) throws -> String {
        let shellCmd = try buildShellCommand(plan: plan)
        let quotedScript = try appleScriptStringLiteral(shellCmd)
        return "do shell script \(quotedScript) with administrator privileges"
    }

    // MARK: - In-place LaunchDaemon upgrade (no core/config changes)

    /// Builds the shell command that reinstalls ONLY the bundled SingBoxHelper
    /// via `install-daemon.sh --helper-bin ... --allowed-uid ...`.
    /// Deliberately omits `--core-bin` (and any config preparation) so an
    /// upgrade of an already-installed daemon never touches the managed
    /// sing-box core binary or `config.json`.
    public static func buildDaemonUpgradeShellCommand(
        installScriptPath: String,
        helperBinaryPath: String,
        allowedUID: uid_t
    ) throws -> String {
        let installPath = try validateAbsolutePath(installScriptPath, label: "installScriptPath")
        let helperBin = try validateAbsolutePath(helperBinaryPath, label: "helperBinaryPath")
        let qInstall = try shellSingleQuote(installPath)
        let qHelper = try shellSingleQuote(helperBin)
        let qUID = try shellSingleQuote(String(allowedUID))
        return "/bin/bash \(qInstall) --helper-bin \(qHelper) --allowed-uid \(qUID)"
    }

    /// AppleScript source for the daemon-upgrade shell command, wrapped in a
    /// single `do shell script ... with administrator privileges` prompt.
    public static func buildDaemonUpgradeAppleScriptSource(
        installScriptPath: String,
        helperBinaryPath: String,
        allowedUID: uid_t
    ) throws -> String {
        let shellCmd = try buildDaemonUpgradeShellCommand(
            installScriptPath: installScriptPath,
            helperBinaryPath: helperBinaryPath,
            allowedUID: allowedUID
        )
        let quotedScript = try appleScriptStringLiteral(shellCmd)
        return "do shell script \(quotedScript) with administrator privileges"
    }
}

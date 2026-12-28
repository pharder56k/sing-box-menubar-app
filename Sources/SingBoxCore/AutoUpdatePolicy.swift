import Foundation

/// Immutable snapshot of runtime & policy signals evaluated by `AutoUpdatePolicy`.
public struct AutoUpdateEligibilityContext: Equatable, Sendable {
    public let autoInstallEnabled: Bool
    public let hasUpdate: Bool
    public let targetVersion: String?
    public let isBusy: Bool
    public let isPanelVisible: Bool
    public let isSettingsVisible: Bool
    public let isHelperReady: Bool
    public let hasExternalConflict: Bool
    public let failedVersionInSession: String?

    public init(
        autoInstallEnabled: Bool,
        hasUpdate: Bool,
        targetVersion: String?,
        isBusy: Bool,
        isPanelVisible: Bool,
        isSettingsVisible: Bool,
        isHelperReady: Bool,
        hasExternalConflict: Bool = false,
        failedVersionInSession: String? = nil
    ) {
        self.autoInstallEnabled = autoInstallEnabled
        self.hasUpdate = hasUpdate
        self.targetVersion = targetVersion
        self.isBusy = isBusy
        self.isPanelVisible = isPanelVisible
        self.isSettingsVisible = isSettingsVisible
        self.isHelperReady = isHelperReady
        self.hasExternalConflict = hasExternalConflict
        self.failedVersionInSession = failedVersionInSession
    }
}

/// Deterministic decision returned by `AutoUpdatePolicy`.
public enum AutoUpdateDecision: Equatable, Sendable {
    case disabled
    case noUpdate
    case blockedHelperUnavailable
    case blockedExternalConflict
    case circuitBroken(version: String)
    case deferredUntilIdle(version: String)
    case proceed(version: String)
}

/// Pure, UI-free policy engine governing silent idle auto-updates for both the App
/// bundle (`install-app-update`) and the managed `sing-box` core (`update-core`).
public enum AutoUpdatePolicy {
    /// Minimum LaunchDaemon helper version that implements `install-app-update`.
    public static let minimumSelfInstallHelperVersion = SemanticVersion(major: 0, minor: 4, patch: 0)

    /// Returns `true` when `installedVersion` parses as a valid semantic version `>= 0.4.0`.
    public static func helperSupportsSelfInstall(installedVersion: String?) -> Bool {
        guard let installedVersion else { return false }
        let trimmed = installedVersion.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let parsed = SemanticVersion(parsing: trimmed) else {
            return false
        }
        return parsed >= minimumSelfInstallHelperVersion
    }

    /// Evaluates whether the App should automatically download, verify, stage, and install
    /// a pending App update via the LaunchDaemon helper.
    public static func evaluateAppAutoInstall(_ ctx: AutoUpdateEligibilityContext) -> AutoUpdateDecision {
        evaluate(ctx, enforceExternalConflictCheck: false)
    }

    /// Evaluates whether the managed `sing-box` core should automatically perform a verified
    /// `update-core` transaction while idle.
    public static func evaluateCoreAutoUpdate(_ ctx: AutoUpdateEligibilityContext) -> AutoUpdateDecision {
        evaluate(ctx, enforceExternalConflictCheck: true)
    }

    private static func evaluate(
        _ ctx: AutoUpdateEligibilityContext,
        enforceExternalConflictCheck: Bool
    ) -> AutoUpdateDecision {
        guard ctx.autoInstallEnabled else {
            return .disabled
        }
        guard ctx.hasUpdate, let rawVersion = ctx.targetVersion else {
            return .noUpdate
        }
        let trimmedVersion = rawVersion.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedVersion.isEmpty else {
            return .noUpdate
        }
        if let failed = ctx.failedVersionInSession?.trimmingCharacters(in: .whitespacesAndNewlines),
           !failed.isEmpty,
           failed == trimmedVersion {
            return .circuitBroken(version: trimmedVersion)
        }
        guard ctx.isHelperReady else {
            return .blockedHelperUnavailable
        }
        if enforceExternalConflictCheck && ctx.hasExternalConflict {
            return .blockedExternalConflict
        }
        if ctx.isBusy || ctx.isPanelVisible || ctx.isSettingsVisible {
            return .deferredUntilIdle(version: trimmedVersion)
        }
        return .proceed(version: trimmedVersion)
    }
}

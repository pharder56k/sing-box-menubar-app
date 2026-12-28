import Foundation

/// Snapshot of runtime signals evaluated when deciding whether to auto-push local
/// `sing-box` core config changes to cloud sync.
public struct CloudAutoCorePushContext: Equatable, Sendable {
    public let syncEnabled: Bool
    public let includeCoreConfig: Bool
    public let isHelperReady: Bool
    public let isEncryptionReady: Bool
    public let hasConflict: Bool
    public let isBusy: Bool
    public let hasCoreConfigChange: Bool

    public init(
        syncEnabled: Bool,
        includeCoreConfig: Bool,
        isHelperReady: Bool,
        isEncryptionReady: Bool,
        hasConflict: Bool = false,
        isBusy: Bool = false,
        hasCoreConfigChange: Bool
    ) {
        self.syncEnabled = syncEnabled
        self.includeCoreConfig = includeCoreConfig
        self.isHelperReady = isHelperReady
        self.isEncryptionReady = isEncryptionReady
        self.hasConflict = hasConflict
        self.isBusy = isBusy
        self.hasCoreConfigChange = hasCoreConfigChange
    }
}

public enum CloudAutoCorePushDecision: Equatable, Sendable {
    case disabled
    case blockedHelperUnavailable
    case blockedEncryptionMissing
    case blockedConflict
    case busy
    case noChange
    case proceed
}

/// Snapshot of runtime signals evaluated when deciding whether to auto-apply a remote
/// `sing-box` core config update while idle (`auto_when_idle`).
public struct CloudAutoCoreApplyContext: Equatable, Sendable {
    public let syncEnabled: Bool
    public let includeCoreConfig: Bool
    public let autoApplyEnabled: Bool
    public let hasRemoteCoreUpdate: Bool
    public let remoteRevision: Int?
    public let isHelperReady: Bool
    public let isEncryptionReady: Bool
    public let hasExternalConflict: Bool
    public let hasConflict: Bool
    public let isBusy: Bool
    public let isPanelVisible: Bool
    public let isSettingsVisible: Bool
    public let failedRevisionInSession: Int?

    public init(
        syncEnabled: Bool,
        includeCoreConfig: Bool,
        autoApplyEnabled: Bool,
        hasRemoteCoreUpdate: Bool,
        remoteRevision: Int?,
        isHelperReady: Bool,
        isEncryptionReady: Bool,
        hasExternalConflict: Bool = false,
        hasConflict: Bool = false,
        isBusy: Bool = false,
        isPanelVisible: Bool = false,
        isSettingsVisible: Bool = false,
        failedRevisionInSession: Int? = nil
    ) {
        self.syncEnabled = syncEnabled
        self.includeCoreConfig = includeCoreConfig
        self.autoApplyEnabled = autoApplyEnabled
        self.hasRemoteCoreUpdate = hasRemoteCoreUpdate
        self.remoteRevision = remoteRevision
        self.isHelperReady = isHelperReady
        self.isEncryptionReady = isEncryptionReady
        self.hasExternalConflict = hasExternalConflict
        self.hasConflict = hasConflict
        self.isBusy = isBusy
        self.isPanelVisible = isPanelVisible
        self.isSettingsVisible = isSettingsVisible
        self.failedRevisionInSession = failedRevisionInSession
    }
}

public enum CloudAutoCoreApplyDecision: Equatable, Sendable {
    case disabled
    case noUpdate
    case blockedHelperUnavailable
    case blockedEncryptionMissing
    case blockedExternalConflict
    case blockedConflict
    case circuitBroken(revision: Int)
    case deferredUntilIdle(revision: Int)
    case proceed(revision: Int)
}

/// Pure, UI-free policy engine governing bidirectional automatic `sing-box` core config sync.
public enum CloudAutoSyncPolicy {
    public static func evaluateAutoCorePush(_ ctx: CloudAutoCorePushContext) -> CloudAutoCorePushDecision {
        guard ctx.syncEnabled && ctx.includeCoreConfig else {
            return .disabled
        }
        guard ctx.hasCoreConfigChange else {
            return .noChange
        }
        guard !ctx.hasConflict else {
            return .blockedConflict
        }
        guard ctx.isHelperReady else {
            return .blockedHelperUnavailable
        }
        guard ctx.isEncryptionReady else {
            return .blockedEncryptionMissing
        }
        guard !ctx.isBusy else {
            return .busy
        }
        return .proceed
    }

    public static func evaluateAutoCoreApply(_ ctx: CloudAutoCoreApplyContext) -> CloudAutoCoreApplyDecision {
        guard ctx.syncEnabled && ctx.includeCoreConfig && ctx.autoApplyEnabled else {
            return .disabled
        }
        guard ctx.hasRemoteCoreUpdate, let rev = ctx.remoteRevision, rev > 0 else {
            return .noUpdate
        }
        if ctx.failedRevisionInSession == rev {
            return .circuitBroken(revision: rev)
        }
        guard !ctx.hasConflict else {
            return .blockedConflict
        }
        guard ctx.isHelperReady else {
            return .blockedHelperUnavailable
        }
        guard ctx.isEncryptionReady else {
            return .blockedEncryptionMissing
        }
        guard !ctx.hasExternalConflict else {
            return .blockedExternalConflict
        }
        if ctx.isBusy || ctx.isPanelVisible || ctx.isSettingsVisible {
            return .deferredUntilIdle(revision: rev)
        }
        return .proceed(revision: rev)
    }
}

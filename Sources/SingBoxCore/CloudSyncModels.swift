import Foundation

public enum SyncBackendKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case disabled
    case icloudDrive = "icloudDrive"
    case webdav

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .disabled: return L10n.t("sync_backend.disabled")
        case .icloudDrive: return "iCloud Drive"
        case .webdav: return "WebDAV"
        }
    }

    public var shortDescription: String {
        switch self {
        case .disabled: return L10n.t("sync_backend.disabled.desc")
        case .icloudDrive: return L10n.t("sync_backend.icloud.desc")
        case .webdav: return L10n.t("sync_backend.webdav.desc")
        }
    }
}

public struct SyncAppProfileSnapshot: Codable, Equatable, Sendable {
    public var schemaVersion: Int
    public var panelTheme: PanelTheme
    public var appearanceMode: AppearanceMode
    public var appLanguage: AppLanguage
    public var showMenuBarSpeed: Bool
    public var showUpdateBadge: Bool
    public var showQuotaBars: Bool
    public var showSessionTraffic: Bool
    public var groupOrder: [String]
    public var hiddenGroupTags: [String]
    public var expandedGroupTags: [String]
    public var proxyEnvTemplate: String
    public var subscriptionSources: [SubscriptionSourceConfig]
    public var subscriptionRefreshFrequency: SubscriptionRefreshFrequency

    public init(
        schemaVersion: Int = 1,
        panelTheme: PanelTheme = .liquidKinetic,
        appearanceMode: AppearanceMode = .system,
        appLanguage: AppLanguage = .system,
        showMenuBarSpeed: Bool = true,
        showUpdateBadge: Bool = true,
        showQuotaBars: Bool = true,
        showSessionTraffic: Bool = true,
        groupOrder: [String] = [],
        hiddenGroupTags: [String] = [],
        expandedGroupTags: [String] = [],
        proxyEnvTemplate: String = AppSettings.defaultProxyEnvTemplate,
        subscriptionSources: [SubscriptionSourceConfig] = [],
        subscriptionRefreshFrequency: SubscriptionRefreshFrequency = .every60Minutes
    ) {
        self.schemaVersion = schemaVersion
        self.panelTheme = panelTheme
        self.appearanceMode = appearanceMode
        self.appLanguage = appLanguage
        self.showMenuBarSpeed = showMenuBarSpeed
        self.showUpdateBadge = showUpdateBadge
        self.showQuotaBars = showQuotaBars
        self.showSessionTraffic = showSessionTraffic
        self.groupOrder = groupOrder
        self.hiddenGroupTags = hiddenGroupTags
        self.expandedGroupTags = expandedGroupTags
        self.proxyEnvTemplate = proxyEnvTemplate
        self.subscriptionSources = subscriptionSources
        self.subscriptionRefreshFrequency = subscriptionRefreshFrequency
    }

    enum CodingKeys: String, CodingKey {
        case schemaVersion, panelTheme, appearanceMode, appLanguage, showMenuBarSpeed, showUpdateBadge
        case showQuotaBars, showSessionTraffic, groupOrder, hiddenGroupTags, expandedGroupTags
        case proxyEnvTemplate, subscriptionSources, subscriptionRefreshFrequency
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
        panelTheme = try c.decodeIfPresent(PanelTheme.self, forKey: .panelTheme) ?? .liquidKinetic
        appearanceMode = try c.decodeIfPresent(AppearanceMode.self, forKey: .appearanceMode) ?? .system
        appLanguage = try c.decodeIfPresent(AppLanguage.self, forKey: .appLanguage) ?? .system
        showMenuBarSpeed = try c.decodeIfPresent(Bool.self, forKey: .showMenuBarSpeed) ?? true
        showUpdateBadge = try c.decodeIfPresent(Bool.self, forKey: .showUpdateBadge) ?? true
        showQuotaBars = try c.decodeIfPresent(Bool.self, forKey: .showQuotaBars) ?? true
        showSessionTraffic = try c.decodeIfPresent(Bool.self, forKey: .showSessionTraffic) ?? true
        groupOrder = try c.decodeIfPresent([String].self, forKey: .groupOrder) ?? []
        hiddenGroupTags = try c.decodeIfPresent([String].self, forKey: .hiddenGroupTags) ?? []
        expandedGroupTags = try c.decodeIfPresent([String].self, forKey: .expandedGroupTags) ?? []
        proxyEnvTemplate = try c.decodeIfPresent(String.self, forKey: .proxyEnvTemplate) ?? AppSettings.defaultProxyEnvTemplate
        subscriptionSources = try c.decodeIfPresent([SubscriptionSourceConfig].self, forKey: .subscriptionSources) ?? []
        subscriptionRefreshFrequency = try c.decodeIfPresent(SubscriptionRefreshFrequency.self, forKey: .subscriptionRefreshFrequency) ?? .every60Minutes
    }
}

public struct SyncManifest: Codable, Equatable, Sendable {
    public var schemaVersion: Int
    public var revision: Int
    public var updatedAt: Date
    public var deviceName: String
    public var encrypted: Bool
    public var appProfileFile: String?
    public var appProfileSHA256: String?
    public var coreConfigFile: String?
    public var coreConfigSHA256: String?
    /// SHA-256 of canonical JSON after stripping machine-local `experimental.clash_api`
    /// and `services[type=="api"]`.
    /// Optional for full backward compatibility with manifests written by earlier versions.
    public var coreConfigNormalizedSHA256: String?

    public init(
        schemaVersion: Int = 1,
        revision: Int,
        updatedAt: Date,
        deviceName: String,
        encrypted: Bool,
        appProfileFile: String? = nil,
        appProfileSHA256: String? = nil,
        coreConfigFile: String? = nil,
        coreConfigSHA256: String? = nil,
        coreConfigNormalizedSHA256: String? = nil
    ) {
        self.schemaVersion = schemaVersion
        self.revision = revision
        self.updatedAt = updatedAt
        self.deviceName = deviceName
        self.encrypted = encrypted
        self.appProfileFile = appProfileFile
        self.appProfileSHA256 = appProfileSHA256
        self.coreConfigFile = coreConfigFile
        self.coreConfigSHA256 = coreConfigSHA256
        self.coreConfigNormalizedSHA256 = coreConfigNormalizedSHA256
    }
}

public enum SyncComparisonState: Equatable, Sendable {
    case noRemote
    case inSync
    case remoteNewer
    case localNewer
    case diverged
}

public struct CloudSyncInspection: Equatable, Sendable {
    public var backend: SyncBackendKind
    public var remoteManifest: SyncManifest?
    public var comparison: SyncComparisonState
    public var hasRemoteAppProfileUpdate: Bool
    public var hasRemoteCoreConfigUpdate: Bool
    public var checkedAt: Date

    public init(
        backend: SyncBackendKind,
        remoteManifest: SyncManifest?,
        comparison: SyncComparisonState,
        hasRemoteAppProfileUpdate: Bool,
        hasRemoteCoreConfigUpdate: Bool,
        checkedAt: Date
    ) {
        self.backend = backend
        self.remoteManifest = remoteManifest
        self.comparison = comparison
        self.hasRemoteAppProfileUpdate = hasRemoteAppProfileUpdate
        self.hasRemoteCoreConfigUpdate = hasRemoteCoreConfigUpdate
        self.checkedAt = checkedAt
    }
}

public enum CloudSyncError: Error, LocalizedError, Equatable, Sendable {
    case invalidPath(String)
    case icloudUnavailable
    case directoryNotWritable(String)
    case invalidFilename(String)
    case fileNotFound(String)
    case invalidWebDAVURL
    case unsupportedScheme(String)
    case authenticationFailed
    case networkError(String)
    case httpStatus(Int)
    case missingPassphrase
    case encryptionRequiredForCoreConfig
    case decryptionFailed
    case incompatibleVersion(Int)
    case invalidManifest
    case invalidData(String)
    case conflictDetected(remoteDevice: String, remoteUpdatedAt: Date, remoteRevision: Int)
    case remoteFileMissing(String)
    case remoteETagRequired
    case hashMismatch(field: String)

    public var errorDescription: String? {
        switch self {
        case .invalidPath(let p): return L10n.f("sync_error.invalid_path", p)
        case .icloudUnavailable: return L10n.t("sync_error.icloud_unavailable")
        case .directoryNotWritable(let p): return L10n.f("sync_error.dir_not_writable", p)
        case .invalidFilename(let n): return L10n.f("sync_error.invalid_filename", n)
        case .fileNotFound(let n): return L10n.f("sync_error.file_not_found", n)
        case .invalidWebDAVURL: return L10n.t("sync_error.invalid_webdav_url")
        case .unsupportedScheme(let s):
            return L10n.f("sync_error.unsupported_scheme", s.isEmpty ? L10n.t("common.empty_paren") : s)
        case .authenticationFailed: return L10n.t("sync_error.auth_failed")
        case .networkError(let m): return L10n.f("sync_error.network", m)
        case .httpStatus(let c): return L10n.f("sync_error.http_status", c)
        case .missingPassphrase: return L10n.t("sync_error.missing_passphrase")
        case .encryptionRequiredForCoreConfig: return L10n.t("sync_error.encryption_required_for_core_config")
        case .decryptionFailed: return L10n.t("sync_error.decryption_failed")
        case .incompatibleVersion(let v): return L10n.f("sync_error.incompatible_version", v)
        case .invalidManifest: return L10n.t("sync_error.invalid_manifest")
        case .invalidData(let m): return L10n.f("sync_error.invalid_data", m)
        case .conflictDetected(let d, let t, let r):
            let f = DateFormatter()
            f.locale = L10n.effectiveLocale
            f.dateStyle = .medium
            f.timeStyle = .short
            return L10n.f("sync_error.conflict_detected", d, r, f.string(from: t))
        case .remoteFileMissing(let n): return L10n.f("sync_error.remote_file_missing", n)
        case .remoteETagRequired: return L10n.t("sync_error.remote_etag_required")
        case .hashMismatch(let field): return L10n.f("sync_error.hash_mismatch", field)
        }
    }
}

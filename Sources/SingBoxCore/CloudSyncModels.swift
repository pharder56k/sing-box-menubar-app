import Foundation

public enum SyncBackendKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case disabled
    case icloudDrive = "icloudDrive"
    case webdav

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .disabled: return "未启用"
        case .icloudDrive: return "iCloud Drive"
        case .webdav: return "WebDAV"
        }
    }

    public var shortDescription: String {
        switch self {
        case .disabled: return "不同步配置到云端"
        case .icloudDrive: return "通过 iCloud Drive 在你的 Mac 间同步"
        case .webdav: return "通过自建 WebDAV 服务器同步（如 NAS）"
        }
    }
}

public struct SyncAppProfileSnapshot: Codable, Equatable, Sendable {
    public var schemaVersion: Int
    public var panelTheme: PanelTheme
    public var appearanceMode: AppearanceMode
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
        case schemaVersion, panelTheme, appearanceMode, showMenuBarSpeed, showUpdateBadge
        case showQuotaBars, showSessionTraffic, groupOrder, hiddenGroupTags, expandedGroupTags
        case proxyEnvTemplate, subscriptionSources, subscriptionRefreshFrequency
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
        panelTheme = try c.decodeIfPresent(PanelTheme.self, forKey: .panelTheme) ?? .liquidKinetic
        appearanceMode = try c.decodeIfPresent(AppearanceMode.self, forKey: .appearanceMode) ?? .system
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
    /// SHA-256 of canonical JSON after stripping machine-local `experimental.clash_api`.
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
    case decryptionFailed
    case incompatibleVersion(Int)
    case invalidManifest
    case invalidData(String)
    case conflictDetected(remoteDevice: String, remoteUpdatedAt: Date, remoteRevision: Int)
    case remoteFileMissing(String)
    case hashMismatch(field: String)

    public var errorDescription: String? {
        switch self {
        case .invalidPath(let p): return "同步路径无效：\(p)"
        case .icloudUnavailable: return "iCloud Drive 不可用，请确认已登录 iCloud 且 iCloud Drive 已开启"
        case .directoryNotWritable(let p): return "同步目录不可写：\(p)"
        case .invalidFilename(let n): return "文件名不合法（不允许路径分隔符或 ..）：\(n)"
        case .fileNotFound(let n): return "远端文件不存在：\(n)"
        case .invalidWebDAVURL: return "WebDAV 地址不合法，请输入完整的 http:// 或 https:// 地址"
        case .unsupportedScheme(let s): return "WebDAV 地址协议不支持：\(s.isEmpty ? "（空）" : s)，仅支持 http 和 https"
        case .authenticationFailed: return "WebDAV 账号或密码错误，认证失败"
        case .networkError(let m): return "网络错误：\(m)"
        case .httpStatus(let c): return "服务器返回错误状态码 \(c)"
        case .missingPassphrase: return "尚未设置同步加密口令，请先在设置中填写口令"
        case .decryptionFailed: return "解密失败：口令可能不正确，或同步文件已损坏"
        case .incompatibleVersion(let v): return "远端同步数据版本不兼容（版本 \(v)），请升级应用后重试"
        case .invalidManifest: return "远端 manifest.json 损坏或格式不 recognized"
        case .invalidData(let m): return "数据校验失败：\(m)"
        case .conflictDetected(let d, let t, let r):
            let f = DateFormatter(); f.locale = Locale(identifier: "zh_CN"); f.dateStyle = .medium; f.timeStyle = .short
            return "检测到冲突：另一台设备「\(d)」已同步更新（修订 \(r)，时间 \(f.string(from: t))），已阻止覆盖。请先检查更新后再同步。"
        case .remoteFileMissing(let n): return "远端缺少应有文件：\(n)，可能尚未上传完整"
        case .hashMismatch(let field): return "数据校验失败：\(field) 的 SHA-256 与清单不一致，文件可能已损坏"
        }
    }
}

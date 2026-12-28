import Foundation

public enum AppearanceMode: String, Codable, Sendable, CaseIterable, Identifiable {
    case system
    case light
    case dark

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .system: return "跟随系统"
        case .light: return "浅色"
        case .dark: return "深色"
        }
    }
}

/// Switchable main-panel / settings visual themes (Stage 1 of the 3-theme rollout).
/// Persisted as the raw value under `panelTheme`; unset or unrecognized values
/// fall back to `liquidKinetic` (see `AppSettings.panelTheme`).
public enum PanelTheme: String, Codable, Sendable, CaseIterable, Identifiable {
    case classic
    case liquidKinetic
    case tactileHardware

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .classic: return "经典精密仪表盘"
        case .liquidKinetic: return "液态流光台"
        case .tactileHardware: return "精密信号硬件台"
        }
    }

    public var shortSubtitle: String {
        switch self {
        case .classic: return "深海岩蓝 · 原版精修"
        case .liquidKinetic: return "琉璃分舱 · 变速流光"
        case .tactileHardware: return "阳极铝 · 反射液晶 / OLED"
        }
    }
}

public struct SubscriptionSourceConfig: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var urlString: String
    public var enabled: Bool

    public init(
        id: String = UUID().uuidString,
        name: String,
        urlString: String,
        enabled: Bool = true
    ) {
        self.id = id
        self.name = name
        self.urlString = urlString
        self.enabled = enabled
    }
}

public enum SubscriptionRefreshFrequency: String, Codable, CaseIterable, Identifiable, Sendable {
    case every30Minutes = "30m"
    case every60Minutes = "60m"
    case manual = "manual"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .every30Minutes: return "每 30 分钟"
        case .every60Minutes: return "每 60 分钟"
        case .manual: return "仅手动"
        }
    }

    public var intervalSeconds: TimeInterval? {
        switch self {
        case .every30Minutes: return 30 * 60
        case .every60Minutes: return 60 * 60
        case .manual: return nil
        }
    }
}

/// Non-secret user settings stored in UserDefaults.
/// Secrets (API Bearer token, subscription token) are NEVER stored here; they live exclusively in KeychainStore.
public final class AppSettings: @unchecked Sendable {
    public static let defaultAPIBaseURL = "http://127.0.0.1:20124"
    public static let defaultConfigPath = "~/Library/Application Support/GUI.for.SingBox/sing-box/config.json"
    public static let defaultProxyEnvTemplate = "export https_proxy=http://127.0.0.1:20122 http_proxy=http://127.0.0.1:20122 all_proxy=socks5://127.0.0.1:20122"
    public static let defaultICloudSyncPath = "~/Library/Mobile Documents/com~apple~CloudDocs/SingBoxMenuBar"

    private enum Keys {
        static let apiBaseURL = "apiBaseURL"
        static let showMenuBarSpeed = "showMenuBarSpeed"
        static let appearanceMode = "appearanceMode"
        static let panelTheme = "panelTheme"
        static let showUpdateBadge = "showUpdateBadge"
        static let legacyPinnedGroupTags = "pinnedGroupTags"
        static let groupOrder = "groupOrder"
        static let hiddenGroupTags = "hiddenGroupTags"
        static let expandedGroupTags = "expandedGroupTags"
        static let updateCheckFrequency = "updateCheckFrequency"
        static let lastUpdateCheckTimestamp = "lastUpdateCheckTimestamp"
        static let configPath = "configPath"
        static let proxyEnvTemplate = "proxyEnvTemplate"
        static let subscriptionURL = "subscriptionURL"
        static let subscriptionSourcesJSON = "subscriptionSourcesJSON"
        static let subscriptionRefreshFrequency = "subscriptionRefreshFrequency"
        static let lastSubscriptionFetchTimestamp = "lastSubscriptionFetchTimestamp"
        static let phase2DaemonAutostart = "phase2DaemonAutostart"
        static let showQuotaBars = "showQuotaBars"
        static let showSessionTraffic = "showSessionTraffic"
        static let appAutoCheckEnabled = "appAutoCheckEnabled"
        static let appAutoInstallEnabled = "appAutoInstallEnabled"
        static let coreAutoUpdateEnabled = "coreAutoUpdateEnabled"
        static let lastAppUpdateCheckTimestamp = "lastAppUpdateCheckTimestamp"
        static let pendingResumeCoreAfterUpdate = "pendingResumeCoreAfterUpdate"
        static let syncBackendKind = "syncBackendKind"
        static let syncICloudDirectoryPath = "syncICloudDirectoryPath"
        static let syncWebDAVURL = "syncWebDAVURL"
        static let syncWebDAVUsername = "syncWebDAVUsername"
        static let syncEncryptionEnabled = "syncEncryptionEnabled"
        static let syncIncludeAppProfile = "syncIncludeAppProfile"
        static let syncIncludeCoreConfig = "syncIncludeCoreConfig"
        static let syncAutoApplyAppProfile = "syncAutoApplyAppProfile"
        static let syncAutoApplyCoreConfig = "syncAutoApplyCoreConfig"
        static let syncAutoCheckEnabled = "syncAutoCheckEnabled"
        static let syncDeviceName = "syncDeviceName"
        static let lastSyncedRevision = "lastSyncedRevision"
        static let lastSyncedAtTimestamp = "lastSyncedAtTimestamp"
        static let lastSyncedAppProfileHash = "lastSyncedAppProfileHash"
        static let lastSyncedCoreConfigHash = "lastSyncedCoreConfigHash"
    }

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public var apiBaseURLString: String {
        get { defaults.string(forKey: Keys.apiBaseURL) ?? Self.defaultAPIBaseURL }
        set { defaults.set(newValue, forKey: Keys.apiBaseURL) }
    }

    public var dashboardURL: URL? {
        LoopbackURLValidator.dashboardURL(from: apiBaseURLString)
    }

    public var showMenuBarSpeed: Bool {
        get { defaults.object(forKey: Keys.showMenuBarSpeed) as? Bool ?? true }
        set { defaults.set(newValue, forKey: Keys.showMenuBarSpeed) }
    }

    public var appearanceMode: AppearanceMode {
        get {
            guard let raw = defaults.string(forKey: Keys.appearanceMode),
                  let parsed = AppearanceMode(rawValue: raw) else {
                return .system
            }
            return parsed
        }
        set {
            defaults.set(newValue.rawValue, forKey: Keys.appearanceMode)
        }
    }

    /// Active visual theme for the floating panel and Settings window.
    /// Defaults to `.liquidKinetic` when unset or when the stored raw value is unrecognized.
    public var panelTheme: PanelTheme {
        get {
            guard let raw = defaults.string(forKey: Keys.panelTheme),
                  let parsed = PanelTheme(rawValue: raw) else {
                return .liquidKinetic
            }
            return parsed
        }
        set {
            defaults.set(newValue.rawValue, forKey: Keys.panelTheme)
        }
    }

    public var showUpdateBadge: Bool {
        get { defaults.object(forKey: Keys.showUpdateBadge) as? Bool ?? true }
        set { defaults.set(newValue, forKey: Keys.showUpdateBadge) }
    }

    /// Custom outbound group ordering. Seamlessly migrates legacy `pinnedGroupTags` on first read.
    public var groupOrder: [String] {
        get {
            if defaults.object(forKey: Keys.groupOrder) != nil {
                return defaults.stringArray(forKey: Keys.groupOrder) ?? []
            }
            return defaults.stringArray(forKey: Keys.legacyPinnedGroupTags) ?? []
        }
        set {
            defaults.set(newValue, forKey: Keys.groupOrder)
        }
    }

    /// Group tags explicitly hidden from the main floating panel.
    public var hiddenGroupTags: [String] {
        get { defaults.stringArray(forKey: Keys.hiddenGroupTags) ?? [] }
        set { defaults.set(newValue, forKey: Keys.hiddenGroupTags) }
    }

    /// Group tags explicitly expanded by the user in the main floating panel (defaults to `[]` — all collapsed).
    public var expandedGroupTags: [String] {
        get { defaults.stringArray(forKey: Keys.expandedGroupTags) ?? [] }
        set { defaults.set(newValue, forKey: Keys.expandedGroupTags) }
    }

    public var updateCheckFrequency: UpdateCheckFrequency {
        get {
            guard let raw = defaults.string(forKey: Keys.updateCheckFrequency),
                  let parsed = UpdateCheckFrequency(rawValue: raw) else {
                return .daily
            }
            return parsed
        }
        set { defaults.set(newValue.rawValue, forKey: Keys.updateCheckFrequency) }
    }

    public var lastUpdateCheckDate: Date? {
        get {
            let ts = defaults.double(forKey: Keys.lastUpdateCheckTimestamp)
            return ts > 0 ? Date(timeIntervalSince1970: ts) : nil
        }
        set {
            if let newValue {
                defaults.set(newValue.timeIntervalSince1970, forKey: Keys.lastUpdateCheckTimestamp)
            } else {
                defaults.removeObject(forKey: Keys.lastUpdateCheckTimestamp)
            }
        }
    }

    public var configPath: String {
        get { defaults.string(forKey: Keys.configPath) ?? Self.defaultConfigPath }
        set { defaults.set(newValue, forKey: Keys.configPath) }
    }

    public var proxyEnvTemplate: String {
        get { defaults.string(forKey: Keys.proxyEnvTemplate) ?? Self.defaultProxyEnvTemplate }
        set { defaults.set(newValue, forKey: Keys.proxyEnvTemplate) }
    }

    public var subscriptionURLString: String {
        get { defaults.string(forKey: Keys.subscriptionURL) ?? "" }
        set { defaults.set(newValue, forKey: Keys.subscriptionURL) }
    }

    /// Multi-source VPS / subscription quota configs stored as UTF-8 JSON array under `subscriptionSourcesJSON`.
    /// Defaults to `[]` (no hardcoded URLs); automatically migrates legacy single `subscriptionURL` when present.
    public var subscriptionSources: [SubscriptionSourceConfig] {
        get {
            if let rawJSON = defaults.string(forKey: Keys.subscriptionSourcesJSON) {
                guard let data = rawJSON.data(using: .utf8),
                      let decoded = try? JSONDecoder().decode([SubscriptionSourceConfig].self, from: data) else {
                    return []
                }
                return decoded
            }
            if let rawData = defaults.data(forKey: Keys.subscriptionSourcesJSON),
               let decoded = try? JSONDecoder().decode([SubscriptionSourceConfig].self, from: rawData) {
                return decoded
            }
            let legacy = subscriptionURLString.trimmingCharacters(in: .whitespacesAndNewlines)
            if !legacy.isEmpty {
                return [
                    SubscriptionSourceConfig(
                        id: "legacy-default",
                        name: "订阅流量",
                        urlString: legacy,
                        enabled: true
                    )
                ]
            }
            return []
        }
        set {
            let encoder = JSONEncoder()
            if let data = try? encoder.encode(newValue),
               let jsonString = String(data: data, encoding: .utf8) {
                defaults.set(jsonString, forKey: Keys.subscriptionSourcesJSON)
            }
        }
    }

    public var subscriptionRefreshFrequency: SubscriptionRefreshFrequency {
        get {
            guard let raw = defaults.string(forKey: Keys.subscriptionRefreshFrequency),
                  let parsed = SubscriptionRefreshFrequency(rawValue: raw) else {
                return .every60Minutes
            }
            return parsed
        }
        set { defaults.set(newValue.rawValue, forKey: Keys.subscriptionRefreshFrequency) }
    }

    public var lastSubscriptionFetchDate: Date? {
        get {
            let ts = defaults.double(forKey: Keys.lastSubscriptionFetchTimestamp)
            return ts > 0 ? Date(timeIntervalSince1970: ts) : nil
        }
        set {
            if let newValue {
                defaults.set(newValue.timeIntervalSince1970, forKey: Keys.lastSubscriptionFetchTimestamp)
            } else {
                defaults.removeObject(forKey: Keys.lastSubscriptionFetchTimestamp)
            }
        }
    }

    public var phase2DaemonAutostart: Bool {
        get { defaults.bool(forKey: Keys.phase2DaemonAutostart) }
        set { defaults.set(newValue, forKey: Keys.phase2DaemonAutostart) }
    }

    /// 主面板是否显示订阅流量配额进度条（缺省开启）。
    public var showQuotaBars: Bool {
        get { defaults.object(forKey: Keys.showQuotaBars) as? Bool ?? true }
        set { defaults.set(newValue, forKey: Keys.showQuotaBars) }
    }

    /// 主面板是否显示本次会话流量条（缺省开启）。
    public var showSessionTraffic: Bool {
        get { defaults.object(forKey: Keys.showSessionTraffic) as? Bool ?? true }
        set { defaults.set(newValue, forKey: Keys.showSessionTraffic) }
    }

    /// 是否自动检查应用自身新版本（缺省开启）。
    public var appAutoCheckEnabled: Bool {
        get { defaults.object(forKey: Keys.appAutoCheckEnabled) as? Bool ?? true }
        set { defaults.set(newValue, forKey: Keys.appAutoCheckEnabled) }
    }

    /// 检测到新版应用后，是否在窗口关闭空闲时自动下载并静默免密替换重启（缺省关闭，本机独立配置）。
    public var appAutoInstallEnabled: Bool {
        get { defaults.object(forKey: Keys.appAutoInstallEnabled) as? Bool ?? false }
        set { defaults.set(newValue, forKey: Keys.appAutoInstallEnabled) }
    }

    /// 检测到新版 sing-box 核心后，是否在窗口关闭空闲时自动校验替换（缺省关闭，本机独立配置）。
    public var coreAutoUpdateEnabled: Bool {
        get { defaults.object(forKey: Keys.coreAutoUpdateEnabled) as? Bool ?? false }
        set { defaults.set(newValue, forKey: Keys.coreAutoUpdateEnabled) }
    }

    /// 最近一次应用更新检查时间戳。
    public var lastAppUpdateCheckDate: Date? {
        get {
            let ts = defaults.double(forKey: Keys.lastAppUpdateCheckTimestamp)
            return ts > 0 ? Date(timeIntervalSince1970: ts) : nil
        }
        set {
            if let newValue {
                defaults.set(newValue.timeIntervalSince1970, forKey: Keys.lastAppUpdateCheckTimestamp)
            } else {
                defaults.removeObject(forKey: Keys.lastAppUpdateCheckTimestamp)
            }
        }
    }

    /// 应用更新完成后是否需要在重启后自动恢复核心（非敏感标记，仅布尔值）。
    public var pendingResumeCoreAfterUpdate: Bool? {
        get {
            guard defaults.object(forKey: Keys.pendingResumeCoreAfterUpdate) != nil else { return nil }
            return defaults.bool(forKey: Keys.pendingResumeCoreAfterUpdate)
        }
        set {
            if let newValue {
                defaults.set(newValue, forKey: Keys.pendingResumeCoreAfterUpdate)
            } else {
                defaults.removeObject(forKey: Keys.pendingResumeCoreAfterUpdate)
            }
        }
    }

    // MARK: - Cloud sync (non-sensitive settings only)

    public var syncBackendKind: SyncBackendKind {
        get {
            guard let raw = defaults.string(forKey: Keys.syncBackendKind),
                  let parsed = SyncBackendKind(rawValue: raw) else { return .disabled }
            return parsed
        }
        set { defaults.set(newValue.rawValue, forKey: Keys.syncBackendKind) }
    }

    public var syncICloudDirectoryPath: String {
        get { defaults.string(forKey: Keys.syncICloudDirectoryPath) ?? Self.defaultICloudSyncPath }
        set { defaults.set(newValue, forKey: Keys.syncICloudDirectoryPath) }
    }

    public var syncWebDAVURL: String {
        get { defaults.string(forKey: Keys.syncWebDAVURL) ?? "" }
        set { defaults.set(newValue, forKey: Keys.syncWebDAVURL) }
    }

    /// WebDAV username only — password lives exclusively in KeychainStore (.webdavPassword).
    public var syncWebDAVUsername: String {
        get { defaults.string(forKey: Keys.syncWebDAVUsername) ?? "" }
        set { defaults.set(newValue, forKey: Keys.syncWebDAVUsername) }
    }

    public var syncEncryptionEnabled: Bool {
        get { defaults.object(forKey: Keys.syncEncryptionEnabled) as? Bool ?? true }
        set { defaults.set(newValue, forKey: Keys.syncEncryptionEnabled) }
    }

    public var syncIncludeAppProfile: Bool {
        get { defaults.object(forKey: Keys.syncIncludeAppProfile) as? Bool ?? true }
        set { defaults.set(newValue, forKey: Keys.syncIncludeAppProfile) }
    }

    public var syncIncludeCoreConfig: Bool {
        get { defaults.object(forKey: Keys.syncIncludeCoreConfig) as? Bool ?? true }
        set { defaults.set(newValue, forKey: Keys.syncIncludeCoreConfig) }
    }

    public var syncAutoApplyAppProfile: Bool {
        get { defaults.object(forKey: Keys.syncAutoApplyAppProfile) as? Bool ?? true }
        set { defaults.set(newValue, forKey: Keys.syncAutoApplyAppProfile) }
    }

    /// 检测到远端新 sing-box 核心配置时，是否在窗口关闭空闲后自动校验并重载（缺省开启，本机独立配置）。
    public var syncAutoApplyCoreConfig: Bool {
        get { defaults.object(forKey: Keys.syncAutoApplyCoreConfig) as? Bool ?? true }
        set { defaults.set(newValue, forKey: Keys.syncAutoApplyCoreConfig) }
    }

    public var syncAutoCheckEnabled: Bool {
        get { defaults.object(forKey: Keys.syncAutoCheckEnabled) as? Bool ?? true }
        set { defaults.set(newValue, forKey: Keys.syncAutoCheckEnabled) }
    }

    public var syncDeviceName: String {
        get {
            if let stored = defaults.string(forKey: Keys.syncDeviceName),
               !stored.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return stored
            }
            return Host.current().localizedName ?? ProcessInfo.processInfo.hostName
        }
        set { defaults.set(newValue, forKey: Keys.syncDeviceName) }
    }

    public var lastSyncedRevision: Int {
        get { defaults.integer(forKey: Keys.lastSyncedRevision) }
        set { defaults.set(newValue, forKey: Keys.lastSyncedRevision) }
    }

    public var lastSyncedAt: Date? {
        get {
            let ts = defaults.double(forKey: Keys.lastSyncedAtTimestamp)
            return ts > 0 ? Date(timeIntervalSince1970: ts) : nil
        }
        set {
            if let newValue {
                defaults.set(newValue.timeIntervalSince1970, forKey: Keys.lastSyncedAtTimestamp)
            } else {
                defaults.removeObject(forKey: Keys.lastSyncedAtTimestamp)
            }
        }
    }

    public var lastSyncedAppProfileHash: String {
        get { defaults.string(forKey: Keys.lastSyncedAppProfileHash) ?? "" }
        set { defaults.set(newValue, forKey: Keys.lastSyncedAppProfileHash) }
    }

    public var lastSyncedCoreConfigHash: String {
        get { defaults.string(forKey: Keys.lastSyncedCoreConfigHash) ?? "" }
        set { defaults.set(newValue, forKey: Keys.lastSyncedCoreConfigHash) }
    }

    // MARK: - Sync profile export/apply (never includes secrets)

    public func exportSyncAppProfile() -> SyncAppProfileSnapshot {
        SyncAppProfileSnapshot(
            panelTheme: panelTheme,
            appearanceMode: appearanceMode,
            showMenuBarSpeed: showMenuBarSpeed,
            showUpdateBadge: showUpdateBadge,
            showQuotaBars: showQuotaBars,
            showSessionTraffic: showSessionTraffic,
            groupOrder: groupOrder,
            hiddenGroupTags: hiddenGroupTags,
            expandedGroupTags: expandedGroupTags,
            proxyEnvTemplate: proxyEnvTemplate,
            subscriptionSources: subscriptionSources,
            subscriptionRefreshFrequency: subscriptionRefreshFrequency
        )
    }

    public func applySyncAppProfile(_ snapshot: SyncAppProfileSnapshot) {
        panelTheme = snapshot.panelTheme
        appearanceMode = snapshot.appearanceMode
        showMenuBarSpeed = snapshot.showMenuBarSpeed
        showUpdateBadge = snapshot.showUpdateBadge
        showQuotaBars = snapshot.showQuotaBars
        showSessionTraffic = snapshot.showSessionTraffic
        groupOrder = snapshot.groupOrder
        hiddenGroupTags = snapshot.hiddenGroupTags
        expandedGroupTags = snapshot.expandedGroupTags
        proxyEnvTemplate = snapshot.proxyEnvTemplate
        subscriptionSources = snapshot.subscriptionSources
        subscriptionRefreshFrequency = snapshot.subscriptionRefreshFrequency
    }
}

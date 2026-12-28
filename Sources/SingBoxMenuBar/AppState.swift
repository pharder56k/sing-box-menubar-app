import AppKit
import Darwin
import Foundation
import Observation
import Security
import ServiceManagement
import SingBoxCore
import SwiftUI

struct RemoteCoreSyncNotice: Equatable, Sendable {
    let deviceName: String
    let updatedAt: Date
    let revision: Int
    let encrypted: Bool
}

struct CloudSyncConflictNotice: Equatable, Sendable {
    let remoteDeviceName: String
    let remoteUpdatedAt: Date
    let remoteRevision: Int
}

extension AppearanceMode {
    /// Window/menu-scoped NSAppearance (`nil` follows macOS system appearance).
    /// IMPORTANT: Never assign this to `NSApp.appearance`, or macOS Light Mode + dark menu bar
    /// template rendering on `NSStatusItem` will break.
    var nsAppearance: NSAppearance? {
        switch self {
        case .system: return nil
        case .light: return NSAppearance(named: .aqua)
        case .dark: return NSAppearance(named: .darkAqua)
        }
    }
}

@MainActor
@Observable
final class AppState {
    // Dependencies
    let settings: AppSettings
    let keychain: KeychainStore
    let updateChecker: CoreUpdateChecker
    let helperClient: any HelperManaging
    let subscriptionQuotaService: SubscriptionQuotaService
    let cloudSyncCoordinator: CloudSyncCoordinator
    let setupWizard: SetupWizardCoordinator
    let appUpdateService: AppUpdateService

    // Connection & Core Telemetry
    var connectionState: ConnectionState = .connecting
    var coreVersion: String = "—"
    var apiVersion: Int32 = 0
    var memoryBytes: UInt64 = 0
    var goroutines: Int32 = 0
    var connectionsIn: Int32 = 0
    var connectionsOut: Int32 = 0
    var uplinkTotalBytes: Int64 = 0
    var downlinkTotalBytes: Int64 = 0

    // Speed & Sparkline
    var smoothedSpeed: SmoothedSpeed = .zero
    var speedHistory: [SpeedSample] = []
    private var speedSmoother = SpeedSmoother(windowDuration: 3.0, maxHistoryCount: 42)

    // Routing Mode & Groups
    var clashModes: [String] = ["rule", "global", "direct"]
    var currentClashMode: String = "rule"
    var groups: [ProxyGroup] = []
    var expandedGroupTags: Set<String> = []
    var testingGroupTags: Set<String> = []

    // UI Preferences (mirrored for SwiftUI reactivity)
    var apiBaseURLString: String
    var showMenuBarSpeed: Bool
    var appearanceMode: AppearanceMode
    var panelTheme: PanelTheme
    var systemColorScheme: ColorScheme = .light
    var showUpdateBadge: Bool
    var groupOrder: [String]
    var hiddenGroupTags: Set<String>
    var updateCheckFrequency: UpdateCheckFrequency
    var configPath: String
    var proxyEnvTemplate: String
    var subscriptionURLString: String
    var subscriptionSources: [SubscriptionSourceConfig]
    var showQuotaBars: Bool
    var showSessionTraffic: Bool
    var subscriptionRefreshFrequency: SubscriptionRefreshFrequency
    var phase2DaemonAutostart: Bool
    var appAutoCheckEnabled: Bool
    var appAutoInstallEnabled: Bool
    var coreAutoUpdateEnabled: Bool

    // Cloud Sync settings (mirrored from AppSettings; non-sensitive only)
    var syncBackendKind: SyncBackendKind
    var syncICloudDirectoryPath: String
    var syncWebDAVURL: String
    var syncWebDAVUsername: String
    var syncEncryptionEnabled: Bool
    var syncIncludeAppProfile: Bool
    var syncIncludeCoreConfig: Bool
    var syncAutoApplyAppProfile: Bool
    var syncAutoApplyCoreConfig: Bool
    var syncAutoCheckEnabled: Bool
    var syncDeviceName: String
    var lastSyncedRevision: Int
    var lastSyncedAt: Date?

    // Keychain status flags (never store secret values in observable UI properties)
    var hasStoredAPISecret: Bool
    var hasStoredSubscriptionToken: Bool
    var hasWebDAVPassword: Bool
    var hasSyncPassphrase: Bool

    // Login Item (SMAppService.mainApp)
    var loginItemEnabled: Bool = false
    var loginItemStatusMessage: String?

    // Phase 2 Bare-Metal LaunchDaemon Helper State
    var helperInstalled: Bool = false
    var helperStatus: HelperStatusPayload?
    var isDaemonBusy: Bool = false
    var daemonOperationLabel: String?
    var daemonFeedbackMessage: String?
    var daemonErrorMessage: String?
    /// One-click upgrade of an outdated installed LaunchDaemon helper
    /// (e.g. 0.3.0 daemons that do not understand `install-app-update`).
    var isUpgradingHelper: Bool = false
    var helperUpgradeFeedback: String?
    var helperUpgradeError: String?
    var externalConflictPIDs: [Int32] = []
    var coreUpdateSteps: [String] = []

    // Core Updates
    var latestRelease: CoreReleaseInfo?
    var hasCoreUpdate: Bool = false
    var isCheckingUpdates: Bool = false
    var updateCheckError: String?
    var lastUpdateCheckDate: Date?

    // App Self-Update & Idle Auto-Update State
    var latestAppUpdate: AppUpdateInfo?
    var hasAppUpdate: Bool = false
    var appUpdateCheckState: AppUpdateCheckState = .idle
    var lastAppUpdateCheckDate: Date?
    var isAppUpdating: Bool = false
    var appUpdateProgressText: String?
    var appUpdateFeedback: String?
    var appUpdateError: String?
    var isSettingsWindowVisible: Bool = false
    var pendingAutoAppInstallVersion: String?
    var pendingAutoCoreUpdateVersion: String?
    var appAutoInstallFailedVersion: String?
    var coreAutoUpdateFailedVersion: String?
    private var autoUpdateIdleTask: Task<Void, Never>?
    private var periodicUpdateCheckTask: Task<Void, Never>?

    // Rule-Set Inspection (Read-Only)
    var ruleSetReport: RuleSetInspectionReport?
    var ruleSetError: String?

    // Phase 3: Subscription Quota (Multi-Source VPS + Legacy Single Fallback)
    var subscriptionQuotaState: SubscriptionQuotaState = .unconfigured
    var subscriptionQuotaSnapshots: [SubscriptionQuotaSnapshot] = []
    var isFetchingSubscriptionQuota: Bool = false
    var lastSubscriptionFetchDate: Date?

    // Phase 3: One-Click Setup Wizard
    var isRunningSetupWizard: Bool = false
    var setupWizardFeedback: String?
    var setupWizardError: String?

    // Multi-Device Cloud Sync (iCloud Drive + WebDAV)
    private struct CoreFileStamp: Equatable {
        let mtime: TimeInterval
        let size: UInt64
    }

    var cloudSyncInspection: CloudSyncInspection?
    var isCloudSyncBusy: Bool = false
    var cloudSyncFeedback: String?
    var cloudSyncError: String?
    var pendingRemoteCoreSync: RemoteCoreSyncNotice?
    var cloudSyncConflict: CloudSyncConflictNotice?
    var dismissedRemoteCoreRevision: Int?
    var autoCoreSyncFailedRevision: Int?
    var isICloudDriveReady: Bool = false
    var iCloudDriveReadyStatus: String?
    private var cloudSyncAutoCheckTask: Task<Void, Never>?
    private var autoPushProfileTask: Task<Void, Never>?
    private var autoPushCoreConfigTask: Task<Void, Never>?
    private var autoApplyCoreConfigTask: Task<Void, Never>?
    private var coreConfigFallbackPollTask: Task<Void, Never>?
    private let iCloudDirectoryMonitor = DirectoryChangeMonitor(label: "com.harder.sing-box-menubar.icloud-monitor")
    private let coreDirectoryMonitor = DirectoryChangeMonitor(label: "com.harder.sing-box-menubar.core-config-monitor")
    private var lastObservedCoreFileStamp: CoreFileStamp?
    private var coreSyncCooldownUntil: Date?
    private var isApplyingRemoteProfile: Bool = false

    // Transient UI feedback
    var toastMessage: String?
    private var toastDismissTask: Task<Void, Never>?

    // Panel visibility, sleep/wake & streaming tasks
    private(set) var isPanelVisible: Bool = false
    private var isSystemSleeping: Bool = false
    private var isIntentionalDaemonMutation: Bool = false
    private var sleepObserver: NSObjectProtocol?
    private var wakeObserver: NSObjectProtocol?
    private var appearanceObserver: NSKeyValueObservation?
    private var wakeTask: Task<Void, Never>?
    private var client: SingBoxGRPCWebClient?
    private var connectTask: Task<Void, Never>?
    private var statusStreamTask: Task<Void, Never>?
    private var groupsStreamTask: Task<Void, Never>?
    private var modeStreamTask: Task<Void, Never>?

    // Callbacks for AppKit status bar & window appearance refresh
    var onStatusBarNeedsUpdate: (() -> Void)?
    var onAppearanceModeChanged: ((AppearanceMode) -> Void)?
    var onPanelThemeChanged: ((PanelTheme) -> Void)?

    init(
        settings: AppSettings = AppSettings(),
        keychain: KeychainStore = KeychainStore(),
        updateChecker: CoreUpdateChecker = CoreUpdateChecker(),
        helperClient: any HelperManaging = HelperSocketClient(),
        subscriptionQuotaService: SubscriptionQuotaService = SubscriptionQuotaService(),
        cloudSyncCoordinator: CloudSyncCoordinator = CloudSyncCoordinator(),
        setupWizard: SetupWizardCoordinator = SetupWizardCoordinator(),
        appUpdateService: AppUpdateService = AppUpdateService()
    ) {
        self.settings = settings
        self.keychain = keychain
        self.updateChecker = updateChecker
        self.helperClient = helperClient
        self.subscriptionQuotaService = subscriptionQuotaService
        self.cloudSyncCoordinator = cloudSyncCoordinator
        self.setupWizard = setupWizard
        self.appUpdateService = appUpdateService

        self.apiBaseURLString = settings.apiBaseURLString
        self.showMenuBarSpeed = settings.showMenuBarSpeed
        self.appearanceMode = settings.appearanceMode
        self.panelTheme = settings.panelTheme
        self.systemColorScheme = Self.currentSystemColorScheme()
        self.showUpdateBadge = settings.showUpdateBadge
        self.groupOrder = settings.groupOrder
        self.hiddenGroupTags = Set(settings.hiddenGroupTags)
        self.expandedGroupTags = Set(settings.expandedGroupTags)
        self.updateCheckFrequency = settings.updateCheckFrequency
        self.lastUpdateCheckDate = settings.lastUpdateCheckDate
        self.configPath = settings.configPath
        self.proxyEnvTemplate = settings.proxyEnvTemplate
        self.subscriptionURLString = settings.subscriptionURLString
        self.subscriptionSources = settings.subscriptionSources
        self.showQuotaBars = settings.showQuotaBars
        self.showSessionTraffic = settings.showSessionTraffic
        self.subscriptionRefreshFrequency = settings.subscriptionRefreshFrequency
        self.lastSubscriptionFetchDate = settings.lastSubscriptionFetchDate
        self.phase2DaemonAutostart = settings.phase2DaemonAutostart
        self.appAutoCheckEnabled = settings.appAutoCheckEnabled
        self.appAutoInstallEnabled = settings.appAutoInstallEnabled
        self.coreAutoUpdateEnabled = settings.coreAutoUpdateEnabled

        self.syncBackendKind = settings.syncBackendKind
        self.syncICloudDirectoryPath = settings.syncICloudDirectoryPath
        self.syncWebDAVURL = settings.syncWebDAVURL
        self.syncWebDAVUsername = settings.syncWebDAVUsername
        self.syncEncryptionEnabled = settings.syncEncryptionEnabled
        self.syncIncludeAppProfile = settings.syncIncludeAppProfile
        self.syncIncludeCoreConfig = settings.syncIncludeCoreConfig
        self.syncAutoApplyAppProfile = settings.syncAutoApplyAppProfile
        self.syncAutoApplyCoreConfig = settings.syncAutoApplyCoreConfig
        self.syncAutoCheckEnabled = settings.syncAutoCheckEnabled
        self.syncDeviceName = settings.syncDeviceName
        self.lastSyncedRevision = settings.lastSyncedRevision
        self.lastSyncedAt = settings.lastSyncedAt

        self.hasStoredAPISecret = keychain.hasValue(for: .apiSecret)
        self.hasStoredSubscriptionToken = keychain.hasValue(for: .subscriptionToken)
        self.hasWebDAVPassword = keychain.hasValue(for: .webdavPassword)
        self.hasSyncPassphrase = keychain.hasValue(for: .syncPassphrase)
        self.helperInstalled = helperClient.isHelperInstalled()
        if !self.subscriptionSources.contains(where: { $0.enabled && !$0.urlString.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
            self.subscriptionQuotaState = .unconfigured
        }

        refreshLoginItemStatus()
    }

    // MARK: - Derived Properties

    /// Always-concrete `ColorScheme` (never `nil`) so SwiftUI never hits the
    /// `.preferredColorScheme(.dark)` -> `nil` latching bug when switching back to `跟随系统`.
    var resolvedColorScheme: ColorScheme {
        switch appearanceMode {
        case .system: return systemColorScheme
        case .light: return .light
        case .dark: return .dark
        }
    }

    private static func currentSystemColorScheme() -> ColorScheme {
        guard let app = NSApp else { return .light }
        let match = app.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua])
        return match == .darkAqua ? .dark : .light
    }

    /// Visible outbound groups in display order (used by the main floating panel).
    var orderedGroups: [ProxyGroup] {
        ProxyGroupOrdering.ordered(groups, customOrder: groupOrder, hiddenTags: hiddenGroupTags)
    }

    /// All discovered outbound groups in configured order including hidden ones (used by Settings Tab 1).
    var manageableGroups: [ProxyGroup] {
        ProxyGroupOrdering.allOrdered(groups, customOrder: groupOrder)
    }

    /// Enabled subscription sources that have a valid fetched traffic quota, strictly in `subscriptionSources` order.
    var availableQuotaSnapshots: [SubscriptionQuotaSnapshot] {
        let snapshotByID = Dictionary(
            subscriptionQuotaSnapshots.compactMap { snapshot -> (String, SubscriptionQuotaSnapshot)? in
                guard snapshot.quota != nil else { return nil }
                return (snapshot.sourceID, snapshot)
            },
            uniquingKeysWith: { first, _ in first }
        )
        return subscriptionSources.compactMap { source in
            guard source.enabled, let snapshot = snapshotByID[source.id] else { return nil }
            return snapshot
        }
    }

    var hasEnabledSubscriptionSources: Bool {
        subscriptionSources.contains {
            $0.enabled && !$0.urlString.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    var shouldShowUpdateDot: Bool {
        showUpdateBadge && (hasCoreUpdate || hasAppUpdate)
    }

    /// True when an installed helper reports a version older than the one bundled
    /// in this App (uninstalled daemons and unknown versions are not "upgrades").
    var helperNeedsUpgrade: Bool {
        guard helperInstalled, let reported = helperStatus?.helperVersion else { return false }
        return HelperConstants.helperNeedsUpgrade(installedVersion: reported)
    }

    /// Human-readable installed helper version for the upgrade prompt, if any.
    var outdatedHelperVersionLabel: String? {
        guard helperNeedsUpgrade, let reported = helperStatus?.helperVersion else { return nil }
        return reported
    }

    /// When the LaunchDaemon helper is installed, running state is strictly governed by `helperStatus?.running`
    /// so an external GUI.for.SingBox process is never misrepresented as managed-running.
    var isCoreEffectivelyRunning: Bool {
        if helperInstalled {
            return helperStatus?.running ?? false
        }
        return connectionState.isConnected
    }

    var hasUnmanagedExternalConflict: Bool {
        helperInstalled && !(helperStatus?.running ?? false) && !externalConflictPIDs.isEmpty
    }

    var takeoverMode: TakeoverMode {
        helperStatus?.takeoverMode ?? .tun
    }

    var mixedInboundPort: Int? {
        helperStatus?.mixedInboundPort
    }

    var needsEnvironmentSetup: Bool {
        !helperInstalled || (helperStatus?.coreVersion == nil)
    }

    var endpointHostPortDisplay: String {
        guard let url = try? LoopbackURLValidator.validate(apiBaseURLString) else {
            return apiBaseURLString
        }
        let host = url.host ?? "127.0.0.1"
        if let port = url.port {
            return "\(host):\(port)"
        }
        return host
    }

    var dashboardURL: URL? {
        LoopbackURLValidator.dashboardURL(from: apiBaseURLString)
    }

    var menuBarHeaderTitle: String {
        let ver = coreVersion == "—" ? "sing-box" : "sing-box v\(coreVersion)"
        switch connectionState {
        case .connected:
            let mem = SpeedSmoother.formatByteCount(memoryBytes)
            return "\(ver) · 运行中 · \(mem)"
        case .connecting:
            return "\(ver) · 连接中…"
        case .stopped:
            return "\(ver) · 已停止"
        case .disconnected:
            return "\(ver) · 未连接"
        }
    }

    // MARK: - Lifecycle, Sleep/Wake & Panel Visibility

    func start() {
        installSleepWakeObservers()
        installSystemAppearanceObserver()
        // Reclaim stale update leftovers (completed-install staging dirs, temp DMGs)
        // so Updates/ does not grow unbounded across repeated self-updates.
        AppUpdateService.cleanupStaleUpdates(currentVersion: currentAppVersion)
        resumeCoreAfterAppUpdateIfNeeded()
        scheduleInitialAppUpdateCheck()
        startPeriodicUpdateCheckLoop()
        restartCloudSyncAutoCheckTask()
        restartCloudSyncMonitors()
        Task { [weak self] in
            guard let self else { return }
            await self.refreshHelperStatus()
            self.inspectRuleSets()
            if self.syncBackendKind == .icloudDrive {
                await self.refreshICloudDriveReadiness()
            }
            self.restartCloudSyncMonitors()
            if !(self.helperInstalled && self.helperStatus?.running == false) {
                self.reconnect(force: false)
            }
        }
    }

    private func installSystemAppearanceObserver() {
        guard appearanceObserver == nil, let app = NSApp else { return }
        systemColorScheme = Self.currentSystemColorScheme()
        appearanceObserver = app.observe(\.effectiveAppearance, options: [.initial, .new]) { [weak self] _, _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let updated = Self.currentSystemColorScheme()
                if self.systemColorScheme != updated {
                    self.systemColorScheme = updated
                    if self.appearanceMode == .system {
                        self.onAppearanceModeChanged?(.system)
                    }
                }
            }
        }
    }

    private func installSleepWakeObservers() {
        guard sleepObserver == nil, wakeObserver == nil else { return }
        let center = NSWorkspace.shared.notificationCenter

        sleepObserver = center.addObserver(
            forName: NSWorkspace.willSleepNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleSystemWillSleep()
            }
        }

        wakeObserver = center.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleSystemDidWake()
            }
        }
    }

    private func handleSystemWillSleep() {
        isSystemSleeping = true
        wakeTask?.cancel()
        wakeTask = nil
        cancelAutoUpdateIdleTask()
        autoApplyCoreConfigTask?.cancel()
        autoApplyCoreConfigTask = nil
        autoPushCoreConfigTask?.cancel()
        autoPushCoreConfigTask = nil
        cancelActiveTasks()
        let previousClient = client
        client = nil
        previousClient?.invalidate()
    }

    private func handleSystemDidWake() {
        isSystemSleeping = false
        wakeTask?.cancel()
        wakeTask = Task { [weak self] in
            // Allow network interfaces and LaunchDaemon socket a brief settle window after macOS wake.
            try? await Task.sleep(for: .milliseconds(1200))
            guard let self, !Task.isCancelled, !self.isSystemSleeping else { return }
            await self.refreshHelperStatus()
            guard !Task.isCancelled, !self.isSystemSleeping else { return }
            if self.helperInstalled, self.helperStatus?.running == false {
                if self.externalConflictPIDs.isEmpty {
                    self.connectionState = .stopped
                    self.onStatusBarNeedsUpdate?()
                } else {
                    self.reconnect(force: false)
                }
            } else {
                self.reconnect(force: false)
            }
            self.evaluateAndScheduleAutoUpdates()
            self.evaluateAndScheduleAutoCoreSync()
        }
    }

    func setPanelVisible(_ visible: Bool) {
        guard isPanelVisible != visible else { return }
        isPanelVisible = visible
        if visible {
            cancelAutoUpdateIdleTask()
            autoApplyCoreConfigTask?.cancel()
            autoApplyCoreConfigTask = nil
            evaluateAndScheduleAutoUpdates()
            speedHistory = speedSmoother.history
            Task { await refreshHelperStatus() }
            if hasEnabledSubscriptionSources,
               SubscriptionQuotaService.shouldRefresh(
                   frequency: subscriptionRefreshFrequency,
                   lastFetched: lastSubscriptionFetchDate
               ) {
                Task { await refreshSubscriptionQuota(force: false) }
            }
            if connectionState.isConnected {
                restartStreamsForCurrentVisibility()
            } else if connectionState != .stopped {
                reconnect(force: false)
            }
        } else {
            // Immediately pause heavy streams (groups, clash mode, 1s memory) when panel closes.
            groupsStreamTask?.cancel()
            groupsStreamTask = nil
            modeStreamTask?.cancel()
            modeStreamTask = nil
            restartStatusStreamOnly()
            evaluateAndScheduleAutoUpdates()
            evaluateAndScheduleAutoCoreSync()
        }
    }

    func setSettingsWindowVisible(_ visible: Bool) {
        guard isSettingsWindowVisible != visible else { return }
        isSettingsWindowVisible = visible
        if visible {
            cancelAutoUpdateIdleTask()
            autoApplyCoreConfigTask?.cancel()
            autoApplyCoreConfigTask = nil
        }
        evaluateAndScheduleAutoUpdates()
        evaluateAndScheduleAutoCoreSync()
    }

    func reconnect(force: Bool = true) {
        guard !isSystemSleeping else { return }

        let validatedEndpoint = try? LoopbackURLValidator.validate(apiBaseURLString).absoluteString
        if !force,
           let activeClient = client,
           let validatedEndpoint,
           activeClient.baseURL.absoluteString == validatedEndpoint,
           (connectionState.isConnected || (connectionState == .connecting && connectTask != nil)) {
            return
        }

        // Cancel connect & stream tasks BEFORE invalidating the old URLSession.
        cancelActiveTasks()
        let previousClient = client
        client = nil
        previousClient?.invalidate()

        let urlString = apiBaseURLString
        let secretCache = CachedAPISecretProvider(keychain: keychain)
        do {
            client = try SingBoxGRPCWebClient(
                baseURLString: urlString,
                secretProvider: { secretCache.readSecret() }
            )
        } catch {
            connectionState = .disconnected(error.localizedDescription)
            onStatusBarNeedsUpdate?()
            return
        }

        connectionState = .connecting
        onStatusBarNeedsUpdate?()

        guard let activeClient = client else { return }
        connectTask = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.client === activeClient {
                    self.connectTask = nil
                }
            }
            do {
                let version = try await activeClient.getVersion()
                guard !Task.isCancelled, self.client === activeClient else { return }
                self.coreVersion = version.version.isEmpty ? "1.14" : version.version
                self.apiVersion = version.apiVersion

                if let modeStatus = try? await activeClient.getClashModeStatus() {
                    guard !Task.isCancelled, self.client === activeClient else { return }
                    if !modeStatus.modeList.isEmpty {
                        self.clashModes = modeStatus.modeList
                    }
                    if !modeStatus.currentMode.isEmpty {
                        self.currentClashMode = modeStatus.currentMode
                    }
                }

                guard !Task.isCancelled, self.client === activeClient else { return }
                self.connectionState = .connected
                self.onStatusBarNeedsUpdate?()
                self.restartStreamsForCurrentVisibility()

                if CoreUpdateChecker.shouldCheck(
                    frequency: self.updateCheckFrequency,
                    lastChecked: self.lastUpdateCheckDate
                ) {
                    Task { await self.checkCoreUpdate(force: false) }
                }

                if self.hasEnabledSubscriptionSources,
                   SubscriptionQuotaService.shouldRefresh(
                       frequency: self.subscriptionRefreshFrequency,
                       lastFetched: self.lastSubscriptionFetchDate
                   ) {
                    Task { await self.refreshSubscriptionQuota(force: false) }
                }
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, self.client === activeClient else { return }
                if self.helperInstalled, self.helperStatus?.running == false {
                    self.connectionState = .stopped
                } else {
                    self.connectionState = .disconnected(error.localizedDescription)
                }
                self.smoothedSpeed = .zero
                self.onStatusBarNeedsUpdate?()
            }
        }
    }

    private func cancelActiveTasks() {
        connectTask?.cancel()
        connectTask = nil
        cancelAllStreams()
    }

    private func cancelAllStreams() {
        statusStreamTask?.cancel()
        statusStreamTask = nil
        groupsStreamTask?.cancel()
        groupsStreamTask = nil
        modeStreamTask?.cancel()
        modeStreamTask = nil
    }

    private func restartStreamsForCurrentVisibility() {
        restartStatusStreamOnly()
        groupsStreamTask?.cancel()
        modeStreamTask?.cancel()

        guard isPanelVisible, connectionState.isConnected, let activeClient = client else {
            return
        }

        groupsStreamTask = Task { [weak self] in
            guard let self else { return }
            while !Task.isCancelled && self.isPanelVisible && self.connectionState.isConnected && self.client === activeClient {
                do {
                    for try await groupList in activeClient.subscribeGroups() {
                        if Task.isCancelled { return }
                        self.groups = groupList
                    }
                    // Clean EOF from server while still connected: briefly pause before re-subscribing.
                    if Task.isCancelled || !self.isPanelVisible || !self.connectionState.isConnected || self.client !== activeClient {
                        return
                    }
                    try? await Task.sleep(for: .milliseconds(800))
                } catch is CancellationError {
                    return
                } catch {
                    if Task.isCancelled || self.isSystemSleeping || self.isIntentionalDaemonMutation || self.client !== activeClient {
                        return
                    }
                    // Probe core liveness before treating an auxiliary SubscribeGroups error as a full disconnect.
                    try? await Task.sleep(for: .milliseconds(800))
                    if Task.isCancelled || !self.isPanelVisible || self.client !== activeClient {
                        return
                    }
                    if (try? await activeClient.getVersion()) != nil {
                        continue
                    }
                    self.handleStreamError(error)
                    return
                }
            }
        }

        modeStreamTask = Task { [weak self] in
            guard let self else { return }
            do {
                for try await mode in activeClient.subscribeClashMode() {
                    if Task.isCancelled { break }
                    if !mode.isEmpty {
                        self.currentClashMode = mode
                    }
                }
            } catch is CancellationError {
                return
            } catch {
                // Clash mode stream is optional when clash_mode is unconfigured.
            }
        }
    }

    private func restartStatusStreamOnly() {
        statusStreamTask?.cancel()
        statusStreamTask = nil

        guard connectionState.isConnected, !isSystemSleeping, let activeClient = client else { return }
        guard isPanelVisible || showMenuBarSpeed else { return }

        // 1s cadence when panel is open; throttled 2s cadence when panel is closed for lightweight menubar speed.
        let interval: Duration = isPanelVisible ? .seconds(1) : .seconds(2)

        statusStreamTask = Task { [weak self] in
            guard let self else { return }
            do {
                for try await status in activeClient.subscribeStatus(interval: interval) {
                    if Task.isCancelled { break }
                    if self.memoryBytes != status.memory { self.memoryBytes = status.memory }
                    if self.isPanelVisible {
                        if self.goroutines != status.goroutines { self.goroutines = status.goroutines }
                        if self.connectionsIn != status.connectionsIn { self.connectionsIn = status.connectionsIn }
                        if self.connectionsOut != status.connectionsOut { self.connectionsOut = status.connectionsOut }
                        if self.uplinkTotalBytes != status.uplinkTotal { self.uplinkTotalBytes = status.uplinkTotal }
                        if self.downlinkTotalBytes != status.downlinkTotal { self.downlinkTotalBytes = status.downlinkTotal }
                    }

                    let smoothed = self.speedSmoother.addSample(
                        uplinkBytesPerSecond: status.uplinkBytesPerSecond,
                        downlinkBytesPerSecond: status.downlinkBytesPerSecond
                    )
                    if self.smoothedSpeed != smoothed {
                        self.smoothedSpeed = smoothed
                    }
                    if self.isPanelVisible {
                        self.speedHistory = self.speedSmoother.history
                    }
                    self.onStatusBarNeedsUpdate?()
                }
            } catch is CancellationError {
                return
            } catch {
                self.handleStreamError(error)
            }
        }
    }

    private func handleStreamError(_ error: Error) {
        if isSystemSleeping || isIntentionalDaemonMutation { return }
        cancelAllStreams()
        if helperInstalled, helperStatus?.running == false {
            connectionState = .stopped
        } else {
            connectionState = .disconnected(error.localizedDescription)
        }
        smoothedSpeed = .zero
        speedSmoother.reset()
        onStatusBarNeedsUpdate?()
    }

    // MARK: - Phase 2 LaunchDaemon Control

    func refreshHelperStatus() async {
        defer {
            evaluateAndScheduleAutoUpdates()
            evaluateAndScheduleAutoCoreSync()
        }
        guard helperClient.isHelperInstalled() else {
            helperInstalled = false
            helperStatus = nil
            externalConflictPIDs = []
            return
        }

        let previouslyRunning = helperStatus?.running ?? false
        do {
            let status = try await helperClient.getStatus()
            helperInstalled = true
            helperStatus = status
            externalConflictPIDs = status.externalConflictPIDs
            if let helperCoreVer = status.coreVersion, !helperCoreVer.isEmpty, coreVersion == "—" {
                coreVersion = helperCoreVer
            }
            if let summary = status.ruleSetSummary, shouldUseHelperRuleSetSummary() {
                ruleSetReport = summary
                ruleSetError = nil
            }
            if !status.running && !connectionState.isConnected {
                connectionState = .stopped
                onStatusBarNeedsUpdate?()
            } else if status.running && !previouslyRunning && !isDaemonBusy && !isSystemSleeping {
                reconnect(force: false)
            }
        } catch let err as HelperClientError where err.isNotInstalled {
            helperInstalled = false
            helperStatus = nil
            externalConflictPIDs = []
        } catch {
            helperInstalled = helperClient.isHelperInstalled()
            daemonErrorMessage = error.localizedDescription
        }
    }

    func startCoreService() async {
        guard !isDaemonBusy else { return }
        if !helperInstalled {
            await refreshHelperStatus()
            if !helperInstalled {
                showToast("尚未安装守护服务，请运行 sudo ./scripts/install-daemon.sh 启用核心启停")
                return
            }
        }

        isDaemonBusy = true
        daemonOperationLabel = "正在检查冲突并启动 sing-box 核心…"
        daemonErrorMessage = nil
        daemonFeedbackMessage = nil
        defer {
            isDaemonBusy = false
            daemonOperationLabel = nil
        }

        do {
            let status = try await helperClient.startCore()
            helperStatus = status
            externalConflictPIDs = status.externalConflictPIDs
            if let ver = status.coreVersion, !ver.isEmpty {
                coreVersion = ver
            }
            daemonFeedbackMessage = "sing-box 核心已启动"
            showToast("sing-box 核心已启动")
            try? await Task.sleep(for: .milliseconds(600))
            reconnect()
        } catch let err as HelperClientError {
            handleDaemonClientError(err)
        } catch {
            daemonErrorMessage = error.localizedDescription
            showToast("启动失败：\(error.localizedDescription)")
        }
    }

    func stopCoreService() async {
        guard !isDaemonBusy else { return }
        if !helperInstalled {
            await refreshHelperStatus()
            if !helperInstalled {
                showToast("尚未安装守护服务，请运行 sudo ./scripts/install-daemon.sh 启用核心启停")
                return
            }
        }

        isDaemonBusy = true
        daemonOperationLabel = "正在停止 sing-box 核心…"
        daemonErrorMessage = nil
        daemonFeedbackMessage = nil
        defer {
            isDaemonBusy = false
            daemonOperationLabel = nil
        }

        cancelActiveTasks()
        let previousClient = client
        client = nil
        previousClient?.invalidate()

        do {
            let status = try await helperClient.stopCore()
            helperStatus = status
            externalConflictPIDs = status.externalConflictPIDs
            connectionState = .stopped
            memoryBytes = 0
            smoothedSpeed = .zero
            speedSmoother.reset()
            speedHistory = []
            daemonFeedbackMessage = "sing-box 核心已停止"
            showToast("sing-box 核心已停止")
            onStatusBarNeedsUpdate?()
        } catch let err as HelperClientError {
            handleDaemonClientError(err)
        } catch {
            daemonErrorMessage = error.localizedDescription
            showToast("停止失败：\(error.localizedDescription)")
        }
    }

    func restartCoreService() async {
        guard !isDaemonBusy else { return }
        if !helperInstalled {
            await refreshHelperStatus()
            if !helperInstalled {
                showToast("尚未安装守护服务，请运行 sudo ./scripts/install-daemon.sh 启用核心启停")
                return
            }
        }

        isDaemonBusy = true
        isIntentionalDaemonMutation = true
        daemonOperationLabel = "正在校验配置并重启核心…"
        daemonErrorMessage = nil
        daemonFeedbackMessage = nil
        cancelActiveTasks()
        defer {
            isDaemonBusy = false
            isIntentionalDaemonMutation = false
            daemonOperationLabel = nil
        }

        do {
            let status = try await helperClient.restartCore()
            helperStatus = status
            externalConflictPIDs = status.externalConflictPIDs
            if let ver = status.coreVersion, !ver.isEmpty {
                coreVersion = ver
            }
            if let summary = status.ruleSetSummary, shouldUseHelperRuleSetSummary() {
                ruleSetReport = summary
                ruleSetError = nil
            }
            daemonFeedbackMessage = "sing-box 核心已重启"
            showToast("sing-box 核心已重启")
            try? await Task.sleep(for: .milliseconds(600))
            reconnect()
        } catch let err as HelperClientError {
            handleDaemonClientError(err)
            if helperStatus?.running == true { reconnect() }
        } catch {
            daemonErrorMessage = error.localizedDescription
            showToast("重启失败：\(error.localizedDescription)")
            if helperStatus?.running == true { reconnect() }
        }
    }

    func performCoreUpdate(targetVersion: String? = nil) async {
        coreAutoUpdateFailedVersion = nil
        _ = await executeCoreUpdate(targetVersion: targetVersion, isAutomatic: false)
        evaluateAndScheduleAutoUpdates()
    }

    func performCoreUpdateAutomatic(targetVersion: String) async {
        let succeeded = await executeCoreUpdate(targetVersion: targetVersion, isAutomatic: true)
        if !succeeded {
            coreAutoUpdateFailedVersion = targetVersion
            pendingAutoCoreUpdateVersion = nil
        }
        evaluateAndScheduleAutoUpdates()
    }

    private func executeCoreUpdate(targetVersion: String?, isAutomatic: Bool) async -> Bool {
        guard !isDaemonBusy else { return false }
        if !helperInstalled {
            await refreshHelperStatus()
            if !helperInstalled {
                if !isAutomatic {
                    openLatestReleaseNotes()
                    showToast("未安装本机守护服务，已打开 GitHub Release Notes（安装 scripts/install-daemon.sh 后可一键更新）")
                }
                return false
            }
        }

        isDaemonBusy = true
        isIntentionalDaemonMutation = true
        daemonOperationLabel = "安全更新中：1.下载与SHA256校验 → 2.配置检查 → 3.备份旧核 → 4.原子切换…"
        daemonErrorMessage = nil
        daemonFeedbackMessage = nil
        coreUpdateSteps = []
        cancelActiveTasks()
        defer {
            isDaemonBusy = false
            isIntentionalDaemonMutation = false
            daemonOperationLabel = nil
        }

        do {
            let response = try await helperClient.updateCore(targetVersion: targetVersion)
            if let status = response.status {
                helperStatus = status
                externalConflictPIDs = status.externalConflictPIDs
                if let ver = status.coreVersion, !ver.isEmpty {
                    coreVersion = ver
                }
            }
            coreUpdateSteps = response.steps ?? []
            hasCoreUpdate = false
            pendingAutoCoreUpdateVersion = nil
            coreAutoUpdateFailedVersion = nil
            let msg = response.message ?? "sing-box 核心已安全更新"
            daemonFeedbackMessage = msg
            if !isAutomatic {
                showToast(msg)
            }
            onStatusBarNeedsUpdate?()
            try? await Task.sleep(for: .milliseconds(650))
            reconnect()
            return true
        } catch let err as HelperClientError {
            if isAutomatic {
                if case .externalConflict(let pids, let message) = err {
                    externalConflictPIDs = pids
                    daemonErrorMessage = message.isEmpty ? err.localizedDescription : message
                } else {
                    daemonErrorMessage = err.localizedDescription
                }
            } else {
                handleDaemonClientError(err)
            }
            await refreshHelperStatus()
            if helperStatus?.running == true { reconnect() }
            return false
        } catch {
            daemonErrorMessage = error.localizedDescription
            if !isAutomatic {
                showToast("核心更新失败：\(error.localizedDescription)")
            }
            await refreshHelperStatus()
            if helperStatus?.running == true { reconnect() }
            return false
        }
    }

    func performCoreRollback() async {
        guard !isDaemonBusy else { return }
        guard helperInstalled else {
            showToast("尚未安装本机守护服务，无法执行回滚")
            return
        }

        isDaemonBusy = true
        isIntentionalDaemonMutation = true
        daemonOperationLabel = "正在校验备份核心并执行回滚…"
        daemonErrorMessage = nil
        daemonFeedbackMessage = nil
        coreUpdateSteps = []
        cancelActiveTasks()
        defer {
            isDaemonBusy = false
            isIntentionalDaemonMutation = false
            daemonOperationLabel = nil
        }

        do {
            let response = try await helperClient.rollbackCore()
            if let status = response.status {
                helperStatus = status
                externalConflictPIDs = status.externalConflictPIDs
                if let ver = status.coreVersion, !ver.isEmpty {
                    coreVersion = ver
                }
            }
            coreUpdateSteps = response.steps ?? []
            let msg = response.message ?? "已回滚至上一备份核心"
            daemonFeedbackMessage = msg
            showToast(msg)
            try? await Task.sleep(for: .milliseconds(650))
            reconnect()
        } catch let err as HelperClientError {
            handleDaemonClientError(err)
            await refreshHelperStatus()
            if helperStatus?.running == true { reconnect() }
        } catch {
            daemonErrorMessage = error.localizedDescription
            showToast("回滚失败：\(error.localizedDescription)")
            if helperStatus?.running == true { reconnect() }
        }
    }

    func performRuleSetRefresh() async {
        guard !isDaemonBusy else { return }
        guard helperInstalled else {
            showToast("尚未安装本机守护服务，请运行 scripts/install-daemon.sh 启用规则集刷新")
            return
        }

        isDaemonBusy = true
        isIntentionalDaemonMutation = true
        daemonOperationLabel = "正在停核备份 cache.db、清理缓存并重启刷新规则集…"
        daemonErrorMessage = nil
        daemonFeedbackMessage = nil
        coreUpdateSteps = []
        cancelActiveTasks()
        defer {
            isDaemonBusy = false
            isIntentionalDaemonMutation = false
            daemonOperationLabel = nil
        }

        do {
            let response = try await helperClient.refreshRuleSet()
            if let status = response.status {
                helperStatus = status
                externalConflictPIDs = status.externalConflictPIDs
                if let summary = status.ruleSetSummary, shouldUseHelperRuleSetSummary() {
                    ruleSetReport = summary
                    ruleSetError = nil
                }
            }
            coreUpdateSteps = response.steps ?? []
            let msg = response.message ?? "已刷新规则集并重启核心"
            daemonFeedbackMessage = msg
            showToast(msg)
            try? await Task.sleep(for: .milliseconds(700))
            await refreshRuleSetInspection()
            reconnect()
        } catch let err as HelperClientError {
            handleDaemonClientError(err)
            await refreshHelperStatus()
            if helperStatus?.running == true { reconnect() }
        } catch {
            daemonErrorMessage = error.localizedDescription
            showToast("刷新规则集失败：\(error.localizedDescription)")
            if helperStatus?.running == true { reconnect() }
        }
    }

    func setTakeoverMode(_ mode: TakeoverMode) async {
        guard !isDaemonBusy else { return }
        guard helperInstalled else {
            showToast("请先初始化本机守护服务后再切换接管模式")
            return
        }
        guard takeoverMode != mode else { return }

        isDaemonBusy = true
        isIntentionalDaemonMutation = true
        daemonOperationLabel = mode == .systemProxy
            ? "正在派生去 TUN 配置并切换至系统代理模式…"
            : "正在关闭系统代理并切换至 TUN 模式…"
        daemonErrorMessage = nil
        daemonFeedbackMessage = nil
        cancelActiveTasks()
        defer {
            isDaemonBusy = false
            isIntentionalDaemonMutation = false
            daemonOperationLabel = nil
        }

        do {
            let status = try await helperClient.setTakeoverMode(mode)
            helperStatus = status
            externalConflictPIDs = status.externalConflictPIDs
            if let ver = status.coreVersion, !ver.isEmpty {
                coreVersion = ver
            }
            let msg = mode == .systemProxy
                ? "已切换至系统代理模式" + (status.mixedInboundPort.map { "（127.0.0.1:\($0)）" } ?? "")
                : "已切换至 TUN 接管模式"
            daemonFeedbackMessage = msg
            showToast(msg)
            onStatusBarNeedsUpdate?()
            if status.running {
                try? await Task.sleep(for: .milliseconds(600))
                reconnect()
            } else {
                connectionState = .stopped
                onStatusBarNeedsUpdate?()
            }
        } catch let err as HelperClientError {
            handleDaemonClientError(err)
            await refreshHelperStatus()
            if helperStatus?.running == true { reconnect() }
        } catch {
            daemonErrorMessage = error.localizedDescription
            showToast("切换接管模式失败：\(error.localizedDescription)")
            await refreshHelperStatus()
            if helperStatus?.running == true { reconnect() }
        }
    }

    // MARK: - Outdated-helper one-click daemon upgrade

    /// Upgrades an outdated installed LaunchDaemon helper (e.g. 0.3.0) to the
    /// version bundled in this App, without touching the core binary or config.
    /// Flow: gracefully stop a running core → one administrator-privileged
    /// `install-daemon.sh --helper-bin ... --allowed-uid ...` run → poll the
    /// socket until it reports the bundled helper version → resume the core
    /// if it was running before the upgrade. Any failure (user cancels the
    /// admin prompt, script failure, poll timeout) surfaces a Chinese error
    /// and never pretends success.
    func upgradeHelperIfNeeded() async {
        guard !isUpgradingHelper, !isDaemonBusy, !isRunningSetupWizard else { return }
        guard helperInstalled else {
            let message = "尚未安装本机守护服务，请先使用「一键安装并开启 TUN」完成初始化，暂无需要升级的守护服务。"
            daemonErrorMessage = message
            showToast(message)
            return
        }
        // Refresh first so the stop/resume decisions use fresh daemon state.
        await refreshHelperStatus()
        guard helperInstalled, helperNeedsUpgrade else {
            helperUpgradeFeedback = "守护服务已是最新版本（v\(HelperConstants.helperVersion)）。"
            helperUpgradeError = nil
            return
        }

        isUpgradingHelper = true
        helperUpgradeFeedback = nil
        helperUpgradeError = nil
        isDaemonBusy = true
        daemonOperationLabel = "正在升级守护服务（需管理员授权）…"
        daemonErrorMessage = nil
        daemonFeedbackMessage = nil
        defer {
            isUpgradingHelper = false
            isDaemonBusy = false
            daemonOperationLabel = nil
        }

        let wasRunning = helperStatus?.running ?? false
        if wasRunning {
            do {
                let stopped = try await helperClient.stopCore()
                helperStatus = stopped
                externalConflictPIDs = stopped.externalConflictPIDs
                if stopped.running {
                    throw HelperClientError.connectionFailed("守护服务报告核心仍在运行")
                }
            } catch {
                let message = "升级守护服务已中止：停止正在运行的 sing-box 核心失败（\(error.localizedDescription)），请先手动停止核心后重试。"
                helperUpgradeError = message
                daemonErrorMessage = message
                showToast(message)
                return
            }
            cancelActiveTasks()
            let previousClient = client
            client = nil
            previousClient?.invalidate()
            connectionState = .stopped
            memoryBytes = 0
            smoothedSpeed = .zero
            speedSmoother.reset()
            speedHistory = []
            onStatusBarNeedsUpdate?()
        }

        let result = await setupWizard.runPrivilegedDaemonUpgrade()
        switch result {
        case .cancelled:
            let message = "已取消管理员授权，守护服务未升级。"
            helperUpgradeError = message
            daemonErrorMessage = message
            showToast(message)
            return
        case .failed(let detail):
            let message = "守护服务升级失败：\(detail)"
            helperUpgradeError = message
            daemonErrorMessage = message
            showToast(message)
            return
        case .succeeded:
            break
        }

        // install-daemon.sh bootstraps a fresh daemon in-process, but the socket
        // can briefly disappear/reappear; poll until it reports the bundled version.
        let upgraded = await pollForUpgradedHelper(timeout: 10)
        guard upgraded else {
            let message = "守护服务升级脚本已执行，但 10 秒内守护服务仍未报告 v\(HelperConstants.helperVersion)（当前：\(helperStatus?.helperVersion ?? "无响应")），请稍后点击「刷新状态」确认，或重试升级。"
            helperUpgradeError = message
            daemonErrorMessage = message
            showToast(message)
            return
        }

        helperUpgradeFeedback = "守护服务已升级到 v\(HelperConstants.helperVersion)"
        daemonFeedbackMessage = helperUpgradeFeedback
        showToast("守护服务已升级到 v\(HelperConstants.helperVersion)")

        if wasRunning {
            if externalConflictPIDs.isEmpty {
                await startCoreService()
                if helperStatus?.running != true {
                    let message = "守护服务已升级，但恢复 sing-box 核心失败，请点击电源开关手动启动。"
                    helperUpgradeError = message
                    daemonErrorMessage = message
                    showToast(message)
                }
            } else {
                let message = "守护服务已升级，但检测到外部 sing-box 冲突进程（PID: \(externalConflictPIDs.map(String.init).joined(separator: ", "))），未自动恢复核心，请先退出冲突进程后手动启动。"
                helperUpgradeError = message
                daemonErrorMessage = message
                showToast(message)
            }
        }
    }

    /// Polls `helperClient.getStatus()` every 0.5s until the installed helper
    /// reports the bundled version (and the socket is usable), up to `timeout`.
    private func pollForUpgradedHelper(timeout: TimeInterval) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if helperClient.isHelperInstalled() {
                do {
                    let status = try await helperClient.getStatus()
                    helperInstalled = true
                    helperStatus = status
                    externalConflictPIDs = status.externalConflictPIDs
                    if !HelperConstants.helperNeedsUpgrade(installedVersion: status.helperVersion) {
                        return true
                    }
                } catch {
                    // Socket still down / old daemon mid-restart: keep polling.
                }
            }
            try? await Task.sleep(for: .milliseconds(500))
        }
        await refreshHelperStatus()
        return helperInstalled && !helperNeedsUpgrade && helperStatus != nil
    }

    // MARK: - Phase 3 One-Click Setup Wizard

    func runOneClickSetupWizard() async {
        guard !isRunningSetupWizard, !isDaemonBusy else { return }
        isRunningSetupWizard = true
        setupWizardFeedback = nil
        setupWizardError = nil
        defer { isRunningSetupWizard = false }

        let result = await setupWizard.runInteractiveSetup()
        switch result {
        case .cancelled:
            return
        case .failed(let message):
            setupWizardError = message
            showToast(message)
        case .succeeded:
            setupWizardFeedback = "本机托管环境已初始化，正在连接 sing-box…"
            hasStoredAPISecret = keychain.hasValue(for: .apiSecret)
            await refreshHelperStatus()
            inspectRuleSets()
            if helperInstalled && helperStatus?.running == false && externalConflictPIDs.isEmpty {
                await startCoreService()
            } else {
                reconnect(force: true)
            }
            setupWizardFeedback = "托管环境已就绪"
        }
    }

    // MARK: - Phase 3 Subscription Quota (Multi-Source)

    func updateSubscriptionRefreshFrequency(_ freq: SubscriptionRefreshFrequency) {
        subscriptionRefreshFrequency = freq
        settings.subscriptionRefreshFrequency = freq
        scheduleAutoPushAppProfileIfNeeded()
    }

    func addSubscriptionSource(name: String, urlString: String) {
        let trimmedURL = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard SubscriptionQuotaService.validateSubscriptionURL(trimmedURL) != nil else { return }
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let displayName = trimmedName.isEmpty
            ? (URL(string: trimmedURL)?.host ?? "流量源")
            : trimmedName
        let source = SubscriptionSourceConfig(
            id: UUID().uuidString,
            name: displayName,
            urlString: trimmedURL,
            enabled: true
        )
        subscriptionSources.append(source)
        settings.subscriptionSources = subscriptionSources
        scheduleAutoPushAppProfileIfNeeded()
    }

    func setSubscriptionSourceEnabled(id: String, enabled: Bool) {
        guard let idx = subscriptionSources.firstIndex(where: { $0.id == id }) else { return }
        subscriptionSources[idx].enabled = enabled
        settings.subscriptionSources = subscriptionSources
        if !enabled {
            subscriptionQuotaSnapshots.removeAll { $0.sourceID == id }
        }
        if !hasEnabledSubscriptionSources {
            subscriptionQuotaSnapshots = []
            subscriptionQuotaState = .unconfigured
        }
        scheduleAutoPushAppProfileIfNeeded()
    }

    func moveSubscriptionSourceUp(id: String) {
        moveSubscriptionSource(id: id, direction: -1)
    }

    func moveSubscriptionSourceDown(id: String) {
        moveSubscriptionSource(id: id, direction: 1)
    }

    func moveSubscriptionSource(id: String, direction: Int) {
        guard let index = subscriptionSources.firstIndex(where: { $0.id == id }) else { return }
        let targetIndex = index + direction
        guard subscriptionSources.indices.contains(targetIndex) else { return }
        subscriptionSources.swapAt(index, targetIndex)
        settings.subscriptionSources = subscriptionSources
        scheduleAutoPushAppProfileIfNeeded()
    }

    func removeSubscriptionSource(id: String) {
        subscriptionSources.removeAll { $0.id == id }
        subscriptionQuotaSnapshots.removeAll { $0.sourceID == id }
        settings.subscriptionSources = subscriptionSources
        if !hasEnabledSubscriptionSources {
            subscriptionQuotaState = .unconfigured
        }
        scheduleAutoPushAppProfileIfNeeded()
    }

    func quotaSnapshot(forSourceID id: String) -> SubscriptionQuotaSnapshot? {
        subscriptionQuotaSnapshots.first(where: { $0.sourceID == id })
    }

    func refreshSubscriptionQuota(force: Bool = true) async {
        // Reload from UserDefaults if updated externally (e.g. via CLI defaults write).
        let storedSources = settings.subscriptionSources
        if storedSources != subscriptionSources {
            subscriptionSources = storedSources
        }

        let enabledSources = subscriptionSources.filter {
            $0.enabled && !$0.urlString.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        if enabledSources.isEmpty {
            subscriptionQuotaSnapshots = []
            subscriptionQuotaState = .unconfigured
            return
        }
        if isFetchingSubscriptionQuota { return }
        if !force && !SubscriptionQuotaService.shouldRefresh(
            frequency: subscriptionRefreshFrequency,
            lastFetched: lastSubscriptionFetchDate
        ) {
            return
        }

        isFetchingSubscriptionQuota = true
        if subscriptionQuotaSnapshots.isEmpty {
            subscriptionQuotaState = .loading
        }
        defer { isFetchingSubscriptionQuota = false }

        let token = try? keychain.read(for: .subscriptionToken)
        let snapshots = await subscriptionQuotaService.fetchQuotas(
            sources: enabledSources,
            bearerToken: token
        )
        subscriptionQuotaSnapshots = snapshots
        if let firstAvailable = snapshots.first(where: { $0.quota != nil }) {
            subscriptionQuotaState = firstAvailable.state
        } else if let firstSnapshot = snapshots.first {
            subscriptionQuotaState = firstSnapshot.state
        } else {
            subscriptionQuotaState = .unconfigured
        }
        let now = Date()
        lastSubscriptionFetchDate = now
        settings.lastSubscriptionFetchDate = now
    }

    // MARK: - Multi-Device Cloud Sync (iCloud Drive + WebDAV)

    var isCustomICloudSyncDirectory: Bool {
        syncICloudDirectoryPath != AppSettings.defaultICloudSyncPath
    }

    var iCloudSyncFolderDisplayName: String {
        let expanded = (syncICloudDirectoryPath as NSString).expandingTildeInPath
        return URL(fileURLWithPath: expanded, isDirectory: true).lastPathComponent
    }

    var isFullAutoBidirectionalSyncActive: Bool {
        guard syncBackendKind != .disabled else { return false }
        let backendReady: Bool = {
            switch syncBackendKind {
            case .disabled: return false
            case .icloudDrive: return isICloudDriveReady
            case .webdav: return !syncWebDAVURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }
        }()
        let encryptionReady = !syncEncryptionEnabled || hasSyncPassphrase
        return backendReady && encryptionReady && (syncIncludeAppProfile || syncIncludeCoreConfig)
    }

    private var managedCoreConfigPath: String {
        if let helperPath = helperStatus?.configPath, !helperPath.isEmpty {
            return helperPath
        }
        return "\(HelperConstants.defaultCoreDir)/config.json"
    }

    private func readCoreFileStamp() -> CoreFileStamp? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: managedCoreConfigPath),
              let modDate = attrs[.modificationDate] as? Date,
              let fileSize = attrs[.size] as? NSNumber else {
            return nil
        }
        return CoreFileStamp(mtime: modDate.timeIntervalSince1970, size: fileSize.uint64Value)
    }

    private func markCoreSyncWriteCooldown() {
        coreSyncCooldownUntil = Date().addingTimeInterval(5)
        lastObservedCoreFileStamp = readCoreFileStamp()
    }

    func refreshICloudDriveReadiness() async {
        guard syncBackendKind == .icloudDrive else {
            isICloudDriveReady = false
            iCloudDriveReadyStatus = nil
            return
        }
        let path = syncICloudDirectoryPath.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectivePath = path.isEmpty ? AppSettings.defaultICloudSyncPath : path
        let backend = ICloudDriveSyncBackend(directoryPath: effectivePath)
        do {
            _ = try await backend.testConnection()
            isICloudDriveReady = true
            iCloudDriveReadyStatus = "已就绪"
            restartCloudSyncMonitors()
        } catch {
            isICloudDriveReady = false
            iCloudDriveReadyStatus = error.localizedDescription
        }
    }

    func updateSyncBackendKind(_ kind: SyncBackendKind) {
        guard syncBackendKind != kind else { return }
        syncBackendKind = kind
        settings.syncBackendKind = kind
        cloudSyncError = nil
        cloudSyncFeedback = nil
        cloudSyncConflict = nil
        autoCoreSyncFailedRevision = nil
        if kind == .disabled {
            cloudSyncInspection = nil
            pendingRemoteCoreSync = nil
            isICloudDriveReady = false
            iCloudDriveReadyStatus = nil
            autoPushProfileTask?.cancel()
            autoPushProfileTask = nil
            autoPushCoreConfigTask?.cancel()
            autoPushCoreConfigTask = nil
            autoApplyCoreConfigTask?.cancel()
            autoApplyCoreConfigTask = nil
        } else if kind == .icloudDrive {
            Task { await refreshICloudDriveReadiness() }
        } else {
            isICloudDriveReady = false
            iCloudDriveReadyStatus = nil
        }
        restartCloudSyncAutoCheckTask()
        restartCloudSyncMonitors()
    }

    func updateSyncICloudDirectoryPath(_ path: String) {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolved = trimmed.isEmpty ? AppSettings.defaultICloudSyncPath : trimmed
        syncICloudDirectoryPath = resolved
        settings.syncICloudDirectoryPath = resolved
        cloudSyncError = nil
        cloudSyncFeedback = nil
        if syncBackendKind == .icloudDrive {
            Task { await refreshICloudDriveReadiness() }
        }
        restartCloudSyncMonitors()
    }

    func updateSyncWebDAVConfig(url: String, username: String) {
        let trimmedURL = url.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedUser = username.trimmingCharacters(in: .whitespacesAndNewlines)
        syncWebDAVURL = trimmedURL
        syncWebDAVUsername = trimmedUser
        settings.syncWebDAVURL = trimmedURL
        settings.syncWebDAVUsername = trimmedUser
        cloudSyncError = nil
        cloudSyncFeedback = nil
    }

    func updateSyncEncryptionEnabled(_ enabled: Bool) {
        syncEncryptionEnabled = enabled
        settings.syncEncryptionEnabled = enabled
        cloudSyncError = nil
        evaluateAndScheduleAutoCoreSync()
    }

    func updateSyncIncludeAppProfile(_ enabled: Bool) {
        syncIncludeAppProfile = enabled
        settings.syncIncludeAppProfile = enabled
    }

    func updateSyncIncludeCoreConfig(_ enabled: Bool) {
        syncIncludeCoreConfig = enabled
        settings.syncIncludeCoreConfig = enabled
        if !enabled {
            pendingRemoteCoreSync = nil
            autoPushCoreConfigTask?.cancel()
            autoPushCoreConfigTask = nil
            autoApplyCoreConfigTask?.cancel()
            autoApplyCoreConfigTask = nil
        }
        restartCloudSyncMonitors()
        evaluateAndScheduleAutoCoreSync()
    }

    func updateSyncAutoApplyAppProfile(_ enabled: Bool) {
        syncAutoApplyAppProfile = enabled
        settings.syncAutoApplyAppProfile = enabled
    }

    func updateSyncAutoApplyCoreConfig(_ enabled: Bool) {
        syncAutoApplyCoreConfig = enabled
        settings.syncAutoApplyCoreConfig = enabled
        if !enabled {
            autoApplyCoreConfigTask?.cancel()
            autoApplyCoreConfigTask = nil
        } else {
            evaluateAndScheduleAutoCoreSync()
        }
    }

    func updateSyncAutoCheckEnabled(_ enabled: Bool) {
        syncAutoCheckEnabled = enabled
        settings.syncAutoCheckEnabled = enabled
        restartCloudSyncAutoCheckTask()
    }

    func updateSyncDeviceName(_ name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        settings.syncDeviceName = trimmed
        syncDeviceName = settings.syncDeviceName
    }

    func saveWebDAVPassword(_ password: String) throws {
        try keychain.save(password, for: .webdavPassword)
        hasWebDAVPassword = !password.isEmpty
    }

    func clearWebDAVPassword() throws {
        try keychain.delete(for: .webdavPassword)
        hasWebDAVPassword = false
    }

    func saveSyncPassphrase(_ passphrase: String) throws {
        try keychain.save(passphrase, for: .syncPassphrase)
        hasSyncPassphrase = !passphrase.isEmpty
    }

    func clearSyncPassphrase() throws {
        try keychain.delete(for: .syncPassphrase)
        hasSyncPassphrase = false
    }

    /// Generates a high-entropy 4×6 grouped passphrase, stores it in Keychain, copies it to
    /// the pasteboard, and enables E2EE in one step. Never logs or exposes the secret in state.
    func generateAndEnableSyncPassphrase() -> (success: Bool, message: String) {
        let alphabet = Array("ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz23456789")
        var bytes = [UInt8](repeating: 0, count: 24)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        guard status == errSecSuccess else {
            return (false, "系统随机数生成失败，请手动输入口令")
        }
        let generated = bytes.enumerated().map { idx, byte -> String in
            let ch = String(alphabet[Int(byte) % alphabet.count])
            return (idx > 0 && idx % 6 == 0) ? "-\(ch)" : ch
        }.joined()

        do {
            try saveSyncPassphrase(generated)
            if !syncEncryptionEnabled {
                updateSyncEncryptionEnabled(true)
            }
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.setString(generated, forType: .string)
            let msg = "已生成并启用加密口令（已复制，去另一台 Mac 粘贴即可）"
            cloudSyncError = nil
            cloudSyncFeedback = msg
            return (true, msg)
        } catch {
            return (false, error.localizedDescription)
        }
    }

    /// Copies the Keychain-stored sync passphrase to the pasteboard on explicit user action.
    func copySyncPassphraseToClipboard() -> (success: Bool, message: String) {
        guard let stored = try? keychain.read(for: .syncPassphrase), !stored.isEmpty else {
            return (false, "Keychain 中未找到已保存的同步口令")
        }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(stored, forType: .string)
        return (true, "已复制同步口令到剪贴板")
    }

    func buildCloudSyncBackend() throws -> any CloudSyncBackend {
        switch syncBackendKind {
        case .disabled:
            throw CloudSyncError.invalidPath("请先启用 iCloud Drive 或 WebDAV 同步方式")
        case .icloudDrive:
            let path = syncICloudDirectoryPath.trimmingCharacters(in: .whitespacesAndNewlines)
            let effectivePath = path.isEmpty ? AppSettings.defaultICloudSyncPath : path
            return ICloudDriveSyncBackend(directoryPath: effectivePath)
        case .webdav:
            let trimmed = syncWebDAVURL.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, let url = URL(string: trimmed) else {
                throw CloudSyncError.invalidWebDAVURL
            }
            let password = (try? keychain.read(for: .webdavPassword)) ?? ""
            return try WebDAVSyncBackend(
                baseURL: url,
                username: syncWebDAVUsername.trimmingCharacters(in: .whitespacesAndNewlines),
                password: password
            )
        }
    }

    func testCloudSyncConnection() async {
        guard !isCloudSyncBusy else { return }
        isCloudSyncBusy = true
        cloudSyncError = nil
        cloudSyncFeedback = nil
        defer { isCloudSyncBusy = false }

        do {
            let backend = try buildCloudSyncBackend()
            let message = try await backend.testConnection()
            cloudSyncFeedback = message
        } catch {
            cloudSyncError = error.localizedDescription
        }
    }

    func inspectCloudSync(silent: Bool = false) async {
        guard syncBackendKind != .disabled, !isCloudSyncBusy else { return }
        isCloudSyncBusy = true
        if !silent {
            cloudSyncError = nil
            cloudSyncFeedback = nil
        }
        defer {
            isCloudSyncBusy = false
            evaluateAndScheduleAutoCoreSync()
        }

        do {
            let backend = try buildCloudSyncBackend()
            let inspection = try await cloudSyncCoordinator.inspect(
                backend: backend,
                backendKind: syncBackendKind,
                lastSyncedRevision: lastSyncedRevision,
                localAppProfileHash: settings.lastSyncedAppProfileHash,
                localCoreConfigHash: settings.lastSyncedCoreConfigHash
            )
            cloudSyncInspection = inspection

            guard let remote = inspection.remoteManifest else {
                pendingRemoteCoreSync = nil
                if !silent {
                    cloudSyncFeedback = "云端尚无同步记录，可点击「推送到云端」完成首次上传"
                }
                return
            }

            let hasAppUpdate = inspection.hasRemoteAppProfileUpdate && syncIncludeAppProfile
            let hasCoreUpdate = inspection.hasRemoteCoreConfigUpdate && syncIncludeCoreConfig
            var autoAppliedAppProfile = false

            if hasAppUpdate && syncAutoApplyAppProfile {
                let canDecrypt = !remote.encrypted || hasSyncPassphrase
                if canDecrypt {
                    let passphrase = remote.encrypted ? (try? keychain.read(for: .syncPassphrase)) : nil
                    if !remote.encrypted || !(passphrase ?? "").isEmpty {
                        do {
                            let snapshot = try await cloudSyncCoordinator.pullAppProfile(
                                backend: backend,
                                manifest: remote,
                                passphrase: passphrase
                            )
                            applySyncedAppProfileSnapshot(snapshot)
                            settings.lastSyncedAppProfileHash = remote.appProfileSHA256 ?? ""
                            autoAppliedAppProfile = true
                            if !hasCoreUpdate {
                                lastSyncedRevision = remote.revision
                                settings.lastSyncedRevision = remote.revision
                                let now = Date()
                                lastSyncedAt = now
                                settings.lastSyncedAt = now
                            }
                        } catch {
                            if !silent {
                                cloudSyncError = error.localizedDescription
                            }
                        }
                    }
                }
            }

            if hasCoreUpdate {
                if remote.revision != dismissedRemoteCoreRevision {
                    pendingRemoteCoreSync = RemoteCoreSyncNotice(
                        deviceName: remote.deviceName,
                        updatedAt: remote.updatedAt,
                        revision: remote.revision,
                        encrypted: remote.encrypted
                    )
                }
            } else {
                pendingRemoteCoreSync = nil
            }

            if !silent && cloudSyncError == nil {
                if autoAppliedAppProfile && hasCoreUpdate {
                    cloudSyncFeedback = "已静默同步 App 偏好，并发现来自「\(remote.deviceName)」的新核心配置（Rev #\(remote.revision)）"
                } else if autoAppliedAppProfile {
                    cloudSyncFeedback = "已自动应用来自「\(remote.deviceName)」的 App 偏好（Rev #\(remote.revision)）"
                } else if hasCoreUpdate || hasAppUpdate {
                    cloudSyncFeedback = "发现来自「\(remote.deviceName)」的新版本（Rev #\(remote.revision)）"
                } else {
                    cloudSyncFeedback = "已与云端同步（Rev #\(remote.revision) · \(remote.deviceName)）"
                }
            }
        } catch {
            if !silent {
                cloudSyncError = error.localizedDescription
            }
        }
    }

    func pushCloudSync(forceOverwrite: Bool = false) async {
        guard syncBackendKind != .disabled, !isCloudSyncBusy else { return }
        guard syncIncludeAppProfile || syncIncludeCoreConfig else {
            cloudSyncError = "请至少勾选一项同步内容（App 偏好设置或 sing-box 核心配置）"
            return
        }

        isCloudSyncBusy = true
        cloudSyncError = nil
        cloudSyncFeedback = nil
        defer { isCloudSyncBusy = false }

        let passphrase: String?
        if syncEncryptionEnabled {
            let stored = try? keychain.read(for: .syncPassphrase)
            guard let stored, !stored.isEmpty else {
                cloudSyncError = "已开启端到端加密，请先设置同步口令"
                return
            }
            passphrase = stored
        } else {
            passphrase = nil
        }

        do {
            let backend = try buildCloudSyncBackend()

            var coreData: Data?
            if syncIncludeCoreConfig {
                if !helperInstalled || helperStatus == nil {
                    await refreshHelperStatus()
                }
                if let helperErr = checkHelperReadyForCoreConfigSync() {
                    cloudSyncError = helperErr
                    return
                }
                coreData = try await exportCoreConfigViaHelper()
            }

            let appProfile: SyncAppProfileSnapshot? = syncIncludeAppProfile
                ? settings.exportSyncAppProfile()
                : nil

            let manifest = try await cloudSyncCoordinator.push(
                backend: backend,
                deviceName: syncDeviceName,
                passphrase: passphrase,
                encrypt: syncEncryptionEnabled,
                appProfile: appProfile,
                coreConfigData: coreData,
                expectedBaseRevision: lastSyncedRevision,
                forceOverwrite: forceOverwrite
            )

            lastSyncedRevision = manifest.revision
            settings.lastSyncedRevision = manifest.revision
            let now = Date()
            lastSyncedAt = now
            settings.lastSyncedAt = now
            if let appHash = manifest.appProfileSHA256 {
                settings.lastSyncedAppProfileHash = appHash
            }
            if coreData != nil, let coreHash = manifest.coreConfigNormalizedSHA256 ?? manifest.coreConfigSHA256 {
                settings.lastSyncedCoreConfigHash = coreHash
                markCoreSyncWriteCooldown()
            }
            cloudSyncConflict = nil
            pendingRemoteCoreSync = nil
            dismissedRemoteCoreRevision = nil
            autoCoreSyncFailedRevision = nil
            cloudSyncInspection = CloudSyncInspection(
                backend: syncBackendKind,
                remoteManifest: manifest,
                comparison: .inSync,
                hasRemoteAppProfileUpdate: false,
                hasRemoteCoreConfigUpdate: false,
                checkedAt: now
            )

            let prefix = syncEncryptionEnabled ? "已加密推送" : "已推送"
            cloudSyncFeedback = "\(prefix)到 \(syncBackendKind.displayName) · Rev #\(manifest.revision)"
        } catch let syncErr as CloudSyncError {
            if case .conflictDetected(let remoteDevice, let remoteUpdatedAt, let remoteRevision) = syncErr {
                cloudSyncConflict = CloudSyncConflictNotice(
                    remoteDeviceName: remoteDevice,
                    remoteUpdatedAt: remoteUpdatedAt,
                    remoteRevision: remoteRevision
                )
            }
            cloudSyncError = syncErr.localizedDescription
        } catch {
            cloudSyncError = error.localizedDescription
        }
    }

    func applyRemoteAppProfileOnly() async {
        guard syncBackendKind != .disabled, !isCloudSyncBusy else { return }
        isCloudSyncBusy = true
        cloudSyncError = nil
        cloudSyncFeedback = nil
        defer { isCloudSyncBusy = false }

        do {
            let backend = try buildCloudSyncBackend()
            let inspection = try await cloudSyncCoordinator.inspect(
                backend: backend,
                backendKind: syncBackendKind,
                lastSyncedRevision: lastSyncedRevision,
                localAppProfileHash: settings.lastSyncedAppProfileHash,
                localCoreConfigHash: settings.lastSyncedCoreConfigHash
            )
            cloudSyncInspection = inspection

            guard let remote = inspection.remoteManifest else {
                cloudSyncError = "云端暂无同步记录"
                return
            }
            guard remote.appProfileFile != nil else {
                cloudSyncError = "云端清单不包含 App 偏好设置"
                return
            }

            let passphrase: String?
            if remote.encrypted {
                let stored = try? keychain.read(for: .syncPassphrase)
                guard let stored, !stored.isEmpty else {
                    cloudSyncError = "远端同步数据已加密，请先填写相同的同步口令"
                    return
                }
                passphrase = stored
            } else {
                passphrase = nil
            }

            let snapshot = try await cloudSyncCoordinator.pullAppProfile(
                backend: backend,
                manifest: remote,
                passphrase: passphrase
            )
            applySyncedAppProfileSnapshot(snapshot)
            settings.lastSyncedAppProfileHash = remote.appProfileSHA256 ?? ""

            let hasPendingCore = syncIncludeCoreConfig && inspection.hasRemoteCoreConfigUpdate
            if !hasPendingCore {
                lastSyncedRevision = remote.revision
                settings.lastSyncedRevision = remote.revision
                let now = Date()
                lastSyncedAt = now
                settings.lastSyncedAt = now
                cloudSyncConflict = nil
            }

            cloudSyncFeedback = "已应用来自「\(remote.deviceName)」的 App 偏好（Rev #\(remote.revision)）"
        } catch {
            cloudSyncError = error.localizedDescription
        }
    }

    func applyRemoteCoreConfig(isAutomatic: Bool = false) async {
        if !isAutomatic {
            autoCoreSyncFailedRevision = nil
        }
        guard syncBackendKind != .disabled, !isCloudSyncBusy else { return }
        let targetRevision = pendingRemoteCoreSync?.revision ?? cloudSyncInspection?.remoteManifest?.revision
        isCloudSyncBusy = true
        if !isAutomatic {
            cloudSyncError = nil
            cloudSyncFeedback = nil
        }
        defer { isCloudSyncBusy = false }

        if !helperInstalled || helperStatus == nil {
            await refreshHelperStatus()
        }
        if let helperErr = checkHelperReadyForCoreConfigSync() {
            if isAutomatic {
                if let rev = targetRevision {
                    autoCoreSyncFailedRevision = rev
                }
                cloudSyncError = helperErr
            } else {
                cloudSyncError = helperErr
                showToast(helperErr)
            }
            return
        }

        do {
            let backend = try buildCloudSyncBackend()
            let inspection = try await cloudSyncCoordinator.inspect(
                backend: backend,
                backendKind: syncBackendKind,
                lastSyncedRevision: lastSyncedRevision,
                localAppProfileHash: settings.lastSyncedAppProfileHash,
                localCoreConfigHash: settings.lastSyncedCoreConfigHash
            )
            cloudSyncInspection = inspection

            guard let remote = inspection.remoteManifest else {
                if !isAutomatic {
                    cloudSyncError = "云端暂无同步记录"
                }
                return
            }
            guard remote.coreConfigFile != nil else {
                if !isAutomatic {
                    cloudSyncError = "云端清单不包含 sing-box 核心配置"
                }
                return
            }

            let passphrase: String?
            if remote.encrypted {
                let stored = try? keychain.read(for: .syncPassphrase)
                guard let stored, !stored.isEmpty else {
                    let msg = "远端核心配置已加密，请先在设置中填写相同的同步口令"
                    cloudSyncError = msg
                    if !isAutomatic {
                        showToast(msg)
                    }
                    return
                }
                passphrase = stored
            } else {
                passphrase = nil
            }

            let coreData = try await cloudSyncCoordinator.pullCoreConfig(
                backend: backend,
                manifest: remote,
                passphrase: passphrase
            )

            try await applyCoreConfigViaHelper(coreData)

            let normalizedHash = remote.coreConfigNormalizedSHA256
                ?? CloudSyncCoordinator.normalizedCoreConfigHash(from: coreData)
            settings.lastSyncedCoreConfigHash = normalizedHash
            markCoreSyncWriteCooldown()

            let hasPendingApp = syncIncludeAppProfile && inspection.hasRemoteAppProfileUpdate
            if !hasPendingApp {
                lastSyncedRevision = remote.revision
                settings.lastSyncedRevision = remote.revision
                let now = Date()
                lastSyncedAt = now
                settings.lastSyncedAt = now
            }
            pendingRemoteCoreSync = nil
            cloudSyncConflict = nil
            dismissedRemoteCoreRevision = nil
            autoCoreSyncFailedRevision = nil
            cloudSyncError = nil
            cloudSyncInspection = CloudSyncInspection(
                backend: syncBackendKind,
                remoteManifest: remote,
                comparison: hasPendingApp ? .remoteNewer : .inSync,
                hasRemoteAppProfileUpdate: hasPendingApp,
                hasRemoteCoreConfigUpdate: false,
                checkedAt: Date()
            )

            await refreshHelperStatus()
            await refreshRuleSetInspection()
            if helperStatus?.running == true {
                try? await Task.sleep(for: .milliseconds(550))
                reconnect(force: true)
            }

            if isAutomatic {
                let msg = "已自动同步来自「\(remote.deviceName)」的最新核心配置"
                cloudSyncFeedback = msg
                showToast(msg)
            } else {
                cloudSyncFeedback = "已校验并应用来自「\(remote.deviceName)」的核心配置（Rev #\(remote.revision)）"
                showToast("已校验并应用来自「\(remote.deviceName)」的核心配置")
            }
        } catch {
            if isAutomatic {
                if let rev = targetRevision ?? cloudSyncInspection?.remoteManifest?.revision {
                    autoCoreSyncFailedRevision = rev
                }
                cloudSyncError = "自动应用云端核心配置失败（已安全回滚，可手动重试）：\(error.localizedDescription)"
            } else {
                cloudSyncError = error.localizedDescription
                showToast("应用云端配置失败：\(error.localizedDescription)")
            }
            await refreshHelperStatus()
            if helperStatus?.running == true {
                reconnect(force: false)
            }
        }
    }

    func pullAndApplyCloudSync() async {
        guard syncBackendKind != .disabled, !isCloudSyncBusy else { return }
        guard syncIncludeAppProfile || syncIncludeCoreConfig else {
            cloudSyncError = "请至少勾选一项同步内容（App 偏好设置或 sing-box 核心配置）"
            return
        }

        isCloudSyncBusy = true
        cloudSyncError = nil
        cloudSyncFeedback = nil
        defer { isCloudSyncBusy = false }

        do {
            let backend = try buildCloudSyncBackend()
            let inspection = try await cloudSyncCoordinator.inspect(
                backend: backend,
                backendKind: syncBackendKind,
                lastSyncedRevision: lastSyncedRevision,
                localAppProfileHash: settings.lastSyncedAppProfileHash,
                localCoreConfigHash: settings.lastSyncedCoreConfigHash
            )
            cloudSyncInspection = inspection

            guard let remote = inspection.remoteManifest else {
                cloudSyncFeedback = "云端暂无可拉取的同步记录"
                return
            }

            let willApplyApp = syncIncludeAppProfile && remote.appProfileFile != nil
            let willApplyCore = syncIncludeCoreConfig && remote.coreConfigFile != nil
            guard willApplyApp || willApplyCore else {
                cloudSyncFeedback = "云端清单未包含当前已勾选的同步项"
                return
            }

            let passphrase: String?
            if remote.encrypted {
                let stored = try? keychain.read(for: .syncPassphrase)
                guard let stored, !stored.isEmpty else {
                    cloudSyncError = "远端同步数据已加密，请先填写相同的同步口令"
                    return
                }
                passphrase = stored
            } else {
                passphrase = nil
            }

            if willApplyCore {
                if !helperInstalled || helperStatus == nil {
                    await refreshHelperStatus()
                }
                if let helperErr = checkHelperReadyForCoreConfigSync() {
                    cloudSyncError = helperErr
                    return
                }
            }

            var appliedParts: [String] = []
            if willApplyApp {
                let snapshot = try await cloudSyncCoordinator.pullAppProfile(
                    backend: backend,
                    manifest: remote,
                    passphrase: passphrase
                )
                applySyncedAppProfileSnapshot(snapshot)
                settings.lastSyncedAppProfileHash = remote.appProfileSHA256 ?? ""
                appliedParts.append("App 偏好")
            }

            if willApplyCore {
                let coreData = try await cloudSyncCoordinator.pullCoreConfig(
                    backend: backend,
                    manifest: remote,
                    passphrase: passphrase
                )
                try await applyCoreConfigViaHelper(coreData)
                settings.lastSyncedCoreConfigHash = remote.coreConfigNormalizedSHA256
                    ?? CloudSyncCoordinator.normalizedCoreConfigHash(from: coreData)
                markCoreSyncWriteCooldown()
                autoCoreSyncFailedRevision = nil
                appliedParts.append("核心配置")
            }

            lastSyncedRevision = remote.revision
            settings.lastSyncedRevision = remote.revision
            let now = Date()
            lastSyncedAt = now
            settings.lastSyncedAt = now
            pendingRemoteCoreSync = nil
            cloudSyncConflict = nil
            dismissedRemoteCoreRevision = nil
            cloudSyncInspection = CloudSyncInspection(
                backend: syncBackendKind,
                remoteManifest: remote,
                comparison: .inSync,
                hasRemoteAppProfileUpdate: false,
                hasRemoteCoreConfigUpdate: false,
                checkedAt: now
            )

            if willApplyCore {
                await refreshHelperStatus()
                await refreshRuleSetInspection()
                if helperStatus?.running == true {
                    try? await Task.sleep(for: .milliseconds(550))
                    reconnect(force: true)
                }
                showToast("已校验并应用来自「\(remote.deviceName)」的云端配置")
            }

            cloudSyncFeedback = "已同步来自「\(remote.deviceName)」的\(appliedParts.joined(separator: "与"))（Rev #\(remote.revision)）"
        } catch {
            cloudSyncError = error.localizedDescription
        }
    }

    func smartSyncNow() async {
        guard syncBackendKind != .disabled, !isCloudSyncBusy else { return }
        guard syncIncludeAppProfile || syncIncludeCoreConfig else {
            cloudSyncError = "请至少勾选一项同步内容（App 偏好设置或 sing-box 核心配置）"
            return
        }

        autoPushProfileTask?.cancel()
        autoPushProfileTask = nil

        isCloudSyncBusy = true
        cloudSyncError = nil
        cloudSyncFeedback = nil
        defer { isCloudSyncBusy = false }

        do {
            let backend = try buildCloudSyncBackend()
            let inspection = try await cloudSyncCoordinator.inspect(
                backend: backend,
                backendKind: syncBackendKind,
                lastSyncedRevision: lastSyncedRevision,
                localAppProfileHash: settings.lastSyncedAppProfileHash,
                localCoreConfigHash: settings.lastSyncedCoreConfigHash
            )
            cloudSyncInspection = inspection

            switch inspection.comparison {
            case .noRemote, .localNewer, .inSync:
                let passphrase: String?
                if syncEncryptionEnabled {
                    let stored = try? keychain.read(for: .syncPassphrase)
                    guard let stored, !stored.isEmpty else {
                        cloudSyncError = "已开启端到端加密，请先设置或生成同步口令"
                        return
                    }
                    passphrase = stored
                } else {
                    passphrase = nil
                }

                var coreData: Data?
                var helperWarningSuffix: String?
                if syncIncludeCoreConfig {
                    if !helperInstalled || helperStatus == nil {
                        await refreshHelperStatus()
                    }
                    if let helperErr = checkHelperReadyForCoreConfigSync() {
                        if syncIncludeAppProfile {
                            helperWarningSuffix = "（核心配置需升级守护服务至 v\(HelperConstants.helperVersion) 后同步）"
                        } else {
                            cloudSyncError = helperErr
                            return
                        }
                    } else {
                        coreData = try await exportCoreConfigViaHelper()
                    }
                }

                let appProfile: SyncAppProfileSnapshot? = syncIncludeAppProfile
                    ? settings.exportSyncAppProfile()
                    : nil

                let manifest = try await cloudSyncCoordinator.push(
                    backend: backend,
                    deviceName: syncDeviceName,
                    passphrase: passphrase,
                    encrypt: syncEncryptionEnabled,
                    appProfile: appProfile,
                    coreConfigData: coreData,
                    expectedBaseRevision: lastSyncedRevision,
                    forceOverwrite: false,
                    preserveExistingRemoteCoreConfig: coreData == nil
                )

                lastSyncedRevision = manifest.revision
                settings.lastSyncedRevision = manifest.revision
                let now = Date()
                lastSyncedAt = now
                settings.lastSyncedAt = now
                if let appHash = manifest.appProfileSHA256 {
                    settings.lastSyncedAppProfileHash = appHash
                }
                if coreData != nil, let coreHash = manifest.coreConfigNormalizedSHA256 ?? manifest.coreConfigSHA256 {
                    settings.lastSyncedCoreConfigHash = coreHash
                    markCoreSyncWriteCooldown()
                }
                cloudSyncConflict = nil
                pendingRemoteCoreSync = nil
                dismissedRemoteCoreRevision = nil
                autoCoreSyncFailedRevision = nil
                cloudSyncInspection = CloudSyncInspection(
                    backend: syncBackendKind,
                    remoteManifest: manifest,
                    comparison: .inSync,
                    hasRemoteAppProfileUpdate: false,
                    hasRemoteCoreConfigUpdate: false,
                    checkedAt: now
                )
                if syncBackendKind == .icloudDrive {
                    isICloudDriveReady = true
                    iCloudDriveReadyStatus = "已就绪"
                }

                let prefix = syncEncryptionEnabled ? "已加密同步" : "已同步"
                let suffix = helperWarningSuffix ?? ""
                cloudSyncFeedback = "\(prefix)到 \(syncBackendKind.displayName) · Rev #\(manifest.revision)\(suffix)"

            case .remoteNewer:
                guard let remote = inspection.remoteManifest else { return }

                let passphrase: String?
                if remote.encrypted {
                    let stored = try? keychain.read(for: .syncPassphrase)
                    guard let stored, !stored.isEmpty else {
                        cloudSyncError = "远端同步数据已加密，请先输入相同的同步口令"
                        return
                    }
                    passphrase = stored
                } else {
                    passphrase = nil
                }

                var appliedAppProfile = false
                if syncIncludeAppProfile && inspection.hasRemoteAppProfileUpdate && remote.appProfileFile != nil {
                    let snapshot = try await cloudSyncCoordinator.pullAppProfile(
                        backend: backend,
                        manifest: remote,
                        passphrase: passphrase
                    )
                    applySyncedAppProfileSnapshot(snapshot)
                    settings.lastSyncedAppProfileHash = remote.appProfileSHA256 ?? ""
                    appliedAppProfile = true
                }

                let hasPendingCore = syncIncludeCoreConfig
                    && inspection.hasRemoteCoreConfigUpdate
                    && remote.coreConfigFile != nil

                if hasPendingCore {
                    dismissedRemoteCoreRevision = nil
                    pendingRemoteCoreSync = RemoteCoreSyncNotice(
                        deviceName: remote.deviceName,
                        updatedAt: remote.updatedAt,
                        revision: remote.revision,
                        encrypted: remote.encrypted
                    )
                    cloudSyncFeedback = appliedAppProfile
                        ? "已从「\(remote.deviceName)」同步最新偏好，并发现新核心配置（Rev #\(remote.revision)）"
                        : "发现来自「\(remote.deviceName)」的新核心配置（Rev #\(remote.revision)），请校验并应用"
                } else {
                    lastSyncedRevision = remote.revision
                    settings.lastSyncedRevision = remote.revision
                    let now = Date()
                    lastSyncedAt = now
                    settings.lastSyncedAt = now
                    pendingRemoteCoreSync = nil
                    cloudSyncConflict = nil
                    cloudSyncInspection = CloudSyncInspection(
                        backend: syncBackendKind,
                        remoteManifest: remote,
                        comparison: .inSync,
                        hasRemoteAppProfileUpdate: false,
                        hasRemoteCoreConfigUpdate: false,
                        checkedAt: now
                    )
                    if appliedAppProfile {
                        let msg = "已从「\(remote.deviceName)」同步最新偏好"
                        cloudSyncFeedback = msg
                        showToast(msg)
                    } else {
                        cloudSyncFeedback = "已与云端同步（Rev #\(remote.revision)）"
                    }
                }

            case .diverged:
                if let remote = inspection.remoteManifest {
                    cloudSyncConflict = CloudSyncConflictNotice(
                        remoteDeviceName: remote.deviceName,
                        remoteUpdatedAt: remote.updatedAt,
                        remoteRevision: remote.revision
                    )
                }
                cloudSyncError = "检测到双端配置冲突，请选择以云端或本机为准"
            }
        } catch let syncErr as CloudSyncError {
            if case .conflictDetected(let remoteDevice, let remoteUpdatedAt, let remoteRevision) = syncErr {
                cloudSyncConflict = CloudSyncConflictNotice(
                    remoteDeviceName: remoteDevice,
                    remoteUpdatedAt: remoteUpdatedAt,
                    remoteRevision: remoteRevision
                )
            }
            cloudSyncError = syncErr.localizedDescription
        } catch {
            cloudSyncError = error.localizedDescription
        }
    }

    func scheduleAutoPushAppProfileIfNeeded() {
        guard !isApplyingRemoteProfile else { return }
        guard syncBackendKind != .disabled, syncIncludeAppProfile else { return }

        autoPushProfileTask?.cancel()
        autoPushProfileTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard let self, !Task.isCancelled else { return }
            self.autoPushProfileTask = nil
            await self.performAutoPushAppProfileIfEligible()
        }
    }

    private func computeCurrentAppProfileHash() -> String? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        guard let data = try? encoder.encode(settings.exportSyncAppProfile()) else { return nil }
        return SyncCrypto.sha256Hex(data)
    }

    private func performAutoPushAppProfileIfEligible() async {
        guard !isApplyingRemoteProfile, !isSystemSleeping else { return }
        guard syncBackendKind != .disabled, syncIncludeAppProfile else { return }
        guard !isCloudSyncBusy, cloudSyncConflict == nil else { return }

        let passphrase: String?
        if syncEncryptionEnabled {
            guard let stored = try? keychain.read(for: .syncPassphrase), !stored.isEmpty else {
                return
            }
            passphrase = stored
        } else {
            passphrase = nil
        }

        if let currentHash = computeCurrentAppProfileHash(),
           lastSyncedRevision > 0,
           currentHash == settings.lastSyncedAppProfileHash {
            return
        }

        var shouldFallbackToSilentInspect = false
        isCloudSyncBusy = true
        defer {
            isCloudSyncBusy = false
            if shouldFallbackToSilentInspect {
                Task { [weak self] in
                    await self?.inspectCloudSync(silent: true)
                }
            }
        }

        do {
            let backend = try buildCloudSyncBackend()
            let inspection = try await cloudSyncCoordinator.inspect(
                backend: backend,
                backendKind: syncBackendKind,
                lastSyncedRevision: lastSyncedRevision,
                localAppProfileHash: settings.lastSyncedAppProfileHash,
                localCoreConfigHash: settings.lastSyncedCoreConfigHash
            )
            if let remote = inspection.remoteManifest, remote.revision > lastSyncedRevision {
                // Cloud is already ahead of this Mac — never force-push; silently inspect instead.
                shouldFallbackToSilentInspect = true
                return
            }

            let manifest = try await cloudSyncCoordinator.push(
                backend: backend,
                deviceName: syncDeviceName,
                passphrase: passphrase,
                encrypt: syncEncryptionEnabled,
                appProfile: settings.exportSyncAppProfile(),
                coreConfigData: nil,
                expectedBaseRevision: lastSyncedRevision,
                forceOverwrite: false,
                preserveExistingRemoteCoreConfig: true
            )

            lastSyncedRevision = manifest.revision
            settings.lastSyncedRevision = manifest.revision
            let now = Date()
            lastSyncedAt = now
            settings.lastSyncedAt = now
            if let appHash = manifest.appProfileSHA256 {
                settings.lastSyncedAppProfileHash = appHash
            }
            cloudSyncInspection = CloudSyncInspection(
                backend: syncBackendKind,
                remoteManifest: manifest,
                comparison: .inSync,
                hasRemoteAppProfileUpdate: false,
                hasRemoteCoreConfigUpdate: false,
                checkedAt: now
            )
        } catch let syncErr as CloudSyncError {
            if case .conflictDetected = syncErr {
                shouldFallbackToSilentInspect = true
            }
        } catch {
            // Silent background auto-push never interrupts the user on transient failures.
        }
    }

    func dismissPendingRemoteCoreSync() {
        if let notice = pendingRemoteCoreSync {
            dismissedRemoteCoreRevision = notice.revision
            pendingRemoteCoreSync = nil
        }
    }

    private func restartCloudSyncAutoCheckTask() {
        cloudSyncAutoCheckTask?.cancel()
        cloudSyncAutoCheckTask = nil
        guard syncBackendKind != .disabled, syncAutoCheckEnabled else { return }

        cloudSyncAutoCheckTask = Task { [weak self] in
            // Delay 3 seconds after launch so startup first paint stays responsive.
            try? await Task.sleep(for: .seconds(3))
            while !Task.isCancelled {
                guard let self else { return }
                if self.syncBackendKind != .disabled && self.syncAutoCheckEnabled && !self.isSystemSleeping {
                    await self.inspectCloudSync(silent: true)
                }
                // 3-minute fallback polling benefits WebDAV and acts as a safety net for iCloud Drive.
                try? await Task.sleep(for: .seconds(180))
            }
        }
    }

    private func restartCloudSyncMonitors() {
        // 1. iCloud Drive directory kqueue monitor (2s debounce)
        if syncBackendKind == .icloudDrive {
            let path = syncICloudDirectoryPath.trimmingCharacters(in: .whitespacesAndNewlines)
            let effectivePath = path.isEmpty ? AppSettings.defaultICloudSyncPath : path
            iCloudDirectoryMonitor.start(directoryPath: effectivePath, debounceSeconds: 2.0) { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self, !self.isSystemSleeping else { return }
                    await self.inspectCloudSync(silent: true)
                }
            }
        } else {
            iCloudDirectoryMonitor.stop()
        }

        // 2. Local managed core config directory kqueue monitor + 60s lightweight stat(2) fallback
        coreConfigFallbackPollTask?.cancel()
        coreConfigFallbackPollTask = nil
        coreDirectoryMonitor.stop()

        guard syncBackendKind != .disabled, syncIncludeCoreConfig else { return }
        if lastObservedCoreFileStamp == nil {
            lastObservedCoreFileStamp = readCoreFileStamp()
        }

        let coreDir = URL(fileURLWithPath: managedCoreConfigPath).deletingLastPathComponent().path
        coreDirectoryMonitor.start(directoryPath: coreDir, debounceSeconds: 2.0) { [weak self] in
            Task { @MainActor [weak self] in
                self?.handleLocalCoreDirectoryEvent()
            }
        }

        coreConfigFallbackPollTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
                guard let self, !Task.isCancelled else { return }
                guard !self.isSystemSleeping else { continue }
                self.handleLocalCoreDirectoryEvent()
            }
        }
    }

    private func handleLocalCoreDirectoryEvent() {
        guard syncBackendKind != .disabled, syncIncludeCoreConfig, !isSystemSleeping else { return }
        if let cooldown = coreSyncCooldownUntil, Date() < cooldown {
            lastObservedCoreFileStamp = readCoreFileStamp()
            return
        }
        guard let currentStamp = readCoreFileStamp() else { return }
        if lastObservedCoreFileStamp == nil {
            lastObservedCoreFileStamp = currentStamp
            return
        }
        guard currentStamp != lastObservedCoreFileStamp else { return }

        autoPushCoreConfigTask?.cancel()
        autoPushCoreConfigTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            guard let self, !Task.isCancelled else { return }
            self.autoPushCoreConfigTask = nil
            await self.performAutoPushCoreConfigIfEligible()
        }
    }

    private func autoCorePushContext(hasCoreConfigChange: Bool) -> CloudAutoCorePushContext {
        CloudAutoCorePushContext(
            syncEnabled: syncBackendKind != .disabled,
            includeCoreConfig: syncIncludeCoreConfig,
            isHelperReady: checkHelperReadyForCoreConfigSync() == nil,
            isEncryptionReady: !syncEncryptionEnabled || hasSyncPassphrase,
            hasConflict: cloudSyncConflict != nil,
            isBusy: isBusyForAutoUpdate,
            hasCoreConfigChange: hasCoreConfigChange
        )
    }

    private func performAutoPushCoreConfigIfEligible() async {
        if let cooldown = coreSyncCooldownUntil, Date() < cooldown {
            lastObservedCoreFileStamp = readCoreFileStamp()
            return
        }
        let currentStamp = readCoreFileStamp()
        let hasFileMutation = currentStamp != nil && currentStamp != lastObservedCoreFileStamp

        guard CloudAutoSyncPolicy.evaluateAutoCorePush(
            autoCorePushContext(hasCoreConfigChange: hasFileMutation)
        ) == .proceed else {
            return
        }

        let passphrase: String?
        if syncEncryptionEnabled {
            guard let stored = try? keychain.read(for: .syncPassphrase), !stored.isEmpty else {
                return
            }
            passphrase = stored
        } else {
            passphrase = nil
        }

        isCloudSyncBusy = true
        defer { isCloudSyncBusy = false }

        do {
            let coreData = try await exportCoreConfigViaHelper()
            let normalizedHash = CloudSyncCoordinator.normalizedCoreConfigHash(from: coreData)

            // Anti-ping-pong guardrail: if shared config excluding clash_api is unchanged, stop silently.
            if !settings.lastSyncedCoreConfigHash.isEmpty && normalizedHash == settings.lastSyncedCoreConfigHash {
                lastObservedCoreFileStamp = currentStamp
                return
            }

            let backend = try buildCloudSyncBackend()
            let inspection = try await cloudSyncCoordinator.inspect(
                backend: backend,
                backendKind: syncBackendKind,
                lastSyncedRevision: lastSyncedRevision,
                localAppProfileHash: settings.lastSyncedAppProfileHash,
                localCoreConfigHash: settings.lastSyncedCoreConfigHash
            )
            cloudSyncInspection = inspection

            if let remote = inspection.remoteManifest, remote.revision > lastSyncedRevision {
                // Offline concurrent edit on both Macs -> prompt_user, never overwrite silently.
                cloudSyncConflict = CloudSyncConflictNotice(
                    remoteDeviceName: remote.deviceName,
                    remoteUpdatedAt: remote.updatedAt,
                    remoteRevision: remote.revision
                )
                cloudSyncError = "检测到双端核心配置同时修改：云端已被「\(remote.deviceName)」更新至 Rev #\(remote.revision)，请选择以云端或本机为准"
                return
            }

            let appProfile: SyncAppProfileSnapshot? = syncIncludeAppProfile
                ? settings.exportSyncAppProfile()
                : nil

            let manifest = try await cloudSyncCoordinator.push(
                backend: backend,
                deviceName: syncDeviceName,
                passphrase: passphrase,
                encrypt: syncEncryptionEnabled,
                appProfile: appProfile,
                coreConfigData: coreData,
                expectedBaseRevision: lastSyncedRevision,
                forceOverwrite: false
            )

            lastSyncedRevision = manifest.revision
            settings.lastSyncedRevision = manifest.revision
            let now = Date()
            lastSyncedAt = now
            settings.lastSyncedAt = now
            if let appHash = manifest.appProfileSHA256 {
                settings.lastSyncedAppProfileHash = appHash
            }
            settings.lastSyncedCoreConfigHash = manifest.coreConfigNormalizedSHA256 ?? normalizedHash
            lastObservedCoreFileStamp = currentStamp
            cloudSyncConflict = nil
            pendingRemoteCoreSync = nil
            dismissedRemoteCoreRevision = nil
            autoCoreSyncFailedRevision = nil
            cloudSyncError = nil
            cloudSyncInspection = CloudSyncInspection(
                backend: syncBackendKind,
                remoteManifest: manifest,
                comparison: .inSync,
                hasRemoteAppProfileUpdate: false,
                hasRemoteCoreConfigUpdate: false,
                checkedAt: now
            )
            cloudSyncFeedback = "已自动同步本机核心配置到 \(syncBackendKind.displayName) · Rev #\(manifest.revision)"
        } catch let syncErr as CloudSyncError {
            if case .conflictDetected(let remoteDevice, let remoteUpdatedAt, let remoteRevision) = syncErr {
                cloudSyncConflict = CloudSyncConflictNotice(
                    remoteDeviceName: remoteDevice,
                    remoteUpdatedAt: remoteUpdatedAt,
                    remoteRevision: remoteRevision
                )
                cloudSyncError = syncErr.localizedDescription
            }
        } catch {
            // Silent background auto-push does not pop alarms on transient errors.
        }
    }

    private func autoCoreApplyContext() -> CloudAutoCoreApplyContext {
        let pending = pendingRemoteCoreSync
        let encryptionReady: Bool = {
            guard let pending else { return true }
            return !pending.encrypted || hasSyncPassphrase
        }()
        return CloudAutoCoreApplyContext(
            syncEnabled: syncBackendKind != .disabled,
            includeCoreConfig: syncIncludeCoreConfig,
            autoApplyEnabled: syncAutoApplyCoreConfig,
            hasRemoteCoreUpdate: pending != nil,
            remoteRevision: pending?.revision,
            isHelperReady: checkHelperReadyForCoreConfigSync() == nil,
            isEncryptionReady: encryptionReady,
            hasExternalConflict: !externalConflictPIDs.isEmpty,
            hasConflict: cloudSyncConflict != nil,
            isBusy: isBusyForAutoUpdate,
            isPanelVisible: isPanelVisible,
            isSettingsVisible: isSettingsWindowVisible,
            failedRevisionInSession: autoCoreSyncFailedRevision
        )
    }

    func evaluateAndScheduleAutoCoreSync() {
        let decision = CloudAutoSyncPolicy.evaluateAutoCoreApply(autoCoreApplyContext())
        guard case .proceed(let targetRevision) = decision else {
            autoApplyCoreConfigTask?.cancel()
            autoApplyCoreConfigTask = nil
            return
        }

        autoApplyCoreConfigTask?.cancel()
        autoApplyCoreConfigTask = Task { [weak self] in
            // 6-second idle debounce before reloading sing-box core silently.
            try? await Task.sleep(for: .seconds(6))
            guard let self, !Task.isCancelled else { return }
            self.autoApplyCoreConfigTask = nil
            guard CloudAutoSyncPolicy.evaluateAutoCoreApply(self.autoCoreApplyContext()) == .proceed(revision: targetRevision) else {
                return
            }

            // Detect unpushed local core config edits before applying remote update (prompt_user).
            if let currentStamp = self.readCoreFileStamp(),
               let observed = self.lastObservedCoreFileStamp,
               currentStamp != observed,
               let localCoreData = try? await self.exportCoreConfigViaHelper() {
                let localNormalized = CloudSyncCoordinator.normalizedCoreConfigHash(from: localCoreData)
                if !self.settings.lastSyncedCoreConfigHash.isEmpty,
                   localNormalized != self.settings.lastSyncedCoreConfigHash,
                   let pending = self.pendingRemoteCoreSync {
                    self.cloudSyncConflict = CloudSyncConflictNotice(
                        remoteDeviceName: pending.deviceName,
                        remoteUpdatedAt: pending.updatedAt,
                        remoteRevision: pending.revision
                    )
                    self.cloudSyncError = "检测到本机与「\(pending.deviceName)」均修改了核心配置，已暂停自动覆盖，请选择以云端或本机为准"
                    return
                }
            }

            await self.applyRemoteCoreConfig(isAutomatic: true)
        }
    }

    private func applySyncedAppProfileSnapshot(_ snapshot: SyncAppProfileSnapshot) {
        isApplyingRemoteProfile = true
        autoPushProfileTask?.cancel()
        autoPushProfileTask = nil
        defer { isApplyingRemoteProfile = false }

        let previousTheme = panelTheme
        let previousAppearance = appearanceMode
        let previousShowSpeed = showMenuBarSpeed
        let previousSources = subscriptionSources

        settings.applySyncAppProfile(snapshot)

        panelTheme = snapshot.panelTheme
        appearanceMode = snapshot.appearanceMode
        showMenuBarSpeed = snapshot.showMenuBarSpeed
        showUpdateBadge = snapshot.showUpdateBadge
        showQuotaBars = snapshot.showQuotaBars
        showSessionTraffic = snapshot.showSessionTraffic
        groupOrder = snapshot.groupOrder
        hiddenGroupTags = Set(snapshot.hiddenGroupTags)
        expandedGroupTags = Set(snapshot.expandedGroupTags)
        proxyEnvTemplate = snapshot.proxyEnvTemplate
        subscriptionSources = snapshot.subscriptionSources
        subscriptionRefreshFrequency = snapshot.subscriptionRefreshFrequency

        if panelTheme != previousTheme {
            onPanelThemeChanged?(panelTheme)
        }
        if appearanceMode != previousAppearance {
            onAppearanceModeChanged?(appearanceMode)
        }
        if showMenuBarSpeed != previousShowSpeed {
            restartStatusStreamOnly()
        }
        if subscriptionSources != previousSources {
            if hasEnabledSubscriptionSources {
                Task { await refreshSubscriptionQuota(force: true) }
            } else {
                subscriptionQuotaSnapshots = []
                subscriptionQuotaState = .unconfigured
            }
        }
        onStatusBarNeedsUpdate?()
    }

    private func checkHelperReadyForCoreConfigSync() -> String? {
        guard helperInstalled else {
            return "尚未安装本机守护服务，无法安全读写核心配置。请先在「核心与同步」完成一键安装。"
        }
        if HelperConstants.helperNeedsUpgrade(installedVersion: helperStatus?.helperVersion) {
            let currentVer = helperStatus?.helperVersion ?? "旧版"
            return "当前守护服务版本（v\(currentVer)）低于 v\(HelperConstants.helperVersion)，请先一键升级守护服务后再同步核心配置。"
        }
        return nil
    }

    private func ensureLocalSyncStagingDirectory() throws -> URL {
        let dir = HelperConstants.defaultSyncStagingDir()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        _ = Darwin.chmod(dir.path, 0o700)
        return dir
    }

    private func exportCoreConfigViaHelper() async throws -> Data {
        let stagingDir = try ensureLocalSyncStagingDirectory()
        let stagedURL = stagingDir.appendingPathComponent("export-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: stagedURL) }

        _ = try await helperClient.exportConfig(toStagedPath: stagedURL.path)
        return try Data(contentsOf: stagedURL)
    }

    private func applyCoreConfigViaHelper(_ data: Data) async throws {
        let stagingDir = try ensureLocalSyncStagingDirectory()
        let stagedURL = stagingDir.appendingPathComponent("incoming-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: stagedURL) }

        let fd = Darwin.open(stagedURL.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard fd >= 0 else {
            throw NSError(
                domain: "SingBoxMenuBar.CloudSync",
                code: Int(errno),
                userInfo: [NSLocalizedDescriptionKey: "创建同步暂存文件失败：\(String(cString: strerror(errno)))"]
            )
        }
        do {
            try data.withUnsafeBytes { rawBuffer in
                guard let base = rawBuffer.baseAddress else { return }
                var offset = 0
                while offset < rawBuffer.count {
                    let written = Darwin.write(fd, base.advanced(by: offset), rawBuffer.count - offset)
                    if written < 0 {
                        if errno == EINTR { continue }
                        throw NSError(
                            domain: "SingBoxMenuBar.CloudSync",
                            code: Int(errno),
                            userInfo: [NSLocalizedDescriptionKey: "写入同步暂存文件失败：\(String(cString: strerror(errno)))"]
                        )
                    }
                    offset += written
                }
            }
            _ = Darwin.fchmod(fd, 0o600)
            _ = Darwin.close(fd)
        } catch {
            _ = Darwin.close(fd)
            throw error
        }

        isIntentionalDaemonMutation = true
        cancelActiveTasks()
        defer { isIntentionalDaemonMutation = false }

        _ = try await helperClient.applyConfig(fromStagedPath: stagedURL.path, preserveLocalAPI: true)
    }

    private func handleDaemonClientError(_ err: HelperClientError) {
        switch err {
        case .helperNotInstalled:
            helperInstalled = false
            helperStatus = nil
            externalConflictPIDs = []
            daemonErrorMessage = err.localizedDescription
            showToast("尚未安装守护服务，请运行 sudo ./scripts/install-daemon.sh")
        case .externalConflict(let pids, let message):
            externalConflictPIDs = pids
            daemonErrorMessage = message.isEmpty ? err.localizedDescription : message
            showToast(daemonErrorMessage ?? "检测到外部 sing-box 进程冲突")
        default:
            daemonErrorMessage = err.localizedDescription
            showToast(err.localizedDescription)
        }
    }

    // MARK: - User Actions

    func selectOutbound(groupTag: String, outboundTag: String) {
        guard let activeClient = client else { return }
        Task {
            do {
                try await activeClient.selectOutbound(groupTag: groupTag, outboundTag: outboundTag)
                // Optimistically update local selection; SubscribeGroups stream confirms right away.
                if let idx = groups.firstIndex(where: { $0.tag == groupTag }) {
                    let g = groups[idx]
                    groups[idx] = ProxyGroup(
                        tag: g.tag,
                        type: g.type,
                        selectable: g.selectable,
                        selected: outboundTag,
                        isExpand: g.isExpand,
                        items: g.items
                    )
                }
            } catch {
                showToast("切换节点失败：\(error.localizedDescription)")
            }
        }
    }

    func urlTest(groupTag: String) {
        guard let activeClient = client else { return }
        testingGroupTags.insert(groupTag)
        Task {
            do {
                try await activeClient.urlTest(outboundTag: groupTag)
                try? await Task.sleep(for: .milliseconds(900))
                testingGroupTags.remove(groupTag)
            } catch {
                testingGroupTags.remove(groupTag)
                showToast("测速失败：\(error.localizedDescription)")
            }
        }
    }

    /// URL-tests every visible group that supports testing (skipping groups already testing),
    /// so the UI can offer a single “测速全部” action. No-op without a toast when disconnected
    /// or when no visible group is testable.
    func urlTestAllGroups() {
        guard connectionState.isConnected, client != nil else { return }
        let targets = orderedGroups.filter { $0.canURLTest && !testingGroupTags.contains($0.tag) }
        guard !targets.isEmpty else { return }
        showToast("正在对全部节点组测速…")
        for group in targets {
            urlTest(groupTag: group.tag)
        }
    }

    func setClashMode(_ mode: String) {
        guard let activeClient = client else { return }
        let previous = currentClashMode
        currentClashMode = mode
        Task {
            do {
                try await activeClient.setClashMode(mode)
            } catch {
                currentClashMode = previous
                showToast("切换模式失败：\(error.localizedDescription)")
            }
        }
    }

    /// Performs a lightweight one-shot group snapshot read when Settings opens directly from the
    /// right-click menu while `SubscribeGroups` has not yet run for the panel.
    func refreshGroupsSnapshotIfNeeded(force: Bool = false) async {
        guard force || groups.isEmpty else { return }
        guard connectionState.isConnected, let activeClient = client else { return }

        let fetchTask = Task<[ProxyGroup]?, Never> {
            do {
                for try await batch in activeClient.subscribeGroups() {
                    if Task.isCancelled { return nil }
                    return batch
                }
            } catch {
                return nil
            }
            return nil
        }

        let timeoutTask = Task {
            try? await Task.sleep(for: .seconds(4))
            fetchTask.cancel()
        }

        let batch = await fetchTask.value
        timeoutTask.cancel()

        if let batch {
            self.groups = batch
        }
    }

    func toggleGroupExpanded(_ tag: String) {
        if expandedGroupTags.contains(tag) {
            expandedGroupTags.remove(tag)
        } else {
            expandedGroupTags.insert(tag)
        }
        settings.expandedGroupTags = Array(expandedGroupTags).sorted()
        scheduleAutoPushAppProfileIfNeeded()
    }

    func isGroupHidden(_ tag: String) -> Bool {
        hiddenGroupTags.contains(tag)
    }

    func setGroupHidden(_ tag: String, hidden: Bool) {
        if hidden {
            hiddenGroupTags.insert(tag)
            if expandedGroupTags.remove(tag) != nil {
                settings.expandedGroupTags = Array(expandedGroupTags).sorted()
            }
        } else {
            hiddenGroupTags.remove(tag)
        }
        settings.hiddenGroupTags = Array(hiddenGroupTags).sorted()
        scheduleAutoPushAppProfileIfNeeded()
    }

    func moveGroup(at index: Int, direction: Int) {
        var tags = manageableGroups.map(\.tag)
        let targetIndex = index + direction
        guard tags.indices.contains(index), tags.indices.contains(targetIndex) else { return }
        tags.swapAt(index, targetIndex)
        groupOrder = tags
        settings.groupOrder = tags
        scheduleAutoPushAppProfileIfNeeded()
    }

    func moveGroup(tag sourceTag: String, toTag destinationTag: String) {
        guard sourceTag != destinationTag else { return }
        var tags = manageableGroups.map(\.tag)
        guard let fromIdx = tags.firstIndex(of: sourceTag),
              let toIdx = tags.firstIndex(of: destinationTag) else { return }
        let moved = tags.remove(at: fromIdx)
        tags.insert(moved, at: toIdx)
        groupOrder = tags
        settings.groupOrder = tags
        scheduleAutoPushAppProfileIfNeeded()
    }

    func resetGroupOrderToSmartDefault() {
        groupOrder = []
        settings.groupOrder = []
        scheduleAutoPushAppProfileIfNeeded()
    }

    func showAllGroups() {
        hiddenGroupTags.removeAll()
        settings.hiddenGroupTags = []
        scheduleAutoPushAppProfileIfNeeded()
    }

    func handlePowerToggle() {
        guard !isDaemonBusy else { return }
        if helperInstalled {
            if hasUnmanagedExternalConflict {
                let pids = externalConflictPIDs.map(String.init).joined(separator: ", ")
                showToast("检测到外部 sing-box 进程（PID \(pids)），请先退出 GUI.for.SingBox 再由本机守护启动核心")
                return
            }
            if isCoreEffectivelyRunning {
                Task { await stopCoreService() }
            } else {
                Task { await startCoreService() }
            }
        } else if connectionState.isConnected {
            showToast("未安装守护服务：运行 sudo ./scripts/install-daemon.sh 后可一键启停裸核")
        } else {
            reconnect()
        }
    }

    func openOfficialDashboard() {
        guard let url = dashboardURL else {
            showToast("API 地址无效，无法打开 Dashboard")
            return
        }
        NSWorkspace.shared.open(url)
    }

    func copyProxyEnvToPasteboard() {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(proxyEnvTemplate, forType: .string)
        showToast("已复制终端代理环境变量")
    }

    func openLatestReleaseNotes() {
        let url = latestRelease?.htmlURL ?? URL(string: "https://github.com/SagerNet/sing-box/releases")!
        NSWorkspace.shared.open(url)
    }

    func showToast(_ message: String) {
        toastMessage = message
        toastDismissTask?.cancel()
        toastDismissTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3.6))
            if !Task.isCancelled {
                self?.toastMessage = nil
            }
        }
    }

    // MARK: - Settings Persistence

    func updateAPIBaseURL(_ newURL: String) {
        apiBaseURLString = newURL.trimmingCharacters(in: .whitespacesAndNewlines)
        settings.apiBaseURLString = apiBaseURLString
    }

    func updateShowMenuBarSpeed(_ enabled: Bool) {
        showMenuBarSpeed = enabled
        settings.showMenuBarSpeed = enabled
        restartStatusStreamOnly()
        onStatusBarNeedsUpdate?()
        scheduleAutoPushAppProfileIfNeeded()
    }

    func updateAppearanceMode(_ mode: AppearanceMode) {
        guard appearanceMode != mode else { return }
        appearanceMode = mode
        settings.appearanceMode = mode
        onAppearanceModeChanged?(mode)
        scheduleAutoPushAppProfileIfNeeded()
    }

    func updatePanelTheme(_ theme: PanelTheme) {
        guard panelTheme != theme else { return }
        panelTheme = theme
        settings.panelTheme = theme
        onPanelThemeChanged?(theme)
        scheduleAutoPushAppProfileIfNeeded()
    }

    func updateShowUpdateBadge(_ enabled: Bool) {
        showUpdateBadge = enabled
        settings.showUpdateBadge = enabled
        onStatusBarNeedsUpdate?()
        scheduleAutoPushAppProfileIfNeeded()
    }

    func updateShowQuotaBars(_ enabled: Bool) {
        showQuotaBars = enabled
        settings.showQuotaBars = enabled
        scheduleAutoPushAppProfileIfNeeded()
    }

    func updateShowSessionTraffic(_ enabled: Bool) {
        showSessionTraffic = enabled
        settings.showSessionTraffic = enabled
        scheduleAutoPushAppProfileIfNeeded()
    }

    func updateCheckFrequency(_ freq: UpdateCheckFrequency) {
        updateCheckFrequency = freq
        settings.updateCheckFrequency = freq
    }

    func updateConfigPath(_ path: String) {
        configPath = path
        settings.configPath = path
        inspectRuleSets()
    }

    func updateProxyEnvTemplate(_ template: String) {
        proxyEnvTemplate = template
        settings.proxyEnvTemplate = template
        scheduleAutoPushAppProfileIfNeeded()
    }

    func updateSubscriptionURL(_ url: String) {
        let trimmed = url.trimmingCharacters(in: .whitespacesAndNewlines)
        subscriptionURLString = trimmed
        settings.subscriptionURLString = trimmed
        if trimmed.isEmpty {
            subscriptionQuotaState = .unconfigured
        }
    }

    func updatePhase2DaemonAutostart(_ enabled: Bool) {
        phase2DaemonAutostart = enabled
        settings.phase2DaemonAutostart = enabled
    }

    // MARK: - Keychain Operations

    func saveAPISecret(_ secret: String) throws {
        try keychain.save(secret, for: .apiSecret)
        hasStoredAPISecret = !secret.isEmpty
    }

    func clearAPISecret() throws {
        try keychain.delete(for: .apiSecret)
        hasStoredAPISecret = false
    }

    func saveSubscriptionToken(_ token: String) throws {
        try keychain.save(token, for: .subscriptionToken)
        hasStoredSubscriptionToken = !token.isEmpty
    }

    func clearSubscriptionToken() throws {
        try keychain.delete(for: .subscriptionToken)
        hasStoredSubscriptionToken = false
    }

    func testConnection(urlString: String, overrideSecret: String?) async -> (Bool, String) {
        let keychainStore = keychain
        let trimmedSecret = overrideSecret?.trimmingCharacters(in: .whitespacesAndNewlines)
        let secretProvider: @Sendable () -> String? = {
            if let trimmedSecret, !trimmedSecret.isEmpty {
                return trimmedSecret
            }
            return try? keychainStore.read(for: .apiSecret)
        }

        do {
            let probe = try SingBoxGRPCWebClient(baseURLString: urlString, secretProvider: secretProvider)
            defer { probe.invalidate() }
            let start = Date()
            let version = try await probe.getVersion()
            let elapsedMs = Int(Date().timeIntervalSince(start) * 1000)
            return (true, "连接成功 · sing-box v\(version.version)（API v\(version.apiVersion)，\(elapsedMs) ms）")
        } catch {
            return (false, error.localizedDescription)
        }
    }

    // MARK: - Core Update Checker

    func checkCoreUpdate(force: Bool) async {
        if isCheckingUpdates { return }
        if !force && !CoreUpdateChecker.shouldCheck(frequency: updateCheckFrequency, lastChecked: lastUpdateCheckDate) {
            return
        }
        isCheckingUpdates = true
        updateCheckError = nil
        defer { isCheckingUpdates = false }

        do {
            let current = coreVersion == "—" ? "0.0.0" : coreVersion
            let result = try await updateChecker.checkLatestRelease(currentVersion: current)
            latestRelease = result.latestRelease
            hasCoreUpdate = (coreVersion != "—") && result.hasUpdate
            let now = Date()
            lastUpdateCheckDate = now
            settings.lastUpdateCheckDate = now
            onStatusBarNeedsUpdate?()
            evaluateAndScheduleAutoUpdates()
        } catch {
            updateCheckError = error.localizedDescription
        }
    }

    // MARK: - App Self-Update & Idle Auto-Update

    /// Current application marketing version, read from the main bundle (injectable for tests via service).
    var currentAppVersion: String {
        let dict = Bundle.main.infoDictionary
        return (dict?["CFBundleShortVersionString"] as? String)
            ?? (dict?["CFBundleVersion"] as? String)
            ?? "0.0.0"
    }

    private func scheduleInitialAppUpdateCheck() {
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            guard let self, !Task.isCancelled else { return }
            guard self.appAutoCheckEnabled else { return }
            if self.appUpdateCheckState == .checking { return }
            await self.performAppUpdateCheck()
        }
    }

    private func startPeriodicUpdateCheckLoop() {
        guard periodicUpdateCheckTask == nil else { return }
        periodicUpdateCheckTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(3600))
                guard let self, !Task.isCancelled else { return }
                guard !self.isSystemSleeping else { continue }
                if self.appAutoCheckEnabled {
                    await self.checkAppUpdate(force: false)
                }
                if self.connectionState.isConnected || self.helperInstalled {
                    await self.checkCoreUpdate(force: false)
                }
            }
        }
    }

    func checkAppUpdate(force: Bool) async {
        guard appAutoCheckEnabled || force else { return }
        if appUpdateCheckState == .checking { return }
        if !force {
            // Manual frequency means only explicit user-triggered checks; otherwise throttle by cadence.
            guard updateCheckFrequency != .manual else { return }
            guard CoreUpdateChecker.shouldCheck(
                frequency: updateCheckFrequency,
                lastChecked: lastAppUpdateCheckDate
            ) else { return }
        }
        await performAppUpdateCheck()
    }

    private func performAppUpdateCheck() async {
        appUpdateCheckState = .checking
        appUpdateError = nil
        defer {
            if appUpdateCheckState == .checking {
                appUpdateCheckState = .idle
            }
        }

        do {
            let result = try await appUpdateService.checkLatestRelease(currentVersion: currentAppVersion)
            latestAppUpdate = result.latest
            hasAppUpdate = result.hasUpdate
            let now = Date()
            lastAppUpdateCheckDate = now
            settings.lastAppUpdateCheckDate = now
            onStatusBarNeedsUpdate?()
            evaluateAndScheduleAutoUpdates()
        } catch {
            appUpdateCheckState = .failed
            appUpdateError = error.localizedDescription
        }
    }

    func updateAppAutoCheckEnabled(_ enabled: Bool) {
        appAutoCheckEnabled = enabled
        settings.appAutoCheckEnabled = enabled
        if enabled {
            startPeriodicUpdateCheckLoop()
            Task { await checkAppUpdate(force: false) }
        }
    }

    func updateAppAutoInstallEnabled(_ enabled: Bool) {
        appAutoInstallEnabled = enabled
        settings.appAutoInstallEnabled = enabled
        if enabled {
            if !appAutoCheckEnabled {
                appAutoCheckEnabled = true
                settings.appAutoCheckEnabled = true
            }
            if updateCheckFrequency == .manual {
                updateCheckFrequency = .daily
                settings.updateCheckFrequency = .daily
            }
            startPeriodicUpdateCheckLoop()
            evaluateAndScheduleAutoUpdates()
            if !hasAppUpdate {
                Task { await checkAppUpdate(force: false) }
            }
        } else {
            pendingAutoAppInstallVersion = nil
            evaluateAndScheduleAutoUpdates()
        }
    }

    func updateCoreAutoUpdateEnabled(_ enabled: Bool) {
        coreAutoUpdateEnabled = enabled
        settings.coreAutoUpdateEnabled = enabled
        if enabled {
            if updateCheckFrequency == .manual {
                updateCheckFrequency = .daily
                settings.updateCheckFrequency = .daily
            }
            startPeriodicUpdateCheckLoop()
            evaluateAndScheduleAutoUpdates()
            if !hasCoreUpdate {
                Task { await checkCoreUpdate(force: false) }
            }
        } else {
            pendingAutoCoreUpdateVersion = nil
            evaluateAndScheduleAutoUpdates()
        }
    }

    private var isBusyForAutoUpdate: Bool {
        isDaemonBusy
            || isAppUpdating
            || isCloudSyncBusy
            || isUpgradingHelper
            || isRunningSetupWizard
            || isSystemSleeping
    }

    private func appAutoInstallContext() -> AutoUpdateEligibilityContext {
        AutoUpdateEligibilityContext(
            autoInstallEnabled: appAutoInstallEnabled,
            hasUpdate: hasAppUpdate,
            targetVersion: latestAppUpdate?.version,
            isBusy: isBusyForAutoUpdate,
            isPanelVisible: isPanelVisible,
            isSettingsVisible: isSettingsWindowVisible,
            isHelperReady: helperInstalled
                && AutoUpdatePolicy.helperSupportsSelfInstall(installedVersion: helperStatus?.helperVersion),
            hasExternalConflict: !externalConflictPIDs.isEmpty,
            failedVersionInSession: appAutoInstallFailedVersion
        )
    }

    private func coreAutoUpdateContext() -> AutoUpdateEligibilityContext {
        AutoUpdateEligibilityContext(
            autoInstallEnabled: coreAutoUpdateEnabled,
            hasUpdate: hasCoreUpdate,
            targetVersion: latestRelease?.tagName,
            isBusy: isBusyForAutoUpdate,
            isPanelVisible: isPanelVisible,
            isSettingsVisible: isSettingsWindowVisible,
            isHelperReady: helperInstalled && helperStatus != nil,
            hasExternalConflict: !externalConflictPIDs.isEmpty,
            failedVersionInSession: coreAutoUpdateFailedVersion
        )
    }

    private func cancelAutoUpdateIdleTask() {
        autoUpdateIdleTask?.cancel()
        autoUpdateIdleTask = nil
    }

    func evaluateAndScheduleAutoUpdates() {
        let appDecision = AutoUpdatePolicy.evaluateAppAutoInstall(appAutoInstallContext())
        let coreDecision = AutoUpdatePolicy.evaluateCoreAutoUpdate(coreAutoUpdateContext())

        switch appDecision {
        case .deferredUntilIdle(let version), .proceed(let version):
            pendingAutoAppInstallVersion = version
        case .disabled, .noUpdate, .blockedHelperUnavailable, .blockedExternalConflict, .circuitBroken:
            pendingAutoAppInstallVersion = nil
        }

        switch coreDecision {
        case .deferredUntilIdle(let version), .proceed(let version):
            pendingAutoCoreUpdateVersion = version
        case .disabled, .noUpdate, .blockedHelperUnavailable, .blockedExternalConflict, .circuitBroken:
            pendingAutoCoreUpdateVersion = nil
        }

        // Priority 1: App self-update (a newer App may bundle a newer helper or core expectations).
        if case .proceed(let appVersion) = appDecision {
            scheduleIdleAutoUpdateApp(targetVersion: appVersion)
            return
        }

        // Priority 2: Core auto-update when no App auto-install is pending.
        if case .proceed(let coreVersion) = coreDecision, pendingAutoAppInstallVersion == nil {
            scheduleIdleAutoUpdateCore(targetVersion: coreVersion)
            return
        }

        cancelAutoUpdateIdleTask()
    }

    private func scheduleIdleAutoUpdateApp(targetVersion: String) {
        cancelAutoUpdateIdleTask()
        autoUpdateIdleTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(8))
            guard let self, !Task.isCancelled else { return }
            self.autoUpdateIdleTask = nil
            guard AutoUpdatePolicy.evaluateAppAutoInstall(self.appAutoInstallContext()) == .proceed(version: targetVersion) else {
                self.evaluateAndScheduleAutoUpdates()
                return
            }
            await self.performAppUpdate(isAutomatic: true)
        }
    }

    private func scheduleIdleAutoUpdateCore(targetVersion: String) {
        cancelAutoUpdateIdleTask()
        autoUpdateIdleTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(8))
            guard let self, !Task.isCancelled else { return }
            self.autoUpdateIdleTask = nil
            guard AutoUpdatePolicy.evaluateCoreAutoUpdate(self.coreAutoUpdateContext()) == .proceed(version: targetVersion) else {
                self.evaluateAndScheduleAutoUpdates()
                return
            }
            await self.performCoreUpdateAutomatic(targetVersion: targetVersion)
        }
    }

    func performAppUpdate(isAutomatic: Bool = false) async {
        if !isAutomatic {
            appAutoInstallFailedVersion = nil
        }
        guard let info = latestAppUpdate else {
            if !isAutomatic {
                appUpdateError = "尚无可用更新信息，请先「检查更新」"
            }
            return
        }
        guard !isAppUpdating else { return }

        if isAutomatic {
            let helperReady = helperInstalled
                && AutoUpdatePolicy.helperSupportsSelfInstall(installedVersion: helperStatus?.helperVersion)
            guard helperReady else {
                pendingAutoAppInstallVersion = nil
                appUpdateError = nil
                appUpdateFeedback = "自动升级 v\(info.version) 需要先安装或升级守护服务，已静默保留更新提示"
                return
            }
        }

        isAppUpdating = true
        appUpdateError = nil
        appUpdateFeedback = nil
        appUpdateProgressText = "正在下载…"
        var didTriggerCircuitBreaker = false
        defer {
            isAppUpdating = false
            if didTriggerCircuitBreaker {
                evaluateAndScheduleAutoUpdates()
            }
        }

        do {
            let stagedAppURL = try await appUpdateService.downloadAndStage(info: info) { [weak self] phase in
                Task { @MainActor [weak self] in
                    self?.appUpdateProgressText = phase.displayText
                }
            }

            // Install via the LaunchDaemon helper. Fall back to manual drag-install only in manual mode;
            // automatic idle mode MUST NEVER pop Finder and instead degrades silently with a circuit breaker.
            do {
                let response = try await helperClient.installAppUpdate(
                    stagedAppPath: stagedAppURL.path,
                    expectedVersion: info.version
                )
                let wasCoreRunning = response.wasCoreRunning ?? false
                if wasCoreRunning {
                    settings.pendingResumeCoreAfterUpdate = true
                }
                pendingAutoAppInstallVersion = nil
                appAutoInstallFailedVersion = nil
                appUpdateFeedback = "应用已更新，正在重启…"
                appUpdateProgressText = "正在重启…"
                relaunchApp()
            } catch let err as HelperClientError {
                let isUnsupportedHelper: Bool = {
                    if case .daemonError(let code, _) = err, code == HelperErrorCode.unknownCommand.rawValue {
                        return true
                    }
                    return err.isNotInstalled
                }()
                if isUnsupportedHelper {
                    if isAutomatic {
                        appAutoInstallFailedVersion = info.version
                        pendingAutoAppInstallVersion = nil
                        appUpdateProgressText = nil
                        appUpdateError = nil
                        appUpdateFeedback = "自动升级 v\(info.version) 需要较新版本的守护服务，已静默降级为手动更新提示"
                        didTriggerCircuitBreaker = true
                    } else {
                        fallbackToManualAppInstall(stagedAppURL: stagedAppURL)
                    }
                } else {
                    throw err
                }
            }
        } catch {
            appUpdateError = error.localizedDescription
            appUpdateProgressText = nil
            if isAutomatic {
                appAutoInstallFailedVersion = info.version
                pendingAutoAppInstallVersion = nil
                didTriggerCircuitBreaker = true
            }
        }
    }

    private func fallbackToManualAppInstall(stagedAppURL: URL? = nil) {
        appUpdateError = nil
        if helperNeedsUpgrade, let outdated = outdatedHelperVersionLabel {
            // Prefer the one-click daemon upgrade so future app updates are self-installed;
            // keep the staged app in Finder as the manual fallback.
            appUpdateFeedback = "当前守护服务 v\(outdated) 过旧，无法自动安装应用更新。请先在「核心与更新」点击「升级守护服务（需一次管理员授权）」，升级完成后再点「立即更新」即可全自动完成；安装镜像目录已打开，也可手动拖入「应用程序」替换。"
        } else {
            appUpdateFeedback = "当前守护服务未安装或不支持自动安装应用更新，已打开安装镜像目录，请手动将 SingBoxMenuBar.app 拖入「应用程序」替换；如需启用自动更新，请先在「核心与更新」完成一键安装守护服务。"
        }
        appUpdateProgressText = nil
        let stagedDir = AppUpdateService.stagingDirectory()
        // downloadAndStage returns a per-attempt session path
        // (Staged/<version>-<uuid>/SingBoxMenuBar.app); fall back to the newest
        // staged app under Staged/, then the legacy flat path.
        let stagedApp = stagedAppURL
            ?? Self.latestStagedAppURL(in: stagedDir)
            ?? stagedDir.appendingPathComponent("SingBoxMenuBar.app", isDirectory: true)
        if FileManager.default.fileExists(atPath: stagedApp.path) {
            NSWorkspace.shared.activateFileViewerSelecting([stagedApp])
        } else {
            NSWorkspace.shared.open(stagedDir)
        }
    }

    /// Newest `.app` directly under `Staged/` or one level below it (session dirs), by mtime.
    static func latestStagedAppURL(in stagedDir: URL, fileManager: FileManager = .default) -> URL? {
        guard let entries = try? fileManager.contentsOfDirectory(
            at: stagedDir,
            includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return nil }
        var candidates: [URL] = []
        for entry in entries {
            if entry.pathExtension.lowercased() == "app" {
                candidates.append(entry)
            } else {
                let nested = entry.appendingPathComponent("SingBoxMenuBar.app", isDirectory: true)
                if fileManager.fileExists(atPath: nested.path) {
                    candidates.append(nested)
                }
            }
        }
        return candidates.max { lhs, rhs in
            let l = (try? lhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? nil
            let r = (try? rhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? nil
            return (l ?? .distantPast) < (r ?? .distantPast)
        }
    }

    private func relaunchApp() {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        process.arguments = ["-n", "/Applications/SingBoxMenuBar.app"]
        try? process.run()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            NSApp.terminate(nil)
        }
    }

    private func resumeCoreAfterAppUpdateIfNeeded() {
        guard settings.pendingResumeCoreAfterUpdate == true else { return }
        settings.pendingResumeCoreAfterUpdate = nil
        Task { [weak self] in
            await self?.resumeCoreAfterAppUpdate()
        }
    }

    func resumeCoreAfterAppUpdate() async {
        let deadline = Date().addingTimeInterval(10)
        while Date() < deadline {
            if helperClient.isHelperInstalled() {
                do {
                    _ = try await helperClient.getStatus()
                    await refreshHelperStatus()
                    if helperInstalled && helperStatus?.running == false && externalConflictPIDs.isEmpty {
                        await startCoreService()
                    } else if helperStatus?.running == true {
                        reconnect(force: false)
                    }
                    return
                } catch {
                    try? await Task.sleep(for: .milliseconds(500))
                    continue
                }
            }
            try? await Task.sleep(for: .milliseconds(500))
        }
        showToast("应用更新完成，但未能自动恢复核心服务，请点击电源开关手动启动")
    }

    // MARK: - Rule-Set Read-Only Inspector

    /// Shows the live LaunchDaemon-managed `config.json` path when helper is installed and the user
    /// has not overridden `configPath` with a custom path, avoiding the stale GUI.for.SingBox default.
    var effectiveDisplayConfigPath: String {
        if helperInstalled,
           let helperConfig = helperStatus?.configPath,
           !helperConfig.isEmpty,
           configPath == AppSettings.defaultConfigPath {
            return helperConfig
        }
        return configPath
    }

    private func shouldUseHelperRuleSetSummary() -> Bool {
        guard helperInstalled else { return false }
        if configPath == AppSettings.defaultConfigPath {
            return true
        }
        if let helperConfig = helperStatus?.configPath,
           !helperConfig.isEmpty,
           (configPath as NSString).expandingTildeInPath == helperConfig {
            return true
        }
        return false
    }

    func inspectRuleSets() {
        if let summary = helperStatus?.ruleSetSummary, shouldUseHelperRuleSetSummary() {
            ruleSetReport = summary
            ruleSetError = nil
            return
        }

        do {
            ruleSetReport = try RuleSetInspector.inspect(path: configPath)
            ruleSetError = nil
        } catch {
            // Fall back to helper-computed read-only summary when direct read hits root:wheel 0600 EACCES.
            if let summary = helperStatus?.ruleSetSummary {
                ruleSetReport = summary
                ruleSetError = nil
            } else {
                ruleSetReport = nil
                ruleSetError = error.localizedDescription
            }
        }
    }

    func refreshRuleSetInspection() async {
        if helperInstalled, shouldUseHelperRuleSetSummary() {
            if let summary = try? await helperClient.inspectRuleSets() {
                ruleSetReport = summary
                ruleSetError = nil
                return
            }
        }
        inspectRuleSets()
    }

    // MARK: - Login Item (SMAppService.mainApp)

    func refreshLoginItemStatus() {
        let status = SMAppService.mainApp.status
        switch status {
        case .enabled:
            loginItemEnabled = true
            loginItemStatusMessage = "已在 macOS 登录项中启用"
        case .requiresApproval:
            loginItemEnabled = false
            loginItemStatusMessage = "需要在「系统设置 → 通用 → 登录项」中批准"
        case .notRegistered:
            loginItemEnabled = false
            loginItemStatusMessage = nil
        case .notFound:
            loginItemEnabled = false
            loginItemStatusMessage = "需从打包后的 .app 运行以注册登录项"
        @unknown default:
            loginItemEnabled = false
            loginItemStatusMessage = nil
        }
    }

    func setLoginItemEnabled(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            refreshLoginItemStatus()
        } catch {
            refreshLoginItemStatus()
            loginItemStatusMessage = "登录项设置失败（未打包 .app 环境下属正常）：\(error.localizedDescription)"
        }
    }
}

/// Per-connection Keychain reader that loads `api-bearer-secret` once off the MainActor
/// and reuses it across all RPCs/streams of that client to avoid repeated Keychain ACL prompts.
private final class CachedAPISecretProvider: @unchecked Sendable {
    private let lock = NSLock()
    private let keychain: KeychainStore
    private var hasLoaded = false
    private var cachedSecret: String?

    init(keychain: KeychainStore) {
        self.keychain = keychain
    }

    func readSecret() -> String? {
        lock.lock()
        if hasLoaded {
            let value = cachedSecret
            lock.unlock()
            return value
        }
        lock.unlock()

        let loaded = try? keychain.read(for: .apiSecret)
        lock.lock()
        if !hasLoaded {
            cachedSecret = loaded
            hasLoaded = true
        }
        let result = cachedSecret
        lock.unlock()
        return result
    }
}

import AppKit
import Foundation
import Observation
import ServiceManagement
import SingBoxCore
import SwiftUI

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
    let configSyncService: ConfigSyncService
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
    var configSyncRepoPath: String
    var phase2DaemonAutostart: Bool
    var appAutoCheckEnabled: Bool

    // Keychain status flags (never store secret values in observable UI properties)
    var hasStoredAPISecret: Bool
    var hasStoredSubscriptionToken: Bool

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

    // App Self-Update
    var latestAppUpdate: AppUpdateInfo?
    var hasAppUpdate: Bool = false
    var appUpdateCheckState: AppUpdateCheckState = .idle
    var lastAppUpdateCheckDate: Date?
    var isAppUpdating: Bool = false
    var appUpdateProgressText: String?
    var appUpdateFeedback: String?
    var appUpdateError: String?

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

    // Phase 3: Dual-Mac Private Git Config Sync
    var configSyncStatus: ConfigSyncStatus?
    var isConfigSyncBusy: Bool = false
    var configSyncFeedback: String?
    var configSyncError: String?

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
        configSyncService: ConfigSyncService = ConfigSyncService(),
        setupWizard: SetupWizardCoordinator = SetupWizardCoordinator(),
        appUpdateService: AppUpdateService = AppUpdateService()
    ) {
        self.settings = settings
        self.keychain = keychain
        self.updateChecker = updateChecker
        self.helperClient = helperClient
        self.subscriptionQuotaService = subscriptionQuotaService
        self.configSyncService = configSyncService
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
        self.configSyncRepoPath = settings.configSyncRepoPath
        self.phase2DaemonAutostart = settings.phase2DaemonAutostart
        self.appAutoCheckEnabled = settings.appAutoCheckEnabled

        self.hasStoredAPISecret = keychain.hasValue(for: .apiSecret)
        self.hasStoredSubscriptionToken = keychain.hasValue(for: .subscriptionToken)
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
        Task { [weak self] in
            guard let self else { return }
            await self.refreshHelperStatus()
            self.inspectRuleSets()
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
        }
    }

    func setPanelVisible(_ visible: Bool) {
        guard isPanelVisible != visible else { return }
        isPanelVisible = visible
        if visible {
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
        }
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
        guard !isDaemonBusy else { return }
        if !helperInstalled {
            await refreshHelperStatus()
            if !helperInstalled {
                openLatestReleaseNotes()
                showToast("未安装本机守护服务，已打开 GitHub Release Notes（安装 scripts/install-daemon.sh 后可一键更新）")
                return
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
            let msg = response.message ?? "sing-box 核心已安全更新"
            daemonFeedbackMessage = msg
            showToast(msg)
            onStatusBarNeedsUpdate?()
            try? await Task.sleep(for: .milliseconds(650))
            reconnect()
        } catch let err as HelperClientError {
            handleDaemonClientError(err)
            await refreshHelperStatus()
            if helperStatus?.running == true { reconnect() }
        } catch {
            daemonErrorMessage = error.localizedDescription
            showToast("核心更新失败：\(error.localizedDescription)")
            await refreshHelperStatus()
            if helperStatus?.running == true { reconnect() }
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
    }

    func removeSubscriptionSource(id: String) {
        subscriptionSources.removeAll { $0.id == id }
        subscriptionQuotaSnapshots.removeAll { $0.sourceID == id }
        settings.subscriptionSources = subscriptionSources
        if !hasEnabledSubscriptionSources {
            subscriptionQuotaState = .unconfigured
        }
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

    // MARK: - Phase 3 Private Git Config Sync

    func updateConfigSyncRepoPath(_ path: String) {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        configSyncRepoPath = trimmed
        settings.configSyncRepoPath = trimmed
        configSyncError = nil
        configSyncFeedback = nil
        if trimmed.isEmpty {
            configSyncStatus = nil
        } else {
            Task { await refreshConfigSyncStatus(fetchRemote: false) }
        }
    }

    func refreshConfigSyncStatus(fetchRemote: Bool = true) async {
        let trimmed = configSyncRepoPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            configSyncStatus = nil
            configSyncError = nil
            return
        }
        guard !isConfigSyncBusy else { return }
        isConfigSyncBusy = true
        configSyncError = nil
        defer { isConfigSyncBusy = false }

        do {
            configSyncStatus = try await configSyncService.inspectStatus(
                repoPath: trimmed,
                fetchRemote: fetchRemote
            )
        } catch {
            configSyncStatus = nil
            configSyncError = error.localizedDescription
        }
    }

    func pullConfigSyncRepo() async {
        let trimmed = configSyncRepoPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isConfigSyncBusy else { return }
        isConfigSyncBusy = true
        configSyncError = nil
        configSyncFeedback = nil
        defer { isConfigSyncBusy = false }

        do {
            let output = try await configSyncService.safePull(repoPath: trimmed)
            configSyncFeedback = "安全拉取完成：\(output)"
            configSyncStatus = try? await configSyncService.inspectStatus(repoPath: trimmed, fetchRemote: false)
        } catch {
            configSyncError = error.localizedDescription
        }
    }

    func validateAndPushConfigSyncRepo() async {
        let trimmed = configSyncRepoPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isConfigSyncBusy else { return }
        isConfigSyncBusy = true
        configSyncError = nil
        configSyncFeedback = nil
        defer { isConfigSyncBusy = false }

        let bundledCore = Bundle.main.resourceURL?.appendingPathComponent("bundled-sing-box").path
        let preferredBin = FileManager.default.isExecutableFile(atPath: "\(HelperConstants.defaultCoreDir)/bin/sing-box")
            ? "\(HelperConstants.defaultCoreDir)/bin/sing-box"
            : bundledCore

        do {
            let output = try await configSyncService.validateAndPush(
                repoPath: trimmed,
                singBoxBinaryPath: preferredBin
            )
            configSyncFeedback = "校验并推送完成：\(output)"
            configSyncStatus = try? await configSyncService.inspectStatus(repoPath: trimmed, fetchRemote: false)
        } catch {
            configSyncError = error.localizedDescription
        }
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
    }

    func moveGroup(at index: Int, direction: Int) {
        var tags = manageableGroups.map(\.tag)
        let targetIndex = index + direction
        guard tags.indices.contains(index), tags.indices.contains(targetIndex) else { return }
        tags.swapAt(index, targetIndex)
        groupOrder = tags
        settings.groupOrder = tags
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
    }

    func resetGroupOrderToSmartDefault() {
        groupOrder = []
        settings.groupOrder = []
    }

    func showAllGroups() {
        hiddenGroupTags.removeAll()
        settings.hiddenGroupTags = []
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
    }

    func updateAppearanceMode(_ mode: AppearanceMode) {
        guard appearanceMode != mode else { return }
        appearanceMode = mode
        settings.appearanceMode = mode
        onAppearanceModeChanged?(mode)
    }

    func updatePanelTheme(_ theme: PanelTheme) {
        guard panelTheme != theme else { return }
        panelTheme = theme
        settings.panelTheme = theme
        onPanelThemeChanged?(theme)
    }

    func updateShowUpdateBadge(_ enabled: Bool) {
        showUpdateBadge = enabled
        settings.showUpdateBadge = enabled
        onStatusBarNeedsUpdate?()
    }

    func updateShowQuotaBars(_ enabled: Bool) {
        showQuotaBars = enabled
        settings.showQuotaBars = enabled
    }

    func updateShowSessionTraffic(_ enabled: Bool) {
        showSessionTraffic = enabled
        settings.showSessionTraffic = enabled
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
        } catch {
            updateCheckError = error.localizedDescription
        }
    }

    // MARK: - App Self-Update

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
        } catch {
            appUpdateCheckState = .failed
            appUpdateError = error.localizedDescription
        }
    }

    func updateAppAutoCheckEnabled(_ enabled: Bool) {
        appAutoCheckEnabled = enabled
        settings.appAutoCheckEnabled = enabled
        if enabled {
            Task { await checkAppUpdate(force: false) }
        }
    }

    func performAppUpdate() async {
        guard let info = latestAppUpdate else {
            appUpdateError = "尚无可用更新信息，请先「检查更新」"
            return
        }
        guard !isAppUpdating else { return }

        isAppUpdating = true
        appUpdateError = nil
        appUpdateFeedback = nil
        appUpdateProgressText = "正在下载…"
        defer { isAppUpdating = false }

        do {
            let stagedAppURL = try await appUpdateService.downloadAndStage(info: info) { [weak self] phase in
                Task { @MainActor [weak self] in
                    self?.appUpdateProgressText = phase.displayText
                }
            }

            // Install via the LaunchDaemon helper. Fall back to manual drag-install when the
            // installed helper is missing or too old to understand `install-app-update`.
            do {
                let response = try await helperClient.installAppUpdate(
                    stagedAppPath: stagedAppURL.path,
                    expectedVersion: info.version
                )
                let wasCoreRunning = response.wasCoreRunning ?? false
                if wasCoreRunning {
                    settings.pendingResumeCoreAfterUpdate = true
                }
                appUpdateFeedback = "应用已更新，正在重启…"
                appUpdateProgressText = "正在重启…"
                relaunchApp()
            } catch let err as HelperClientError {
                if case .daemonError(let code, _) = err, code == HelperErrorCode.unknownCommand.rawValue {
                    fallbackToManualAppInstall(stagedAppURL: stagedAppURL)
                } else if err.isNotInstalled {
                    fallbackToManualAppInstall(stagedAppURL: stagedAppURL)
                } else {
                    throw err
                }
            }
        } catch {
            appUpdateError = error.localizedDescription
            appUpdateProgressText = nil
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

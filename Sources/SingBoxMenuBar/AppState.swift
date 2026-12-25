import AppKit
import Foundation
import Observation
import ServiceManagement
import SingBoxCore

@MainActor
@Observable
final class AppState {
    // Dependencies
    let settings: AppSettings
    let keychain: KeychainStore
    let updateChecker: CoreUpdateChecker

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
    var hideIdleSpeed: Bool
    var showUpdateBadge: Bool
    var pinnedGroupTags: [String]
    var updateCheckFrequency: UpdateCheckFrequency
    var configPath: String
    var proxyEnvTemplate: String
    var subscriptionURLString: String
    var phase2DaemonAutostart: Bool

    // Keychain status flags (never store secret values in observable UI properties)
    var hasStoredAPISecret: Bool
    var hasStoredSubscriptionToken: Bool

    // Login Item (SMAppService.mainApp)
    var loginItemEnabled: Bool = false
    var loginItemStatusMessage: String?

    // Core Updates
    var latestRelease: CoreReleaseInfo?
    var hasCoreUpdate: Bool = false
    var isCheckingUpdates: Bool = false
    var updateCheckError: String?
    var lastUpdateCheckDate: Date?

    // Rule-Set Inspection (Read-Only)
    var ruleSetReport: RuleSetInspectionReport?
    var ruleSetError: String?

    // Transient UI feedback
    var toastMessage: String?
    private var toastDismissTask: Task<Void, Never>?

    // Panel visibility & streaming tasks
    private(set) var isPanelVisible: Bool = false
    private var client: SingBoxGRPCWebClient?
    private var statusStreamTask: Task<Void, Never>?
    private var groupsStreamTask: Task<Void, Never>?
    private var modeStreamTask: Task<Void, Never>?
    private var reconnectTask: Task<Void, Never>?

    // Callback for AppKit status bar refresh
    var onStatusBarNeedsUpdate: (() -> Void)?

    init(
        settings: AppSettings = AppSettings(),
        keychain: KeychainStore = KeychainStore(),
        updateChecker: CoreUpdateChecker = CoreUpdateChecker()
    ) {
        self.settings = settings
        self.keychain = keychain
        self.updateChecker = updateChecker

        self.apiBaseURLString = settings.apiBaseURLString
        self.showMenuBarSpeed = settings.showMenuBarSpeed
        self.hideIdleSpeed = settings.hideIdleSpeed
        self.showUpdateBadge = settings.showUpdateBadge
        self.pinnedGroupTags = settings.pinnedGroupTags
        self.updateCheckFrequency = settings.updateCheckFrequency
        self.lastUpdateCheckDate = settings.lastUpdateCheckDate
        self.configPath = settings.configPath
        self.proxyEnvTemplate = settings.proxyEnvTemplate
        self.subscriptionURLString = settings.subscriptionURLString
        self.phase2DaemonAutostart = settings.phase2DaemonAutostart

        self.hasStoredAPISecret = keychain.hasValue(for: .apiSecret)
        self.hasStoredSubscriptionToken = keychain.hasValue(for: .subscriptionToken)

        refreshLoginItemStatus()
    }

    // MARK: - Derived Properties

    var orderedGroups: [ProxyGroup] {
        let pinnedSet = Set(pinnedGroupTags)
        let pinned = pinnedGroupTags.compactMap { tag in
            groups.first(where: { $0.tag == tag })
        }
        let others = groups.filter { !pinnedSet.contains($0.tag) }
        return pinned + others
    }

    var shouldShowUpdateDot: Bool {
        showUpdateBadge && hasCoreUpdate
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

    // MARK: - Lifecycle & Panel Visibility

    func start() {
        inspectRuleSets()
        reconnect()
    }

    func setPanelVisible(_ visible: Bool) {
        guard isPanelVisible != visible else { return }
        isPanelVisible = visible
        if visible {
            if !connectionState.isConnected {
                reconnect()
            } else {
                restartStreamsForCurrentVisibility()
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

    func reconnect() {
        cancelAllStreams()
        reconnectTask?.cancel()
        reconnectTask = nil

        let urlString = apiBaseURLString
        let keychainStore = keychain
        do {
            client = try SingBoxGRPCWebClient(
                baseURLString: urlString,
                secretProvider: { try? keychainStore.read(for: .apiSecret) }
            )
        } catch {
            connectionState = .disconnected(error.localizedDescription)
            onStatusBarNeedsUpdate?()
            return
        }

        connectionState = .connecting
        onStatusBarNeedsUpdate?()

        guard let activeClient = client else { return }
        reconnectTask = Task { [weak self] in
            guard let self else { return }
            do {
                let version = try await activeClient.getVersion()
                if Task.isCancelled { return }
                self.coreVersion = version.version.isEmpty ? "1.14" : version.version
                self.apiVersion = version.apiVersion

                if let modeStatus = try? await activeClient.getClashModeStatus() {
                    if !modeStatus.modeList.isEmpty {
                        self.clashModes = modeStatus.modeList
                    }
                    if !modeStatus.currentMode.isEmpty {
                        self.currentClashMode = modeStatus.currentMode
                    }
                }

                self.connectionState = .connected
                self.onStatusBarNeedsUpdate?()
                self.restartStreamsForCurrentVisibility()

                if CoreUpdateChecker.shouldCheck(
                    frequency: self.updateCheckFrequency,
                    lastChecked: self.lastUpdateCheckDate
                ) {
                    Task { await self.checkCoreUpdate(force: false) }
                }
            } catch is CancellationError {
                return
            } catch {
                self.connectionState = .disconnected(error.localizedDescription)
                self.smoothedSpeed = .zero
                self.onStatusBarNeedsUpdate?()
            }
        }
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
            do {
                for try await groupList in activeClient.subscribeGroups() {
                    if Task.isCancelled { break }
                    self.groups = groupList
                    if self.expandedGroupTags.isEmpty, let first = self.orderedGroups.first {
                        self.expandedGroupTags.insert(first.tag)
                    }
                }
            } catch is CancellationError {
                return
            } catch {
                self.handleStreamError(error)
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

        guard connectionState.isConnected, let activeClient = client else { return }
        guard isPanelVisible || showMenuBarSpeed else { return }

        // 1s cadence when panel is open; throttled 2s cadence when panel is closed for lightweight menubar speed.
        let interval: Duration = isPanelVisible ? .seconds(1) : .seconds(2)

        statusStreamTask = Task { [weak self] in
            guard let self else { return }
            do {
                for try await status in activeClient.subscribeStatus(interval: interval) {
                    if Task.isCancelled { break }
                    self.memoryBytes = status.memory
                    self.goroutines = status.goroutines
                    self.connectionsIn = status.connectionsIn
                    self.connectionsOut = status.connectionsOut
                    self.uplinkTotalBytes = status.uplinkTotal
                    self.downlinkTotalBytes = status.downlinkTotal

                    let smoothed = self.speedSmoother.addSample(
                        uplinkBytesPerSecond: status.uplinkBytesPerSecond,
                        downlinkBytesPerSecond: status.downlinkBytesPerSecond
                    )
                    self.smoothedSpeed = smoothed
                    self.speedHistory = self.speedSmoother.history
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
        cancelAllStreams()
        connectionState = .disconnected(error.localizedDescription)
        smoothedSpeed = .zero
        speedSmoother.reset()
        onStatusBarNeedsUpdate?()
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

    func toggleGroupExpanded(_ tag: String) {
        if expandedGroupTags.contains(tag) {
            expandedGroupTags.remove(tag)
        } else {
            expandedGroupTags.insert(tag)
        }
    }

    func togglePinnedGroup(_ tag: String) {
        if let idx = pinnedGroupTags.firstIndex(of: tag) {
            pinnedGroupTags.remove(at: idx)
        } else {
            pinnedGroupTags.append(tag)
        }
        settings.pinnedGroupTags = pinnedGroupTags
    }

    func handlePowerToggle() {
        if connectionState.isConnected {
            showToast("Phase 1 只读模式：启停系统核心将在 Phase 2 接入 LaunchDaemon 后启用")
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
            try? await Task.sleep(for: .seconds(3.2))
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

    func updateHideIdleSpeed(_ enabled: Bool) {
        hideIdleSpeed = enabled
        settings.hideIdleSpeed = enabled
        onStatusBarNeedsUpdate?()
    }

    func updateShowUpdateBadge(_ enabled: Bool) {
        showUpdateBadge = enabled
        settings.showUpdateBadge = enabled
        onStatusBarNeedsUpdate?()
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
        subscriptionURLString = url
        settings.subscriptionURLString = url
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

    // MARK: - Rule-Set Read-Only Inspector

    func inspectRuleSets() {
        do {
            ruleSetReport = try RuleSetInspector.inspect(path: configPath)
            ruleSetError = nil
        } catch {
            ruleSetReport = nil
            ruleSetError = error.localizedDescription
        }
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

import AppKit
import Observation
import SingBoxCore
import SwiftUI

enum SettingsTab: String, CaseIterable, Identifiable {
    case general
    case connection
    case core
    case subscription

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: return L10n.t("settings.tab.general")
        case .connection: return L10n.t("settings.tab.connection")
        case .core: return L10n.t("settings.tab.core")
        case .subscription: return L10n.t("settings.tab.subscription")
        }
    }

    var symbolName: String {
        switch self {
        case .general: return "paintbrush.pointed"
        case .connection: return "network.badge.shield.half.filled"
        case .core: return "cpu"
        case .subscription: return "chart.bar.doc.horizontal"
        }
    }
}

/// Holds transient Settings form state via Observation (`@Observable`) so SwiftPM builds
/// cleanly with Command Line Tools without relying on Xcode's SwiftUIMacros plugin.
@MainActor
@Observable
final class SettingsDraftModel {
    var selectedTab: SettingsTab = .general

    // General tab transient UI state
    var dropTargetGroupTag: String?
    var copiedInstallCommand: Bool = false

    // Connection tab drafts & feedback
    var draftAPIURL: String = ""
    var draftSecret: String = ""
    var draftProxyEnv: String = ""
    var isTestingConnection: Bool = false
    var connectionTestStatus: (success: Bool, message: String)?
    var apiSaveFeedback: String?
    var secretFeedback: (success: Bool, message: String)?
    var proxyEnvFeedback: String?
    var showClearSecretConfirmation: Bool = false

    // Core tab drafts & UI state
    var draftConfigPath: String = ""
    var showAllRuleSets: Bool = false
    var showAllAppNotes: Bool = false
    var showCoreStepsDetail: Bool = false

    // Cloud Sync drafts & feedback (Core tab)
    var draftSyncICloudPath: String = ""
    var draftSyncWebDAVURL: String = ""
    var draftSyncWebDAVUsername: String = ""
    var draftSyncWebDAVPassword: String = ""
    var draftSyncPassphrase: String = ""
    var isEditingSyncPassphrase: Bool = false
    var showCloudSyncAdvanced: Bool = false
    var webdavPasswordFeedback: (success: Bool, message: String)?
    var syncPassphraseFeedback: (success: Bool, message: String)?

    // Subscription tab drafts & feedback
    var draftNewSourceName: String = ""
    var draftNewSourceURL: String = ""
    var draftSubToken: String = ""
    var subTokenFeedback: String?
    var quotaFeedback: String?

    func sync(from appState: AppState) {
        draftAPIURL = appState.apiBaseURLString
        draftProxyEnv = appState.proxyEnvTemplate
        draftConfigPath = appState.effectiveDisplayConfigPath
        draftSyncICloudPath = appState.syncICloudDirectoryPath
        draftSyncWebDAVURL = appState.syncWebDAVURL
        draftSyncWebDAVUsername = appState.syncWebDAVUsername
        draftSyncWebDAVPassword = ""
        draftSyncPassphrase = ""

        // Reset stale inline feedback whenever Settings is reopened
        dropTargetGroupTag = nil
        copiedInstallCommand = false
        connectionTestStatus = nil
        apiSaveFeedback = nil
        secretFeedback = nil
        proxyEnvFeedback = nil
        showClearSecretConfirmation = false
        isEditingSyncPassphrase = false
        showCloudSyncAdvanced = false
        webdavPasswordFeedback = nil
        syncPassphraseFeedback = nil
        draftNewSourceName = ""
        draftNewSourceURL = ""
        subTokenFeedback = nil
        quotaFeedback = nil
        showAllAppNotes = false
        showCoreStepsDetail = false
    }
}

@MainActor
final class SettingsWindowController: NSObject, NSWindowDelegate {
    private static let initialWindowSize = NSSize(width: 780, height: 648)
    private static let minWindowSize = NSSize(width: 720, height: 580)

    private let appState: AppState
    private let draft = SettingsDraftModel()
    private var window: NSWindow?

    init(appState: AppState) {
        self.appState = appState
        super.init()
    }

    func show() {
        draft.sync(from: appState)
        let win = ensureWindow()
        applyAppearance(appState.appearanceMode)
        applyTheme(appState.panelTheme)
        win.title = L10n.t("settings.window.title")

        appState.refreshLoginItemStatus()
        appState.inspectRuleSets()
        Task {
            await appState.refreshHelperStatus()
            if draft.draftConfigPath == AppSettings.defaultConfigPath {
                draft.draftConfigPath = appState.effectiveDisplayConfigPath
            }
            await appState.refreshGroupsSnapshotIfNeeded()
            if appState.syncBackendKind == .icloudDrive {
                await appState.refreshICloudDriveReadiness()
            }
            if appState.syncBackendKind != .disabled {
                await appState.inspectCloudSync(silent: true)
            }
        }
        NSApp.activate(ignoringOtherApps: true)
        win.makeKeyAndOrderFront(nil)
        appState.setSettingsWindowVisible(true)
    }

    func showCoreAndUpdates() {
        draft.selectedTab = .core
        show()
    }

    func applyAppearance(_ mode: AppearanceMode) {
        guard let window else { return }
        let appearance = mode.nsAppearance
        window.appearance = appearance
        window.contentView?.appearance = appearance
        updateTitlebarBackground()
        window.contentView?.needsLayout = true
        window.contentView?.needsDisplay = true
        window.invalidateShadow()
    }

    /// Updates the Settings window chrome & background live when switching between
    /// `.classic`, `.liquidKinetic`, and `.tactileHardware` or Light/Dark appearance.
    func applyTheme(_ theme: PanelTheme) {
        guard let window else { return }
        updateTitlebarBackground()
        window.contentView?.needsLayout = true
        window.contentView?.needsDisplay = true
        window.invalidateShadow()
    }

    func refreshLocalization() {
        guard let window else { return }
        window.title = L10n.t("settings.window.title")
        window.contentView?.needsLayout = true
        window.contentView?.needsDisplay = true
    }

    private func updateTitlebarBackground() {
        guard let window else { return }
        window.backgroundColor = PanelThemeTokens.settingsWindowBackgroundColor(
            theme: appState.panelTheme,
            colorScheme: appState.resolvedColorScheme
        )
        window.titlebarSeparatorStyle = .none
    }

    // Reclaim SwiftUI Settings view graph memory immediately on close (critical for 8GB MacBook Air).
    func windowWillClose(_ notification: Notification) {
        guard let closingWindow = notification.object as? NSWindow,
              closingWindow === window else { return }
        closingWindow.delegate = nil
        closingWindow.contentViewController = nil
        closingWindow.contentView = nil
        self.window = nil
        appState.setSettingsWindowVisible(false)
    }

    private func ensureWindow() -> NSWindow {
        if let existing = window {
            return existing
        }

        let contentView = SettingsView(appState: appState, draft: draft)
        let hosting = NSHostingController(rootView: contentView)

        let win = NSWindow(
            contentRect: NSRect(origin: .zero, size: Self.initialWindowSize),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        win.title = L10n.t("settings.window.title")
        win.titleVisibility = .hidden
        win.titlebarAppearsTransparent = true
        win.titlebarSeparatorStyle = .none
        win.minSize = Self.minWindowSize
        win.appearance = appState.appearanceMode.nsAppearance
        win.contentViewController = hosting
        win.contentView?.appearance = appState.appearanceMode.nsAppearance
        win.isReleasedWhenClosed = false
        win.delegate = self

        win.setContentSize(Self.initialWindowSize)
        win.center()

        self.window = win
        updateTitlebarBackground()
        return win
    }
}

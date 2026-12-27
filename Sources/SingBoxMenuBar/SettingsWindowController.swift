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

    var toolbarItemIdentifier: NSToolbarItem.Identifier {
        NSToolbarItem.Identifier("SingBoxMenuBar.SettingsTab.\(rawValue)")
    }

    init?(toolbarItemIdentifier: NSToolbarItem.Identifier) {
        for tab in Self.allCases where tab.toolbarItemIdentifier == toolbarItemIdentifier {
            self = tab
            return
        }
        return nil
    }

    var title: String {
        switch self {
        case .general: return "通用"
        case .connection: return "连接与密钥"
        case .core: return "核心与更新"
        case .subscription: return "订阅流量"
        }
    }

    var symbolName: String {
        switch self {
        case .general: return "slider.horizontal.3"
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
    var secretFeedback: String?
    var proxyEnvFeedback: String?
    var showClearSecretConfirmation: Bool = false

    // Core tab drafts & UI state
    var draftConfigPath: String = ""
    var draftSyncRepoPath: String = ""
    var showAllRuleSets: Bool = false
    var showAllAppNotes: Bool = false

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
        draftSyncRepoPath = appState.configSyncRepoPath

        // Reset stale inline feedback whenever Settings is reopened
        dropTargetGroupTag = nil
        copiedInstallCommand = false
        connectionTestStatus = nil
        apiSaveFeedback = nil
        secretFeedback = nil
        proxyEnvFeedback = nil
        showClearSecretConfirmation = false
        draftNewSourceName = ""
        draftNewSourceURL = ""
        subTokenFeedback = nil
        quotaFeedback = nil
        showAllAppNotes = false
    }
}

@MainActor
final class SettingsWindowController: NSObject, NSWindowDelegate, NSToolbarDelegate {
    private static let toolbarIdentifier = NSToolbar.Identifier("SingBoxMenuBarSettingsToolbar")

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
        win.title = draft.selectedTab.title
        win.toolbar?.selectedItemIdentifier = draft.selectedTab.toolbarItemIdentifier

        appState.refreshLoginItemStatus()
        appState.inspectRuleSets()
        Task {
            await appState.refreshHelperStatus()
            if draft.draftConfigPath == AppSettings.defaultConfigPath {
                draft.draftConfigPath = appState.effectiveDisplayConfigPath
            }
            await appState.refreshGroupsSnapshotIfNeeded()
            if !appState.configSyncRepoPath.isEmpty {
                await appState.refreshConfigSyncStatus(fetchRemote: false)
            }
        }
        NSApp.activate(ignoringOtherApps: true)
        win.makeKeyAndOrderFront(nil)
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

    /// Stage 1 hook for panel-theme chrome refresh. Stage 4 fills in the real
    /// per-theme Settings chrome; for now this only forces a redraw so SwiftUI
    /// re-reads `appState.panelTheme`.
    func applyTheme(_ theme: PanelTheme) {
        guard let window else { return }
        updateTitlebarBackground()
        window.contentView?.needsLayout = true
        window.contentView?.needsDisplay = true
        window.invalidateShadow()
    }

    /// Seamlessly blends the NSToolbar titlebar into the SwiftUI body surface:
    /// with `titlebarAppearsTransparent` the toolbar adopts `window.backgroundColor`,
    /// so pin it to the exact body color for the resolved scheme. Resolved via
    /// `AppState.resolvedColorScheme` (not `mode.nsAppearance`, which is `nil` for
    /// `.system`) so live system Light/Dark switches — which re-enter through
    /// `onAppearanceModeChanged` -> `applyAppearance` — update the chrome too.
    private func updateTitlebarBackground() {
        guard let window else { return }
        if appState.resolvedColorScheme == .dark {
            // Exact match with SettingsView's #111928 Midnight Slate Navy body.
            window.backgroundColor = NSColor(
                srgbRed: 17.0 / 255.0,
                green: 25.0 / 255.0,
                blue: 40.0 / 255.0,
                alpha: 1.0
            )
            window.titlebarSeparatorStyle = .line
        } else {
            window.backgroundColor = .windowBackgroundColor
            window.titlebarSeparatorStyle = .automatic
        }
    }

    // Reclaim SwiftUI Settings view graph memory immediately on close (critical for 8GB MacBook Air).
    func windowWillClose(_ notification: Notification) {
        guard let closingWindow = notification.object as? NSWindow,
              closingWindow === window else { return }
        closingWindow.delegate = nil
        closingWindow.toolbar?.delegate = nil
        closingWindow.toolbar = nil
        closingWindow.contentViewController = nil
        closingWindow.contentView = nil
        self.window = nil
    }

    private func ensureWindow() -> NSWindow {
        if let existing = window {
            return existing
        }

        let contentView = SettingsView(appState: appState, draft: draft)
        let hosting = NSHostingController(rootView: contentView)

        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 580, height: 560),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        win.title = draft.selectedTab.title
        win.minSize = NSSize(width: 560, height: 460)
        win.titlebarAppearsTransparent = true
        win.appearance = appState.appearanceMode.nsAppearance
        win.contentViewController = hosting
        win.contentView?.appearance = appState.appearanceMode.nsAppearance
        win.isReleasedWhenClosed = false
        win.delegate = self

        let toolbar = NSToolbar(identifier: Self.toolbarIdentifier)
        toolbar.delegate = self
        toolbar.displayMode = .iconAndLabel
        toolbar.allowsUserCustomization = false
        toolbar.selectedItemIdentifier = draft.selectedTab.toolbarItemIdentifier
        win.toolbar = toolbar
        win.toolbarStyle = .preference

        win.setContentSize(NSSize(width: 580, height: 560))
        win.center()

        self.window = win
        updateTitlebarBackground()
        return win
    }

    // MARK: - NSToolbarDelegate

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        SettingsTab.allCases.map(\.toolbarItemIdentifier)
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        SettingsTab.allCases.map(\.toolbarItemIdentifier)
    }

    func toolbarSelectableItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        SettingsTab.allCases.map(\.toolbarItemIdentifier)
    }

    func toolbar(
        _ toolbar: NSToolbar,
        itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier,
        willBeInsertedIntoToolbar flag: Bool
    ) -> NSToolbarItem? {
        guard let tab = SettingsTab(toolbarItemIdentifier: itemIdentifier) else {
            return nil
        }
        let item = NSToolbarItem(itemIdentifier: itemIdentifier)
        item.label = tab.title
        item.paletteLabel = tab.title
        item.image = NSImage(systemSymbolName: tab.symbolName, accessibilityDescription: tab.title)
        item.target = self
        item.action = #selector(selectToolbarTab(_:))
        return item
    }

    @objc private func selectToolbarTab(_ sender: NSToolbarItem) {
        guard let tab = SettingsTab(toolbarItemIdentifier: sender.itemIdentifier) else { return }
        draft.selectedTab = tab
        window?.title = tab.title
        window?.toolbar?.selectedItemIdentifier = tab.toolbarItemIdentifier
        if tab == .general {
            Task { await appState.refreshGroupsSnapshotIfNeeded() }
        }
    }
}

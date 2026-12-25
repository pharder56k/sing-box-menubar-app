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

    // Connection tab drafts
    var draftAPIURL: String = ""
    var draftSecret: String = ""
    var draftProxyEnv: String = ""
    var isTestingConnection: Bool = false
    var connectionTestStatus: (success: Bool, message: String)?
    var secretFeedback: String?

    // General tab draft
    var manualPinnedTag: String = ""

    // Subscription tab drafts
    var draftSubURL: String = ""
    var draftSubToken: String = ""
    var subTokenFeedback: String?

    // Core tab config sync draft
    var draftSyncRepoPath: String = ""

    func sync(from appState: AppState) {
        draftAPIURL = appState.apiBaseURLString
        draftProxyEnv = appState.proxyEnvTemplate
        draftSubURL = appState.subscriptionURLString
        draftSyncRepoPath = appState.configSyncRepoPath
    }
}

@MainActor
final class SettingsWindowController: NSObject, NSWindowDelegate {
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
        appState.refreshLoginItemStatus()
        appState.inspectRuleSets()
        Task {
            await appState.refreshHelperStatus()
            if !appState.configSyncRepoPath.isEmpty {
                await appState.refreshConfigSyncStatus(fetchRemote: false)
            }
        }
        NSApp.activate(ignoringOtherApps: true)
        win.makeKeyAndOrderFront(nil)
    }

    private func ensureWindow() -> NSWindow {
        if let existing = window {
            return existing
        }

        let contentView = SettingsView(appState: appState, draft: draft)
        let hosting = NSHostingController(rootView: contentView)

        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 580, height: 490),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        win.title = "SingBoxMenuBar 设置"
        win.contentViewController = hosting
        win.isReleasedWhenClosed = false
        win.delegate = self
        win.center()
        win.setContentSize(NSSize(width: 580, height: 490))

        self.window = win
        return win
    }
}

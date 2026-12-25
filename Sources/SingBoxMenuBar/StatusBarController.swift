import AppKit
import SingBoxCore

@MainActor
final class StatusBarController: NSObject {
    private let appState: AppState
    private let panelController: FloatingPanelController
    private let settingsController: SettingsWindowController

    private let statusItem: NSStatusItem
    private let itemView = StatusBarItemView(frame: NSRect(x: 0, y: 0, width: 26, height: 22))

    init(
        appState: AppState,
        panelController: FloatingPanelController,
        settingsController: SettingsWindowController
    ) {
        self.appState = appState
        self.panelController = panelController
        self.settingsController = settingsController
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        super.init()

        setupStatusItem()
        appState.onStatusBarNeedsUpdate = { [weak self] in
            self?.refreshStatusItemView()
        }
        refreshStatusItemView()
    }

    private func setupStatusItem() {
        guard let button = statusItem.button else { return }
        button.title = ""
        button.image = nil
        button.target = self
        button.action = #selector(handleStatusBarClick(_:))
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        button.addSubview(itemView)
        button.setAccessibilityLabel("sing-box 代理控制")
    }

    func refreshStatusItemView() {
        let width = itemView.update(
            connectionState: appState.connectionState,
            speed: appState.smoothedSpeed,
            showSpeed: appState.showMenuBarSpeed,
            hideIdle: appState.hideIdleSpeed,
            showUpdateDot: appState.shouldShowUpdateDot
        )
        statusItem.length = width
        statusItem.button?.frame.size.width = width
    }

    @objc private func handleStatusBarClick(_ sender: NSStatusBarButton) {
        guard let event = NSApp.currentEvent else {
            panelController.toggle(relativeTo: sender)
            return
        }

        let isRightClick = event.type == .rightMouseUp
            || (event.type == .leftMouseUp && event.modifierFlags.contains(.control))

        if isRightClick {
            if panelController.isVisible {
                panelController.close()
            }
            let menu = buildContextMenu()
            statusItem.menu = menu
            sender.performClick(nil)
            statusItem.menu = nil
        } else {
            panelController.toggle(relativeTo: sender)
        }
    }

    private func buildContextMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false

        // 1. Status & real-time memory header
        let headerItem = NSMenuItem(title: appState.menuBarHeaderTitle, action: nil, keyEquivalent: "")
        headerItem.isEnabled = false
        menu.addItem(headerItem)
        menu.addItem(.separator())

        // 2. Service controls (clearly disabled / marked Phase 2 in Phase 1)
        let startItem = NSMenuItem(title: "启动代理服务（Phase 2）", action: nil, keyEquivalent: "")
        startItem.isEnabled = false
        menu.addItem(startItem)

        let stopItem = NSMenuItem(title: "停止代理服务（Phase 2）", action: nil, keyEquivalent: "")
        stopItem.isEnabled = false
        menu.addItem(stopItem)

        let restartItem = NSMenuItem(title: "重启代理服务（Phase 2）", action: nil, keyEquivalent: "")
        restartItem.isEnabled = false
        menu.addItem(restartItem)

        if !appState.connectionState.isConnected {
            let reconnectItem = NSMenuItem(title: "重新连接本机 API", action: #selector(menuReconnect), keyEquivalent: "r")
            reconnectItem.target = self
            menu.addItem(reconnectItem)
        }

        menu.addItem(.separator())

        // 3. Core update check / release notes
        if appState.hasCoreUpdate, let latest = appState.latestRelease {
            let updateItem = NSMenuItem(
                title: "发现新版本 \(latest.tagName) · 查看更新说明 ↗",
                action: #selector(menuOpenReleaseNotes),
                keyEquivalent: ""
            )
            updateItem.target = self
            menu.addItem(updateItem)
        } else {
            let checkItem = NSMenuItem(
                title: appState.isCheckingUpdates ? "正在检查核心更新…" : "检查 sing-box 核心更新",
                action: #selector(menuCheckUpdates),
                keyEquivalent: ""
            )
            checkItem.target = self
            checkItem.isEnabled = !appState.isCheckingUpdates
            menu.addItem(checkItem)
        }

        // 4. Routing Mode submenu
        let modeParent = NSMenuItem(title: "路由模式（\(localizedModeName(appState.currentClashMode))）", action: nil, keyEquivalent: "")
        let modeSubmenu = NSMenu()
        modeSubmenu.autoenablesItems = false
        for mode in appState.clashModes {
            let item = NSMenuItem(title: localizedModeName(mode), action: #selector(menuSelectMode(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = mode
            item.state = (mode.lowercased() == appState.currentClashMode.lowercased()) ? .on : .off
            item.isEnabled = appState.connectionState.isConnected
            modeSubmenu.addItem(item)
        }
        modeParent.submenu = modeSubmenu
        menu.addItem(modeParent)

        menu.addItem(.separator())

        // 5. Dashboard & Proxy Env
        let dashboardItem = NSMenuItem(
            title: "打开官方 Dashboard ↗",
            action: #selector(menuOpenDashboard),
            keyEquivalent: "d"
        )
        dashboardItem.target = self
        menu.addItem(dashboardItem)

        let copyEnvItem = NSMenuItem(
            title: "复制终端代理环境变量",
            action: #selector(menuCopyProxyEnv),
            keyEquivalent: "c"
        )
        copyEnvItem.keyEquivalentModifierMask = [.command, .shift]
        copyEnvItem.target = self
        menu.addItem(copyEnvItem)

        menu.addItem(.separator())

        // 6. Settings & Quit
        let settingsItem = NSMenuItem(title: "设置…", action: #selector(menuOpenSettings), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)

        let quitItem = NSMenuItem(title: "退出 SingBoxMenuBar", action: #selector(menuQuit), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        return menu
    }

    private func localizedModeName(_ mode: String) -> String {
        switch mode.lowercased() {
        case "rule": return "规则（Rule）"
        case "global": return "全局（Global）"
        case "direct": return "直连（Direct）"
        default: return mode
        }
    }

    @objc private func menuReconnect() {
        appState.reconnect()
    }

    @objc private func menuCheckUpdates() {
        Task { await appState.checkCoreUpdate(force: true) }
    }

    @objc private func menuOpenReleaseNotes() {
        appState.openLatestReleaseNotes()
    }

    @objc private func menuSelectMode(_ sender: NSMenuItem) {
        if let mode = sender.representedObject as? String {
            appState.setClashMode(mode)
        }
    }

    @objc private func menuOpenDashboard() {
        appState.openOfficialDashboard()
    }

    @objc private func menuCopyProxyEnv() {
        appState.copyProxyEnvToPasteboard()
    }

    @objc private func menuOpenSettings() {
        panelController.close()
        settingsController.show()
    }

    @objc private func menuQuit() {
        NSApp.terminate(nil)
    }
}

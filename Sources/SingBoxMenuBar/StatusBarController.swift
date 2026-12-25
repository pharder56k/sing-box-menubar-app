import AppKit
import SingBoxCore

@MainActor
final class StatusBarController: NSObject {
    private let appState: AppState
    private let panelController: FloatingPanelController
    private let settingsController: SettingsWindowController

    private let statusItem: NSStatusItem
    private var lastRenderedSnapshot: StatusBarRenderSnapshot?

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
        button.imagePosition = .imageOnly
        button.imageScaling = .scaleNone
        button.target = self
        button.action = #selector(handleStatusBarClick(_:))
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        button.setAccessibilityLabel("sing-box 代理控制")
    }

    func refreshStatusItemView() {
        let snapshot = StatusBarRenderSnapshot.make(
            connectionState: appState.connectionState,
            speed: appState.smoothedSpeed,
            showSpeed: appState.showMenuBarSpeed,
            showUpdateDot: appState.shouldShowUpdateDot
        )
        guard snapshot != lastRenderedSnapshot else { return }
        lastRenderedSnapshot = snapshot

        // Lock NSStatusItem width strictly to the active mode (icon-only vs icon+2-column speed)
        // so the menu bar item NEVER jumps horizontally when speed changes or drops to 0 B.
        let targetLength = CGFloat(snapshot.speedDisplay.fixedImageWidth + 4.0)
        if abs(statusItem.length - targetLength) > 0.5 {
            statusItem.length = targetLength
        }

        guard let button = statusItem.button else { return }
        button.image = StatusBarIconRenderer.makeStatusBarImage(for: snapshot)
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
        menu.appearance = appState.appearanceMode.nsAppearance

        // 1. Status & real-time memory header
        let headerItem = NSMenuItem(title: appState.menuBarHeaderTitle, action: nil, keyEquivalent: "")
        headerItem.isEnabled = false
        menu.addItem(headerItem)
        menu.addItem(.separator())

        // 2. Bare-metal LaunchDaemon service controls
        if appState.helperInstalled {
            let running = appState.isCoreEffectivelyRunning
            let busy = appState.isDaemonBusy

            let startItem = NSMenuItem(title: "启动核心服务", action: #selector(menuStartCore), keyEquivalent: "")
            startItem.target = self
            startItem.isEnabled = !running && !busy
            menu.addItem(startItem)

            let stopItem = NSMenuItem(title: "停止核心服务", action: #selector(menuStopCore), keyEquivalent: "")
            stopItem.target = self
            stopItem.isEnabled = running && !busy
            menu.addItem(stopItem)

            let restartItem = NSMenuItem(title: "重启核心服务", action: #selector(menuRestartCore), keyEquivalent: "")
            restartItem.target = self
            restartItem.isEnabled = !busy
            menu.addItem(restartItem)
        } else {
            let hintItem = NSMenuItem(title: "未安装守护服务（可在面板一键初始化）", action: nil, keyEquivalent: "")
            hintItem.isEnabled = false
            menu.addItem(hintItem)
        }

        if !appState.connectionState.isConnected {
            let reconnectItem = NSMenuItem(title: "重新连接本机 API", action: #selector(menuReconnect), keyEquivalent: "r")
            reconnectItem.target = self
            menu.addItem(reconnectItem)
        }

        // 2b. Mutually exclusive Takeover Mode radio items (TUN vs System Proxy)
        menu.addItem(.separator())
        let takeoverHeader = NSMenuItem(title: "接管模式（互斥）", action: nil, keyEquivalent: "")
        takeoverHeader.isEnabled = false
        menu.addItem(takeoverHeader)

        let tunItem = NSMenuItem(title: "TUN 模式", action: #selector(menuSelectTakeoverMode(_:)), keyEquivalent: "")
        tunItem.target = self
        tunItem.representedObject = TakeoverMode.tun.rawValue
        tunItem.state = appState.takeoverMode == .tun ? .on : .off
        tunItem.isEnabled = appState.helperInstalled && !appState.isDaemonBusy
        menu.addItem(tunItem)

        let proxyTitle = appState.mixedInboundPort.map { "系统代理模式（127.0.0.1:\($0)）" } ?? "系统代理模式"
        let proxyItem = NSMenuItem(title: proxyTitle, action: #selector(menuSelectTakeoverMode(_:)), keyEquivalent: "")
        proxyItem.target = self
        proxyItem.representedObject = TakeoverMode.systemProxy.rawValue
        proxyItem.state = appState.takeoverMode == .systemProxy ? .on : .off
        proxyItem.isEnabled = appState.helperInstalled && !appState.isDaemonBusy
        menu.addItem(proxyItem)

        menu.addItem(.separator())

        // 3. Core update check / one-click update / release notes
        if appState.hasCoreUpdate, let latest = appState.latestRelease {
            if appState.helperInstalled {
                let oneClickItem = NSMenuItem(
                    title: appState.isDaemonBusy ? "正在更新核心…" : "一键更新核心至 \(latest.tagName)",
                    action: #selector(menuUpdateCore),
                    keyEquivalent: ""
                )
                oneClickItem.target = self
                oneClickItem.isEnabled = !appState.isDaemonBusy
                menu.addItem(oneClickItem)
            }
            let releaseItem = NSMenuItem(
                title: "发现新版本 \(latest.tagName) · 查看更新说明 ↗",
                action: #selector(menuOpenReleaseNotes),
                keyEquivalent: ""
            )
            releaseItem.target = self
            menu.addItem(releaseItem)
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

        // 3b. App self-update entry
        if appState.hasAppUpdate, let appLatest = appState.latestAppUpdate {
            menu.addItem(.separator())
            let appHeader = NSMenuItem(title: "应用更新", action: nil, keyEquivalent: "")
            appHeader.isEnabled = false
            menu.addItem(appHeader)

            let appItem = NSMenuItem(
                title: "发现新版本 \(appLatest.tagName) · 更新应用…",
                action: #selector(menuOpenAppUpdate),
                keyEquivalent: ""
            )
            appItem.target = self
            menu.addItem(appItem)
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

    @objc private func menuStartCore() {
        Task { await appState.startCoreService() }
    }

    @objc private func menuStopCore() {
        Task { await appState.stopCoreService() }
    }

    @objc private func menuRestartCore() {
        Task { await appState.restartCoreService() }
    }

    @objc private func menuSelectTakeoverMode(_ sender: NSMenuItem) {
        if let raw = sender.representedObject as? String,
           let mode = TakeoverMode(rawValue: raw) {
            Task { await appState.setTakeoverMode(mode) }
        }
    }

    @objc private func menuUpdateCore() {
        let tag = appState.latestRelease?.tagName
        Task { await appState.performCoreUpdate(targetVersion: tag) }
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

    @objc private func menuOpenAppUpdate() {
        panelController.close()
        settingsController.showCoreAndUpdates()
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

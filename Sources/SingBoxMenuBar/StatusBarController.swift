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
        button.setAccessibilityLabel(L10n.t("statusbar.accessibility_label"))
        button.toolTip = L10n.t("statusbar.tooltip")
    }

    func refreshLocalization() {
        if let button = statusItem.button {
            button.setAccessibilityLabel(L10n.t("statusbar.accessibility_label"))
            button.toolTip = L10n.t("statusbar.tooltip")
        }
        refreshStatusItemView()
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

            let startItem = NSMenuItem(title: L10n.t("menu.start_core"), action: #selector(menuStartCore), keyEquivalent: "")
            startItem.target = self
            startItem.isEnabled = !running && !busy
            menu.addItem(startItem)

            let stopItem = NSMenuItem(title: L10n.t("menu.stop_core"), action: #selector(menuStopCore), keyEquivalent: "")
            stopItem.target = self
            stopItem.isEnabled = running && !busy
            menu.addItem(stopItem)

            let restartItem = NSMenuItem(title: L10n.t("menu.restart_core"), action: #selector(menuRestartCore), keyEquivalent: "")
            restartItem.target = self
            restartItem.isEnabled = !busy
            menu.addItem(restartItem)
        } else {
            let hintItem = NSMenuItem(title: L10n.t("menu.helper_not_installed_hint"), action: nil, keyEquivalent: "")
            hintItem.isEnabled = false
            menu.addItem(hintItem)
        }

        if !appState.connectionState.isConnected {
            let reconnectItem = NSMenuItem(title: L10n.t("menu.reconnect_api"), action: #selector(menuReconnect), keyEquivalent: "r")
            reconnectItem.target = self
            menu.addItem(reconnectItem)
        }

        // 2b. Mutually exclusive Takeover Mode radio items (TUN vs System Proxy)
        menu.addItem(.separator())
        let takeoverHeader = NSMenuItem(title: L10n.t("menu.takeover_mode_header"), action: nil, keyEquivalent: "")
        takeoverHeader.isEnabled = false
        menu.addItem(takeoverHeader)

        let tunItem = NSMenuItem(title: L10n.t("menu.takeover_tun"), action: #selector(menuSelectTakeoverMode(_:)), keyEquivalent: "")
        tunItem.target = self
        tunItem.representedObject = TakeoverMode.tun.rawValue
        tunItem.state = appState.takeoverMode == .tun ? .on : .off
        tunItem.isEnabled = appState.helperInstalled && !appState.isDaemonBusy
        menu.addItem(tunItem)

        let proxyTitle = appState.mixedInboundPort.map { L10n.f("menu.takeover_system_proxy_port", $0) } ?? L10n.t("menu.takeover_system_proxy")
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
                    title: appState.isDaemonBusy ? L10n.t("menu.updating_core") : L10n.f("menu.update_core_to", latest.tagName),
                    action: #selector(menuUpdateCore),
                    keyEquivalent: ""
                )
                oneClickItem.target = self
                oneClickItem.isEnabled = !appState.isDaemonBusy
                menu.addItem(oneClickItem)
            }
            let releaseItem = NSMenuItem(
                title: L10n.f("menu.new_version_notes", latest.tagName),
                action: #selector(menuOpenReleaseNotes),
                keyEquivalent: ""
            )
            releaseItem.target = self
            menu.addItem(releaseItem)
        } else {
            let checkItem = NSMenuItem(
                title: appState.isCheckingUpdates ? L10n.t("menu.checking_core_updates") : L10n.t("menu.check_core_updates"),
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
            let appHeader = NSMenuItem(title: L10n.t("menu.app_update_header"), action: nil, keyEquivalent: "")
            appHeader.isEnabled = false
            menu.addItem(appHeader)

            let appItem = NSMenuItem(
                title: L10n.f("menu.new_app_update", appLatest.tagName),
                action: #selector(menuOpenAppUpdate),
                keyEquivalent: ""
            )
            appItem.target = self
            menu.addItem(appItem)
        }

        // 4. Routing Mode submenu
        let modeParent = NSMenuItem(title: L10n.f("menu.routing_mode", localizedModeName(appState.currentClashMode)), action: nil, keyEquivalent: "")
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
            title: L10n.t("menu.open_dashboard"),
            action: #selector(menuOpenDashboard),
            keyEquivalent: "d"
        )
        dashboardItem.target = self
        menu.addItem(dashboardItem)

        let copyEnvItem = NSMenuItem(
            title: L10n.t("menu.copy_proxy_env"),
            action: #selector(menuCopyProxyEnv),
            keyEquivalent: "c"
        )
        copyEnvItem.keyEquivalentModifierMask = [.command, .shift]
        copyEnvItem.target = self
        menu.addItem(copyEnvItem)

        menu.addItem(.separator())

        // 6. Settings & Quit
        let settingsItem = NSMenuItem(title: L10n.t("menu.settings"), action: #selector(menuOpenSettings), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)

        let quitItem = NSMenuItem(title: L10n.t("menu.quit"), action: #selector(menuQuit), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        return menu
    }

    private func localizedModeName(_ mode: String) -> String {
        switch mode.lowercased() {
        case "rule": return L10n.t("mode.full.rule")
        case "global": return L10n.t("mode.full.global")
        case "direct": return L10n.t("mode.full.direct")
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

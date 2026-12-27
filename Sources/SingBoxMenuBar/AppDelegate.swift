import AppKit
import Foundation

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var appState: AppState!
    private var settingsController: SettingsWindowController!
    private var panelController: FloatingPanelController!
    private var statusBarController: StatusBarController!

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Pure menu bar accessory app: no Dock icon.
        // Keep NSApp.appearance = nil so NSStatusItem always follows the real macOS menu bar appearance.
        NSApp.setActivationPolicy(.accessory)
        NSApp.appearance = nil
        installMinimalMainMenu()

        appState = AppState()
        settingsController = SettingsWindowController(appState: appState)
        panelController = FloatingPanelController(
            appState: appState,
            onOpenSettings: { [weak self] in
                self?.settingsController.show()
            }
        )
        statusBarController = StatusBarController(
            appState: appState,
            panelController: panelController,
            settingsController: settingsController
        )

        appState.onAppearanceModeChanged = { [weak self] mode in
            self?.panelController.applyAppearance(mode)
            self?.settingsController.applyAppearance(mode)
        }

        appState.onPanelThemeChanged = { [weak self] theme in
            self?.panelController.applyTheme(theme)
            self?.settingsController.applyTheme(theme)
        }

        appState.start()
    }

    /// Installs standard Edit & App shortcuts (Cmd+C/V/X/A/W/Q/,) so text fields in Settings work natively.
    private func installMinimalMainMenu() {
        let mainMenu = NSMenu()

        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(
            withTitle: "设置…",
            action: #selector(openSettingsShortcut),
            keyEquivalent: ","
        )
        appMenu.addItem(.separator())
        appMenu.addItem(
            withTitle: "退出 SingBoxMenuBar",
            action: #selector(NSApplication.terminate(_:)),
            keyEquivalent: "q"
        )
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: "编辑")
        editMenu.addItem(withTitle: "撤销", action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: "重做", action: Selector(("redo:")), keyEquivalent: "Z")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "拷贝", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)

        let windowMenuItem = NSMenuItem()
        let windowMenu = NSMenu(title: "窗口")
        windowMenu.addItem(withTitle: "关闭窗口", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowMenuItem.submenu = windowMenu
        mainMenu.addItem(windowMenuItem)

        NSApp.mainMenu = mainMenu
    }

    @objc private func openSettingsShortcut() {
        panelController.close()
        settingsController.show()
    }
}

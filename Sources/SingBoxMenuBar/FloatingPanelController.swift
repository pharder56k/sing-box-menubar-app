import AppKit
import SwiftUI

final class NonActivatingFloatingPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class FloatingPanelController: NSObject {
    static let panelWidth: CGFloat = 348
    static let maxPanelHeight: CGFloat = 620

    private let appState: AppState
    private let panelUIState = DashboardPanelUIState()
    private let onOpenSettings: () -> Void
    private var panel: NonActivatingFloatingPanel?
    private var hostingView: NSHostingView<DashboardPanelView>?
    private var globalMonitor: Any?
    private var localMonitor: Any?
    private weak var anchorButton: NSStatusBarButton?

    var isVisible: Bool {
        panel?.isVisible ?? false
    }

    init(appState: AppState, onOpenSettings: @escaping () -> Void) {
        self.appState = appState
        self.onOpenSettings = onOpenSettings
        super.init()
    }

    func toggle(relativeTo button: NSStatusBarButton) {
        anchorButton = button
        if isVisible {
            close()
        } else {
            show(relativeTo: button)
        }
    }

    func show(relativeTo button: NSStatusBarButton) {
        anchorButton = button
        let panel = ensurePanel()
        position(panel: panel, relativeTo: button)
        panel.orderFrontRegardless()
        panel.makeKey()
        // Clear initial keyboard focus so the first header icon button never shows a gray focus bezel on open.
        panel.makeFirstResponder(nil)
        appState.setPanelVisible(true)
        installDismissMonitors()
    }

    func close() {
        removeDismissMonitors()
        panel?.orderOut(nil)
        appState.setPanelVisible(false)
    }

    private func ensurePanel() -> NonActivatingFloatingPanel {
        if let existing = panel {
            return existing
        }

        let initialRect = NSRect(x: 0, y: 0, width: Self.panelWidth, height: 500)
        let newPanel = NonActivatingFloatingPanel(
            contentRect: initialRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        newPanel.level = .statusBar
        newPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        newPanel.isOpaque = false
        newPanel.backgroundColor = .clear
        newPanel.hasShadow = true
        newPanel.isMovable = false
        newPanel.hidesOnDeactivate = false

        let rootView = DashboardPanelView(
            appState: appState,
            uiState: panelUIState,
            onOpenSettings: { [weak self] in
                self?.close()
                self?.onOpenSettings()
            },
            onPreferredHeightChange: { [weak self] preferredHeight in
                self?.resizePanelIfNeeded(preferredHeight: preferredHeight)
            }
        )

        let host = NSHostingView(rootView: rootView)
        // Explicitly locked Phase 0 constraint: prevent NSHostingView auto-resizing feedback loops.
        host.sizingOptions = []
        host.translatesAutoresizingMaskIntoConstraints = true
        host.autoresizingMask = [.width, .height]
        host.frame = NSRect(origin: .zero, size: initialRect.size)
        self.hostingView = host

        let container = makeGlassOrBlurContainer(frame: NSRect(origin: .zero, size: initialRect.size), hostingView: host)
        newPanel.contentView = container
        self.panel = newPanel
        return newPanel
    }

    private func makeGlassOrBlurContainer(frame: NSRect, hostingView: NSView) -> NSView {
        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView(frame: frame)
            glass.cornerRadius = 16
            glass.style = .regular
            glass.contentView = hostingView
            return glass
        } else {
            let blur = NSVisualEffectView(frame: frame)
            blur.material = .popover
            blur.blendingMode = .behindWindow
            blur.state = .active
            blur.wantsLayer = true
            blur.layer?.cornerRadius = 16
            blur.layer?.masksToBounds = true
            blur.layer?.borderWidth = 0.5
            blur.layer?.borderColor = NSColor.separatorColor.withAlphaComponent(0.35).cgColor
            blur.addSubview(hostingView)
            return blur
        }
    }

    private func resizePanelIfNeeded(preferredHeight: CGFloat) {
        guard let panel else { return }
        let clamped = min(max(preferredHeight, 320), Self.maxPanelHeight)
        guard abs(panel.frame.height - clamped) > 1.0 else { return }

        var frame = panel.frame
        let topY = frame.maxY
        frame.size.width = Self.panelWidth
        frame.size.height = clamped
        frame.origin.y = topY - clamped
        panel.setFrame(frame, display: true)
    }

    private func position(panel: NSPanel, relativeTo button: NSStatusBarButton) {
        guard let buttonWindow = button.window else { return }
        let buttonRectInWindow = button.convert(button.bounds, to: nil)
        let buttonRectOnScreen = buttonWindow.convertToScreen(buttonRectInWindow)

        let screen = buttonWindow.screen ?? NSScreen.main
        let visibleFrame = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)

        let width = Self.panelWidth
        let height = panel.frame.height
        var originX = buttonRectOnScreen.midX - width / 2.0
        originX = max(visibleFrame.minX + 8, min(originX, visibleFrame.maxX - width - 8))
        let originY = buttonRectOnScreen.minY - height - 6

        panel.setFrame(NSRect(x: originX, y: originY, width: width, height: height), display: true)
    }

    private func installDismissMonitors() {
        removeDismissMonitors()

        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor in
                self?.close()
            }
        }

        localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown]) { [weak self] event in
            guard let self else { return event }
            if event.type == .keyDown && event.keyCode == 53 { // Escape
                self.close()
                return nil
            }
            if event.type == .leftMouseDown || event.type == .rightMouseDown {
                if let eventWindow = event.window {
                    if eventWindow === self.panel {
                        return event
                    }
                    if let anchorWindow = self.anchorButton?.window, eventWindow === anchorWindow {
                        return event
                    }
                }
                self.close()
            }
            return event
        }
    }

    private func removeDismissMonitors() {
        if let globalMonitor {
            NSEvent.removeMonitor(globalMonitor)
            self.globalMonitor = nil
        }
        if let localMonitor {
            NSEvent.removeMonitor(localMonitor)
            self.localMonitor = nil
        }
    }
}

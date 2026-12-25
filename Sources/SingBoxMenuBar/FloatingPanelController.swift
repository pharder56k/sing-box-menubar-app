import AppKit
import SingBoxCore
import SwiftUI

final class NonActivatingFloatingPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    // Prevent AppKit from shifting our precisely placed menu bar panel when using .titled + .fullSizeContentView.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }
}

@MainActor
final class FloatingPanelController: NSObject {
    static let panelWidth: CGFloat = 348
    static let cornerRadius: CGFloat = 16
    static let absoluteMaxPanelHeight: CGFloat = 760
    static let minPanelHeight: CGFloat = 300
    static let menuBarGap: CGFloat = 6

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
        let screen = button.window?.screen ?? NSScreen.main
        panelUIState.maxPanelHeight = currentMaxPanelHeight(for: screen)

        let panel = ensurePanel()
        panel.appearance = appState.appearanceMode.nsAppearance
        position(panel: panel, relativeTo: button)
        panel.orderFrontRegardless()
        panel.makeKey()
        // Clear initial keyboard focus so the first header control never shows a focus bezel on open.
        panel.makeFirstResponder(nil)
        appState.setPanelVisible(true)
        installDismissMonitors()
    }

    func applyAppearance(_ mode: AppearanceMode) {
        guard let panel else { return }
        panel.appearance = mode.nsAppearance
        panel.invalidateShadow()
    }

    func close() {
        removeDismissMonitors()
        panel?.orderOut(nil)
        appState.setPanelVisible(false)
    }

    private func currentMaxPanelHeight(for screen: NSScreen?) -> CGFloat {
        let visibleHeight = (screen ?? anchorButton?.window?.screen ?? NSScreen.main)?.visibleFrame.height ?? 900
        return max(360, min(Self.absoluteMaxPanelHeight, visibleHeight - 80))
    }

    private func ensurePanel() -> NonActivatingFloatingPanel {
        if let existing = panel {
            return existing
        }

        let initialRect = NSRect(x: 0, y: 0, width: Self.panelWidth, height: 500)
        // Use .titled + .fullSizeContentView + hidden titlebar chrome so WindowServer computes native
        // rounded-corner masking & soft drop shadow with ZERO square gray corner artifacts on macOS 26/27.
        let newPanel = NonActivatingFloatingPanel(
            contentRect: initialRect,
            styleMask: [.titled, .fullSizeContentView, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        newPanel.titlebarAppearsTransparent = true
        newPanel.titleVisibility = .hidden
        newPanel.titlebarSeparatorStyle = .none
        newPanel.standardWindowButton(.closeButton)?.isHidden = true
        newPanel.standardWindowButton(.miniaturizeButton)?.isHidden = true
        newPanel.standardWindowButton(.zoomButton)?.isHidden = true
        newPanel.level = .statusBar
        newPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        newPanel.isOpaque = false
        newPanel.backgroundColor = .clear
        newPanel.hasShadow = true
        newPanel.isMovable = false
        newPanel.isMovableByWindowBackground = false
        newPanel.hidesOnDeactivate = false
        newPanel.appearance = appState.appearanceMode.nsAppearance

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
        host.safeAreaRegions = []
        host.translatesAutoresizingMaskIntoConstraints = true
        host.autoresizingMask = [.width, .height]
        host.frame = NSRect(origin: .zero, size: initialRect.size)
        applyRoundedTransparentLayer(to: host)
        self.hostingView = host

        let container = makeGlassOrBlurContainer(frame: NSRect(origin: .zero, size: initialRect.size), hostingView: host)
        newPanel.contentView = container
        self.panel = newPanel
        return newPanel
    }

    private func applyRoundedTransparentLayer(to view: NSView) {
        view.wantsLayer = true
        view.layer?.backgroundColor = NSColor.clear.cgColor
        view.layer?.cornerRadius = Self.cornerRadius
        view.layer?.cornerCurve = .continuous
        view.layer?.masksToBounds = true
    }

    private func makeGlassOrBlurContainer(frame: NSRect, hostingView: NSView) -> NSView {
        let wrapper = NSView(frame: frame)
        wrapper.autoresizingMask = [.width, .height]
        applyRoundedTransparentLayer(to: wrapper)

        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView(frame: wrapper.bounds)
            glass.autoresizingMask = [.width, .height]
            glass.cornerRadius = Self.cornerRadius
            glass.style = .regular
            applyRoundedTransparentLayer(to: glass)
            glass.contentView = hostingView
            wrapper.addSubview(glass)
            return wrapper
        } else {
            let blur = NSVisualEffectView(frame: wrapper.bounds)
            blur.autoresizingMask = [.width, .height]
            blur.material = .popover
            blur.blendingMode = .behindWindow
            blur.state = .active
            applyRoundedTransparentLayer(to: blur)
            blur.layer?.borderWidth = 0.5
            blur.layer?.borderColor = NSColor.separatorColor.withAlphaComponent(0.35).cgColor
            blur.addSubview(hostingView)
            wrapper.addSubview(blur)
            return wrapper
        }
    }

    private func resizePanelIfNeeded(preferredHeight: CGFloat) {
        guard let panel else { return }
        let maxH = currentMaxPanelHeight(for: panel.screen ?? anchorButton?.window?.screen)
        if abs(panelUIState.maxPanelHeight - maxH) > 1.0 {
            panelUIState.maxPanelHeight = maxH
        }
        let clamped = min(max(preferredHeight, Self.minPanelHeight), maxH)
        guard abs(panel.frame.height - clamped) > 1.0 else { return }

        var frame = panel.frame
        let topY = frame.maxY
        frame.size.width = Self.panelWidth
        frame.size.height = clamped
        frame.origin.y = topY - clamped
        panel.setFrame(frame, display: true)
        panel.invalidateShadow()
    }

    private func position(panel: NSPanel, relativeTo button: NSStatusBarButton) {
        guard let buttonWindow = button.window else { return }
        let buttonRectInWindow = button.convert(button.bounds, to: nil)
        let buttonRectOnScreen = buttonWindow.convertToScreen(buttonRectInWindow)

        let screen = buttonWindow.screen ?? NSScreen.main
        let visibleFrame = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let maxH = currentMaxPanelHeight(for: screen)
        panelUIState.maxPanelHeight = maxH

        let width = Self.panelWidth
        let height = min(max(panel.frame.height, Self.minPanelHeight), maxH)
        var originX = buttonRectOnScreen.midX - width / 2.0
        originX = max(visibleFrame.minX + 8, min(originX, visibleFrame.maxX - width - 8))
        // Always maintain a crisp 6pt breathing gap below the true menu bar bottom edge.
        let topY = min(buttonRectOnScreen.minY, visibleFrame.maxY) - Self.menuBarGap
        let originY = topY - height

        panel.setFrame(NSRect(x: originX, y: originY, width: width, height: height), display: true)
        panel.invalidateShadow()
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

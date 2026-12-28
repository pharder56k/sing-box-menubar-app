import AppKit
import QuartzCore
import SingBoxCore
import SwiftUI

final class NonActivatingFloatingPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }
}

@MainActor
final class FloatingPanelController: NSObject {
    static let panelWidth: CGFloat = 356
    static let cornerRadius: CGFloat = 16
    static let absoluteMaxPanelHeight: CGFloat = 760
    static let minPanelHeight: CGFloat = 280
    static let menuBarGap: CGFloat = 6

    static func cornerRadius(for theme: PanelTheme) -> CGFloat {
        switch theme {
        case .liquidKinetic:
            return 20
        case .classic, .tactileHardware:
            return 16
        }
    }

    private static func visualEffectMaterial(for theme: PanelTheme) -> NSVisualEffectView.Material {
        switch theme {
        case .liquidKinetic:
            return .hudWindow
        case .classic, .tactileHardware:
            return .popover
        }
    }

    private let appState: AppState
    private let panelUIState = DashboardPanelUIState()
    private let onOpenSettings: () -> Void
    private var panel: NonActivatingFloatingPanel?
    private var visualEffectView: NSVisualEffectView?
    private var hostingView: NSHostingView<DashboardPanelView>?
    private var globalMonitor: Any?
    private var localMonitor: Any?
    private weak var anchorButton: NSStatusBarButton?

    // Strictly preserved anchor coordinates from show(relativeTo:) so resizing (expand OR collapse)
    // NEVER drifts the panel's top edge away from the 6pt menu bar gap.
    private var anchorOriginX: CGFloat?
    private var anchorTopY: CGFloat?
    private var pendingPreferredHeight: CGFloat?
    private var resizeScheduled: Bool = false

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
        applyAppearance(appState.appearanceMode)
        applyTheme(appState.panelTheme)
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
        let appearance = mode.nsAppearance
        panel.appearance = appearance
        visualEffectView?.appearance = appearance
        hostingView?.appearance = appearance
        hostingView?.needsLayout = true
        hostingView?.needsDisplay = true
        visualEffectView?.needsDisplay = true
        panel.invalidateShadow()
    }

    /// Applies theme-specific panel chrome: updates the 9-part stretchable rounded `maskImage`,
    /// layer corner radii (20pt for `.liquidKinetic`, 16pt for `.classic` / `.tactileHardware`),
    /// and `NSVisualEffectView` material with zero square corner artifacts at any height.
    func applyTheme(_ theme: PanelTheme) {
        let radius = Self.cornerRadius(for: theme)
        let material = Self.visualEffectMaterial(for: theme)

        CATransaction.begin()
        CATransaction.setDisableActions(true)

        if let wrapper = panel?.contentView {
            applyRoundedTransparentLayer(to: wrapper, cornerRadius: radius)
        }
        if let blur = visualEffectView {
            blur.material = material
            blur.maskImage = Self.makeRoundedMaskImage(cornerRadius: radius)
            applyRoundedTransparentLayer(to: blur, cornerRadius: radius)
            blur.needsDisplay = true
        }
        if let host = hostingView {
            applyRoundedTransparentLayer(to: host, cornerRadius: radius)
            host.needsLayout = true
            host.needsDisplay = true
        }
        panel?.contentView?.layoutSubtreeIfNeeded()
        panel?.invalidateShadow()

        CATransaction.commit()
    }

    func close() {
        removeDismissMonitors()
        panel?.orderOut(nil)
        appState.setPanelVisible(false)
    }

    func refreshLocalization() {
        guard let panel else { return }
        hostingView?.needsLayout = true
        hostingView?.needsDisplay = true
        panel.contentView?.layoutSubtreeIfNeeded()
    }

    private func currentMaxPanelHeight(for screen: NSScreen?) -> CGFloat {
        let visibleHeight = Double((screen ?? anchorButton?.window?.screen ?? NSScreen.main)?.visibleFrame.height ?? 900)
        return CGFloat(
            FloatingPanelGeometry.maxPanelHeight(
                visibleScreenHeight: visibleHeight,
                absoluteMaxHeight: Double(Self.absoluteMaxPanelHeight),
                screenMargin: 80.0,
                minHeight: 360.0
            )
        )
    }

    private func ensurePanel() -> NonActivatingFloatingPanel {
        if let existing = panel {
            return existing
        }

        let initialRect = NSRect(x: 0, y: 0, width: Self.panelWidth, height: 500)
        // Borderless non-activating panel paired with a 9-part rounded-mask NSVisualEffectView:
        // - Zero 1px pure-black AppKit `.titled` outer border ring in Dark Mode
        // - Zero 32pt hidden titlebar contentLayoutRect inset
        // - Zero 4-corner square gray backdrop/shadow artifacts (WindowServer shadow follows maskImage alpha)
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
                self?.scheduleResize(preferredHeight: preferredHeight)
            }
        )

        let initialCornerRadius = Self.cornerRadius(for: appState.panelTheme)
        let host = NSHostingView(rootView: rootView)
        // Explicitly locked Phase 0 constraint: prevent NSHostingView auto-resizing feedback loops.
        host.sizingOptions = []
        host.safeAreaRegions = []
        host.translatesAutoresizingMaskIntoConstraints = false
        applyRoundedTransparentLayer(to: host, cornerRadius: initialCornerRadius)
        self.hostingView = host

        let container = makeVibrantRoundedContainer(
            frame: NSRect(origin: .zero, size: initialRect.size),
            hostingView: host,
            theme: appState.panelTheme
        )
        newPanel.contentView = container
        self.panel = newPanel
        return newPanel
    }

    private func applyRoundedTransparentLayer(to view: NSView, cornerRadius: CGFloat) {
        view.wantsLayer = true
        view.layer?.backgroundColor = NSColor.clear.cgColor
        view.layer?.cornerRadius = cornerRadius
        view.layer?.cornerCurve = .continuous
        view.layer?.masksToBounds = true
    }

    /// Creates a 9-part stretchable rounded mask image so `NSVisualEffectView`'s backdrop layer and
    /// WindowServer shadow follow the exact 16pt rounded rectangle at any dynamic height with zero square corners.
    private static func makeRoundedMaskImage(cornerRadius: CGFloat) -> NSImage {
        let edge = cornerRadius * 2.0 + 2.0
        let size = NSSize(width: edge, height: edge)
        let image = NSImage(size: size, flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: cornerRadius, yRadius: cornerRadius).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(
            top: cornerRadius,
            left: cornerRadius,
            bottom: cornerRadius,
            right: cornerRadius
        )
        image.resizingMode = .stretch
        return image
    }

    private func makeVibrantRoundedContainer(
        frame: NSRect,
        hostingView: NSView,
        theme: PanelTheme
    ) -> NSView {
        let radius = Self.cornerRadius(for: theme)
        let wrapper = NSView(frame: frame)
        wrapper.autoresizingMask = [.width, .height]
        applyRoundedTransparentLayer(to: wrapper, cornerRadius: radius)

        let blur = NSVisualEffectView(frame: wrapper.bounds)
        blur.translatesAutoresizingMaskIntoConstraints = false
        blur.material = Self.visualEffectMaterial(for: theme)
        blur.blendingMode = .behindWindow
        blur.state = .active
        blur.appearance = appState.appearanceMode.nsAppearance
        blur.maskImage = Self.makeRoundedMaskImage(cornerRadius: radius)
        applyRoundedTransparentLayer(to: blur, cornerRadius: radius)
        self.visualEffectView = blur

        hostingView.appearance = appState.appearanceMode.nsAppearance

        wrapper.addSubview(blur)
        blur.addSubview(hostingView)

        NSLayoutConstraint.activate([
            blur.leadingAnchor.constraint(equalTo: wrapper.leadingAnchor),
            blur.trailingAnchor.constraint(equalTo: wrapper.trailingAnchor),
            blur.topAnchor.constraint(equalTo: wrapper.topAnchor),
            blur.bottomAnchor.constraint(equalTo: wrapper.bottomAnchor),

            hostingView.leadingAnchor.constraint(equalTo: blur.leadingAnchor),
            hostingView.trailingAnchor.constraint(equalTo: blur.trailingAnchor),
            hostingView.topAnchor.constraint(equalTo: blur.topAnchor),
            hostingView.bottomAnchor.constraint(equalTo: blur.bottomAnchor),
        ])

        return wrapper
    }

    /// Coalesces SwiftUI geometry callbacks onto the next main-queue turn so `panel.setFrame` never
    /// re-enters `NSHostingView.layout()` mid-pass when expanding or collapsing outbound groups.
    private func scheduleResize(preferredHeight: CGFloat) {
        pendingPreferredHeight = preferredHeight
        guard !resizeScheduled else { return }
        resizeScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.resizeScheduled = false
            if let height = self.pendingPreferredHeight {
                self.resizePanelIfNeeded(preferredHeight: height)
            }
        }
    }

    private func resizePanelIfNeeded(preferredHeight: CGFloat) {
        guard let panel else { return }
        let maxH = currentMaxPanelHeight(for: panel.screen ?? anchorButton?.window?.screen)
        if abs(panelUIState.maxPanelHeight - maxH) > 1.0 {
            panelUIState.maxPanelHeight = maxH
        }

        let topY = anchorTopY ?? panel.frame.maxY
        let originX = anchorOriginX ?? panel.frame.origin.x
        let target = FloatingPanelGeometry.resizedFrame(
            originX: Double(originX),
            anchorTopY: Double(topY),
            width: Double(Self.panelWidth),
            preferredHeight: Double(preferredHeight),
            minHeight: Double(Self.minPanelHeight),
            maxHeight: Double(maxH)
        )
        let targetRect = NSRect(x: target.x, y: target.y, width: target.width, height: target.height)

        let heightDelta = abs(panel.frame.height - targetRect.height)
        let topDelta = abs(panel.frame.maxY - targetRect.maxY)
        guard heightDelta > 0.5 || topDelta > 0.5 else { return }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        panel.setFrame(targetRect, display: true)
        panel.contentView?.layoutSubtreeIfNeeded()
        panel.invalidateShadow()
        CATransaction.commit()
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
        var originX = buttonRectOnScreen.midX - width / 2.0
        originX = max(visibleFrame.minX + 8, min(originX, visibleFrame.maxX - width - 8))

        // Always maintain a crisp 6pt breathing gap below the true menu bar bottom edge and lock anchorTopY.
        let topY = CGFloat(
            FloatingPanelGeometry.anchorTopY(
                buttonMinY: Double(buttonRectOnScreen.minY),
                visibleFrameMaxY: Double(visibleFrame.maxY),
                menuBarGap: Double(Self.menuBarGap)
            )
        )
        self.anchorOriginX = originX
        self.anchorTopY = topY

        let preferredH = pendingPreferredHeight ?? panel.frame.height
        let target = FloatingPanelGeometry.resizedFrame(
            originX: Double(originX),
            anchorTopY: Double(topY),
            width: Double(width),
            preferredHeight: Double(preferredH),
            minHeight: Double(Self.minPanelHeight),
            maxHeight: Double(maxH)
        )
        let targetRect = NSRect(x: target.x, y: target.y, width: target.width, height: target.height)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        panel.setFrame(targetRect, display: true)
        panel.contentView?.layoutSubtreeIfNeeded()
        panel.invalidateShadow()
        CATransaction.commit()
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

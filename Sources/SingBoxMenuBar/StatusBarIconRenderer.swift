import AppKit
import SingBoxCore

enum StatusBarIconVisualState: Equatable {
    case running
    case stopped
    case disconnected
}

enum StatusBarIconRenderer {
    /// Generates a crisp 16x16 monochrome template NSImage with distinct silhouettes for each state:
    /// - running: solid precision hexagon with geometric core cutout
    /// - stopped: outlined hexagon with diagonal slash
    /// - disconnected: outlined hexagon with static exclamation indicator
    static func makeTemplateImage(for state: StatusBarIconVisualState) -> NSImage {
        let size = NSSize(width: 16, height: 16)
        let image = NSImage(size: size, flipped: false) { rect in
            NSColor.black.set()
            let center = NSPoint(x: rect.midX, y: rect.midY)

            switch state {
            case .running:
                let outer = hexagonPath(center: center, radius: 6.6)
                let inner = hexagonPath(center: center, radius: 2.7)
                outer.append(inner.reversed)
                outer.windingRule = .evenOdd
                outer.fill()

            case .stopped:
                let outline = hexagonPath(center: center, radius: 6.2)
                outline.lineWidth = 1.5
                outline.lineJoinStyle = .round
                outline.stroke()

                let slash = NSBezierPath()
                slash.move(to: NSPoint(x: 3.3, y: 3.3))
                slash.line(to: NSPoint(x: 12.7, y: 12.7))
                slash.lineWidth = 1.5
                slash.lineCapStyle = .round
                slash.stroke()

            case .disconnected:
                let outline = hexagonPath(center: center, radius: 6.2)
                outline.lineWidth = 1.45
                outline.lineJoinStyle = .round
                outline.stroke()

                // Exclamation stem
                let stem = NSBezierPath()
                stem.move(to: NSPoint(x: center.x, y: 11.1))
                stem.line(to: NSPoint(x: center.x, y: 7.4))
                stem.lineWidth = 1.65
                stem.lineCapStyle = .round
                stem.stroke()

                // Exclamation dot
                let dot = NSBezierPath(ovalIn: NSRect(x: center.x - 0.95, y: 4.5, width: 1.9, height: 1.9))
                dot.fill()
            }
            return true
        }
        image.isTemplate = true
        return image
    }

    private static func hexagonPath(center: NSPoint, radius: CGFloat) -> NSBezierPath {
        let path = NSBezierPath()
        for i in 0..<6 {
            let angle = (CGFloat(i) * 60.0 - 90.0) * .pi / 180.0
            let point = NSPoint(
                x: center.x + radius * cos(angle),
                y: center.y + radius * sin(angle)
            )
            if i == 0 {
                path.move(to: point)
            } else {
                path.line(to: point)
            }
        }
        path.close()
        return path
    }
}

/// Custom NSView inside NSStatusItem.button hosting:
/// - 16x16 monochrome template icon
/// - Optional subtle static blue update dot (4.5pt)
/// - Optional fixed-width 2-line monospaced uplink/downlink speed readout
final class StatusBarItemView: NSView {
    private let iconImageView = NSImageView()
    private let updateDotView = NSView()
    private let speedContainer = NSView()
    private let upLabel = NSTextField(labelWithString: "↑ 0B")
    private let downLabel = NSTextField(labelWithString: "↓ 0B")

    private var currentVisualState: StatusBarIconVisualState?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        setupSubviews()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setupSubviews() {
        iconImageView.imageScaling = .scaleNone
        iconImageView.frame = NSRect(x: 5, y: 3, width: 16, height: 16)
        addSubview(iconImageView)

        updateDotView.wantsLayer = true
        updateDotView.layer?.backgroundColor = NSColor.systemBlue.cgColor
        updateDotView.layer?.cornerRadius = 2.5
        updateDotView.layer?.borderWidth = 0.75
        updateDotView.layer?.borderColor = NSColor.windowBackgroundColor.withAlphaComponent(0.6).cgColor
        updateDotView.frame = NSRect(x: 17.5, y: 14.5, width: 5, height: 5)
        updateDotView.isHidden = true
        addSubview(updateDotView)

        let monoFont = NSFont.monospacedDigitSystemFont(ofSize: 9.0, weight: .medium)
        for label in [upLabel, downLabel] {
            label.font = monoFont
            label.alignment = .right
            label.lineBreakMode = .byClipping
            label.textColor = .labelColor
            label.drawsBackground = false
            label.isBezeled = false
            label.isEditable = false
            label.isSelectable = false
        }
        upLabel.frame = NSRect(x: 0, y: 10.5, width: 42, height: 10)
        downLabel.frame = NSRect(x: 0, y: 1.5, width: 42, height: 10)

        speedContainer.frame = NSRect(x: 23, y: 0, width: 44, height: 22)
        speedContainer.addSubview(upLabel)
        speedContainer.addSubview(downLabel)
        addSubview(speedContainer)
    }

    func update(
        connectionState: ConnectionState,
        speed: SmoothedSpeed,
        showSpeed: Bool,
        hideIdle: Bool,
        showUpdateDot: Bool
    ) -> CGFloat {
        let visualState: StatusBarIconVisualState
        switch connectionState {
        case .connected:
            visualState = .running
        case .stopped:
            visualState = .stopped
        case .connecting, .disconnected:
            visualState = .disconnected
        }

        if currentVisualState != visualState {
            currentVisualState = visualState
            iconImageView.image = StatusBarIconRenderer.makeTemplateImage(for: visualState)
        }

        updateDotView.isHidden = !showUpdateDot

        let displaySpeed = showSpeed && connectionState.isConnected && !(hideIdle && speed.isIdle)
        speedContainer.isHidden = !displaySpeed

        if displaySpeed {
            upLabel.stringValue = "↑ \(SpeedSmoother.formatMenuBarRate(speed.uplinkBytesPerSecond))"
            downLabel.stringValue = "↓ \(SpeedSmoother.formatMenuBarRate(speed.downlinkBytesPerSecond))"
            frame = NSRect(x: 0, y: 0, width: 70, height: 22)
            return 70
        } else {
            frame = NSRect(x: 0, y: 0, width: 26, height: 22)
            return 26
        }
    }
}

import AppKit
import SingBoxCore

enum StatusBarIconVisualState: Equatable, Hashable {
    case running
    case stopped
    case disconnected
}

/// Immutable value snapshot representing everything visually rendered in the menu bar button.
/// Used by `StatusBarController` to skip redundant `NSStatusBarButton` redraws & replicant snapshots.
struct StatusBarRenderSnapshot: Equatable, Hashable {
    let visualState: StatusBarIconVisualState
    let showUpdateDot: Bool
    let upText: String?
    let downText: String?

    var displaysSpeed: Bool {
        upText != nil && downText != nil
    }

    static func make(
        connectionState: ConnectionState,
        speed: SmoothedSpeed,
        showSpeed: Bool,
        hideIdle: Bool,
        showUpdateDot: Bool
    ) -> StatusBarRenderSnapshot {
        let visualState: StatusBarIconVisualState
        switch connectionState {
        case .connected:
            visualState = .running
        case .stopped:
            visualState = .stopped
        case .connecting, .disconnected:
            visualState = .disconnected
        }

        let displaySpeed = showSpeed && connectionState.isConnected && !(hideIdle && speed.isIdle)
        return StatusBarRenderSnapshot(
            visualState: visualState,
            showUpdateDot: showUpdateDot,
            upText: displaySpeed ? "↑ \(SpeedSmoother.formatMenuBarRate(speed.uplinkBytesPerSecond))" : nil,
            downText: displaySpeed ? "↓ \(SpeedSmoother.formatMenuBarRate(speed.downlinkBytesPerSecond))" : nil
        )
    }
}

@MainActor
enum StatusBarIconRenderer {
    private static var iconOnlyCache: [StatusBarRenderSnapshot: NSImage] = [:]

    private static let speedFont = NSFont.monospacedDigitSystemFont(ofSize: 9.0, weight: .medium)
    private static let speedParagraphStyle: NSParagraphStyle = {
        let style = NSMutableParagraphStyle()
        style.alignment = .right
        style.lineBreakMode = .byClipping
        return style
    }()

    /// Renders the menu bar icon (plus optional static blue update dot and compact 2-line speed readout)
    /// into a single `NSImage` for `NSStatusBarButton.image`, avoiding custom layer-backed subviews
    /// that trigger macOS multi-display replicant redraw loops.
    static func makeStatusBarImage(for snapshot: StatusBarRenderSnapshot) -> NSImage {
        if !snapshot.displaysSpeed, let cached = iconOnlyCache[snapshot] {
            return cached
        }

        let size = snapshot.displaysSpeed ? NSSize(width: 66, height: 22) : NSSize(width: 22, height: 22)
        let usesTemplate = !snapshot.showUpdateDot

        let image = NSImage(size: size, flipped: false) { _ in
            let foregroundColor: NSColor = usesTemplate ? .black : .labelColor
            let iconOriginX: CGFloat = snapshot.displaysSpeed ? 2.0 : 3.0
            let iconRect = NSRect(x: iconOriginX, y: 3.0, width: 16.0, height: 16.0)

            drawHexagonIcon(state: snapshot.visualState, in: iconRect, color: foregroundColor)

            if snapshot.showUpdateDot {
                let dotRect = NSRect(x: iconOriginX + 12.2, y: 14.5, width: 4.5, height: 4.5)
                NSColor.systemBlue.setFill()
                NSBezierPath(ovalIn: dotRect).fill()
            }

            if let upText = snapshot.upText, let downText = snapshot.downText {
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: speedFont,
                    .foregroundColor: foregroundColor,
                    .paragraphStyle: speedParagraphStyle
                ]
                let upRect = NSRect(x: 20.0, y: 11.2, width: 44.0, height: 10.5)
                let downRect = NSRect(x: 20.0, y: 1.2, width: 44.0, height: 10.5)
                (upText as NSString).draw(in: upRect, withAttributes: attrs)
                (downText as NSString).draw(in: downRect, withAttributes: attrs)
            }

            return true
        }
        image.isTemplate = usesTemplate

        if !snapshot.displaysSpeed {
            iconOnlyCache[snapshot] = image
        }
        return image
    }

    private static func drawHexagonIcon(state: StatusBarIconVisualState, in rect: NSRect, color: NSColor) {
        color.set()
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
            slash.move(to: NSPoint(x: rect.minX + 3.3, y: rect.minY + 3.3))
            slash.line(to: NSPoint(x: rect.minX + 12.7, y: rect.minY + 12.7))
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
            stem.move(to: NSPoint(x: center.x, y: rect.minY + 11.1))
            stem.line(to: NSPoint(x: center.x, y: rect.minY + 7.4))
            stem.lineWidth = 1.65
            stem.lineCapStyle = .round
            stem.stroke()

            // Exclamation dot
            let dot = NSBezierPath(ovalIn: NSRect(x: center.x - 0.95, y: rect.minY + 4.5, width: 1.9, height: 1.9))
            dot.fill()
        }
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

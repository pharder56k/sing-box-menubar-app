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
    let speedDisplay: StatusBarSpeedDisplay

    var displaysSpeed: Bool {
        speedDisplay.showsSpeedColumns
    }

    static func make(
        connectionState: ConnectionState,
        speed: SmoothedSpeed,
        showSpeed: Bool,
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

        let speedDisplay = StatusBarSpeedFormatting.make(
            connectionState: connectionState,
            speed: speed,
            showSpeed: showSpeed
        )
        return StatusBarRenderSnapshot(
            visualState: visualState,
            showUpdateDot: showUpdateDot,
            speedDisplay: speedDisplay
        )
    }
}

@MainActor
enum StatusBarIconRenderer {
    private static var staticCache: [StatusBarRenderSnapshot: NSImage] = [:]

    private static let arrowFont = NSFont.systemFont(ofSize: 8.5, weight: .semibold)
    private static let speedFont = NSFont.monospacedDigitSystemFont(ofSize: 9.0, weight: .medium)

    private static let arrowParagraphStyle: NSParagraphStyle = {
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        style.lineBreakMode = .byClipping
        return style
    }()

    private static let valueParagraphStyle: NSParagraphStyle = {
        let style = NSMutableParagraphStyle()
        style.alignment = .right
        style.lineBreakMode = .byClipping
        return style
    }()

    /// Renders the approved 18x18pt Concept 4 Twin Wing S (瑞士双翼) menu bar icon
    /// plus optional static blue update dot and locked-width two-column speed readout into a single `NSImage`
    /// for `NSStatusBarButton.image`, avoiding custom layer-backed subviews that trigger replicant loops.
    static func makeStatusBarImage(for snapshot: StatusBarRenderSnapshot) -> NSImage {
        let isCacheable = !snapshot.displaysSpeed || snapshot.speedDisplay.isDisconnectedPlaceholder
        if isCacheable, let cached = staticCache[snapshot] {
            return cached
        }

        let size = NSSize(width: snapshot.speedDisplay.fixedImageWidth, height: 22.0)
        let usesTemplate = !snapshot.showUpdateDot

        let image = NSImage(size: size, flipped: false) { _ in
            let foregroundColor: NSColor = usesTemplate ? .black : .labelColor
            let iconRect = NSRect(x: 2.0, y: 2.0, width: 18.0, height: 18.0)

            drawTwinWingIcon(state: snapshot.visualState, in: iconRect, color: foregroundColor)

            if snapshot.showUpdateDot {
                // Static systemBlue (#3B82F6) dot at SVG (15.0, 3.2), radius 2.1
                let center = svgPoint(15.0, 3.2, in: iconRect)
                let radius: CGFloat = 2.1
                let dotRect = NSRect(
                    x: center.x - radius,
                    y: center.y - radius,
                    width: radius * 2.0,
                    height: radius * 2.0
                )
                NSColor.systemBlue.setFill()
                NSBezierPath(ovalIn: dotRect).fill()
            }

            let speed = snapshot.speedDisplay
            if speed.showsSpeedColumns, let upValue = speed.upValueText, let downValue = speed.downValueText {
                // Column 1 (fixed X = 23.0, width = 7.0): strictly aligned ↑ and ↓ arrows that never shift horizontally.
                let upArrowAlpha: CGFloat = speed.isDisconnectedPlaceholder ? 0.45 : (speed.isUpMuted ? 0.55 : 0.85)
                let downArrowAlpha: CGFloat = speed.isDisconnectedPlaceholder ? 0.45 : (speed.isDownMuted ? 0.55 : 0.85)

                let upArrowAttrs: [NSAttributedString.Key: Any] = [
                    .font: arrowFont,
                    .foregroundColor: foregroundColor.withAlphaComponent(upArrowAlpha),
                    .paragraphStyle: arrowParagraphStyle
                ]
                let downArrowAttrs: [NSAttributedString.Key: Any] = [
                    .font: arrowFont,
                    .foregroundColor: foregroundColor.withAlphaComponent(downArrowAlpha),
                    .paragraphStyle: arrowParagraphStyle
                ]

                let upArrowRect = NSRect(x: 23.0, y: 11.4, width: 7.0, height: 10.5)
                let downArrowRect = NSRect(x: 23.0, y: 1.4, width: 7.0, height: 10.5)
                ("↑" as NSString).draw(in: upArrowRect, withAttributes: upArrowAttrs)
                ("↓" as NSString).draw(in: downArrowRect, withAttributes: downArrowAttrs)

                // Column 2 (fixed X = 30.0, width = 40.0): right-aligned pure value + unit only (monospacedDigit).
                let upValueAlpha: CGFloat = speed.isUpMuted ? 0.58 : 1.0
                let downValueAlpha: CGFloat = speed.isDownMuted ? 0.58 : 1.0

                let upValueAttrs: [NSAttributedString.Key: Any] = [
                    .font: speedFont,
                    .foregroundColor: foregroundColor.withAlphaComponent(upValueAlpha),
                    .paragraphStyle: valueParagraphStyle
                ]
                let downValueAttrs: [NSAttributedString.Key: Any] = [
                    .font: speedFont,
                    .foregroundColor: foregroundColor.withAlphaComponent(downValueAlpha),
                    .paragraphStyle: valueParagraphStyle
                ]

                let upValueRect = NSRect(x: 30.0, y: 11.2, width: 40.0, height: 10.5)
                let downValueRect = NSRect(x: 30.0, y: 1.2, width: 40.0, height: 10.5)
                (upValue as NSString).draw(in: upValueRect, withAttributes: upValueAttrs)
                (downValue as NSString).draw(in: downValueRect, withAttributes: downValueAttrs)
            }

            return true
        }
        image.isTemplate = usesTemplate

        if isCacheable {
            staticCache[snapshot] = image
        }
        return image
    }

    /// Converts 18x18 top-left SVG coordinates to bottom-left AppKit drawing coordinates.
    private static func svgPoint(_ x: CGFloat, _ y: CGFloat, in rect: NSRect) -> NSPoint {
        NSPoint(x: rect.minX + x, y: rect.minY + (18.0 - y))
    }

    private static func drawTwinWingIcon(state: StatusBarIconVisualState, in rect: NSRect, color: NSColor) {
        switch state {
        case .running:
            color.setFill()
            let upper = roundedPolygonPath([
                svgPoint(4.8, 4.0, in: rect),
                svgPoint(14.8, 4.0, in: rect),
                svgPoint(12.8, 7.8, in: rect),
                svgPoint(2.8, 7.8, in: rect),
            ], radius: 0.8)
            upper.fill()

            let lower = roundedPolygonPath([
                svgPoint(5.2, 10.2, in: rect),
                svgPoint(15.2, 10.2, in: rect),
                svgPoint(13.2, 14.0, in: rect),
                svgPoint(3.2, 14.0, in: rect),
            ], radius: 0.8)
            lower.fill()

        case .stopped:
            // Hollow outlined Twin Wing S (1.35pt stroke, 0.48 alpha), inset ~0.3pt
            color.withAlphaComponent(0.48).setStroke()
            let upper = roundedPolygonPath([
                svgPoint(5.05, 4.3, in: rect),
                svgPoint(14.45, 4.3, in: rect),
                svgPoint(12.55, 7.5, in: rect),
                svgPoint(3.15, 7.5, in: rect),
            ], radius: 0.65)
            upper.lineWidth = 1.35
            upper.lineJoinStyle = .round
            upper.stroke()

            let lower = roundedPolygonPath([
                svgPoint(5.45, 10.5, in: rect),
                svgPoint(14.85, 10.5, in: rect),
                svgPoint(12.95, 13.7, in: rect),
                svgPoint(3.55, 13.7, in: rect),
            ], radius: 0.65)
            lower.lineWidth = 1.35
            lower.lineJoinStyle = .round
            lower.stroke()

        case .disconnected:
            // Dimmed Twin Wing S (0.55 alpha) with shortened lower wing + crisp bottom-right dot
            color.withAlphaComponent(0.55).setFill()
            let upper = roundedPolygonPath([
                svgPoint(4.8, 4.0, in: rect),
                svgPoint(14.8, 4.0, in: rect),
                svgPoint(12.8, 7.8, in: rect),
                svgPoint(2.8, 7.8, in: rect),
            ], radius: 0.8)
            upper.fill()

            let shortenedLower = roundedPolygonPath([
                svgPoint(5.2, 10.2, in: rect),
                svgPoint(10.5, 10.2, in: rect),
                svgPoint(9.2, 14.0, in: rect),
                svgPoint(3.2, 14.0, in: rect),
            ], radius: 0.8)
            shortenedLower.fill()

            // Crisp solid status dot at SVG (14.2, 12.2), radius 2.2
            color.setFill()
            let dotCenter = svgPoint(14.2, 12.2, in: rect)
            let radius: CGFloat = 2.2
            let dotRect = NSRect(
                x: dotCenter.x - radius,
                y: dotCenter.y - radius,
                width: radius * 2.0,
                height: radius * 2.0
            )
            NSBezierPath(ovalIn: dotRect).fill()
        }
    }

    private static func roundedPolygonPath(_ points: [NSPoint], radius: CGFloat) -> NSBezierPath {
        let path = NSBezierPath()
        guard points.count >= 3 else { return path }

        let last = points[points.count - 1]
        let first = points[0]
        let startMid = NSPoint(x: (last.x + first.x) * 0.5, y: (last.y + first.y) * 0.5)
        path.move(to: startMid)

        for i in 0..<points.count {
            let current = points[i]
            let next = points[(i + 1) % points.count]
            path.appendArc(from: current, to: next, radius: radius)
        }
        path.close()
        return path
    }
}

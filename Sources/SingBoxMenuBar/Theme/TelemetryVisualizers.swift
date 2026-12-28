import Combine
import SingBoxCore
import SwiftUI

@MainActor
private final class ChartHoverState: ObservableObject {
    @Published var hoverX: CGFloat?
}

// MARK: - Shared Fritsch-Carlson Monotone Cubic Hermite Spline

private enum MonotoneCubicSpline {
    /// Builds a smooth, zero-overshoot monotone cubic Hermite curve through `points`,
    /// clamped vertically within `[minY, maxY]`.
    static func path(from points: [CGPoint], minY: CGFloat, maxY: CGFloat) -> Path {
        var path = Path()
        guard let first = points.first else { return path }
        path.move(to: first)
        guard points.count >= 2 else { return path }
        if points.count == 2 {
            path.addLine(to: points[1])
            return path
        }

        let n = points.count
        var dx = [CGFloat](repeating: 0, count: n - 1)
        var dy = [CGFloat](repeating: 0, count: n - 1)
        var slopes = [CGFloat](repeating: 0, count: n - 1)

        for i in 0..<(n - 1) {
            dx[i] = max(0.001, points[i + 1].x - points[i].x)
            dy[i] = points[i + 1].y - points[i].y
            slopes[i] = dy[i] / dx[i]
        }

        var tangents = [CGFloat](repeating: 0, count: n)
        tangents[0] = slopes[0]
        tangents[n - 1] = slopes[n - 2]
        for i in 1..<(n - 1) {
            if slopes[i - 1] * slopes[i] <= 0 {
                tangents[i] = 0
            } else {
                tangents[i] = (slopes[i - 1] + slopes[i]) * 0.5
            }
        }

        // Fritsch-Carlson tangent limiting prevents vertical overshoot near flat runs
        for i in 0..<(n - 1) {
            if abs(slopes[i]) < 0.0001 {
                tangents[i] = 0
                tangents[i + 1] = 0
            } else {
                let a = tangents[i] / slopes[i]
                let b = tangents[i + 1] / slopes[i]
                let mag = hypot(a, b)
                if mag > 3.0 {
                    let scale = 3.0 / mag
                    tangents[i] = scale * a * slopes[i]
                    tangents[i + 1] = scale * b * slopes[i]
                }
            }
        }

        for i in 0..<(n - 1) {
            let p0 = points[i]
            let p1 = points[i + 1]
            let h = dx[i]
            let c1y = min(maxY, max(minY, p0.y + tangents[i] * h / 3.0))
            let c2y = min(maxY, max(minY, p1.y - tangents[i + 1] * h / 3.0))
            let c1 = CGPoint(x: p0.x + h / 3.0, y: c1y)
            let c2 = CGPoint(x: p1.x - h / 3.0, y: c2y)
            path.addCurve(to: p1, control1: c1, control2: c2)
        }
        return path
    }
}

// MARK: - 1. Optical Fiber Ribbon Visualizer

/// Non-observable main-actor single-phase integrator so throughput changes smoothly
/// adjust the breathing cadence with zero phase jumps and zero extra SwiftUI invalidations.
@MainActor
private final class OpticalFiberPhaseBox: ObservableObject {
    var cyclePhase: Double = 0.0
    var lastTimestamp: TimeInterval?

    func advance(to now: TimeInterval, periodSeconds: Double) -> Double {
        if let prev = lastTimestamp {
            let dt = min(max(now - prev, 0.0), 0.1)
            let safePeriod = max(0.5, periodSeconds)
            cyclePhase = (cyclePhase + dt / safePeriod).truncatingRemainder(dividingBy: 1.0)
        }
        lastTimestamp = now
        return cyclePhase
    }

    func resetClock() {
        lastTimestamp = nil
    }
}

/// Trough-less floating translucent optical filament with a single centered Cyan-to-Indigo
/// breathing light wave whose cadence scales gently with live throughput and rests cleanly between sweeps.
/// 0% Idle Energy Rule: `TimelineView` pauses whenever `!isActive || accessibilityReduceMotion`.
struct OpticalFiberRibbonView: View {
    let downlinkBytesPerSecond: Double
    let uplinkBytesPerSecond: Double
    let isActive: Bool
    let tokens: PanelThemeTokens
    var height: CGFloat = 9
    var isSubtle: Bool = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @StateObject private var phaseBox = OpticalFiberPhaseBox()

    init(
        downlinkBytesPerSecond: Double,
        uplinkBytesPerSecond: Double = 0,
        isActive: Bool,
        tokens: PanelThemeTokens,
        height: CGFloat = 9,
        isSubtle: Bool = false
    ) {
        self.downlinkBytesPerSecond = max(0, downlinkBytesPerSecond)
        self.uplinkBytesPerSecond = max(0, uplinkBytesPerSecond)
        self.isActive = isActive
        self.tokens = tokens
        self.height = height
        self.isSubtle = isSubtle
    }

    private var shouldAnimate: Bool {
        isActive && !reduceMotion
    }

    var body: some View {
        let intensity = OpticalRibbonRhythm.normalizedIntensity(
            downlinkBytesPerSecond: downlinkBytesPerSecond,
            uplinkBytesPerSecond: uplinkBytesPerSecond
        )
        let periodSeconds = OpticalRibbonRhythm.cyclePeriodSeconds(
            intensity: intensity,
            isSubtle: isSubtle
        )
        let subtleScale = isSubtle ? 0.70 : 1.0

        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !shouldAnimate)) { context in
            let cyclePhase: Double = shouldAnimate
                ? phaseBox.advance(
                    to: context.date.timeIntervalSinceReferenceDate,
                    periodSeconds: periodSeconds
                )
                : phaseBox.cyclePhase

            Canvas { ctx, size in
                guard size.width > 4, size.height > 2 else { return }
                let midY = size.height * 0.5

                // Trough-less 1pt refractive micro-filament fading strictly to 0.0 at both ends
                let baseAlpha: Double = {
                    if isActive {
                        return (tokens.isDark ? 0.17 : 0.14) * subtleScale
                    } else {
                        return 0.06 * subtleScale
                    }
                }()
                let baseGrad = Gradient(stops: [
                    .init(color: tokens.downloadAccent.opacity(0.0), location: 0.0),
                    .init(color: tokens.downloadAccent.opacity(baseAlpha), location: 0.28),
                    .init(color: tokens.uploadAccent.opacity(baseAlpha * 0.92), location: 0.72),
                    .init(color: tokens.uploadAccent.opacity(0.0), location: 1.0)
                ])
                var centerLine = Path()
                centerLine.move(to: CGPoint(x: 0, y: midY))
                centerLine.addLine(to: CGPoint(x: size.width, y: midY))
                ctx.stroke(
                    centerLine,
                    with: .linearGradient(
                        baseGrad,
                        startPoint: CGPoint(x: 0, y: midY),
                        endPoint: CGPoint(x: size.width, y: midY)
                    ),
                    style: StrokeStyle(lineWidth: 1.0, lineCap: .round)
                )

                guard isActive else { return }

                // Soft trough-less tapered static filament when reduceMotion is active
                if reduceMotion {
                    let staticStrength = (0.42 + intensity * 0.26) * subtleScale
                    let haloGrad = Gradient(stops: [
                        .init(color: tokens.downloadAccent.opacity(0.0), location: 0.0),
                        .init(color: tokens.downloadAccent.opacity(staticStrength * 0.42), location: 0.30),
                        .init(color: Color.white.opacity(tokens.isDark ? staticStrength * 0.32 : staticStrength * 0.22), location: 0.50),
                        .init(color: tokens.uploadAccent.opacity(staticStrength * 0.38), location: 0.70),
                        .init(color: tokens.uploadAccent.opacity(0.0), location: 1.0)
                    ])
                    ctx.stroke(
                        centerLine,
                        with: .linearGradient(
                            haloGrad,
                            startPoint: CGPoint(x: 0, y: midY),
                            endPoint: CGPoint(x: size.width, y: midY)
                        ),
                        style: StrokeStyle(lineWidth: max(2.2, size.height * 0.62), lineCap: .round)
                    )
                    let filamentGrad = Gradient(stops: [
                        .init(color: tokens.downloadAccent.opacity(0.0), location: 0.0),
                        .init(color: tokens.downloadAccent.opacity(staticStrength * 0.78), location: 0.32),
                        .init(color: Color.white.opacity(tokens.isDark ? staticStrength * 0.65 : staticStrength * 0.48), location: 0.50),
                        .init(color: tokens.uploadAccent.opacity(staticStrength * 0.72), location: 0.68),
                        .init(color: tokens.uploadAccent.opacity(0.0), location: 1.0)
                    ])
                    ctx.stroke(
                        centerLine,
                        with: .linearGradient(
                            filamentGrad,
                            startPoint: CGPoint(x: 0, y: midY),
                            endPoint: CGPoint(x: size.width, y: midY)
                        ),
                        style: StrokeStyle(lineWidth: 1.25, lineCap: .round)
                    )
                    return
                }

                let frame = OpticalRibbonRhythm.evaluate(cyclePhase: cyclePhase)
                guard frame.envelopeAlpha > 0.001 else { return }

                let beamLength = size.width * CGFloat(0.36 + intensity * 0.14)
                let centerX = -beamLength * 0.25 + CGFloat(frame.normalizedPosition) * (size.width + beamLength * 0.5)
                let baseBeamAlpha = ((tokens.isDark ? 0.62 : 0.50) + intensity * 0.28) * frame.envelopeAlpha * subtleScale

                drawSingleWaveBeam(
                    in: &ctx,
                    centerX: centerX,
                    midY: midY,
                    length: beamLength,
                    trackHeight: size.height,
                    alpha: baseBeamAlpha
                )
            }
            .frame(height: height)
            .onChange(of: shouldAnimate) { _, animating in
                if !animating {
                    phaseBox.resetClock()
                }
            }
        }
    }

    private func drawSingleWaveBeam(
        in ctx: inout GraphicsContext,
        centerX: CGFloat,
        midY: CGFloat,
        length: CGFloat,
        trackHeight: CGFloat,
        alpha: Double
    ) {
        let startX = centerX - length * 0.5
        let endX = centerX + length * 0.5
        let outerHeight = max(2.2, trackHeight * 0.78)
        let coreHeight = max(1.2, trackHeight * 0.36)

        let outerRect = CGRect(
            x: startX,
            y: midY - outerHeight * 0.5,
            width: length,
            height: outerHeight
        )
        let coreRect = CGRect(
            x: startX + length * 0.18,
            y: midY - coreHeight * 0.5,
            width: length * 0.64,
            height: coreHeight
        )

        // Single fused gradient: transparent -> soft Cyan -> crystalline micro-core -> soft Indigo -> transparent
        let outerGrad = Gradient(stops: [
            .init(color: tokens.downloadAccent.opacity(0.0), location: 0.0),
            .init(color: tokens.downloadAccent.opacity(alpha * 0.52), location: 0.28),
            .init(color: Color.white.opacity(tokens.isDark ? alpha * 0.46 : alpha * 0.34), location: 0.50),
            .init(color: tokens.uploadAccent.opacity(alpha * 0.50), location: 0.72),
            .init(color: tokens.uploadAccent.opacity(0.0), location: 1.0)
        ])
        ctx.fill(
            Path(roundedRect: outerRect, cornerRadius: outerHeight * 0.5),
            with: .linearGradient(
                outerGrad,
                startPoint: CGPoint(x: startX, y: midY),
                endPoint: CGPoint(x: endX, y: midY)
            )
        )

        let coreGrad = Gradient(stops: [
            .init(color: tokens.downloadAccent.opacity(0.0), location: 0.0),
            .init(color: tokens.downloadAccent.opacity(alpha * 0.48), location: 0.32),
            .init(color: Color.white.opacity(tokens.isDark ? alpha * 0.85 : alpha * 0.62), location: 0.50),
            .init(color: tokens.uploadAccent.opacity(alpha * 0.42), location: 0.68),
            .init(color: tokens.uploadAccent.opacity(0.0), location: 1.0)
        ])
        ctx.fill(
            Path(roundedRect: coreRect, cornerRadius: coreHeight * 0.5),
            with: .linearGradient(
                coreGrad,
                startPoint: CGPoint(x: coreRect.minX, y: midY),
                endPoint: CGPoint(x: coreRect.maxX, y: midY)
            )
        )
    }
}

// MARK: - 2. Luminous Sparkline View (Fritsch-Carlson + Live Playhead + Hover Crosshair)

/// Upgraded dual-channel monotone cubic Hermite sparkline featuring:
/// - Smooth Fritsch-Carlson curves + translucent area wash + 50% dashed midline
/// - Pulsing live playhead dot at the right tip (paused when `!isActive || reduceMotion`)
/// - Pointer hover vertical crosshair + snapped curve dots + floating rate readout pill (`↓ ... · ↑ ...`)
struct LuminousSparklineView: View {
    let samples: [SpeedSample]
    let maxSlots: Int
    let isActive: Bool
    let tokens: PanelThemeTokens

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @StateObject private var hoverState = ChartHoverState()

    init(
        samples: [SpeedSample],
        maxSlots: Int = 42,
        isActive: Bool,
        tokens: PanelThemeTokens
    ) {
        self.samples = samples
        self.maxSlots = max(2, maxSlots)
        self.isActive = isActive
        self.tokens = tokens
    }

    private var shouldPulsePlayhead: Bool {
        isActive && !reduceMotion && hoverState.hoverX == nil && samples.count >= 2
    }

    private var visibleSamples: [SpeedSample] {
        samples.count > maxSlots ? Array(samples.suffix(maxSlots)) : samples
    }

    private var maxRate: Double {
        let rawMax = visibleSamples.reduce(0.0) { acc, item in
            max(acc, max(item.downlinkBytesPerSecond, item.uplinkBytesPerSecond))
        }
        return max(1024.0, rawMax * 1.12)
    }

    var body: some View {
        GeometryReader { proxy in
            let chartWidth = max(1, proxy.size.width)
            let hovered = hoveredSelection(for: hoverState.hoverX, in: chartWidth)

            ZStack(alignment: .topLeading) {
                TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !shouldPulsePlayhead)) { context in
                    let pulsePhase: Double = shouldPulsePlayhead
                        ? (context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.8) / 1.8)
                        : 0.0

                    Canvas { ctx, size in
                        drawSparkline(
                            in: &ctx,
                            size: size,
                            pulsePhase: pulsePhase,
                            hoveredIndex: hovered?.index
                        )
                    }
                }

                if let hovered {
                    hoverReadoutPill(sample: hovered.sample)
                        .position(
                            x: clampedPillCenterX(targetX: hovered.x, totalWidth: chartWidth),
                            y: 12
                        )
                        .allowsHitTesting(false)
                }
            }
            .contentShape(Rectangle())
            .onContinuousHover(coordinateSpace: .local) { phase in
                switch phase {
                case .active(let location):
                    hoverState.hoverX = location.x
                case .ended:
                    hoverState.hoverX = nil
                }
            }
        }
    }

    private struct HoveredSample {
        let index: Int
        let x: CGFloat
        let sample: SpeedSample
    }

    private func hoveredSelection(for pointerX: CGFloat?, in width: CGFloat) -> HoveredSample? {
        guard let pointerX, !visibleSamples.isEmpty else { return nil }
        let slotCount = max(2, maxSlots)
        let stepX = width / CGFloat(slotCount - 1)
        let startSlot = slotCount - visibleSamples.count
        let rawSlot = Int((pointerX / max(stepX, 0.001)).rounded())
        let index = min(max(rawSlot - startSlot, 0), visibleSamples.count - 1)
        let snappedX = CGFloat(startSlot + index) * stepX
        return HoveredSample(index: index, x: snappedX, sample: visibleSamples[index])
    }

    private func clampedPillCenterX(targetX: CGFloat, totalWidth: CGFloat) -> CGFloat {
        let halfPill: CGFloat = 78
        if totalWidth <= halfPill * 2 {
            return totalWidth * 0.5
        }
        return min(max(targetX, halfPill + 4), totalWidth - halfPill - 4)
    }

    private func hoverReadoutPill(sample: SpeedSample) -> some View {
        HStack(spacing: 5) {
            Text("↓ \(SpeedSmoother.formatPanelRate(sample.downlinkBytesPerSecond))")
                .foregroundStyle(tokens.downloadAccent)
            Text("·")
                .foregroundStyle(tokens.toastForeground.opacity(0.45))
            Text("↑ \(SpeedSmoother.formatPanelRate(sample.uplinkBytesPerSecond))")
                .foregroundStyle(tokens.uploadAccent)
        }
        .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
        .monospacedDigit()
        .lineLimit(1)
        .fixedSize(horizontal: true, vertical: false)
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(tokens.toastBackground, in: Capsule(style: .continuous))
        .overlay(
            Capsule(style: .continuous)
                .strokeBorder(tokens.toastBorder, lineWidth: 0.65)
        )
        .shadow(color: Color.black.opacity(tokens.isDark ? 0.38 : 0.16), radius: 5, x: 0, y: 2)
    }

    private func drawSparkline(
        in ctx: inout GraphicsContext,
        size: CGSize,
        pulsePhase: Double,
        hoveredIndex: Int?
    ) {
        let insetY: CGFloat = 5
        let plotW = max(1, size.width)
        let plotH = max(1, size.height - insetY * 2)
        let bottomY = insetY + plotH

        // Subtle 50% dashed midline
        var midLine = Path()
        midLine.move(to: CGPoint(x: 0, y: insetY + plotH * 0.5))
        midLine.addLine(to: CGPoint(x: plotW, y: insetY + plotH * 0.5))
        ctx.stroke(
            midLine,
            with: .color(tokens.primaryText.opacity(tokens.isDark ? 0.10 : 0.075)),
            style: StrokeStyle(lineWidth: 0.5, dash: [2.5, 3])
        )

        // Crisp bottom baseline hairline
        var baseLine = Path()
        baseLine.move(to: CGPoint(x: 0, y: bottomY))
        baseLine.addLine(to: CGPoint(x: plotW, y: bottomY))
        ctx.stroke(
            baseLine,
            with: .color(tokens.primaryText.opacity(tokens.isDark ? 0.14 : 0.10)),
            style: StrokeStyle(lineWidth: 0.5)
        )

        guard visibleSamples.count >= 2 else { return }

        let slotCount = max(2, maxSlots)
        let stepX = plotW / CGFloat(slotCount - 1)
        let startSlot = slotCount - visibleSamples.count
        let scaleMax = maxRate

        func buildPoints(_ extractor: (SpeedSample) -> Double) -> [CGPoint] {
            visibleSamples.enumerated().map { idx, sample in
                let x = CGFloat(startSlot + idx) * stepX
                let norm = min(1.0, max(0.0, extractor(sample) / scaleMax))
                let y = bottomY - CGFloat(norm) * plotH
                return CGPoint(x: x, y: y)
            }
        }

        let downPts = buildPoints(\.downlinkBytesPerSecond)
        let upPts = buildPoints(\.uplinkBytesPerSecond)

        let downLine = MonotoneCubicSpline.path(from: downPts, minY: insetY, maxY: bottomY)
        let upLine = MonotoneCubicSpline.path(from: upPts, minY: insetY, maxY: bottomY)

        // Area wash beneath downlink curve
        if let firstX = downPts.first?.x, let lastX = downPts.last?.x {
            var downFill = downLine
            downFill.addLine(to: CGPoint(x: lastX, y: bottomY))
            downFill.addLine(to: CGPoint(x: firstX, y: bottomY))
            downFill.closeSubpath()

            ctx.fill(
                downFill,
                with: .linearGradient(
                    Gradient(colors: [
                        tokens.downloadAccent.opacity(tokens.isLiquid ? 0.30 : 0.24),
                        tokens.downloadAccent.opacity(0.01)
                    ]),
                    startPoint: CGPoint(x: 0, y: insetY),
                    endPoint: CGPoint(x: 0, y: bottomY)
                )
            )
        }

        // Soft luminous under-glow in Liquid Kinetic mode
        if tokens.isLiquid {
            ctx.stroke(
                downLine,
                with: .color(tokens.downloadAccent.opacity(tokens.isDark ? 0.30 : 0.22)),
                style: StrokeStyle(lineWidth: 4.5, lineCap: .round, lineJoin: .round)
            )
        }

        // Primary downlink stroke
        ctx.stroke(
            downLine,
            with: .color(tokens.downloadAccent),
            style: StrokeStyle(lineWidth: 1.75, lineCap: .round, lineJoin: .round)
        )

        // Secondary uplink stroke
        ctx.stroke(
            upLine,
            with: .color(tokens.uploadAccent.opacity(0.88)),
            style: StrokeStyle(lineWidth: 1.25, lineCap: .round, lineJoin: .round)
        )

        // Pointer hover crosshair + snapped curve dots
        if let hoveredIndex, hoveredIndex < downPts.count, hoveredIndex < upPts.count {
            let dp = downPts[hoveredIndex]
            let up = upPts[hoveredIndex]

            var crosshair = Path()
            crosshair.move(to: CGPoint(x: dp.x, y: insetY))
            crosshair.addLine(to: CGPoint(x: dp.x, y: bottomY))
            ctx.stroke(
                crosshair,
                with: .color(tokens.primaryText.opacity(tokens.isDark ? 0.34 : 0.28)),
                style: StrokeStyle(lineWidth: 0.8, dash: [2, 2])
            )

            drawDot(in: &ctx, center: up, radius: 2.6, fill: tokens.uploadAccent, stroke: tokens.panelBackground)
            drawDot(in: &ctx, center: dp, radius: 3.3, fill: tokens.downloadAccent, stroke: tokens.panelBackground)
            return
        }

        // Live playhead dot at right tip
        if let lastDown = downPts.last {
            if shouldPulsePlayhead {
                let ringRadius = CGFloat(3.0 + pulsePhase * 6.5)
                let ringOpacity = (1.0 - pulsePhase) * (tokens.isDark ? 0.65 : 0.50)
                let ringRect = CGRect(
                    x: lastDown.x - ringRadius,
                    y: lastDown.y - ringRadius,
                    width: ringRadius * 2,
                    height: ringRadius * 2
                )
                ctx.stroke(
                    Path(ellipseIn: ringRect),
                    with: .color(tokens.downloadAccent.opacity(ringOpacity)),
                    style: StrokeStyle(lineWidth: 1.2)
                )
            }

            if let lastUp = upPts.last {
                drawDot(in: &ctx, center: lastUp, radius: 2.0, fill: tokens.uploadAccent, stroke: nil)
            }
            drawDot(
                in: &ctx,
                center: lastDown,
                radius: 2.8,
                fill: isActive ? tokens.downloadAccent : tokens.stoppedAccent,
                stroke: tokens.isDark ? Color.white.opacity(0.85) : Color.white
            )
        }
    }

    private func drawDot(
        in ctx: inout GraphicsContext,
        center: CGPoint,
        radius: CGFloat,
        fill: Color,
        stroke: Color?
    ) {
        let rect = CGRect(
            x: center.x - radius,
            y: center.y - radius,
            width: radius * 2,
            height: radius * 2
        )
        ctx.fill(Path(ellipseIn: rect), with: .color(fill))
        if let stroke {
            ctx.stroke(Path(ellipseIn: rect), with: .color(stroke), style: StrokeStyle(lineWidth: 1.0))
        }
    }
}

// MARK: - 3. Hardware Spectrum Scope View (Reflective Silver-Sage LCD / Obsidian OLED)

/// Recessed hardware instrument spectrum analyzer:
/// - Light Mode: Harmonious Silver-Sage Reflective LCD (`#DDE0D8` → `#E4E6DF` → `#DADCD4`, ZERO black hole)
/// - Dark Mode: Deep Obsidian OLED (`#08090B`)
/// - Dot-matrix grid, 32-slot download vertical bars with crisp cap highlights, inset upload bars,
///   and smooth Braun Signal Orange peak-hold Bezier envelope trace.
struct HardwareSpectrumScopeView: View {
    let samples: [SpeedSample]
    let maxSlots: Int
    let isActive: Bool
    let tokens: PanelThemeTokens

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @StateObject private var hoverState = ChartHoverState()

    private let displaySlotCount: Int = 32

    init(
        samples: [SpeedSample],
        maxSlots: Int = 32,
        isActive: Bool,
        tokens: PanelThemeTokens
    ) {
        self.samples = samples
        self.maxSlots = max(2, maxSlots)
        self.isActive = isActive
        self.tokens = tokens
    }

    private var shouldPulseLiveMarker: Bool {
        isActive && !reduceMotion && hoverState.hoverX == nil && !samples.isEmpty
    }

    /// Projects the most recent samples onto the fixed 32-slot hardware spectrum buffer (right-aligned).
    private var slottedSamples: [SpeedSample?] {
        let count = displaySlotCount
        let recent = samples.count > count ? Array(samples.suffix(count)) : samples
        let emptyPrefix = Array<SpeedSample?>(repeating: nil, count: max(0, count - recent.count))
        return emptyPrefix + recent.map { Optional($0) }
    }

    private var maxRate: Double {
        let rawMax = samples.suffix(displaySlotCount).reduce(0.0) { acc, item in
            max(acc, max(item.downlinkBytesPerSecond, item.uplinkBytesPerSecond))
        }
        return max(1024.0, rawMax * 1.15)
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)

        GeometryReader { proxy in
            let width = max(1, proxy.size.width)
            let slots = slottedSamples
            let hovered = hoveredSlot(for: hoverState.hoverX, in: width, slots: slots)

            ZStack(alignment: .topLeading) {
                TimelineView(.animation(minimumInterval: 1.0 / 24.0, paused: !shouldPulseLiveMarker)) { context in
                    let blinkPhase: Double = shouldPulseLiveMarker
                        ? (sin(context.date.timeIntervalSinceReferenceDate * 4.0) * 0.5 + 0.5)
                        : 1.0

                    Canvas { ctx, size in
                        drawHardwareScope(
                            in: &ctx,
                            size: size,
                            slots: slots,
                            blinkPhase: blinkPhase,
                            hoveredSlotIndex: hovered?.slotIndex
                        )
                    }
                }

                // Micro LCD/OLED hover reticle readout in top-right corner
                if let hovered, let sample = hovered.sample {
                    HStack(spacing: 6) {
                        Text("RX \(SpeedSmoother.formatPanelRate(sample.downlinkBytesPerSecond))")
                            .foregroundStyle(tokens.downloadAccent)
                        Text("TX \(SpeedSmoother.formatPanelRate(sample.uplinkBytesPerSecond))")
                            .foregroundStyle(tokens.uploadAccent)
                    }
                    .font(.system(size: 8.5, weight: .semibold, design: .monospaced))
                    .monospacedDigit()
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(
                        tokens.displayGradientMid.opacity(0.92),
                        in: RoundedRectangle(cornerRadius: 3.5, style: .continuous)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 3.5, style: .continuous)
                            .strokeBorder(tokens.displayBorder, lineWidth: 0.6)
                    )
                    .padding(.top, 4)
                    .padding(.leading, 6)
                    .allowsHitTesting(false)
                }
            }
            .background(tokens.displaySurfaceGradient, in: shape)
            .overlay(
                // Subtle diagonal reflective LCD sheen in Light Mode
                Group {
                    if !tokens.isDark {
                        shape.fill(
                            LinearGradient(
                                colors: [
                                    Color.white.opacity(0.24),
                                    Color.clear,
                                    Color.black.opacity(0.03)
                                ],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                    }
                }
                .allowsHitTesting(false)
            )
            .overlay(
                // Recessed bezel border + crisp inner shadow top lip
                shape.strokeBorder(tokens.displayBorder, lineWidth: 1.0)
            )
            .overlay(
                shape
                    .inset(by: 0.8)
                    .strokeBorder(
                        LinearGradient(
                            colors: [
                                Color.black.opacity(tokens.isDark ? 0.55 : 0.14),
                                Color.clear
                            ],
                            startPoint: .top,
                            endPoint: .center
                        ),
                        lineWidth: 1.0
                    )
                    .allowsHitTesting(false)
            )
            .clipShape(shape)
            .contentShape(shape)
            .onContinuousHover(coordinateSpace: .local) { phase in
                switch phase {
                case .active(let location):
                    hoverState.hoverX = location.x
                case .ended:
                    hoverState.hoverX = nil
                }
            }
        }
    }

    private struct HoveredScopeSlot {
        let slotIndex: Int
        let sample: SpeedSample?
    }

    private func hoveredSlot(
        for pointerX: CGFloat?,
        in width: CGFloat,
        slots: [SpeedSample?]
    ) -> HoveredScopeSlot? {
        guard let pointerX else { return nil }
        let padX: CGFloat = 6
        let innerW = max(1, width - padX * 2)
        let normalized = min(max((pointerX - padX) / innerW, 0.0), 0.9999)
        let idx = min(max(Int(normalized * CGFloat(displaySlotCount)), 0), displaySlotCount - 1)
        return HoveredScopeSlot(slotIndex: idx, sample: slots[idx])
    }

    private func drawHardwareScope(
        in ctx: inout GraphicsContext,
        size: CGSize,
        slots: [SpeedSample?],
        blinkPhase: Double,
        hoveredSlotIndex: Int?
    ) {
        let padX: CGFloat = 6
        let padTop: CGFloat = 7
        let padBottom: CGFloat = 6
        let plotW = max(1, size.width - padX * 2)
        let plotH = max(1, size.height - padTop - padBottom)
        let bottomY = padTop + plotH

        // 1. Dot-matrix instrument grid
        let gridCols = 16
        let gridRows = 5
        let dotSize: CGFloat = 1.25
        for r in 0..<gridRows {
            let y = padTop + CGFloat(r) / CGFloat(gridRows - 1) * plotH
            for c in 0..<gridCols {
                let x = padX + (CGFloat(c) + 0.5) / CGFloat(gridCols) * plotW
                let dotRect = CGRect(x: x - dotSize * 0.5, y: y - dotSize * 0.5, width: dotSize, height: dotSize)
                ctx.fill(Path(ellipseIn: dotRect), with: .color(tokens.displayUnlitCell))
            }
        }

        // 2. 32-slot download vertical bars + crisp cap highlights + inset upload bars
        let count = displaySlotCount
        let slotStride = plotW / CGFloat(count)
        let barGap = max(1.2, slotStride * 0.24)
        let barWidth = max(1.6, slotStride - barGap)
        let scaleMax = maxRate

        var rawPeaks = [Double](repeating: 0, count: count)
        var firstActiveSlot: Int?

        for i in 0..<count {
            let x = padX + CGFloat(i) * slotStride + barGap * 0.5
            let isHovered = hoveredSlotIndex == i

            guard let sample = slots[i] else {
                // Faint unlit baseline cell tick
                let stub = CGRect(x: x, y: bottomY - 1.5, width: barWidth, height: 1.5)
                ctx.fill(Path(roundedRect: stub, cornerRadius: 0.5), with: .color(tokens.displayUnlitCell))
                continue
            }

            if firstActiveSlot == nil {
                firstActiveSlot = i
            }

            let downNorm = min(1.0, max(0.0, sample.downlinkBytesPerSecond / scaleMax))
            let upNorm = min(1.0, max(0.0, sample.uplinkBytesPerSecond / scaleMax))
            rawPeaks[i] = max(downNorm, upNorm)

            // Download vertical bar
            let downH = max(downNorm > 0.002 ? 2.5 : 1.5, CGFloat(downNorm) * plotH)
            let downRect = CGRect(x: x, y: bottomY - downH, width: barWidth, height: downH)
            let downOpacity = isHovered ? 1.0 : (tokens.isDark ? 0.80 : 0.78)
            ctx.fill(
                Path(roundedRect: downRect, cornerRadius: 1.0),
                with: .color(tokens.downloadAccent.opacity(downOpacity))
            )

            // Crisp cap highlight at top of lit download bar
            if downH >= 3.0 {
                let capRect = CGRect(x: x, y: bottomY - downH, width: barWidth, height: 1.6)
                ctx.fill(
                    Path(roundedRect: capRect, cornerRadius: 0.6),
                    with: .color(
                        tokens.isDark
                            ? Color.white.opacity(isHovered ? 0.95 : 0.72)
                            : tokens.downloadAccent
                    )
                )
            }

            // Inset upload bar layered inside the slot
            if upNorm > 0.004 {
                let inset = max(0.6, barWidth * 0.22)
                let upW = max(1.1, barWidth - inset * 2)
                let upH = max(2.0, CGFloat(upNorm) * plotH)
                let upRect = CGRect(x: x + inset, y: bottomY - upH, width: upW, height: upH)
                ctx.fill(
                    Path(roundedRect: upRect, cornerRadius: 0.75),
                    with: .color(tokens.uploadAccent.opacity(isHovered ? 1.0 : 0.92))
                )
            }
        }

        // 3. Smooth Signal Orange peak-hold Bezier envelope trace across active slots
        if let startIdx = firstActiveSlot, (count - startIdx) >= 2 {
            var envelopePoints: [CGPoint] = []
            envelopePoints.reserveCapacity(count - startIdx)

            for i in startIdx..<count {
                // 3-slot rolling peak hold creates an authentic hardware analyzer envelope
                let lo = max(startIdx, i - 1)
                let hi = min(count - 1, i + 1)
                var peak = rawPeaks[i]
                for j in lo...hi {
                    peak = max(peak, rawPeaks[j] * (j == i ? 1.0 : 0.88))
                }
                let centerX = padX + (CGFloat(i) + 0.5) * slotStride
                let y = bottomY - CGFloat(min(1.0, peak)) * plotH - 1.5
                envelopePoints.append(CGPoint(x: centerX, y: max(padTop, min(bottomY - 1.5, y))))
            }

            let envelopePath = MonotoneCubicSpline.path(
                from: envelopePoints,
                minY: padTop,
                maxY: bottomY - 1.0
            )

            // Subtle phosphor glow under peak trace in Dark OLED mode
            if tokens.isDark {
                ctx.stroke(
                    envelopePath,
                    with: .color(tokens.hardwareOrange.opacity(0.32)),
                    style: StrokeStyle(lineWidth: 3.6, lineCap: .round, lineJoin: .round)
                )
            }

            ctx.stroke(
                envelopePath,
                with: .color(tokens.hardwareOrange),
                style: StrokeStyle(lineWidth: 1.45, lineCap: .round, lineJoin: .round)
            )

            // Live peak indicator dot on newest slot
            if let tip = envelopePoints.last {
                let r: CGFloat = 2.2
                let tipRect = CGRect(x: tip.x - r, y: tip.y - r, width: r * 2, height: r * 2)
                ctx.fill(
                    Path(ellipseIn: tipRect),
                    with: .color(tokens.hardwareOrange.opacity(isActive ? (0.45 + blinkPhase * 0.55) : 0.35))
                )
            }
        }

        // 4. Hover vertical reticle
        if let idx = hoveredSlotIndex {
            let reticleX = padX + (CGFloat(idx) + 0.5) * slotStride
            var reticle = Path()
            reticle.move(to: CGPoint(x: reticleX, y: padTop))
            reticle.addLine(to: CGPoint(x: reticleX, y: bottomY))
            ctx.stroke(
                reticle,
                with: .color(tokens.hardwareOrange.opacity(0.65)),
                style: StrokeStyle(lineWidth: 0.85, dash: [2, 2])
            )
        }
    }
}

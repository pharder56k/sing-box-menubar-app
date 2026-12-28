import Foundation

/// Evaluated single-wave optical ribbon kinematics for a given cycle phase.
public struct OpticalRibbonFrame: Equatable, Sendable {
    /// Normalized travel progress across the track (`0...1`).
    public let normalizedPosition: Double
    /// Smooth fade-in / fade-out luminance envelope (`0...1`).
    public let envelopeAlpha: Double
    /// True during the quiet breathing pause between waves.
    public let isResting: Bool

    public init(normalizedPosition: Double, envelopeAlpha: Double, isResting: Bool) {
        self.normalizedPosition = normalizedPosition
        self.envelopeAlpha = envelopeAlpha
        self.isResting = isResting
    }
}

/// Pure mathematical rhythm engine for the Flow theme's single-beam optical ribbon.
/// Produces a calm, Apple-like breathing cadence with an active S-curve glide
/// followed by a quiet resting pause so the track never feels frantic.
public enum OpticalRibbonRhythm {
    /// Default fraction of each cycle spent gliding (`72%` active, `28%` resting).
    public static let defaultActiveDuty: Double = 0.72

    /// Logarithmic throughput intensity mapped to `0.0...1.0`.
    /// Values `<= 64 B/s` map to `0.0`; `~50 MB/s` approaches `1.0`.
    public static func normalizedIntensity(
        downlinkBytesPerSecond: Double,
        uplinkBytesPerSecond: Double
    ) -> Double {
        let down = downlinkBytesPerSecond.isFinite ? max(0.0, downlinkBytesPerSecond) : 0.0
        let up = uplinkBytesPerSecond.isFinite ? max(0.0, uplinkBytesPerSecond) : 0.0
        let total = down + up
        guard total > 64.0 else { return 0.0 }
        let logVal = log10(1.0 + total / 1024.0) // 1 KB/s -> ~0.3, 1 MB/s -> ~3.0, 50 MB/s -> ~4.7
        return min(1.0, max(0.0, logVal / 4.7))
    }

    /// Full cycle duration in seconds for the given throughput intensity (`0...1`).
    /// - Main dashboard (`isSubtle == false`): `5.0s` idle down to `2.5s` cap at high throughput.
    /// - Settings chrome (`isSubtle == true`): `1.25x` calmer (`6.25s` idle down to `3.125s`).
    public static func cyclePeriodSeconds(intensity: Double, isSubtle: Bool) -> Double {
        let clamped = intensity.isFinite ? min(1.0, max(0.0, intensity)) : 0.0
        let basePeriod = 5.0 - clamped * 2.5
        return isSubtle ? basePeriod * 1.25 : basePeriod
    }

    /// Evaluates wave position and opacity envelope at `cyclePhase` (wrapped into `[0, 1)`).
    public static func evaluate(
        cyclePhase: Double,
        activeDuty: Double = defaultActiveDuty
    ) -> OpticalRibbonFrame {
        let duty = activeDuty.isFinite ? min(1.0, max(0.05, activeDuty)) : defaultActiveDuty
        let raw = cyclePhase.isFinite ? cyclePhase : 0.0
        var t = raw.truncatingRemainder(dividingBy: 1.0)
        if t < 0.0 {
            t += 1.0
        }
        if t >= 1.0 {
            t = 0.0
        }

        guard t < duty else {
            return OpticalRibbonFrame(normalizedPosition: 1.0, envelopeAlpha: 0.0, isResting: true)
        }

        let u = t / duty
        let smoothstep = u * u * (3.0 - 2.0 * u)
        let smootherstep = u * u * u * (u * (u * 6.0 - 15.0) + 10.0)
        let position = 0.5 * smoothstep + 0.5 * smootherstep
        let sine = max(0.0, sin(.pi * u))
        let envelope = pow(sine, 1.2)

        return OpticalRibbonFrame(
            normalizedPosition: position,
            envelopeAlpha: envelope,
            isResting: false
        )
    }
}

import Foundation
import Testing
@testable import SingBoxCore

@Suite("OpticalRibbonRhythm Kinematics")
struct OpticalRibbonRhythmTests {
    @Test("normalizedIntensity maps idle <= 64 B/s to 0 and ~50 MB/s near 1")
    func normalizedIntensityMapping() {
        #expect(OpticalRibbonRhythm.normalizedIntensity(downlinkBytesPerSecond: 0, uplinkBytesPerSecond: 0) == 0.0)
        #expect(OpticalRibbonRhythm.normalizedIntensity(downlinkBytesPerSecond: 64, uplinkBytesPerSecond: 0) == 0.0)
        #expect(OpticalRibbonRhythm.normalizedIntensity(downlinkBytesPerSecond: 32, uplinkBytesPerSecond: 32) == 0.0)
        #expect(OpticalRibbonRhythm.normalizedIntensity(downlinkBytesPerSecond: -500, uplinkBytesPerSecond: .nan) == 0.0)

        let low = OpticalRibbonRhythm.normalizedIntensity(downlinkBytesPerSecond: 50_000, uplinkBytesPerSecond: 10_000)
        let mid = OpticalRibbonRhythm.normalizedIntensity(downlinkBytesPerSecond: 2_000_000, uplinkBytesPerSecond: 200_000)
        let high = OpticalRibbonRhythm.normalizedIntensity(downlinkBytesPerSecond: 50 * 1024 * 1024, uplinkBytesPerSecond: 0)

        #expect(low > 0.0 && low < mid)
        #expect(mid < high)
        #expect(high >= 0.99 && high <= 1.0)
    }

    @Test("cyclePeriodSeconds honors 5.0s idle, 2.5s cap, and 1.25x subtle scaling")
    func cyclePeriodBoundaries() {
        #expect(abs(OpticalRibbonRhythm.cyclePeriodSeconds(intensity: 0.0, isSubtle: false) - 5.0) < 1e-9)
        #expect(abs(OpticalRibbonRhythm.cyclePeriodSeconds(intensity: 1.0, isSubtle: false) - 2.5) < 1e-9)
        #expect(abs(OpticalRibbonRhythm.cyclePeriodSeconds(intensity: 0.5, isSubtle: false) - 3.75) < 1e-9)

        #expect(abs(OpticalRibbonRhythm.cyclePeriodSeconds(intensity: 0.0, isSubtle: true) - 6.25) < 1e-9)
        #expect(abs(OpticalRibbonRhythm.cyclePeriodSeconds(intensity: 1.0, isSubtle: true) - 3.125) < 1e-9)
        #expect(abs(OpticalRibbonRhythm.cyclePeriodSeconds(intensity: 0.5, isSubtle: true) - 4.6875) < 1e-9)

        // Out-of-range intensity clamps cleanly
        #expect(abs(OpticalRibbonRhythm.cyclePeriodSeconds(intensity: -2.0, isSubtle: false) - 5.0) < 1e-9)
        #expect(abs(OpticalRibbonRhythm.cyclePeriodSeconds(intensity: 9.0, isSubtle: false) - 2.5) < 1e-9)
    }

    @Test("evaluate starts at zero alpha, rests cleanly at >= 0.72, and wraps phases")
    func evaluateBoundariesAndRestingPhase() {
        let start = OpticalRibbonRhythm.evaluate(cyclePhase: 0.0)
        #expect(!start.isResting)
        #expect(abs(start.normalizedPosition - 0.0) < 1e-9)
        #expect(abs(start.envelopeAlpha - 0.0) < 1e-9)

        let boundary = OpticalRibbonRhythm.evaluate(cyclePhase: 0.72)
        #expect(boundary.isResting)
        #expect(boundary.envelopeAlpha == 0.0)
        #expect(boundary.normalizedPosition == 1.0)

        for phase in stride(from: 0.75, through: 0.99, by: 0.04) {
            let restFrame = OpticalRibbonRhythm.evaluate(cyclePhase: phase)
            #expect(restFrame.isResting)
            #expect(restFrame.envelopeAlpha == 0.0)
            #expect(restFrame.normalizedPosition == 1.0)
        }

        // Phase wrap-around equivalence
        let wrappedHigh = OpticalRibbonRhythm.evaluate(cyclePhase: 2.36)
        let direct = OpticalRibbonRhythm.evaluate(cyclePhase: 0.36)
        #expect(abs(wrappedHigh.normalizedPosition - direct.normalizedPosition) < 1e-9)
        #expect(abs(wrappedHigh.envelopeAlpha - direct.envelopeAlpha) < 1e-9)

        let wrappedNeg = OpticalRibbonRhythm.evaluate(cyclePhase: -0.1) // -> 0.90 (resting)
        #expect(wrappedNeg.isResting)
        #expect(wrappedNeg.envelopeAlpha == 0.0)
    }

    @Test("evaluate position is strictly monotonic in active duty and envelope peaks at 1.0")
    func evaluateMonotonicityAndPeakEnvelope() {
        let steps = 72
        var previousPosition = -1.0
        for step in 0..<steps {
            let phase = Double(step) * 0.01
            let frame = OpticalRibbonRhythm.evaluate(cyclePhase: phase)
            #expect(!frame.isResting)
            #expect(frame.normalizedPosition > previousPosition)
            #expect(frame.normalizedPosition >= 0.0 && frame.normalizedPosition <= 1.0)
            #expect(frame.envelopeAlpha >= 0.0 && frame.envelopeAlpha <= 1.0)
            previousPosition = frame.normalizedPosition
        }

        let midpoint = OpticalRibbonRhythm.evaluate(cyclePhase: 0.36)
        #expect(!midpoint.isResting)
        #expect(abs(midpoint.normalizedPosition - 0.5) < 1e-9)
        #expect(abs(midpoint.envelopeAlpha - 1.0) < 1e-9)
    }
}

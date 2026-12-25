import Foundation
import Testing
@testable import SingBoxCore

@Suite("3-Second SpeedSmoother & Formatting")
struct SpeedSmootherTests {
    @Test("Computes 3-second sliding window average and prunes expired samples")
    func slidingWindowAverage() {
        var smoother = SpeedSmoother(windowDuration: 3.0, maxHistoryCount: 10)
        let t0 = Date(timeIntervalSince1970: 1_000)

        let s1 = smoother.addSample(uplinkBytesPerSecond: 1000, downlinkBytesPerSecond: 3000, at: t0)
        #expect(s1.uplinkBytesPerSecond == 1000)
        #expect(s1.downlinkBytesPerSecond == 3000)

        let s2 = smoother.addSample(uplinkBytesPerSecond: 2000, downlinkBytesPerSecond: 6000, at: t0.addingTimeInterval(1))
        #expect(s2.uplinkBytesPerSecond == 1500)
        #expect(s2.downlinkBytesPerSecond == 4500)

        let s3 = smoother.addSample(uplinkBytesPerSecond: 3000, downlinkBytesPerSecond: 9000, at: t0.addingTimeInterval(2))
        #expect(s3.uplinkBytesPerSecond == 2000)
        #expect(s3.downlinkBytesPerSecond == 6000)

        // At t+4.1, t0 (0) and t0+1 (1) fall outside the 3s window [1.1, 4.1], leaving t0+2 and t0+4.1
        let s4 = smoother.addSample(uplinkBytesPerSecond: 1000, downlinkBytesPerSecond: 1000, at: t0.addingTimeInterval(4.1))
        #expect(s4.uplinkBytesPerSecond == 2000)
        #expect(s4.downlinkBytesPerSecond == 5000)
    }

    @Test("Detects idle threshold below 1 KB/s")
    func idleDetection() {
        let idle = SmoothedSpeed(uplinkBytesPerSecond: 512, downlinkBytesPerSecond: 1023.9)
        #expect(idle.isIdle == true)

        let activeDown = SmoothedSpeed(uplinkBytesPerSecond: 0, downlinkBytesPerSecond: 1024)
        #expect(activeDown.isIdle == false)

        let activeUp = SmoothedSpeed(uplinkBytesPerSecond: 2048, downlinkBytesPerSecond: 100)
        #expect(activeUp.isIdle == false)
    }

    @Test("Formats menubar rates, panel rates, and byte sizes cleanly")
    func formattingHelpers() {
        #expect(SpeedSmoother.formatMenuBarRate(0) == "0B")
        #expect(SpeedSmoother.formatMenuBarRate(512) == "512B")
        #expect(SpeedSmoother.formatMenuBarRate(184 * 1024) == "184K")
        #expect(SpeedSmoother.formatMenuBarRate(2.4 * 1024 * 1024) == "2.4M")
        #expect(SpeedSmoother.formatMenuBarRate(1.2 * 1024 * 1024 * 1024) == "1.2G")

        #expect(SpeedSmoother.formatPanelRate(184 * 1024) == "184 KB/s")
        #expect(SpeedSmoother.formatPanelRate(2.45 * 1024 * 1024) == "2.45 MB/s")

        #expect(SpeedSmoother.formatByteCount(48 * 1024 * 1024) == "48.0 MB")
    }
}

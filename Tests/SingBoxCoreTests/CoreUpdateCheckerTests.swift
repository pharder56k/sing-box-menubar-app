import Foundation
import Testing
@testable import SingBoxCore

@Suite("CoreUpdateChecker Semantic Version & Cadence")
struct CoreUpdateCheckerTests {
    @Test("Parses and compares semantic versions including prereleases")
    func semanticVersionComparison() throws {
        let v148 = try #require(SemanticVersion(parsing: "v1.14.8"))
        let v149 = try #require(SemanticVersion(parsing: "1.14.9"))
        let v150Beta5 = try #require(SemanticVersion(parsing: "v1.15.0-beta.5"))
        let v150Beta6 = try #require(SemanticVersion(parsing: "v1.15.0-beta.6"))
        let v150Stable = try #require(SemanticVersion(parsing: "v1.15.0"))

        #expect(v148 < v149)
        #expect(v149 < v150Beta5)
        #expect(v150Beta5 < v150Beta6)
        #expect(v150Beta6 < v150Stable)
        #expect(!v150Stable.isPrerelease)
        #expect(v150Beta6.isPrerelease)

        #expect(CoreUpdateChecker.isNewer(latestVersion: "v1.14.9", than: "1.14.8") == true)
        #expect(CoreUpdateChecker.isNewer(latestVersion: "v1.14.8", than: "1.14.8") == false)
        #expect(CoreUpdateChecker.isNewer(latestVersion: "v1.14.7", than: "1.14.8") == false)
    }

    @Test("Respects daily, weekly, and manual check intervals")
    func checkFrequencyCadence() {
        let now = Date(timeIntervalSince1970: 2_000_000)

        #expect(CoreUpdateChecker.shouldCheck(frequency: .manual, lastChecked: nil, now: now) == false)
        #expect(CoreUpdateChecker.shouldCheck(frequency: .daily, lastChecked: nil, now: now) == true)

        let twelveHoursAgo = now.addingTimeInterval(-12 * 3600)
        #expect(CoreUpdateChecker.shouldCheck(frequency: .daily, lastChecked: twelveHoursAgo, now: now) == false)

        let twentyFiveHoursAgo = now.addingTimeInterval(-25 * 3600)
        #expect(CoreUpdateChecker.shouldCheck(frequency: .daily, lastChecked: twentyFiveHoursAgo, now: now) == true)
        #expect(CoreUpdateChecker.shouldCheck(frequency: .weekly, lastChecked: twentyFiveHoursAgo, now: now) == false)

        let eightDaysAgo = now.addingTimeInterval(-8 * 86400)
        #expect(CoreUpdateChecker.shouldCheck(frequency: .weekly, lastChecked: eightDaysAgo, now: now) == true)
    }
}

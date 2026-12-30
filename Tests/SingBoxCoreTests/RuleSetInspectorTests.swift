import Foundation
import Testing
@testable import SingBoxCore

@Suite("RuleSetInspector Read-Only Config Parser")
struct RuleSetInspectorTests {
    @Test("Extracts remote and local rule_set entries and cache.db metadata")
    func parsesRuleSetsAndCacheFile() throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("singbox-ruleset-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let cacheURL = tmpDir.appendingPathComponent("cache.db")
        try Data(repeating: 0x42, count: 4096).write(to: cacheURL)

        let configJSON = """
        {
          "experimental": {
            "cache_file": {
              "enabled": true,
              "path": "cache.db"
            }
          },
          "route": {
            "rule_set": [
              {
                "tag": "geosite-cn",
                "type": "remote",
                "format": "binary",
                "url": "https://cdn.example.org/rules/geosite-cn.srs?token=should-never-appear",
                "download_detour": "Proxy",
                "update_interval": "1d"
              },
              {
                "tag": "custom-local",
                "type": "local",
                "format": "source",
                "path": "/etc/sing-box/custom.json"
              }
            ]
          }
        }
        """
        let configURL = tmpDir.appendingPathComponent("config.json")
        try Data(configJSON.utf8).write(to: configURL)

        // Supports passing directory path directly
        let report = try RuleSetInspector.inspect(path: tmpDir.path)
        #expect(report.entries.count == 2)
        #expect(report.remoteCount == 1)
        #expect(report.localCount == 1)

        let remote = try #require(report.entries.first(where: { $0.tag == "geosite-cn" }))
        #expect(remote.type == "remote")
        #expect(remote.format == "binary")
        #expect(remote.updateInterval == "1d")
        #expect(remote.downloadDetour == "Proxy")
        // Verify query token was stripped from sourceDisplay
        #expect(remote.sourceDisplay == "cdn.example.org/geosite-cn.srs")
        #expect(!(remote.sourceDisplay?.contains("should-never-appear") ?? false))

        let local = try #require(report.entries.first(where: { $0.tag == "custom-local" }))
        #expect(local.type == "local")
        #expect(local.format == "source")
        #expect(local.sourceDisplay == "custom.json")

        #expect(report.cacheFile.enabled == true)
        #expect(report.cacheFile.exists == true)
        #expect(report.cacheFile.fileSizeBytes == 4096)
        #expect(report.cacheFile.lastModified != nil)
    }

    @Test("Reports missing config file cleanly")
    func missingConfigFileThrows() {
        #expect(throws: RuleSetInspectorError.self) {
            _ = try RuleSetInspector.inspect(path: "/nonexistent/sing-box/config.json")
        }
    }

    @Test("Computes uniform 3d remote interval and non-mixed type flags")
    func uniformRemoteIntervals() {
        let entries = [
            RuleSetEntry(tag: "geosite-cn", type: "remote", format: "binary", updateInterval: "3d"),
            RuleSetEntry(tag: "geoip-cn", type: "remote", format: "binary", updateInterval: " 3d "),
            RuleSetEntry(tag: "geosite-ads", type: "remote", format: "binary", updateInterval: "3d"),
        ]
        let report = RuleSetInspectionReport(
            configPath: "/tmp/config.json",
            entries: entries,
            cacheFile: CacheFileInspection(enabled: true, resolvedPath: "/tmp/cache.db", exists: true, fileSizeBytes: 1024, lastModified: Date())
        )

        #expect(report.remoteCount == 3)
        #expect(report.localCount == 0)
        #expect(report.hasMixedTypes == false)
        #expect(report.dominantRemoteUpdateInterval == "3d")
        #expect(report.hasUniformRemoteUpdateInterval == true)
        for entry in entries {
            #expect(report.isNonDefaultInterval(for: entry) == false)
        }
    }

    @Test("Computes dominant interval, tie-breaking, mixed intervals, and non-default entries")
    func mixedRemoteIntervalsAndTypes() {
        let e1 = RuleSetEntry(tag: "geosite-cn", type: "remote", format: "binary", updateInterval: "3d")
        let e2 = RuleSetEntry(tag: "geoip-cn", type: "remote", format: "binary", updateInterval: "3d")
        let e3 = RuleSetEntry(tag: "geosite-fast", type: "remote", format: "binary", updateInterval: "1d")
        let e4 = RuleSetEntry(tag: "geosite-nil", type: "remote", format: "binary", updateInterval: nil)
        let e5 = RuleSetEntry(tag: "local-custom", type: "local", format: "source", updateInterval: "12h")
        let report = RuleSetInspectionReport(
            configPath: "/tmp/config.json",
            entries: [e1, e2, e3, e4, e5],
            cacheFile: CacheFileInspection(enabled: true, resolvedPath: "/tmp/cache.db", exists: false, fileSizeBytes: nil, lastModified: nil)
        )

        #expect(report.remoteCount == 4)
        #expect(report.localCount == 1)
        #expect(report.hasMixedTypes == true)
        #expect(report.dominantRemoteUpdateInterval == "3d")
        #expect(report.hasUniformRemoteUpdateInterval == false)
        #expect(report.isNonDefaultInterval(for: e1) == false)
        #expect(report.isNonDefaultInterval(for: e2) == false)
        #expect(report.isNonDefaultInterval(for: e3) == true)
        #expect(report.isNonDefaultInterval(for: e4) == false)
        #expect(report.isNonDefaultInterval(for: e5) == false)

        // Tie-breaking preserves first appearance order
        let tieReport = RuleSetInspectionReport(
            configPath: "/tmp/config.json",
            entries: [
                RuleSetEntry(tag: "a", type: "remote", format: "binary", updateInterval: "12h"),
                RuleSetEntry(tag: "b", type: "remote", format: "binary", updateInterval: "3d"),
            ],
            cacheFile: CacheFileInspection(enabled: false, resolvedPath: "/tmp/cache.db", exists: false, fileSizeBytes: nil, lastModified: nil)
        )
        #expect(tieReport.dominantRemoteUpdateInterval == "12h")
        #expect(tieReport.hasUniformRemoteUpdateInterval == false)
        #expect(tieReport.isNonDefaultInterval(for: tieReport.entries[0]) == false)
        #expect(tieReport.isNonDefaultInterval(for: tieReport.entries[1]) == true)
    }

    @Test("Handles all-local rule-sets with no remote update interval")
    func allLocalRuleSets() {
        let localOnly = [
            RuleSetEntry(tag: "local-a", type: "local", format: "binary"),
            RuleSetEntry(tag: "local-b", type: "local", format: "source", updateInterval: "1d"),
        ]
        let report = RuleSetInspectionReport(
            configPath: "/tmp/config.json",
            entries: localOnly,
            cacheFile: CacheFileInspection(enabled: false, resolvedPath: "/tmp/cache.db", exists: false, fileSizeBytes: nil, lastModified: nil)
        )

        #expect(report.remoteCount == 0)
        #expect(report.localCount == 2)
        #expect(report.hasMixedTypes == false)
        #expect(report.dominantRemoteUpdateInterval == nil)
        #expect(report.hasUniformRemoteUpdateInterval == false)
        for entry in localOnly {
            #expect(report.isNonDefaultInterval(for: entry) == false)
        }
    }

    @Test("Formats update intervals cleanly in zh-Hans and en")
    func formatsUpdateIntervalsBilingually() {
        L10n.withLanguage(.zhHans) {
            #expect(RuleSetInspector.formatUpdateInterval("3d") == "每 3 天")
            #expect(RuleSetInspector.formatUpdateInterval("24h") == "每 24 小时")
            #expect(RuleSetInspector.formatUpdateInterval("30m") == "每 30 分钟")
            #expect(RuleSetInspector.formatUpdateInterval("1d12h") == "每 1d12h")
            #expect(RuleSetInspector.formatUpdateInterval("  ") == "")
        }

        L10n.withLanguage(.en) {
            #expect(RuleSetInspector.formatUpdateInterval("3d") == "Every 3d")
            #expect(RuleSetInspector.formatUpdateInterval("24h") == "Every 24h")
            #expect(RuleSetInspector.formatUpdateInterval("30m") == "Every 30m")
            #expect(RuleSetInspector.formatUpdateInterval("1d12h") == "Every 1d12h")
            #expect(RuleSetInspector.formatUpdateInterval("  ") == "")
        }
    }
}

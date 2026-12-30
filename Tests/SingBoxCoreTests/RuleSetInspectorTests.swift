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
            #expect(RuleSetInspector.formatUpdateInterval("1d") == "每天")
            #expect(RuleSetInspector.formatUpdateInterval("3d") == "每 3 天")
            #expect(RuleSetInspector.formatUpdateInterval("24h") == "每 24 小时")
            #expect(RuleSetInspector.formatUpdateInterval("30m") == "每 30 分钟")
            #expect(RuleSetInspector.formatUpdateInterval("1d12h") == "每 1d12h")
            #expect(RuleSetInspector.formatUpdateInterval("  ") == "")
            #expect(RuleSetUpdateIntervalPreset.allCases.map { $0.localizedTitle() } == [
                "每 12 小时", "每天", "每 3 天", "每 7 天", "每 14 天", "每 30 天"
            ])
        }

        L10n.withLanguage(.en) {
            #expect(RuleSetInspector.formatUpdateInterval("1d") == "Every 1d")
            #expect(RuleSetInspector.formatUpdateInterval("3d") == "Every 3d")
            #expect(RuleSetInspector.formatUpdateInterval("24h") == "Every 24h")
            #expect(RuleSetInspector.formatUpdateInterval("30m") == "Every 30m")
            #expect(RuleSetInspector.formatUpdateInterval("1d12h") == "Every 1d12h")
            #expect(RuleSetInspector.formatUpdateInterval("  ") == "")
            #expect(RuleSetUpdateIntervalPreset.allCases.map { $0.localizedTitle() } == [
                "Every 12h", "Every 1d", "Every 3d", "Every 7d", "Every 14d", "Every 30d"
            ])
        }
    }

    @Test("Standard presets and strict update_interval validator enforce 1h...90d bounds")
    func validatesUpdateIntervalStrictly() {
        #expect(RuleSetInspector.standardUpdateIntervalPresets == ["12h", "1d", "3d", "7d", "14d", "30d"])

        for valid in ["1h", "12h", "24h", "2160h", "1d", "3d", "7d", "14d", "30d", "90d"] {
            #expect(RuleSetInspector.isValidUpdateInterval(valid) == true, "Expected valid: \(valid)")
        }

        for invalid in [
            "", " ", "\n", " 7d", "7d ", "7d\n", "0h", "0d", "01d", "-1d", "-12h",
            "91d", "100d", "2161h", "99999d", "30m", "60s", "1d12h", "1.5d",
            "7D", "12H", "7d;rm -rf /", "7d\0", "../7d", "d", "h", "abc"
        ] {
            #expect(RuleSetInspector.isValidUpdateInterval(invalid) == false, "Expected invalid: \(invalid)")
        }
    }

    @Test("Batch-updates all remote rule-sets while preserving local entries and unrelated config sections")
    func updatingRemoteUpdateIntervalPreservesAllOtherSections() throws {
        let inputJSON = """
        {
          "services": [
            {
              "type": "api",
              "tag": "local-api",
              "listen": "127.0.0.1",
              "listen_port": 20124,
              "secret": "keep-secret-exact"
            }
          ],
          "experimental": {
            "cache_file": {
              "enabled": true,
              "path": "cache.db"
            },
            "clash_api": {
              "external_controller": "127.0.0.1:9090"
            }
          },
          "inbounds": [
            {
              "type": "mixed",
              "tag": "mixed-in",
              "listen": "127.0.0.1",
              "listen_port": 20122
            }
          ],
          "outbounds": [
            { "type": "direct", "tag": "direct" },
            { "type": "selector", "tag": "Proxy", "outbounds": ["direct"] }
          ],
          "route": {
            "final": "Proxy",
            "rule_set": [
              {
                "tag": "geosite-cn",
                "type": "remote",
                "format": "binary",
                "url": "https://cdn.example.org/geosite-cn.srs",
                "download_detour": "Proxy",
                "update_interval": "1d"
              },
              {
                "tag": "geoip-cn",
                "type": "REMOTE",
                "format": "binary",
                "url": "https://cdn.example.org/geoip-cn.srs"
              },
              {
                "tag": "local-custom",
                "type": "local",
                "format": "source",
                "path": "custom.json",
                "update_interval": "12h"
              }
            ]
          }
        }
        """

        let result = try RuleSetInspector.updatingRemoteUpdateInterval(
            in: Data(inputJSON.utf8),
            to: "7d"
        )
        #expect(result.updatedCount == 2)
        #expect(result.data.last == 0x0A)

        let root = try #require(JSONSerialization.jsonObject(with: result.data) as? [String: Any])
        let services = try #require(root["services"] as? [[String: Any]])
        #expect(services.count == 1)
        #expect(services[0]["secret"] as? String == "keep-secret-exact")
        #expect(services[0]["listen_port"] as? Int == 20124)

        let experimental = try #require(root["experimental"] as? [String: Any])
        let cacheFile = try #require(experimental["cache_file"] as? [String: Any])
        #expect(cacheFile["enabled"] as? Bool == true)
        #expect(cacheFile["path"] as? String == "cache.db")

        let inbounds = try #require(root["inbounds"] as? [[String: Any]])
        #expect(inbounds.count == 1)
        #expect(inbounds[0]["tag"] as? String == "mixed-in")

        let outbounds = try #require(root["outbounds"] as? [[String: Any]])
        #expect(outbounds.count == 2)

        let route = try #require(root["route"] as? [String: Any])
        #expect(route["final"] as? String == "Proxy")
        let ruleSets = try #require(route["rule_set"] as? [[String: Any]])
        #expect(ruleSets.count == 3)
        #expect(ruleSets[0]["update_interval"] as? String == "7d")
        #expect(ruleSets[0]["url"] as? String == "https://cdn.example.org/geosite-cn.srs")
        #expect(ruleSets[1]["update_interval"] as? String == "7d")
        // Local rule-set remains completely untouched
        #expect(ruleSets[2]["type"] as? String == "local")
        #expect(ruleSets[2]["update_interval"] as? String == "12h")
    }

    @Test("Rejects configs without remote rule-sets and rejects invalid interval inputs")
    func updatingRemoteUpdateIntervalRejectsMissingRemotesAndInvalidIntervals() throws {
        let localOnlyJSON = Data("""
        {
          "route": {
            "rule_set": [
              { "tag": "local-a", "type": "local", "format": "source", "path": "a.json" }
            ]
          }
        }
        """.utf8)
        #expect(throws: RuleSetInspectorError.noRemoteRuleSets) {
            _ = try RuleSetInspector.updatingRemoteUpdateInterval(in: localOnlyJSON, to: "7d")
        }

        let noRuleSetJSON = Data("""
        { "route": { "final": "direct" } }
        """.utf8)
        #expect(throws: RuleSetInspectorError.noRemoteRuleSets) {
            _ = try RuleSetInspector.updatingRemoteUpdateInterval(in: noRuleSetJSON, to: "7d")
        }

        let remoteJSON = Data("""
        {
          "route": {
            "rule_set": [
              { "tag": "geosite-cn", "type": "remote", "format": "binary", "url": "https://example.com/a.srs" }
            ]
          }
        }
        """.utf8)
        for bad in ["", "0d", "-3d", "100d", " 7d", "7d;ls"] {
            #expect(throws: RuleSetInspectorError.invalidUpdateInterval(bad)) {
                _ = try RuleSetInspector.updatingRemoteUpdateInterval(in: remoteJSON, to: bad)
            }
        }
    }
}

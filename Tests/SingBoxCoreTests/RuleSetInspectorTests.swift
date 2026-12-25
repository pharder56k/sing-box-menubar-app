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
}

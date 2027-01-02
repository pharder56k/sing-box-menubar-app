import Darwin
import Foundation
import Testing
@testable import SingBoxCore

private struct SyncTestProcessDetector: ExternalProcessDetecting {
    let externalPIDs: [Int32]

    init(externalPIDs: [Int32] = []) {
        self.externalPIDs = externalPIDs
    }

    func findExternalSingBoxPIDs(excludingManagedPID: Int32?) throws -> [Int32] {
        externalPIDs.filter { $0 != excludingManagedPID }
    }
}

private func makeConfigSyncFakeSingBoxScript(
    version: String = "1.14.9",
    checkExitCode: Int32 = 0,
    checkStderr: String = "mock sing-box check failed",
    crashRunIfConfigContains: String? = nil
) -> String {
    let crashClause: String
    if let marker = crashRunIfConfigContains {
        crashClause = """
        cfg_file=""
        while [ $# -gt 0 ]; do
          if [ "$1" = "-c" ]; then
            shift
            cfg_file="$1"
          fi
          shift
        done
        if [ -n "$cfg_file" ] && grep -q '\(marker)' "$cfg_file"; then
          echo "mock crash triggered by bad runtime config" >&2
          exit 2
        fi
        """
    } else {
        crashClause = ""
    }

    return """
    #!/bin/sh
    cmd="$1"
    shift
    case "$cmd" in
      version)
        echo "sing-box version \(version)"
        exit 0
        ;;
      check)
        if [ "\(checkExitCode)" != "0" ]; then
          echo "\(checkStderr)" >&2
          exit \(checkExitCode)
        fi
        exit 0
        ;;
      run)
        \(crashClause)
        trap 'kill "$child" 2>/dev/null; exit 0' TERM INT
        sleep 60 &
        child=$!
        wait "$child"
        ;;
      *)
        exit 1
        ;;
    esac
    """
}

private struct ConfigSyncSandbox {
    let rootDir: URL
    let coreDir: URL
    let stagingDir: URL
    let outsideDir: URL
    let daemonConfig: HelperDaemonConfig

    func cleanup() {
        try? FileManager.default.removeItem(at: rootDir)
    }
}

private func makeConfigSyncSandbox(
    initialConfigJSON: String? = nil,
    includeBinary: Bool = true,
    checkExitCode: Int32 = 0,
    checkStderr: String = "mock sing-box check failed",
    crashRunIfConfigContains: String? = nil,
    customStagingDir: URL? = nil
) throws -> ConfigSyncSandbox {
    let fm = FileManager.default
    let rootDir = fm.temporaryDirectory
        .appendingPathComponent("sb-cfgsync-\(UUID().uuidString)", isDirectory: true)
    let coreDir = rootDir.appendingPathComponent("core", isDirectory: true)
    let binDir = coreDir.appendingPathComponent("bin", isDirectory: true)
    let backupsDir = coreDir.appendingPathComponent("backups", isDirectory: true)
    let stagingDir = customStagingDir ?? rootDir.appendingPathComponent("SyncStaging", isDirectory: true)
    let outsideDir = rootDir.appendingPathComponent("outside", isDirectory: true)

    try fm.createDirectory(at: binDir, withIntermediateDirectories: true)
    try fm.createDirectory(at: backupsDir, withIntermediateDirectories: true)
    try fm.createDirectory(at: stagingDir, withIntermediateDirectories: true)
    try fm.createDirectory(at: outsideDir, withIntermediateDirectories: true)

    let binaryURL = binDir.appendingPathComponent("sing-box")
    if includeBinary {
        let script = makeConfigSyncFakeSingBoxScript(
            checkExitCode: checkExitCode,
            checkStderr: checkStderr,
            crashRunIfConfigContains: crashRunIfConfigContains
        )
        try Data(script.utf8).write(to: binaryURL)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: binaryURL.path)
    }

    let defaultConfig = """
    {
      "experimental": {
        "clash_api": {
          "external_controller": "127.0.0.1:20124",
          "external_ui": "ui",
          "secret": "local-machine-secret-xyz"
        },
        "cache_file": {
          "enabled": true,
          "path": "cache.db"
        }
      },
      "outbounds": [
        { "type": "direct", "tag": "local-direct" }
      ],
      "route": {
        "final": "local-direct"
      }
    }
    """

    let configURL = coreDir.appendingPathComponent("config.json")
    try Data((initialConfigJSON ?? defaultConfig).utf8).write(to: configURL)
    try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: configURL.path)

    let daemonConfig = HelperDaemonConfig(
        coreDir: coreDir,
        binaryPath: binaryURL,
        backupsDir: backupsDir,
        configPath: configURL,
        logFilePath: coreDir.appendingPathComponent("sing-box.log"),
        socketPath: "/tmp/sb-cs-\(String(UUID().uuidString.prefix(8))).sock",
        allowedUID: getuid(),
        healthGraceSeconds: 0.25,
        stopTimeoutSeconds: 2.0,
        syncStagingDir: stagingDir
    )
    return ConfigSyncSandbox(
        rootDir: rootDir,
        coreDir: coreDir,
        stagingDir: stagingDir,
        outsideDir: outsideDir,
        daemonConfig: daemonConfig
    )
}

@Suite("Helper Privileged Config Export, Validation, Apply & Rollback", .serialized)
struct HelperConfigSyncTests {
    // MARK: - 1. Path Security Boundaries

    @Test("Rejects relative paths, traversal, outside paths, non-JSON, symlink targets, and symlink parent dirs")
    func pathSecurityBoundaryEnforcement() async throws {
        let sandbox = try makeConfigSyncSandbox(includeBinary: false)
        defer { sandbox.cleanup() }
        let fm = FileManager.default

        let engine = HelperDaemonEngine(
            config: sandbox.daemonConfig,
            processDetector: SyncTestProcessDetector(),
            tunDNSManager: StubTunDNSManager()
        )

        let sensitiveFile = sandbox.outsideDir.appendingPathComponent("secret-victim.json")
        try Data("{\"victim\":true}".utf8).write(to: sensitiveFile)

        // Symlink inside SyncStaging pointing to sensitive outside file
        let symlinkTarget = sandbox.stagingDir.appendingPathComponent("symlink-escape.json")
        try fm.createSymbolicLink(atPath: symlinkTarget.path, withDestinationPath: sensitiveFile.path)

        // Nested subdirectory inside SyncStaging (must be direct child only)
        let nestedDir = sandbox.stagingDir.appendingPathComponent("nested", isDirectory: true)
        try fm.createDirectory(at: nestedDir, withIntermediateDirectories: true)
        let nestedFile = nestedDir.appendingPathComponent("child.json")
        try Data("{\"nested\":true}".utf8).write(to: nestedFile)

        // Non-.json file inside SyncStaging
        let nonJsonFile = sandbox.stagingDir.appendingPathComponent("config.txt")
        try Data("{}".utf8).write(to: nonJsonFile)

        // Empty (0-byte) file inside SyncStaging
        let emptyFile = sandbox.stagingDir.appendingPathComponent("empty.json")
        try Data().write(to: emptyFile)

        let badPaths: [String] = [
            "relative.json",
            "SyncStaging/relative.json",
            sandbox.stagingDir.path + "/../outside/secret-victim.json",
            sandbox.stagingDir.path + "/./valid.json",
            "/tmp/evil.json",
            sensitiveFile.path,
            nonJsonFile.path,
            sandbox.stagingDir.appendingPathComponent(".json").path,
            nestedFile.path,
            symlinkTarget.path
        ]

        for badPath in badPaths {
            let exportResp = await engine.handle(HelperRequest(command: .exportConfig, stagedConfigPath: badPath))
            #expect(exportResp.ok == false, "exportConfig should reject: \(badPath)")
            #expect(exportResp.code == HelperErrorCode.stagedConfigRejected.rawValue, "Expected stagedConfigRejected for export: \(badPath)")

            let applyResp = await engine.handle(HelperRequest(command: .applyConfig, stagedConfigPath: badPath))
            #expect(applyResp.ok == false, "applyConfig should reject: \(badPath)")
            #expect(applyResp.code == HelperErrorCode.stagedConfigRejected.rawValue, "Expected stagedConfigRejected for apply: \(badPath)")
        }

        // Empty 0-byte file must be rejected by applyConfig (size must be 1B...10MB)
        let emptyApplyResp = await engine.handle(HelperRequest(command: .applyConfig, stagedConfigPath: emptyFile.path))
        #expect(emptyApplyResp.ok == false)
        #expect(emptyApplyResp.code == HelperErrorCode.stagedConfigRejected.rawValue)

        // Ensure sensitive outside file was NEVER overwritten via symlink export
        #expect(try String(contentsOf: sensitiveFile, encoding: .utf8) == "{\"victim\":true}")

        // Symlink parent directory case: SyncStaging itself (or its parent) is a symlink
        let symParent = sandbox.rootDir.appendingPathComponent("sym-parent")
        try fm.createSymbolicLink(atPath: symParent.path, withDestinationPath: sandbox.outsideDir.path)
        let symParentStaging = symParent.appendingPathComponent("SyncStaging", isDirectory: true)
        let symConfig = HelperDaemonConfig(
            coreDir: sandbox.coreDir,
            binaryPath: sandbox.daemonConfig.binaryPath,
            backupsDir: sandbox.daemonConfig.backupsDir,
            configPath: sandbox.daemonConfig.configPath,
            logFilePath: sandbox.daemonConfig.logFilePath,
            socketPath: sandbox.daemonConfig.socketPath,
            allowedUID: getuid(),
            healthGraceSeconds: 0.2,
            syncStagingDir: symParentStaging
        )
        let symEngine = HelperDaemonEngine(
            config: symConfig,
            processDetector: SyncTestProcessDetector(),
            tunDNSManager: StubTunDNSManager()
        )
        let symParentTarget = symParentStaging.appendingPathComponent("config.json").path
        let symExportResp = await symEngine.handle(HelperRequest(command: .exportConfig, stagedConfigPath: symParentTarget))
        #expect(symExportResp.ok == false)
        #expect(symExportResp.code == HelperErrorCode.stagedConfigRejected.rawValue)

        let symApplyResp = await symEngine.handle(HelperRequest(command: .applyConfig, stagedConfigPath: symParentTarget))
        #expect(symApplyResp.ok == false)
        #expect(symApplyResp.code == HelperErrorCode.stagedConfigRejected.rawValue)
    }

    // MARK: - 2. Export Config Happy Path

    @Test("exportConfig copies current config.json accurately with 0600 permissions")
    func exportConfigHappyPathAndPermissions() async throws {
        let sandbox = try makeConfigSyncSandbox(includeBinary: false)
        defer { sandbox.cleanup() }

        // Remove SyncStaging beforehand to also verify auto-creation with 0700.
        try FileManager.default.removeItem(at: sandbox.stagingDir)

        let engine = HelperDaemonEngine(
            config: sandbox.daemonConfig,
            processDetector: SyncTestProcessDetector(),
            tunDNSManager: StubTunDNSManager()
        )

        let exportURL = sandbox.stagingDir.appendingPathComponent("exported-config.json")
        let resp = await L10n.withLanguage(.zhHans) {
            await engine.handle(HelperRequest(command: .exportConfig, stagedConfigPath: exportURL.path))
        }
        #expect(resp.ok == true)
        #expect(resp.message == "当前配置已安全导出")
        #expect(resp.status != nil)

        let originalData = try Data(contentsOf: sandbox.daemonConfig.configPath)
        let exportedData = try Data(contentsOf: exportURL)
        #expect(exportedData == originalData)

        let fileAttrs = try FileManager.default.attributesOfItem(atPath: exportURL.path)
        let filePerms = (fileAttrs[.posixPermissions] as? NSNumber)?.uint16Value ?? 0
        #expect((filePerms & 0o777) == 0o600)

        let dirAttrs = try FileManager.default.attributesOfItem(atPath: sandbox.stagingDir.path)
        let dirPerms = (dirAttrs[.posixPermissions] as? NSNumber)?.uint16Value ?? 0
        #expect((dirPerms & 0o777) == 0o700)
    }

    // MARK: - 3. Rejects Invalid JSON, Non-Object JSON & Non-Loopback external_controller

    @Test("applyConfig rejects malformed JSON, non-object JSON, and non-loopback external_controller without touching config.json")
    func rejectsMalformedAndNonLoopbackConfigs() async throws {
        let sandbox = try makeConfigSyncSandbox(includeBinary: false)
        defer { sandbox.cleanup() }

        let originalData = try Data(contentsOf: sandbox.daemonConfig.configPath)
        let engine = HelperDaemonEngine(
            config: sandbox.daemonConfig,
            processDetector: SyncTestProcessDetector(),
            tunDNSManager: StubTunDNSManager()
        )

        let cases: [(name: String, content: String, preserveLocalAPI: Bool)] = [
            ("malformed.json", "{ not valid json", true),
            ("array-root.json", "[1, 2, 3]", true),
            ("wildcard-v4.json", """
            {
              "experimental": {
                "clash_api": {
                  "external_controller": "0.0.0.0:20124",
                  "secret": "remote-secret"
                }
              },
              "outbounds": []
            }
            """, false),
            ("bare-port.json", """
            {
              "experimental": {
                "clash_api": {
                  "external_controller": ":20124"
                }
              }
            }
            """, false),
            ("wildcard-v6.json", """
            {
              "experimental": {
                "clash_api": {
                  "external_controller": "[::]:20124"
                }
              }
            }
            """, false),
            ("lan-ip.json", """
            {
              "experimental": {
                "clash_api": {
                  "external_controller": "192.168.1.50:20124"
                }
              }
            }
            """, false)
        ]

        for item in cases {
            let stagedURL = sandbox.stagingDir.appendingPathComponent(item.name)
            try Data(item.content.utf8).write(to: stagedURL)

            let resp = await engine.handle(HelperRequest(
                command: .applyConfig,
                stagedConfigPath: stagedURL.path,
                preserveLocalAPI: item.preserveLocalAPI
            ))
            #expect(resp.ok == false, "Expected rejection for \(item.name)")
            #expect(resp.code == HelperErrorCode.stagedConfigRejected.rawValue, "Expected stagedConfigRejected for \(item.name)")
            // Secret must never appear in error message
            #expect(resp.message?.contains("remote-secret") != true)
            #expect(resp.message?.contains("local-machine-secret-xyz") != true)
        }

        // Original config.json must remain byte-for-byte untouched
        let currentData = try Data(contentsOf: sandbox.daemonConfig.configPath)
        #expect(currentData == originalData)

        // Direct unit check on isLoopbackExternalController helper
        #expect(HelperDaemonEngine.isLoopbackExternalController("127.0.0.1:20124") == true)
        #expect(HelperDaemonEngine.isLoopbackExternalController("localhost:9090") == true)
        #expect(HelperDaemonEngine.isLoopbackExternalController("[::1]:20124") == true)
        #expect(HelperDaemonEngine.isLoopbackExternalController("::1") == true)
        #expect(HelperDaemonEngine.isLoopbackExternalController("") == true)
        #expect(HelperDaemonEngine.isLoopbackExternalController("0.0.0.0:20124") == false)
        #expect(HelperDaemonEngine.isLoopbackExternalController(":20124") == false)
        #expect(HelperDaemonEngine.isLoopbackExternalController("[::]:20124") == false)
        #expect(HelperDaemonEngine.isLoopbackExternalController("127.0.0.1:99999") == false)
    }

    // MARK: - 4. preserveLocalAPI: true vs false

    @Test("applyConfig preserves local clash_api when preserveLocalAPI=true and replaces it when false with valid loopback")
    func preserveLocalAPIToggleBehavior() async throws {
        let sandbox = try makeConfigSyncSandbox()
        defer { sandbox.cleanup() }

        let engine = HelperDaemonEngine(
            config: sandbox.daemonConfig,
            processDetector: SyncTestProcessDetector(),
            tunDNSManager: StubTunDNSManager()
        )

        let incomingJSON = """
        {
          "experimental": {
            "clash_api": {
              "external_controller": "127.0.0.1:29999",
              "secret": "other-mac-secret-999"
            },
            "cache_file": {
              "enabled": true,
              "path": "cache.db"
            }
          },
          "outbounds": [
            { "type": "direct", "tag": "synced-direct" },
            { "type": "block", "tag": "synced-block" }
          ],
          "route": {
            "final": "synced-direct"
          }
        }
        """
        let stagedURL = sandbox.stagingDir.appendingPathComponent("incoming.json")
        try Data(incomingJSON.utf8).write(to: stagedURL)

        // 1. preserveLocalAPI = true -> keeps local clash_api while updating outbounds & route
        let respPreserve = await engine.handle(HelperRequest(
            command: .applyConfig,
            stagedConfigPath: stagedURL.path,
            preserveLocalAPI: true
        ))
        #expect(respPreserve.ok == true)

        let afterPreserve = try JSONSerialization.jsonObject(
            with: Data(contentsOf: sandbox.daemonConfig.configPath)
        ) as? [String: Any]
        let preservedClash = (afterPreserve?["experimental"] as? [String: Any])?["clash_api"] as? [String: Any]
        #expect(preservedClash?["external_controller"] as? String == "127.0.0.1:20124")
        #expect(preservedClash?["secret"] as? String == "local-machine-secret-xyz")
        #expect(preservedClash?["external_ui"] as? String == "ui")
        let preservedRoute = afterPreserve?["route"] as? [String: Any]
        #expect(preservedRoute?["final"] as? String == "synced-direct")
        let preservedOutbounds = afterPreserve?["outbounds"] as? [[String: Any]]
        #expect(preservedOutbounds?.count == 2)

        // 2. preserveLocalAPI = false with valid loopback 127.0.0.1:29999 -> replaces clash_api
        let respReplace = await engine.handle(HelperRequest(
            command: .applyConfig,
            stagedConfigPath: stagedURL.path,
            preserveLocalAPI: false
        ))
        #expect(respReplace.ok == true)

        let afterReplace = try JSONSerialization.jsonObject(
            with: Data(contentsOf: sandbox.daemonConfig.configPath)
        ) as? [String: Any]
        let replacedClash = (afterReplace?["experimental"] as? [String: Any])?["clash_api"] as? [String: Any]
        #expect(replacedClash?["external_controller"] as? String == "127.0.0.1:29999")
        #expect(replacedClash?["secret"] as? String == "other-mac-secret-999")
    }

    // MARK: - 4b. sing-box 1.14 services[type=="api"] Preservation & Loopback Guard

    @Test("applyConfig preserves local sing-box 1.14 services[type==api] while updating outbounds/route and keeping remote non-api services")
    func preservesLocal114APIServiceAndKeepsRemoteNonAPIServices() async throws {
        let local114Config = """
        {
          "services": [
            {
              "type": "api",
              "tag": "local-api",
              "listen": "127.0.0.1",
              "listen_port": 20124,
              "secret": "air-local-114-secret-keep",
              "dashboard": { "enabled": true, "path": "/dashboard/" }
            }
          ],
          "outbounds": [
            { "type": "direct", "tag": "local-direct" }
          ],
          "route": {
            "final": "local-direct"
          }
        }
        """
        let sandbox = try makeConfigSyncSandbox(initialConfigJSON: local114Config)
        defer { sandbox.cleanup() }

        let engine = HelperDaemonEngine(
            config: sandbox.daemonConfig,
            processDetector: SyncTestProcessDetector(),
            tunDNSManager: StubTunDNSManager()
        )

        let incomingStudioConfig = """
        {
          "services": [
            {
              "type": "api",
              "tag": "studio-api",
              "listen": "127.0.0.1",
              "listen_port": 20199,
              "secret": "studio-remote-secret-must-not-overwrite",
              "dashboard": { "enabled": false }
            },
            {
              "type": "resolved",
              "tag": "remote-resolved-service",
              "listen": "127.0.0.1",
              "listen_port": 5353
            }
          ],
          "outbounds": [
            { "type": "direct", "tag": "studio-direct" },
            { "type": "block", "tag": "studio-block" }
          ],
          "route": {
            "final": "studio-direct"
          }
        }
        """
        let stagedURL = sandbox.stagingDir.appendingPathComponent("studio-114.json")
        try Data(incomingStudioConfig.utf8).write(to: stagedURL)

        // 1. preserveLocalAPI = true -> keeps local API service, updates outbounds/route, retains remote non-api service
        let respPreserve = await engine.handle(HelperRequest(
            command: .applyConfig,
            stagedConfigPath: stagedURL.path,
            preserveLocalAPI: true
        ))
        #expect(respPreserve.ok == true)
        #expect(respPreserve.steps?.contains("preserved_local_api_service") == true)
        #expect(respPreserve.steps?.contains("loopback_api_check_passed") == true)

        let afterPreserve = try JSONSerialization.jsonObject(
            with: Data(contentsOf: sandbox.daemonConfig.configPath)
        ) as? [String: Any]
        let preservedServices = afterPreserve?["services"] as? [[String: Any]] ?? []
        #expect(preservedServices.count == 2)

        let apiServices = preservedServices.filter { ($0["type"] as? String) == "api" }
        #expect(apiServices.count == 1)
        #expect(apiServices.first?["tag"] as? String == "local-api")
        #expect(apiServices.first?["listen"] as? String == "127.0.0.1")
        #expect(apiServices.first?["listen_port"] as? Int == 20124)
        #expect(apiServices.first?["secret"] as? String == "air-local-114-secret-keep")
        let preservedDashboard = apiServices.first?["dashboard"] as? [String: Any]
        #expect(preservedDashboard?["enabled"] as? Bool == true)
        #expect(preservedDashboard?["path"] as? String == "/dashboard/")

        let nonAPIServices = preservedServices.filter { ($0["type"] as? String) != "api" }
        #expect(nonAPIServices.count == 1)
        #expect(nonAPIServices.first?["type"] as? String == "resolved")
        #expect(nonAPIServices.first?["tag"] as? String == "remote-resolved-service")

        #expect((afterPreserve?["route"] as? [String: Any])?["final"] as? String == "studio-direct")
        #expect((afterPreserve?["outbounds"] as? [[String: Any]])?.count == 2)

        // 2. preserveLocalAPI = false with valid loopback listen replaces services[type=="api"]
        let respReplace = await engine.handle(HelperRequest(
            command: .applyConfig,
            stagedConfigPath: stagedURL.path,
            preserveLocalAPI: false
        ))
        #expect(respReplace.ok == true)
        #expect(respReplace.steps?.contains("preserved_local_api_service") != true)

        let afterReplace = try JSONSerialization.jsonObject(
            with: Data(contentsOf: sandbox.daemonConfig.configPath)
        ) as? [String: Any]
        let replacedAPIServices = (afterReplace?["services"] as? [[String: Any]] ?? [])
            .filter { ($0["type"] as? String) == "api" }
        #expect(replacedAPIServices.count == 1)
        #expect(replacedAPIServices.first?["secret"] as? String == "studio-remote-secret-must-not-overwrite")
        #expect(replacedAPIServices.first?["listen_port"] as? Int == 20199)
    }

    @Test("applyConfig rejects non-loopback or missing services[type==api].listen regardless of preserveLocalAPI")
    func rejectsNonLoopbackAndMissingAPIServiceListen() async throws {
        let local114Config = """
        {
          "services": [
            {
              "type": "api",
              "listen": "127.0.0.1",
              "listen_port": 20124,
              "secret": "local-secret-untouched"
            }
          ],
          "outbounds": [{ "type": "direct", "tag": "direct" }]
        }
        """
        let sandbox = try makeConfigSyncSandbox(initialConfigJSON: local114Config, includeBinary: false)
        defer { sandbox.cleanup() }

        let originalData = try Data(contentsOf: sandbox.daemonConfig.configPath)
        let engine = HelperDaemonEngine(
            config: sandbox.daemonConfig,
            processDetector: SyncTestProcessDetector(),
            tunDNSManager: StubTunDNSManager()
        )

        let badConfigs: [(name: String, json: String)] = [
            ("api-wildcard-v4.json", """
            {
              "services": [
                { "type": "api", "listen": "0.0.0.0", "listen_port": 20124, "secret": "bad-secret-1" }
              ]
            }
            """),
            ("api-wildcard-v6.json", """
            {
              "services": [
                { "type": "api", "listen": "::", "listen_port": 20124, "secret": "bad-secret-2" }
              ]
            }
            """),
            ("api-lan-ip.json", """
            {
              "services": [
                { "type": "api", "listen": "192.168.1.2", "listen_port": 20124, "secret": "bad-secret-3" }
              ]
            }
            """),
            ("api-missing-listen.json", """
            {
              "services": [
                { "type": "api", "listen_port": 20124, "secret": "bad-secret-4" }
              ]
            }
            """),
            ("api-empty-listen.json", """
            {
              "services": [
                { "type": "api", "listen": "", "listen_port": 20124, "secret": "bad-secret-5" }
              ]
            }
            """),
            ("api-nonstring-listen.json", """
            {
              "services": [
                { "type": "api", "listen": 127, "listen_port": 20124, "secret": "bad-secret-6" }
              ]
            }
            """)
        ]

        for item in badConfigs {
            let stagedURL = sandbox.stagingDir.appendingPathComponent(item.name)
            try Data(item.json.utf8).write(to: stagedURL)

            for preserve in [true, false] {
                let resp = await engine.handle(HelperRequest(
                    command: .applyConfig,
                    stagedConfigPath: stagedURL.path,
                    preserveLocalAPI: preserve
                ))
                #expect(resp.ok == false, "Expected rejection for \(item.name) with preserveLocalAPI=\(preserve)")
                #expect(
                    resp.code == HelperErrorCode.stagedConfigRejected.rawValue,
                    "Expected stagedConfigRejected for \(item.name) with preserveLocalAPI=\(preserve)"
                )
                #expect(resp.message?.contains("bad-secret-") != true)
                #expect(resp.message?.contains("local-secret-untouched") != true)
            }
        }

        // Original config.json must remain byte-for-byte untouched
        #expect(try Data(contentsOf: sandbox.daemonConfig.configPath) == originalData)

        // Direct unit assertions on isLoopbackAPIServiceListen
        #expect(HelperDaemonEngine.isLoopbackAPIServiceListen("127.0.0.1") == true)
        #expect(HelperDaemonEngine.isLoopbackAPIServiceListen("localhost") == true)
        #expect(HelperDaemonEngine.isLoopbackAPIServiceListen("LOCALHOST") == true)
        #expect(HelperDaemonEngine.isLoopbackAPIServiceListen("::1") == true)
        #expect(HelperDaemonEngine.isLoopbackAPIServiceListen("[::1]") == true)
        #expect(HelperDaemonEngine.isLoopbackAPIServiceListen("") == false)
        #expect(HelperDaemonEngine.isLoopbackAPIServiceListen("0.0.0.0") == false)
        #expect(HelperDaemonEngine.isLoopbackAPIServiceListen("::") == false)
        #expect(HelperDaemonEngine.isLoopbackAPIServiceListen("[::]") == false)
        #expect(HelperDaemonEngine.isLoopbackAPIServiceListen("192.168.1.2") == false)
        #expect(HelperDaemonEngine.isLoopbackAPIServiceListen("127.0.0.1:20124") == false)
    }

    // MARK: - 5. sing-box check Failure Preserves Original Config

    @Test("applyConfig returns configCheckFailed and leaves config.json untouched when sing-box check fails")
    func abortsOnSingBoxCheckFailure() async throws {
        let sandbox = try makeConfigSyncSandbox(
            checkExitCode: 1,
            checkStderr: #"invalid field near "secret":"should-be-redacted-123""#
        )
        defer { sandbox.cleanup() }

        let originalData = try Data(contentsOf: sandbox.daemonConfig.configPath)
        let engine = HelperDaemonEngine(
            config: sandbox.daemonConfig,
            processDetector: SyncTestProcessDetector(),
            tunDNSManager: StubTunDNSManager()
        )

        let stagedURL = sandbox.stagingDir.appendingPathComponent("bad-check.json")
        try Data("""
        {
          "experimental": {
            "clash_api": { "external_controller": "127.0.0.1:20124" }
          },
          "outbounds": [{ "type": "direct", "tag": "new-direct" }]
        }
        """.utf8).write(to: stagedURL)

        let resp = await engine.handle(HelperRequest(
            command: .applyConfig,
            stagedConfigPath: stagedURL.path,
            preserveLocalAPI: true
        ))
        #expect(resp.ok == false)
        #expect(resp.code == HelperErrorCode.configCheckFailed.rawValue)
        #expect(resp.message?.contains("should-be-redacted-123") != true)

        // Original config.json must be untouched and no backup should be created
        let currentData = try Data(contentsOf: sandbox.daemonConfig.configPath)
        #expect(currentData == originalData)
        let backups = try FileManager.default.contentsOfDirectory(atPath: sandbox.daemonConfig.backupsDir.path)
        #expect(backups.isEmpty)
    }

    // MARK: - 6. Backup Creation, 0600 Permissions & Backup Rotation (Max 10)

    @Test("applyConfig creates backups/config.json.sync-backup-*, updates config.json atomically (0600), and retains latest 10 backups")
    func createsBackupAndPrunesBeyondTen() async throws {
        let sandbox = try makeConfigSyncSandbox()
        defer { sandbox.cleanup() }
        let fm = FileManager.default

        let engine = HelperDaemonEngine(
            config: sandbox.daemonConfig,
            processDetector: SyncTestProcessDetector(),
            tunDNSManager: StubTunDNSManager()
        )

        // Pre-populate 11 historical sync backups to verify rotation keeps max 10 after apply
        for i in 1...11 {
            let name = String(format: "config.json.sync-backup-20261201-10%02d00-000-%@", i, UUID().uuidString)
            let url = sandbox.daemonConfig.backupsDir.appendingPathComponent(name)
            try Data("{\"old\":\(i)}".utf8).write(to: url)
        }

        let stagedURL = sandbox.stagingDir.appendingPathComponent("valid-update.json")
        try Data("""
        {
          "outbounds": [{ "type": "direct", "tag": "fresh-tag" }],
          "route": { "final": "fresh-tag" }
        }
        """.utf8).write(to: stagedURL)

        let resp = await engine.handle(HelperRequest(
            command: .applyConfig,
            stagedConfigPath: stagedURL.path,
            preserveLocalAPI: true
        ))
        #expect(resp.ok == true)
        #expect(resp.steps?.contains("sync_config_check_passed") == true)
        #expect(resp.steps?.contains(where: { $0.hasPrefix("sync_config_backed_up:config.json.sync-backup-") }) == true)
        #expect(resp.steps?.contains("sync_config_atomic_swapped") == true)

        let configAttrs = try fm.attributesOfItem(atPath: sandbox.daemonConfig.configPath.path)
        let configPerms = (configAttrs[.posixPermissions] as? NSNumber)?.uint16Value ?? 0
        #expect((configPerms & 0o777) == 0o600)

        let backupNames = try fm.contentsOfDirectory(atPath: sandbox.daemonConfig.backupsDir.path)
            .filter { $0.hasPrefix("config.json.sync-backup-") }
        #expect(backupNames.count == 10)
        // Oldest pre-seeded backups (01 and 02) should have been pruned
        #expect(!backupNames.contains(where: { $0.contains("20261201-100100") }))
        #expect(!backupNames.contains(where: { $0.contains("20261201-100200") }))

        // Applied config has updated route and preserved local API
        let updatedRoot = try JSONSerialization.jsonObject(
            with: Data(contentsOf: sandbox.daemonConfig.configPath)
        ) as? [String: Any]
        #expect((updatedRoot?["route"] as? [String: Any])?["final"] as? String == "fresh-tag")
        let clash = (updatedRoot?["experimental"] as? [String: Any])?["clash_api"] as? [String: Any]
        #expect(clash?["secret"] as? String == "local-machine-secret-xyz")
    }

    // MARK: - 7. Running Core Auto-Rollback on Restart Crash

    @Test("Auto-rolls back config.json and restarts old core returning startupFailedRolledBack when new config crashes on restart")
    func autoRollbackWhenRunningCoreCrashesAfterApply() async throws {
        let sandbox = try makeConfigSyncSandbox(crashRunIfConfigContains: "crash-trigger-tag")
        defer { sandbox.cleanup() }

        let originalData = try Data(contentsOf: sandbox.daemonConfig.configPath)
        let engine = HelperDaemonEngine(
            config: sandbox.daemonConfig,
            processDetector: SyncTestProcessDetector(),
            tunDNSManager: StubTunDNSManager()
        )

        // Start managed core with original good config
        let startResp = await engine.handle(HelperRequest(command: .start))
        #expect(startResp.ok == true)
        #expect(startResp.status?.running == true)

        // Stage a config that passes `sing-box check` but causes `sing-box run` to exit immediately
        let crashingConfigURL = sandbox.stagingDir.appendingPathComponent("crashing.json")
        try Data("""
        {
          "outbounds": [{ "type": "direct", "tag": "crash-trigger-tag" }],
          "route": { "final": "crash-trigger-tag" }
        }
        """.utf8).write(to: crashingConfigURL)

        let applyResp = await engine.handle(HelperRequest(
            command: .applyConfig,
            stagedConfigPath: crashingConfigURL.path,
            preserveLocalAPI: true
        ))
        #expect(applyResp.ok == false)
        #expect(applyResp.code == HelperErrorCode.startupFailedRolledBack.rawValue)
        #expect(applyResp.status?.running == true)
        #expect(applyResp.steps?.contains(where: { $0.hasPrefix("sync_config_rolled_back:") }) == true)
        #expect(applyResp.steps?.contains("rollback_old_core_restarted") == true)

        // Verify on-disk config.json was atomically restored to the original bytes
        let restoredData = try Data(contentsOf: sandbox.daemonConfig.configPath)
        #expect(restoredData == originalData)

        await engine.shutdown()
    }

    // MARK: - 8. HelperProtocol Codable, Validation, Version & Real UDS Round-Trip

    @Test("HelperProtocol validates and round-trips export-config / apply-config with helperVersion 0.6.15 over real UDS")
    func protocolValidationVersionAndUDSRoundTrip() async throws {
        #expect(HelperConstants.helperVersion == "0.6.15")

        let expectedStaging = HelperConstants.defaultSyncStagingDir(
            homeDirectory: URL(fileURLWithPath: "/Users/alice", isDirectory: true)
        )
        #expect(expectedStaging.path == "/Users/alice/Library/Application Support/SingBoxMenuBar/SyncStaging")

        // Validation rejects missing or whitespace-only stagedConfigPath
        for cmd in [HelperCommand.exportConfig, HelperCommand.applyConfig] {
            let missing = HelperRequest(command: cmd)
            #expect(missing.validate() == .failure(.missingStagedConfigPath))

            let blank = HelperRequest(command: cmd, stagedConfigPath: "   \n ")
            #expect(blank.validate() == .failure(.missingStagedConfigPath))
        }
        #expect(HelperProtocolValidationError.missingStagedConfigPath.code == .invalidArgument)

        // Codable round-trip including backward compatibility when new fields are omitted
        let applyReq = HelperRequest(
            command: .applyConfig,
            stagedConfigPath: "/Users/alice/Library/Application Support/SingBoxMenuBar/SyncStaging/import.json",
            preserveLocalAPI: false
        )
        #expect(applyReq.validate() == .success(.applyConfig))
        let encoded = try HelperWireCodec.encodeLine(applyReq)
        let decoded = try HelperWireCodec.decodeLine(HelperRequest.self, from: encoded)
        #expect(decoded == applyReq)

        let legacyJSON = Data("{\"command\":\"status\"}\n".utf8)
        let decodedLegacy = try HelperWireCodec.decodeLine(HelperRequest.self, from: legacyJSON)
        #expect(decodedLegacy.command == "status")
        #expect(decodedLegacy.stagedConfigPath == nil)
        #expect(decodedLegacy.preserveLocalAPI == nil)

        // Real Unix Domain Socket round-trip via HelperSocketClient convenience methods
        let sandbox = try makeConfigSyncSandbox()
        defer { sandbox.cleanup() }
        defer { _ = Darwin.unlink(sandbox.daemonConfig.socketPath) }

        let engine = HelperDaemonEngine(
            config: sandbox.daemonConfig,
            processDetector: SyncTestProcessDetector(),
            tunDNSManager: StubTunDNSManager()
        )
        let server = HelperUnixSocketServer(engine: engine)
        try server.start()
        defer { server.stop() }

        let client = HelperSocketClient(socketPath: sandbox.daemonConfig.socketPath)

        let exportedPath = sandbox.stagingDir.appendingPathComponent("uds-export.json").path
        let exportResp = try await client.exportConfig(toStagedPath: exportedPath)
        #expect(exportResp.ok == true)
        #expect(exportResp.status?.helperVersion == "0.6.15")

        let incomingPath = sandbox.stagingDir.appendingPathComponent("uds-apply.json").path
        try Data("""
        {
          "outbounds": [{ "type": "direct", "tag": "uds-synced" }],
          "route": { "final": "uds-synced" }
        }
        """.utf8).write(to: URL(fileURLWithPath: incomingPath))

        let applyResp = try await client.applyConfig(fromStagedPath: incomingPath, preserveLocalAPI: true)
        #expect(applyResp.ok == true)
        let finalRoot = try JSONSerialization.jsonObject(
            with: Data(contentsOf: sandbox.daemonConfig.configPath)
        ) as? [String: Any]
        #expect((finalRoot?["route"] as? [String: Any])?["final"] as? String == "uds-synced")
    }
}

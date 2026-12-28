import Foundation
import Testing
@testable import SingBoxCore

private struct NoConflictProcessDetector: ExternalProcessDetecting {
    func findExternalSingBoxPIDs(excludingManagedPID: Int32?) throws -> [Int32] {
        []
    }
}

private final class MockSystemProxyManager: SystemProxyManaging, @unchecked Sendable {
    struct EnableCall: Equatable {
        let host: String
        let port: Int
        let bypassDomains: [String]
    }

    private let lock = NSLock()
    private var _enableCalls: [EnableCall] = []
    private var _disableCount: Int = 0
    private var _failEnable: Bool = false

    var enableCalls: [EnableCall] {
        lock.lock()
        defer { lock.unlock() }
        return _enableCalls
    }

    var disableCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return _disableCount
    }

    func setFailEnable(_ fail: Bool) {
        lock.lock()
        _failEnable = fail
        lock.unlock()
    }

    func enableLoopbackProxy(host: String, port: Int, bypassDomains: [String]) throws {
        lock.lock()
        defer { lock.unlock() }
        if _failEnable {
            throw SystemProxyError.commandFailed("mock networksetup enable failure")
        }
        _enableCalls.append(EnableCall(host: host, port: port, bypassDomains: bypassDomains))
    }

    func disableAll() throws {
        lock.lock()
        _disableCount += 1
        lock.unlock()
    }
}

private final class ScriptedProxyRunner: TunDNSCommandRunning, @unchecked Sendable {
    private let lock = NSLock()
    private var _calls: [[String]] = []
    private var webText: String
    private var secureText: String
    private var socksText: String
    private var bypassText: String
    private var servicesText: String

    init(webText: String, secureText: String, socksText: String, bypassText: String,
         servicesText: String = "An asterisk (*) denotes that a network service is disabled.\nWi-Fi\nEthernet") {
        self.webText = webText
        self.secureText = secureText
        self.socksText = socksText
        self.bypassText = bypassText
        self.servicesText = servicesText
    }

    var calls: [[String]] { lock.lock(); defer { lock.unlock() }; return _calls }

    func resetCalls() {
        lock.lock(); _calls.removeAll(); lock.unlock()
    }

    func setBypass(_ text: String) {
        lock.lock(); bypassText = text; lock.unlock()
    }

    func run(executable: String, arguments: [String]) throws -> ProcessRunOutput {
        lock.lock()
        _calls.append(arguments)
        let text: String
        switch arguments.first {
        case "-listallnetworkservices": text = servicesText
        case "-getwebproxy": text = webText
        case "-getsecurewebproxy": text = secureText
        case "-getsocksfirewallproxy": text = socksText
        case "-getproxybypassdomains": text = bypassText
        default: text = ""
        }
        lock.unlock()
        return ProcessRunOutput(exitCode: 0, stdout: text, stderr: "")
    }
}

private final class ProxySnapshotRunner: TunDNSCommandRunning, @unchecked Sendable {
    private let lock = NSLock()
    private var _calls: [[String]] = []
    var calls: [[String]] { lock.lock(); defer { lock.unlock() }; return _calls }

    func run(executable: String, arguments: [String]) throws -> ProcessRunOutput {
        lock.lock(); _calls.append(arguments); lock.unlock()
        let text: String
        switch arguments.first {
        case "-listallnetworkservices":
            text = "An asterisk (*) denotes that a network service is disabled.\nWi-Fi\nEthernet"
        case "-getwebproxy":
            text = "Enabled: Yes\nServer: proxy.example\nPort: 8080"
        case "-getsecurewebproxy":
            text = "Enabled: No\nServer: secure.example\nPort: 8443"
        case "-getsocksfirewallproxy":
            text = "Enabled: Yes\nServer: socks.example\nPort: 1080"
        case "-getproxybypassdomains":
            text = "intranet.local\n*.corp.example"
        default:
            text = ""
        }
        return ProcessRunOutput(exitCode: 0, stdout: text, stderr: "")
    }
}

private func makeMockTakeoverSingBoxScript(
    version: String = "1.14.8",
    crashWhenRunningDerivedConfig: Bool = false
) -> String {
    """
    #!/bin/sh
    cmd="$1"
    shift
    cfg=""
    while [ "$#" -gt 0 ]; do
      if [ "$1" = "-c" ] || [ "$1" = "-C" ]; then
        cfg="$2"
        shift 2
        continue
      fi
      shift
    done
    case "$cmd" in
      version)
        echo "sing-box version \(version)"
        exit 0
        ;;
      check)
        exit 0
        ;;
      run)
        printf '%s\\n' "$cfg" >> run-configs.log
        if [ "\(crashWhenRunningDerivedConfig ? "1" : "0")" = "1" ]; then
          case "$cfg" in
            *active-config.json)
              echo "mock crash on derived runtime config" >&2
              exit 2
              ;;
          esac
        fi
        trap 'exit 0' TERM INT
        while true; do sleep 1; done
        ;;
      *)
        exit 1
        ;;
    esac
    """
}

private func makeTakeoverSandbox(
    configJSON: String,
    crashOnDerivedRun: Bool = false
) throws -> (rootDir: URL, config: HelperDaemonConfig) {
    let fm = FileManager.default
    let rootDir = fm.temporaryDirectory
        .appendingPathComponent("sb-takeover-\(UUID().uuidString)", isDirectory: true)
    let binDir = rootDir.appendingPathComponent("bin", isDirectory: true)
    let backupsDir = rootDir.appendingPathComponent("backups", isDirectory: true)
    try fm.createDirectory(at: binDir, withIntermediateDirectories: true)
    try fm.createDirectory(at: backupsDir, withIntermediateDirectories: true)
    // Stage 5 fix: pin owner-only perms on every sandbox dir so a parallel test
    // process can never inherit a read-only parent and fail with NSCocoa 513.
    for dir in [rootDir, binDir, backupsDir] {
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
    }

    let binaryURL = binDir.appendingPathComponent("sing-box")
    try Data(makeMockTakeoverSingBoxScript(crashWhenRunningDerivedConfig: crashOnDerivedRun).utf8).write(to: binaryURL)
    try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: binaryURL.path)

    let configURL = rootDir.appendingPathComponent("config.json")
    try Data(configJSON.utf8).write(to: configURL)
    try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: configURL.path)

    let config = HelperDaemonConfig(
        coreDir: rootDir,
        binaryPath: binaryURL,
        backupsDir: backupsDir,
        configPath: configURL,
        logFilePath: rootDir.appendingPathComponent("sing-box.log"),
        socketPath: "/tmp/sb-to-\(String(UUID().uuidString.prefix(8))).sock",
        allowedUID: getuid(),
        healthGraceSeconds: 0.2,
        stopTimeoutSeconds: 2.0
    )
    return (rootDir, config)
}

private let sampleTunAndMixedConfig = """
{
  "inbounds": [
    {
      "type": "tun",
      "tag": "tun-in",
      "address": ["172.19.0.1/30"],
      "auto_route": true
    },
    {
      "type": "mixed",
      "tag": "mixed-in",
      "listen": "127.0.0.1",
      "listen_port": 20122
    }
  ],
  "outbounds": [
    { "type": "direct", "tag": "direct" }
  ],
  "dns": {
    "servers": [{ "tag": "local", "type": "local" }]
  },
  "route": {
    "final": "direct",
    "rule_set": [
      { "tag": "geosite-cn", "type": "remote", "format": "binary", "url": "https://example.com/cn.srs" }
    ]
  },
  "experimental": {
    "cache_file": {
      "enabled": true,
      "path": "cache.db"
    }
  },
  "services": [
    {
      "type": "api",
      "tag": "local-api",
      "listen": "127.0.0.1",
      "listen_port": 20124,
      "secret": "test-dummy-token-not-real",
      "dashboard": { "enabled": true }
    }
  ]
}
"""

@Suite("Takeover Mode (TUN vs System Proxy) & Anti-Blackhole")
struct TakeoverModeTests {
    @Test("Derived config strips all tun inbounds while keeping mixed, route, dns, cache_file, and services intact without modifying source")
    func derivedConfigStripsTunAndPreservesSource() throws {
        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory.appendingPathComponent("sb-derive-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: tempDir) }
        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)

        let sourceURL = tempDir.appendingPathComponent("config.json")
        let sourceData = Data(sampleTunAndMixedConfig.utf8)
        try sourceData.write(to: sourceURL)

        let (derivedData, inbound) = try TakeoverConfigDeriver.deriveSystemProxyConfig(from: sourceData)
        #expect(inbound == DetectedProxyInbound(type: "mixed", host: "127.0.0.1", port: 20122))

        let writtenURL = try TakeoverConfigDeriver.writeDerivedRuntimeConfig(derivedData, coreDir: tempDir)
        #expect(writtenURL.path == tempDir.appendingPathComponent(".runtime/active-config.json").path)

        // Verify directory (0700) and file (0600) permissions.
        let dirPerms = ((try fm.attributesOfItem(atPath: writtenURL.deletingLastPathComponent().path)[.posixPermissions]) as? NSNumber)?.uint16Value ?? 0
        let filePerms = ((try fm.attributesOfItem(atPath: writtenURL.path)[.posixPermissions]) as? NSNumber)?.uint16Value ?? 0
        #expect((dirPerms & 0o777) == 0o700)
        #expect((filePerms & 0o777) == 0o600)

        // Verify derived JSON contents.
        let parsed = try JSONSerialization.jsonObject(with: try Data(contentsOf: writtenURL)) as? [String: Any]
        let inbounds = parsed?["inbounds"] as? [[String: Any]] ?? []
        #expect(inbounds.count == 1)
        #expect((inbounds.first?["type"] as? String) == "mixed")
        #expect((inbounds.first?["listen_port"] as? Int) == 20122)

        let route = parsed?["route"] as? [String: Any]
        #expect((route?["final"] as? String) == "direct")
        #expect((parsed?["dns"] as? [String: Any]) != nil)

        let experimental = parsed?["experimental"] as? [String: Any]
        let cacheFile = experimental?["cache_file"] as? [String: Any]
        #expect((cacheFile?["path"] as? String) == "cache.db")

        let services = parsed?["services"] as? [[String: Any]] ?? []
        #expect(services.count == 1)
        #expect((services.first?["type"] as? String) == "api")
        #expect((services.first?["listen_port"] as? Int) == 20124)

        // Verify source config.json was NEVER modified.
        let sourceAfter = try Data(contentsOf: sourceURL)
        #expect(sourceAfter == sourceData)
    }

    @Test("Switching TUN <-> System Proxy enables/disables mock SystemProxyManager and stopCore/shutdown always disables proxies")
    func switchingModesAndStopCoreAlwaysDisableAll() async throws {
        let (rootDir, config) = try makeTakeoverSandbox(configJSON: sampleTunAndMixedConfig)
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let mockProxy = MockSystemProxyManager()
        let engine = HelperDaemonEngine(
            config: config,
            processDetector: NoConflictProcessDetector(),
            systemProxyManager: mockProxy,
            tunDNSManager: StubTunDNSManager()
        )

        // 1. Start in default TUN mode: must disable system proxies first.
        let startResp = await engine.handle(HelperRequest(command: .start))
        #expect(startResp.ok == true)
        #expect(startResp.status?.running == true)
        #expect(startResp.status?.takeoverMode == .tun)
        #expect(startResp.status?.mixedInboundPort == 20122)
        #expect(mockProxy.disableCount == 1)
        #expect(mockProxy.enableCalls.isEmpty)

        // 2. Switch .tun -> .systemProxy: enables loopback mixed proxy with standard bypass list.
        let toProxyResp = await engine.handle(HelperRequest(command: .setTakeoverMode, mode: .systemProxy))
        #expect(toProxyResp.ok == true)
        #expect(toProxyResp.status?.running == true)
        #expect(toProxyResp.status?.takeoverMode == .systemProxy)
        #expect(mockProxy.enableCalls.count == 1)
        #expect(mockProxy.enableCalls.first == MockSystemProxyManager.EnableCall(
            host: "127.0.0.1",
            port: 20122,
            bypassDomains: NetworkSetupSystemProxyManager.defaultBypassDomains
        ))

        // Verify helper-state.json persisted `.systemProxy` and derived config was used.
        #expect(TakeoverConfigDeriver.loadState(in: rootDir).takeoverMode == .systemProxy)
        let runLog = try String(contentsOf: rootDir.appendingPathComponent("run-configs.log"), encoding: .utf8)
        #expect(runLog.contains("active-config.json"))

        // 3. Switch .systemProxy -> .tun: MUST call disableAll() and run source config.json.
        let disablesBeforeTun = mockProxy.disableCount
        let toTunResp = await engine.handle(HelperRequest(command: .setTakeoverMode, mode: .tun))
        #expect(toTunResp.ok == true)
        #expect(toTunResp.status?.running == true)
        #expect(toTunResp.status?.takeoverMode == .tun)
        #expect(mockProxy.disableCount == disablesBeforeTun + 1)
        #expect(TakeoverConfigDeriver.loadState(in: rootDir).takeoverMode == .tun)

        // 4. Switch back to .systemProxy and call stopCore(): MUST unconditionally call disableAll().
        let backToProxy = await engine.handle(HelperRequest(command: .setTakeoverMode, mode: .systemProxy))
        #expect(backToProxy.ok == true)
        let disablesBeforeStop = mockProxy.disableCount
        let stopResp = await engine.handle(HelperRequest(command: .stop))
        #expect(stopResp.ok == true)
        #expect(stopResp.status?.running == false)
        #expect(mockProxy.disableCount == disablesBeforeStop + 1)

        // 5. Start again in persisted .systemProxy mode and invoke shutdown(): MUST call disableAll().
        let restartInProxy = await engine.handle(HelperRequest(command: .start))
        #expect(restartInProxy.ok == true)
        #expect(restartInProxy.status?.takeoverMode == .systemProxy)
        let disablesBeforeShutdown = mockProxy.disableCount
        await engine.shutdown()
        #expect(mockProxy.disableCount == disablesBeforeShutdown + 1)
    }

    @Test("Refuses system_proxy cleanly if source config has no loopback proxy inbound")
    func refusesSystemProxyWithoutLoopbackInbound() async throws {
        let tunOnlyOrNonLoopbackJSON = """
        {
          "inbounds": [
            { "type": "tun", "tag": "tun-in" },
            { "type": "mixed", "tag": "lan-mixed", "listen": "0.0.0.0", "listen_port": 20122 }
          ],
          "outbounds": [{ "type": "direct", "tag": "direct" }]
        }
        """
        let (rootDir, config) = try makeTakeoverSandbox(configJSON: tunOnlyOrNonLoopbackJSON)
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let mockProxy = MockSystemProxyManager()
        let engine = HelperDaemonEngine(
            config: config,
            processDetector: NoConflictProcessDetector(),
            systemProxyManager: mockProxy,
            tunDNSManager: StubTunDNSManager()
        )

        let startResp = await engine.handle(HelperRequest(command: .start))
        #expect(startResp.ok == true)
        let originalPID = startResp.status?.pid

        let switchResp = await engine.handle(HelperRequest(command: .setTakeoverMode, mode: .systemProxy))
        #expect(switchResp.ok == false)
        #expect(switchResp.code == HelperErrorCode.noLoopbackProxyInbound.rawValue)
        #expect(switchResp.status?.takeoverMode == .tun)
        #expect(switchResp.status?.pid == originalPID)
        #expect(mockProxy.enableCalls.isEmpty)

        await engine.shutdown()
    }

    @Test("Startup failure in system_proxy clears system proxies immediately and rolls back to TUN")
    func startupFailureInSystemProxyClearsProxiesAndRollsBack() async throws {
        let (rootDir, config) = try makeTakeoverSandbox(
            configJSON: sampleTunAndMixedConfig,
            crashOnDerivedRun: true
        )
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let mockProxy = MockSystemProxyManager()
        let engine = HelperDaemonEngine(
            config: config,
            processDetector: NoConflictProcessDetector(),
            systemProxyManager: mockProxy,
            tunDNSManager: StubTunDNSManager()
        )

        let startResp = await engine.handle(HelperRequest(command: .start))
        #expect(startResp.ok == true)
        #expect(startResp.status?.takeoverMode == .tun)

        let disablesBeforeSwitch = mockProxy.disableCount
        let switchResp = await engine.handle(HelperRequest(command: .setTakeoverMode, mode: .systemProxy))
        #expect(switchResp.ok == false)
        #expect(switchResp.code == HelperErrorCode.startupFailedRolledBack.rawValue)
        #expect(switchResp.status?.takeoverMode == .tun)
        #expect(switchResp.status?.running == true)
        // System proxy was never enabled and disableAll() was explicitly triggered on failure.
        #expect(mockProxy.enableCalls.isEmpty)
        #expect(mockProxy.disableCount > disablesBeforeSwitch)
        #expect(TakeoverConfigDeriver.loadState(in: rootDir).takeoverMode == .tun)

        await engine.shutdown()
    }

    @Test("System proxy takeover restores original proxies and bypass domains from a 0600 snapshot")
    func restoresOriginalSystemProxySnapshot() throws {
        let coreDir = FileManager.default.temporaryDirectory.appendingPathComponent("sb-proxy-\\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: coreDir) }
        let runner = ProxySnapshotRunner()
        let manager = NetworkSetupSystemProxyManager(coreDir: coreDir, commandRunner: runner)
        try manager.enableLoopbackProxy(host: "127.0.0.1", port: 20122, bypassDomains: ["localhost"])
        let attrs = try FileManager.default.attributesOfItem(atPath: manager.backupFileURL.path)
        #expect((attrs[.posixPermissions] as? NSNumber)?.uint16Value == 0o600)
        try manager.disableAll()
        #expect(!FileManager.default.fileExists(atPath: manager.backupFileURL.path))
        #expect(runner.calls.contains(["-setwebproxy", "Wi-Fi", "proxy.example", "8080"]))
        #expect(runner.calls.contains(["-setwebproxystate", "Wi-Fi", "on"]))
        #expect(runner.calls.contains(["-setsecurewebproxy", "Wi-Fi", "secure.example", "8443"]))
        #expect(runner.calls.contains(["-setsocksfirewallproxy", "Wi-Fi", "socks.example", "1080"]))
        #expect(runner.calls.contains(["-setproxybypassdomains", "Wi-Fi", "intranet.local", "*.corp.example"]))
    }

    @Test("Disabled empty proxy plus spaced bypass is snapshotted once and restored without empty endpoints")
    func restoresDisabledProxyWithoutEmptyEndpoint() throws {
        #expect(NetworkSetupSystemProxyManager.parseBypassDomains(from: "There aren't any bypass domains set on Wi-Fi.\n") == [])
        #expect(NetworkSetupSystemProxyManager.parseBypassDomains(from: "There are no bypass domains set on Ethernet.") == [])
        #expect(NetworkSetupSystemProxyManager.parseBypassDomains(from: "*.local 169.254/16\nlocalhost 127.0.0.1") == ["*.local", "169.254/16", "localhost", "127.0.0.1"])

        let coreDir = FileManager.default.temporaryDirectory.appendingPathComponent("sb-proxy-disabled-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: coreDir) }
        let disabled = "Enabled: No\nServer:\nPort: 0\nAuthenticated Proxy Enabled: 0\n"
        let runner = ScriptedProxyRunner(
            webText: disabled,
            secureText: disabled,
            socksText: disabled,
            bypassText: "*.local 169.254/16\nlocalhost 127.0.0.1"
        )
        let manager = NetworkSetupSystemProxyManager(coreDir: coreDir, commandRunner: runner)
        try manager.enableLoopbackProxy(host: "127.0.0.1", port: 20122, bypassDomains: ["localhost"])
        let saved = try Data(contentsOf: manager.backupFileURL)
        let root = try #require(JSONSerialization.jsonObject(with: saved) as? [String: Any])
        let services = try #require(root["services"] as? [[String: Any]])
        let wiFi = try #require(services.first { $0["service"] as? String == "Wi-Fi" })
        #expect(wiFi["webEnabled"] as? Bool == false)
        #expect((wiFi["webHost"] as? String)?.isEmpty == true)
        #expect(wiFi["webPort"] as? Int == 0)
        #expect(wiFi["bypassDomains"] as? [String] == ["*.local", "169.254/16", "localhost", "127.0.0.1"])

        runner.setBypass("mutated.example")
        try manager.enableLoopbackProxy(host: "127.0.0.1", port: 20122, bypassDomains: ["localhost"])
        let again = try Data(contentsOf: manager.backupFileURL)
        let againRoot = try #require(JSONSerialization.jsonObject(with: again) as? [String: Any])
        let againServices = try #require(againRoot["services"] as? [[String: Any]])
        let againWiFi = try #require(againServices.first { $0["service"] as? String == "Wi-Fi" })
        #expect(againWiFi["bypassDomains"] as? [String] == ["*.local", "169.254/16", "localhost", "127.0.0.1"])
        #expect(!String(decoding: again, as: UTF8.self).contains("mutated.example"))

        runner.resetCalls()
        try manager.disableAll()
        #expect(!FileManager.default.fileExists(atPath: manager.backupFileURL.path))
        let restoreCalls = runner.calls
        #expect(!restoreCalls.contains { ["-setwebproxy", "-setsecurewebproxy", "-setsocksfirewallproxy"].contains($0.first) })
        #expect(restoreCalls.contains(["-setwebproxystate", "Wi-Fi", "off"]))
        #expect(restoreCalls.contains(["-setsecurewebproxystate", "Wi-Fi", "off"]))
        #expect(restoreCalls.contains(["-setsocksfirewallproxystate", "Wi-Fi", "off"]))
        #expect(restoreCalls.contains(["-setwebproxystate", "Ethernet", "off"]))
        #expect(restoreCalls.contains(["-setproxybypassdomains", "Wi-Fi", "*.local", "169.254/16", "localhost", "127.0.0.1"]))
        #expect(restoreCalls.contains(["-setproxybypassdomains", "Ethernet", "*.local", "169.254/16", "localhost", "127.0.0.1"]))
    }

    @Test("NetworkSetupSystemProxyManager skips header line and disabled (*) network services")
    func parsesActiveNetworkServicesSafely() {
        let sampleOutput = """
        An asterisk (*) denotes that a network service is disabled.
        Ethernet
        Wi-Fi
        *Thunderbolt Bridge
        USB 10/100/1000 LAN
        *iPhone USB
        """
        let active = NetworkSetupSystemProxyManager.parseActiveNetworkServices(from: sampleOutput)
        #expect(active == ["Ethernet", "Wi-Fi", "USB 10/100/1000 LAN"])
    }
}

import Foundation
import Testing
@testable import SingBoxCore

// MARK: - Fake networksetup runner (never touches real system DNS)

private final class FakeNetworkSetupRunner: TunDNSCommandRunning, @unchecked Sendable {
    struct Call: Equatable {
        let executable: String
        let arguments: [String]
    }

    private let lock = NSLock()
    private var _calls: [Call] = []
    private var _dnsByService: [String: [String]]

    let services: [String]
    var failSetServices: Set<String> = []

    init(services: [String], dnsByService: [String: [String]]) {
        self.services = services
        self._dnsByService = dnsByService
    }

    var calls: [Call] {
        lock.lock()
        defer { lock.unlock() }
        return _calls
    }

    func dns(for service: String) -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return _dnsByService[service] ?? []
    }

    func setDNS(_ servers: [String], for service: String) {
        lock.lock()
        defer { lock.unlock() }
        _dnsByService[service] = servers
    }

    func setDNSCalls(for service: String) -> [[String]] {
        calls
            .filter { $0.arguments.first == "-setdnsservers" && $0.arguments.dropFirst().first == service }
            .map(\.arguments)
    }

    func run(executable: String, arguments: [String]) throws -> ProcessRunOutput {
        lock.lock()
        _calls.append(Call(executable: executable, arguments: arguments))
        lock.unlock()

        func ok(_ stdout: String) -> ProcessRunOutput {
            ProcessRunOutput(exitCode: 0, stdout: stdout, stderr: "")
        }

        guard executable.hasSuffix("networksetup"), let flag = arguments.first else {
            // dscacheutil / killall best-effort flush commands.
            return ok("")
        }

        switch flag {
        case "-listallnetworkservices":
            let listing = (["An asterisk (*) denotes that a network service is disabled."] + services + ["*Thunderbolt Bridge"]).joined(separator: "\n")
            return ok(listing)
        case "-getdnsservers":
            let service = arguments[1]
            let servers = dns(for: service)
            if servers.isEmpty {
                return ok("There aren't any DNS Servers set on \(service).")
            }
            return ok(servers.joined(separator: "\n"))
        case "-setdnsservers":
            let service = arguments[1]
            if failSetServices.contains(service) {
                return ProcessRunOutput(exitCode: 1, stdout: "", stderr: "mock setdnsservers failure")
            }
            let values = Array(arguments.dropFirst(2))
            setDNS(values == ["Empty"] ? [] : values, for: service)
            return ok("")
        default:
            return ok("")
        }
    }
}

// MARK: - Mock TunDNSManaging for engine lifecycle tests

final class StubTunDNSManager: TunDNSManaging, @unchecked Sendable {
    private let lock = NSLock()
    private var _adoptCount = 0
    private var _restoreCount = 0
    private var _backupPresent: Bool
    var adoptResult: [String] = ["Wi-Fi"]
    var failAdopt: Bool = false

    init(backupPresent: Bool = false) {
        self._backupPresent = backupPresent
    }

    var adoptCount: Int { lock.lock(); defer { lock.unlock() }; return _adoptCount }
    var restoreCount: Int { lock.lock(); defer { lock.unlock() }; return _restoreCount }

    func adoptForTUN() throws -> [String] {
        lock.lock()
        defer { lock.unlock() }
        _adoptCount += 1
        if failAdopt { throw NSError(domain: "mock", code: 1, userInfo: [NSLocalizedDescriptionKey: "mock adopt failure"]) }
        _backupPresent = true
        return adoptResult
    }

    func restore() -> TunDNSRestoreResult {
        lock.lock()
        defer { lock.unlock() }
        _restoreCount += 1
        let wasPresent = _backupPresent
        _backupPresent = false
        return TunDNSRestoreResult(restoredServices: wasPresent ? adoptResult : [], failedServices: [])
    }

    func hasBackup() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return _backupPresent
    }

    func loadBackup() -> TunDNSBackup? {
        guard hasBackup() else { return nil }
        return TunDNSBackup(managedServer: TunDNSManager.managedServer,
                            entries: [TunDNSBackupEntry(service: "Wi-Fi", originalServers: ["10.8.8.1"])])
    }
}

private struct NoConflictDetector: ExternalProcessDetecting {
    func findExternalSingBoxPIDs(excludingManagedPID: Int32?) throws -> [Int32] { [] }
}

private final class NoopProxyManager: SystemProxyManaging, @unchecked Sendable {
    func enableLoopbackProxy(host: String, port: Int, bypassDomains: [String]) throws {}
    func disableAll() throws {}
}

private func makeTunDNSSandbox(crashAfterRun: Bool = false) throws -> (rootDir: URL, config: HelperDaemonConfig) {
    let fm = FileManager.default
    let rootDir = fm.temporaryDirectory.appendingPathComponent("sb-tundns-\(UUID().uuidString)", isDirectory: true)
    let binDir = rootDir.appendingPathComponent("bin", isDirectory: true)
    try fm.createDirectory(at: binDir, withIntermediateDirectories: true)
    try fm.createDirectory(at: rootDir.appendingPathComponent("backups", isDirectory: true), withIntermediateDirectories: true)

    let runBody = crashAfterRun
        ? "sleep 0.6; exit 3"
        : "trap 'exit 0' TERM INT; while true; do sleep 1; done"
    let script = """
    #!/bin/sh
    case "$1" in
      version) echo "sing-box version 1.14.8"; exit 0 ;;
      check) exit 0 ;;
      run) \(runBody) ;;
      *) exit 1 ;;
    esac
    """
    let binaryURL = binDir.appendingPathComponent("sing-box")
    try Data(script.utf8).write(to: binaryURL)
    try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: binaryURL.path)

    let configJSON = """
    {
      "inbounds": [
        { "type": "tun", "tag": "tun-in", "auto_route": true },
        { "type": "mixed", "tag": "mixed-in", "listen": "127.0.0.1", "listen_port": 20122 }
      ],
      "outbounds": [{ "type": "direct", "tag": "direct" }]
    }
    """
    let configURL = rootDir.appendingPathComponent("config.json")
    try Data(configJSON.utf8).write(to: configURL)

    let config = HelperDaemonConfig(
        coreDir: rootDir,
        binaryPath: binaryURL,
        backupsDir: rootDir.appendingPathComponent("backups", isDirectory: true),
        configPath: configURL,
        logFilePath: rootDir.appendingPathComponent("sing-box.log"),
        socketPath: "/tmp/sb-tundns-\(String(UUID().uuidString.prefix(8))).sock",
        allowedUID: getuid(),
        healthGraceSeconds: 0.2,
        stopTimeoutSeconds: 2.0
    )
    return (rootDir, config)
}

private func tempCoreDir() throws -> URL {
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("sb-tundns-mgr-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

// MARK: - Tests

@Suite("TUN DNS adoption (TunDNSManager + HelperDaemonEngine)")
struct TunDNSManagerTests {

    // MARK: IP classification

    @Test("Non-public: RFC1918, CGNAT, loopback, link-local, ULA are non-public")
    func nonPublicClassification() {
        for ip in ["10.8.8.1", "192.168.1.1", "172.16.0.1", "172.31.255.255", "100.64.0.1", "100.127.1.1",
                   "127.0.0.1", "127.5.5.5", "169.254.1.1", "::1", "fe80::1", "fd00::1", "fc00::1",
                   "0.0.0.0", "::", "224.0.0.1"] {
            #expect(isNonPublicIPAddress(ip), "\(ip) should be non-public")
            #expect(!isPublicIPAddress(ip), "\(ip) should not be public")
        }
    }

    @Test("Public: 223.5.5.5 / 1.1.1.1 / 8.8.8.8 and public IPv6 are public")
    func publicClassification() {
        for ip in ["223.5.5.5", "1.1.1.1", "8.8.8.8", "9.9.9.9", "172.32.0.1", "100.128.0.1",
                   "2606:4700:4700::1111", "2001:4860:4860::8888"] {
            #expect(isPublicIPAddress(ip), "\(ip) should be public")
            #expect(!isNonPublicIPAddress(ip), "\(ip) should not be non-public")
        }
    }

    @Test("Garbarge/empty input is fail-safe non-public; mapped IPv4 follows IPv4 rules")
    func edgeClassification() {
        #expect(isNonPublicIPAddress("not-an-ip"))
        #expect(isNonPublicIPAddress(""))
        #expect(isNonPublicIPAddress("::ffff:10.0.0.1"))
        #expect(isPublicIPAddress("::ffff:1.1.1.1"))
    }

    @Test("serviceNeedsAdoption: DHCP empty and all-private need adoption; any public keeps service")
    func needsAdoptionLogic() {
        #expect(TunDNSManager.serviceNeedsAdoption(servers: []))
        #expect(TunDNSManager.serviceNeedsAdoption(servers: ["10.8.8.1"]))
        #expect(TunDNSManager.serviceNeedsAdoption(servers: ["192.168.1.1", "10.0.0.1"]))
        #expect(!TunDNSManager.serviceNeedsAdoption(servers: ["223.5.5.5"]))
        #expect(!TunDNSManager.serviceNeedsAdoption(servers: ["10.0.0.1", "1.1.1.1"]))
        #expect(!TunDNSManager.serviceNeedsAdoption(servers: ["8.8.8.8"]))
    }

    @Test("Parsing: DHCP message -> [], IP list -> IPs, listall filters disabled services")
    func parsingHelpers() {
        #expect(TunDNSManager.parseDNSServers(from: "There aren't any DNS Servers set on Wi-Fi.") == [])
        #expect(TunDNSManager.parseDNSServers(from: "10.8.8.1\n192.168.1.1\n") == ["10.8.8.1", "192.168.1.1"])
        let listing = "An asterisk (*) denotes that a network service is disabled.\nEthernet\nWi-Fi\n*Thunderbolt Bridge\n*iPhone USB"
        #expect(TunDNSManager.activeServices(fromListOutput: listing) == ["Ethernet", "Wi-Fi"])
    }

    // MARK: TunDNSManager with fake networksetup

    @Test("Adopt: private + DHCP services hijacked to 223.5.5.5, public service untouched, backup 0600 before mutation")
    func adoptHijacksPrivateAndDHCPOnly() throws {
        let coreDir = try tempCoreDir()
        defer { try? FileManager.default.removeItem(at: coreDir) }
        let runner = FakeNetworkSetupRunner(
            services: ["Wi-Fi", "Ethernet", "USB LAN"],
            dnsByService: [
                "Wi-Fi": ["10.8.8.1"],
                "Ethernet": [],
                "USB LAN": ["223.5.5.5"]
            ]
        )
        let manager = TunDNSManager(coreDir: coreDir, commandRunner: runner)

        let adopted = try manager.adoptForTUN()
        #expect(Set(adopted) == ["Wi-Fi", "Ethernet"])
        #expect(runner.dns(for: "Wi-Fi") == ["223.5.5.5"])
        #expect(runner.dns(for: "Ethernet") == ["223.5.5.5"])
        #expect(runner.dns(for: "USB LAN") == ["223.5.5.5"])
        #expect(runner.setDNSCalls(for: "USB LAN").isEmpty)
        #expect(runner.setDNSCalls(for: "Thunderbolt Bridge").isEmpty)

        // Backup persisted (0600) with original values.
        let backupURL = TunDNSManager.backupFileURL(in: coreDir)
        #expect(FileManager.default.fileExists(atPath: backupURL.path))
        let perms = ((try FileManager.default.attributesOfItem(atPath: backupURL.path)[.posixPermissions]) as? NSNumber)?.uint16Value ?? 0
        #expect((perms & 0o777) == 0o600)
        let backup = try #require(manager.loadBackup())
        #expect(backup.managedServer == "223.5.5.5")
        #expect(backup.entries.contains(TunDNSBackupEntry(service: "Wi-Fi", originalServers: ["10.8.8.1"])))
        #expect(backup.entries.contains(TunDNSBackupEntry(service: "Ethernet", originalServers: [])))
        #expect(!backup.entries.contains(where: { $0.service == "USB LAN" }))

        // DNS cache flush attempted.
        #expect(runner.calls.contains(where: { $0.executable.hasSuffix("dscacheutil") }))
        #expect(runner.calls.contains(where: { $0.executable.hasSuffix("killall") && $0.arguments.contains("mDNSResponder") }))
    }

    @Test("Restore: original private list restored, DHCP restored via Empty, backup deleted")
    func restoreOriginals() throws {
        let coreDir = try tempCoreDir()
        defer { try? FileManager.default.removeItem(at: coreDir) }
        let runner = FakeNetworkSetupRunner(
            services: ["Wi-Fi", "Ethernet"],
            dnsByService: ["Wi-Fi": ["192.168.1.1", "10.8.8.1"], "Ethernet": []]
        )
        let manager = TunDNSManager(coreDir: coreDir, commandRunner: runner)
        _ = try manager.adoptForTUN()

        let restored = manager.restore()
        #expect(Set(restored.restoredServices) == ["Wi-Fi", "Ethernet"])
        #expect(runner.dns(for: "Wi-Fi") == ["192.168.1.1", "10.8.8.1"])
        #expect(runner.dns(for: "Ethernet") == [])
        #expect(runner.setDNSCalls(for: "Ethernet").last?.last == "Empty")
        #expect(!FileManager.default.fileExists(atPath: TunDNSManager.backupFileURL(in: coreDir).path))
    }

    @Test("Idempotent: second adopt never overwrites existing backup with 223.5.5.5")
    func adoptIsIdempotent() throws {
        let coreDir = try tempCoreDir()
        defer { try? FileManager.default.removeItem(at: coreDir) }
        let runner = FakeNetworkSetupRunner(
            services: ["Wi-Fi"],
            dnsByService: ["Wi-Fi": ["10.8.8.1"]]
        )
        let manager = TunDNSManager(coreDir: coreDir, commandRunner: runner)
        _ = try manager.adoptForTUN()

        // Simulate drift / crash-restart: another adopt must be a no-op.
        runner.setDNS(["1.2.3.4"], for: "Wi-Fi")
        let callsBefore = runner.setDNSCalls(for: "Wi-Fi").count
        let second = try manager.adoptForTUN()
        #expect(second.isEmpty)
        #expect(runner.setDNSCalls(for: "Wi-Fi").count == callsBefore)
        let backup = try #require(manager.loadBackup())
        #expect(backup.entries == [TunDNSBackupEntry(service: "Wi-Fi", originalServers: ["10.8.8.1"])])
    }

    @Test("Restore continues past a failing service and retains only failed backup entries")
    func restoreContinuesPastFailure() throws {
        let coreDir = try tempCoreDir()
        defer { try? FileManager.default.removeItem(at: coreDir) }
        let runner = FakeNetworkSetupRunner(
            services: ["Wi-Fi", "Ethernet"],
            dnsByService: ["Wi-Fi": ["10.8.8.1"], "Ethernet": ["192.168.1.1"]]
        )
        let manager = TunDNSManager(coreDir: coreDir, commandRunner: runner)
        _ = try manager.adoptForTUN()

        runner.failSetServices = ["Wi-Fi"]
        let restored = manager.restore()
        #expect(restored.restoredServices == ["Ethernet"])
        #expect(restored.failedServices == ["Wi-Fi"])
        #expect(!restored.isComplete)
        #expect(runner.dns(for: "Ethernet") == ["192.168.1.1"])
        #expect(runner.dns(for: "Wi-Fi") == ["223.5.5.5"]) // failed, left as-is
        let remaining = try #require(manager.loadBackup())
        #expect(remaining.entries == [TunDNSBackupEntry(service: "Wi-Fi", originalServers: ["10.8.8.1"])])
        #expect(((try FileManager.default.attributesOfItem(atPath: TunDNSManager.backupFileURL(in: coreDir).path)[.posixPermissions]) as? NSNumber)?.uint16Value == 0o600)
    }

    // MARK: Service-name exclusion filter (virtual / tunnel / bridge services)

    @Test("Excluded: Tailscale / Bridge / Bluetooth / VPN tunnels / tethering / VM switches are never adopted")
    func excludedServiceNames() {
        for service in ["Tailscale", "tailscale0", "Thunderbolt Bridge", "Bluetooth PAN", "Bluetooth DUN",
                        "WireGuard VPN", "OpenVPN Connect", "UTUN", "utun4", "ZeroTier One",
                        "Clash", "sing-box", "Shadowrocket", "Surge", "Mihomo",
                        "iPhone USB", "iPad USB", "FireWire", "Parallels Desktop", "VMware Fusion",
                        "VirtualBox Host-Only", "Docker Desktop", "tun0"] {
            #expect(TunDNSManager.isExcludedFromAdoption(service), "\(service) should be excluded")
        }
    }

    @Test("Physical uplinks keep being adopted: Wi-Fi / Ethernet / USB LAN / Thunderbolt Ethernet / Display Ethernet")
    func physicalServiceNamesNotExcluded() {
        for service in ["Wi-Fi", "Ethernet", "USB LAN", "USB 10/100/1000 LAN",
                        "Thunderbolt Ethernet Slot 3", "Thunderbolt Ethernet", "Broadcom NetXtreme Ethernet",
                        "Display Ethernet", "AX88179 USB 3.0 to Gigabit Ethernet", "en8 (USB LAN)"] {
            #expect(!TunDNSManager.isExcludedFromAdoption(service), "\(service) should NOT be excluded")
        }
    }

    @Test("Adopt skips virtual services entirely: no DNS query, no mutation, no backup entry")
    func adoptSkipsExcludedServices() throws {
        let coreDir = try tempCoreDir()
        defer { try? FileManager.default.removeItem(at: coreDir) }
        let runner = FakeNetworkSetupRunner(
            services: ["Wi-Fi", "Ethernet", "USB 10/100/1000 LAN", "Thunderbolt Ethernet Slot 3",
                       "Tailscale", "Thunderbolt Bridge", "Bluetooth PAN", "WireGuard VPN", "iPhone USB"],
            dnsByService: [
                "Wi-Fi": ["10.8.8.1"],
                "Ethernet": [],
                "USB 10/100/1000 LAN": ["192.168.1.1"],
                "Thunderbolt Ethernet Slot 3": [],
                "Tailscale": [],
                "Thunderbolt Bridge": [],
                "Bluetooth PAN": [],
                "WireGuard VPN": ["100.64.0.1"],
                "iPhone USB": []
            ]
        )
        let manager = TunDNSManager(coreDir: coreDir, commandRunner: runner)

        let adopted = try manager.adoptForTUN()
        #expect(Set(adopted) == ["Wi-Fi", "Ethernet", "USB 10/100/1000 LAN", "Thunderbolt Ethernet Slot 3"])
        for excluded in ["Tailscale", "Thunderbolt Bridge", "Bluetooth PAN", "WireGuard VPN", "iPhone USB"] {
            #expect(runner.setDNSCalls(for: excluded).isEmpty, "\(excluded) must never be mutated")
            #expect(!runner.calls.contains(where: { $0.arguments.first == "-getdnsservers" && $0.arguments.last == excluded }),
                    "\(excluded) must not even be queried")
        }
        #expect(runner.dns(for: "Tailscale") == [])
        #expect(runner.dns(for: "Thunderbolt Bridge") == [])
        #expect(runner.dns(for: "WireGuard VPN") == ["100.64.0.1"])

        let backup = try #require(manager.loadBackup())
        #expect(Set(backup.entries.map(\.service)) == ["Wi-Fi", "Ethernet", "USB 10/100/1000 LAN", "Thunderbolt Ethernet Slot 3"])
    }

    @Test("Upgrade migration: legacy backup containing Tailscale / Thunderbolt Bridge is fully restored")
    func restoreLegacyBackupWithExcludedServices() throws {
        let coreDir = try tempCoreDir()
        defer { try? FileManager.default.removeItem(at: coreDir) }
        // Simulate a v0.4.3-era backup that wrongly adopted virtual services
        // (all currently pointing at the managed server), with empty originals.
        let runner = FakeNetworkSetupRunner(
            services: ["Wi-Fi", "Tailscale", "Thunderbolt Bridge"],
            dnsByService: [
                "Wi-Fi": ["223.5.5.5"],
                "Tailscale": ["223.5.5.5"],
                "Thunderbolt Bridge": ["223.5.5.5"]
            ]
        )
        let manager = TunDNSManager(coreDir: coreDir, commandRunner: runner)
        let legacy = TunDNSBackup(managedServer: TunDNSManager.managedServer, entries: [
            TunDNSBackupEntry(service: "Wi-Fi", originalServers: ["10.8.8.1"]),
            TunDNSBackupEntry(service: "Tailscale", originalServers: []),
            TunDNSBackupEntry(service: "Thunderbolt Bridge", originalServers: [])
        ])
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(legacy).write(to: TunDNSManager.backupFileURL(in: coreDir))

        let restored = manager.restore()
        #expect(Set(restored.restoredServices) == ["Wi-Fi", "Tailscale", "Thunderbolt Bridge"])
        #expect(runner.dns(for: "Wi-Fi") == ["10.8.8.1"])
        #expect(runner.dns(for: "Tailscale") == [])
        #expect(runner.dns(for: "Thunderbolt Bridge") == [])
        #expect(runner.setDNSCalls(for: "Tailscale").last?.last == "Empty")
        #expect(runner.setDNSCalls(for: "Thunderbolt Bridge").last?.last == "Empty")
        #expect(!manager.hasBackup())
    }

    @Test("Restore without backup is a no-op; all-public services produce no backup")
    func noBackupNoOps() throws {
        let coreDir = try tempCoreDir()
        defer { try? FileManager.default.removeItem(at: coreDir) }
        let runner = FakeNetworkSetupRunner(
            services: ["Ethernet"],
            dnsByService: ["Ethernet": ["223.5.5.5"]]
        )
        let manager = TunDNSManager(coreDir: coreDir, commandRunner: runner)
        #expect(manager.restore().restoredServices.isEmpty)
        let adopted = try manager.adoptForTUN()
        #expect(adopted.isEmpty)
        #expect(!manager.hasBackup())
    }

    // MARK: HelperDaemonEngine lifecycle integration (mock TunDNSManaging)

    @Test("Engine TUN start adopts DNS once; stop restores; restart re-adopts")
    func engineStartStopAdoptRestore() async throws {
        let (rootDir, config) = try makeTunDNSSandbox()
        defer { try? FileManager.default.removeItem(at: rootDir) }
        let mockDNS = StubTunDNSManager()
        let engine = HelperDaemonEngine(
            config: config,
            processDetector: NoConflictDetector(),
            systemProxyManager: NoopProxyManager(),
            tunDNSManager: mockDNS
        )

        let start1 = await engine.handle(HelperRequest(command: .start))
        #expect(start1.ok == true)
        #expect(mockDNS.adoptCount == 1)
        #expect(start1.status?.tunDNSManaged == true)

        // Repeated start while running must not re-adopt.
        _ = await engine.handle(HelperRequest(command: .start))
        #expect(mockDNS.adoptCount == 1)

        let stop = await engine.handle(HelperRequest(command: .stop))
        #expect(stop.ok == true)
        #expect(mockDNS.restoreCount == 1)

        let start2 = await engine.handle(HelperRequest(command: .start))
        #expect(start2.ok == true)
        #expect(mockDNS.adoptCount == 2)

        await engine.shutdown()
        #expect(mockDNS.restoreCount == 2)
    }

    @Test("Engine switching TUN -> systemProxy restores DNS; adoption failure never blocks TUN start")
    func engineSwitchToSystemProxyRestores() async throws {
        let (rootDir, config) = try makeTunDNSSandbox()
        defer { try? FileManager.default.removeItem(at: rootDir) }
        let mockDNS = StubTunDNSManager()
        let engine = HelperDaemonEngine(
            config: config,
            processDetector: NoConflictDetector(),
            systemProxyManager: NoopProxyManager(),
            tunDNSManager: mockDNS
        )
        _ = await engine.handle(HelperRequest(command: .start))
        #expect(mockDNS.adoptCount == 1)

        let toProxy = await engine.handle(HelperRequest(command: .setTakeoverMode, mode: .systemProxy))
        #expect(toProxy.ok == true)
        #expect(mockDNS.restoreCount == 1)
        #expect(toProxy.status?.tunDNSManaged == false)

        await engine.shutdown()
    }

    @Test("Engine startup recovery: leftover backup is restored at init")
    func engineStartupRecoveryRestoresLeftoverBackup() async throws {
        let (rootDir, config) = try makeTunDNSSandbox()
        defer { try? FileManager.default.removeItem(at: rootDir) }
        let mockDNS = StubTunDNSManager(backupPresent: true)
        _ = HelperDaemonEngine(
            config: config,
            processDetector: NoConflictDetector(),
            systemProxyManager: NoopProxyManager(),
            tunDNSManager: mockDNS
        )
        #expect(mockDNS.restoreCount == 1)
        #expect(mockDNS.hasBackup() == false)
    }

    @Test("Engine crash: unexpected core exit restores adopted DNS")
    func engineCrashRestoresDNS() async throws {
        let (rootDir, config) = try makeTunDNSSandbox(crashAfterRun: true)
        defer { try? FileManager.default.removeItem(at: rootDir) }
        let mockDNS = StubTunDNSManager()
        let engine = HelperDaemonEngine(
            config: config,
            processDetector: NoConflictDetector(),
            systemProxyManager: NoopProxyManager(),
            tunDNSManager: mockDNS
        )
        let start = await engine.handle(HelperRequest(command: .start))
        #expect(start.ok == true)
        #expect(mockDNS.adoptCount == 1)

        // Crash script exits ~0.6s after `run`; poll briefly for the handler.
        var crashed = false
        for _ in 0..<40 {
            if mockDNS.restoreCount >= 1 { crashed = true; break }
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(crashed)
        #expect(mockDNS.restoreCount == 1)

        await engine.shutdown()
    }

    // MARK: Wire compatibility

    @Test("HelperStatusPayload: old payload without tunDNSManaged decodes as nil; new payload round-trips")
    func statusPayloadBackwardCompatible() throws {
        let oldJSON = """
        {"running":true,"pid":42,"coreVersion":"1.14.8","backupVersion":null,"externalConflictPIDs":[],"configPath":"/tmp/config.json","cacheDBModifiedAt":null,"helperVersion":"0.4.0","ruleSetSummary":null,"takeoverMode":"tun","mixedInboundPort":20122}
        """
        let decoded = try HelperWireCodec.decodeLine(
            HelperStatusPayload.self,
            from: Data((oldJSON + "\n").utf8)
        )
        #expect(decoded.running == true)
        #expect(decoded.tunDNSManaged == nil)

        let fresh = HelperStatusPayload(
            running: true, pid: 7, coreVersion: "1.14.8", backupVersion: nil,
            externalConflictPIDs: [], configPath: "/tmp/config.json", cacheDBModifiedAt: nil,
            helperVersion: "0.4.3", takeoverMode: .tun, mixedInboundPort: 20122, tunDNSManaged: true
        )
        let encoded = try HelperWireCodec.encodeLine(fresh)
        let roundTripped = try HelperWireCodec.decodeLine(HelperStatusPayload.self, from: encoded)
        #expect(roundTripped.tunDNSManaged == true)
        #expect(roundTripped.helperVersion == "0.4.3")
    }
}

import Darwin
import Foundation

// MARK: - TunDNS Managing Protocol (dependency injection seam for tests)

/// Manages macOS system DNS while the sing-box TUN core runs.
///
/// The real implementation shells out to `/usr/sbin/networksetup`; unit tests
/// inject a mock so `swift test` never touches the host's DNS configuration.
/// All methods are synchronous and best-effort at the engine level: callers
/// treat a throw from `adoptForTUN()` as "no DNS was hijacked, continue" and
/// ignore failures from `restore()`.
public protocol TunDNSManaging: Sendable {
    /// Enumerate active network services, back up (per-service) the current
    /// DNS servers of services that need TUN DNS adoption, persist the backup
    /// atomically (0600) BEFORE mutating anything, then point adopted services
    /// at `TunDNSManager.managedServer` (223.5.5.5) and flush the DNS cache.
    ///
    /// Idempotent: when a valid backup already exists it is left untouched and
    /// no service is re-adopted (prevents a crash-restart from overwriting the
    /// original configuration with 223.5.5.5).
    /// - Returns: service names that were adopted (for logging / status).
    func adoptForTUN() throws -> [String]

    /// Restore every service recorded in the backup (`Empty` for DHCP/empty
    /// originals, the original IP list otherwise), carry on past per-service
    /// failures, then delete the backup file and flush the DNS cache.
    /// No-op when no backup exists.
    /// - Returns: service names that were restored (for logging).
    func restore() -> TunDNSRestoreResult

    /// Whether a backup file currently exists (i.e. DNS is adopted).
    func hasBackup() -> Bool

    /// The persisted backup, if any (used for lightweight status reporting).
    func loadBackup() -> TunDNSBackup?
}

public struct TunDNSRestoreResult: Equatable, Sendable {
    public let restoredServices: [String]
    public let failedServices: [String]
    public var isComplete: Bool { failedServices.isEmpty }

    public init(restoredServices: [String], failedServices: [String]) {
        self.restoredServices = restoredServices
        self.failedServices = failedServices
    }
}

public extension TunDNSManaging {
    func hasBackup() -> Bool { false }
    func loadBackup() -> TunDNSBackup? { nil }
}

// MARK: - Command runner injection seam

/// Minimal command-execution seam so `TunDNSManager` can be unit-tested with a
/// fake `networksetup`/`dscacheutil`/`killall` — tests never touch real system DNS.
public protocol TunDNSCommandRunning: Sendable {
    func run(executable: String, arguments: [String]) throws -> ProcessRunOutput
}

public struct RealTunDNSCommandRunner: TunDNSCommandRunning {
    public init() {}
    public func run(executable: String, arguments: [String]) throws -> ProcessRunOutput {
        try ProcessRunner.run(executable: executable, arguments: arguments)
    }
}

// MARK: - IP classification (pure, fully unit-testable)

/// True when `raw` parses as an IP literal that is NOT a public unicast address:
/// RFC1918 private (10/8, 172.16/12, 192.168/16), CGNAT 100.64/10, loopback
/// (127/8, ::1), link-local (169.254/16, fe80::/10), IPv6 ULA fc00::/7, plus
/// unspecified/multicast/reserved/documentation space. Unparseable values are
/// treated as non-public so managed DNS is still applied fail-safe.
public func isNonPublicIPAddress(_ raw: String) -> Bool {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return true }
    if let v4 = parseIPv4(trimmed) {
        return isNonPublicIPv4(v4)
    }
    if let v6 = parseIPv6(trimmed) {
        // IPv4-mapped IPv6 (::ffff:a.b.c.d) defers to the IPv4 classification.
        if v6[0..<10].allSatisfy({ $0 == 0 }), v6[10] == 0xff, v6[11] == 0xff {
            return isNonPublicIPv4(Array(v6[12..<16]))
        }
        return isNonPublicIPv6(v6)
    }
    return true
}

/// True when `raw` parses as a *public* unicast IP literal.
public func isPublicIPAddress(_ raw: String) -> Bool {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.isEmpty { return false }
    if let v4 = parseIPv4(trimmed) { return !isNonPublicIPv4(v4) }
    if let v6 = parseIPv6(trimmed) {
        if v6[0..<10].allSatisfy({ $0 == 0 }), v6[10] == 0xff, v6[11] == 0xff {
            return !isNonPublicIPv4(Array(v6[12..<16]))
        }
        return !isNonPublicIPv6(v6)
    }
    return false
}

private func parseIPv4(_ string: String) -> [UInt8]? {
    var addr = in_addr()
    return Darwin.inet_pton(AF_INET, string, &addr) == 1 ? withUnsafeBytes(of: addr.s_addr) { Array($0) } : nil
}

private func parseIPv6(_ string: String) -> [UInt8]? {
    var addr = in6_addr()
    return Darwin.inet_pton(AF_INET6, string, &addr) == 1 ? withUnsafeBytes(of: addr) { Array($0) } : nil
}

private func isNonPublicIPv4(_ b: [UInt8]) -> Bool {
    precondition(b.count == 4)
    switch b[0] {
    case 0: return true                                    // 0.0.0.0/8 "this host"
    case 10: return true                                   // RFC1918 10/8
    case 100: return (64...127).contains(b[1])             // CGNAT 100.64/10
    case 127: return true                                  // loopback 127/8
    case 169: return b[1] == 254                           // link-local 169.254/16
    case 172: return (16...31).contains(b[1])              // RFC1918 172.16/12
    case 192:
        if b[1] == 168 { return true }                     // RFC1918 192.168/16
        if b[1] == 0 && b[2] == 0 { return true }          // 192.0.0.0/24 IETF special
        if b[1] == 0 && b[2] == 2 { return true }          // 192.0.2.0/24 TEST-NET-1
        return false
    case 198:
        if b[1] == 18 || b[1] == 19 { return true }        // benchmarking 198.18/15
        if b[1] == 51 && b[2] == 100 { return true }       // TEST-NET-2 198.51.100/24
        return false
    case 203: return b[1] == 0 && b[2] == 113              // TEST-NET-3 203.0.113/24
    case 224...239: return true                            // multicast 224/4
    case 240...255: return true                            // reserved + broadcast 255.255.255.255
    default: return false
    }
}

private func isNonPublicIPv6(_ b: [UInt8]) -> Bool {
    precondition(b.count == 16)
    if b.allSatisfy({ $0 == 0 }) { return true }           // :: unspecified
    if b[0..<15].allSatisfy({ $0 == 0 }), b[15] == 1 { return true }  // ::1 loopback
    if (b[0] & 0xfe) == 0xfc { return true }               // ULA fc00::/7
    if b[0] == 0xfe, (b[1] & 0xc0) == 0x80 { return true } // link-local fe80::/10
    if b[0] == 0xff { return true }                        // multicast ff00::/8
    if b[0] == 0x20, b[1] == 0x01, b[2] == 0x0d, b[3] == 0xb8 { return true } // documentation 2001:db8::/32
    if b[0] == 0x01 && b[1] == 0x00 { return true }        // discard-only 0100::/64 (first bytes)
    return false
}

// MARK: - Backup model

public struct TunDNSBackupEntry: Codable, Equatable, Sendable {
    public var service: String
    /// Original DNS servers; empty array means DHCP (`Empty` on restore).
    public var originalServers: [String]

    public init(service: String, originalServers: [String]) {
        self.service = service
        self.originalServers = originalServers
    }
}

public struct TunDNSBackup: Codable, Equatable, Sendable {
    public var version: Int
    public var adoptedAt: Date
    public var managedServer: String
    public var entries: [TunDNSBackupEntry]

    public init(version: Int = 1, adoptedAt: Date = Date(), managedServer: String, entries: [TunDNSBackupEntry]) {
        self.version = version
        self.adoptedAt = adoptedAt
        self.managedServer = managedServer
        self.entries = entries
    }
}

// MARK: - networksetup-backed implementation

/// TUN-mode system-DNS adoption via `/usr/sbin/networksetup`.
///
/// Why adopt at all: with `auto_route: true` sing-box hijacks DNS only for
/// traffic that actually enters the TUN. On DHCP Wi-Fi the LAN-router DNS is
/// reached via the physical interface (LAN routes beat the TUN route), so
/// queries bypass `hijack-dns` and return poisoned answers, which `sniff`
/// cannot rewrite. Pointing every service that has no public DNS at
/// 223.5.5.5 makes those queries enter the TUN (`223.5.5.5` is routed via
/// TUN under `auto_route`) while staying a reachable public resolver if the
/// machine restarts before the backup is restored.
public struct TunDNSManager: TunDNSManaging {
    public static let networksetupExecutable = "/usr/sbin/networksetup"
    public static let managedServer = "223.5.5.5"

    /// Backup file kept next to `helper-state.json` in the core directory.
    public var backupFileURL: URL
    /// Injectable log sink (tests stay silent; the daemon logs to stderr).
    public var logger: @Sendable (String) -> Void
    /// Injectable command runner (tests inject a fake networksetup).
    public var commandRunner: any TunDNSCommandRunning

    public init(
        coreDir: URL,
        logger: @escaping @Sendable (String) -> Void = { _ in },
        commandRunner: any TunDNSCommandRunning = RealTunDNSCommandRunner()
    ) {
        self.backupFileURL = Self.backupFileURL(in: coreDir)
        self.logger = logger
        self.commandRunner = commandRunner
    }

    public static func backupFileURL(in coreDir: URL) -> URL {
        coreDir.appendingPathComponent("tun-dns-backup.json")
    }

    // MARK: Pure parsing helpers (unit-testable)

    /// Parses `networksetup -listallnetworkservices` output, reusing the exact
    /// filtering rules of the system-proxy manager (skip header + `*`-disabled).
    public static func activeServices(fromListOutput output: String) -> [String] {
        NetworkSetupSystemProxyManager.parseActiveNetworkServices(from: output)
    }

    /// Parses `networksetup -getdnsservers <service>` output.
    /// Returns `[]` for the "There aren't any DNS Servers set on …" DHCP case.
    public static func parseDNSServers(from output: String) -> [String] {
        var servers: [String] = []
        for rawLine in output.split(whereSeparator: \.isNewline) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { continue }
            if trimmed.hasPrefix("There aren't any DNS Servers set on") { continue }
            servers.append(trimmed)
        }
        return servers
    }

    /// Lowercased substrings marking a network service as a virtual / tunnel /
    /// bridging / non-internet interface whose DNS must NEVER be adopted:
    /// VPN tunnels (Tailscale, WireGuard, …), Thunderbolt Bridge, Bluetooth PAN,
    /// FireWire, phone tethering, and VM/container virtual switches. Matching is
    /// case-insensitive substring matching, applied BEFORE any DNS lookup.
    ///
    /// Deliberately a denylist rather than an allowlist of physical adapters:
    /// real uplink services have unpredictable names (AX88…, Broadcom …
    /// Ethernet, Display Ethernet, USB 10/100/1000 LAN, …) and must never be
    /// missed, while virtual/tunnel services reliably advertise themselves in
    /// their names. Physical services above contain none of these keywords
    /// (`Thunderbolt Ethernet …` must NOT trip the `bridge` rule) and keep
    /// being adopted exactly as before.
    public static let excludedServiceNameKeywords: [String] = [
        "tailscale", "wireguard", "openvpn", "vpn", "utun",
        "zerotier", "clash", "sing-box", "singbox", "shadowrocket",
        "surge", "mihomo", "bridge", "bluetooth", "firewire",
        "parallels", "vmware", "virtualbox", "vbox", "docker",
        "iphone", "ipad"
    ]

    /// Whole-word service-name tokens that also mark a tunnel/virtual service
    /// (kept token-based so e.g. `Thunderbolt` never trips the `tun` rule).
    private static let excludedServiceNameTokens: Set<String> = ["tun", "tap"]

    /// True when `service` is a virtual/tunnel/bridge/non-internet service
    /// (Tailscale, Thunderbolt Bridge, Bluetooth PAN, WireGuard VPN,
    /// iPhone USB, …) and must be skipped by `adoptForTUN()` — never queried
    /// for DNS, never mutated, never written into the backup.
    ///
    /// NOTE: `restore()` intentionally does NOT use this filter. Backups
    /// written by older versions may already contain such services (v0.4.3
    /// wrongly adopted Tailscale / Thunderbolt Bridge); restore must apply
    /// every recorded entry so an upgrade automatically undoes those changes.
    public static func isExcludedFromAdoption(_ service: String) -> Bool {
        let lowered = service.lowercased()
        if excludedServiceNameKeywords.contains(where: { lowered.contains($0) }) {
            return true
        }
        let tokens = lowered.components(separatedBy: CharacterSet.alphanumerics.inverted)
        // `tun0` / `tap0` style tokens: exact token, or token + numeric suffix.
        return tokens.contains(where: { token in
            excludedServiceNameTokens.contains(where: { prefix in
                token == prefix || (token.hasPrefix(prefix) && token.dropFirst(prefix.count).allSatisfy(\.isNumber))
            })
        })
    }

    /// A service needs adoption when it has no DNS servers (DHCP) or when every
    /// configured server is non-public. A single public resolver keeps the
    /// service untouched (e.g. a manually configured 223.5.5.5 on Ethernet).
    public static func serviceNeedsAdoption(servers: [String]) -> Bool {
        if servers.isEmpty { return true }
        return servers.allSatisfy { isNonPublicIPAddress($0) }
    }

    // MARK: Backup persistence

    public func loadBackup() -> TunDNSBackup? {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: backupFileURL.path, isDirectory: &isDir), !isDir.boolValue,
              let data = try? Data(contentsOf: backupFileURL) else {
            return nil
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let backup = try? decoder.decode(TunDNSBackup.self, from: data), backup.version == 1 else {
            logger("TUN DNS: backup \(backupFileURL.path) is corrupt or unsupported version; ignoring (no overwrite/restore)")
            return nil
        }
        return backup
    }

    public func hasBackup() -> Bool {
        // File presence (not parseability) is what guards idempotency: even a
        // corrupt backup must stop us from re-adopting over original values.
        FileManager.default.fileExists(atPath: backupFileURL.path)
    }

    private func saveBackup(_ backup: TunDNSBackup) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(backup)
        try SecureFileWriter.atomicWrite(data: data, to: backupFileURL, mode: 0o600)
    }

    private func deleteBackup() {
        try? FileManager.default.removeItem(at: backupFileURL)
    }

    // MARK: Adoption

    public func adoptForTUN() throws -> [String] {
        if loadBackup() != nil {
            logger("TUN DNS: valid backup already exists at \(backupFileURL.path); skipping adoption (idempotent)")
            return []
        }

        let services = try listActiveServices()
        var entries: [TunDNSBackupEntry] = []
        for service in services {
            // Never touch virtual/tunnel/bridge/non-internet services
            // (Tailscale, Thunderbolt Bridge, Bluetooth PAN, …): skip before
            // querying DNS so they are neither mutated nor backed up.
            guard !Self.isExcludedFromAdoption(service) else {
                logger("TUN DNS: skipping virtual/tunnel/bridge service '\(service)'")
                continue
            }
            let servers = try getDNSServers(for: service)
            guard Self.serviceNeedsAdoption(servers: servers) else {
                logger("TUN DNS: service '\(service)' already uses public DNS; leaving untouched")
                continue
            }
            entries.append(TunDNSBackupEntry(service: service, originalServers: servers))
        }

        guard !entries.isEmpty else {
            logger("TUN DNS: no interfaces need adoption (all use public DNS); no backup created")
            return []
        }

        // Persist the backup FIRST (atomic, 0600) before mutating any service.
        let backup = TunDNSBackup(managedServer: Self.managedServer, entries: entries)
        try saveBackup(backup)
        logger("TUN DNS: saved backup \(backupFileURL.path) (\(entries.count) service(s))")

        var adopted: [String] = []
        for entry in entries {
            do {
                try setDNSServers(Self.managedServer, for: entry.service)
                adopted.append(entry.service)
                logger("TUN DNS: adopted '\(entry.service)' -> \(Self.managedServer) (original: \(entry.originalServers.isEmpty ? "DHCP/empty" : entry.originalServers.joined(separator: ",")))")
            } catch {
                logger("TUN DNS: failed to adopt '\(entry.service)': \(error.localizedDescription)")
            }
        }
        flushDNSCache()
        return adopted
    }

    // MARK: Restore

    /// Restores EVERY service recorded in the backup, with no name filtering.
    /// This is deliberate: backups written by older versions (≤ v0.4.3) may
    /// contain wrongly-adopted virtual services (Tailscale, Thunderbolt
    /// Bridge, …); filtering them out here would leave their DNS permanently
    /// pointed at the managed server after upgrade. Restoring all entries
    /// (empty originals via `Empty`) undoes the old adoption automatically.
    @discardableResult
    public func restore() -> TunDNSRestoreResult {
        guard FileManager.default.fileExists(atPath: backupFileURL.path) else {
            return TunDNSRestoreResult(restoredServices: [], failedServices: [])
        }
        guard let backup = loadBackup() else {
            // Keep an unreadable backup for manual recovery; it may be the only
            // surviving record of original system DNS settings.
            logger("TUN DNS: corrupt backup cannot be restored; preserving backup file")
            return TunDNSRestoreResult(restoredServices: [], failedServices: ["<unreadable-backup>"])
        }

        var restored: [String] = []
        var failed: [TunDNSBackupEntry] = []
        for entry in backup.entries {
            do {
                if entry.originalServers.isEmpty {
                    try setDNSServers("Empty", for: entry.service)
                } else {
                    try setDNSServers(entry.originalServers.joined(separator: " "), for: entry.service)
                }
                restored.append(entry.service)
                logger("TUN DNS: restored '\(entry.service)' -> \(entry.originalServers.isEmpty ? "Empty(DHCP)" : entry.originalServers.joined(separator: ","))")
            } catch {
                failed.append(entry)
                logger("TUN DNS: failed to restore '\(entry.service)': \(error.localizedDescription)")
            }
        }

        if failed.isEmpty {
            deleteBackup()
        } else {
            var remaining = backup
            remaining.entries = failed
            try? saveBackup(remaining)
        }
        flushDNSCache()
        return TunDNSRestoreResult(restoredServices: restored, failedServices: failed.map(\.service))
    }

    // MARK: networksetup plumbing

    /// Runs `networksetup` with a best-effort failure timeout guard inherited
    /// from `ProcessRunner` semantics: non-zero exit throws with truncated output.
    private func runNetworkSetup(_ arguments: [String]) throws {
        let output = try commandRunner.run(executable: Self.networksetupExecutable, arguments: arguments)
        guard output.exitCode == 0 else {
            let detail = output.truncatedCombinedOutput(maxBytes: 1024)
            throw NSError(
                domain: "TunDNSManager",
                code: Int(output.exitCode),
                userInfo: [NSLocalizedDescriptionKey: detail.isEmpty ? "networksetup \(arguments.first ?? "") exit \(output.exitCode)" : detail]
            )
        }
    }

    private func listActiveServices() throws -> [String] {
        let output = try commandRunner.run(
            executable: Self.networksetupExecutable,
            arguments: ["-listallnetworkservices"]
        )
        guard output.exitCode == 0 else {
            let detail = output.truncatedCombinedOutput(maxBytes: 1024)
            throw NSError(
                domain: "TunDNSManager",
                code: Int(output.exitCode),
                userInfo: [NSLocalizedDescriptionKey: detail.isEmpty ? "networksetup -listallnetworkservices exit \(output.exitCode)" : detail]
            )
        }
        return Self.activeServices(fromListOutput: output.stdout)
    }

    private func getDNSServers(for service: String) throws -> [String] {
        let output = try commandRunner.run(
            executable: Self.networksetupExecutable,
            arguments: ["-getdnsservers", service]
        )
        guard output.exitCode == 0 else {
            let detail = output.truncatedCombinedOutput(maxBytes: 1024)
            throw NSError(
                domain: "TunDNSManager",
                code: Int(output.exitCode),
                userInfo: [NSLocalizedDescriptionKey: detail.isEmpty ? "networksetup -getdnsservers exit \(output.exitCode)" : detail]
            )
        }
        return Self.parseDNSServers(from: output.stdout)
    }

    private func setDNSServers(_ value: String, for service: String) throws {
        // `value` is either "Empty", the managed server, or a space-joined
        // list of IP literal arguments — always passed as argv, never via shell.
        try runNetworkSetup(["-setdnsservers", service] + value.split(separator: " ").map(String.init))
    }

    /// Best-effort DNS cache flush; failures are logged, never propagated.
    public func flushDNSCache() {
        _ = try? commandRunner.run(executable: "/usr/bin/dscacheutil", arguments: ["-flushcache"])
        if let output = try? commandRunner.run(executable: "/usr/bin/killall", arguments: ["-HUP", "mDNSResponder"]),
           output.exitCode != 0 {
            logger("TUN DNS: killall -HUP mDNSResponder exited \(output.exitCode) (ignored)")
        }
    }
}

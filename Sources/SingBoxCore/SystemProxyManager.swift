import Darwin
import Foundation

public enum SystemProxyError: Error, LocalizedError, Equatable, Sendable {
    case invalidLoopbackHost(String)
    case invalidPort(Int)
    case commandFailed(String)

    public var errorDescription: String? {
        switch self {
        case .invalidLoopbackHost(let host):
            return L10n.f("proxy_error.invalid_loopback_host", host)
        case .invalidPort(let port):
            return L10n.f("proxy_error.invalid_port", port)
        case .commandFailed(let detail):
            return L10n.f("proxy_error.command_failed", detail)
        }
    }
}

public protocol SystemProxyManaging: Sendable {
    func enableLoopbackProxy(host: String, port: Int, bypassDomains: [String]) throws
    func disableAll() throws
    func recoverIfNeeded() throws
}

public extension SystemProxyManaging {
    func recoverIfNeeded() throws {}
}

public extension SystemProxyManaging {
    func enableLoopbackProxy(port: Int) throws {
        try enableLoopbackProxy(
            host: "127.0.0.1",
            port: port,
            bypassDomains: NetworkSetupSystemProxyManager.defaultBypassDomains
        )
    }
}

/// Manages macOS system HTTP/HTTPS/SOCKS proxies across active network services via `/usr/sbin/networksetup`.
public struct NetworkSetupSystemProxyManager: SystemProxyManaging {
    public static let defaultBypassDomains: [String] = [
        "127.0.0.1",
        "localhost",
        "10.0.0.0/8",
        "172.16.0.0/12",
        "192.168.0.0/16",
        "*.local"
    ]

    public static let networksetupExecutable = "/usr/sbin/networksetup"
    public var coreDir: URL
    public var commandRunner: any TunDNSCommandRunning

    public init(coreDir: URL = URL(fileURLWithPath: HelperConstants.defaultCoreDir, isDirectory: true),
                commandRunner: any TunDNSCommandRunning = RealTunDNSCommandRunner()) {
        self.coreDir = coreDir
        self.commandRunner = commandRunner
    }

    public var backupFileURL: URL { coreDir.appendingPathComponent("system-proxy-backup.json") }

    private struct ProxyServiceSnapshot: Codable, Sendable {
        var service: String
        var webEnabled: Bool
        var webHost: String
        var webPort: Int
        var secureEnabled: Bool
        var secureHost: String
        var securePort: Int
        var socksEnabled: Bool
        var socksHost: String
        var socksPort: Int
        var bypassDomains: [String]
    }

    private struct ProxySnapshot: Codable, Sendable { var version: Int = 1; var services: [ProxyServiceSnapshot] }

    private func output(_ args: [String]) throws -> String {
        let result = try commandRunner.run(executable: Self.networksetupExecutable, arguments: args)
        guard result.exitCode == 0 else { throw SystemProxyError.commandFailed(result.truncatedCombinedOutput(maxBytes: 1024)) }
        return result.stdout
    }

    private func snapshot(_ service: String) throws -> ProxyServiceSnapshot {
        func proxy(_ flag: String) throws -> (Bool, String, Int) {
            let text = try output([flag, service])
            let lines = text.split(whereSeparator: \.isNewline).map(String.init)
            let enabled = lines.contains { $0.localizedCaseInsensitiveContains("Enabled: Yes") }
            let hostLine = lines.first(where: { $0.localizedCaseInsensitiveContains("Server:") }) ?? ""
            let portLine = lines.first(where: { $0.localizedCaseInsensitiveContains("Port:") }) ?? ""
            let host = hostLine.range(of: "Server:", options: .caseInsensitive).map { String(hostLine[$0.upperBound...]).trimmingCharacters(in: .whitespaces) } ?? ""
            let port = portLine.range(of: "Port:", options: .caseInsensitive).flatMap { Int(portLine[$0.upperBound...].trimmingCharacters(in: .whitespaces)) } ?? 0
            return (enabled, host, port)
        }
        let web = try proxy("-getwebproxy")
        let secure = try proxy("-getsecurewebproxy")
        let socks = try proxy("-getsocksfirewallproxy")
        let bypassText = try output(["-getproxybypassdomains", service])
        let bypass = Self.parseBypassDomains(from: bypassText)
        return ProxyServiceSnapshot(service: service, webEnabled: web.0, webHost: web.1, webPort: web.2,
                                    secureEnabled: secure.0, secureHost: secure.1, securePort: secure.2,
                                    socksEnabled: socks.0, socksHost: socks.1, socksPort: socks.2, bypassDomains: bypass)
    }

    private func saveSnapshot(_ snapshot: ProxySnapshot) throws {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        try SecureFileWriter.atomicWrite(data: encoder.encode(snapshot), to: backupFileURL, mode: 0o600)
    }

    /// `networksetup -getproxybypassdomains` prints either a single empty-state sentence
    /// ("There aren't any bypass domains set on …") or domains separated by spaces,
    /// newlines, or both. The empty-state sentence must be recognized before splitting,
    /// otherwise its words become fake domains.
    public static func parseBypassDomains(from output: String) -> [String] {
        let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return [] }
        if trimmed.localizedCaseInsensitiveContains("there aren't")
            || trimmed.localizedCaseInsensitiveContains("there are no") {
            return []
        }
        return trimmed.split(whereSeparator: \.isWhitespace).map(String.init).filter { !$0.isEmpty }
    }

    public static func parseActiveNetworkServices(from output: String) -> [String] {
        var services: [String] = []
        for rawLine in output.split(whereSeparator: \.isNewline) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { continue }
            if trimmed.hasPrefix("An asterisk (*)") { continue }
            // Disabled network services are prefixed with '*'.
            if trimmed.hasPrefix("*") { continue }
            services.append(trimmed)
        }
        return services
    }

    private func listActiveServices() throws -> [String] {
        Self.parseActiveNetworkServices(from: try output(["-listallnetworkservices"]))
    }

    private func runNetworkSetup(_ arguments: [String]) throws {
        _ = try output(arguments)
    }

    public func enableLoopbackProxy(host: String, port: Int, bypassDomains: [String]) throws {
        let normalizedHost = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard normalizedHost == "127.0.0.1" || normalizedHost == "localhost" || normalizedHost == "::1" else {
            throw SystemProxyError.invalidLoopbackHost(host)
        }
        guard (1...65535).contains(port) else {
            throw SystemProxyError.invalidPort(port)
        }

        if !FileManager.default.fileExists(atPath: backupFileURL.path) {
            let original = try listActiveServices().map { try snapshot($0) }
            try saveSnapshot(ProxySnapshot(services: original))
        }
        let services = try listActiveServices()
        let portString = String(port)
        let bypass = bypassDomains.isEmpty ? Self.defaultBypassDomains : bypassDomains

        var enabledCount = 0
        var lastError: Error?

        for service in services {
            do {
                try runNetworkSetup(["-setwebproxy", service, normalizedHost, portString])
                try runNetworkSetup(["-setwebproxystate", service, "on"])
                try runNetworkSetup(["-setsecurewebproxy", service, normalizedHost, portString])
                try runNetworkSetup(["-setsecurewebproxystate", service, "on"])
                try runNetworkSetup(["-setsocksfirewallproxy", service, normalizedHost, portString])
                try runNetworkSetup(["-setsocksfirewallproxystate", service, "on"])
                try runNetworkSetup(["-setproxybypassdomains", service] + bypass)
                enabledCount += 1
            } catch {
                lastError = error
            }
        }

        if enabledCount == 0, let lastError {
            try? disableAll()
            throw lastError
        }
    }

    public func disableAll() throws {
        guard let data = try? Data(contentsOf: backupFileURL),
              let snapshot = try? JSONDecoder().decode(ProxySnapshot.self, from: data) else { return }
        var pending: [ProxyServiceSnapshot] = []
        for saved in snapshot.services {
            do {
                let active = try listActiveServices()
                guard active.contains(saved.service) else { throw SystemProxyError.commandFailed("service unavailable") }
                try restoreProxyEndpoint(
                    service: saved.service,
                    setProxyFlag: "-setwebproxy",
                    setStateFlag: "-setwebproxystate",
                    enabled: saved.webEnabled,
                    host: saved.webHost,
                    port: saved.webPort
                )
                try restoreProxyEndpoint(
                    service: saved.service,
                    setProxyFlag: "-setsecurewebproxy",
                    setStateFlag: "-setsecurewebproxystate",
                    enabled: saved.secureEnabled,
                    host: saved.secureHost,
                    port: saved.securePort
                )
                try restoreProxyEndpoint(
                    service: saved.service,
                    setProxyFlag: "-setsocksfirewallproxy",
                    setStateFlag: "-setsocksfirewallproxystate",
                    enabled: saved.socksEnabled,
                    host: saved.socksHost,
                    port: saved.socksPort
                )
                let bypass = saved.bypassDomains.isEmpty ? ["Empty"] : saved.bypassDomains
                try runNetworkSetup(["-setproxybypassdomains", saved.service] + bypass)
            } catch { pending.append(saved) }
        }
        if pending.isEmpty { try? FileManager.default.removeItem(at: backupFileURL) }
        else { try saveSnapshot(ProxySnapshot(services: pending)) }
    }

    public func recoverIfNeeded() throws { try disableAll() }

    /// A disabled endpoint with an empty server or port 0 was never a configured proxy.
    /// `networksetup -set*proxy` rejects that pair, so restoration only turns the service off.
    private func restoreProxyEndpoint(
        service: String,
        setProxyFlag: String,
        setStateFlag: String,
        enabled: Bool,
        host: String,
        port: Int
    ) throws {
        let trimmedHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        if !enabled && (trimmedHost.isEmpty || port == 0) {
            try runNetworkSetup([setStateFlag, service, "off"])
            return
        }
        try runNetworkSetup([setProxyFlag, service, trimmedHost, String(port)])
        try runNetworkSetup([setStateFlag, service, enabled ? "on" : "off"])
    }
}

// MARK: - Persistent Helper State & Derived Runtime Config

public struct HelperPersistentState: Codable, Equatable, Sendable {
    public var takeoverMode: TakeoverMode

    public init(takeoverMode: TakeoverMode = .tun) {
        self.takeoverMode = takeoverMode
    }
}

public struct DetectedProxyInbound: Equatable, Sendable {
    public let type: String
    public let host: String
    public let port: Int

    public init(type: String, host: String, port: Int) {
        self.type = type
        self.host = host
        self.port = port
    }
}

public enum TakeoverConfigError: Error, LocalizedError, Equatable, Sendable {
    case configReadFailed(String)
    case invalidJSON(String)
    case noLoopbackProxyInbound
    case directoryConfigUnsupportedForSystemProxy

    public var errorDescription: String? {
        switch self {
        case .configReadFailed(let detail):
            return L10n.f("proxy_error.config_read_failed", detail)
        case .invalidJSON(let detail):
            return L10n.f("proxy_error.config_parse_failed", detail)
        case .noLoopbackProxyInbound:
            return L10n.t("proxy_error.no_loopback_inbound")
        case .directoryConfigUnsupportedForSystemProxy:
            return L10n.t("proxy_error.dir_config_unsupported")
        }
    }
}

public enum TakeoverConfigDeriver {
    private static let allowedLoopbackHosts: Set<String> = ["127.0.0.1", "localhost", "::1"]

    /// Inspects `inbounds` in a parsed sing-box config JSON object and returns the preferred loopback proxy inbound.
    /// Priority: `mixed` > `http` > `socks`. Rejects non-loopback binds (e.g. `0.0.0.0` or `::`).
    public static func detectLoopbackProxyInbound(from root: [String: Any]) -> DetectedProxyInbound? {
        guard let inbounds = root["inbounds"] as? [[String: Any]] else {
            return nil
        }

        let priorityOrder = ["mixed", "http", "socks"]
        for preferredType in priorityOrder {
            for inbound in inbounds {
                guard let rawType = inbound["type"] as? String,
                      rawType.lowercased() == preferredType else {
                    continue
                }
                guard let rawListen = inbound["listen"] as? String else {
                    continue
                }
                let host = rawListen.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                guard allowedLoopbackHosts.contains(host) else {
                    continue
                }
                let port: Int?
                if let intPort = inbound["listen_port"] as? Int {
                    port = intPort
                } else if let numPort = inbound["listen_port"] as? NSNumber {
                    port = numPort.intValue
                } else {
                    port = nil
                }
                guard let validPort = port, (1...65535).contains(validPort) else {
                    continue
                }
                let connectHost = host == "localhost" ? "127.0.0.1" : host
                return DetectedProxyInbound(type: preferredType, host: connectHost, port: validPort)
            }
        }
        return nil
    }

    public static func detectLoopbackProxyInbound(at configURL: URL) -> DetectedProxyInbound? {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: configURL.path, isDirectory: &isDir),
              !isDir.boolValue,
              let data = try? Data(contentsOf: configURL),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        return detectLoopbackProxyInbound(from: root)
    }

    /// Produces a derived runtime config JSON removing all `type == "tun"` inbounds while keeping
    /// loopback `mixed`/`http`/`socks` inbounds, `route`, `dns`, `outbounds`, `experimental` (`cache_file`),
    /// and `services` (`127.0.0.1:20124` API + Dashboard) completely intact.
    /// NEVER mutates the source config file.
    public static func deriveSystemProxyConfig(from sourceData: Data) throws -> (derivedData: Data, inbound: DetectedProxyInbound) {
        let obj: Any
        do {
            obj = try JSONSerialization.jsonObject(with: sourceData)
        } catch {
            throw TakeoverConfigError.invalidJSON(error.localizedDescription)
        }
        guard var root = obj as? [String: Any] else {
            throw TakeoverConfigError.invalidJSON(L10n.t("core_error.json_root_must_be_object"))
        }

        guard let inbound = detectLoopbackProxyInbound(from: root) else {
            throw TakeoverConfigError.noLoopbackProxyInbound
        }

        if let inbounds = root["inbounds"] as? [[String: Any]] {
            let filtered = inbounds.filter { entry in
                guard let rawType = entry["type"] as? String else { return true }
                return rawType.lowercased() != "tun"
            }
            root["inbounds"] = filtered
        }

        let derivedData = try JSONSerialization.data(
            withJSONObject: root,
            options: [.prettyPrinted, .sortedKeys]
        )
        return (derivedData, inbound)
    }

    /// Writes derived runtime config atomically to `<coreDir>/.runtime/active-config.json`
    /// with `.runtime` mode `0700` and file mode `0600` (`root:wheel` when running as root).
    public static func writeDerivedRuntimeConfig(_ data: Data, coreDir: URL) throws -> URL {
        let fm = FileManager.default
        let runtimeDir = coreDir.appendingPathComponent(".runtime", isDirectory: true)
        try fm.createDirectory(at: runtimeDir, withIntermediateDirectories: true)
        if geteuid() == 0 {
            if Darwin.chown(runtimeDir.path, 0, 0) != 0 {
                throw NSError(
                    domain: "SingBoxHelper",
                    code: Int(errno),
                    userInfo: [NSLocalizedDescriptionKey: L10n.t("proxy_error.runtime_chown_failed")]
                )
            }
        }
        if Darwin.chmod(runtimeDir.path, 0o700) != 0 {
            throw NSError(
                domain: "SingBoxHelper",
                code: Int(errno),
                userInfo: [NSLocalizedDescriptionKey: L10n.t("proxy_error.runtime_chmod_failed")]
            )
        }

        let targetURL = runtimeDir.appendingPathComponent("active-config.json")
        try atomicWriteSecureFile(data: data, to: targetURL, mode: 0o600)
        return targetURL
    }

    public static func stateFileURL(in coreDir: URL) -> URL {
        coreDir.appendingPathComponent("helper-state.json")
    }

    public static func loadState(in coreDir: URL) -> HelperPersistentState {
        let url = stateFileURL(in: coreDir)
        guard let data = try? Data(contentsOf: url),
              let state = try? JSONDecoder().decode(HelperPersistentState.self, from: data) else {
            return HelperPersistentState(takeoverMode: .tun)
        }
        return state
    }

    public static func saveState(_ state: HelperPersistentState, in coreDir: URL) throws {
        try FileManager.default.createDirectory(at: coreDir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(state)
        try atomicWriteSecureFile(data: data, to: stateFileURL(in: coreDir), mode: 0o600)
    }

    static func atomicWriteSecureFile(data: Data, to destinationURL: URL, mode: mode_t) throws {
        let fm = FileManager.default
        let parentDir = destinationURL.deletingLastPathComponent()
        try fm.createDirectory(at: parentDir, withIntermediateDirectories: true)
        let tempURL = parentDir.appendingPathComponent(".\(destinationURL.lastPathComponent).tmp.\(UUID().uuidString)")

        let fd = Darwin.open(tempURL.path, O_WRONLY | O_CREAT | O_EXCL, mode)
        guard fd >= 0 else {
            throw NSError(
                domain: "SingBoxHelper",
                code: Int(errno),
                userInfo: [NSLocalizedDescriptionKey: L10n.f("helper_error.create_temp_file_failed", String(cString: strerror(errno)))]
            )
        }

        var writeErr: Int32 = 0
        data.withUnsafeBytes { rawBuffer in
            guard let base = rawBuffer.baseAddress else { return }
            var offset = 0
            while offset < rawBuffer.count {
                let n = Darwin.write(fd, base.advanced(by: offset), rawBuffer.count - offset)
                if n < 0 {
                    if errno == EINTR { continue }
                    writeErr = errno
                    break
                }
                offset += n
            }
        }
        _ = Darwin.close(fd)

        if writeErr != 0 {
            try? fm.removeItem(at: tempURL)
            throw NSError(
                domain: "SingBoxHelper",
                code: Int(writeErr),
                userInfo: [NSLocalizedDescriptionKey: L10n.f("helper_error.write_file_failed", String(cString: strerror(writeErr)))]
            )
        }

        if geteuid() == 0 {
            if Darwin.chown(tempURL.path, 0, 0) != 0 {
                let err = errno
                try? fm.removeItem(at: tempURL)
                throw NSError(
                    domain: "SingBoxHelper",
                    code: Int(err),
                    userInfo: [NSLocalizedDescriptionKey: L10n.f("helper_error.chown_root_failed", String(cString: strerror(err)))]
                )
            }
        }

        if Darwin.chmod(tempURL.path, mode) != 0 {
            let err = errno
            try? fm.removeItem(at: tempURL)
            throw NSError(
                domain: "SingBoxHelper",
                code: Int(err),
                userInfo: [NSLocalizedDescriptionKey: L10n.f("helper_error.chmod_failed", String(cString: strerror(err)))]
            )
        }

        if Darwin.rename(tempURL.path, destinationURL.path) != 0 {
            let err = errno
            try? fm.removeItem(at: tempURL)
            throw NSError(
                domain: "SingBoxHelper",
                code: Int(err),
                userInfo: [NSLocalizedDescriptionKey: L10n.f("helper_error.atomic_rename_failed", String(cString: strerror(err)))]
            )
        }
    }
}

/// Shared internal alias so other core modules (e.g. `TunDNSManager`) reuse the
/// exact same atomic secure-write implementation as `TakeoverConfigDeriver`.
enum SecureFileWriter {
    static func atomicWrite(data: Data, to destinationURL: URL, mode: mode_t) throws {
        try TakeoverConfigDeriver.atomicWriteSecureFile(data: data, to: destinationURL, mode: mode)
    }
}

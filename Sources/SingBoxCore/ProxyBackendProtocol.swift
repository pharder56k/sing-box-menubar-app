import Foundation

public enum ProxyBackendError: Error, LocalizedError, Equatable, Sendable {
    case invalidURL(String)
    case nonLoopbackHost(String)
    case unauthorized(String)
    case httpStatus(Int, String)
    case grpcStatus(Int, String)
    case decodeFailed(String)
    case transport(String)

    public var errorDescription: String? {
        switch self {
        case .invalidURL(let raw):
            return L10n.f("core_error.invalid_url", raw)
        case .nonLoopbackHost(let host):
            return L10n.f("core_error.non_loopback_host", host)
        case .unauthorized(let msg):
            return msg.isEmpty ? L10n.t("core_error.unauthorized") : L10n.f("core_error.unauthorized_detail", msg)
        case .httpStatus(let code, let msg):
            return msg.isEmpty ? L10n.f("core_error.http_status", code) : L10n.f("core_error.http_status_detail", code, msg)
        case .grpcStatus(let code, let msg):
            return msg.isEmpty ? L10n.f("core_error.grpc_status", code) : L10n.f("core_error.grpc_status_detail", code, msg)
        case .decodeFailed(let reason):
            return L10n.f("core_error.decode_failed", reason)
        case .transport(let reason):
            return L10n.f("core_error.transport", reason)
        }
    }
}

public enum LoopbackURLValidator {
    public static func validate(_ rawString: String) throws -> URL {
        let trimmed = rawString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let rawHost = components.host,
              !rawHost.isEmpty else {
            throw ProxyBackendError.invalidURL(trimmed)
        }

        let normalizedHost = rawHost
            .trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
            .lowercased()

        let allowedHosts: Set<String> = ["127.0.0.1", "localhost", "::1"]
        guard allowedHosts.contains(normalizedHost) else {
            throw ProxyBackendError.nonLoopbackHost(rawHost)
        }

        guard let url = components.url else {
            throw ProxyBackendError.invalidURL(trimmed)
        }
        return url
    }

    public static func isLoopback(_ rawString: String) -> Bool {
        (try? validate(rawString)) != nil
    }

    public static func dashboardURL(from apiBaseString: String) -> URL? {
        guard let base = try? validate(apiBaseString) else { return nil }
        var normalized = base.absoluteString
        while normalized.hasSuffix("/") {
            normalized.removeLast()
        }
        return URL(string: normalized + "/dashboard/")
    }
}

public protocol ProxyBackendProtocol: Sendable {
    func getVersion() async throws -> CoreVersion
    func getClashModeStatus() async throws -> ClashModeSnapshot
    func setClashMode(_ mode: String) async throws
    func selectOutbound(groupTag: String, outboundTag: String) async throws
    func urlTest(outboundTag: String) async throws
    func subscribeStatus(interval: Duration) -> AsyncThrowingStream<CoreStatus, Error>
    func subscribeGroups() -> AsyncThrowingStream<[ProxyGroup], Error>
    func subscribeClashMode() -> AsyncThrowingStream<String, Error>
}

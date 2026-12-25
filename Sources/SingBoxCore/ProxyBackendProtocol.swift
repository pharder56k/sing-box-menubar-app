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
            return "无效的 API 地址：\(raw)"
        case .nonLoopbackHost(let host):
            return "安全限制：仅允许连接本机回环地址（127.0.0.1 / localhost / ::1），已拒绝 \(host)"
        case .unauthorized(let msg):
            return msg.isEmpty ? "API 鉴权失败，请检查 Keychain 中的 Bearer 密钥" : "API 鉴权失败：\(msg)"
        case .httpStatus(let code, let msg):
            return msg.isEmpty ? "HTTP 错误 \(code)" : "HTTP 错误 \(code)：\(msg)"
        case .grpcStatus(let code, let msg):
            return msg.isEmpty ? "gRPC 错误 (\(code))" : "gRPC 错误 (\(code))：\(msg)"
        case .decodeFailed(let reason):
            return "Protobuf 解码失败：\(reason)"
        case .transport(let reason):
            return "无法连接到 sing-box API：\(reason)"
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

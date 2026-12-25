import Foundation

/// Zero-dependency gRPC-Web client for sing-box 1.14+ native `type: "api"` (`daemon.StartedService`).
///
/// Verified against official upstream source:
/// - Repo: `SagerNet/sing-box`
/// - Tag / Commit: `v1.14.8` (`b5576563db0e9cd475f2140d40c269e99dab0085`)
/// - Proto: `https://raw.githubusercontent.com/SagerNet/sing-box/v1.14.8/daemon/started_service.proto`
/// - Auth & Bridge: `daemon/server.go` (`Authorization: Bearer <secret>`), `service/api/web_bridge.go`
///
/// Verified RPC paths & Protobuf field mappings (`package daemon; service StartedService`):
/// - `/daemon.StartedService/GetVersion` (`google.protobuf.Empty` -> `Version`)
///   - `Version`: `1: string version`, `2: int32 apiVersion`
/// - `/daemon.StartedService/SubscribeStatus` (`SubscribeStatusRequest` -> `stream Status`)
///   - `SubscribeStatusRequest`: `1: int64 interval` (Go `time.Duration` in nanoseconds; 0 defaults to 1s)
///   - `Status`: `1: uint64 memory`, `2: int32 goroutines`, `3: int32 connectionsIn`, `4: int32 connectionsOut`,
///               `5: bool trafficAvailable`, `6: int64 uplink`, `7: int64 downlink`,
///               `8: int64 uplinkTotal`, `9: int64 downlinkTotal`
/// - `/daemon.StartedService/SubscribeGroups` (`google.protobuf.Empty` -> `stream Groups`)
///   - `Groups`: `1: repeated Group group`
///   - `Group`: `1: string tag`, `2: string type`, `3: bool selectable`, `4: string selected`,
///              `5: bool isExpand`, `6: repeated GroupItem items`
///   - `GroupItem`: `1: string tag`, `2: string type`, `3: int64 urlTestTime`, `4: int32 urlTestDelay`
/// - `/daemon.StartedService/SelectOutbound` (`SelectOutboundRequest` -> `google.protobuf.Empty`)
///   - `SelectOutboundRequest`: `1: string groupTag`, `2: string outboundTag`
/// - `/daemon.StartedService/URLTest` (`URLTestRequest` -> `google.protobuf.Empty`)
///   - `URLTestRequest`: `1: string outboundTag`
/// - `/daemon.StartedService/GetClashModeStatus` (`google.protobuf.Empty` -> `ClashModeStatus`)
///   - `ClashModeStatus`: `1: repeated string modeList`, `2: string currentMode`
/// - `/daemon.StartedService/SubscribeClashMode` (`google.protobuf.Empty` -> `stream ClashMode`)
/// - `/daemon.StartedService/SetClashMode` (`ClashMode` -> `google.protobuf.Empty`)
///   - `ClashMode`: `3: string mode` (note: field number 3 in upstream proto)
public final class SingBoxGRPCWebClient: ProxyBackendProtocol, @unchecked Sendable {
    public let baseURL: URL
    private let secretProvider: @Sendable () -> String?
    private let session: URLSession
    private let ownsSession: Bool

    public init(
        baseURLString: String,
        secretProvider: @escaping @Sendable () -> String?,
        session: URLSession? = nil
    ) throws {
        self.baseURL = try LoopbackURLValidator.validate(baseURLString)
        self.secretProvider = secretProvider
        if let session {
            self.session = session
            self.ownsSession = false
        } else {
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = 10
            config.timeoutIntervalForResource = 60 * 60 * 24
            config.waitsForConnectivity = false
            // Never route loopback API calls through system proxies.
            config.connectionProxyDictionary = [:]
            self.session = URLSession(configuration: config)
            self.ownsSession = true
        }
    }

    /// Cancels all in-flight tasks and invalidates the owned URLSession to prevent socket/memory leaks.
    public func invalidate() {
        if ownsSession {
            session.invalidateAndCancel()
        }
    }

    // MARK: - Unary RPCs

    public func getVersion() async throws -> CoreVersion {
        let payload = try await performUnary(path: "/daemon.StartedService/GetVersion", requestBody: Data())
        return try Self.decodeVersion(payload)
    }

    public func getClashModeStatus() async throws -> ClashModeSnapshot {
        let payload = try await performUnary(path: "/daemon.StartedService/GetClashModeStatus", requestBody: Data())
        return try Self.decodeClashModeStatus(payload)
    }

    public func setClashMode(_ mode: String) async throws {
        var encoder = ProtobufEncoder()
        encoder.writeString(mode, fieldNumber: 3, omitIfEmpty: false)
        _ = try await performUnary(path: "/daemon.StartedService/SetClashMode", requestBody: encoder.data)
    }

    public func selectOutbound(groupTag: String, outboundTag: String) async throws {
        var encoder = ProtobufEncoder()
        encoder.writeString(groupTag, fieldNumber: 1, omitIfEmpty: false)
        encoder.writeString(outboundTag, fieldNumber: 2, omitIfEmpty: false)
        _ = try await performUnary(path: "/daemon.StartedService/SelectOutbound", requestBody: encoder.data)
    }

    public func urlTest(outboundTag: String) async throws {
        var encoder = ProtobufEncoder()
        encoder.writeString(outboundTag, fieldNumber: 1, omitIfEmpty: false)
        _ = try await performUnary(path: "/daemon.StartedService/URLTest", requestBody: encoder.data)
    }

    // MARK: - Streaming RPCs

    public func subscribeStatus(interval: Duration = .seconds(1)) -> AsyncThrowingStream<CoreStatus, Error> {
        let seconds = Double(interval.components.seconds) + Double(interval.components.attoseconds) / 1e18
        let clampedSeconds = max(0.5, seconds)
        let nanos = Int64(clampedSeconds * 1_000_000_000)

        var encoder = ProtobufEncoder()
        encoder.writeInt64(nanos, fieldNumber: 1, omitIfZero: false)
        let requestData = encoder.data

        return makeServerStream(
            path: "/daemon.StartedService/SubscribeStatus",
            requestBody: requestData
        ) { payload in
            try Self.decodeStatus(payload, intervalSeconds: clampedSeconds)
        }
    }

    public func subscribeGroups() -> AsyncThrowingStream<[ProxyGroup], Error> {
        makeServerStream(
            path: "/daemon.StartedService/SubscribeGroups",
            requestBody: Data()
        ) { payload in
            try Self.decodeGroups(payload)
        }
    }

    public func subscribeClashMode() -> AsyncThrowingStream<String, Error> {
        makeServerStream(
            path: "/daemon.StartedService/SubscribeClashMode",
            requestBody: Data()
        ) { payload in
            try Self.decodeClashMode(payload)
        }
    }

    // MARK: - HTTP / gRPC-Web Transport

    private func buildRequest(path: String, protobufPayload: Data) throws -> URLRequest {
        var normalizedBase = baseURL.absoluteString
        while normalizedBase.hasSuffix("/") {
            normalizedBase.removeLast()
        }
        guard let url = URL(string: normalizedBase + path) else {
            throw ProxyBackendError.invalidURL(normalizedBase + path)
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/grpc-web+proto", forHTTPHeaderField: "Content-Type")
        request.setValue("1", forHTTPHeaderField: "X-Grpc-Web")
        request.setValue("application/grpc-web+proto", forHTTPHeaderField: "Accept")
        if let secret = secretProvider(), !secret.isEmpty {
            request.setValue("Bearer \(secret)", forHTTPHeaderField: "Authorization")
        }
        request.httpBody = GRPCWebCodec.encodeMessage(protobufPayload)
        return request
    }

    private func performUnary(path: String, requestBody: Data) async throws -> Data {
        let request = try buildRequest(path: path, protobufPayload: requestBody)
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw ProxyBackendError.transport(error.localizedDescription)
        }

        guard let http = response as? HTTPURLResponse else {
            throw ProxyBackendError.transport("无效的 HTTP 响应")
        }
        try Self.validateHTTPResponse(http)

        if data.isEmpty {
            // Trailers-only empty response (e.g. Empty RPC response or header-only error).
            return Data()
        }

        let frames: [GRPCWebFrame]
        do {
            frames = try GRPCWebCodec.decodeFrames(from: data)
        } catch {
            throw ProxyBackendError.decodeFailed("gRPC-Web 帧解析错误：\(error)")
        }

        var messageData = Data()
        for frame in frames {
            switch frame {
            case .message(let payload):
                messageData = payload
            case .trailers(let trailers):
                try Self.validateGRPCTrailers(trailers)
            }
        }
        return messageData
    }

    private func makeServerStream<T: Sendable>(
        path: String,
        requestBody: Data,
        decode: @escaping @Sendable (Data) throws -> T
    ) -> AsyncThrowingStream<T, Error> {
        AsyncThrowingStream { continuation in
            let task = Task { [weak self] in
                guard let self else {
                    continuation.finish()
                    return
                }
                do {
                    let request = try self.buildRequest(path: path, protobufPayload: requestBody)
                    let (bytes, response) = try await self.session.bytes(for: request)
                    guard let http = response as? HTTPURLResponse else {
                        throw ProxyBackendError.transport("无效的 HTTP 流响应")
                    }
                    try Self.validateHTTPResponse(http)

                    var parser = GRPCWebStreamParser()
                    for try await byte in bytes {
                        if Task.isCancelled { break }
                        parser.append(byte)
                        let frames = try parser.drainFrames()
                        for frame in frames {
                            switch frame {
                            case .message(let payload):
                                let value = try decode(payload)
                                continuation.yield(value)
                            case .trailers(let trailers):
                                try Self.validateGRPCTrailers(trailers)
                            }
                        }
                    }
                    continuation.finish()
                } catch is CancellationError {
                    continuation.finish()
                } catch let error as ProxyBackendError {
                    continuation.finish(throwing: error)
                } catch {
                    continuation.finish(throwing: ProxyBackendError.transport(error.localizedDescription))
                }
            }
            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }

    private static func validateHTTPResponse(_ http: HTTPURLResponse) throws {
        if http.statusCode == 401 || http.statusCode == 403 {
            throw ProxyBackendError.unauthorized("HTTP \(http.statusCode)")
        }
        if !(200...299).contains(http.statusCode) {
            throw ProxyBackendError.httpStatus(http.statusCode, HTTPURLResponse.localizedString(forStatusCode: http.statusCode))
        }

        // Check header-level gRPC status (used by sing-box webResponseWriter on trailers-only responses).
        var lowerHeaders: [String: String] = [:]
        for (k, v) in http.allHeaderFields {
            lowerHeaders[String(describing: k).lowercased()] = String(describing: v)
        }
        try validateGRPCTrailers(lowerHeaders)
    }

    public static func validateGRPCTrailers(_ trailers: [String: String]) throws {
        guard let rawStatus = trailers["grpc-status"], let code = Int(rawStatus) else {
            return
        }
        guard code != 0 else { return }
        let rawMessage = trailers["grpc-message"] ?? ""
        let decodedMessage = rawMessage.removingPercentEncoding ?? rawMessage
        if code == 16 { // UNAUTHENTICATED
            throw ProxyBackendError.unauthorized(decodedMessage)
        }
        throw ProxyBackendError.grpcStatus(code, decodedMessage)
    }

    // MARK: - Protobuf Message Decoders

    public static func decodeVersion(_ data: Data) throws -> CoreVersion {
        var decoder = ProtobufDecoder(data: data)
        let fields = try decoder.readAllFields()
        var version = ""
        var apiVersion: Int32 = 0
        for field in fields {
            switch field.number {
            case 1: version = field.stringValue ?? version
            case 2: apiVersion = field.int32Value ?? apiVersion
            default: break
            }
        }
        return CoreVersion(version: version, apiVersion: apiVersion)
    }

    public static func decodeStatus(_ data: Data, intervalSeconds: Double = 1.0) throws -> CoreStatus {
        var decoder = ProtobufDecoder(data: data)
        let fields = try decoder.readAllFields()
        var memory: UInt64 = 0
        var goroutines: Int32 = 0
        var connectionsIn: Int32 = 0
        var connectionsOut: Int32 = 0
        var trafficAvailable = false
        var uplink: Int64 = 0
        var downlink: Int64 = 0
        var uplinkTotal: Int64 = 0
        var downlinkTotal: Int64 = 0

        for field in fields {
            switch field.number {
            case 1: memory = field.varintValue ?? memory
            case 2: goroutines = field.int32Value ?? goroutines
            case 3: connectionsIn = field.int32Value ?? connectionsIn
            case 4: connectionsOut = field.int32Value ?? connectionsOut
            case 5: trafficAvailable = field.boolValue ?? trafficAvailable
            case 6: uplink = field.int64Value ?? uplink
            case 7: downlink = field.int64Value ?? downlink
            case 8: uplinkTotal = field.int64Value ?? uplinkTotal
            case 9: downlinkTotal = field.int64Value ?? downlinkTotal
            default: break
            }
        }

        return CoreStatus(
            memory: memory,
            goroutines: goroutines,
            connectionsIn: connectionsIn,
            connectionsOut: connectionsOut,
            trafficAvailable: trafficAvailable,
            uplink: uplink,
            downlink: downlink,
            uplinkTotal: uplinkTotal,
            downlinkTotal: downlinkTotal,
            intervalSeconds: intervalSeconds
        )
    }

    public static func decodeGroups(_ data: Data) throws -> [ProxyGroup] {
        var decoder = ProtobufDecoder(data: data)
        let fields = try decoder.readAllFields()
        var groups: [ProxyGroup] = []
        for field in fields where field.number == 1 {
            if let groupData = field.bytesValue {
                groups.append(try decodeGroup(groupData))
            }
        }
        return groups
    }

    public static func decodeGroup(_ data: Data) throws -> ProxyGroup {
        var decoder = ProtobufDecoder(data: data)
        let fields = try decoder.readAllFields()
        var tag = ""
        var type = ""
        var selectable = false
        var selected = ""
        var isExpand = false
        var items: [ProxyGroupItem] = []

        for field in fields {
            switch field.number {
            case 1: tag = field.stringValue ?? tag
            case 2: type = field.stringValue ?? type
            case 3: selectable = field.boolValue ?? selectable
            case 4: selected = field.stringValue ?? selected
            case 5: isExpand = field.boolValue ?? isExpand
            case 6:
                if let itemData = field.bytesValue {
                    items.append(try decodeGroupItem(itemData))
                }
            default: break
            }
        }

        return ProxyGroup(
            tag: tag,
            type: type,
            selectable: selectable,
            selected: selected,
            isExpand: isExpand,
            items: items
        )
    }

    public static func decodeGroupItem(_ data: Data) throws -> ProxyGroupItem {
        var decoder = ProtobufDecoder(data: data)
        let fields = try decoder.readAllFields()
        var tag = ""
        var type = ""
        var urlTestTime: Int64 = 0
        var urlTestDelay: Int32 = 0

        for field in fields {
            switch field.number {
            case 1: tag = field.stringValue ?? tag
            case 2: type = field.stringValue ?? type
            case 3: urlTestTime = field.int64Value ?? urlTestTime
            case 4: urlTestDelay = field.int32Value ?? urlTestDelay
            default: break
            }
        }

        return ProxyGroupItem(tag: tag, type: type, urlTestTime: urlTestTime, urlTestDelay: urlTestDelay)
    }

    public static func decodeClashModeStatus(_ data: Data) throws -> ClashModeSnapshot {
        var decoder = ProtobufDecoder(data: data)
        let fields = try decoder.readAllFields()
        var modeList: [String] = []
        var currentMode = ""

        for field in fields {
            switch field.number {
            case 1:
                if let mode = field.stringValue {
                    modeList.append(mode)
                }
            case 2:
                currentMode = field.stringValue ?? currentMode
            default:
                break
            }
        }
        return ClashModeSnapshot(modeList: modeList, currentMode: currentMode)
    }

    public static func decodeClashMode(_ data: Data) throws -> String {
        var decoder = ProtobufDecoder(data: data)
        let fields = try decoder.readAllFields()
        var mode = ""
        for field in fields where field.number == 3 {
            mode = field.stringValue ?? mode
        }
        return mode
    }
}

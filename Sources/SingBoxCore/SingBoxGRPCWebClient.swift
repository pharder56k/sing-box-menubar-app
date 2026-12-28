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
    public static let unaryTimeoutInterval: TimeInterval = 10
    public static let streamTimeoutInterval: TimeInterval = 60 * 60 * 24

    public let baseURL: URL
    private let secretProvider: @Sendable () -> String?
    private let session: URLSession
    private let ownsSession: Bool

    private let stateLock = NSLock()
    private var isInvalidated = false
    private var activeTasks: [Int: URLSessionTask] = [:]
    private let streamRouter: SessionStreamRouter?

    internal var sessionTimeoutIntervalForRequest: TimeInterval {
        session.configuration.timeoutIntervalForRequest
    }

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
            self.streamRouter = nil
        } else {
            let config = URLSessionConfiguration.ephemeral
            // Keep session-level request timeout at 24h so idle long-lived server streams
            // (SubscribeGroups / SubscribeClashMode / SubscribeStatus) never time out after 10s.
            // Unary RPCs enforce a 10s per-request timeout on their URLRequest.
            config.timeoutIntervalForRequest = Self.streamTimeoutInterval
            config.timeoutIntervalForResource = Self.streamTimeoutInterval
            config.waitsForConnectivity = false
            // Never route loopback API calls through system proxies.
            config.connectionProxyDictionary = [:]
            let router = SessionStreamRouter()
            self.streamRouter = router
            self.session = URLSession(configuration: config, delegate: router, delegateQueue: nil)
            self.ownsSession = true
        }
    }

    /// Cancels all in-flight tasks and invalidates the owned URLSession to prevent socket/memory leaks.
    /// Serialized with task creation under `stateLock` so no task can ever be created on an invalidated session.
    public func invalidate() {
        let tasksToCancel: [URLSessionTask]
        let sessionToInvalidate: URLSession?
        let routerToInvalidate: SessionStreamRouter?

        stateLock.lock()
        if isInvalidated {
            stateLock.unlock()
            return
        }
        isInvalidated = true
        tasksToCancel = Array(activeTasks.values)
        activeTasks.removeAll()
        sessionToInvalidate = ownsSession ? session : nil
        routerToInvalidate = streamRouter
        stateLock.unlock()

        routerToInvalidate?.invalidateAll()
        for task in tasksToCancel {
            task.cancel()
        }
        sessionToInvalidate?.invalidateAndCancel()
    }

    private func checkNotInvalidated() throws {
        stateLock.lock()
        let invalidated = isInvalidated
        stateLock.unlock()
        if invalidated || Task.isCancelled {
            throw CancellationError()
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

    internal func buildRequest(
        path: String,
        protobufPayload: Data,
        timeoutInterval: TimeInterval = SingBoxGRPCWebClient.unaryTimeoutInterval
    ) throws -> URLRequest {
        var normalizedBase = baseURL.absoluteString
        while normalizedBase.hasSuffix("/") {
            normalizedBase.removeLast()
        }
        guard let url = URL(string: normalizedBase + path) else {
            throw ProxyBackendError.invalidURL(normalizedBase + path)
        }
        var request = URLRequest(url: url, timeoutInterval: timeoutInterval)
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
        try checkNotInvalidated()
        let request = try buildRequest(
            path: path,
            protobufPayload: requestBody,
            timeoutInterval: Self.unaryTimeoutInterval
        )
        let (data, response) = try await executeUnaryDataTask(for: request)

        guard let http = response as? HTTPURLResponse else {
            throw ProxyBackendError.transport(L10n.t("core_error.invalid_http_response"))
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
            throw ProxyBackendError.decodeFailed(L10n.f("core_error.grpc_frame_decode_failed", String(describing: error)))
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

    /// Creates and resumes a `URLSessionDataTask` strictly inside `stateLock` so `invalidate()`
    /// can never call `session.invalidateAndCancel()` before task creation completes.
    private func executeUnaryDataTask(for request: URLRequest) async throws -> (Data, URLResponse) {
        try checkNotInvalidated()

        let handle = UnaryTaskHandle()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let resumeGuard = UnaryResumeGuard(continuation: continuation)
                let idBox = TaskIDBox()
                var taskToCancelOutsideLock: URLSessionDataTask?

                stateLock.lock()
                if isInvalidated || Task.isCancelled || handle.wasCancelled {
                    stateLock.unlock()
                    resumeGuard.resume(throwing: CancellationError())
                    return
                }

                let task = session.dataTask(with: request) { [weak self] data, response, error in
                    let clientInvalidated: Bool
                    if let self {
                        self.stateLock.lock()
                        if let taskID = idBox.get() {
                            self.activeTasks.removeValue(forKey: taskID)
                        }
                        clientInvalidated = self.isInvalidated
                        self.stateLock.unlock()
                    } else {
                        clientInvalidated = true
                    }

                    if let error {
                        let nsError = error as NSError
                        if clientInvalidated
                            || handle.wasCancelled
                            || (nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled) {
                            resumeGuard.resume(throwing: CancellationError())
                        } else {
                            resumeGuard.resume(throwing: ProxyBackendError.transport(error.localizedDescription))
                        }
                        return
                    }

                    if clientInvalidated || handle.wasCancelled {
                        resumeGuard.resume(throwing: CancellationError())
                        return
                    }

                    guard let data, let response else {
                        resumeGuard.resume(throwing: ProxyBackendError.transport(L10n.t("core_error.empty_http_response")))
                        return
                    }
                    resumeGuard.resume(returning: (data, response))
                }

                let taskID = task.taskIdentifier
                idBox.set(taskID)
                if handle.attach(task) {
                    activeTasks[taskID] = task
                    task.resume()
                } else {
                    taskToCancelOutsideLock = task
                }
                stateLock.unlock()

                if let taskToCancelOutsideLock {
                    taskToCancelOutsideLock.cancel()
                    resumeGuard.resume(throwing: CancellationError())
                }
            }
        } onCancel: {
            handle.cancel()
        }
    }

    private func makeServerStream<T: Sendable>(
        path: String,
        requestBody: Data,
        decode: @escaping @Sendable (Data) throws -> T
    ) -> AsyncThrowingStream<T, Error> {
        AsyncThrowingStream { continuation in
            stateLock.lock()
            let alreadyInvalidated = isInvalidated
            stateLock.unlock()
            if alreadyInvalidated {
                continuation.finish(throwing: CancellationError())
                return
            }

            let request: URLRequest
            do {
                request = try buildRequest(
                    path: path,
                    protobufPayload: requestBody,
                    timeoutInterval: Self.streamTimeoutInterval
                )
            } catch {
                continuation.finish(throwing: error)
                return
            }

            let delegate = GRPCWebStreamTaskDelegate<T>(
                continuation: continuation,
                decode: decode,
                onComplete: { [weak self] taskID in
                    guard let self else { return true }
                    self.stateLock.lock()
                    self.activeTasks.removeValue(forKey: taskID)
                    let invalidated = self.isInvalidated
                    self.stateLock.unlock()
                    return invalidated
                }
            )

            stateLock.lock()
            if isInvalidated {
                stateLock.unlock()
                continuation.finish(throwing: CancellationError())
                return
            }

            let task = session.dataTask(with: request)
            let taskID = task.taskIdentifier
            if let streamRouter {
                streamRouter.register(delegate, forTaskID: taskID)
            } else {
                task.delegate = delegate
            }
            activeTasks[taskID] = task
            task.resume()
            stateLock.unlock()

            continuation.onTermination = { [weak self, weak task] _ in
                delegate.markCancelledByConsumer()
                if let self {
                    self.stateLock.lock()
                    self.activeTasks.removeValue(forKey: taskID)
                    self.stateLock.unlock()
                    self.streamRouter?.unregister(taskID: taskID)
                }
                task?.cancel()
            }
        }
    }

    fileprivate static func validateHTTPResponse(_ http: HTTPURLResponse) throws {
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

// MARK: - Internal Thread-Safe Task & Stream Helpers

private final class UnaryTaskHandle: @unchecked Sendable {
    private let lock = NSLock()
    private var task: URLSessionDataTask?
    private var cancelled = false

    var wasCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    func attach(_ task: URLSessionDataTask) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if cancelled {
            return false
        }
        self.task = task
        return true
    }

    func cancel() {
        let taskToCancel: URLSessionDataTask?
        lock.lock()
        cancelled = true
        taskToCancel = task
        task = nil
        lock.unlock()
        taskToCancel?.cancel()
    }
}

private final class UnaryResumeGuard: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<(Data, URLResponse), Error>?

    init(continuation: CheckedContinuation<(Data, URLResponse), Error>) {
        self.continuation = continuation
    }

    func resume(returning value: (Data, URLResponse)) {
        let cont: CheckedContinuation<(Data, URLResponse), Error>?
        lock.lock()
        cont = continuation
        continuation = nil
        lock.unlock()
        cont?.resume(returning: value)
    }

    func resume(throwing error: Error) {
        let cont: CheckedContinuation<(Data, URLResponse), Error>?
        lock.lock()
        cont = continuation
        continuation = nil
        lock.unlock()
        cont?.resume(throwing: error)
    }
}

private final class TaskIDBox: @unchecked Sendable {
    private let lock = NSLock()
    private var taskID: Int?

    func set(_ id: Int) {
        lock.lock()
        taskID = id
        lock.unlock()
    }

    func get() -> Int? {
        lock.lock()
        defer { lock.unlock() }
        return taskID
    }
}

private protocol StreamTaskHandling: AnyObject, Sendable {
    func handleResponse(_ response: URLResponse) -> URLSession.ResponseDisposition
    func handleData(_ data: Data, task: URLSessionDataTask)
    func handleCompletion(taskID: Int, error: Error?, routerInvalidated: Bool)
    func finishAsInvalidated()
    func markCancelledByConsumer()
}

private final class SessionStreamRouter: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var handlers: [Int: any StreamTaskHandling] = [:]
    private var invalidated = false

    func register(_ handler: any StreamTaskHandling, forTaskID taskID: Int) {
        lock.lock()
        if invalidated {
            lock.unlock()
            handler.finishAsInvalidated()
            return
        }
        handlers[taskID] = handler
        lock.unlock()
    }

    func unregister(taskID: Int) {
        lock.lock()
        handlers.removeValue(forKey: taskID)
        lock.unlock()
    }

    func invalidateAll() {
        lock.lock()
        invalidated = true
        let activeHandlers = Array(handlers.values)
        handlers.removeAll()
        lock.unlock()

        for handler in activeHandlers {
            handler.finishAsInvalidated()
        }
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        lock.lock()
        let handler = handlers[dataTask.taskIdentifier]
        lock.unlock()

        guard let handler else {
            completionHandler(.cancel)
            return
        }
        completionHandler(handler.handleResponse(response))
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.lock()
        let handler = handlers[dataTask.taskIdentifier]
        lock.unlock()
        handler?.handleData(data, task: dataTask)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        let handler = handlers.removeValue(forKey: task.taskIdentifier)
        let wasInvalidated = invalidated
        lock.unlock()
        handler?.handleCompletion(taskID: task.taskIdentifier, error: error, routerInvalidated: wasInvalidated)
    }
}

private final class GRPCWebStreamTaskDelegate<T: Sendable>: NSObject, URLSessionDataDelegate, StreamTaskHandling, @unchecked Sendable {
    private let lock = NSLock()
    private let continuation: AsyncThrowingStream<T, Error>.Continuation
    private let decode: @Sendable (Data) throws -> T
    private let onComplete: @Sendable (Int) -> Bool
    private var parser = GRPCWebStreamParser()
    private var isFinished = false
    private var isCancelledByConsumer = false

    init(
        continuation: AsyncThrowingStream<T, Error>.Continuation,
        decode: @escaping @Sendable (Data) throws -> T,
        onComplete: @escaping @Sendable (Int) -> Bool
    ) {
        self.continuation = continuation
        self.decode = decode
        self.onComplete = onComplete
    }

    func markCancelledByConsumer() {
        lock.lock()
        isCancelledByConsumer = true
        lock.unlock()
    }

    func finishAsInvalidated() {
        finish(throwing: CancellationError())
    }

    private func finish(throwing error: Error? = nil) {
        lock.lock()
        guard !isFinished else {
            lock.unlock()
            return
        }
        isFinished = true
        lock.unlock()

        // Invoke continuation.finish strictly outside `lock` because Swift synchronously runs
        // `continuation.onTermination` (which calls `markCancelledByConsumer()`) on this thread.
        if let error {
            continuation.finish(throwing: error)
        } else {
            continuation.finish()
        }
    }

    func handleResponse(_ response: URLResponse) -> URLSession.ResponseDisposition {
        guard let http = response as? HTTPURLResponse else {
            finish(throwing: ProxyBackendError.transport(L10n.t("core_error.invalid_http_stream_response")))
            return .cancel
        }

        do {
            try SingBoxGRPCWebClient.validateHTTPResponse(http)
            return .allow
        } catch {
            finish(throwing: error)
            return .cancel
        }
    }

    func handleData(_ data: Data, task: URLSessionDataTask) {
        var valuesToYield: [T] = []
        var terminalError: Error?

        lock.lock()
        if !isFinished && !isCancelledByConsumer {
            do {
                parser.append(data)
                let frames = try parser.drainFrames()
                for frame in frames {
                    switch frame {
                    case .message(let payload):
                        valuesToYield.append(try decode(payload))
                    case .trailers(let trailers):
                        try SingBoxGRPCWebClient.validateGRPCTrailers(trailers)
                    }
                }
            } catch let error as ProxyBackendError {
                terminalError = error
            } catch {
                terminalError = ProxyBackendError.decodeFailed(L10n.f("core_error.grpc_stream_decode_failed", String(describing: error)))
            }
        }
        lock.unlock()

        for value in valuesToYield {
            continuation.yield(value)
        }
        if let terminalError {
            finish(throwing: terminalError)
            task.cancel()
        }
    }

    func handleCompletion(taskID: Int, error: Error?, routerInvalidated: Bool) {
        let clientInvalidated = onComplete(taskID) || routerInvalidated

        lock.lock()
        if isFinished {
            lock.unlock()
            return
        }
        let consumerCancelled = isCancelledByConsumer
        isFinished = true
        lock.unlock()

        if let error {
            let nsError = error as NSError
            if clientInvalidated
                || consumerCancelled
                || (nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled) {
                continuation.finish(throwing: CancellationError())
            } else {
                continuation.finish(throwing: ProxyBackendError.transport(error.localizedDescription))
            }
        } else if clientInvalidated || consumerCancelled {
            continuation.finish(throwing: CancellationError())
        } else {
            continuation.finish()
        }
    }

    // Fallback delegate methods when an external URLSession without SessionStreamRouter is injected.
    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        completionHandler(handleResponse(response))
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        handleData(data, task: dataTask)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        handleCompletion(taskID: task.taskIdentifier, error: error, routerInvalidated: false)
    }
}

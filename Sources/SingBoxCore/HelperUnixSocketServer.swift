import Darwin
import Foundation

public enum HelperServerError: Error, LocalizedError, Sendable {
    case socketCreationFailed(String)
    case bindFailed(String)
    case permissionSetupFailed(String)
    case listenFailed(String)

    public var errorDescription: String? {
        switch self {
        case .socketCreationFailed(let msg): return L10n.f("helper_server.socket_create_failed", msg)
        case .bindFailed(let msg): return L10n.f("helper_server.bind_failed", msg)
        case .permissionSetupFailed(let msg): return L10n.f("helper_server.permission_failed", msg)
        case .listenFailed(let msg): return L10n.f("helper_server.listen_failed", msg)
        }
    }
}

/// Local Unix Domain Socket JSON-line RPC server with atomic `umask(0o177)` + `0600` permissions,
/// checked `chown`/`chmod`, bounded concurrent connection workers, wall-clock read deadline,
/// and `getpeereid` (LOCAL_PEERCRED) UID enforcement.
public final class HelperUnixSocketServer: @unchecked Sendable {
    public let socketPath: String
    public let allowedUID: uid_t
    private let handler: @Sendable (HelperRequest) async -> HelperResponse
    private let requestReadDeadlineSeconds: TimeInterval

    private let lock = NSLock()
    private var listenFD: Int32 = -1
    private var isStopped: Bool = false
    private let acceptQueue = DispatchQueue(
        label: "com.harder.sing-box-helper.accept",
        qos: .userInitiated
    )
    private let handlerQueue = DispatchQueue(
        label: "com.harder.sing-box-helper.connections",
        qos: .userInitiated,
        attributes: .concurrent
    )
    private let connectionSlots = DispatchSemaphore(value: 16)

    public init(
        socketPath: String,
        allowedUID: uid_t,
        requestReadDeadlineSeconds: TimeInterval = 5.0,
        handler: @escaping @Sendable (HelperRequest) async -> HelperResponse
    ) {
        self.socketPath = socketPath
        self.allowedUID = allowedUID
        self.requestReadDeadlineSeconds = max(0.5, requestReadDeadlineSeconds)
        self.handler = handler
    }

    public convenience init(engine: HelperDaemonEngine) {
        self.init(
            socketPath: engine.config.socketPath,
            allowedUID: engine.config.allowedUID,
            handler: { request in
                await engine.handle(request)
            }
        )
    }

    public func start() throws {
        let parentDir = URL(fileURLWithPath: socketPath).deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parentDir, withIntermediateDirectories: true)

        // Remove stale socket file if present.
        _ = Darwin.unlink(socketPath)

        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw HelperServerError.socketCreationFailed(String(cString: strerror(errno)))
        }

        var (addr, addrLen) = try UnixSocketAddressHelper.makeAddress(path: socketPath)

        // Restrict process umask around bind() so the socket node never appears world/group-accessible.
        let previousUmask = Darwin.umask(0o177)
        let bindResult: Int32
        let bindErrno: Int32
        do {
            bindResult = withUnsafePointer(to: &addr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                    Darwin.bind(fd, sockPtr, addrLen)
                }
            }
            bindErrno = errno
            _ = Darwin.umask(previousUmask)
        }

        guard bindResult == 0 else {
            let errMsg = String(cString: strerror(bindErrno))
            _ = Darwin.close(fd)
            throw HelperServerError.bindFailed(errMsg)
        }

        // Enforce strict owner-only socket access (0600); when running as root, chown to allowedUID
        // and verify both chown and chmod succeed before listening.
        if geteuid() == 0 {
            if Darwin.chown(socketPath, allowedUID, 0) != 0 {
                let errMsg = String(cString: strerror(errno))
                _ = Darwin.close(fd)
                _ = Darwin.unlink(socketPath)
                throw HelperServerError.permissionSetupFailed(L10n.f("helper_error.chown_failed", errMsg))
            }
        }
        if Darwin.chmod(socketPath, 0o600) != 0 {
            let errMsg = String(cString: strerror(errno))
            _ = Darwin.close(fd)
            _ = Darwin.unlink(socketPath)
            throw HelperServerError.permissionSetupFailed(L10n.f("helper_error.chmod_0600_failed", errMsg))
        }

        guard Darwin.listen(fd, 16) == 0 else {
            let errMsg = String(cString: strerror(errno))
            _ = Darwin.close(fd)
            _ = Darwin.unlink(socketPath)
            throw HelperServerError.listenFailed(errMsg)
        }

        lock.lock()
        self.listenFD = fd
        self.isStopped = false
        lock.unlock()

        acceptQueue.async { [weak self] in
            self?.acceptLoop(listenFD: fd)
        }
    }

    public func stop() {
        lock.lock()
        let fd = listenFD
        listenFD = -1
        isStopped = true
        lock.unlock()

        if fd >= 0 {
            _ = Darwin.shutdown(fd, SHUT_RDWR)
            _ = Darwin.close(fd)
        }
        _ = Darwin.unlink(socketPath)
    }

    private func acceptLoop(listenFD: Int32) {
        while true {
            var clientAddr = sockaddr_un()
            var clientLen = socklen_t(MemoryLayout<sockaddr_un>.size)
            let clientFD = withUnsafeMutablePointer(to: &clientAddr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                    Darwin.accept(listenFD, sockPtr, &clientLen)
                }
            }

            if clientFD < 0 {
                let err = errno
                if err == EINTR { continue }
                lock.lock()
                let stopped = isStopped
                lock.unlock()
                if stopped || err == EBADF || err == EINVAL {
                    break
                }
                continue
            }

            // Never block acceptLoop on slow clients: dispatch onto bounded concurrent worker queue.
            if connectionSlots.wait(timeout: .now() + .milliseconds(200)) == .timedOut {
                Self.writeResponseAndClose(
                    fd: clientFD,
                    response: .failure(code: .internalError, message: L10n.t("helper_server.too_many_connections"))
                )
                continue
            }

            let workHandler = self.handler
            let allowed = self.allowedUID
            let readDeadline = self.requestReadDeadlineSeconds
            let slots = self.connectionSlots

            handlerQueue.async {
                Self.handleConnection(
                    clientFD: clientFD,
                    allowedUID: allowed,
                    readDeadlineSeconds: readDeadline,
                    handler: workHandler,
                    releaseSlot: { slots.signal() }
                )
            }
        }
    }

    private static func handleConnection(
        clientFD: Int32,
        allowedUID: uid_t,
        readDeadlineSeconds: TimeInterval,
        handler: @escaping @Sendable (HelperRequest) async -> HelperResponse,
        releaseSlot: @escaping @Sendable () -> Void
    ) {
        UnixSocketAddressHelper.configureTimeouts(fd: clientFD, seconds: max(readDeadlineSeconds, 20))

        // Verify peer UID via getpeereid (LOCAL_PEERCRED on macOS).
        var peerUID: uid_t = 0
        var peerGID: gid_t = 0
        guard Darwin.getpeereid(clientFD, &peerUID, &peerGID) == 0 else {
            writeResponseAndClose(
                fd: clientFD,
                response: .failure(code: .unauthorized, message: L10n.t("helper_server.getpeereid_failed"))
            )
            releaseSlot()
            return
        }

        guard peerUID == allowedUID || peerUID == 0 else {
            writeResponseAndClose(
                fd: clientFD,
                response: .failure(code: .unauthorized, message: L10n.f("helper_server.unauthorized_uid", Int(peerUID)))
            )
            releaseSlot()
            return
        }

        let rawLine: Data
        do {
            rawLine = try UnixSocketAddressHelper.readLine(
                fd: clientFD,
                maxBytes: HelperConstants.maxMessageBytes,
                deadlineSeconds: readDeadlineSeconds
            )
        } catch {
            writeResponseAndClose(
                fd: clientFD,
                response: .failure(code: .invalidArgument, message: error.localizedDescription)
            )
            releaseSlot()
            return
        }

        let request: HelperRequest
        do {
            request = try HelperWireCodec.decodeLine(HelperRequest.self, from: rawLine)
        } catch let validationError as HelperProtocolValidationError {
            writeResponseAndClose(
                fd: clientFD,
                response: .failure(code: validationError.code, message: validationError.localizedDescription)
            )
            releaseSlot()
            return
        } catch {
            writeResponseAndClose(
                fd: clientFD,
                response: .failure(code: .invalidArgument, message: error.localizedDescription)
            )
            releaseSlot()
            return
        }

        // Enforce command whitelist & argument validation before touching daemon engine.
        if case .failure(let validationError) = request.validate() {
            writeResponseAndClose(
                fd: clientFD,
                response: .failure(code: validationError.code, message: validationError.localizedDescription)
            )
            releaseSlot()
            return
        }

        // Always close clientFD and release semaphore slot unconditionally in defer, independent of server lifetime.
        Task {
            defer {
                releaseSlot()
            }
            let response = await handler(request)
            writeResponseAndClose(fd: clientFD, response: response)
        }
    }

    private static func writeResponseAndClose(fd: Int32, response: HelperResponse) {
        defer { _ = Darwin.close(fd) }
        if let encoded = try? HelperWireCodec.encodeLine(response) {
            try? UnixSocketAddressHelper.writeAll(fd: fd, data: encoded)
        }
    }
}

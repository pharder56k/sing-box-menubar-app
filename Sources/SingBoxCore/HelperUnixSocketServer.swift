import Darwin
import Foundation

public enum HelperServerError: Error, LocalizedError, Sendable {
    case socketCreationFailed(String)
    case bindFailed(String)
    case listenFailed(String)

    public var errorDescription: String? {
        switch self {
        case .socketCreationFailed(let msg): return "创建 Unix Socket 失败：\(msg)"
        case .bindFailed(let msg): return "绑定 Unix Socket 失败：\(msg)"
        case .listenFailed(let msg): return "监听 Unix Socket 失败：\(msg)"
        }
    }
}

/// Local Unix Domain Socket JSON-line RPC server with `0600` permissions and `getpeereid` (LOCAL_PEERCRED) UID enforcement.
public final class HelperUnixSocketServer: @unchecked Sendable {
    public let socketPath: String
    public let allowedUID: uid_t
    private let handler: @Sendable (HelperRequest) async -> HelperResponse

    private let lock = NSLock()
    private var listenFD: Int32 = -1
    private var isStopped: Bool = false
    private let acceptQueue = DispatchQueue(
        label: "com.harder.sing-box-helper.accept",
        qos: .userInitiated
    )

    public init(
        socketPath: String,
        allowedUID: uid_t,
        handler: @escaping @Sendable (HelperRequest) async -> HelperResponse
    ) {
        self.socketPath = socketPath
        self.allowedUID = allowedUID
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
        let bindResult = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.bind(fd, sockPtr, addrLen)
            }
        }
        guard bindResult == 0 else {
            let errMsg = String(cString: strerror(errno))
            _ = Darwin.close(fd)
            throw HelperServerError.bindFailed(errMsg)
        }

        // Enforce strict owner-only socket access (0600); when running as root, chown to allowedUID so
        // only the authorized macOS user (and root) can connect.
        if geteuid() == 0 {
            _ = Darwin.chown(socketPath, allowedUID, 0)
        }
        _ = Darwin.chmod(socketPath, 0o600)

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

            handleConnection(clientFD: clientFD)
        }
    }

    private func handleConnection(clientFD: Int32) {
        UnixSocketAddressHelper.configureTimeouts(fd: clientFD, seconds: 20)

        // Verify peer UID via getpeereid (LOCAL_PEERCRED on macOS).
        var peerUID: uid_t = 0
        var peerGID: gid_t = 0
        guard Darwin.getpeereid(clientFD, &peerUID, &peerGID) == 0 else {
            writeResponseAndClose(
                fd: clientFD,
                response: .failure(code: .unauthorized, message: "无法校验客户端身份（getpeereid 失败）")
            )
            return
        }

        guard peerUID == allowedUID || peerUID == 0 else {
            writeResponseAndClose(
                fd: clientFD,
                response: .failure(code: .unauthorized, message: "拒绝未授权 UID \(peerUID) 访问 SingBoxHelper")
            )
            return
        }

        let rawLine: Data
        do {
            rawLine = try UnixSocketAddressHelper.readLine(fd: clientFD)
        } catch {
            writeResponseAndClose(
                fd: clientFD,
                response: .failure(code: .invalidArgument, message: error.localizedDescription)
            )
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
            return
        } catch {
            writeResponseAndClose(
                fd: clientFD,
                response: .failure(code: .invalidArgument, message: error.localizedDescription)
            )
            return
        }

        // Enforce command whitelist & argument validation before touching daemon engine.
        if case .failure(let validationError) = request.validate() {
            writeResponseAndClose(
                fd: clientFD,
                response: .failure(code: validationError.code, message: validationError.localizedDescription)
            )
            return
        }

        let workHandler = self.handler
        Task { [weak self] in
            let response = await workHandler(request)
            self?.writeResponseAndClose(fd: clientFD, response: response)
        }
    }

    private func writeResponseAndClose(fd: Int32, response: HelperResponse) {
        defer { _ = Darwin.close(fd) }
        if let encoded = try? HelperWireCodec.encodeLine(response) {
            try? UnixSocketAddressHelper.writeAll(fd: fd, data: encoded)
        }
    }
}

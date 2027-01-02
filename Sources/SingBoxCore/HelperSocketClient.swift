import Darwin
import Foundation

public enum HelperClientError: Error, LocalizedError, Equatable, Sendable {
    case helperNotInstalled(socketPath: String)
    case connectionFailed(String)
    case timeout
    case invalidResponse(String)
    case externalConflict(pids: [Int32], message: String)
    case daemonError(code: String?, message: String)

    public var isNotInstalled: Bool {
        if case .helperNotInstalled = self { return true }
        return false
    }

    public var isUnknownCommand: Bool {
        if case .daemonError(let code, _) = self {
            return code == HelperErrorCode.unknownCommand.rawValue
        }
        return false
    }

    public var errorDescription: String? {
        switch self {
        case .helperNotInstalled(let path):
            return L10n.f("helper_client.not_installed", path)
        case .connectionFailed(let reason):
            return L10n.f("helper_client.connection_failed", reason)
        case .timeout:
            return L10n.t("helper_client.timeout")
        case .invalidResponse(let reason):
            return L10n.f("helper_client.invalid_response", reason)
        case .externalConflict(let pids, let message):
            if !message.isEmpty { return message }
            let pidList = pids.map(String.init).joined(separator: ", ")
            return L10n.f("helper_client.external_conflict", pidList)
        case .daemonError(_, let message):
            return message
        }
    }
}

public protocol HelperManaging: Sendable {
    var socketPath: String { get }
    func isHelperInstalled() -> Bool
    func send(_ request: HelperRequest, timeout: TimeInterval) async throws -> HelperResponse
}

public extension HelperManaging {
    func getStatus() async throws -> HelperStatusPayload {
        let response = try await send(HelperRequest(command: .status), timeout: 10)
        return try unwrapStatus(from: response)
    }

    func startCore() async throws -> HelperStatusPayload {
        let response = try await send(HelperRequest(command: .start), timeout: 20)
        return try unwrapStatus(from: response)
    }

    func stopCore() async throws -> HelperStatusPayload {
        let response = try await send(HelperRequest(command: .stop), timeout: 15)
        return try unwrapStatus(from: response)
    }

    func restartCore() async throws -> HelperStatusPayload {
        let response = try await send(HelperRequest(command: .restart), timeout: 25)
        return try unwrapStatus(from: response)
    }

    func updateCore(targetVersion: String? = nil) async throws -> HelperResponse {
        let response = try await send(
            HelperRequest(command: .updateCore, targetVersion: targetVersion),
            timeout: 180
        )
        try validateResponseOK(response)
        return response
    }

    func rollbackCore() async throws -> HelperResponse {
        let response = try await send(HelperRequest(command: .rollbackCore), timeout: 30)
        try validateResponseOK(response)
        return response
    }

    func refreshRuleSet() async throws -> HelperResponse {
        let response = try await send(HelperRequest(command: .refreshRuleset), timeout: 30)
        try validateResponseOK(response)
        return response
    }

    func inspectRuleSets() async throws -> RuleSetInspectionReport? {
        let response = try await send(HelperRequest(command: .inspectRulesets), timeout: 10)
        let status = try unwrapStatus(from: response)
        return status.ruleSetSummary
    }

    func setRuleSetUpdateInterval(_ interval: String) async throws -> HelperResponse {
        let response = try await send(
            HelperRequest.setRuleSetUpdateInterval(interval),
            timeout: 30
        )
        try validateResponseOK(response)
        return response
    }

    func setTakeoverMode(_ mode: TakeoverMode) async throws -> HelperStatusPayload {
        let response = try await send(HelperRequest(command: .setTakeoverMode, mode: mode), timeout: 25)
        return try unwrapStatus(from: response)
    }

    func installAppUpdate(stagedAppPath: String? = nil, stagedDMGPath: String? = nil, expectedVersion: String) async throws -> HelperResponse {
        let response = try await send(
            HelperRequest(
                command: .installAppUpdate,
                stagedAppPath: stagedAppPath,
                stagedDMGPath: stagedDMGPath,
                expectedVersion: expectedVersion
            ),
            timeout: 120
        )
        try validateResponseOK(response)
        return response
    }

    func exportConfig(toStagedPath stagedPath: String) async throws -> HelperResponse {
        let response = try await send(
            HelperRequest(
                command: .exportConfig,
                stagedConfigPath: stagedPath
            ),
            timeout: 15
        )
        try validateResponseOK(response)
        return response
    }

    func applyConfig(fromStagedPath stagedPath: String, preserveLocalAPI: Bool = true) async throws -> HelperResponse {
        let response = try await send(
            HelperRequest(
                command: .applyConfig,
                stagedConfigPath: stagedPath,
                preserveLocalAPI: preserveLocalAPI
            ),
            timeout: 30
        )
        try validateResponseOK(response)
        return response
    }

    /// Rotates the local loopback API secret inside the managed `config.json` via the privileged helper.
    /// Never logs the returned secret.
    func rotateAPISecret() async throws -> (secret: String, status: HelperStatusPayload?) {
        let response = try await send(HelperRequest(command: .rotateAPISecret), timeout: 30)
        try validateResponseOK(response)
        guard let rawSecret = response.rotatedAPISecret else {
            throw HelperClientError.invalidResponse(L10n.t("helper_client.missing_rotated_secret"))
        }
        let secret = rawSecret.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !secret.isEmpty else {
            throw HelperClientError.invalidResponse(L10n.t("helper_client.missing_rotated_secret"))
        }
        return (secret: secret, status: response.status)
    }

    private func validateResponseOK(_ response: HelperResponse) throws {
        guard response.ok else {
            if response.code == HelperErrorCode.externalConflict.rawValue {
                throw HelperClientError.externalConflict(
                    pids: response.status?.externalConflictPIDs ?? [],
                    message: response.message ?? ""
                )
            }
            throw HelperClientError.daemonError(
                code: response.code,
                message: response.message ?? L10n.t("helper_client.operation_failed")
            )
        }
    }

    private func unwrapStatus(from response: HelperResponse) throws -> HelperStatusPayload {
        try validateResponseOK(response)
        guard let status = response.status else {
            throw HelperClientError.invalidResponse(L10n.t("helper_client.missing_status_field"))
        }
        return status
    }
}

/// Shared Unix Domain Socket address helper (POSIX AF_UNIX).
enum UnixSocketAddressHelper {
    static func makeAddress(path: String) throws -> (sockaddr_un, socklen_t) {
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let maxLen = MemoryLayout.size(ofValue: addr.sun_path)
        let utf8 = Array(path.utf8)
        guard !utf8.isEmpty, utf8.count < maxLen else {
            throw HelperClientError.connectionFailed(L10n.f("helper_client.socket_path_too_long", utf8.count, maxLen))
        }

        withUnsafeMutableBytes(of: &addr.sun_path) { rawBuffer in
            rawBuffer.initializeMemory(as: UInt8.self, repeating: 0)
            for (index, byte) in utf8.enumerated() {
                rawBuffer[index] = byte
            }
        }
        addr.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        return (addr, socklen_t(MemoryLayout<sockaddr_un>.size))
    }

    static func configureTimeouts(fd: Int32, seconds: TimeInterval) {
        let clamped = max(1.0, seconds)
        let wholeSeconds = Int(clamped)
        let microSeconds = Int32((clamped - Double(wholeSeconds)) * 1_000_000)
        var tv = timeval(tv_sec: wholeSeconds, tv_usec: microSeconds)
        withUnsafePointer(to: &tv) { ptr in
            _ = setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, ptr, socklen_t(MemoryLayout<timeval>.size))
            _ = setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, ptr, socklen_t(MemoryLayout<timeval>.size))
        }
        var noSigPipe: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
    }

    static func writeAll(fd: Int32, data: Data) throws {
        try data.withUnsafeBytes { rawBuffer in
            guard let base = rawBuffer.baseAddress else { return }
            var totalWritten = 0
            while totalWritten < rawBuffer.count {
                let written = Darwin.write(fd, base.advanced(by: totalWritten), rawBuffer.count - totalWritten)
                if written < 0 {
                    if errno == EINTR { continue }
                    if errno == EAGAIN || errno == EWOULDBLOCK {
                        throw HelperClientError.timeout
                    }
                    throw HelperClientError.connectionFailed(String(cString: strerror(errno)))
                }
                if written == 0 {
                    throw HelperClientError.connectionFailed(L10n.t("helper_client.connection_closed"))
                }
                totalWritten += written
            }
        }
    }

    static func readLine(
        fd: Int32,
        maxBytes: Int = HelperConstants.maxMessageBytes,
        deadlineSeconds: TimeInterval? = nil
    ) throws -> Data {
        var accumulated = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        let deadline: Date? = deadlineSeconds.map { Date().addingTimeInterval(max(0.1, $0)) }

        while true {
            if let deadline {
                let remaining = deadline.timeIntervalSinceNow
                if remaining <= 0 {
                    throw HelperClientError.timeout
                }
                let timeoutMs = Int32(min(Double(Int32.max), max(1.0, remaining * 1000.0)))
                var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
                let ready = Darwin.poll(&pfd, 1, timeoutMs)
                if ready < 0 {
                    if errno == EINTR { continue }
                    throw HelperClientError.connectionFailed(String(cString: strerror(errno)))
                }
                if ready == 0 {
                    throw HelperClientError.timeout
                }
            }

            let count = Darwin.read(fd, &buffer, buffer.count)
            if count < 0 {
                if errno == EINTR { continue }
                if errno == EAGAIN || errno == EWOULDBLOCK {
                    throw HelperClientError.timeout
                }
                throw HelperClientError.connectionFailed(String(cString: strerror(errno)))
            }
            if count == 0 {
                break
            }
            if accumulated.count + count > maxBytes {
                throw HelperClientError.invalidResponse(L10n.t("helper_client.response_too_large"))
            }
            accumulated.append(contentsOf: buffer[0..<count])
            if let newlineIdx = accumulated.firstIndex(of: 0x0A) {
                return accumulated.prefix(upTo: newlineIdx + 1)
            }
        }
        return accumulated
    }
}

/// Zero-dependency POSIX Unix Domain Socket client for SingBoxHelper.
/// Never sends or logs any API secrets or subscription tokens.
public final class HelperSocketClient: HelperManaging, @unchecked Sendable {
    public let socketPath: String
    private let queue: DispatchQueue

    public init(socketPath: String = HelperConstants.defaultSocketPath) {
        self.socketPath = socketPath
        self.queue = DispatchQueue(
            label: "com.harder.sing-box-menubar.helper-socket",
            qos: .userInitiated,
            attributes: .concurrent
        )
    }

    public func isHelperInstalled() -> Bool {
        FileManager.default.fileExists(atPath: socketPath)
    }

    public func send(_ request: HelperRequest, timeout: TimeInterval = 15) async throws -> HelperResponse {
        let path = socketPath
        return try await withCheckedThrowingContinuation { continuation in
            queue.async {
                do {
                    let response = try Self.sendSync(request: request, socketPath: path, timeout: timeout)
                    continuation.resume(returning: response)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private static func sendSync(
        request: HelperRequest,
        socketPath: String,
        timeout: TimeInterval
    ) throws -> HelperResponse {
        guard FileManager.default.fileExists(atPath: socketPath) else {
            throw HelperClientError.helperNotInstalled(socketPath: socketPath)
        }

        let payloadData: Data
        do {
            payloadData = try HelperWireCodec.encodeLine(request)
        } catch {
            throw HelperClientError.invalidResponse(error.localizedDescription)
        }

        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw HelperClientError.connectionFailed(L10n.f("helper_client.socket_create_failed", String(cString: strerror(errno))))
        }
        defer { _ = Darwin.close(fd) }

        UnixSocketAddressHelper.configureTimeouts(fd: fd, seconds: timeout)

        var (addr, addrLen) = try UnixSocketAddressHelper.makeAddress(path: socketPath)
        let connectResult = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.connect(fd, sockPtr, addrLen)
            }
        }

        if connectResult != 0 {
            let err = errno
            if err == ENOENT {
                throw HelperClientError.helperNotInstalled(socketPath: socketPath)
            }
            if err == EACCES || err == EPERM {
                throw HelperClientError.connectionFailed(L10n.t("helper_client.socket_permission_denied"))
            }
            if err == ECONNREFUSED {
                throw HelperClientError.connectionFailed(L10n.t("helper_client.socket_connection_refused"))
            }
            throw HelperClientError.connectionFailed(String(cString: strerror(err)))
        }

        try UnixSocketAddressHelper.writeAll(fd: fd, data: payloadData)
        let responseData = try UnixSocketAddressHelper.readLine(fd: fd, deadlineSeconds: timeout)
        guard !responseData.isEmpty else {
            throw HelperClientError.invalidResponse(L10n.t("helper_client.closed_without_data"))
        }

        do {
            return try HelperWireCodec.decodeLine(HelperResponse.self, from: responseData)
        } catch {
            throw HelperClientError.invalidResponse(error.localizedDescription)
        }
    }
}

import Darwin
import Foundation
import Testing
@testable import SingBoxCore

@Suite("SingBoxGRPCWebClient Session Invalidation & Transport")
struct SingBoxGRPCWebClientTests {
    @Test("Calling invalidate() before unary RPC throws CancellationError without crashing")
    func invalidateBeforeUnaryThrowsCancellation() async throws {
        let client = try SingBoxGRPCWebClient(
            baseURLString: "http://127.0.0.1:20124",
            secretProvider: { "test-secret" }
        )
        client.invalidate()
        // Calling invalidate() multiple times must also be idempotent and safe.
        client.invalidate()

        await #expect(throws: CancellationError.self) {
            _ = try await client.getVersion()
        }
        await #expect(throws: CancellationError.self) {
            _ = try await client.getClashModeStatus()
        }
        await #expect(throws: CancellationError.self) {
            try await client.setClashMode("rule")
        }
        await #expect(throws: CancellationError.self) {
            try await client.selectOutbound(groupTag: "Proxy", outboundTag: "HK-01")
        }
        await #expect(throws: CancellationError.self) {
            try await client.urlTest(outboundTag: "Proxy")
        }
    }

    @Test("Calling invalidate() before server stream RPCs throws CancellationError without crashing")
    func invalidateBeforeStreamThrowsCancellation() async throws {
        let client = try SingBoxGRPCWebClient(
            baseURLString: "http://127.0.0.1:20124",
            secretProvider: { "test-secret" }
        )
        client.invalidate()

        await #expect(throws: CancellationError.self) {
            for try await _ in client.subscribeStatus(interval: .seconds(1)) {}
        }
        await #expect(throws: CancellationError.self) {
            for try await _ in client.subscribeGroups() {}
        }
        await #expect(throws: CancellationError.self) {
            for try await _ in client.subscribeClashMode() {}
        }
    }

    @Test("Concurrent invalidate() racing with unary and streaming calls never crashes with NSGenericException")
    func concurrentInvalidateStressNeverCrashes() async throws {
        // Use a local loopback listener that accepts and holds connections open so tasks
        // race directly between task creation, in-flight I/O, and session invalidation.
        let server = try LocalLoopbackHTTPServer(mode: .holdOpen)
        defer { server.stop() }

        for _ in 0..<25 {
            let client = try SingBoxGRPCWebClient(
                baseURLString: "http://127.0.0.1:\(server.port)",
                secretProvider: { "stress-secret" }
            )

            await withTaskGroup(of: Void.self) { group in
                for _ in 0..<4 {
                    group.addTask {
                        do {
                            _ = try await client.getVersion()
                        } catch is CancellationError {
                            // Expected
                        } catch {
                            // Transport error is also acceptable if connection closed before cancel
                        }
                    }
                    group.addTask {
                        do {
                            for try await _ in client.subscribeStatus(interval: .seconds(1)) {}
                        } catch is CancellationError {
                            // Expected
                        } catch {
                            // Transport error is acceptable if socket closed before cancel
                        }
                    }
                }

                // Trigger invalidate concurrently from another task to hit the exact creation/invalidation race window.
                group.addTask {
                    try? await Task.sleep(for: .milliseconds(2))
                    client.invalidate()
                }
            }

            // Any subsequent call on the invalidated client must throw CancellationError.
            await #expect(throws: CancellationError.self) {
                _ = try await client.getVersion()
            }
            await #expect(throws: CancellationError.self) {
                for try await _ in client.subscribeGroups() {}
            }
        }
    }

    @Test("In-flight unary getVersion() throws CancellationError cleanly when invalidate() is called mid-request")
    func invalidateDuringInFlightUnaryThrowsCancellation() async throws {
        let server = try LocalLoopbackHTTPServer(mode: .holdOpen)
        defer { server.stop() }

        let client = try SingBoxGRPCWebClient(
            baseURLString: "http://127.0.0.1:\(server.port)",
            secretProvider: { "in-flight-secret" }
        )

        let requestTask = Task {
            try await client.getVersion()
        }

        try await Task.sleep(for: .milliseconds(40))
        client.invalidate()

        await #expect(throws: CancellationError.self) {
            _ = try await requestTask.value
        }
    }

    @Test("End-to-end unary getVersion() sends Bearer header and decodes Protobuf response")
    func endToEndUnaryGetVersionAndAuthHeader() async throws {
        var verEnc = ProtobufEncoder()
        verEnc.writeString("1.14.8", fieldNumber: 1)
        verEnc.writeInt32(2, fieldNumber: 2)
        let body = GRPCWebCodec.encodeMessage(verEnc.data)
            + GRPCWebCodec.encodeTrailers(["grpc-status": "0"])

        let server = try LocalLoopbackHTTPServer(mode: .unaryResponse(body: body))
        defer { server.stop() }

        let client = try SingBoxGRPCWebClient(
            baseURLString: "http://127.0.0.1:\(server.port)",
            secretProvider: { "my-keychain-token-xyz" }
        )
        defer { client.invalidate() }

        let version = try await client.getVersion()
        #expect(version == CoreVersion(version: "1.14.8", apiVersion: 2))

        let capturedRequest = server.lastCapturedRequest()
        #expect(capturedRequest.contains("POST /daemon.StartedService/GetVersion"))
        #expect(capturedRequest.lowercased().contains("authorization: bearer my-keychain-token-xyz"))
    }

    @Test("End-to-end server stream delivers framed messages and throws CancellationError on mid-stream invalidate()")
    func endToEndStreamAndMidStreamInvalidate() async throws {
        var status1 = ProtobufEncoder()
        status1.writeUInt64(32 * 1024 * 1024, fieldNumber: 1)
        status1.writeBool(true, fieldNumber: 5)
        status1.writeInt64(1024, fieldNumber: 6)
        status1.writeInt64(4096, fieldNumber: 7)

        var status2 = ProtobufEncoder()
        status2.writeUInt64(40 * 1024 * 1024, fieldNumber: 1)
        status2.writeBool(true, fieldNumber: 5)
        status2.writeInt64(2048, fieldNumber: 6)
        status2.writeInt64(8192, fieldNumber: 7)

        let chunk1 = GRPCWebCodec.encodeMessage(status1.data)
        let chunk2 = GRPCWebCodec.encodeMessage(status2.data)

        let server = try LocalLoopbackHTTPServer(mode: .streamAndHold(chunks: [chunk1, chunk2]))
        defer { server.stop() }

        let client = try SingBoxGRPCWebClient(
            baseURLString: "http://127.0.0.1:\(server.port)",
            secretProvider: { "stream-secret" }
        )

        var received: [CoreStatus] = []
        var threwCancellation = false
        do {
            for try await status in client.subscribeStatus(interval: .seconds(1)) {
                received.append(status)
                if received.count == 2 {
                    client.invalidate()
                }
            }
        } catch is CancellationError {
            threwCancellation = true
        }

        #expect(received.count == 2)
        #expect(received[0].memory == 32 * 1024 * 1024)
        #expect(received[0].downlink == 4096)
        #expect(received[1].memory == 40 * 1024 * 1024)
        #expect(received[1].uplink == 2048)
        #expect(threwCancellation)
    }

    @Test("Session and streaming requests use 24h idle timeout while unary requests keep 10s timeout")
    func streamingVsUnaryTimeoutConfiguration() throws {
        let client = try SingBoxGRPCWebClient(
            baseURLString: "http://127.0.0.1:20124",
            secretProvider: { "timeout-test-secret" }
        )
        defer { client.invalidate() }

        #expect(client.sessionTimeoutIntervalForRequest == SingBoxGRPCWebClient.streamTimeoutInterval)
        #expect(client.sessionTimeoutIntervalForRequest >= 60 * 60 * 24)

        let unaryReq = try client.buildRequest(
            path: "/daemon.StartedService/GetVersion",
            protobufPayload: Data(),
            timeoutInterval: SingBoxGRPCWebClient.unaryTimeoutInterval
        )
        #expect(unaryReq.timeoutInterval == 10)

        let streamReq = try client.buildRequest(
            path: "/daemon.StartedService/SubscribeGroups",
            protobufPayload: Data(),
            timeoutInterval: SingBoxGRPCWebClient.streamTimeoutInterval
        )
        #expect(streamReq.timeoutInterval == 60 * 60 * 24)
    }

    @Test("ProxyGroupOrdering never hides unmatched groups and yields non-zero list height")
    func proxyGroupVisibilityFallbackAndHeight() {
        let groups: [ProxyGroup] = (1...11).map { idx in
            ProxyGroup(
                tag: "节点组-\(idx)",
                type: idx == 1 ? "selector" : "urltest",
                selectable: idx == 1,
                selected: "HK-\(idx)",
                isExpand: false,
                items: [
                    ProxyGroupItem(tag: "HK-\(idx)", type: "vless", urlTestDelay: 42),
                    ProxyGroupItem(tag: "JP-\(idx)", type: "vless", urlTestDelay: 68),
                ]
            )
        }

        // Unmatched default pinned tags must NEVER filter out live groups.
        let unmatchedPinned = ProxyGroupOrdering.ordered(groups, pinnedTags: ["Proxy", "Auto", "Fallback"])
        #expect(unmatchedPinned.count == 11)
        #expect(unmatchedPinned.map(\.tag) == groups.map(\.tag))

        // Matched pinned tags appear first (deduplicated), followed by all remaining groups.
        let mixedPinned = ProxyGroupOrdering.ordered(groups, pinnedTags: ["NonExistent", "节点组-5", "节点组-2", "节点组-5"])
        #expect(mixedPinned.count == 11)
        #expect(mixedPinned[0].tag == "节点组-5")
        #expect(mixedPinned[1].tag == "节点组-2")
        #expect(mixedPinned[2].tag == "节点组-1")

        // Estimated scroll height must be strictly positive when groups exist and clamped to maxHeight.
        let collapsedHeight = ProxyGroupOrdering.estimatedListHeight(groups: groups, expandedTags: [], maxHeight: 240)
        #expect(collapsedHeight == 240)

        let singleCollapsedHeight = ProxyGroupOrdering.estimatedListHeight(
            groups: Array(groups.prefix(1)),
            expandedTags: [],
            maxHeight: 240
        )
        #expect(singleCollapsedHeight >= 38 && singleCollapsedHeight <= 240)

        let singleExpandedHeight = ProxyGroupOrdering.estimatedListHeight(
            groups: Array(groups.prefix(1)),
            expandedTags: ["节点组-1"],
            maxHeight: 240
        )
        #expect(singleExpandedHeight > singleCollapsedHeight)
        #expect(ProxyGroupOrdering.estimatedListHeight(groups: [], expandedTags: [], maxHeight: 240) == 0)
    }
}

// MARK: - Minimal Loopback HTTP Test Server (Zero Dependencies)

private final class LocalLoopbackHTTPServer: @unchecked Sendable {
    enum Mode: Sendable {
        case holdOpen
        case unaryResponse(body: Data)
        case streamAndHold(chunks: [Data])
    }

    let port: UInt16
    private let listenFD: Int32
    private let mode: Mode
    private let lock = NSLock()
    private var stopped = false
    private var clientFDs: Set<Int32> = []
    private var capturedRequest: String = ""

    init(mode: Mode) throws {
        self.mode = mode

        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        var reuse: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0 // OS-assigned ephemeral port
        addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))

        let bindRes = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindRes == 0 else {
            Darwin.close(fd)
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }

        guard Darwin.listen(fd, 64) == 0 else {
            Darwin.close(fd)
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }

        var boundAddr = sockaddr_in()
        var addrLen = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &boundAddr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.getsockname(fd, $0, &addrLen)
            }
        }
        self.port = UInt16(bigEndian: boundAddr.sin_port)
        self.listenFD = fd

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            self?.acceptLoop()
        }
    }

    func lastCapturedRequest() -> String {
        lock.lock()
        defer { lock.unlock() }
        return capturedRequest
    }

    func stop() {
        lock.lock()
        if stopped {
            lock.unlock()
            return
        }
        stopped = true
        let fds = clientFDs
        clientFDs.removeAll()
        lock.unlock()

        Darwin.shutdown(listenFD, SHUT_RDWR)
        Darwin.close(listenFD)
        for cfd in fds {
            Darwin.shutdown(cfd, SHUT_RDWR)
            Darwin.close(cfd)
        }
    }

    private func closeClientFD(_ cfd: Int32) {
        lock.lock()
        let removed = clientFDs.remove(cfd) != nil
        lock.unlock()
        if removed {
            Darwin.shutdown(cfd, SHUT_RDWR)
            Darwin.close(cfd)
        }
    }

    private func isStopped() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return stopped
    }

    private func acceptLoop() {
        while !isStopped() {
            var clientAddr = sockaddr_in()
            var len = socklen_t(MemoryLayout<sockaddr_in>.size)
            let cfd = withUnsafeMutablePointer(to: &clientAddr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.accept(listenFD, $0, &len)
                }
            }
            if cfd < 0 {
                if isStopped() { break }
                continue
            }

            var noSigPipe: Int32 = 1
            setsockopt(cfd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))

            lock.lock()
            if stopped {
                lock.unlock()
                Darwin.close(cfd)
                break
            }
            clientFDs.insert(cfd)
            lock.unlock()

            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                self?.handleClient(cfd)
            }
        }
    }

    private func handleClient(_ cfd: Int32) {
        defer { closeClientFD(cfd) }

        var buffer = [UInt8](repeating: 0, count: 4096)
        let n = Darwin.recv(cfd, &buffer, buffer.count, 0)
        if n > 0 {
            let text = String(decoding: buffer[0..<n], as: UTF8.self)
            lock.lock()
            capturedRequest = text
            lock.unlock()
        }

        switch mode {
        case .holdOpen:
            // Keep socket open until server.stop() or client closes it.
            var drain = [UInt8](repeating: 0, count: 64)
            while !isStopped() {
                let r = Darwin.recv(cfd, &drain, drain.count, 0)
                if r <= 0 { break }
            }

        case .unaryResponse(let body):
            let header = "HTTP/1.1 200 OK\r\nContent-Type: application/grpc-web+proto\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
            writeAll(cfd, Data(header.utf8))
            writeAll(cfd, body)

        case .streamAndHold(let chunks):
            let header = "HTTP/1.1 200 OK\r\nContent-Type: application/grpc-web+proto\r\nTransfer-Encoding: chunked\r\n\r\n"
            writeAll(cfd, Data(header.utf8))
            for chunk in chunks {
                let prefix = String(format: "%X\r\n", chunk.count)
                writeAll(cfd, Data(prefix.utf8))
                writeAll(cfd, chunk)
                writeAll(cfd, Data("\r\n".utf8))
                usleep(15_000)
            }
            // Hold stream open until client invalidates/disconnects.
            var drain = [UInt8](repeating: 0, count: 64)
            while !isStopped() {
                let r = Darwin.recv(cfd, &drain, drain.count, 0)
                if r <= 0 { break }
            }
        }
    }

    private func writeAll(_ fd: Int32, _ data: Data) {
        data.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress else { return }
            var sent = 0
            while sent < data.count {
                let n = Darwin.send(fd, base.advanced(by: sent), data.count - sent, 0)
                if n <= 0 { break }
                sent += n
            }
        }
    }
}

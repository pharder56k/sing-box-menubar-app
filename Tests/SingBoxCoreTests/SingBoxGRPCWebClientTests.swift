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

    @Test("ProxyGroup semantic properties, 4-tier smart ordering, custom order, hiding, and auto-expand")
    func proxyGroupOrderingSemanticsAndVisibility() {
        let gAutoUS = ProxyGroup(
            tag: "US-West-Auto",
            type: "urltest",
            selectable: false,
            selected: "US-1",
            items: [ProxyGroupItem(tag: "US-1", type: "vless", urlTestDelay: 185)]
        )
        let gBlock = ProxyGroup(
            tag: "🛑 全球拦截",
            type: "selector",
            selectable: true,
            selected: "REJECT",
            items: [
                ProxyGroupItem(tag: "REJECT", type: "block", urlTestDelay: 99),
                ProxyGroupItem(tag: "DIRECT", type: "direct", urlTestDelay: 12),
            ]
        )
        let gDirect = ProxyGroup(
            tag: "🎯 全球直连",
            type: "selector",
            selectable: true,
            selected: "DIRECT",
            items: [ProxyGroupItem(tag: "DIRECT", type: "direct", urlTestDelay: 18)]
        )
        let gGlobal = ProxyGroup(
            tag: "GLOBAL",
            type: "selector",
            selectable: true,
            selected: "🚀 节点选择",
            items: [
                ProxyGroupItem(tag: "🚀 节点选择", type: "selector", urlTestDelay: 385),
                ProxyGroupItem(tag: "DIRECT", type: "direct", urlTestDelay: 12),
            ]
        )
        let gTaiwan = ProxyGroup(
            tag: "🇹🇼 Taiwan",
            type: "selector",
            selectable: true,
            selected: "TW-1",
            items: [ProxyGroupItem(tag: "TW-1", type: "vless", urlTestDelay: 55)]
        )
        let gAI = ProxyGroup(
            tag: "🤖 AI 服务",
            type: "selector",
            selectable: true,
            selected: "US-1",
            items: [ProxyGroupItem(tag: "US-1", type: "vless", urlTestDelay: 185)]
        )
        let gMain = ProxyGroup(
            tag: "🚀 节点选择",
            type: "selector",
            selectable: true,
            selected: "US-West-Auto",
            items: [
                ProxyGroupItem(tag: "US-West-Auto", type: "urltest", urlTestDelay: 385),
                ProxyGroupItem(tag: "HK-1", type: "vless", urlTestDelay: 42),
            ]
        )

        // Semantic checks: direct/block outbounds NEVER report misleading latency or allow PING.
        #expect(gBlock.isPureBuiltinGroup == true)
        #expect(gBlock.canURLTest == false)
        #expect(gBlock.selectedDelay == nil)

        #expect(gDirect.isPureBuiltinGroup == true)
        #expect(gDirect.canURLTest == false)
        #expect(gDirect.selectedDelay == nil)

        #expect(gMain.canURLTest == true)
        #expect(gMain.isSelectedNestedGroup == true)
        #expect(gMain.selectedDelay == 385)

        #expect(gAutoUS.canURLTest == true)
        #expect(gAutoUS.isSelectedNestedGroup == false)

        L10n.withLanguage(.zhHans) {
            #expect(gBlock.categoryBadgeTitle == "工具")
            #expect(gMain.categoryBadgeTitle == "手选")
            #expect(gAutoUS.categoryBadgeTitle == "自动")
            #expect(gGlobal.categoryBadgeTitle == "工具")
        }
        L10n.withLanguage(.en) {
            #expect(gBlock.categoryBadgeTitle == "Util")
            #expect(gMain.categoryBadgeTitle == "Manual")
            #expect(gAutoUS.categoryBadgeTitle == "Auto")
            #expect(gGlobal.categoryBadgeTitle == "Util")
        }

        // 4-tier smart default order:
        // Tier 0: primary selectors (🤖 AI 服务, 🚀 节点选择 — preserving relative order)
        // Tier 1: other selectors (🇹🇼 Taiwan — must NOT false-match "ai")
        // Tier 2: auto urltest (US-West-Auto)
        // Tier 3: GLOBAL & pure builtin utility groups (🛑 全球拦截, 🎯 全球直连, GLOBAL)
        let raw = [gAutoUS, gBlock, gDirect, gGlobal, gTaiwan, gAI, gMain]
        let smart = ProxyGroupOrdering.smartDefaultOrder(raw)
        #expect(smart.map(\.tag) == [
            "🤖 AI 服务",
            "🚀 节点选择",
            "🇹🇼 Taiwan",
            "US-West-Auto",
            "🛑 全球拦截",
            "🎯 全球直连",
            "GLOBAL",
        ])

        // Auto-expand picks the first selectable non-utility group, never a read-only urltest group.
        #expect(ProxyGroupOrdering.defaultAutoExpandTag(in: [gAutoUS, gBlock, gMain]) == "🚀 节点选择")
        #expect(ProxyGroupOrdering.defaultAutoExpandTag(in: [gAutoUS, gBlock]) == nil)

        // Custom order + hidden groups + newly discovered group auto-appended as visible.
        let customOrder = ["🇹🇼 Taiwan", "🚀 节点选择", "NonExistent", "🇹🇼 Taiwan"]
        let hidden: Set<String> = ["🛑 全球拦截", "GLOBAL"]
        let visible = ProxyGroupOrdering.ordered(raw, customOrder: customOrder, hiddenTags: hidden)
        #expect(visible.map(\.tag) == [
            "🇹🇼 Taiwan",
            "🚀 节点选择",
            "🤖 AI 服务",
            "US-West-Auto",
            "🎯 全球直连",
        ])

        // `allOrdered` preserves hidden groups for Settings management.
        let allInSettings = ProxyGroupOrdering.allOrdered(raw, customOrder: customOrder)
        #expect(allInSettings.count == raw.count)
        #expect(allInSettings.prefix(2).map(\.tag) == ["🇹🇼 Taiwan", "🚀 节点选择"])

        // Estimated scroll height must be strictly positive when groups exist and clamped to maxHeight.
        let collapsedHeight = ProxyGroupOrdering.estimatedListHeight(groups: raw, expandedTags: [], maxHeight: 240)
        #expect(collapsedHeight == 240)

        let singleCollapsedHeight = ProxyGroupOrdering.estimatedListHeight(
            groups: [gMain],
            expandedTags: [],
            maxHeight: 240
        )
        #expect(singleCollapsedHeight >= 38 && singleCollapsedHeight <= 240)

        let singleExpandedHeight = ProxyGroupOrdering.estimatedListHeight(
            groups: [gMain],
            expandedTags: ["🚀 节点选择"],
            maxHeight: 240
        )
        #expect(singleExpandedHeight > singleCollapsedHeight)
        #expect(ProxyGroupOrdering.estimatedListHeight(groups: [], expandedTags: [], maxHeight: 240) == 0)
    }

    @Test("AppSettings migrates legacy pinnedGroupTags to groupOrder and persists hiddenGroupTags")
    func appSettingsGroupOrderMigration() {
        let suiteName = "com.harder.sing-box-menubar.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        defaults.set(["🚀 节点选择", "🤖 AI 服务"], forKey: "pinnedGroupTags")
        let settings = AppSettings(defaults: defaults)
        #expect(settings.groupOrder == ["🚀 节点选择", "🤖 AI 服务"])
        #expect(settings.hiddenGroupTags.isEmpty)

        // Explicitly resetting to smart default (`[]`) must not fall back to legacy pinnedGroupTags.
        settings.groupOrder = []
        #expect(settings.groupOrder.isEmpty)

        settings.hiddenGroupTags = ["🛑 全球拦截", "GLOBAL"]
        #expect(settings.hiddenGroupTags == ["🛑 全球拦截", "GLOBAL"])
    }

    @Test("AppSettings persists expandedGroupTags and defaults to empty (all collapsed)")
    func appSettingsExpandedGroupTagsPersistence() {
        let suiteName = "com.harder.sing-box-menubar.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = AppSettings(defaults: defaults)
        #expect(settings.expandedGroupTags.isEmpty)

        settings.expandedGroupTags = ["🚀 节点选择", "🤖 AI 服务"]
        #expect(AppSettings(defaults: defaults).expandedGroupTags == ["🚀 节点选择", "🤖 AI 服务"])

        settings.expandedGroupTags = []
        #expect(AppSettings(defaults: defaults).expandedGroupTags.isEmpty)
    }

    @Test("AppSettings persists AppearanceMode and defaults cleanly to .system")
    func appSettingsAppearanceModePersistence() {
        let suiteName = "com.harder.sing-box-menubar.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = AppSettings(defaults: defaults)
        #expect(settings.appearanceMode == .system)

        settings.appearanceMode = .dark
        #expect(AppSettings(defaults: defaults).appearanceMode == .dark)

        settings.appearanceMode = .light
        #expect(AppSettings(defaults: defaults).appearanceMode == .light)

        settings.appearanceMode = .system
        #expect(AppSettings(defaults: defaults).appearanceMode == .system)

        // Corrupt/unknown raw value must fall back safely to .system.
        defaults.set("invalid-mode", forKey: "appearanceMode")
        #expect(AppSettings(defaults: defaults).appearanceMode == .system)
    }

    @Test("FloatingPanelGeometry preserves anchorTopY on expand/collapse and never clips chrome + visible list")
    func floatingPanelGeometryResizeAndLayoutMath() {
        // 1. Anchor top Y always maintains crisp 6pt gap below true menu bar edge
        let topY = FloatingPanelGeometry.anchorTopY(buttonMinY: 1054, visibleFrameMaxY: 1048, menuBarGap: 6)
        #expect(topY == 1042)

        // 2. Screen-aware max height caps at 760 on large displays and visibleHeight - 80 on 13-inch Air
        #expect(FloatingPanelGeometry.maxPanelHeight(visibleScreenHeight: 1400) == 760)
        #expect(FloatingPanelGeometry.maxPanelHeight(visibleScreenHeight: 740) == 660)

        // 3. Expanding then collapsing keeps maxY strictly pinned to anchorTopY (zero downward drift)
        let expanded = FloatingPanelGeometry.resizedFrame(
            originX: 900,
            anchorTopY: topY,
            width: 348,
            preferredHeight: 742.4,
            minHeight: 280,
            maxHeight: 760
        )
        #expect(expanded.height == 743)
        #expect(expanded.maxY == topY)
        #expect(expanded.y == topY - 743)

        let collapsed = FloatingPanelGeometry.resizedFrame(
            originX: 900,
            anchorTopY: topY,
            width: 348,
            preferredHeight: 612.2,
            minHeight: 280,
            maxHeight: 760
        )
        #expect(collapsed.height == 613)
        #expect(collapsed.maxY == topY)
        #expect(collapsed.y == topY - 613)

        // 4. Layout allocation never undercuts chrome + visible list height and caps cleanly when overflowing
        let fitting = FloatingPanelGeometry.layoutHeights(
            chromeHeight: 344.5,
            groupsContentHeight: 368.0,
            maxPanelHeight: 760.0
        )
        #expect(fitting.isScrollable == false)
        #expect(fitting.groupsScrollHeight == 368.0)
        #expect(fitting.panelHeight >= 344.5 + 368.0)
        #expect(fitting.panelHeight <= 760.0)

        let overflowing = FloatingPanelGeometry.layoutHeights(
            chromeHeight: 344.5,
            groupsContentHeight: 680.0,
            maxPanelHeight: 760.0
        )
        #expect(overflowing.isScrollable == true)
        #expect(overflowing.groupsScrollHeight == 760.0 - 344.5)
        #expect(overflowing.panelHeight == 760.0)
        #expect(overflowing.groupsScrollHeight + 344.5 <= overflowing.panelHeight)
    }

    @Test("LatencyRating calibrates HTTP/TLS URLTest tiers (<250 good, 250..500 normal, >500 slow) and bar fraction")
    func latencyRatingThresholdsAndBarFraction() {
        #expect(LatencyRating.tier(for: 45) == .good)
        #expect(LatencyRating.tier(for: 249) == .good)
        #expect(LatencyRating.tier(for: 250) == .normal)
        #expect(LatencyRating.tier(for: 393) == .normal)
        #expect(LatencyRating.tier(for: 500) == .normal)
        #expect(LatencyRating.tier(for: 501) == .slow)
        #expect(LatencyRating.tier(for: 0) == .slow)

        let fastBar = LatencyRating.barFraction(for: 70)
        let midBar = LatencyRating.barFraction(for: 393)
        let slowBar = LatencyRating.barFraction(for: 650)
        #expect(fastBar > midBar)
        #expect(midBar > slowBar)
        #expect(midBar > 0.35 && midBar < 0.55)
        #expect(slowBar == 0.15)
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

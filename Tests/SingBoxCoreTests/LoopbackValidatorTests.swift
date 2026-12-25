import Foundation
import Testing
@testable import SingBoxCore

@Suite("Loopback URL Security Validation")
struct LoopbackValidatorTests {
    @Test("Accepts loopback hosts only")
    func acceptsLoopback() throws {
        let validInputs = [
            "http://127.0.0.1:20124",
            "http://localhost:20124",
            "http://[::1]:20124",
            "https://127.0.0.1:20124",
            "  http://LOCALHOST:20124/  "
        ]
        for input in validInputs {
            let url = try LoopbackURLValidator.validate(input)
            #expect(url.host != nil)
            #expect(LoopbackURLValidator.isLoopback(input))
        }
    }

    @Test("Rejects 0.0.0.0, LAN IPs, external domains, and non-HTTP schemes")
    func rejectsNonLoopback() {
        let rejectedHosts = [
            "http://0.0.0.0:20124",
            "http://192.168.1.50:20124",
            "http://10.0.0.1:20124",
            "https://api.example.com:20124",
            "http://127.0.0.2:20124"
        ]
        for input in rejectedHosts {
            #expect(!LoopbackURLValidator.isLoopback(input))
            #expect(throws: ProxyBackendError.self) {
                _ = try LoopbackURLValidator.validate(input)
            }
        }

        let invalidURLs = [
            "",
            "ftp://127.0.0.1:20124",
            "127.0.0.1:20124",
            "ws://127.0.0.1:20124"
        ]
        for input in invalidURLs {
            #expect(!LoopbackURLValidator.isLoopback(input))
        }
    }

    @Test("Derives official dashboard URL from loopback API base")
    func derivesDashboardURL() {
        let url1 = LoopbackURLValidator.dashboardURL(from: "http://127.0.0.1:20124")
        #expect(url1?.absoluteString == "http://127.0.0.1:20124/dashboard/")

        let url2 = LoopbackURLValidator.dashboardURL(from: "http://127.0.0.1:20124/")
        #expect(url2?.absoluteString == "http://127.0.0.1:20124/dashboard/")

        let blocked = LoopbackURLValidator.dashboardURL(from: "http://0.0.0.0:20124")
        #expect(blocked == nil)
    }
}

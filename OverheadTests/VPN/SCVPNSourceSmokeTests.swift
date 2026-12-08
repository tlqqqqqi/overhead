import Foundation
import Testing
@testable import Overhead

/// A read-only check of the live source on a real Mac: it lists the services and reads each
/// one's status and traffic. Runs only with `TEST_RUNNER_OVERHEAD_VPN_SMOKE=1`; it never calls
/// start or stop, and prints no service names.
struct SCVPNSourceSmokeTests {
    static let enabled = ProcessInfo.processInfo.environment["OVERHEAD_VPN_SMOKE"] == "1"

    @Test(.enabled(if: enabled)) func listsServicesAndReadsTheirStatusWithoutTouchingThem() async throws {
        let source = SCVPNSource()
        guard case .services(let services) = await source.services() else {
            Issue.record("listing failed")
            return
        }
        print("VPN smoke: \(services.count) services, \(services.filter { $0.provider != nil }.count) with a provider")
        for (index, service) in services.enumerated() {
            let result = await source.reading(service.id, statistics: true)
            let reading = try #require(result.reading)
            print("VPN smoke: #\(index) \(reading.status) since=\(reading.since != nil) bytes=\(reading.bytesIn != nil) iface=\(reading.interface != nil)")
        }
        #expect(await source.reading("no-such-service", statistics: false) == .notFound)
    }
}

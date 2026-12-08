import Foundation
import Testing
@testable import Overhead

/// Synthetic SystemConfiguration dictionaries, shaped like the probe's;
/// addresses are from the private and documentation ranges only.
enum VPNDictionaryFixture {
    static let since = Date(timeIntervalSince1970: 1_796_000_000)

    static func connected(status: Any = 2) -> [String: Any] {
        [
            "Status": status,
            "NEStatus": 3,
            "SessionState": "connected",
            "LastStatusChangeTime": since,
            "IPv4": [
                "InterfaceName": "utun4",
                "Addresses": ["10.0.0.2"],
                "ServerAddress": "192.0.2.10",
                "Router": "10.0.0.1",
            ] as [String: Any],
            "DNSServers": ["10.0.0.1"],
            "VPN": ["ConnectTime": 4321] as [String: Any],
        ]
    }

    static var disconnected: [String: Any] { [
        "Status": 0,
        "NEStatus": 1,
        "SessionState": "disconnected",
        "VPN": ["LastCause": 0] as [String: Any],
    ] }

    static func statistics(bytesIn: Any = UInt64(1_200_000_000), bytesOut: Any = 376_000_000) -> [String: Any] {
        ["VPN": ["BytesIn": bytesIn, "BytesOut": bytesOut, "PacketsIn": 10, "PacketsOut": 8] as [String: Any]]
    }
}

struct VPNReadingTests {
    @Test func aConnectedServiceGivesStatusSinceTrafficAndInterface() {
        let reading = VPNReading(extended: VPNDictionaryFixture.connected(), statistics: VPNDictionaryFixture.statistics())
        #expect(reading.status == .connected)
        #expect(reading.since == VPNDictionaryFixture.since)
        #expect(reading.bytesIn == 1_200_000_000)
        #expect(reading.bytesOut == 376_000_000)
        #expect(reading.interface == "utun4")
    }

    @Test(arguments: [(-1, VPNStatus.invalid), (0, .disconnected), (1, .connecting), (2, .connected), (3, .disconnecting)])
    func everySystemStatusMapsToItsCase(raw: Int, status: VPNStatus) {
        #expect(VPNStatus(raw: Int32(raw)) == status)
        #expect(VPNReading(extended: ["Status": raw], statistics: nil).status == status)
    }

    @Test func anUnknownStatusNumberIsInvalid() {
        #expect(VPNStatus(raw: 42) == .invalid)
    }

    @Test func aDisconnectedServiceHasNoSinceTrafficOrInterface() {
        let reading = VPNReading(extended: VPNDictionaryFixture.disconnected, statistics: nil)
        #expect(reading.status == .disconnected)
        #expect(reading.since == nil)
        #expect(reading.bytesIn == nil && reading.bytesOut == nil)
        #expect(reading.interface == nil)
    }

    @Test func missingDictionariesGiveAnInvalidReadingWithNothingElse() {
        let reading = VPNReading(extended: nil, statistics: nil)
        #expect(reading == VPNReading(status: .invalid))
    }

    @Test func oddlyTypedKeysAreIgnoredNotCrashed() {
        var extended = VPNDictionaryFixture.connected(status: "connected")
        extended["LastStatusChangeTime"] = "yesterday"
        extended["IPv4"] = ["InterfaceName": 7] as [String: Any]
        let reading = VPNReading(extended: extended,
                                 statistics: VPNDictionaryFixture.statistics(bytesIn: "lots", bytesOut: -5))
        #expect(reading.status == .invalid)
        #expect(reading.since == nil)
        #expect(reading.interface == nil)
        #expect(reading.bytesIn == nil)
        #expect(reading.bytesOut == nil)

        let wrongShapes = VPNReading(extended: ["IPv4": "utun4", "Status": 2.0],
                                     statistics: ["VPN": [1, 2]])
        #expect(wrongShapes.status == .connected)
        #expect(wrongShapes.interface == nil)
        #expect(wrongShapes.bytesIn == nil)
    }

    @Test func countersAboveIntMaxStayExact() {
        let huge = UInt64(Int64.max) + 10
        let reading = VPNReading(extended: VPNDictionaryFixture.connected(),
                                 statistics: VPNDictionaryFixture.statistics(bytesIn: NSNumber(value: huge)))
        #expect(reading.bytesIn == huge)
    }

    @Test func readResultsKeepReadingNotFoundAndFailedApart() {
        let good = VPNReadResult.reading(VPNReading(status: .connected))
        #expect(good.reading?.status == .connected)
        #expect(VPNReadResult.notFound.reading == nil)
        #expect(VPNReadResult.failed.reading == nil)
        #expect(VPNReadResult.notFound != .failed)
    }

    @Test func theIncyProviderIsKnown() {
        let service = VPNService(id: "S1", name: "incy", provider: VPNService.incyProvider, enabled: true)
        #expect(service.provider == "llc.itdev.incy")
    }
}

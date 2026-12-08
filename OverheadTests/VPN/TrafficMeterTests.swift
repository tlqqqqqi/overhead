import Foundation
import Testing
@testable import Overhead

/// The Overall speed chart records the Mac's whole traffic all the time from interface
/// counters, VPN on or off; the tunnel's share rides on top while the VPN is up.
struct TrafficMeterTests {
    private func counters(en0: (UInt64, UInt64), en1: (UInt64, UInt64) = (0, 0), utun4: (UInt64, UInt64)? = nil,
                          others: [InterfaceCounters] = []) -> [InterfaceCounters] {
        var list = [InterfaceCounters(name: "en0", bytesIn: en0.0, bytesOut: en0.1),
                    InterfaceCounters(name: "en1", bytesIn: en1.0, bytesOut: en1.1)]
        if let utun4 { list.append(InterfaceCounters(name: "utun4", bytesIn: utun4.0, bytesOut: utun4.1)) }
        return list + others
    }

    @Test func theTotalIsThePhysicalInterfacesOnly() {
        // The tunnel's bytes also cross en0 (encrypted): counting utun, bridges or AirDrop's
        // awdl would count them twice or count what never left the Mac.
        let reading = TrafficReading(counters(en0: (1_000, 100), en1: (50, 5), utun4: (900, 90), others: [
            InterfaceCounters(name: "awdl0", bytesIn: 7, bytesOut: 7),
            InterfaceCounters(name: "bridge0", bytesIn: 7, bytesOut: 7),
            InterfaceCounters(name: "llw0", bytesIn: 7, bytesOut: 7),
        ]), tunnel: "utun4")
        #expect(reading.totalIn == 1_050)
        #expect(reading.totalOut == 105)
        #expect(reading.tunnelIn == 900)
        #expect(reading.tunnelOut == 90)
    }

    @Test func noTunnelNamedOrFoundMeansNoShare() {
        #expect(TrafficReading(counters(en0: (1, 1), utun4: (5, 5)), tunnel: nil).tunnelIn == nil)
        #expect(TrafficReading(counters(en0: (1, 1)), tunnel: "utun4").tunnelIn == nil)
    }

    @Test func ratesComeFromTwoReadings() throws {
        var meter = TrafficMeter()
        #expect(meter.sample(TrafficReading(counters(en0: (1_000, 100), utun4: (500, 50)), tunnel: "utun4"), at: 10) == nil)
        let ratesSample = meter.sample(TrafficReading(counters(en0: (3_000, 300), utun4: (1_500, 150)), tunnel: "utun4"), at: 12)
        let rates = try #require(ratesSample)
        #expect(rates.total == VPNSpeed(down: 1_000, up: 100))
        #expect(rates.tunnel == VPNSpeed(down: 500, up: 50))
    }

    @Test func aTunnelThatChangesOrStartsHasNoShareUntilItsSecondReading() throws {
        var meter = TrafficMeter()
        _ = meter.sample(TrafficReading(counters(en0: (0, 0)), tunnel: nil), at: 0)
        let firstSample = meter.sample(TrafficReading(counters(en0: (100, 10), utun4: (50, 5)), tunnel: "utun4"), at: 1)
        let first = try #require(firstSample)
        #expect(first.tunnel == nil)
        let secondSample = meter.sample(TrafficReading(counters(en0: (200, 20), utun4: (90, 9)), tunnel: "utun4"), at: 2)
        let second = try #require(secondSample)
        #expect(second.tunnel == VPNSpeed(down: 40, up: 4))
    }

    @Test func aLongPauseOrACounterResetIsANewBaseline() {
        var meter = TrafficMeter()
        _ = meter.sample(TrafficReading(counters(en0: (1_000, 100)), tunnel: nil), at: 0)
        // Asleep for a minute: no average over the whole gap.
        #expect(meter.sample(TrafficReading(counters(en0: (9_000, 900)), tunnel: nil), at: 60) == nil)
        // A counter that went back (an interface reset) reads as no rate.
        #expect(meter.sample(TrafficReading(counters(en0: (10, 10)), tunnel: nil), at: 61) == nil)
    }

    @Test func theHistoryKeepsTheTunnelShareBesideTheTotal() {
        var history = VPNSpeedHistory()
        history.record(total: VPNSpeed(down: 1_000, up: 100), tunnel: VPNSpeed(down: 600, up: 60), at: 5)
        history.record(total: VPNSpeed(down: 2_000, up: 200), tunnel: nil, at: 6)
        #expect(history.samples == [
            VPNSpeedHistory.Sample(time: 5, down: 1_000, up: 100, tunnelDown: 600, tunnelUp: 60),
            VPNSpeedHistory.Sample(time: 6, down: 2_000, up: 200),
        ])
        #expect(history.hasTunnel)
    }
}

@MainActor
struct TrafficRecordingModuleTests {
    @Test func theChartFillsWhileHiddenWithTheVPNOff() async {
        let rig = VPNModuleRig()
        for step in 0..<4 {
            rig.traffic.set(en0: (UInt64(step) * 2_000, UInt64(step) * 200))
            await rig.sampleTraffic()
        }
        #expect(rig.module.history.samples.count == 3)
        #expect(rig.module.history.samples.last == VPNSpeedHistory.Sample(time: 104, down: 2_000, up: 200))
        let card = VPNGraphCard.Model(rig.module)
        #expect(card.download == "2.0 KB/s")
        #expect(card.status == "VPN off")
    }

    @Test func notInUseRecordsNothing() async {
        let rig = VPNModuleRig()
        rig.module.usageChanged(false)
        for step in 0..<3 {
            rig.traffic.set(en0: (UInt64(step) * 2_000, UInt64(step) * 200))
            await rig.sampleTraffic()
        }
        #expect(rig.module.history.samples.isEmpty)
    }
}

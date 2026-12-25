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

    /// macOS hands apps these counters modulo 4 GB: the second that crosses it still counts.
    @Test func aCounterThatWrapsAtFourGigabytesKeepsItsSecond() throws {
        let edge = UInt64(1) << 32
        var meter = TrafficMeter()
        _ = meter.sample(TrafficReading(counters(en0: (edge - 1_024, 5_120), utun4: (100, edge - 1_024)), tunnel: "utun4"), at: 0)
        let sample = meter.sample(TrafficReading(counters(en0: (2_048, 6_144), utun4: (100, 1_024)), tunnel: "utun4"), at: 1)
        let rates = try #require(sample)
        #expect(rates.total == VPNSpeed(down: 3_072, up: 1_024))
        #expect(rates.tunnel == VPNSpeed(down: 0, up: 2_048))
    }

    /// A step back that no network card could have moved is a reset, not a wrap.
    @Test func anAdapterThatStartsOverIsNotAWrap() {
        var meter = TrafficMeter()
        _ = meter.sample(TrafficReading(counters(en0: (2_500_000_000, 0)), tunnel: nil), at: 0)
        #expect(meter.sample(TrafficReading(counters(en0: (0, 0)), tunnel: nil), at: 1) == nil)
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

/// Sent and Received: the Mac's exact traffic since the VPN last turned on or off or changed its
/// tunnel.
@MainActor
struct TrafficTotalsTests {
    private static let netstat = """
        Name       Mtu   Network       Address            Ipkts Ierrs     Ibytes    Opkts Oerrs     Obytes  Coll
        lo0        16384 <Link#1>                        661017     0 6220234617   661017     0 6220234617     0
        lo0        16384 127           127.0.0.1         661017     - 6220234617   661017     - 6220234617     -
        en5*       1500  <Link#8>    16:00:00:00:00:01     1200     0    3000000      900     0    2000000     0
        en0        1500  <Link#14>   16:00:00:00:00:02   734522     0 9687762535   410399     0 5239097806     0
        en0        1500  10.0.0/24     10.0.0.2          734522     - 9687762535   410399     - 5239097806     -
        utun9      1500  <Link#28>                       649258     0  632696519   410176     0  211094929     0
        """

    @Test func eachInterfaceIsReadOnceWithOrWithoutAHardwareAddress() {
        #expect(ExactCounters.parse(Self.netstat) == [
            InterfaceCounters(name: "lo0", bytesIn: 6_220_234_617, bytesOut: 6_220_234_617),
            InterfaceCounters(name: "en5", bytesIn: 3_000_000, bytesOut: 2_000_000),
            InterfaceCounters(name: "en0", bytesIn: 9_687_762_535, bytesOut: 5_239_097_806),
            InterfaceCounters(name: "utun9", bytesIn: 632_696_519, bytesOut: 211_094_929),
        ])
        #expect(ExactCounters.parse("netstat: sysctl: failed").isEmpty)
    }

    /// The real tool still prints what the parser reads, and agrees with the masked table.
    @Test func thisMacsNetstatMatchesTheMaskedCounters() throws {
        let masked = try LiveNetworkReader.counters()
        let exact = try #require(ExactCounters.read())
        for counters in masked where TrafficReading.isPhysical(counters.name) {
            let same = try #require(exact.first { $0.name == counters.name })
            #expect(((same.bytesIn & 0xFFFF_FFFF) &- counters.bytesIn) & 0xFFFF_FFFF < 1 << 28, "\(counters.name)")
        }
    }

    private static let gigabyte: UInt64 = 1_000_000_000

    private func rig(defaults: UserDefaults? = nil, bootSession: String = "boot-1") -> VPNModuleRig {
        let rig = VPNModuleRig(defaults: defaults, bootSession: bootSession)
        rig.module.visibilityChanged(.full)
        return rig
    }

    private func turn(_ rig: VPNModuleRig, _ result: VPNReadResult) async {
        await rig.source.update { $0.statuses[VPNFixture.incy.id] = result }
        await rig.poll()
    }

    private func received(_ rig: VPNModuleRig) -> UInt64? { rig.module.trafficTotals?.received }

    @Test func theTotalsCountPastFourGigabytes() async {
        let rig = rig()
        rig.traffic.set(en0: (Self.gigabyte, 0))
        await rig.poll()
        rig.traffic.set(en0: (10 * Self.gigabyte, 6 * Self.gigabyte))
        await rig.sampleTraffic()
        #expect(received(rig) == 9 * Self.gigabyte)
        #expect(rig.module.trafficTotals?.sent == 6 * Self.gigabyte)
        // A failed read keeps the last exact figures.
        rig.traffic.setExact(nil)
        await rig.sampleTraffic()
        #expect(received(rig) == 9 * Self.gigabyte)
    }

    @Test func theyStartOverWhenTheVPNTurnsOnAndOff() async {
        let rig = rig()
        await rig.poll()
        rig.traffic.set(en0: (500, 50))
        await rig.poll()
        #expect(received(rig) == 500)
        await turn(rig, VPNFixture.connected(since: 2_000))
        #expect(received(rig) == 0)
        rig.traffic.set(en0: (1_700, 90))
        await rig.poll()
        #expect(received(rig) == 1_200)
        // Turning off is no change until it is off.
        await turn(rig, VPNFixture.status(.disconnecting))
        #expect(received(rig) == 1_200)
        await turn(rig, VPNFixture.off)
        #expect(received(rig) == 0)
    }

    /// A reconnect between two polls, or another tunnel of the same client.
    @Test func theyStartOverWhenTheTunnelChanges() async {
        let rig = rig()
        await turn(rig, VPNFixture.connected(since: 2_000))
        rig.traffic.set(en0: (500, 50))
        await rig.poll()
        #expect(received(rig) == 500)
        await turn(rig, VPNFixture.connected(since: 2_100))
        #expect(received(rig) == 0)
        rig.traffic.set(en0: (800, 50))
        await rig.poll()
        #expect(received(rig) == 300)
        await turn(rig, .reading(VPNReading(status: .connected, since: Date(timeIntervalSince1970: 2_100), interface: "utun7")))
        #expect(received(rig) == 0)
    }

    @Test func aReadThatFailsOrLacksTheInterfaceChangesNothing() async {
        let rig = rig()
        await turn(rig, VPNFixture.connected(since: 2_000))
        rig.traffic.set(en0: (500, 50))
        await turn(rig, .failed)
        await turn(rig, .reading(VPNReading(status: .connected, since: Date(timeIntervalSince1970: 2_000))))
        #expect(received(rig) == 500)
    }

    /// Overhead starts while the VPN is on: the tunnel's own bytes stand for what came before.
    @Test func aTunnelOlderThanOverheadKeepsItsTraffic() async {
        let rig = rig()
        rig.traffic.set(en0: (90_000, 9_000), utun4: (7_000, 700))
        await turn(rig, VPNFixture.connected(since: 2_000))
        #expect(received(rig) == 7_000)
        rig.traffic.set(en0: (90_500, 9_050), utun4: (7_400, 740))
        await rig.poll()
        #expect(received(rig) == 7_500)
        #expect(rig.module.trafficTotals?.sent == 750)
    }

    @Test func aRelaunchGoesOnCountingButARestartOfTheMacDoesNot() async {
        let first = rig()
        first.traffic.set(en0: (1_000, 100))
        await first.poll()
        first.module.stop()

        let relaunched = rig(defaults: first.defaults)
        relaunched.traffic.set(en0: (5_000, 500))
        await relaunched.poll()
        #expect(received(relaunched) == 4_000)

        let rebooted = rig(defaults: first.defaults, bootSession: "boot-2")
        rebooted.traffic.set(en0: (6_000, 600))
        await rebooted.poll()
        #expect(received(rebooted) == 0)
    }

    /// A read begun before the tunnel changed and finished after it: older than the new start,
    /// it must not look like a counter that began again.
    @Test func aLateReadDoesNotCountEverythingSinceStartup() async {
        let rig = rig()
        rig.traffic.set(en0: (1_000_000, 0))
        await rig.poll()
        let gate = rig.traffic.holdNextExactRead()
        let late = Task { await rig.sampleTraffic() }
        while !rig.traffic.isHolding { await Task.yield() }
        rig.traffic.set(en0: (1_000_500, 0))
        await rig.source.update { $0.statuses[VPNFixture.incy.id] = VPNFixture.connected(since: 2_000) }
        await rig.module.poll()
        gate.signal()
        await late.value
        #expect(received(rig) == 0)
    }

    /// What an unplugged adapter moved is saved too, not only where the count began.
    @Test func aRelaunchKeepsAnUnpluggedAdaptersTraffic() async {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("speed-\(UUID().uuidString)/speed.json")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let first = VPNModuleRig(speedStore: SpeedHistoryStore(url: url))
        first.module.visibilityChanged(.full)
        await first.module.restoreSpeedHistory()
        await first.poll()
        first.traffic.setExact([InterfaceCounters(name: "en7", bytesIn: 900, bytesOut: 0)])
        await first.sampleTraffic()
        first.traffic.setExact([])
        await first.module.persistSpeedHistory()
        first.module.stop()
        let relaunched = rig(defaults: first.defaults)
        await relaunched.poll()
        #expect(received(relaunched) == 900)
    }

    @Test func anAdapterPluggedOutAndInKeepsWhatItMoved() async {
        let rig = rig()
        await rig.poll()
        func adapter(_ bytes: UInt64) -> InterfaceCounters { InterfaceCounters(name: "en7", bytesIn: bytes, bytesOut: 0) }
        for counters in [[adapter(900)], [], [adapter(40)]] {
            rig.traffic.setExact(counters)
            await rig.sampleTraffic()
        }
        #expect(received(rig) == 940)
    }

    /// A process runs for a hidden tab only at the moment the tunnel changes.
    @Test func aHiddenTabReadsOnlyWhenTheTunnelChanges() async {
        let rig = VPNModuleRig()
        for _ in 0..<5 { await rig.poll() }
        #expect(rig.traffic.exactReadCount == 1)
        await turn(rig, VPNFixture.connected(since: 2_000))
        for _ in 0..<5 { await rig.poll() }
        #expect(rig.traffic.exactReadCount == 2)
        #expect(!TrafficPeriod.currentBootSession().isEmpty)
    }
}

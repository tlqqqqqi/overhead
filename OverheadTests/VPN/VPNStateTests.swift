import Foundation
import Testing
@testable import Overhead

/// Services and readings for the rules; no real names beyond the client names, no addresses.
enum VPNFixture {
    static let incy = VPNService(id: "S-INCY", name: "incy", provider: VPNService.incyProvider, enabled: true)
    static let happ = VPNService(id: "S-HAPP", name: "Happ", provider: "com.example.happ", enabled: true)
    static let hiddify = VPNService(id: "S-HIDD", name: "Hiddify", provider: "com.example.hiddify", enabled: true)
    /// Every client's app is installed and signed.
    static let clientTeams = [VPNService.incyProvider: "TEAMINCY", "com.example.happ": "TEAMHAPP", "com.example.hiddify": "TEAMHIDD"]
    static let all = [happ, incy, hiddify]

    static func connected(since: TimeInterval = 1_000, bytesIn: UInt64? = nil, bytesOut: UInt64? = nil) -> VPNReadResult {
        .reading(VPNReading(status: .connected, since: Date(timeIntervalSince1970: since), bytesIn: bytesIn,
                            bytesOut: bytesOut, interface: "utun4"))
    }

    static func status(_ status: VPNStatus) -> VPNReadResult { .reading(VPNReading(status: status)) }
    static let off = status(.disconnected)
}

/// Drives `VPNState` the way the module does: one numbered poll per call, stamped with a
/// manually advanced clock.
struct VPNStateRig {
    var state = VPNState()
    var now: TimeInterval = 100
    private var serial = 0

    init(services: [VPNService] = VPNFixture.all) {
        state.setServices(.services(services))
    }

    /// Every service off except those given.
    @discardableResult
    mutating func poll(_ results: [String: VPNReadResult], at time: TimeInterval? = nil, fillOff: Bool = true) -> Bool {
        if let time { now = time }
        serial += 1
        var all = results
        if fillOff { for service in VPNFixture.all where all[service.id] == nil { all[service.id] = VPNFixture.off } }
        return state.apply(VPNPoll(serial: serial, time: now, results: all))
    }

    mutating func advance(_ seconds: TimeInterval) { now += seconds }

    /// Polls every second for `seconds`, with the same results.
    mutating func hold(_ results: [String: VPNReadResult], for seconds: Int) {
        for _ in 0..<seconds {
            advance(1)
            poll(results)
        }
    }

    /// Launch with INCY connected, then let it run a little.
    static func incyConnected() -> VPNStateRig {
        var rig = VPNStateRig()
        rig.poll([VPNFixture.incy.id: VPNFixture.connected()])
        rig.hold([VPNFixture.incy.id: VPNFixture.connected()], for: 2)
        return rig
    }
}

struct VPNActiveAndTargetTests {
    @Test func noServiceLiveMeansNoActive() {
        var rig = VPNStateRig()
        rig.poll([:])
        #expect(rig.state.active == nil)
    }

    @Test func theConnectedServiceIsActiveAndConnectingOrDisconnectingCountToo() {
        var rig = VPNStateRig()
        rig.poll([VPNFixture.happ.id: VPNFixture.status(.connecting)])
        #expect(rig.state.active == VPNFixture.happ)
        rig.poll([VPNFixture.happ.id: VPNFixture.status(.disconnecting)])
        #expect(rig.state.active == VPNFixture.happ)
    }

    @Test func withSeveralConnectedTheMostRecentSinceWins() {
        var rig = VPNStateRig()
        rig.poll([VPNFixture.happ.id: VPNFixture.connected(since: 2_000), VPNFixture.incy.id: VPNFixture.connected(since: 1_000)])
        #expect(rig.state.active == VPNFixture.happ)
    }

    @Test func aConnectedServiceWinsOverOneStillConnecting() {
        var rig = VPNStateRig()
        rig.poll([VPNFixture.happ.id: VPNFixture.status(.connecting), VPNFixture.incy.id: VPNFixture.connected(since: 1_000)])
        #expect(rig.state.active == VPNFixture.incy)
    }

    @Test func theOnTargetIsTheLastUsedThenIncyThenTheFirst() {
        let rig = VPNStateRig()
        #expect(rig.state.target(lastUsed: VPNFixture.hiddify.id) == VPNFixture.hiddify)
        #expect(rig.state.target(lastUsed: "gone") == VPNFixture.incy)
        #expect(rig.state.target(lastUsed: nil) == VPNFixture.incy)
        let noIncy = VPNStateRig(services: [VPNFixture.hiddify, VPNFixture.happ])
        #expect(noIncy.state.target(lastUsed: nil) == VPNFixture.hiddify)
        #expect(VPNStateRig(services: []).state.target(lastUsed: nil) == nil)
    }

    @Test func aDisabledServiceIsNeverTheOnTargetNorInTheMenu() {
        var off = VPNFixture.incy
        off.enabled = false
        let rig = VPNStateRig(services: [VPNFixture.happ, off, VPNFixture.hiddify])
        #expect(rig.state.target(lastUsed: off.id) == VPNFixture.happ)
        #expect(rig.state.target(lastUsed: nil) == VPNFixture.happ)
        #expect(rig.state.choices == [VPNFixture.happ, VPNFixture.hiddify])
    }

    @Test func aFailedListingKeepsTheServicesAndSaysSo() {
        var rig = VPNStateRig()
        rig.state.setServices(.failed)
        #expect(rig.state.services == VPNFixture.all)
        #expect(rig.state.listFailed)
        rig.state.setServices(.services([VPNFixture.incy]))
        #expect(!rig.state.listFailed)
        #expect(rig.state.services == [VPNFixture.incy])
    }
}

struct VPNSpeedTests {
    private func rig(_ samples: [(TimeInterval, UInt64, UInt64)]) -> VPNStateRig {
        var rig = VPNStateRig()
        for (time, down, up) in samples {
            rig.poll([VPNFixture.incy.id: VPNFixture.connected(bytesIn: down, bytesOut: up)], at: time)
        }
        return rig
    }

    @Test func speedIsTheDeltaOverTheShellClockPerDirection() {
        let speed = rig([(100, 1_000, 500), (102, 5_000, 1_500)]).state.speed
        #expect(speed == VPNSpeed(down: 2_000, up: 500))
    }

    @Test func theFirstSampleHasNoSpeed() {
        #expect(rig([(100, 1_000, 500)]).state.speed == nil)
    }

    @Test func aCounterGoingDownGivesNoSpeedForThatDirection() {
        let speed = rig([(100, 9_000, 500), (101, 100, 700)]).state.speed
        #expect(speed?.down == nil)
        #expect(speed?.up == 200)
    }

    @Test func zeroOrNegativeElapsedGivesNoSpeed() {
        #expect(rig([(100, 1_000, 500), (100, 2_000, 600)]).state.speed == nil)
        #expect(rig([(100, 1_000, 500), (99, 2_000, 600)]).state.speed == nil)
    }

    @Test func aGapOverFiveSecondsGivesNoSpeed() {
        #expect(rig([(100, 1_000, 500), (105.5, 2_000, 600)]).state.speed == nil)
        #expect(rig([(100, 1_000, 500), (105, 2_000, 600)]).state.speed == VPNSpeed(down: 200, up: 20))
    }

    @Test func hugeCountersNeverOverflow() {
        let top = UInt64.max - 10
        let speed = rig([(100, 0, top), (101, top, UInt64.max)]).state.speed
        #expect(speed?.down == Double(top))
        #expect(speed?.up == 10)
    }

    @Test func noStatisticsOrAnotherServiceDropsTheSpeed() {
        var rig = rig([(100, 1_000, 500), (101, 2_000, 600)])
        #expect(rig.state.speed != nil)
        rig.poll([VPNFixture.incy.id: VPNFixture.connected()], at: 102)
        #expect(rig.state.speed == nil)
        rig.poll([VPNFixture.incy.id: VPNFixture.connected(bytesIn: 3_000, bytesOut: 700)], at: 103)
        #expect(rig.state.speed == nil)
    }
}

struct VPNPollOrderTests {
    @Test func aResultFromAnOlderPollIsDropped() {
        var state = VPNState()
        state.setServices(.services(VPNFixture.all))
        let newer = state.apply(VPNPoll(serial: 2, time: 102, results: [VPNFixture.incy.id: VPNFixture.connected()]))
        let older = state.apply(VPNPoll(serial: 1, time: 101, results: [VPNFixture.incy.id: VPNFixture.off]))
        #expect(newer)
        #expect(!older)
        #expect(state.active == VPNFixture.incy)
    }

    @Test func aFailedReadKeepsTheLastGoodReadingAndMarksItStale() {
        var rig = VPNStateRig.incyConnected()
        #expect(!rig.state.stale)
        rig.poll([VPNFixture.incy.id: .failed])
        #expect(rig.state.active == VPNFixture.incy)
        #expect(rig.state.stale)
        rig.poll([VPNFixture.incy.id: VPNFixture.connected()])
        #expect(!rig.state.stale)
    }

    @Test func theFirstGoodPollMarksItLoaded() {
        var rig = VPNStateRig()
        #expect(!rig.state.loaded)
        rig.poll([VPNFixture.incy.id: .failed], fillOff: false)
        #expect(!rig.state.loaded)
        rig.poll([:])
        #expect(rig.state.loaded)
    }
}

struct VPNDropTests {
    private let incyOn = [VPNFixture.incy.id: VPNFixture.connected()]

    @Test func aConnectedServiceTurningOffAlertsAfterTenSecondsOfNothingConnected() {
        var rig = VPNStateRig.incyConnected()
        rig.advance(1)
        rig.poll([:])
        rig.hold([:], for: 9)
        #expect(rig.state.dropped == nil)
        rig.hold([:], for: 1)
        #expect(rig.state.dropped == VPNDrop(serviceID: VPNFixture.incy.id, name: "incy"))
    }

    /// Only a successful poll confirms a drop.
    @Test func failedPollsKeepTheDropPendingUntilAGoodOneDecides() {
        var rig = VPNStateRig.incyConnected()
        rig.advance(1)
        rig.poll([:])
        let failing = Dictionary(uniqueKeysWithValues: VPNFixture.all.map { ($0.id, VPNReadResult.failed) })
        rig.hold(failing, for: 15)
        #expect(rig.state.dropped == nil)

        var reconnected = rig
        reconnected.advance(1)
        reconnected.poll(incyOn)
        #expect(reconnected.state.dropped == nil)
        reconnected.hold([:], for: 3)
        #expect(reconnected.state.dropped == nil)

        rig.advance(1)
        rig.poll([:])
        #expect(rig.state.dropped == VPNDrop(serviceID: VPNFixture.incy.id, name: "incy"))
    }

    @Test func aPollWithAFailedListingDoesNotConfirmADrop() {
        var rig = VPNStateRig.incyConnected()
        rig.advance(1)
        rig.poll([:])
        rig.hold([:], for: 8)
        let off = Dictionary(uniqueKeysWithValues: VPNFixture.all.map { ($0.id, VPNFixture.off) })
        rig.state.apply(VPNPoll(serial: 1_000, time: rig.now + 5, services: .failed, results: off))
        #expect(rig.state.dropped == nil)
        #expect(rig.state.listFailed)
        rig.state.apply(VPNPoll(serial: 1_001, time: rig.now + 6, services: .services(VPNFixture.all), results: off))
        #expect(rig.state.dropped?.serviceID == VPNFixture.incy.id)
    }

    @Test func aListingCommitsOnlyWithANewerPoll() {
        var rig = VPNStateRig()
        rig.state.apply(VPNPoll(serial: 5, time: 1, services: .services([VPNFixture.happ]),
                                results: [VPNFixture.happ.id: VPNFixture.connected()]))
        let older = rig.state.apply(VPNPoll(serial: 4, time: 1, services: .services([VPNFixture.incy]),
                                            results: [VPNFixture.incy.id: VPNFixture.off]))
        #expect(!older)
        #expect(rig.state.services == [VPNFixture.happ])
        #expect(rig.state.readings[VPNFixture.happ.id]?.status == .connected)
    }

    @Test func invalidAfterConnectedAlsoCounts() {
        var rig = VPNStateRig.incyConnected()
        rig.hold([VPNFixture.incy.id: VPNFixture.status(.invalid)], for: 11)
        #expect(rig.state.dropped?.serviceID == VPNFixture.incy.id)
    }

    @Test func aClientReconnectCycleRaisesNothing() {
        var rig = VPNStateRig.incyConnected()
        rig.hold([:], for: 3)
        rig.hold([VPNFixture.incy.id: VPNFixture.status(.connecting)], for: 4)
        rig.hold(incyOn, for: 10)
        #expect(rig.state.dropped == nil)
    }

    @Test func stillConnectingWhenTheWindowEndsWaitsAndAFailedReconnectThenAlerts() {
        var rig = VPNStateRig.incyConnected()
        rig.hold([:], for: 2)
        rig.hold([VPNFixture.incy.id: VPNFixture.status(.connecting)], for: 12)
        #expect(rig.state.dropped == nil)
        rig.hold([:], for: 1)
        #expect(rig.state.dropped?.serviceID == VPNFixture.incy.id)
    }

    @Test func switchingToAnotherClientRaisesNothing() {
        var rig = VPNStateRig.incyConnected()
        rig.hold([:], for: 2)
        rig.hold([VPNFixture.happ.id: VPNFixture.status(.connecting)], for: 2)
        rig.hold([VPNFixture.happ.id: VPNFixture.connected(since: 5_000)], for: 12)
        #expect(rig.state.dropped == nil)
        #expect(rig.state.active == VPNFixture.happ)
    }

    @Test func ourOwnOffForThatServiceRaisesNothing() {
        var rig = VPNStateRig.incyConnected()
        rig.state.turningOff(VPNFixture.incy.id, at: rig.now)
        rig.hold([VPNFixture.incy.id: VPNFixture.status(.disconnecting)], for: 1)
        rig.hold([:], for: 15)
        #expect(rig.state.dropped == nil)
    }

    @Test func ourOffForAnotherServiceDoesNotHideADrop() {
        var rig = VPNStateRig()
        rig.poll([VPNFixture.incy.id: VPNFixture.connected(), VPNFixture.happ.id: VPNFixture.connected()])
        rig.state.turningOff(VPNFixture.happ.id, at: rig.now)
        rig.hold([:], for: 11)
        #expect(rig.state.dropped?.serviceID == VPNFixture.incy.id)
    }

    @Test func ourOffIsClearedOnReachingDisconnectedSoALaterDropAlerts() {
        var rig = VPNStateRig.incyConnected()
        rig.state.turningOff(VPNFixture.incy.id, at: rig.now)
        rig.hold([:], for: 2)
        // The user turns it back on in the client, then it drops.
        rig.hold(incyOn, for: 2)
        rig.hold([:], for: 11)
        #expect(rig.state.dropped?.serviceID == VPNFixture.incy.id)
    }

    @Test func aRefusedOffIsNotOurs() {
        var rig = VPNStateRig.incyConnected()
        rig.state.turningOff(VPNFixture.incy.id, at: rig.now)
        rig.state.offRefused(VPNFixture.incy.id)
        rig.hold([:], for: 11)
        #expect(rig.state.dropped?.serviceID == VPNFixture.incy.id)
    }

    @Test func aNewOnClearsOurOff() {
        var rig = VPNStateRig.incyConnected()
        rig.state.turningOff(VPNFixture.incy.id, at: rig.now)
        rig.state.turnedOn(at: rig.now)
        rig.hold([:], for: 11)
        #expect(rig.state.dropped?.serviceID == VPNFixture.incy.id)
    }

    @Test func theLaunchReadingIsABaseline() {
        var rig = VPNStateRig()
        rig.poll([:])
        rig.hold([:], for: 20)
        #expect(rig.state.dropped == nil)
    }

    @Test func aFailedReadIsNeverADrop() {
        var rig = VPNStateRig.incyConnected()
        rig.hold([VPNFixture.incy.id: .failed], for: 20)
        #expect(rig.state.dropped == nil)
        #expect(rig.state.active == VPNFixture.incy)
    }

    @Test func aServiceThatVanishesIsNotADrop() {
        var rig = VPNStateRig.incyConnected()
        rig.hold([VPNFixture.incy.id: .notFound], for: 12)
        #expect(rig.state.dropped == nil)
    }

    @Test func afterAWakeTheFirstReadingTwentySecondsLaterIsTakenAsIs() {
        var rig = VPNStateRig.incyConnected()
        rig.state.wake(at: rig.now)
        rig.hold([:], for: 25)
        #expect(rig.state.dropped == nil)
        // The new baseline is "off": nothing more to say.
        rig.hold([:], for: 15)
        #expect(rig.state.dropped == nil)
    }

    @Test func aWakeCancelsAConfirmationInFlight() {
        var rig = VPNStateRig.incyConnected()
        rig.hold([:], for: 5)
        rig.state.wake(at: rig.now)
        rig.hold([:], for: 30)
        #expect(rig.state.dropped == nil)
    }

    @Test func dropsAreWatchedAgainAfterTheWakeBaseline() {
        var rig = VPNStateRig.incyConnected()
        rig.state.wake(at: rig.now)
        rig.hold(incyOn, for: 21)
        rig.hold([:], for: 11)
        #expect(rig.state.dropped?.serviceID == VPNFixture.incy.id)
    }

    private func droppedRig() -> VPNStateRig {
        var rig = VPNStateRig.incyConnected()
        rig.hold([:], for: 11)
        return rig
    }

    @Test func anyServiceConnectingClearsTheDrop() {
        var rig = droppedRig()
        #expect(rig.state.dropped != nil)
        rig.hold([VPNFixture.hiddify.id: VPNFixture.connected()], for: 1)
        #expect(rig.state.dropped == nil)
    }

    @Test func showingTheTabOrOurOnClearsTheDrop() {
        var shown = droppedRig()
        shown.state.tabShown()
        #expect(shown.state.dropped == nil)
        var on = droppedRig()
        on.state.turnedOn(at: on.now)
        #expect(on.state.dropped == nil)
    }

    @Test func aClearedDropIsNotRaisedAgainWhileOff() {
        var rig = droppedRig()
        rig.state.tabShown()
        rig.hold([:], for: 30)
        #expect(rig.state.dropped == nil)
    }
}

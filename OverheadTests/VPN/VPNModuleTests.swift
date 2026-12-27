import Foundation
import Testing
@testable import Overhead

private let incy = VPNFixture.incy
private let happ = VPNFixture.happ
private let hiddify = VPNFixture.hiddify

@MainActor
struct VPNModulePollingTests {
    @Test func hiddenPollsReadEveryStatusAndNoStatistics() async {
        let rig = VPNModuleRig()
        await rig.set(incy.id, VPNFixture.connected(), traffic: (1_000, 500))
        await rig.poll()
        let reads = await rig.source.reads
        #expect(Set(reads.map(\.id)) == Set(VPNFixture.all.map(\.id)))
        #expect(reads.allSatisfy { !$0.statistics })
        #expect(rig.module.pollInterval == 3)
        #expect(rig.module.state.active == incy)
    }

    @Test(arguments: [ModuleVisibility.glance, .full])
    func visiblePollsAddStatisticsOfTheActiveOnlyEverySecond(visibility: ModuleVisibility) async {
        let rig = VPNModuleRig()
        rig.module.visibilityChanged(visibility)
        await rig.set(incy.id, VPNFixture.connected(), traffic: (1_000, 500))
        await rig.poll()
        let withStatistics = await rig.source.reads.filter(\.statistics).map(\.id)
        #expect(withStatistics == [incy.id])
        #expect(rig.module.pollInterval == 1)
        await rig.set(incy.id, VPNFixture.connected(), traffic: (3_000, 1_500))
        await rig.poll()
        #expect(rig.module.state.speed == VPNSpeed(down: 2_000, up: 1_000))
    }

    @Test func theServiceListIsReadEveryTenSecondsNotEveryPoll() async {
        let rig = VPNModuleRig()
        await rig.poll()
        await rig.poll(times: 9)
        #expect(await rig.source.listCalls == 1)
        await rig.poll()
        #expect(await rig.source.listCalls == 2)
    }

    @Test func aServiceNotFoundRefreshesTheListOnTheNextPoll() async {
        let rig = VPNModuleRig()
        await rig.poll()
        await rig.set(happ.id, .notFound)
        await rig.source.update { $0.list = .services([incy, hiddify]) }
        await rig.poll()
        #expect(await rig.source.listCalls == 1)
        await rig.poll()
        #expect(await rig.source.listCalls == 2)
        #expect(rig.module.state.services == [incy, hiddify])
    }

    /// A listing commits with its readings, under the poll's serial.
    @Test func anOlderListingNeverReplacesNewerServices() async {
        let rig = VPNModuleRig()
        await rig.source.update {
            $0.list = .services([incy])
            $0.holdsNextList = true
        }
        rig.shell.now += 1
        let first = Task { await rig.module.poll() }
        await spinVPN { await rig.source.holdingList }
        await rig.source.update { $0.list = .services([happ]) }
        await rig.set(happ.id, VPNFixture.connected())
        // A newer poll (a visibility change, a refresh) lists again: the first listing is
        // still in flight.
        await rig.poll()
        await rig.source.releaseList()
        await first.value
        #expect(await rig.source.listCalls == 2)
        #expect(rig.module.state.services == [happ])
        #expect(rig.module.state.readings[happ.id]?.status == .connected)
        #expect(rig.module.target == happ)
        #expect(rig.module.state.active == happ)
    }

    @Test func aListingInFlightDoesNotCountAsListed() async {
        let rig = VPNModuleRig()
        await rig.source.update { $0.holdsNextList = true }
        rig.shell.now += 1
        let first = Task { await rig.module.poll() }
        await spinVPN { await rig.source.holdingList }
        rig.module.visibilityChanged(.glance)
        await rig.poll()
        #expect(rig.module.state.services == VPNFixture.all)
        await rig.source.releaseList()
        await first.value
        // Ten seconds after the committed listing, not the one started first.
        await rig.poll(times: 9)
        #expect(await rig.source.listCalls == 2)
        await rig.poll()
        #expect(await rig.source.listCalls == 3)
    }

    @Test func theLoopAsksForOneSecondWhileVisibleAndThreeWhileHidden() async {
        let intervals = IntervalLog()
        let rig = VPNModuleRig(sleeper: { seconds in
            await intervals.add(seconds)
            try await Task.sleep(for: .milliseconds(5))
        })
        // The traffic loop sleeps on the same sleeper every second, so only the poll
        // loop's choice is checked: the sleeps recorded after each change (#28).
        await spinVPN { await intervals.values.contains(3) }
        rig.module.visibilityChanged(.glance)
        var mark = await intervals.values.count
        await spinVPN { await intervals.values.count >= mark + 6 }
        #expect(await !intervals.values[mark...].contains(3))
        rig.module.visibilityChanged(.hidden)
        mark = await intervals.values.count
        await spinVPN { await intervals.values[mark...].contains(3) }
        #expect(await intervals.values[mark...].contains(3))
        rig.module.stop()
    }
}

actor IntervalLog {
    private(set) var values: [TimeInterval] = []
    func add(_ value: TimeInterval) { values.append(value) }
}

@MainActor
struct VPNModuleControlTests {
    @Test func onStartsTheCapturedTargetAndShowsConnectingUntilItConnects() async {
        let rig = VPNModuleRig(lastUsed: hiddify.id)
        rig.module.visibilityChanged(.full)
        await rig.poll()
        rig.module.turnOn()
        #expect(rig.module.pendingLabel == "Connecting…")
        await rig.module.settle()
        #expect(await rig.source.started == [hiddify.id])
        #expect(rig.module.pendingLabel == "Connecting…")
        await rig.set(hiddify.id, VPNFixture.connected())
        await rig.poll()
        #expect(rig.module.pendingLabel == nil)
        #expect(rig.module.errorText == nil)
    }

    @Test func withNothingUsedBeforeOnStartsIncy() async {
        let rig = VPNModuleRig()
        await rig.poll()
        rig.module.turnOn()
        await rig.module.settle()
        #expect(await rig.source.started == [incy.id])
    }

    @Test func aSecondPressWhileARequestIsPendingDoesNothing() async {
        let rig = VPNModuleRig()
        await rig.poll()
        rig.module.turnOn()
        rig.module.turnOn(hiddify)
        await rig.module.settle()
        #expect(await rig.source.started == [incy.id])
        await rig.set(incy.id, VPNFixture.connected())
        await rig.poll()
        rig.module.turnOff()
        rig.module.turnOff()
        await rig.module.settle()
        #expect(await rig.source.stopped == [incy.id])
    }

    @Test func onRefreshesTheServiceList() async {
        let rig = VPNModuleRig()
        await rig.poll()
        rig.module.turnOn()
        await rig.module.settle()
        #expect(await rig.source.listCalls == 2)
    }

    @Test func offStopsTheActiveServiceCapturedWhenPressed() async {
        let rig = VPNModuleRig()
        await rig.set(happ.id, VPNFixture.connected())
        await rig.poll()
        rig.module.turnOff()
        #expect(rig.module.pendingLabel == "Disconnecting…")
        // The active service changes before the stop is sent: the captured one is stopped.
        await rig.set(happ.id, VPNFixture.off)
        await rig.set(incy.id, VPNFixture.connected())
        await rig.module.settle()
        #expect(await rig.source.stopped == [happ.id])
    }

    @Test func ourOffNeverRaisesTheDropAlert() async {
        let rig = VPNModuleRig()
        await rig.set(incy.id, VPNFixture.connected())
        await rig.poll(times: 2)
        rig.module.turnOff()
        await rig.set(incy.id, VPNFixture.off)
        await rig.module.settle()
        await rig.poll(times: 12)
        #expect(rig.shell.peeks.isEmpty)
        #expect(rig.module.pendingLabel == nil)
    }

    /// Audit: a refused Off left our Off mark set, so the next real drop was taken for ours
    /// and never alerted.
    @Test func aRefusedOffDoesNotHideTheNextRealDrop() async {
        let rig = VPNModuleRig()
        await rig.set(incy.id, VPNFixture.connected())
        await rig.poll(times: 2)
        await rig.source.update { $0.stopAccepted = false }
        rig.module.turnOff()
        await rig.module.settle()
        await rig.poll(times: 2)
        // The connection really drops later.
        await rig.set(incy.id, VPNFixture.off)
        await rig.poll(times: 12)
        #expect(rig.shell.peeks.count == 1)
    }

    @Test func noConnectionAfterFifteenSecondsShowsTheError() async {
        let rig = VPNModuleRig()
        await rig.poll()
        rig.module.turnOn()
        await rig.module.settle()
        await rig.poll(times: 14)
        #expect(rig.module.pendingLabel == "Connecting…")
        await rig.poll()
        #expect(rig.module.pendingLabel == nil)
        #expect(rig.module.errorText == "Could not turn on incy")
    }

    @Test func aRejectedStartShowsItsOwnErrorAtOnce() async {
        let rig = VPNModuleRig()
        await rig.poll()
        await rig.source.update { $0.startAccepted = false }
        rig.module.turnOn()
        await rig.module.settle()
        #expect(rig.module.pendingLabel == nil)
        #expect(rig.module.errorText == "macOS refused to start incy")
        #expect(rig.module.errorText != "Could not turn on incy")
    }

    @Test func aNewPressClearsTheError() async {
        let rig = VPNModuleRig()
        await rig.poll()
        await rig.source.update { $0.startAccepted = false }
        rig.module.turnOn()
        await rig.module.settle()
        await rig.source.update { $0.startAccepted = true }
        rig.module.turnOn()
        #expect(rig.module.errorText == nil)
        await rig.module.settle()
    }

    @Test func theConnectedServiceIsStoredAsLastUsed() async {
        let rig = VPNModuleRig()
        await rig.set(happ.id, VPNFixture.connected())
        await rig.poll()
        #expect(rig.defaults.string(forKey: "module.vpn.lastService") == happ.id)
        await rig.set(happ.id, VPNFixture.off)
        await rig.poll()
        #expect(rig.module.target == happ)
    }

    @Test func choosingAClientInTheMenuSetsTheTarget() async {
        let rig = VPNModuleRig()
        await rig.poll()
        rig.module.choose(hiddify)
        #expect(rig.module.target == hiddify)
        #expect(rig.defaults.string(forKey: VPNModule.Keys.lastService) == hiddify.id)
    }

    /// The connected service must not take the choice back on the next poll.
    @Test func aChoiceMadeWhileAnotherServiceIsConnectedStays() async {
        let rig = VPNModuleRig()
        await rig.set(happ.id, VPNFixture.connected())
        await rig.poll()
        rig.module.choose(hiddify)
        await rig.poll(times: 3)
        #expect(rig.module.target == hiddify)
        // A new connection is the last used one again.
        await rig.set(happ.id, VPNFixture.off)
        await rig.poll()
        #expect(rig.module.target == hiddify)
        await rig.set(happ.id, VPNFixture.connected())
        await rig.poll()
        #expect(rig.module.target == happ)
    }
}

@MainActor
struct VPNModuleDropTests {
    private func dropped() async -> VPNModuleRig {
        let rig = VPNModuleRig()
        await rig.set(incy.id, VPNFixture.connected())
        await rig.poll(times: 2)
        await rig.set(incy.id, VPNFixture.off)
        await rig.poll(times: 11)
        return rig
    }

    @Test func aDropPeeksOnceAndTakesNoShoulder() async throws {
        let rig = await dropped()
        await rig.poll(times: 5)
        #expect(rig.module.liveItems.isEmpty)
        #expect(rig.shell.peeks.count == 1)
        let peek = try #require(rig.shell.peeks.first)
        #expect(peek.text == "VPN dropped - incy")
        #expect(peek.key == VPNModule.peekKey)
        #expect(peek.tint == .red)
        #expect(peek.section == .vpn)
        #expect(peek.notice == "vpn.dropped.peek")
    }

    @Test func nothingPeeksBeforeTheConfirmationEnds() async {
        let rig = VPNModuleRig()
        await rig.set(incy.id, VPNFixture.connected())
        await rig.poll(times: 2)
        await rig.set(incy.id, VPNFixture.off)
        await rig.poll(times: 5)
        #expect(rig.shell.peeks.isEmpty)
    }

    @Test func reconnectStartsTheDroppedServiceAndClearsTheAlert() async throws {
        let rig = await dropped()
        rig.module.reconnect()
        await rig.module.settle()
        #expect(await rig.source.started == [incy.id])
        #expect(rig.module.state.dropped == nil)
        #expect(rig.shell.withdrawn == [VPNModule.peekKey])
    }

    /// Reconnect starts the dropped service or nothing.
    @Test(arguments: [false, true])
    func reconnectNeverStartsAnotherService(stillListedButDisabled: Bool) async {
        let rig = await dropped()
        var disabledIncy = incy
        disabledIncy.enabled = false
        let list = stillListedButDisabled ? [happ, disabledIncy, hiddify] : [happ, hiddify]
        await rig.source.update { $0.list = .services(list) }
        rig.module.refresh()
        await rig.module.settle()
        #expect(rig.module.state.dropped?.serviceID == incy.id)
        rig.module.reconnect()
        await rig.module.settle()
        #expect(await rig.source.started.isEmpty)
        #expect(rig.module.operation == nil)
    }

    @Test func openingTheTabClearsTheAlertAndWithdrawsItsPeek() async {
        let rig = await dropped()
        let before = rig.shell.changes
        rig.module.visibilityChanged(.full)
        #expect(rig.module.state.dropped == nil)
        #expect(rig.shell.withdrawn == [VPNModule.peekKey])
        #expect(rig.shell.changes > before)
    }

    @Test func anotherServiceConnectingClearsTheAlert() async {
        let rig = await dropped()
        await rig.set(happ.id, VPNFixture.connected())
        await rig.poll()
        #expect(rig.module.state.dropped == nil)
        #expect(rig.shell.withdrawn == [VPNModule.peekKey])
    }

    @Test func aWakeFromTheSourceResetsTheBaseline() async {
        let rig = VPNModuleRig()
        await rig.set(incy.id, VPNFixture.connected())
        await rig.poll(times: 2)
        rig.source.wake()
        await spinVPN { rig.module.wakeCount == 1 }
        #expect(rig.module.wakeCount == 1)
        await rig.set(incy.id, VPNFixture.off)
        await rig.poll(times: 30)
        #expect(rig.shell.peeks.isEmpty)
    }
}

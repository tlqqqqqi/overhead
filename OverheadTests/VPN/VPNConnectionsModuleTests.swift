import Foundation
import Testing
@testable import Overhead

private let incy = VPNFixture.incy

@MainActor
struct VPNConnectionsCadenceTests {
    @Test(arguments: [ModuleVisibility.hidden, .glance])
    func noNettopUnlessTheTabShows(visibility: ModuleVisibility) async {
        let rig = VPNModuleRig()
        rig.module.visibilityChanged(visibility)
        await rig.sampleConnections()
        await rig.poll()
        #expect(await rig.connections.reads == 0)
        #expect(rig.module.connections.rows == nil)
    }

    @Test func theTabSamplesAndGroupsTheConnections() async {
        let rig = VPNModuleRig()
        rig.module.visibilityChanged(.full)
        await rig.sampleConnections()
        #expect(await rig.connections.reads == 1)
        #expect(rig.module.connections.rows?.map(\.name) == ["Browsy", "Tunnel extension", "mailer"])
        await rig.connections.update { $0.result = .sample(NettopFixture.grown(by: 2_000), NettopFixture.identities) }
        await rig.sampleConnections(after: 2)
        #expect(rig.module.connections.rows?.first { $0.name == "Browsy" }?.down == 3_000)
    }

    @Test func theLoopSamplesEveryTwoSecondsOnlyWhileTheTabShows() async {
        let intervals = IntervalLog()
        let rig = VPNModuleRig(sleeper: { seconds in
            await intervals.add(seconds)
            try await Task.sleep(for: .milliseconds(5))
        })
        await spinVPN { await intervals.values.contains(3) }
        #expect(await rig.connections.reads == 0)
        rig.module.visibilityChanged(.full)
        await spinVPN { let reads = await rig.connections.reads; return await intervals.values.contains(2) && reads >= 2 }
        #expect(await rig.connections.reads >= 2)
        rig.module.visibilityChanged(.glance)
        // Let a cancelled sample finish, then nothing more.
        for _ in 0..<50 { await Task.yield() }
        let reads = await rig.connections.reads
        try? await Task.sleep(for: .milliseconds(60))
        #expect(await rig.connections.reads == reads)
        rig.module.stop()
    }
}

@MainActor
struct VPNConnectionDropTests {
    static func shown() async -> VPNModuleRig {
        let rig = VPNModuleRig()
        // Drop all waits for the VPN services.
        await rig.poll()
        rig.module.visibilityChanged(.full)
        await rig.sampleConnections()
        return rig
    }

    static func row(_ rig: VPNModuleRig, _ name: String) -> ConnectionRow {
        rig.module.connections.rows!.first { $0.name == name }!
    }

    @Test func dropCutsEveryPidOfThatApp() async {
        let rig = await Self.shown()
        rig.module.drop(Self.row(rig, "Browsy"))
        await rig.module.settle()
        #expect(rig.cutter.cuts == [501, 502])
        #expect(rig.module.dropFailure(for: Self.row(rig, "Browsy")) == nil)
        // A fresh sample follows the drop.
        #expect(await rig.connections.reads == 2)
    }

    @Test func aTunnelOrOverheadRowIsNeverCut() async {
        let rig = await Self.shown()
        rig.module.drop(Self.row(rig, "Tunnel extension"))
        #expect(rig.cutter.cuts.isEmpty)
        #expect(!rig.module.canDrop(Self.row(rig, "Tunnel extension")))
        #expect(rig.module.canDrop(Self.row(rig, "mailer")))
    }

    @Test func aFailedCutSaysSoOnTheRow() async {
        let rig = await Self.shown()
        rig.cutter.failing = [502]
        rig.module.drop(Self.row(rig, "Browsy"))
        #expect(rig.cutter.cuts == [501, 502])
        #expect(rig.module.dropFailure(for: Self.row(rig, "Browsy")) == "Could not drop Browsy")
        // Trying again clears it when the cut works.
        rig.cutter.failing = []
        rig.module.drop(Self.row(rig, "Browsy"))
        #expect(rig.module.dropFailure(for: Self.row(rig, "Browsy")) == nil)
    }

    @Test func dropAllAsksFirstThenCutsEveryAppButTheTunnel() async {
        let rig = await Self.shown()
        rig.module.askDropAll()
        #expect(rig.module.dropAllConfirm == true)
        #expect(rig.module.dropAllCount == 2)
        #expect(rig.cutter.cuts.isEmpty)
        rig.module.confirmDropAll()
        #expect(rig.module.dropAllConfirm == false)
        #expect(Set(rig.cutter.cuts) == [501, 502, 800])
    }

    @Test func cancelLeavesEverythingAlone() async {
        let rig = await Self.shown()
        rig.module.askDropAll()
        rig.module.cancelDropAll()
        #expect(rig.module.dropAllConfirm == false)
        #expect(rig.cutter.cuts.isEmpty)
        // A confirm without asking does nothing either.
        rig.module.confirmDropAll()
        #expect(rig.cutter.cuts.isEmpty)
    }

    @Test func leavingTheTabWithdrawsTheConfirm() async {
        let rig = await Self.shown()
        rig.module.askDropAll()
        rig.module.visibilityChanged(.glance)
        #expect(rig.module.dropAllConfirm == false)
    }

    @Test func dropAllFailuresNameEachApp() async {
        let rig = await Self.shown()
        rig.cutter.failing = [800]
        rig.module.askDropAll()
        rig.module.confirmDropAll()
        #expect(rig.module.dropFailure(for: Self.row(rig, "mailer")) == "Could not drop mailer")
        #expect(rig.module.dropFailure(for: Self.row(rig, "Browsy")) == nil)
    }

    @Test func withoutTheCallNothingCanBeDropped() async {
        let rig = VPNModuleRig(cutterAvailable: false)
        rig.module.visibilityChanged(.full)
        await rig.sampleConnections()
        #expect(!rig.module.dropAvailable)
        #expect(!rig.module.canDrop(Self.row(rig, "mailer")))
        rig.module.drop(Self.row(rig, "mailer"))
        rig.module.askDropAll()
        rig.module.confirmDropAll()
        #expect(rig.cutter.cuts.isEmpty)
        #expect(!rig.module.dropAllConfirm)
    }
}

/// A Drop acts only on the process instance that was sampled, and only
/// from a good sample.
@MainActor
struct VPNConnectionDropSafetyTests {
    static func everyPidReused(_ rig: VPNModuleRig) {
        for (pid, identity) in NettopFixture.identities {
            var now = identity
            now.start = NettopFixture.started(pid, generation: 1)
            rig.processes.identities[pid] = now
        }
    }

    @Test func aReusedPidIsNeverCutByDropOrDropAll() async {
        let rig = await VPNConnectionDropTests.shown()
        Self.everyPidReused(rig)
        let browsy = VPNConnectionDropTests.row(rig, "Browsy")
        rig.module.drop(browsy)
        #expect(rig.cutter.cuts.isEmpty)
        #expect(rig.module.dropFailure(for: browsy) == "Could not drop Browsy")
        rig.module.askDropAll()
        rig.module.confirmDropAll()
        #expect(rig.cutter.cuts.isEmpty)
    }

    @Test func onlyTheReusedPidOfAnAppIsSkipped() async {
        let rig = await VPNConnectionDropTests.shown()
        rig.processes.identities[502]?.start = NettopFixture.started(502, generation: 1)
        let browsy = VPNConnectionDropTests.row(rig, "Browsy")
        rig.module.drop(browsy)
        #expect(rig.cutter.cuts == [501])
        #expect(rig.module.dropFailure(for: browsy) == "Could not drop Browsy")
    }

    @Test(arguments: [
        ProcessIdentity(uid: nil, path: nil),
        ProcessIdentity(uid: 0, path: "/opt/homebrew/bin/mailer", start: NettopFixture.started(800)),
        ProcessIdentity(uid: NettopFixture.me, path: nil, start: NettopFixture.started(800)),
        ProcessIdentity(uid: NettopFixture.me, path: "/A.app/Contents/PlugIns/X.appex/Contents/MacOS/X", start: NettopFixture.started(800)),
    ])
    func aProcessThatIsGoneOrChangedAtClickTimeIsSkipped(now: ProcessIdentity) async {
        let rig = await VPNConnectionDropTests.shown()
        rig.processes.identities[800] = now
        rig.module.drop(VPNConnectionDropTests.row(rig, "mailer"))
        rig.module.askDropAll()
        rig.module.confirmDropAll()
        #expect(Set(rig.cutter.cuts) == [501, 502])
        #expect(rig.module.dropFailure(for: VPNConnectionDropTests.row(rig, "mailer")) == "Could not drop mailer")
    }

    @Test func afterAFailedSampleNothingCanBeDropped() async {
        let rig = await VPNConnectionDropTests.shown()
        rig.module.askDropAll()
        await rig.connections.update { $0.result = .failed }
        await rig.sampleConnections()
        #expect(rig.module.connections.rows?.isEmpty == false)
        let browsy = VPNConnectionDropTests.row(rig, "Browsy")
        #expect(!rig.module.canDrop(browsy))
        #expect(rig.module.dropAllCount == 0)
        rig.module.drop(browsy)
        rig.module.confirmDropAll()
        rig.module.askDropAll()
        #expect(!rig.module.dropAllConfirm)
        rig.module.confirmDropAll()
        #expect(rig.cutter.cuts.isEmpty)
        // The same reused-pid check holds after a failed sample too.
        Self.everyPidReused(rig)
        await rig.connections.update { $0.result = .sample(ConnectionsParser.parse(NettopFixture.text), NettopFixture.identities) }
        await rig.sampleConnections()
        rig.module.drop(VPNConnectionDropTests.row(rig, "Browsy"))
        #expect(rig.cutter.cuts.isEmpty)
    }

    @Test func aRowWhosePathCannotBeReadIsListedButNeverDropped() async throws {
        let rig = VPNModuleRig()
        var unreadable = NettopFixture.identities
        unreadable[800] = ProcessIdentity(uid: NettopFixture.me, path: nil, start: NettopFixture.started(800))
        let identities = unreadable
        await rig.connections.update { $0.result = .sample(ConnectionsParser.parse(NettopFixture.text), identities) }
        await rig.poll()
        rig.module.visibilityChanged(.full)
        await rig.sampleConnections()
        let row = try #require(rig.module.connections.rows?.first { $0.pids == [800] })
        #expect(!rig.module.canDrop(row))
        #expect(rig.module.dropAllCount == 1)
        rig.module.drop(row)
        rig.module.askDropAll()
        rig.module.confirmDropAll()
        #expect(Set(rig.cutter.cuts) == [501, 502])
    }
}

/// Connection samples commit in the order they started, and only within
/// the tab session that started them.
@MainActor
struct VPNConnectionSampleOrderTests {
    static let withoutMailer: [Int32: ProcessIdentity] = NettopFixture.identities.filter { $0.key != 800 }

    @Test func anOlderSampleFinishingLastIsDropped() async {
        let rig = await VPNConnectionDropTests.shown()
        await rig.connections.update { $0.holds = true }
        rig.shell.now += 2
        let older = Task { await rig.module.sampleConnections() }
        await spinVPN { await rig.connections.held == [2] }
        rig.shell.now += 2
        let newer = Task { await rig.module.sampleConnections() }
        await spinVPN { await rig.connections.held == [2, 3] }
        await rig.connections.release(3, with: .sample(NettopFixture.grown(by: 2_000), NettopFixture.identities))
        await newer.value
        await rig.connections.release(2, with: .sample(NettopFixture.grown(by: 1_000), Self.withoutMailer))
        await older.value
        #expect(rig.module.connections.rows?.map(\.name).contains("mailer") == true)
        #expect(VPNConnectionDropTests.row(rig, "Browsy").down == 1_500)
        // The counters are the newer sample's: 2000 more per socket over 2 s.
        await rig.connections.update {
            $0.holds = false
            $0.result = .sample(NettopFixture.grown(by: 4_000), NettopFixture.identities)
        }
        await rig.sampleConnections(after: 2)
        #expect(VPNConnectionDropTests.row(rig, "Browsy").down == 3_000)
    }

    @Test func aSampleFromBeforeTheTabClosedIsDropped() async {
        let rig = await VPNConnectionDropTests.shown()
        await rig.connections.update { $0.holds = true }
        rig.shell.now += 2
        let older = Task { await rig.module.sampleConnections() }
        await spinVPN { await rig.connections.held == [2] }
        rig.module.visibilityChanged(.glance)
        rig.module.visibilityChanged(.full)
        await rig.connections.release(2, with: .sample(NettopFixture.grown(by: 1_000), Self.withoutMailer))
        await older.value
        #expect(rig.module.connections.rows?.map(\.name).contains("mailer") == true)
        #expect(VPNConnectionDropTests.row(rig, "Browsy").down == nil)
    }
}

/// Finished action tasks are released; stop() silences late results.
@MainActor
struct VPNModuleLifetimeTests {
    @Test func finishedActionsAreReleasedWithoutSettle() async {
        let rig = VPNModuleRig()
        for _ in 0..<5 { rig.module.refresh() }
        rig.module.visibilityChanged(.full)
        await rig.sampleConnections()
        rig.module.drop(VPNConnectionDropTests.row(rig, "mailer"))
        await spinVPN { rig.module.pendingActions == 0 }
        #expect(rig.module.pendingActions == 0)
        #expect(await rig.source.listCalls >= 1)
    }

    @Test func aPollSuspendedAtStopNeverPublishes() async {
        let rig = VPNModuleRig()
        await rig.set(incy.id, VPNFixture.connected())
        await rig.source.update { $0.holdsNextList = true }
        rig.module.refresh()
        await spinVPN { await rig.source.holdingList }
        rig.module.stop()
        #expect(rig.module.pendingActions == 0)
        await rig.source.releaseList()
        for _ in 0..<200 { await Task.yield() }
        #expect(rig.module.state.services.isEmpty)
        #expect(rig.module.state.active == nil)
        #expect(rig.module.lastUsedID == nil)
    }

    @Test func aSampleSuspendedAtStopNeverPublishes() async {
        let rig = VPNModuleRig()
        rig.module.visibilityChanged(.full)
        await rig.connections.update { $0.holds = true }
        let sample = Task { await rig.module.sampleConnections() }
        await spinVPN { await rig.connections.held == [1] }
        rig.module.stop()
        await rig.connections.release(1, with: .sample(ConnectionsParser.parse(NettopFixture.text), NettopFixture.identities))
        await sample.value
        #expect(rig.module.connections.rows == nil)
    }
}

@MainActor
struct VPNSpeedHistoryModuleTests {
    @Test func visiblePollsRecordTheSpeed() async {
        let rig = VPNModuleRig()
        rig.module.visibilityChanged(.full)
        for step in 0..<4 {
            await rig.set(incy.id, VPNFixture.connected(), traffic: (UInt64(step) * 1_000, UInt64(step) * 100))
            await rig.poll()
        }
        #expect(rig.module.history.samples.count == 3)
        #expect(rig.module.history.samples.last == VPNSpeedHistory.Sample(time: 104, down: 1_000, up: 100,
                                                                         tunnelDown: 1_000, tunnelUp: 100))
    }

    /// The chart records while hidden too, so it is full when the tab opens.
    @Test func hiddenTimeIsRecordedToo() async {
        let rig = VPNModuleRig()
        for step in 0..<4 {
            await rig.set(incy.id, VPNFixture.connected(), traffic: (UInt64(step) * 1_000, UInt64(step) * 100))
            await rig.poll()
        }
        #expect(rig.module.history.samples.count == 3)
        #expect(rig.module.history.samples.last?.tunnelDown == 1_000)
    }
}

struct VPNSpeedHistoryTests {
    static func filled(_ values: [(TimeInterval, Double, Double)]) -> VPNSpeedHistory {
        var history = VPNSpeedHistory()
        for (time, down, up) in values { history.record(VPNSpeed(down: down, up: up), at: time) }
        return history
    }

    @Test func keepsTheLastTwoMinutes() {
        var history = VPNSpeedHistory()
        for second in 0...200 { history.record(VPNSpeed(down: 1, up: 1), at: TimeInterval(second)) }
        #expect(history.samples.first?.time == 80)
        #expect(history.samples.count == 121)
    }

    @Test func aSampleMissingADirectionIsSkipped() {
        var history = VPNSpeedHistory()
        history.record(VPNSpeed(down: nil, up: 5), at: 1)
        #expect(history.samples.isEmpty)
    }

    @Test func peakAndAveragesOverTheWindow() {
        let history = Self.filled([(1, 100, 10), (2, 300, 50), (3, 200, 30)])
        #expect(history.peak == 300)
        #expect(history.averageDown == 200)
        #expect(history.averageUp == 30)
        #expect(VPNSpeedHistory().peak == nil)
        #expect(VPNSpeedHistory().averageDown == nil)
    }

    @Test func anUploadPeakCountsToo() {
        #expect(Self.filled([(1, 10, 900)]).peak == 900)
    }
}

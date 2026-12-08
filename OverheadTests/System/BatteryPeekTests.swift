import AppKit
import Foundation
import Testing
@testable import Overhead

/// Battery peeks only at 20, 15, 10 and 5% on battery, through the real host
/// and panel controller, so the shell's own live-appearance peek is counted too.
@MainActor
struct BatteryPeekTests {
    @MainActor final class Rig {
        var now: TimeInterval = 0
        let scheduler = SchedulerSpy()
        var controller: PanelController!
        var module: SystemModule!
        var host: ModuleHost!
        var peeks: [String] = []
        var screens: [ScreenSnapshot] = []

        init() {
            let air = ScreenSnapshot(
                frame: CGRect(x: 0, y: 0, width: 1470, height: 956), safeAreaTop: 32,
                auxiliaryTopLeft: CGRect(x: 0, y: 924, width: 645.5, height: 32),
                auxiliaryTopRight: CGRect(x: 824.5, y: 924, width: 645.5, height: 32)
            )
            screens = [air]
            controller = PanelController(
                panelHeight: 500, screens: { [unowned self] in screens }, clock: { [unowned self] in now },
                mouseLocation: { CGPoint(x: 10, y: 10) }, scheduler: scheduler, makePanel: { PanelSpy() }
            )
            controller.screensChanged()
            module = SystemModule(readers: FakeReaders.make(log: ReadLog()), runsSampler: false)
            host = ModuleHost([module], controller: controller, clock: { [unowned self] in now })
        }

        /// One reading a minute later; every peek the shell shows is recorded, then it closes.
        func battery(_ percent: Int, onAC: Bool = false) {
            now += 60
            var snapshot = StatsSnapshot()
            snapshot.time = now
            snapshot.battery = BatteryRaw(percent: percent, isCharging: onAC, onAC: onAC)
            module.apply(snapshot)
            drain()
        }

        /// Records what is peeking and lets every timer run, so queued peeks show too.
        func drain() {
            for _ in 0..<20 {
                if case .peek(let item) = controller.shell.state { peeks.append(item.text) }
                now += 30
                scheduler.fire(until: now)
                if controller.shell.state == .closed { break }
            }
        }

        func takePeeks() -> [String] {
            defer { peeks = [] }
            return peeks
        }
    }

    @Test func aDischargePeeksOnlyAtTheFixedLevels() {
        let rig = Rig()
        rig.battery(21)
        #expect(rig.takePeeks().isEmpty)
        rig.battery(20)
        #expect(rig.takePeeks() == ["Battery at 20%"])
        for percent in (16...19).reversed() {
            rig.battery(percent)
        }
        #expect(rig.takePeeks().isEmpty)
        rig.battery(15)
        #expect(rig.takePeeks() == ["Battery at 15%"])
        for percent in (11...14).reversed() { rig.battery(percent) }
        #expect(rig.takePeeks().isEmpty)
        rig.battery(10)
        #expect(rig.takePeeks() == ["Battery at 10%"])
        for percent in (6...9).reversed() { rig.battery(percent) }
        #expect(rig.takePeeks().isEmpty)
        rig.battery(5)
        #expect(rig.takePeeks() == ["Plug in the charger now"])
        for percent in (1...4).reversed() { rig.battery(percent) }
        #expect(rig.takePeeks().isEmpty)
        // The shoulder keeps showing the live percentage.
        #expect(rig.controller.shoulderContent[.systemAlert]?.trail == .value("1%"))
    }

    @Test func aSkippedLevelAnnouncesOnlyTheLowestReached() {
        let rig = Rig()
        rig.battery(16)
        #expect(rig.takePeeks() == ["Battery at 20%"])
        rig.battery(9)
        #expect(rig.takePeeks() == ["Battery at 10%"])
        rig.battery(8)
        #expect(rig.takePeeks().isEmpty)
    }

    @Test func pluggingInResetsAndUnpluggingBelowALevelWaitsForTheNextOne() {
        let rig = Rig()
        rig.battery(20)
        #expect(rig.takePeeks() == ["Battery at 20%"])
        rig.battery(18, onAC: true)
        rig.battery(18)
        rig.battery(17)
        rig.battery(16)
        #expect(rig.takePeeks().isEmpty)
        rig.battery(15)
        #expect(rig.takePeeks() == ["Battery at 15%"])
    }

    @Test func risingToTwentyFiveResetsTheLevels() {
        let rig = Rig()
        rig.battery(20)
        _ = rig.takePeeks()
        rig.battery(25)
        rig.battery(20)
        #expect(rig.takePeeks() == ["Battery at 20%"])
    }

    @Test func theAlertLeavingAndReturningDoesNotPeekAgain() {
        let rig = Rig()
        rig.battery(20)
        _ = rig.takePeeks()
        rig.battery(19)
        #expect(rig.controller.live.shoulders == .single(.systemAlert))
        _ = rig.takePeeks()
        // The notch screen goes away (display asleep) and comes back: the layout starts empty,
        // so the alert's live item appears in it again.
        let shown = rig.screens
        rig.screens = []
        rig.controller.screensChanged()
        rig.screens = shown
        rig.controller.screensChanged()
        rig.drain()
        #expect(rig.controller.live.shoulders == .single(.systemAlert))
        #expect(rig.takePeeks().isEmpty)
    }

    @Test func otherAlertsStillPeekThroughTheShell() {
        let rig = Rig()
        rig.now += 5
        var snapshot = StatsSnapshot()
        snapshot.time = rig.now
        snapshot.thermal = .serious
        rig.module.apply(snapshot)
        rig.drain()
        #expect(rig.takePeeks() == ["Mac is running hot"])
    }

    @Test func plugginInResetsSoALevelPeeksAgainInTheNextDischarge() {
        let rig = Rig()
        rig.battery(20)
        rig.battery(15)
        rig.battery(14)
        #expect(rig.takePeeks() == ["Battery at 20%", "Battery at 15%"])
        rig.battery(16, onAC: true)
        rig.battery(18, onAC: true)
        rig.battery(18)
        rig.battery(16)
        #expect(rig.takePeeks().isEmpty)
        rig.battery(15)
        #expect(rig.takePeeks() == ["Battery at 15%"])
    }

    @Test func theFirstReadingAfterUnplugCanCrossALevel() {
        let rig = Rig()
        rig.battery(16, onAC: true)
        rig.battery(15)
        #expect(rig.takePeeks() == ["Battery at 15%"])
    }

    @Test func aQueuedBatteryPeekIsWithdrawnWhenPluggedIn() {
        let rig = Rig()
        rig.battery(6)
        _ = rig.takePeeks()
        rig.controller.holdOpen(true)
        rig.battery(5)
        rig.battery(5, onAC: true)
        rig.controller.holdOpen(false)
        rig.controller.pointer(in: [])
        rig.now += 60
        rig.scheduler.fire(until: rig.now)
        rig.drain()
        #expect(rig.takePeeks().isEmpty)
    }

    @Test func anotherAlertPeeksOnceAfterTheBatteryAlertCleared() {
        let rig = Rig()
        rig.battery(19)
        rig.battery(19, onAC: true)
        _ = rig.takePeeks()
        rig.now += 5
        var snapshot = StatsSnapshot()
        snapshot.time = rig.now
        snapshot.thermal = .serious
        rig.module.apply(snapshot)
        rig.drain()
        #expect(rig.takePeeks() == ["Mac is running hot"])
    }
}

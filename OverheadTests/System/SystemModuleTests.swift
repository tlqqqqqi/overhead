import AppKit
import Foundation
import Testing
@testable import Overhead

@MainActor
struct SystemModuleAlertTests {
    final class Spy {
        var peeks: [PeekItem] = []
        var changes = 0
        var now: TimeInterval = 0
    }

    private func make() -> (SystemModule, Spy) {
        let spy = Spy()
        let module = SystemModule(readers: FakeReaders.make(log: ReadLog()), runsSampler: false)
        module.attach(ModuleContext(
            now: { spy.now },
            changed: { spy.changes += 1 },
            peek: { spy.peeks.append($0) },
            showSection: { _ in },
            holdOpen: { _, _ in }
        ))
        return (module, spy)
    }

    private func snapshot(at time: TimeInterval, cpu: Double = 0.1, pressure: Int = 1) -> StatsSnapshot {
        var snapshot = StatsSnapshot()
        snapshot.time = time
        snapshot.cpu = CPUStats(cores: [CoreUsage(kind: .performance, load: CoreLoad(user: cpu, system: 0))], loadAverage: [], uptime: 0)
        snapshot.memory = MemoryStats(MemoryRaw(
            totalBytes: 100, pageSize: 1, free: 10, active: 0, inactive: 0, speculative: 0, wired: 20, compressed: 10,
            internal: 50, purgeable: 0, external: 10, pressureLevel: pressure, swapUsedBytes: 0, swapTotalBytes: 0
        ))
        return snapshot
    }

    private func feed(_ module: SystemModule, from start: TimeInterval, through end: TimeInterval, cpu: Double, pressure: Int = 1) {
        var time = start
        while time <= end {
            module.apply(snapshot(at: time, cpu: cpu, pressure: pressure))
            time += 10
        }
    }

    @Test func nothingIsLiveWhileTheMacIsCalm() {
        let (module, _) = make()
        feed(module, from: 0, through: 600, cpu: 0.3)
        #expect(module.liveItems.isEmpty)
    }

    @Test func sustainedHighCPUPutsOneAlertInTheNotchWithItsPeek() throws {
        let (module, spy) = make()
        feed(module, from: 0, through: 170, cpu: 0.95)
        #expect(module.liveItems.isEmpty)
        let before = spy.changes
        module.apply(snapshot(at: 180, cpu: 0.95))
        let item = try #require(module.liveItems.first)
        #expect(module.liveItems.count == 1)
        #expect(item.feature.kind == .systemAlert)
        #expect(item.shoulder.alertDot)
        #expect(item.shoulder.oneSided)
        #expect(item.shoulder.trail == .value("95%"))
        #expect(item.peek?.text == "CPU above 85% for 3 minutes")
        #expect(item.peek?.symbol == "exclamationmark.triangle.fill")
        #expect(spy.changes > before)
        // The shell peeks a newly live urgent item itself; the module adds no second peek.
        #expect(spy.peeks.isEmpty)
    }

    @Test func aSecondAlertWhileOneIsLivePeeksOnceOnItsOwn() {
        let (module, spy) = make()
        feed(module, from: 0, through: 180, cpu: 0.95)
        feed(module, from: 190, through: 600, cpu: 0.95, pressure: 2)
        #expect(spy.peeks.count == 1)
        #expect(spy.peeks.first?.key == "system.memory")
        #expect(spy.peeks.first?.text == "Memory pressure is high")
        #expect(module.liveItems.count == 1)
    }

    @Test func theAlertLeavesTheNotchOnceItClears() {
        let (module, _) = make()
        feed(module, from: 0, through: 180, cpu: 0.95)
        feed(module, from: 190, through: 250, cpu: 0.2)
        #expect(module.liveItems.isEmpty)
    }

    @Test func criticalStatesAreRedAndWarningsOrange() {
        var snapshot = StatsSnapshot()
        snapshot.thermal = .critical
        #expect(SystemAlertPresenter.isCritical(.thermal, snapshot))
        snapshot.thermal = .serious
        #expect(!SystemAlertPresenter.isCritical(.thermal, snapshot))
        snapshot.battery = BatteryRaw(percent: 8, isCharging: false, onAC: false)
        #expect(SystemAlertPresenter.isCritical(.battery, snapshot))
        #expect(SystemAlertPresenter.peek(for: .battery, snapshot).text == "Battery at 8%")
    }

    @Test func everySymbolTheAlertsUseExists() {
        var snapshot = StatsSnapshot()
        snapshot.battery = BatteryRaw(percent: 8, isCharging: false, onAC: false)
        for alert in SystemAlert.allCases {
            guard case let .symbol(name) = SystemAlertPresenter.shoulder(for: alert, snapshot).lead else {
                Issue.record("\(alert) has no symbol lead")
                continue
            }
            #expect(NSImage(systemSymbolName: name, accessibilityDescription: nil) != nil, "\(name)")
        }
    }
}

/// The module inside the real host and panel controller: the alert reaches the shoulders and
/// the shell peeks it.
@MainActor
struct SystemModuleShellTests {
    @Test func aRaisedAlertTakesTheShouldersAndPeeksThroughTheShell() {
        var now: TimeInterval = 0
        let air = ScreenSnapshot(
            frame: CGRect(x: 0, y: 0, width: 1470, height: 956), safeAreaTop: 32,
            auxiliaryTopLeft: CGRect(x: 0, y: 924, width: 645.5, height: 32),
            auxiliaryTopRight: CGRect(x: 824.5, y: 924, width: 645.5, height: 32)
        )
        let controller = PanelController(
            panelHeight: 500, screens: { [air] }, clock: { now },
            mouseLocation: { CGPoint(x: 10, y: 10) }, scheduler: SchedulerSpy(), makePanel: { PanelSpy() }
        )
        controller.screensChanged()
        let module = SystemModule(readers: FakeReaders.make(log: ReadLog()), runsSampler: false)
        let host = ModuleHost([module], controller: controller, clock: { now })
        var snapshot = StatsSnapshot()
        snapshot.thermal = .serious
        now = 5
        snapshot.time = now
        module.apply(snapshot)
        #expect(controller.live.shoulders == .single(.systemAlert))
        #expect(controller.shoulderContent[.systemAlert]?.alertDot == true)
        #expect(controller.shell.state == .peek(PeekItem(
            key: "live.systemAlert", text: "Mac is running hot", symbol: "exclamationmark.triangle.fill", tint: .orange,
            notice: "system.alert.peek"
        )))
        _ = host
    }
}

@MainActor
struct SystemHomeWidgetTests {
    @Test func theHomeWidgetIsTwoNarrowTilesWide() {
        let module = SystemModule(readers: FakeReaders.make(log: ReadLog()), runsSampler: false)
        let widget = module.widgets.first
        #expect(module.widgets.count == 1)
        #expect(widget?.id == "system")
        #expect((150...170).contains(widget?.width ?? 0))
    }
}

@MainActor
struct SystemRangeTests {
    @Test func theDetailGraphsFollowTheChosenRange() {
        let module = SystemModule(readers: FakeReaders.make(log: ReadLog()), runsSampler: false)
        var snapshot = StatsSnapshot()
        snapshot.history = [.cpu: [0.5]]
        snapshot.historyCounts = [.cpu: 1]
        module.apply(snapshot)
        #expect(module.graphData.capacity == 120)
        #expect(module.graphData.count(.cpu) == 1)
        module.range = .hour
        #expect(module.graphData.capacity == 360)
        #expect(module.graphData.counts == nil)
        #expect(module.graphData.title == "Last hour")
        module.range = .day
        #expect(module.graphData.capacity == 288)
        module.range = nil
        #expect(module.graphData.values(.cpu) == [0.5])
    }
}

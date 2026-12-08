import CoreGraphics
import Foundation
import SwiftUI
import Testing
@testable import Overhead

@MainActor
private final class OwedTicker: TimerTicking {
    private(set) var action: (@MainActor () -> Void)?
    private(set) var starts = 0
    var isRunning: Bool { action != nil }
    func start(_ action: @escaping @MainActor () -> Void) {
        starts += 1
        self.action = action
    }
    func stop() { action = nil }
    func fire() { action?() }
}

@MainActor
private final class OwedAlarm: TimerSoundPlaying {
    private(set) var starts = 0
    func startAlarm() { starts += 1 }
    func stopAlarm() {}
}

/// Calendar, asking for countdowns.
@MainActor
private final class Asker: NotchModule, TimerFinishReceiving {
    let id = "calendar"
    var section: ModuleSection? = ModuleSection(id: .calendar, title: "Calendar", symbol: "calendar") { AnyView(EmptyView()) }
    private(set) var context: ModuleContext?
    private(set) var finished: [String] = []
    func attach(_ context: ModuleContext) { self.context = context }
    func timerFinished(originID: String) { finished.append(originID) }
}

/// Owed work survives "Not in use": a running countdown, the
/// alarm and a `startTimer` request from another module; an approval with its notice off is
/// answered "no decision" so the agent's own prompt takes over.
@MainActor
struct OwedWorkTests {
    private final class Clock { var now = Date(timeIntervalSince1970: 2_000_000) }
    private static var hosts: [ModuleHost] = []

    private struct Rig {
        let controller: PanelController
        let settings: SettingsStore
        let timer: TimerModule
        let asker: Asker
        let ticker: OwedTicker
        let alarm: OwedAlarm
        let clock: Clock
    }

    private func controller(clock: @escaping () -> TimeInterval) -> PanelController {
        let air = ScreenSnapshot(
            frame: CGRect(x: 0, y: 0, width: 1470, height: 956), safeAreaTop: 32,
            auxiliaryTopLeft: CGRect(x: 0, y: 924, width: 645.5, height: 32),
            auxiliaryTopRight: CGRect(x: 824.5, y: 924, width: 645.5, height: 32)
        )
        let controller = PanelController(
            panelHeight: 500, screens: { [air] }, clock: clock, mouseLocation: { CGPoint(x: 10, y: 10) },
            scheduler: SchedulerSpy(), makePanel: { PanelSpy() }
        )
        controller.screensChanged()
        return controller
    }

    private func rig(_ backend: InMemorySettingsBackend = InMemorySettingsBackend(), timerUnused: Bool) -> Rig {
        let settings = SettingsStore(backend: backend)
        if timerUnused { setTimer(used: false, settings) }
        let clock = Clock()
        let ticker = OwedTicker()
        let alarm = OwedAlarm()
        let timer = TimerModule(
            defaults: UserDefaults(suiteName: "overhead.tests.owed.\(UUID().uuidString)")!,
            wallClock: { clock.now }, ticker: ticker, sound: alarm
        )
        let asker = Asker()
        let controller = controller { clock.now.timeIntervalSince1970 }
        Self.hosts.append(ModuleHost([asker, timer], controller: controller, settings: settings,
                                     clock: { clock.now.timeIntervalSince1970 }))
        return Rig(controller: controller, settings: settings, timer: timer, asker: asker, ticker: ticker, alarm: alarm, clock: clock)
    }

    private func setTimer(used: Bool, _ settings: SettingsStore) {
        settings.setTab(.timer, hidden: !used)
        settings.setWidget("timer", hidden: !used)
        for notice in [TimerModule.liveNotice, TimerModule.finishedNotice] { settings.setNotice(notice.id, on: used) }
    }

    private func finish(_ rig: Rig) {
        rig.clock.now += 26 * 60
        rig.ticker.fire()
    }

    // MARK: Timer

    @Test func launchedNotInUseTheTimerStillRunsACountdownForCalendar() {
        let rig = rig(timerUnused: true)
        #expect(rig.asker.context?.startTimer(minutes: 25, label: "Send notes", originID: "task-1") == .started)
        #expect(rig.ticker.isRunning)
        #expect(rig.controller.live == .empty)
        finish(rig)
        #expect(rig.asker.finished == ["task-1"])
        #expect(rig.alarm.starts == 1)
        #expect(rig.controller.shell.state == .closed)
    }

    @Test func disablingMidCountdownLetsItFinishAndRing() {
        let rig = rig(timerUnused: false)
        _ = rig.asker.context?.startTimer(minutes: 25, label: "Send notes", originID: "task-1")
        #expect(rig.controller.live.kind(in: .left) == .timer)
        setTimer(used: false, rig.settings)
        #expect(rig.controller.live == .empty)
        #expect(rig.ticker.isRunning)
        finish(rig)
        #expect(rig.asker.finished == ["task-1"])
        #expect(rig.alarm.starts == 1)
    }

    @Test func reEnablingDoesNotDuplicateTheFinish() {
        let rig = rig(timerUnused: false)
        _ = rig.asker.context?.startTimer(minutes: 25, label: "Send notes", originID: "task-1")
        setTimer(used: false, rig.settings)
        setTimer(used: true, rig.settings)
        setTimer(used: false, rig.settings)
        setTimer(used: true, rig.settings)
        #expect(rig.ticker.starts == 1)
        finish(rig)
        #expect(rig.asker.finished == ["task-1"])
        #expect(rig.alarm.starts == 1)
        if case .peek(let peek) = rig.controller.shell.state {
            #expect(peek.notice == TimerModule.finishedNotice.id)
        } else {
            Issue.record("the finish peeks once the Timer is in use again")
        }
    }

    @Test func theSoundSwitchMovesIntoSettingsAndAStoredOffSurvives() {
        let backend = InMemorySettingsBackend()
        backend.set(false, forKey: "module.timer.sound")
        let rig = rig(backend, timerUnused: false)
        #expect(rig.timer.soundOn == false)
        #expect(rig.settings.bool(TimerModule.soundKey) == false)
        rig.timer.soundOn = true
        #expect(rig.settings.bool(TimerModule.soundKey) == true)
        rig.settings.set(TimerModule.soundKey, .bool(false))
        #expect(rig.timer.soundOn == false)
    }

    // MARK: Agents

    private func agents(_ settings: SettingsStore) -> (AgentsModule, AgentFakeServer, PanelController) {
        let server = AgentFakeServer()
        let module = AgentsModule(server: server, isAlive: { _ in true }, usage: AgentFakeUsageSource())
        let controller = controller { 0 }
        Self.hosts.append(ModuleHost([module], controller: controller, settings: settings, clock: { 0 }))
        return (module, server, controller)
    }

    @Test func launchedWithApprovalsOffARequestIsAnsweredNoDecision() {
        let settings = SettingsStore(backend: InMemorySettingsBackend())
        settings.setNotice(AgentsModule.approvalNotice.id, on: false)
        let (module, server, controller) = agents(settings)
        server.send(agentPermission("r1"))
        #expect(server.dismissed == ["r1"])
        #expect(module.sessions.approvals.isEmpty)
        #expect(controller.live == .empty)
        #expect(controller.shell.state == .closed)
    }

    @Test func switchingApprovalsOffMidRequestHandsItToTheTerminal() {
        let settings = SettingsStore(backend: InMemorySettingsBackend())
        let (module, server, controller) = agents(settings)
        server.send(agentPermission("r1"))
        #expect(controller.live.kind(in: .left) == .agentApproval)
        settings.setNotice(AgentsModule.approvalNotice.id, on: false)
        #expect(server.dismissed == ["r1"])
        #expect(module.sessions.approvals.isEmpty)
        #expect(controller.live == .empty)
    }

    @Test func reEnablingApprovalsTakesNewRequestsWithoutDuplicates() {
        let settings = SettingsStore(backend: InMemorySettingsBackend())
        let (module, server, controller) = agents(settings)
        settings.setNotice(AgentsModule.approvalNotice.id, on: false)
        settings.setNotice(AgentsModule.approvalNotice.id, on: true)
        settings.setNotice(AgentsModule.approvalNotice.id, on: false)
        settings.setNotice(AgentsModule.approvalNotice.id, on: true)
        server.send(agentPermission("r2"))
        #expect(server.dismissed.isEmpty)
        #expect(module.sessions.approvals.map(\.id) == ["r2"])
        #expect(controller.live.kind(in: .left) == .agentApproval)
    }

    @Test func theCodexPathMovesIntoSettings() {
        let backend = InMemorySettingsBackend()
        backend.set("/opt/tools/codex", forKey: "module.agents.codexPath")
        let settings = SettingsStore(backend: backend)
        _ = agents(settings)
        #expect(settings.string(AgentsModule.codexPathKey) == "/opt/tools/codex")
    }
}

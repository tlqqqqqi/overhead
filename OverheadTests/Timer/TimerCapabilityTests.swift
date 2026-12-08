import Foundation
import Testing
@testable import Overhead

@MainActor
private final class Beat: TimerTicking {
    private(set) var action: (@MainActor () -> Void)?
    func start(_ action: @escaping @MainActor () -> Void) { self.action = action }
    func stop() { action = nil }
    func fire() { action?() }
}

@MainActor
private final class Bell: TimerSoundPlaying {
    func startAlarm() {}
    func stopAlarm() {}
}

/// The Timer as another module's countdown: started with a label and an
/// origin, refused while busy, the origin saved with the countdown and reported at the finish.
@MainActor
struct TimerCapabilityTests {
    private final class Clock { var now = Date(timeIntervalSince1970: 2_000_000) }
    private final class Log {
        var peeks: [PeekItem] = []
        var finished: [TimerOrigin] = []
    }

    private static let origin = TimerOrigin(moduleID: "calendar", sectionID: "calendar", id: "task-1")

    private struct Rig {
        let module: TimerModule
        let beat: Beat
        let clock: Clock
        let log: Log
        let defaults: UserDefaults
    }

    private func make(defaults: UserDefaults? = nil, clock: Clock = Clock()) -> Rig {
        let defaults = defaults ?? UserDefaults(suiteName: "overhead.tests.timer.\(UUID().uuidString)")!
        let beat = Beat()
        let log = Log()
        let module = TimerModule(defaults: defaults, wallClock: { clock.now }, ticker: beat, sound: Bell())
        module.attach(ModuleContext(
            now: { clock.now.timeIntervalSince1970 },
            changed: {},
            peek: { log.peeks.append($0) },
            showSection: { _ in },
            holdOpen: { _, _ in },
            timerFinished: { log.finished.append($0) }
        ))
        return Rig(module: module, beat: beat, clock: clock, log: log, defaults: defaults)
    }

    @Test func aStartRunsTheTimerForThatLongWithTheLabel() throws {
        let rig = make()
        #expect(rig.module.startTimer(minutes: 15, label: "Send notes", origin: Self.origin) == .started)
        #expect(rig.module.timer.state == .running(endsAt: rig.clock.now + 900))
        #expect(rig.module.label == "Send notes")
        #expect(rig.module.origin == Self.origin)
        // The shoulder shows the label first, then the time.
        #expect(rig.module.liveItems.first?.shoulder.trail == .value("Send notes"))
        rig.clock.now += 5
        rig.beat.fire()
        #expect(rig.module.liveItems.first?.shoulder.trail == .value("14:55"))
    }

    @Test func aLongLabelIsShortenedOnTheShoulder() {
        #expect(TimerModule.shoulderLabel("Prepare the quarterly report") == "Prepare t…")
        #expect(TimerModule.shoulderLabel("Short") == "Short")
    }

    @Test func refusedWhileATimerRuns() {
        let rig = make()
        rig.module.setMinutes(10)
        rig.module.start()
        let state = rig.module.timer.state
        #expect(rig.module.startTimer(minutes: 15, label: "Send notes", origin: Self.origin) == .busy)
        #expect(rig.module.timer.state == state)
        #expect(rig.module.label == nil)
    }

    @Test func refusedWhilePausedOrWhileTheStopwatchRuns() {
        let rig = make()
        rig.module.start()
        rig.module.pause()
        #expect(rig.module.startTimer(minutes: 15, label: "A", origin: Self.origin) == .busy)
        rig.module.startStopwatch()
        #expect(rig.module.startTimer(minutes: 15, label: "A", origin: Self.origin) == .busy)
        #expect(rig.module.mode == .stopwatch)
    }

    @Test func refusedWhileTheAlarmRings() {
        let rig = make()
        rig.module.setMinutes(1)
        rig.module.start()
        rig.clock.now += 60
        rig.beat.fire()
        #expect(rig.module.isRinging)
        #expect(rig.module.startTimer(minutes: 15, label: "A", origin: Self.origin) == .busy)
        #expect(rig.module.isRinging)
    }

    @Test func theOriginIsSavedWithTheCountdownAcrossARelaunch() {
        let first = make()
        _ = first.module.startTimer(minutes: 15, label: "Send notes", origin: Self.origin)
        let again = make(defaults: first.defaults, clock: first.clock)
        #expect(again.module.label == "Send notes")
        #expect(again.module.origin == Self.origin)
        #expect(again.module.isRunning)
    }

    @Test func resetAndReplacementClearTheOrigin() {
        let rig = make()
        _ = rig.module.startTimer(minutes: 15, label: "Send notes", origin: Self.origin)
        rig.module.reset()
        #expect(rig.module.origin == nil)
        #expect(rig.module.label == nil)

        _ = rig.module.startTimer(minutes: 15, label: "Send notes", origin: Self.origin)
        rig.module.setMinutes(30)
        #expect(rig.module.origin == nil)
        #expect(rig.module.label == nil)

        rig.module.reset()
        _ = rig.module.startTimer(minutes: 15, label: "Send notes", origin: Self.origin)
        rig.module.startStopwatch()
        #expect(rig.module.origin == nil)
        // Cleared in storage too.
        #expect(make(defaults: rig.defaults, clock: rig.clock).module.origin == nil)
    }

    @Test func theFinishPeekCarriesTheLabelOpensTheOriginAndReportsIt() throws {
        let rig = make()
        _ = rig.module.startTimer(minutes: 5, label: "Send notes", origin: Self.origin)
        rig.clock.now += 300
        rig.beat.fire()
        let peek = try #require(rig.log.peeks.last)
        #expect(peek.key == TimerModule.finishedPeek.key)
        #expect(peek.text == "Send notes finished")
        #expect(peek.section == .calendar)
        #expect(rig.log.finished == [Self.origin])
        #expect(rig.module.origin == nil)
        #expect(rig.module.label == nil)
    }

    @Test func aPlainTimerStillFinishesAsBefore() {
        let rig = make()
        rig.module.setMinutes(1)
        rig.module.start()
        rig.clock.now += 60
        rig.beat.fire()
        #expect(rig.log.peeks == [TimerModule.finishedPeek])
        #expect(rig.log.finished.isEmpty)
    }

    @Test func aLabelledTimerThatEndedWhileQuitIsReportedOnRelaunch() throws {
        let first = make()
        _ = first.module.startTimer(minutes: 5, label: "Send notes", origin: Self.origin)
        first.clock.now += 3600
        let again = make(defaults: first.defaults, clock: first.clock)
        let peek = try #require(again.log.peeks.last)
        #expect(peek.text.hasPrefix("Send notes ended at"))
        #expect(peek.section == .calendar)
        #expect(again.log.finished == [Self.origin])
        #expect(again.module.origin == nil)
    }
}

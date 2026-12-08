import Foundation
import SwiftUI
import Testing
@testable import Overhead

@MainActor
private final class FakeTicker: TimerTicking {
    private(set) var action: (@MainActor () -> Void)?
    var isRunning: Bool { action != nil }
    func start(_ action: @escaping @MainActor () -> Void) { self.action = action }
    func stop() { action = nil }
    func fire() { action?() }
}

@MainActor
private final class FakeAlarm: TimerSoundPlaying {
    private(set) var starts = 0
    private(set) var stops = 0
    var isRinging: Bool { starts > stops }
    func startAlarm() { starts += 1 }
    func stopAlarm() { if isRinging { stops += 1 } }
}

@MainActor
struct TimerModuleTests {
    private final class Clock { var now = Date(timeIntervalSince1970: 2_000_000) }
    private final class Log { var peeks: [PeekItem] = []; var changes = 0 }

    private func make(defaults: UserDefaults? = nil, clock: Clock = Clock()) -> (TimerModule, FakeTicker, FakeAlarm, Clock, UserDefaults, Log) {
        let defaults = defaults ?? UserDefaults(suiteName: "overhead.tests.timer.\(UUID().uuidString)")!
        let ticker = FakeTicker()
        let alarm = FakeAlarm()
        let log = Log()
        let module = TimerModule(defaults: defaults, wallClock: { clock.now }, ticker: ticker, sound: alarm)
        module.attach(ModuleContext(
            now: { clock.now.timeIntervalSince1970 },
            settings: SettingsStore(backend: defaults),
            changed: { log.changes += 1 },
            peek: { log.peeks.append($0) },
            showSection: { _ in },
            holdOpen: { _, _ in }
        ))
        return (module, ticker, alarm, clock, defaults, log)
    }

    // MARK: Live items

    @Test func idleShowsNothingInTheNotch() {
        let (module, ticker, _, _, _, _) = make()
        #expect(module.liveItems.isEmpty)
        #expect(!ticker.isRunning)
    }

    @Test func aRunningTimerShowsTheRemainingFractionAndTimeWithAPauseAction() throws {
        let (module, ticker, _, clock, _, _) = make()
        module.setMinutes(10)
        module.start()
        clock.now += 150
        ticker.fire()
        let item = try #require(module.liveItems.first)
        #expect(item.feature == LiveFeature(kind: .timer, pausedSince: nil))
        #expect(item.shoulder.lead == .ring(progress: 0.75))
        #expect(item.shoulder.trail == .value("7:30"))
        #expect(item.shoulder.tint == Palette.timer)
        #expect(item.peek == nil)
        #expect(item.action?.symbol == "pause.fill")
        #expect(ticker.isRunning)
    }

    @Test func theHoverActionPausesAndResumes() throws {
        let (module, ticker, _, clock, _, _) = make()
        module.setMinutes(10)
        module.start()
        clock.now += 30
        module.liveItems.first?.action?.perform()
        #expect(module.timer.state == .paused(remaining: 570))
        #expect(!ticker.isRunning)
        let paused = try #require(module.liveItems.first)
        #expect(paused.shoulder.trail == .value("9:30"))
        #expect(paused.shoulder.tint == .secondary)
        #expect(paused.action?.symbol == "play.fill")
        paused.action?.perform()
        #expect(module.timer.state == .running(endsAt: clock.now + 570))
        #expect(ticker.isRunning)
    }

    @Test func longTimesShowHours() {
        let (module, _, _, _, _, _) = make()
        module.setMinutes(120)
        module.start()
        #expect(module.liveItems.first?.shoulder.trail == .value("2:00:00"))
    }

    @Test func aStopwatchRingFillsOncePerMinuteAndShowsTheElapsedTime() throws {
        let (module, ticker, _, clock, _, _) = make()
        module.startStopwatch()
        clock.now += 65
        ticker.fire()
        let item = try #require(module.liveItems.first)
        #expect(module.mode == .stopwatch)
        // 65 s is 5 s into the second minute: the ring restarted and is 5/60 full.
        #expect(item.shoulder.lead == .ring(progress: 5.0 / 60))
        #expect(item.shoulder.trail == .value("1:05"))
        item.action?.perform()
        #expect(module.stopwatch.state == .paused(elapsed: 65))
        #expect(!ticker.isRunning)
    }

    @Test func aStopwatchShowsZeroAtStartAndCountsWholeSecondsDown() {
        let (module, ticker, _, clock, _, _) = make()
        module.startStopwatch()
        #expect(module.liveItems.first?.shoulder.trail == .value("0:00"))
        // The real ticker fires a hair after each second; elapsed 1.02 s is still "0:01".
        clock.now += 1.02
        ticker.fire()
        #expect(module.liveItems.first?.shoulder.trail == .value("0:01"))
        clock.now += 0.97
        ticker.fire()
        #expect(module.liveItems.first?.shoulder.trail == .value("0:01"))
    }

    @Test func aStopwatchRingIsEmptyOnEachWholeMinute() {
        let (module, ticker, _, clock, _, _) = make()
        module.startStopwatch()
        #expect(module.liveItems.first?.shoulder.lead == .ring(progress: 0))
        clock.now += 30
        ticker.fire()
        #expect(module.liveItems.first?.shoulder.lead == .ring(progress: 0.5))
        clock.now += 30
        ticker.fire()
        #expect(module.liveItems.first?.shoulder.lead == .ring(progress: 0))
    }

    // MARK: One mode at a time

    @Test func startingTheStopwatchStopsTheTimerAndBack() {
        let (module, _, _, _, _, _) = make()
        module.start()
        module.startStopwatch()
        #expect(module.timer.state == .idle)
        #expect(module.liveItems.count == 1)
        module.close()
        #expect(module.stopwatch.state == .idle)
        #expect(module.mode == .timer)
        #expect(module.liveItems.isEmpty)
    }

    @Test func closeStopsARunningTimer() {
        let (module, ticker, _, _, _, _) = make()
        module.start()
        module.close()
        #expect(module.timer.state == .idle)
        #expect(!ticker.isRunning)
    }

    // MARK: Finish and alarm

    @Test func finishingPeeksOnceRingsAndReturnsToTheLength() throws {
        let (module, ticker, alarm, clock, _, log) = make()
        module.setMinutes(1)
        module.start()
        clock.now += 60
        ticker.fire()
        ticker.fire()
        #expect(log.peeks == [TimerModule.finishedPeek])
        #expect(alarm.starts == 1)
        #expect(alarm.isRinging)
        #expect(module.isRinging)
        #expect(module.timer.state == .idle)
        #expect(module.timer.minutes == 1)
        let item = try #require(module.liveItems.first)
        #expect(item.action?.symbol == "bell.slash.fill")
    }

    @Test func theShoulderActionStopsTheAlarm() {
        let (module, ticker, alarm, clock, _, _) = make()
        module.start()
        clock.now += 10_000
        ticker.fire()
        module.liveItems.first?.action?.perform()
        #expect(!alarm.isRinging)
        #expect(!module.isRinging)
        #expect(module.liveItems.isEmpty)
        #expect(!ticker.isRunning)
    }

    @Test func theAlarmStopsByItselfAfterTheLimit() {
        let (module, ticker, alarm, clock, _, _) = make()
        module.setMinutes(1)
        module.start()
        clock.now += 60
        ticker.fire()
        clock.now += TimerModule.alarmLimit - 1
        ticker.fire()
        #expect(alarm.isRinging)
        clock.now += 1
        ticker.fire()
        #expect(!alarm.isRinging)
        #expect(!module.isRinging)
        #expect(!ticker.isRunning)
    }

    @Test func soundOffFinishesSilently() {
        let (module, ticker, alarm, clock, _, log) = make()
        module.soundOn = false
        module.start()
        clock.now += 10_000
        ticker.fire()
        #expect(alarm.starts == 0)
        #expect(!module.isRinging)
        #expect(log.peeks.count == 1)
        #expect(module.liveItems.isEmpty)
    }

    @Test func startingAgainStopsTheAlarm() {
        let (module, ticker, alarm, clock, _, _) = make()
        module.start()
        clock.now += 10_000
        ticker.fire()
        module.start()
        #expect(!alarm.isRinging)
        #expect(module.timer.state != .idle)
    }

    @Test func stateChangesTellTheShell() {
        let (module, ticker, _, _, _, log) = make()
        module.start()
        let afterStart = log.changes
        #expect(afterStart > 0)
        ticker.fire()
        #expect(log.changes > afterStart)
    }

    // MARK: Restart

    @Test func aRunningTimerSurvivesARestart() {
        let (module, _, _, clock, defaults, _) = make()
        module.setMinutes(10)
        module.soundOn = false
        module.start()
        clock.now += 120
        let (restored, ticker, _, _, _, _) = make(defaults: defaults, clock: clock)
        #expect(restored.timer == module.timer)
        #expect(!restored.soundOn)
        #expect(ticker.isRunning)
        #expect(restored.liveItems.first?.shoulder.trail == .value("8:00"))
    }

    @Test func aRunningStopwatchSurvivesARestart() {
        let (module, _, _, clock, defaults, _) = make()
        module.startStopwatch()
        clock.now += 90
        let (restored, ticker, _, _, _, _) = make(defaults: defaults, clock: clock)
        #expect(restored.mode == .stopwatch)
        #expect(ticker.isRunning)
        #expect(restored.liveItems.first?.shoulder.trail == .value("1:30"))
    }

    @Test func aTimerThatEndedJustBeforeLaunchRingsOnce() {
        let (module, _, _, clock, defaults, _) = make()
        module.setMinutes(1)
        module.start()
        clock.now += 60 + 30
        let (restored, ticker, alarm, _, _, log) = make(defaults: defaults, clock: clock)
        ticker.fire()
        #expect(log.peeks == [TimerModule.finishedPeek])
        #expect(alarm.starts == 1)
        #expect(restored.isRinging)
        #expect(restored.timer.state == .idle)
        let (_, _, again, _, _, _) = make(defaults: defaults, clock: clock)
        #expect(again.starts == 0)
    }

    @Test func aTimerThatEndedLongBeforeLaunchPeeksSilentlyWithItsEndTime() {
        let (module, _, _, clock, defaults, _) = make()
        module.setMinutes(1)
        module.start()
        let endsAt = clock.now + 60
        clock.now = endsAt + 600
        let (restored, ticker, alarm, _, _, log) = make(defaults: defaults, clock: clock)
        ticker.fire()
        let time = endsAt.formatted(date: .omitted, time: .shortened)
        #expect(log.peeks.map(\.text) == ["Timer ended at \(time)"])
        #expect(alarm.starts == 0)
        #expect(!restored.isRinging)
        #expect(restored.timer.state == .idle)
        #expect(!ticker.isRunning)
        let (again, _, againAlarm, _, _, againLog) = make(defaults: defaults, clock: clock)
        #expect(again.timer.state == .idle)
        #expect(againAlarm.starts == 0)
        #expect(againLog.peeks.isEmpty)
    }

    @Test func aTimerNotYetEndedKeepsRunningAfterLaunch() {
        let (module, _, _, clock, defaults, _) = make()
        module.setMinutes(10)
        module.start()
        let state = module.timer.state
        clock.now += 300
        let (restored, ticker, alarm, _, _, log) = make(defaults: defaults, clock: clock)
        #expect(restored.timer.state == state)
        #expect(ticker.isRunning)
        #expect(alarm.starts == 0)
        #expect(log.peeks.isEmpty)
    }

    @Test func theLastLengthIsRemembered() {
        let (module, _, _, clock, defaults, _) = make()
        module.setMinutes(45)
        let (restored, _, _, _, _, _) = make(defaults: defaults, clock: clock)
        #expect(restored.timer.minutes == 45)
    }
}

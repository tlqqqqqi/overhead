import Foundation
import Testing
@testable import Overhead

struct CountdownTimerTests {
    private let t0 = Date(timeIntervalSince1970: 1_000_000)

    @Test func startRunsForTheLength() {
        var timer = CountdownTimer(minutes: 10)
        timer.start(now: t0)
        #expect(timer.state == .running(endsAt: t0 + 600))
        #expect(timer.remaining(now: t0 + 60) == 540)
    }

    @Test func pauseKeepsTheRemainingAndResumeContinuesFromIt() {
        var timer = CountdownTimer(minutes: 10)
        timer.start(now: t0)
        timer.pause(now: t0 + 100)
        #expect(timer.state == .paused(remaining: 500))
        #expect(timer.remaining(now: t0 + 9_999) == 500)
        timer.start(now: t0 + 1_000)
        #expect(timer.state == .running(endsAt: t0 + 1_500))
    }

    @Test func resetReturnsToIdleWithTheSameLength() {
        var timer = CountdownTimer(minutes: 10)
        timer.start(now: t0)
        timer.reset()
        #expect(timer.state == .idle)
        #expect(timer.remaining(now: t0 + 50) == 600)
    }

    @Test func finishesExactlyAtTheEndAndOnlyOnce() {
        var timer = CountdownTimer(minutes: 1)
        timer.start(now: t0)
        #expect(timer.tick(now: t0 + 59.9) == false)
        #expect(timer.tick(now: t0 + 60) == true)
        #expect(timer.state == .idle)
        #expect(timer.minutes == 1)
        #expect(timer.tick(now: t0 + 61) == false)
    }

    @Test func aClockJumpPastTheEndFinishesOnce() {
        var timer = CountdownTimer(minutes: 5)
        timer.start(now: t0)
        #expect(timer.tick(now: t0 + 86_400) == true)
        #expect(timer.tick(now: t0 + 86_401) == false)
    }

    @Test func aPausedTimerNeverFinishes() {
        var timer = CountdownTimer(minutes: 1)
        timer.start(now: t0)
        timer.pause(now: t0 + 10)
        #expect(timer.tick(now: t0 + 10_000) == false)
    }

    @Test func changingTheLengthWhileIdleOnlySetsIt() {
        var timer = CountdownTimer(minutes: 10)
        timer.setMinutes(20, now: t0)
        #expect(timer.minutes == 20)
        #expect(timer.state == .idle)
    }

    @Test func changingTheLengthWhileRunningRestartsFromNow() {
        var timer = CountdownTimer(minutes: 10)
        timer.start(now: t0)
        timer.setMinutes(3, now: t0 + 100)
        #expect(timer.state == .running(endsAt: t0 + 100 + 180))
    }

    @Test func changingTheLengthWhilePausedStaysPausedAtTheNewLength() {
        var timer = CountdownTimer(minutes: 10)
        timer.start(now: t0)
        timer.pause(now: t0 + 5)
        timer.setMinutes(4, now: t0 + 6)
        #expect(timer.state == .paused(remaining: 240))
    }

    @Test func restoresAfterRestartByWallClock() throws {
        var timer = CountdownTimer(minutes: 10)
        timer.start(now: t0)
        let data = try JSONEncoder().encode(timer)
        var restored = try JSONDecoder().decode(CountdownTimer.self, from: data)
        #expect(restored == timer)
        #expect(restored.remaining(now: t0 + 300) == 300)
        #expect(restored.tick(now: t0 + 700) == true)
    }

    @Test func minutesAreClampedAndSnapped() {
        #expect(CountdownTimer(minutes: 0).minutes == 1)
        #expect(CountdownTimer(minutes: 500).minutes == 120)
        #expect(CountdownTimer.snap(7.4) == 7)
        #expect(CountdownTimer.snap(7.6) == 8)
        #expect(CountdownTimer.snap(-3) == 1)
        #expect(CountdownTimer.snap(130) == 120)
    }

    @Test func remainingNeverGoesBelowZero() {
        var timer = CountdownTimer(minutes: 1)
        timer.start(now: t0)
        #expect(timer.remaining(now: t0 + 500) == 0)
    }
}

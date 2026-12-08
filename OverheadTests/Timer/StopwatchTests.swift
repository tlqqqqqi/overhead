import Foundation
import Testing
@testable import Overhead

struct StopwatchTests {
    private let t0 = Date(timeIntervalSince1970: 1_000_000)

    @Test func countsUpFromTheStart() {
        var watch = Stopwatch()
        #expect(watch.elapsed(now: t0) == 0)
        watch.start(now: t0)
        #expect(watch.state == .running(since: t0, before: 0))
        #expect(watch.elapsed(now: t0 + 75) == 75)
    }

    @Test func pauseHoldsAndResumeContinues() {
        var watch = Stopwatch()
        watch.start(now: t0)
        watch.pause(now: t0 + 30)
        #expect(watch.state == .paused(elapsed: 30))
        #expect(watch.elapsed(now: t0 + 1_000) == 30)
        watch.start(now: t0 + 100)
        #expect(watch.elapsed(now: t0 + 110) == 40)
    }

    @Test func resetReturnsToZero() {
        var watch = Stopwatch()
        watch.start(now: t0)
        watch.reset()
        #expect(watch.state == .idle)
        #expect(watch.elapsed(now: t0 + 5) == 0)
    }

    @Test func aClockJumpJustAddsTime() {
        var watch = Stopwatch()
        watch.start(now: t0)
        #expect(watch.elapsed(now: t0 + 86_400) == 86_400)
    }

    @Test func restoresAfterRestartByWallClock() throws {
        var watch = Stopwatch()
        watch.start(now: t0)
        let restored = try JSONDecoder().decode(Stopwatch.self, from: JSONEncoder().encode(watch))
        #expect(restored == watch)
        #expect(restored.elapsed(now: t0 + 300) == 300)
    }
}

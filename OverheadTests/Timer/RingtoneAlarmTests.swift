import Foundation
import Testing
@testable import Overhead

@MainActor
private final class FakeLoop: LoopingPlaying {
    var plays = 0, stops = 0
    var playSucceeds = true
    func play() -> Bool { plays += 1; return playSucceeds }
    func stop() { stops += 1 }
}

@MainActor
private final class FakeFallback: TimerSoundPlaying {
    var starts = 0, stops = 0
    func startAlarm() { starts += 1 }
    func stopAlarm() { stops += 1 }
}

@MainActor
struct RingtoneAlarmTests {
    private let url = URL(fileURLWithPath: "/nonexistent/Apex.m4r")

    @Test func startsTheLoopOnFinishAndStopsItOnDismiss() {
        let loop = FakeLoop(), fallback = FakeFallback()
        var loaded: [URL] = []
        let alarm = RingtoneAlarm(url: url, load: { loaded.append($0); return loop }, fallback: fallback)
        alarm.startAlarm()
        #expect(loaded == [url])
        #expect(loop.plays == 1)
        #expect(fallback.starts == 0)
        alarm.stopAlarm()
        #expect(loop.stops == 1)
    }

    @Test func fallsBackWhenTheRingtoneCannotLoad() {
        let fallback = FakeFallback()
        let alarm = RingtoneAlarm(url: url, load: { _ in nil }, fallback: fallback)
        alarm.startAlarm()
        #expect(fallback.starts == 1)
        alarm.stopAlarm()
        #expect(fallback.stops >= 1)
    }

    @Test func fallsBackWhenTheRingtoneWillNotPlay() {
        let loop = FakeLoop(), fallback = FakeFallback()
        loop.playSucceeds = false
        let alarm = RingtoneAlarm(url: url, load: { _ in loop }, fallback: fallback)
        alarm.startAlarm()
        #expect(fallback.starts == 1)
    }

    @Test func aSecondStartDoesNotLayerTwoLoops() {
        let first = FakeLoop(), second = FakeLoop()
        var made = [first, second]
        let alarm = RingtoneAlarm(url: url, load: { _ in made.removeFirst() }, fallback: FakeFallback())
        alarm.startAlarm()
        alarm.startAlarm()
        #expect(first.stops == 1)
        #expect(second.plays == 1)
    }

    @Test func theRealLoaderReturnsNilForAMissingFile() {
        #expect(AudioFileLoop.load(url) == nil)
    }
}

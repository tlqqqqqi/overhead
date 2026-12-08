import Foundation
import Testing
@testable import Overhead

private let t0 = Date(timeIntervalSince1970: 5_000)

private func timed(
    elapsed: TimeInterval? = 30, duration: TimeInterval? = 200, rate: Double? = 1, playing: Bool = true,
    at: Date? = t0, commands: Set<Int>? = nil
) -> NowPlaying {
    var t = track(playing: playing, elapsed: elapsed)
    t.duration = duration
    t.playbackRate = rate
    t.timestamp = at
    t.supportedCommands = commands
    return t
}

struct NowPlayingPositionTests {
    @Test func positionAdvancesWithTheRateSinceTheTimestamp() {
        #expect(timed().position(at: t0.addingTimeInterval(10)) == 40)
        #expect(timed(rate: 2).position(at: t0.addingTimeInterval(10)) == 50)
    }

    @Test func positionIsClampedToTheTrack() {
        #expect(timed().position(at: t0.addingTimeInterval(500)) == 200)
        #expect(timed(elapsed: 5).position(at: t0.addingTimeInterval(-60)) == 0)
    }

    @Test func aPausedTrackStaysWhereItIs() {
        #expect(timed(rate: 1, playing: false).position(at: t0.addingTimeInterval(60)) == 30)
        #expect(timed(rate: 0).position(at: t0.addingTimeInterval(60)) == 30)
    }

    @Test func aMissingRateOrTimestampFreezesAtElapsed() {
        #expect(timed(rate: nil).position(at: t0.addingTimeInterval(60)) == 30)
        #expect(timed(at: nil).position(at: t0.addingTimeInterval(60)) == 30)
    }

    @Test func unknownDurationOrElapsedHasNoPosition() {
        #expect(timed(duration: nil).position(at: t0) == nil)
        #expect(timed(elapsed: nil).position(at: t0) == nil)
        #expect(timed(duration: 0).position(at: t0) == nil)
    }

    @Test func seekGoesToTheAdapterInMicroseconds() {
        #expect(NowPlayingCommand.seek(12.5).commandID == 24)
        #expect(NowPlayingCommand.seek(12.5).adapterArguments == ["seek", "12500000"])
        #expect(NowPlayingCommand.seek(0).adapterArguments == ["seek", "0"])
    }
}

@MainActor
struct MusicSeekModelTests {
    private static var kept: [MusicModel] = []

    private func make() -> (MusicModel, FakeNowPlayingSource, (TimeInterval) -> Void, () -> Void) {
        let source = FakeNowPlayingSource()
        let model = MusicModel(source: source, outputs: FakeAudioOutputs())
        Self.kept.append(model)
        var clock = t0
        var timers: [@MainActor () -> Void] = []
        model.date = { clock }
        model.after = { _, fire in timers.append(fire) }
        model.start()
        return (model, source, { clock = clock.addingTimeInterval($0) }, { timers.forEach { $0() }; timers = [] })
    }

    @Test func seekIsSupportedUnlessUnlistedOrRefused() {
        let (model, source, _, _) = make()
        source.emit(.update(timed()))
        #expect(model.supports(.seek(0)))
        source.emit(.update(timed(commands: [0, 1, 24])))
        #expect(model.supports(.seek(0)))
        source.emit(.update(timed(commands: [0, 1])))
        #expect(!model.supports(.seek(0)))
        source.emit(.update(timed()))
        source.emit(.unsupported(.seek(10)))
        #expect(!model.supports(.seek(0)))
    }

    @Test func seekSendsTheTargetAndHoldsItUntilANewReport() {
        let (model, source, advance, _) = make()
        source.emit(.update(timed()))
        model.seek(to: 120)
        #expect(source.commands == [.seek(120)])
        advance(1)
        #expect(model.position() == 121)
        // A report with the same stale position does not end the hold.
        source.emit(.update(timed()))
        #expect(model.position() == 121)
        // A fresh report does.
        source.emit(.update(timed(elapsed: 119, at: t0.addingTimeInterval(1))))
        #expect(model.position() == 119)
    }

    @Test func theHoldEndsAfterItsTimeout() {
        let (model, source, _, fire) = make()
        source.emit(.update(timed()))
        model.seek(to: 120)
        fire()
        #expect(model.position() == 30)
    }

    @Test func seekIsClampedAndIgnoredWithoutADuration() {
        let (model, source, _, _) = make()
        source.emit(.update(timed(duration: nil)))
        model.seek(to: 10)
        #expect(source.commands.isEmpty)
        source.emit(.update(timed()))
        model.seek(to: 999)
        #expect(source.commands == [.seek(200)])
    }

    @Test func progressShowsOnlyWithADuration() {
        let (model, source, _, _) = make()
        source.emit(.update(timed()))
        #expect(MusicProgress(model: model, at: t0) == MusicProgress(fraction: 0.15, elapsed: "0:30", remaining: "-2:50"))
        source.emit(.update(timed(duration: nil)))
        #expect(MusicProgress(model: model, at: t0) == nil)
    }

    @Test func timesAreFormattedWithHours() {
        #expect(MusicProgress.format(3725) == "1:02:05")
        #expect(MusicProgress.format(59.9) == "0:59")
    }
}

@MainActor
struct SpotifySeekTests {
    private static var kept: [SpotifyAwareSource] = []
    private let at = Date(timeIntervalSince1970: 1_000)

    private func make(running: Bool, scripting: FakeSpotifyScripting, now: Date = Date(timeIntervalSince1970: 1_010))
        -> (SpotifyAwareSource, FakeNowPlayingSource, FakeSpotifyNotices, () -> [SourceEvent]) {
        let inner = FakeNowPlayingSource()
        let notices = FakeSpotifyNotices()
        let source = SpotifyAwareSource(
            inner: inner, notices: notices, scripting: scripting, scheduler: SchedulerSpy(),
            clock: { 0 }, isSpotifyRunning: { running }, date: { now }
        )
        Self.kept.append(source)
        var events: [SourceEvent] = []
        source.start { events.append($0) }
        return (source, inner, notices, { events })
    }

    private func notice() -> SpotifyNotice {
        SpotifyNotice(state: .playing, title: "SUNDAY!", artist: "THE EXAMPLES!", album: "SUNDAY!", duration: 91, position: 13, at: at)
    }

    private func last(_ events: [SourceEvent]) -> NowPlaying? {
        guard case .update(let track) = events.last else { return nil }
        return track
    }

    @Test func seekOnSpotifyGoesThroughScriptingAndShowsTheTarget() throws {
        let scripting = FakeSpotifyScripting()
        let (source, inner, notices, events) = make(running: true, scripting: scripting)
        notices.post(notice())
        source.send(.seek(50))
        #expect(scripting.positions == [50])
        #expect(inner.commands.isEmpty)
        let shown = try #require(last(events()))
        #expect(shown.elapsed == 50)
        #expect(shown.timestamp == Date(timeIntervalSince1970: 1_010))
        #expect(shown.isPlaying)
    }

    @Test func aFailedSpotifySeekIsUnsupported() {
        let scripting = FakeSpotifyScripting()
        scripting.setWorks = false
        let (source, _, notices, events) = make(running: true, scripting: scripting)
        notices.post(notice())
        source.send(.seek(50))
        #expect(events().last == .unsupported(.seek(50)))
    }

    @Test func seekOnAnotherPlayerGoesToTheSystem() {
        let scripting = FakeSpotifyScripting()
        let (source, inner, _, _) = make(running: true, scripting: scripting)
        var youtube = track("Video", playing: true)
        youtube.bundleIdentifier = "com.brave.Browser.app.youtube"
        inner.emit(.update(youtube))
        source.send(.seek(5))
        #expect(scripting.positions.isEmpty)
        #expect(inner.commands == [.seek(5)])
    }

    @Test func spotifyNotRunningIsNeverScriptedForSeek() {
        let scripting = FakeSpotifyScripting()
        let (source, inner, _, _) = make(running: false, scripting: scripting)
        var system = track("SUNDAY!", playing: true)
        system.bundleIdentifier = SpotifyNotice.bundleIdentifier
        inner.emit(.update(system))
        source.send(.seek(5))
        #expect(scripting.positions.isEmpty)
        #expect(inner.commands == [.seek(5)])
    }

    @Test func spotifyOffersSeekWhenScriptingAnswers() throws {
        let scripting = FakeSpotifyScripting()
        let (_, inner, notices, events) = make(running: true, scripting: scripting)
        var system = track("SUNDAY!", artist: "THE EXAMPLES!", playing: true)
        system.album = "SUNDAY!"
        system.bundleIdentifier = SpotifyNotice.bundleIdentifier
        system.supportedCommands = [0, 1, 4, 5]
        inner.emit(.update(system))
        notices.post(notice())
        #expect(try #require(last(events())).scriptedCommands.contains(24))
    }
}

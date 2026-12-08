import Foundation
import Testing
@testable import Overhead

/// a video playing in QuickTime Player never reaches the system now-playing
/// record, so the notch showed nothing. QuickTime's own scripting is read and drives it.
@MainActor
final class FakeQuickTimeScripting: QuickTimeScripting {
    var state: QuickTimeState?
    var works = true
    /// QuickTime may answer the re-read before the command took effect.
    var lags = false
    private(set) var reads = 0
    private(set) var commands: [String] = []
    /// A blocked QuickTime or a pending Automation prompt: reads wait for `answer()`.
    var holds = false
    private var waiting: [@MainActor (QuickTimeState?) -> Void] = []

    func read(_ done: @escaping @MainActor (QuickTimeState?) -> Void) {
        reads += 1
        if holds { waiting.append(done) } else { done(state) }
    }

    func answer() {
        let pending = waiting
        waiting = []
        pending.forEach { $0(state) }
    }

    func setPlaying(_ on: Bool, document: String, _ done: @escaping @MainActor (Bool) -> Void) {
        commands.append("\(on ? "play" : "pause") \(document)")
        if works, lags == false { state?.isPlaying = on }
        done(works)
    }

    func setTime(_ seconds: TimeInterval, document: String, _ done: @escaping @MainActor (Bool) -> Void) {
        commands.append("seek \(seconds) \(document)")
        if works, lags == false { state?.currentTime = seconds }
        done(works)
    }
}

@MainActor
final class FakeQuickTimeLaunches: QuickTimeLaunches {
    var running = false
    private var handler: (@MainActor (Bool) -> Void)?
    func isRunning() -> Bool { running }
    func start(_ handler: @escaping @MainActor (Bool) -> Void) { self.handler = handler }
    func stop() { handler = nil }
    func post(_ running: Bool) {
        self.running = running
        handler?(running)
    }
}

final class FakeFrames: VideoFrameMaking, @unchecked Sendable {
    private let lock = NSLock()
    private var _paths: [String] = []
    var paths: [String] { lock.withLock { _paths } }
    func frame(of path: String, duration: TimeInterval) async -> Data? {
        lock.withLock { _paths.append(path) }
        return Data("frame:\(path)".utf8)
    }
}

@MainActor
struct QuickTimeAwareSourceTests {
    let t0 = Date(timeIntervalSince1970: 1_000)

    func video(_ name: String = "Holiday.mov", playing: Bool = true, time: Double = 12, path: String? = "/v/Holiday.mov") -> QuickTimeState {
        QuickTimeState(name: name, isPlaying: playing, currentTime: time, duration: 100, path: path)
    }

    func song(playing: Bool) -> NowPlaying {
        NowPlaying(title: "Song", artist: "A", bundleIdentifier: "com.spotify.client", isPlaying: playing)
    }

    final class Box { var now: TimeInterval = 0; var date = Date(timeIntervalSince1970: 1_000); var events: [SourceEvent] = [] }

    func make(running: Bool = true, state: QuickTimeState? = nil)
        -> (QuickTimeAwareSource, FakeNowPlayingSource, FakeQuickTimeScripting, FakeQuickTimeLaunches, SchedulerSpy, FakeFrames, Box) {
        let inner = FakeNowPlayingSource()
        let scripting = FakeQuickTimeScripting()
        scripting.state = state
        let launches = FakeQuickTimeLaunches()
        launches.running = running
        let scheduler = SchedulerSpy()
        let frames = FakeFrames()
        let box = Box()
        let source = QuickTimeAwareSource(
            inner: inner, scripting: scripting, launches: launches, frames: frames,
            scheduler: scheduler, clock: { box.now }, date: { box.date }
        )
        source.start { box.events.append($0) }
        return (source, inner, scripting, launches, scheduler, frames, box)
    }

    func last(_ box: Box) -> NowPlaying? {
        guard case .update(let track)? = box.events.last else { return nil }
        return track
    }

    // MARK: mapping

    @Test func aVideoBecomesATrackWithoutItsExtension() {
        let track = QuickTimeAwareSource.track(from: video(), at: t0, artwork: nil)
        #expect(track.title == "Holiday")
        #expect(track.artist == "QuickTime Player")
        #expect(track.bundleIdentifier == "com.apple.QuickTimePlayerX")
        #expect(track.supportedCommands == [0, 1, 24])
        #expect(track.duration == 100)
        #expect(track.elapsed == 12)
        #expect(track.timestamp == t0)
        #expect(track.playbackRate == 1)
        #expect(track.isPlaying)
        let paused = QuickTimeAwareSource.track(from: video(playing: false), at: t0, artwork: nil)
        #expect(paused.playbackRate == 0)
        #expect(!paused.isPlaying)
    }

    // MARK: merge rules

    @Test func playingQuickTimeBeatsAPausedOrAbsentInner() {
        typealias S = QuickTimeAwareSource
        #expect(S.pick(inner: nil, innerSince: nil, quickTime: true, quickTimeSince: t0, last: .inner) == .quickTime)
        #expect(S.pick(inner: false, innerSince: nil, quickTime: true, quickTimeSince: t0, last: .inner) == .quickTime)
    }

    @Test func aPlayingInnerBeatsAPausedQuickTime() {
        #expect(QuickTimeAwareSource.pick(inner: true, innerSince: t0, quickTime: false, quickTimeSince: nil, last: .quickTime) == .inner)
    }

    @Test func whenBothPlayTheLaterStartWins() {
        typealias S = QuickTimeAwareSource
        let later = t0.addingTimeInterval(5)
        #expect(S.pick(inner: true, innerSince: t0, quickTime: true, quickTimeSince: later, last: .inner) == .quickTime)
        #expect(S.pick(inner: true, innerSince: later, quickTime: true, quickTimeSince: t0, last: .quickTime) == .inner)
    }

    @Test func whenBothArePausedTheLastShownStays() {
        typealias S = QuickTimeAwareSource
        #expect(S.pick(inner: false, innerSince: nil, quickTime: false, quickTimeSince: nil, last: .quickTime) == .quickTime)
        #expect(S.pick(inner: false, innerSince: nil, quickTime: false, quickTimeSince: nil, last: .inner) == .inner)
    }

    @Test func withNoVideoTheInnerPassesThrough() {
        #expect(QuickTimeAwareSource.pick(inner: false, innerSince: nil, quickTime: nil, quickTimeSince: nil, last: .quickTime) == .inner)
        #expect(QuickTimeAwareSource.pick(inner: nil, innerSince: nil, quickTime: false, quickTimeSince: nil, last: .inner) == .quickTime)
    }

    // MARK: polling

    @Test func noPollingWhileQuickTimeIsNotRunning() {
        let (source, _, scripting, _, scheduler, _, _) = make(running: false)
        defer { _ = source }
        #expect(scripting.reads == 0)
        #expect(scheduler.live.isEmpty)
    }

    @Test func pollingStartsOnLaunchEveryThreeSecondsAndStopsOnQuit() {
        let (source, _, scripting, launches, scheduler, _, box) = make(running: false, state: video())
        defer { _ = source }
        launches.post(true)
        #expect(scripting.reads == 1)
        #expect(scheduler.live.map(\.deadline) == [3])
        box.now = 3
        scheduler.fire(until: 3)
        #expect(scripting.reads == 2)
        #expect(scheduler.live.map(\.deadline) == [6])
        launches.post(false)
        #expect(scheduler.live.isEmpty)
        #expect(last(box) == nil)
    }

    @Test func aPollWhileTheLastReadIsStillOutIsSkipped() {
        let (source, _, scripting, _, scheduler, _, box) = make(state: video())
        scripting.holds = true
        source.watchClosely(true)
        #expect(scripting.reads == 2)
        for second in 1...5 {
            box.now = Double(second)
            scheduler.fire(until: box.now)
        }
        #expect(scripting.reads == 2)
        scripting.answer()
        box.now = 6
        scheduler.fire(until: 6)
        #expect(scripting.reads == 3)
    }

    @Test func watchedCloselyItPollsEverySecond() {
        let (source, _, scripting, _, scheduler, _, _) = make(state: video())
        #expect(scripting.reads == 1)
        source.watchClosely(true)
        #expect(scripting.reads == 2)
        #expect(scheduler.live.map(\.deadline) == [1])
        source.watchClosely(false)
        #expect(scheduler.live.map(\.deadline) == [3])
    }

    @Test func aReadVideoIsShownAndNoDocumentShowsTheInner() {
        let (source, inner, scripting, _, _, _, box) = make(state: video())
        #expect(last(box)?.title == "Holiday")
        scripting.state = nil
        source.refresh()
        #expect(last(box) == nil)
        inner.emit(.update(song(playing: false)))
        #expect(last(box)?.title == "Song")
    }

    @Test func aSongStartedAfterTheVideoTakesOver() {
        let (source, inner, _, _, _, _, box) = make(state: video())
        defer { _ = source }
        box.date = t0.addingTimeInterval(10)
        inner.emit(.update(song(playing: true)))
        #expect(last(box)?.title == "Song")
    }

    // MARK: commands

    @Test func transportAndSeekGoToQuickTimeWhileItIsShown() {
        let (source, inner, scripting, _, _, _, box) = make(state: video())
        let readsBefore = scripting.reads
        source.send(.pause)
        #expect(scripting.commands == ["pause Holiday.mov"])
        #expect(inner.commands.isEmpty)
        #expect(scripting.reads == readsBefore + 1)
        #expect(last(box)?.isPlaying == false)
        source.send(.seek(40))
        #expect(scripting.commands.last == "seek 40.0 Holiday.mov")
        #expect(last(box)?.elapsed == 40)
        source.send(.next)
        #expect(inner.commands == [.next])
    }

    @Test func aTakenPauseShowsPausedAtOnce() {
        let (source, _, scripting, _, _, _, box) = make(state: video())
        scripting.lags = true
        var shown: [Bool] = []
        source.start { if case .update(let t) = $0 { shown.append(t?.isPlaying ?? false) } }
        _ = box
        shown = []
        source.send(.pause)
        #expect(shown.first == false)
    }

    @Test func aFailedScriptIsUnsupported() {
        let (source, _, scripting, _, _, _, box) = make(state: video())
        scripting.works = false
        source.send(.play)
        #expect(box.events.last == .unsupported(.play))
    }

    @Test func otherPlayersGoToTheInner() {
        let (source, inner, scripting, _, _, _, _) = make(running: false)
        inner.emit(.update(song(playing: true)))
        source.send(.pause)
        #expect(inner.commands == [.pause])
        #expect(scripting.commands.isEmpty)
    }

    // MARK: artwork

    @Test func aFrameIsMadeOncePerFile() async {
        let (source, _, _, _, _, frames, box) = make(state: video())
        await source.frameTask?.value
        #expect(last(box)?.artwork == Data("frame:/v/Holiday.mov".utf8))
        source.refresh()
        source.refresh()
        await source.frameTask?.value
        #expect(frames.paths == ["/v/Holiday.mov"])
        #expect(last(box)?.artwork != nil)
    }

    @Test func noFileNoFrame() async {
        let (source, _, _, _, _, frames, box) = make(state: video(path: nil))
        await source.frameTask?.value
        #expect(frames.paths.isEmpty)
        #expect(last(box)?.artwork == nil)
    }
}

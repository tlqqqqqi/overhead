import Foundation
import Testing
@testable import Overhead

/// with Spotify the notch showed bars after a pause, "paused" while playing,
/// and a song change 15 s late. The system's now-playing record for Spotify was wrong (playing
/// at 0:21 while Spotify itself was paused at 0:54), so every read agreed with the stale state.
/// Spotify's own notice (com.spotify.client.PlaybackStateChanged) is instant and right; it wins.
@MainActor
final class FakeSpotifyNotices: SpotifyNotices {
    private var handler: (@MainActor (SpotifyNotice) -> Void)?
    private(set) var started = 0
    func start(_ handler: @escaping @MainActor (SpotifyNotice) -> Void) { started += 1; self.handler = handler }
    func stop() { handler = nil }
    func post(_ notice: SpotifyNotice) { handler?(notice) }
}

/// Answers shuffle reads and sets at once, as Spotify's scripting would; nil = not allowed.
@MainActor
final class FakeSpotifyScripting: SpotifyScripting {
    var state: SpotifyShuffleState? = SpotifyShuffleState(isOn: false, isAllowed: true)
    var setWorks = true
    private(set) var reads = 0
    private(set) var sets: [Bool] = []

    func readShuffle(_ done: @escaping @MainActor (SpotifyShuffleState?) -> Void) {
        reads += 1
        done(state)
    }

    /// Spotify answers reads with the old value for a moment after a set.
    var lags = false

    func setShuffle(_ on: Bool, _ done: @escaping @MainActor (Bool) -> Void) {
        sets.append(on)
        guard setWorks else { return done(false) }
        if !lags { state?.isOn = on }
        done(true)
    }

    /// The current track's name and cover URL, as `artwork url of current track` answers.
    var cover: (name: String, url: URL)?
    private(set) var coverReads = 0

    func readCover(_ done: @escaping @MainActor ((name: String, url: URL)?) -> Void) {
        coverReads += 1
        done(cover)
    }

    private(set) var transports: [NowPlayingCommand] = []
    var transportWorks = true

    func transport(_ command: NowPlayingCommand, _ done: @escaping @MainActor (Bool) -> Void) {
        transports.append(command)
        done(transportWorks)
    }

    private(set) var positions: [TimeInterval] = []

    func setPosition(_ seconds: TimeInterval, _ done: @escaping @MainActor (Bool) -> Void) {
        positions.append(seconds)
        done(setWorks)
    }
}

private let at = Date(timeIntervalSince1970: 1_000)

private func notice(_ state: SpotifyNotice.State, _ title: String = "SUNDAY!", position: TimeInterval = 13.7) -> SpotifyNotice {
    SpotifyNotice(state: state, title: title, artist: "THE EXAMPLES!", album: "SUNDAY!", duration: 91.03, position: position, at: at)
}

private func spotify(_ title: String = "SUNDAY!", playing: Bool) -> NowPlaying {
    var t = track(title, artist: "THE EXAMPLES!", playing: playing)
    t.album = "SUNDAY!"
    t.bundleIdentifier = SpotifyNotice.bundleIdentifier
    return t
}

@MainActor
struct SpotifyAwareSourceTests {
    /// The source holds itself weakly in its callbacks, as the module holds it in the app.
    private static var kept: [SpotifyAwareSource] = []

    private func make(
        spotifyRunning: Bool = false, scripting: FakeSpotifyScripting? = nil, scheduler: SchedulerSpy = SchedulerSpy(),
        http: FakeHTTPClient = FakeHTTPClient()
    ) -> (SpotifyAwareSource, FakeNowPlayingSource, FakeSpotifyNotices, () -> [SourceEvent]) {
        let inner = FakeNowPlayingSource()
        let notices = FakeSpotifyNotices()
        let unanswered = FakeSpotifyScripting()
        unanswered.state = nil
        let source = SpotifyAwareSource(
            inner: inner, notices: notices, scripting: scripting ?? unanswered,
            scheduler: scheduler, clock: { 0 }, http: http, isSpotifyRunning: { spotifyRunning }
        )
        Self.kept.append(source)
        var events: [SourceEvent] = []
        source.start { events.append($0) }
        return (source, inner, notices, { events })
    }

    private func last(_ events: [SourceEvent]) -> NowPlaying? {
        guard case .update(let track) = events.last else { return nil }
        return track
    }

    @Test func aPauseNoticeBeatsAStaleSystemRecordThatStillSaysPlaying() throws {
        let (_, inner, notices, events) = make()
        notices.post(notice(.paused, position: 54))
        inner.emit(.update(spotify(playing: true)))
        let shown = try #require(last(events()))
        #expect(!shown.isPlaying)
        #expect(shown.elapsed == 54)
        #expect(shown.playbackRate == 0)
    }

    @Test func aSongChangeShowsAtOnceFromTheNotice() throws {
        let (_, inner, notices, events) = make()
        inner.emit(.update(spotify("SLIM THICK!", playing: false)))
        notices.post(notice(.playing, "MACARENA!", position: 0))
        let shown = try #require(last(events()))
        #expect(shown.title == "MACARENA!")
        #expect(shown.isPlaying)
        #expect(shown.bundleIdentifier == SpotifyNotice.bundleIdentifier)
        #expect(shown.duration == 91.03)
        #expect(shown.timestamp == at)
    }

    @Test func theSameSongKeepsTheSystemsCoverAndShuffle() throws {
        let (_, inner, notices, events) = make()
        var withCover = spotify(playing: true)
        withCover.artwork = Data([1, 2, 3])
        withCover.shuffle = .tracks
        inner.emit(.update(withCover))
        notices.post(notice(.paused))
        let shown = try #require(last(events()))
        #expect(shown.artwork == Data([1, 2, 3]))
        #expect(shown.shuffle == .tracks)
        notices.post(notice(.playing, "Other"))
        #expect(last(events())?.artwork == nil)
    }

    @Test func spotifysCommandListComesThroughFromTheSystem() throws {
        let (_, inner, notices, events) = make()
        var system = spotify("SLIM THICK!", playing: true)
        system.supportedCommands = [0, 1, 4, 5]
        inner.emit(.update(system))
        notices.post(notice(.playing, "MACARENA!"))
        #expect(try #require(last(events())).supportedCommands == [0, 1, 4, 5])
    }

    @Test func anotherPlayingAppIsLeftAlone() {
        let (_, inner, notices, events) = make()
        notices.post(notice(.paused))
        var youtube = track("Video", playing: true)
        youtube.bundleIdentifier = "com.brave.Browser.app.youtube"
        inner.emit(.update(youtube))
        #expect(last(events()) == youtube)
        // Spotify starting while the other app is paused takes over.
        youtube.isPlaying = false
        inner.emit(.update(youtube))
        notices.post(notice(.playing))
        #expect(last(events())?.bundleIdentifier == SpotifyNotice.bundleIdentifier)
    }

    @Test func withoutNoticesTheSystemRecordPassesThrough() {
        let (_, inner, _, events) = make()
        inner.emit(.update(spotify(playing: true)))
        #expect(last(events()) == spotify(playing: true))
        inner.emit(.update(nil))
        #expect(events().last == .update(nil))
    }

    @Test func spotifyStoppingClearsItAndNothingPlayingNeedsAPlayingNotice() {
        let (_, inner, notices, events) = make()
        inner.emit(.update(spotify(playing: true)))
        notices.post(notice(.stopped))
        #expect(events().last == .update(nil))
        inner.emit(.update(nil))
        notices.post(notice(.paused))
        #expect(events().last == .update(nil))
        notices.post(notice(.playing))
        #expect(last(events())?.isPlaying == true)
    }

    /// Spotify opened from the panel, played, then paused, showed "nothing
    /// playing" for a while: the system had not picked Spotify up yet, and a pause notice with
    /// no system record was taken as nothing. A running Spotify that says paused is shown paused.
    @Test func aFreshlyOpenedSpotifyThatPausesShowsPausedNotNothing() throws {
        let (_, inner, notices, events) = make(spotifyRunning: true)
        inner.emit(.update(nil))
        notices.post(notice(.playing))
        notices.post(notice(.paused))
        let shown = try #require(last(events()))
        #expect(!shown.isPlaying)
        #expect(shown.title == "SUNDAY!")
    }

    @Test func failuresCommandsAndReadsGoThroughToTheInnerSource() {
        let (source, inner, notices, events) = make()
        #expect(inner.starts == 1)
        #expect(notices.started == 1)
        inner.emit(.failed(.stopped(status: 1)))
        #expect(events().last == .failed(.stopped(status: 1)))
        source.send(.pause)
        source.refresh()
        source.watchClosely(true)
        #expect(inner.commands == [.pause])
        #expect(inner.refreshes == 1)
        #expect(inner.watchedClosely)
        source.stop()
        #expect(inner.stops == 1)
    }

    @Test func aNoticeIsReadFromSpotifysUserInfo() throws {
        let info: [AnyHashable: Any] = [
            "Player State": "Paused", "Name": "SUNDAY!", "Artist": "THE EXAMPLES!", "Album": "SUNDAY!",
            "Duration": NSNumber(value: 91030), "Playback Position": NSNumber(value: 13.717),
        ]
        let parsed = try #require(SpotifyNotice(userInfo: info, at: at))
        #expect(parsed.state == .paused)
        #expect(parsed.title == "SUNDAY!")
        #expect(parsed.duration == 91.03)
        #expect(parsed.position == 13.717)
        #expect(SpotifyNotice(userInfo: ["Player State": "Stopped"], at: at)?.state == .stopped)
        #expect(SpotifyNotice(userInfo: ["Name": "x"], at: at) == nil)
    }

    // MARK: Shuffle through Spotify's scripting (the system cannot set
    // Spotify's shuffle, so the button was grey; AppleScript can).

    @Test func spotifysOwnShuffleIsShownAndTheButtonIsOffered() throws {
        let scripting = FakeSpotifyScripting()
        scripting.state = SpotifyShuffleState(isOn: true, isAllowed: true)
        let (_, inner, notices, events) = make(spotifyRunning: true, scripting: scripting)
        var system = spotify(playing: true)
        system.supportedCommands = [0, 1, 4, 5]
        inner.emit(.update(system))
        notices.post(notice(.playing))
        let shown = try #require(last(events()))
        #expect(shown.shuffle == .tracks)
        #expect(shown.supportedCommands == [0, 1, 4, 5, 26])
        #expect(scripting.reads >= 1)
    }

    @Test func aContextWithoutShuffleGreysTheButton() throws {
        let scripting = FakeSpotifyScripting()
        scripting.state = SpotifyShuffleState(isOn: false, isAllowed: false)
        let (_, inner, notices, events) = make(spotifyRunning: true, scripting: scripting)
        var system = spotify(playing: true)
        system.supportedCommands = [0, 1, 4, 5, 26]
        inner.emit(.update(system))
        notices.post(notice(.playing))
        let shown = try #require(last(events()))
        #expect(shown.shuffle == .off)
        #expect(shown.supportedCommands == [0, 1, 4, 5])
    }

    @Test func settingShuffleOnSpotifyGoesThroughItsScriptingNotTheSystem() throws {
        let scripting = FakeSpotifyScripting()
        let (source, inner, notices, events) = make(spotifyRunning: true, scripting: scripting)
        notices.post(notice(.playing))
        source.send(.setShuffle(true))
        #expect(scripting.sets == [true])
        #expect(inner.commands.isEmpty)
        #expect(try #require(last(events())).shuffle == .tracks)
        // Play state still comes from the notice alone.
        #expect(try #require(last(events())).isPlaying)
    }

    @Test func aRefusedShuffleSetIsReportedUnsupported() {
        let scripting = FakeSpotifyScripting()
        scripting.setWorks = false
        let (source, _, notices, events) = make(spotifyRunning: true, scripting: scripting)
        notices.post(notice(.playing))
        source.send(.setShuffle(true))
        #expect(events().last == .unsupported(.setShuffle(true)))
    }

    @Test func shuffleForAnotherPlayerStillGoesToTheSystem() {
        let scripting = FakeSpotifyScripting()
        let (source, inner, _, _) = make(spotifyRunning: true, scripting: scripting)
        var youtube = track("Video", playing: true)
        youtube.bundleIdentifier = "com.brave.Browser.app.youtube"
        inner.emit(.update(youtube))
        source.send(.setShuffle(true))
        #expect(scripting.sets.isEmpty)
        #expect(inner.commands == [.setShuffle(true)])
    }

    @Test func spotifyIsNeverAskedWhenItIsNotRunning() {
        let scripting = FakeSpotifyScripting()
        let (source, inner, _, _) = make(spotifyRunning: false, scripting: scripting)
        inner.emit(.update(spotify(playing: true)))
        source.refresh()
        source.watchClosely(true)
        #expect(scripting.reads == 0)
    }

    @Test func openingTheWidgetRereadsSpotifysShuffle() throws {
        let scripting = FakeSpotifyScripting()
        let (source, _, notices, events) = make(spotifyRunning: true, scripting: scripting)
        notices.post(notice(.playing))
        scripting.state = SpotifyShuffleState(isOn: true, isAllowed: true)
        source.watchClosely(true)
        #expect(try #require(last(events())).shuffle == .tracks)
    }

    /// the panel lagged one tap behind Spotify - a set answered with the old
    /// value, so the first tap showed off, the second on. The tap's value shows at once; a
    /// confirming read comes later and earlier reads do not undo it.
    @Test func aTapShowsAtOnceEvenWhileSpotifyStillAnswersTheOldValue() throws {
        let scripting = FakeSpotifyScripting()
        scripting.lags = true
        let scheduler = SchedulerSpy()
        let (source, _, notices, events) = make(spotifyRunning: true, scripting: scripting, scheduler: scheduler)
        notices.post(notice(.playing))
        source.send(.setShuffle(true))
        #expect(try #require(last(events())).shuffle == .tracks)
        source.watchClosely(true)  // a read still answers off
        #expect(try #require(last(events())).shuffle == .tracks)
        let confirm = try #require(scheduler.live.last)
        #expect(confirm.deadline >= 1)
        scripting.state?.isOn = true
        confirm.action()
        #expect(try #require(last(events())).shuffle == .tracks)
        source.send(.setShuffle(false))
        #expect(try #require(last(events())).shuffle == .off)
        #expect(scripting.sets == [true, false])
    }

    @Test func theConfirmingReadCorrectsATapSpotifyIgnored() throws {
        let scripting = FakeSpotifyScripting()
        scripting.lags = true
        let scheduler = SchedulerSpy()
        let (source, _, notices, events) = make(spotifyRunning: true, scripting: scripting, scheduler: scheduler)
        notices.post(notice(.playing))
        source.send(.setShuffle(true))
        try #require(scheduler.live.last).action()
        #expect(try #require(last(events())).shuffle == .off)
    }

    /// the panel could not pause, play or skip Spotify. The system's
    /// now-playing record was empty (Spotify not registered there), so every MediaRemote
    /// command failed with "not supported by the current now playing application". While
    /// Spotify is the player, its own scripting carries the transport.
    @Test func spotifysTransportGoesThroughItsScriptingNotTheEmptySystemRecord() {
        let scripting = FakeSpotifyScripting()
        let (source, inner, notices, _) = make(spotifyRunning: true, scripting: scripting)
        inner.emit(.update(nil))
        notices.post(notice(.playing))
        source.send(.pause)
        source.send(.play)
        source.send(.next)
        source.send(.previous)
        #expect(scripting.transports == [.pause, .play, .next, .previous])
        #expect(inner.commands.isEmpty)
    }

    @Test func aFailedScriptedTransportFallsBackToTheSystem() {
        let scripting = FakeSpotifyScripting()
        scripting.transportWorks = false
        let (source, inner, notices, _) = make(spotifyRunning: true, scripting: scripting)
        notices.post(notice(.playing))
        source.send(.pause)
        #expect(inner.commands == [.pause])
    }

    @Test func anotherPlayersTransportStaysWithTheSystem() {
        let scripting = FakeSpotifyScripting()
        let (source, inner, _, _) = make(spotifyRunning: true, scripting: scripting)
        var youtube = track("Video", playing: true)
        youtube.bundleIdentifier = "com.brave.Browser.app.youtube"
        inner.emit(.update(youtube))
        source.send(.pause)
        #expect(scripting.transports.isEmpty)
        #expect(inner.commands == [.pause])
    }

    /// some Spotify songs showed no cover in the panel while Spotify showed
    /// one. The system record is often stale for Spotify and the iTunes lookup misses smaller
    /// artists; Spotify's own `artwork url` is the cover it shows.
    @Test func spotifysOwnCoverIsShownWhenTheSystemHasNone() async throws {
        let scripting = FakeSpotifyScripting()
        let url = URL(string: "https://i.scdn.co/image/abc")!
        scripting.cover = ("SUNDAY!", url)
        let http = FakeHTTPClient()
        http.answer("https://i.scdn.co/image/abc", with: Data([7, 7, 7]))
        let (source, inner, notices, events) = make(spotifyRunning: true, scripting: scripting, http: http)
        inner.emit(.update(nil))
        notices.post(notice(.playing))
        await source.coverTask?.value
        #expect(try #require(last(events())).artwork == Data([7, 7, 7]))
        // The same song asks once.
        notices.post(notice(.paused))
        #expect(scripting.coverReads == 1)
        #expect(try #require(last(events())).artwork == Data([7, 7, 7]))
    }

    @Test func aCoverForAnotherSongIsNotUsed() async {
        let scripting = FakeSpotifyScripting()
        scripting.cover = ("Other song", URL(string: "https://i.scdn.co/image/x")!)
        let http = FakeHTTPClient()
        http.answer("https://i.scdn.co/image/x", with: Data([1]))
        let (source, inner, notices, events) = make(spotifyRunning: true, scripting: scripting, http: http)
        inner.emit(.update(nil))
        notices.post(notice(.playing))
        await source.coverTask?.value
        #expect(last(events())?.artwork == nil)
        #expect(http.requests.isEmpty)
    }

    @Test func theSystemsCoverForTheSameSongStillWins() async throws {
        let scripting = FakeSpotifyScripting()
        scripting.cover = ("SUNDAY!", URL(string: "https://i.scdn.co/image/abc")!)
        let http = FakeHTTPClient()
        http.answer("https://i.scdn.co/image/abc", with: Data([7]))
        let (source, inner, notices, events) = make(spotifyRunning: true, scripting: scripting, http: http)
        var system = spotify(playing: true)
        system.artwork = Data([1, 2])
        inner.emit(.update(system))
        notices.post(notice(.playing))
        await source.coverTask?.value
        #expect(try #require(last(events())).artwork == Data([1, 2]))
    }

    /// some connections cannot reach i.scdn.co (the TLS handshake is cut); the same image is
    /// served by Spotify's other image hosts.
    @Test func coverHostsTryTheMirrorsFirstThenTheOriginal() {
        let url = URL(string: "https://i.scdn.co/image/abc")!
        #expect(SpotifyAwareSource.coverURLs(for: url).map(\.absoluteString) == [
            "https://image-cdn-ak.spotifycdn.com/image/abc",
            "https://image-cdn-fa.spotifycdn.com/image/abc",
            "https://i.scdn.co/image/abc",
        ])
        let other = URL(string: "https://example.com/cover.jpg")!
        #expect(SpotifyAwareSource.coverURLs(for: other) == [other])
    }

    @Test func aBlockedOriginalHostStillGivesTheCoverFromAMirror() async throws {
        let scripting = FakeSpotifyScripting()
        scripting.cover = ("SUNDAY!", URL(string: "https://i.scdn.co/image/abc")!)
        let http = FakeHTTPClient()
        http.answer("https://image-cdn-fa.spotifycdn.com/image/abc", with: Data([9]))
        let (source, inner, notices, events) = make(spotifyRunning: true, scripting: scripting, http: http)
        inner.emit(.update(nil))
        notices.post(notice(.playing))
        await source.coverTask?.value
        #expect(try #require(last(events())).artwork == Data([9]))
    }
}

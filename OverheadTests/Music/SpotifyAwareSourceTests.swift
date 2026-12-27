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
        if holds { held.append { [unowned self] in done(self.transportWorks) } } else { done(transportWorks) }
    }

    /// What `player state`, `player position` and the current track's name answer; nil when
    /// Spotify cannot be asked.
    var playback: SpotifyPlayback?
    private(set) var playbackReads = 0

    /// While on, playback reads and transport commands wait for `answerHeld()`.
    var holds = false
    private var held: [@MainActor () -> Void] = []

    func answerHeld() {
        let pending = held
        held = []
        pending.forEach { $0() }
    }

    func readPlayback(_ done: @escaping @MainActor (SpotifyPlayback?) -> Void) {
        playbackReads += 1
        if holds { held.append { [unowned self] in done(self.playback) } } else { done(playback) }
    }

    private(set) var positions: [TimeInterval] = []

    func setPosition(_ seconds: TimeInterval, _ done: @escaping @MainActor (Bool) -> Void) {
        positions.append(seconds)
        done(setWorks)
    }
}

private let at = Date(timeIntervalSince1970: 1_000)

private func notice(
    _ state: SpotifyNotice.State, _ title: String = "SUNDAY!", position: TimeInterval = 13.7, at: Date = at
) -> SpotifyNotice {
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
        http: FakeHTTPClient = FakeHTTPClient(), now: @escaping () -> Date = { at },
        running: (() -> Bool)? = nil
    ) -> (SpotifyAwareSource, FakeNowPlayingSource, FakeSpotifyNotices, () -> [SourceEvent]) {
        let inner = FakeNowPlayingSource()
        let notices = FakeSpotifyNotices()
        let unanswered = FakeSpotifyScripting()
        unanswered.state = nil
        let source = SpotifyAwareSource(
            inner: inner, notices: notices, scripting: scripting ?? unanswered,
            scheduler: scheduler, clock: { 0 }, http: http, isSpotifyRunning: running ?? { spotifyRunning }, date: now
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
        let (_, inner, notices, events) = make(spotifyRunning: true)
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
        let confirm = try #require(scheduler.live.last)
        source.watchClosely(true)  // a read still answers off
        #expect(try #require(last(events())).shuffle == .tracks)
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

    /// Previous at 2:02 restarted the song in Spotify (0:00) while the notch
    /// kept 2:02: a restart of the same song sends no notice. After a scripted previous or next,
    /// Spotify's own position is read once and corrects the same song.
    @Test func previousThatRestartsTheSongShowsSpotifysNewPosition() throws {
        let scripting = FakeSpotifyScripting()
        let scheduler = SchedulerSpy()
        var now = at.addingTimeInterval(122)
        let (source, _, notices, events) = make(spotifyRunning: true, scripting: scripting, scheduler: scheduler, now: { now })
        notices.post(notice(.playing, position: 0))
        source.send(.previous)
        scripting.playback = SpotifyPlayback(state: .playing, position: 0.4, name: "SUNDAY!")
        now = at.addingTimeInterval(123)
        try #require(scheduler.live.last).action()
        let shown = try #require(last(events()))
        #expect(shown.elapsed == 0.4)
        #expect(shown.timestamp == now)
        #expect(shown.isPlaying)
        #expect(scripting.playbackReads == 1)
    }

    /// A read that names another song (next moved on) changes nothing; its notice does.
    @Test func aPlaybackReadForAnotherSongChangesNothing() throws {
        let scripting = FakeSpotifyScripting()
        let scheduler = SchedulerSpy()
        let (source, _, notices, events) = make(spotifyRunning: true, scripting: scripting, scheduler: scheduler)
        notices.post(notice(.playing, position: 50))
        source.send(.next)
        scripting.playback = SpotifyPlayback(state: .playing, position: 0.2, name: "MACARENA!")
        try #require(scheduler.live.last).action()
        let shown = try #require(last(events()))
        #expect(shown.title == "SUNDAY!")
        #expect(shown.elapsed == 50)
    }

    /// Apple Music paused earlier, Spotify played and was
    /// paused: the notch switched to Apple Music. With both paused, the one that played last
    /// is shown.
    @Test func withBothPausedThePlayerThatPlayedLastIsShown() throws {
        var now = at
        let (_, inner, notices, events) = make(spotifyRunning: true, now: { now })
        var music = track("Song", artist: "Band", playing: true)
        music.bundleIdentifier = "com.apple.Music"
        inner.emit(.update(music))
        music.isPlaying = false
        now = at.addingTimeInterval(10)
        inner.emit(.update(music))
        notices.post(notice(.playing, at: at.addingTimeInterval(20)))
        notices.post(notice(.paused, at: at.addingTimeInterval(30)))
        now = at.addingTimeInterval(31)
        inner.emit(.update(music))
        #expect(try #require(last(events())).bundleIdentifier == SpotifyNotice.bundleIdentifier)
        #expect(try #require(last(events())).isPlaying == false)
        // Apple Music plays again and pauses: it played last now.
        now = at.addingTimeInterval(40)
        music.isPlaying = true
        inner.emit(.update(music))
        music.isPlaying = false
        now = at.addingTimeInterval(50)
        inner.emit(.update(music))
        #expect(try #require(last(events())).bundleIdentifier == "com.apple.Music")
    }

    /// A rewind made in Spotify's own window did not move the notch: Spotify
    /// sends no notice on a seek and the system record keeps a wrong position (measured). While
    /// the widget is on screen Spotify's position is read every 1.5 s; a drift over a second
    /// moves the bar, a matching answer changes nothing.
    @Test func whileTheWidgetIsOpenASeekMadeInSpotifyIsFollowed() throws {
        let scripting = FakeSpotifyScripting()
        let scheduler = SchedulerSpy()
        var now = at.addingTimeInterval(20)
        let (source, _, notices, events) = make(spotifyRunning: true, scripting: scripting, scheduler: scheduler, now: { now })
        notices.post(notice(.playing, position: 10))
        scripting.playback = SpotifyPlayback(state: .playing, position: 90, name: "SUNDAY!")
        source.watchClosely(true)
        #expect(try #require(last(events())).elapsed == 90)
        #expect(try #require(last(events())).timestamp == now)
        // On course: no new report.
        let count = events().count
        now = now.addingTimeInterval(1.5)
        scripting.playback = SpotifyPlayback(state: .playing, position: 91.6, name: "SUNDAY!")
        let poll = try #require(scheduler.live.last)
        #expect(poll.deadline == SpotifyAwareSource.closePlaybackInterval)
        scheduler.fire(until: poll.deadline)
        #expect(events().count == count)
        // Rewound in Spotify.
        scripting.playback = SpotifyPlayback(state: .playing, position: 5, name: "SUNDAY!")
        try #require(scheduler.live.last).action()
        #expect(try #require(last(events())).elapsed == 5)
    }

    /// Review: a read that started before a newer notice is older than it and is dropped.
    @Test func aPositionReadOvertakenByANoticeIsDropped() throws {
        let scripting = FakeSpotifyScripting()
        scripting.holds = true
        let scheduler = SchedulerSpy()
        let (source, _, notices, events) = make(spotifyRunning: true, scripting: scripting, scheduler: scheduler)
        notices.post(notice(.playing, position: 10))
        source.watchClosely(true)
        notices.post(notice(.paused, position: 10))
        scripting.playback = SpotifyPlayback(state: .playing, position: 80, name: "SUNDAY!")
        scripting.answerHeld()
        let shown = try #require(last(events()))
        #expect(shown.elapsed == 10)
        #expect(!shown.isPlaying)
    }

    /// Review: a skip that completes after a stop reads nothing.
    @Test func aSkipThatCompletesAfterAStopReadsNothing() {
        let scripting = FakeSpotifyScripting()
        scripting.holds = true
        let scheduler = SchedulerSpy()
        let (source, _, notices, _) = make(spotifyRunning: true, scripting: scripting, scheduler: scheduler)
        notices.post(notice(.playing))
        source.send(.previous)
        source.stop()
        scripting.answerHeld()
        scheduler.fire(until: 10)
        scripting.answerHeld()
        #expect(scripting.playbackReads == 0)
    }

    @Test func closingTheWidgetStopsReadingSpotifysPosition() {
        let scripting = FakeSpotifyScripting()
        let scheduler = SchedulerSpy()
        let (source, _, notices, _) = make(spotifyRunning: true, scripting: scripting, scheduler: scheduler)
        notices.post(notice(.playing))
        source.watchClosely(true)
        #expect(scripting.playbackReads == 1)
        source.watchClosely(false)
        #expect(scheduler.live.isEmpty)
    }

    @Test func anotherPlayersPositionIsNeverAskedOfSpotify() {
        let scripting = FakeSpotifyScripting()
        let (source, inner, _, _) = make(spotifyRunning: true, scripting: scripting)
        var music = track("Song", playing: true)
        music.bundleIdentifier = "com.apple.Music"
        inner.emit(.update(music))
        source.watchClosely(true)
        #expect(scripting.playbackReads == 0)
    }

    @Test func spotifysPlaybackAnswerIsParsed() {
        #expect(AppleScriptSpotify.parsePlayback("paused\u{1F}0\u{1F}Humanity\n")
            == SpotifyPlayback(state: .paused, position: 0, name: "Humanity"))
        #expect(AppleScriptSpotify.parsePlayback("playing\u{1F}122417\u{1F}A\u{1F}B")?.position == nil)
        #expect(AppleScriptSpotify.parsePlayback("playing\u{1F}122417\u{1F}Song")?.position == 122.417)
        #expect(AppleScriptSpotify.parsePlayback("playing\u{1F}1,5\u{1F}Song") == nil)
    }

    /// Review: Spotify paused, then quit without a stopped notice: the paused Apple Music is
    /// shown and takes the commands.
    @Test func aSpotifyThatQuitNeverDisplacesAPausedPlayer() throws {
        var now = at
        var running = true
        let scripting = FakeSpotifyScripting()
        let (source, inner, notices, events) = make(scripting: scripting, now: { now }, running: { running })
        var music = track("Song", artist: "Band", playing: true)
        music.bundleIdentifier = "com.apple.Music"
        inner.emit(.update(music))
        music.isPlaying = false
        now = at.addingTimeInterval(10)
        inner.emit(.update(music))
        notices.post(notice(.playing, at: at.addingTimeInterval(20)))
        notices.post(notice(.paused, at: at.addingTimeInterval(30)))
        running = false
        inner.emit(.update(music))
        #expect(try #require(last(events())).bundleIdentifier == "com.apple.Music")
        source.send(.play)
        #expect(inner.commands == [.play])
        #expect(scripting.transports.isEmpty)
    }

    /// Review: a Spotify that quit while its last notice said playing does not take the place
    /// of a paused player either.
    @Test func aSpotifyThatQuitWhilePlayingNeverDisplacesAPausedPlayer() throws {
        var running = true
        let (_, inner, notices, events) = make(running: { running })
        var music = track("Song", artist: "Band", playing: false)
        music.bundleIdentifier = "com.apple.Music"
        notices.post(notice(.playing))
        running = false
        inner.emit(.update(music))
        #expect(try #require(last(events())).bundleIdentifier == "com.apple.Music")
    }

    /// Review: a skip answered after a stop and a new start belongs to the old session.
    @Test func aSkipAnsweredInANewSessionReadsNothing() {
        let scripting = FakeSpotifyScripting()
        scripting.holds = true
        let scheduler = SchedulerSpy()
        let (source, _, notices, _) = make(spotifyRunning: true, scripting: scripting, scheduler: scheduler)
        notices.post(notice(.playing))
        source.send(.previous)
        source.stop()
        source.start { _ in }
        notices.post(notice(.playing))
        scripting.answerHeld()
        #expect(scheduler.live.isEmpty)
    }

    /// Review: each other player keeps its own last play, so another app in between does not
    /// make Spotify look newer than Apple Music.
    @Test func everyOtherPlayerKeepsItsOwnLastPlay() throws {
        var now = at
        let (_, inner, notices, events) = make(spotifyRunning: true, now: { now })
        notices.post(notice(.playing, at: at.addingTimeInterval(20)))
        notices.post(notice(.paused, at: at.addingTimeInterval(30)))
        var music = track("Song", artist: "Band", playing: true)
        music.bundleIdentifier = "com.apple.Music"
        var browser = track("Video", playing: true)
        browser.bundleIdentifier = "com.brave.Browser"
        now = at.addingTimeInterval(40)
        inner.emit(.update(music))
        music.isPlaying = false
        now = at.addingTimeInterval(50)
        inner.emit(.update(music))
        now = at.addingTimeInterval(60)
        inner.emit(.update(browser))
        browser.isPlaying = false
        now = at.addingTimeInterval(70)
        inner.emit(.update(browser))
        inner.emit(.update(music))
        #expect(try #require(last(events())).bundleIdentifier == "com.apple.Music")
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

    @Test func aTransportThatFailsAfterAStopReachesNoOtherPlayer() {
        let scripting = FakeSpotifyScripting()
        scripting.transportWorks = false
        scripting.holds = true
        let (source, inner, notices, _) = make(spotifyRunning: true, scripting: scripting)
        notices.post(notice(.playing))
        source.send(.pause)
        source.stop()
        scripting.answerHeld()
        #expect(inner.commands.isEmpty)
    }

    @Test func aSongWithTheSameTitleByAnotherArtistGetsItsOwnCover() async throws {
        let scripting = FakeSpotifyScripting()
        scripting.cover = ("Intro", URL(string: "https://example.com/a.jpg")!)
        let http = FakeHTTPClient()
        http.answer("https://example.com/a.jpg", with: Data([1]))
        http.answer("https://example.com/b.jpg", with: Data([2]))
        let (source, inner, notices, events) = make(spotifyRunning: true, scripting: scripting, http: http)
        inner.emit(.update(nil))
        func intro(by artist: String) -> SpotifyNotice {
            SpotifyNotice(state: .playing, title: "Intro", artist: artist, album: "Album", duration: 100, position: 0, at: Date())
        }
        notices.post(intro(by: "One"))
        await source.coverTask?.value
        #expect(try #require(last(events())).artwork == Data([1]))
        scripting.cover = ("Intro", URL(string: "https://example.com/b.jpg")!)
        notices.post(intro(by: "Two"))
        #expect(try #require(last(events())).artwork == nil)
        await source.coverTask?.value
        #expect(try #require(last(events())).artwork == Data([2]))
    }
}

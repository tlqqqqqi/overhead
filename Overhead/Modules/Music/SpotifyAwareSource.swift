import AppKit
import os

/// One `com.spotify.client.PlaybackStateChanged` notice: Spotify's own word on what it plays,
/// sent at once on every play, pause and song change.
struct SpotifyNotice: Equatable, Sendable {
    enum State: Equatable, Sendable { case playing, paused, stopped }

    static let bundleIdentifier = "com.spotify.client"
    static let name = Notification.Name("com.spotify.client.PlaybackStateChanged")

    var state: State
    var title: String?
    var artist: String?
    var album: String?
    /// Seconds.
    var duration: TimeInterval?
    /// Seconds into the song when the notice was sent.
    var position: TimeInterval?
    var at: Date

    init(state: State, title: String?, artist: String?, album: String?, duration: TimeInterval?, position: TimeInterval?, at: Date) {
        self.state = state
        self.title = title
        self.artist = artist
        self.album = album
        self.duration = duration
        self.position = position
        self.at = at
    }

    /// Spotify's keys (measured): "Player State" Playing/Paused/Stopped, "Name",
    /// "Artist", "Album", "Duration" in milliseconds, "Playback Position" in seconds.
    init?(userInfo: [AnyHashable: Any], at: Date) {
        let state: State
        switch userInfo["Player State"] as? String {
        case "Playing": state = .playing
        case "Paused": state = .paused
        case "Stopped": state = .stopped
        default: return nil
        }
        self.init(
            state: state,
            title: userInfo["Name"] as? String,
            artist: userInfo["Artist"] as? String,
            album: userInfo["Album"] as? String,
            duration: (userInfo["Duration"] as? NSNumber).map { $0.doubleValue / 1000 },
            position: (userInfo["Playback Position"] as? NSNumber)?.doubleValue,
            at: at
        )
    }
}

/// Where Spotify's notices come from: the distributed notification center in the app, a fake
/// in tests.
@MainActor
protocol SpotifyNotices: AnyObject {
    func start(_ handler: @escaping @MainActor (SpotifyNotice) -> Void)
    func stop()
}

@MainActor
final class DistributedSpotifyNotices: SpotifyNotices {
    private var observer: NSObjectProtocol?

    func start(_ handler: @escaping @MainActor (SpotifyNotice) -> Void) {
        stop()
        observer = DistributedNotificationCenter.default().addObserver(
            forName: SpotifyNotice.name, object: nil, queue: .main
        ) { note in
            guard let notice = SpotifyNotice(userInfo: note.userInfo ?? [:], at: Date()) else { return }
            MainActor.assumeIsolated { handler(notice) }
        }
    }

    func stop() {
        if let observer { DistributedNotificationCenter.default().removeObserver(observer) }
        observer = nil
    }
}

/// The system's now-playing reader with Spotify's own notices on top. The system record for
/// Spotify goes stale (it said playing at 0:21 while Spotify was paused at 0:54, and missed song
/// changes until a probe), so while Spotify is the player its latest notice decides the song,
/// the play state and the position; covers and shuffle still come from the system when the song
/// matches. Other players pass through untouched.
@MainActor
final class SpotifyAwareSource: NowPlayingSource {
    private let inner: NowPlayingSource
    private let notices: SpotifyNotices
    private var handler: (@MainActor (SourceEvent) -> Void)?
    private var reported: NowPlaying?
    private var notice: SpotifyNotice?
    private let scripting: SpotifyScripting
    /// Spotify's own shuffle, read through its scripting; nil until read or when not allowed.
    private var shuffle: SpotifyShuffleState?
    private var shown: NowPlaying?
    /// After a tap Spotify answers reads with the old value for a moment, so the tap's value
    /// shows at once and reads wait for one confirming read `confirmDelay` later.
    private var confirm: ShellCancellable?
    static let confirmDelay: TimeInterval = 1.5
    private let scheduler: ShellScheduling
    private let clock: () -> TimeInterval
    private let isSpotifyRunning: () -> Bool
    private let date: () -> Date
    private let http: HTTPClient
    /// One song, for its cover: titles alone repeat ("Intro").
    private struct Song: Equatable {
        var title: String?
        var artist: String?
        var album: String?
    }

    /// Spotify's own cover of `song` (its `artwork url`, downloaded): the system
    /// record is often stale for Spotify and the iTunes lookup misses smaller artists.
    private var cover: (song: Song, data: Data)?
    /// The song whose cover was last asked for, so a song is asked once.
    private var coverAskedFor: Song?
    /// The running cover download (tests await it).
    private(set) var coverTask: Task<Void, Never>?
    /// When Spotify last played (a playing notice, or the pause that ended playing).
    private var spotifyPlayedAt: Date?
    /// When each of the system's other players last played, as reports show it.
    private var systemPlayedAt: [String: Date] = [:]
    /// Bumped by every notice, taken seek and stop: a position read that started before the
    /// last bump may be older than what is shown, so it is dropped.
    private var noticeRevision = 0
    /// Counts starts and stops, so a command answered after a stop schedules nothing.
    private var session = 0
    /// A previous that restarts the song sends no notice (measured), so after a scripted
    /// previous or next Spotify's own position is read this long later.
    static let playbackReadDelay: TimeInterval = 0.5
    /// A seek made in Spotify sends no notice and the system record keeps a wrong position
    /// (measured), so while the widget is on screen Spotify's position is read this often.
    static let closePlaybackInterval: TimeInterval = 1.5
    /// A read that differs from the shown position by more than this moves the bar.
    static let positionTolerance: TimeInterval = 1
    private var closely = false
    private var playbackPoll: ShellCancellable?
    /// A position read is out; no second one is queued behind it.
    private var readingPlayback = false

    init(
        inner: NowPlayingSource,
        notices: SpotifyNotices,
        scripting: SpotifyScripting = AppleScriptSpotify(),
        scheduler: ShellScheduling = MainActorScheduler(),
        clock: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        http: HTTPClient = URLSessionHTTPClient(),
        isSpotifyRunning: @escaping () -> Bool = {
            !NSRunningApplication.runningApplications(withBundleIdentifier: SpotifyNotice.bundleIdentifier).isEmpty
        },
        date: @escaping () -> Date = Date.init
    ) {
        self.date = date
        self.inner = inner
        self.notices = notices
        self.scripting = scripting
        self.scheduler = scheduler
        self.clock = clock
        self.http = http
        self.isSpotifyRunning = isSpotifyRunning
    }

    func start(_ handler: @escaping @MainActor (SourceEvent) -> Void) {
        self.handler = handler
        session += 1
        notices.start { [weak self] in
            if $0.state == .playing || self?.notice?.state == .playing { self?.spotifyPlayedAt = $0.at }
            self?.noticeRevision += 1
            self?.notice = $0
            self?.emit()
            self?.readShuffle()
            self?.readCover()
        }
        inner.start { [weak self] event in
            guard let self else { return }
            if case .update(let track) = event {
                if let track, track.bundleIdentifier != SpotifyNotice.bundleIdentifier,
                   track.isPlaying || (self.reported?.isPlaying == true && self.reported?.bundleIdentifier == track.bundleIdentifier) {
                    self.systemPlayedAt[track.bundleIdentifier] = self.date()
                }
                self.reported = track
                self.emit()
            } else {
                self.handler?(event)
            }
        }
    }

    func stop() {
        inner.stop()
        notices.stop()
        handler = nil
        playbackRead?.cancel()
        playbackRead = nil
        playbackPoll?.cancel()
        playbackPoll = nil
        closely = false
        noticeRevision += 1
        session += 1
    }

    /// The system cannot set Spotify's shuffle, so while Spotify is the player shuffle goes
    /// through its scripting; every other command and player goes to the system.
    func send(_ command: NowPlayingCommand) {
        // The system record for Spotify can be empty while Spotify plays (every
        // command failed "not supported by the current now playing application"), so its own
        // scripting carries the transport; the system is the fallback.
        if command.isTransport, shownIsSpotify, isSpotifyRunning() {
            let session = session
            scripting.transport(command) { [weak self] done in
                guard let self else { return }
                guard done else {
                    // Late, after a stop or with another player shown, it would reach that player.
                    if self.session == session, self.handler != nil, self.shownIsSpotify { self.inner.send(command) }
                    return
                }
                if command == .previous || command == .next, self.session == session, self.handler != nil {
                    self.schedulePlaybackRead()
                }
            }
            return
        }
        if case .seek(let seconds) = command, shownIsSpotify, isSpotifyRunning() {
            return seekSpotify(to: seconds, command)
        }
        guard case .setShuffle(let on) = command, shownIsSpotify, isSpotifyRunning() else {
            return inner.send(command)
        }
        scripting.setShuffle(on) { [weak self] done in
            guard let self else { return }
            guard done else {
                self.handler?(.unsupported(command))
                return
            }
            self.shuffle = SpotifyShuffleState(isOn: on, isAllowed: self.shuffle?.isAllowed ?? true)
            self.emit()
            self.confirm?.cancel()
            self.confirm = self.scheduler.schedule(at: self.clock() + Self.confirmDelay) { [weak self] in
                self?.confirm = nil
                self?.readShuffle()
            }
        }
    }

    /// Spotify may send no notice on a seek, so a taken seek shows its target at once.
    private func seekSpotify(to seconds: TimeInterval, _ command: NowPlayingCommand) {
        scripting.setPosition(seconds) { [weak self] done in
            guard let self else { return }
            guard done else {
                self.handler?(.unsupported(command))
                return
            }
            if var notice = self.notice {
                notice.position = seconds
                notice.at = self.date()
                self.notice = notice
            }
            self.noticeRevision += 1
            self.emit()
        }
    }

    /// Reads Spotify's position once, a moment after a skip; it corrects the same song only
    /// (another song comes with its own notice).
    private func schedulePlaybackRead() {
        playbackRead?.cancel()
        playbackRead = scheduler.schedule(at: clock() + Self.playbackReadDelay) { [weak self] in
            self?.playbackRead = nil
            self?.readPlayback()
        }
    }

    /// Reads Spotify's position now and again every `closePlaybackInterval` while the widget
    /// is on screen.
    private func pollPlayback() {
        readPlayback()
        playbackPoll = scheduler.schedule(at: clock() + Self.closePlaybackInterval) { [weak self] in
            guard let self else { return }
            self.playbackPoll = nil
            if self.closely { self.pollPlayback() }
        }
    }

    /// Asks Spotify where it is; for the shown song, a position off by more than
    /// `positionTolerance` replaces the notice's. The play state stays with the notices.
    private func readPlayback() {
        guard handler != nil, shownIsSpotify, isSpotifyRunning(), !readingPlayback else { return }
        readingPlayback = true
        let revision = noticeRevision
        scripting.readPlayback { [weak self] answer in
            guard let self else { return }
            self.readingPlayback = false
            guard self.noticeRevision == revision, let answer, answer.state != .stopped, var notice = self.notice,
                  notice.state != .stopped, answer.name == notice.title else { return }
            let now = self.date()
            if let position = notice.position {
                let shown = position + (notice.state == .playing ? now.timeIntervalSince(notice.at) : 0)
                guard abs(shown - answer.position) > Self.positionTolerance else { return }
            }
            notice.position = answer.position
            notice.at = now
            self.notice = notice
            self.emit()
        }
    }

    private var playbackRead: ShellCancellable?

    func refresh() {
        inner.refresh()
        readShuffle()
    }

    func watchClosely(_ on: Bool) {
        inner.watchClosely(on)
        if on { readShuffle() }
        guard on != closely else { return }
        closely = on
        playbackPoll?.cancel()
        playbackPoll = nil
        if on { pollPlayback() }
    }

    /// Asks Spotify for the playing song's cover once per song; used only when Spotify's
    /// answer names the song its notice named.
    private func readCover() {
        guard let notice, let title = notice.title, notice.state != .stopped, Self.song(notice) != coverAskedFor,
              isSpotifyRunning() else { return }
        let song = Self.song(notice)
        coverAskedFor = song
        AdapterSource.log.info("cover asked for \(title, privacy: .public)")
        scripting.readCover { [weak self] answer in
            AdapterSource.log.info("cover answer \(answer.map { "\($0.name) \($0.url.absoluteString)" } ?? "none", privacy: .public)")
            guard let self, let answer, answer.name == title, self.notice.map(Self.song) == song else { return }
            self.coverTask?.cancel()
            let http = self.http
            self.coverTask = Task { [weak self] in
                var data: Data?
                for url in Self.coverURLs(for: answer.url) where !Task.isCancelled {
                    data = try? await http.get(url)
                    if data != nil { break }
                }
                AdapterSource.log.info("cover download \(data.map { "\($0.count) bytes" } ?? "failed", privacy: .public)")
                guard let data, !Task.isCancelled, let self, self.notice.map(Self.song) == song else { return }
                self.cover = (song, data)
                self.emit()
            }
        }
    }

    private static func song(_ notice: SpotifyNotice) -> Song {
        Song(title: notice.title, artist: notice.artist, album: notice.album)
    }

    /// Where to fetch a cover: Spotify's image mirrors first, then the address Spotify gave.
    /// i.scdn.co is unreachable on some connections (TLS cut) while the mirrors
    /// serve the same image.
    static func coverURLs(for url: URL) -> [URL] {
        guard url.host() == "i.scdn.co", url.path().hasPrefix("/image/") else { return [url] }
        let mirrors = ["image-cdn-ak.spotifycdn.com", "image-cdn-fa.spotifycdn.com"].compactMap { host in
            URL(string: "https://\(host)\(url.path())")
        }
        return mirrors + [url]
    }

    private var shownIsSpotify: Bool { shown?.bundleIdentifier == SpotifyNotice.bundleIdentifier }

    /// Shuffle changed inside Spotify sends no notice, so it is read on every notice, on a
    /// refresh and when the widget opens. Never when Spotify is not running: a script would
    /// launch it.
    private func readShuffle() {
        guard shownIsSpotify, isSpotifyRunning(), confirm == nil else { return }
        scripting.readShuffle { [weak self] state in
            guard let self, self.confirm == nil, state != self.shuffle else { return }
            self.shuffle = state
            self.emit()
        }
    }

    private func emit() {
        // A paused Spotify the system has not picked up yet (just opened) is still the player;
        // one that quit is not.
        // Nor does one that quit take the place of another app the system still reports.
        let otherApp = reported.map { $0.bundleIdentifier != SpotifyNotice.bundleIdentifier } ?? false
        let notice = notice.flatMap { notice in
            if isSpotifyRunning() { return notice }
            return !otherApp && (notice.state == .playing || reported != nil) ? notice : nil
        }
        // A Spotify that quit without a stopped notice never displaces a player still there.
        let spotifyPlayedLast = isSpotifyRunning() && spotifyPlayedAt.map { spotify in
            guard let bundle = reported?.bundleIdentifier, let system = systemPlayedAt[bundle] else { return true }
            return spotify > system
        } ?? false
        var track = Self.merge(
            reported: reported, notice: notice, pausedCounts: reported == nil && notice != nil,
            spotifyPlayedLast: spotifyPlayedLast
        )
        if let shuffle, track?.bundleIdentifier == SpotifyNotice.bundleIdentifier {
            track = Self.applying(shuffle, to: track)
        }
        if var withCover = track, withCover.bundleIdentifier == SpotifyNotice.bundleIdentifier,
           withCover.artwork == nil, let cover, notice.map(Self.song) == cover.song, cover.song.title == withCover.title {
            withCover.artwork = cover.data
            withCover.artworkMimeType = nil
            track = withCover
        }
        shown = track
        handler?(.update(track))
    }

    /// Spotify's scripted shuffle over the system's: its state, and the shuffle command offered
    /// only where the playing context allows it.
    private static func applying(_ shuffle: SpotifyShuffleState, to track: NowPlaying?) -> NowPlaying? {
        guard var track else { return nil }
        let id = NowPlayingCommand.setShuffle(true).commandID
        track.shuffle = shuffle.isOn ? .tracks : .off
        if var commands = track.supportedCommands {
            if shuffle.isAllowed { commands.insert(id) } else { commands.remove(id) }
            track.supportedCommands = commands
        }
        // Scripting answered, so it can set the position too, whatever the system lists.
        track.scriptedCommands.insert(NowPlayingCommand.seek(0).commandID)
        return track
    }

    /// `pausedCounts`: with no system record, a paused notice still shows (Spotify runs).
    /// `spotifyPlayedLast`: Spotify played after the system's other player did, so with both
    /// paused Spotify is shown.
    static func merge(
        reported: NowPlaying?, notice: SpotifyNotice?, pausedCounts: Bool = false, spotifyPlayedLast: Bool = false
    ) -> NowPlaying? {
        guard let notice else { return reported }
        let reportedIsSpotify = reported?.bundleIdentifier == SpotifyNotice.bundleIdentifier
        if notice.state == .stopped { return reportedIsSpotify ? nil : reported }
        if let reported, !reportedIsSpotify {
            // Another app has the system's attention; Spotify takes over by playing while that
            // app is paused, or, both paused, by having played last.
            if reported.isPlaying { return reported }
            return notice.state == .playing || spotifyPlayedLast ? track(from: notice, system: nil) : reported
        }
        if reported == nil, notice.state != .playing, !pausedCounts { return nil }
        return track(from: notice, system: reported)
    }

    private static func track(from notice: SpotifyNotice, system: NowPlaying?) -> NowPlaying? {
        guard let title = notice.title ?? system?.title else { return nil }
        let sameSong = system?.title == title && (notice.artist == nil || system?.artist == notice.artist)
        let playing = notice.state == .playing
        return NowPlaying(
            title: title,
            artist: notice.artist ?? (sameSong ? system?.artist : nil),
            album: notice.album ?? (sameSong ? system?.album : nil),
            bundleIdentifier: SpotifyNotice.bundleIdentifier,
            artwork: sameSong ? system?.artwork : nil,
            artworkMimeType: sameSong ? system?.artworkMimeType : nil,
            duration: notice.duration ?? (sameSong ? system?.duration : nil),
            elapsed: notice.position,
            playbackRate: playing ? 1 : 0,
            timestamp: notice.at,
            isPlaying: playing,
            shuffle: system?.shuffle ?? .unknown,
            supportedCommands: system?.supportedCommands
        )
    }
}

/// Spotify's shuffle as its scripting reports it.
struct SpotifyShuffleState: Equatable, Sendable {
    /// `shuffling`.
    var isOn: Bool
    /// `shuffling enabled`: whether the playing context can shuffle at all.
    var isAllowed: Bool
}

/// Spotify's AppleScript dictionary: the app in the app, a fake in tests. Answers arrive on the
/// main actor; nil when Spotify could not be asked (not running, or Automation not allowed).
@MainActor
protocol SpotifyScripting: AnyObject {
    func readShuffle(_ done: @escaping @MainActor (SpotifyShuffleState?) -> Void)
    /// Answers whether Spotify took the set. Not its state: right after a set Spotify still
    /// reports the old value.
    func setShuffle(_ on: Bool, _ done: @escaping @MainActor (Bool) -> Void)
    /// Sets `player position` (seconds); answers whether Spotify took it.
    func setPosition(_ seconds: TimeInterval, _ done: @escaping @MainActor (Bool) -> Void)
    /// The current track's name and `artwork url`; nil when Spotify cannot be asked.
    func readCover(_ done: @escaping @MainActor ((name: String, url: URL)?) -> Void)
    /// `player state`, `player position` and the current track's name; nil when Spotify cannot
    /// be asked.
    func readPlayback(_ done: @escaping @MainActor (SpotifyPlayback?) -> Void)
    /// Play, pause, next or previous; answers whether Spotify took it.
    func transport(_ command: NowPlayingCommand, _ done: @escaping @MainActor (Bool) -> Void)
}

/// Runs short scripts against Spotify off the main thread, one at a time. Each script checks
/// that Spotify runs first, so it never launches it. The first use asks for Automation
/// permission (NSAppleEventsUsageDescription); until allowed, every answer is nil.
@MainActor
final class AppleScriptSpotify: SpotifyScripting {
    private nonisolated static let app = #"application id "com.spotify.client""#
    private nonisolated static let separator: Character = "\u{1F}"
    private let queue = DispatchQueue(label: "Overhead.SpotifyScripting")
    private let runner: OsascriptRunner

    init(runner: OsascriptRunner = OsascriptRunner(onAutomation: PermissionLog.shared.recorder(.automationSpotify))) {
        self.runner = runner
    }

    func readShuffle(_ done: @escaping @MainActor (SpotifyShuffleState?) -> Void) {
        run("""
        if \(Self.app) is running then
            tell \(Self.app) to return (shuffling as text) & (ASCII character 31) & (shuffling enabled as text)
        end if
        """, parse: Self.parseShuffle, done)
    }

    func setShuffle(_ on: Bool, _ done: @escaping @MainActor (Bool) -> Void) {
        run("""
        if \(Self.app) is running then
            tell \(Self.app) to set shuffling to \(on)
            return true
        end if
        """, parse: Self.parseConfirmation) { done($0 == true) }
    }

    func readCover(_ done: @escaping @MainActor ((name: String, url: URL)?) -> Void) {
        run("""
        if \(Self.app) is running then
            tell \(Self.app) to return (name of current track) & (ASCII character 31) & (artwork url of current track)
        end if
        """, parse: Self.parseCover) { (cover: SpotifyCover?) in done(cover.map { ($0.name, $0.url) }) }
    }

    /// The position goes as whole milliseconds: a real as text follows the user's decimal
    /// separator.
    func readPlayback(_ done: @escaping @MainActor (SpotifyPlayback?) -> Void) {
        run("""
        if \(Self.app) is running then
            tell \(Self.app) to return (player state as text) & (ASCII character 31) & ((round (player position * 1000)) as integer as text) & (ASCII character 31) & (name of current track)
        end if
        """, parse: Self.parsePlayback, done)
    }

    /// `player state`, the position in milliseconds and the track's name, split by ASCII 31.
    nonisolated static func parsePlayback(_ text: String) -> SpotifyPlayback? {
        let fields = Self.fields(text)
        guard fields.count == 3, let millis = Int(fields[1]) else { return nil }
        let state: SpotifyNotice.State
        switch fields[0] {
        case "playing": state = .playing
        case "paused": state = .paused
        case "stopped": state = .stopped
        default: return nil
        }
        return SpotifyPlayback(state: state, position: TimeInterval(millis) / 1000, name: fields[2])
    }

    func transport(_ command: NowPlayingCommand, _ done: @escaping @MainActor (Bool) -> Void) {
        let verb: String
        switch command {
        case .play: verb = "play"
        case .pause: verb = "pause"
        case .next: verb = "next track"
        case .previous: verb = "previous track"
        default: return done(false)
        }
        run("""
        if \(Self.app) is running then
            tell \(Self.app) to \(verb)
            return true
        end if
        """, parse: Self.parseConfirmation) { done($0 == true) }
    }

    func setPosition(_ seconds: TimeInterval, _ done: @escaping @MainActor (Bool) -> Void) {
        let position = String(format: "%.3f", locale: Locale(identifier: "en_US_POSIX"), max(seconds, 0))
        run("""
        if \(Self.app) is running then
            tell \(Self.app) to set player position to \(position)
            return true
        end if
        """, parse: Self.parseConfirmation) { done($0 == true) }
    }

    /// `shuffling` and `shuffling enabled`, split by ASCII 31.
    nonisolated static func parseShuffle(_ text: String) -> SpotifyShuffleState? {
        let fields = Self.fields(text)
        guard fields.count == 2, let on = flag(fields[0]), let allowed = flag(fields[1]) else { return nil }
        return SpotifyShuffleState(isOn: on, isAllowed: allowed)
    }

    /// The current track's name and https `artwork url`, split by ASCII 31.
    nonisolated static func parseCover(_ text: String) -> SpotifyCover? {
        let fields = Self.fields(text)
        guard fields.count == 2, let url = URL(string: fields[1]), url.scheme == "https" else { return nil }
        return SpotifyCover(name: fields[0], url: url)
    }

    /// A command script's "true"; anything else means Spotify was not asked.
    nonisolated static func parseConfirmation(_ text: String) -> Bool? {
        Self.fields(text) == ["true"] ? true : nil
    }

    private nonisolated static func fields(_ text: String) -> [String] {
        var text = text
        if text.hasSuffix("\n") { text.removeLast() }
        return text.split(separator: separator, omittingEmptySubsequences: false).map(String.init)
    }

    private nonisolated static func flag(_ text: String) -> Bool? {
        ["true": true, "false": false][text]
    }

    private func run<T: Sendable>(
        _ source: String,
        parse: @escaping @Sendable (String) -> T?,
        _ done: @escaping @MainActor (T?) -> Void
    ) {
        let runner = runner
        queue.async {
            let answer = runner.run(source).flatMap(parse)
            DispatchQueue.main.async { done(answer) }
        }
    }
}

extension NowPlayingCommand {
    /// Play, pause, next or previous.
    var isTransport: Bool {
        switch self {
        case .play, .pause, .next, .previous: true
        default: false
        }
    }
}

/// Spotify's answer about what it plays and where.
struct SpotifyPlayback: Equatable, Sendable {
    var state: SpotifyNotice.State
    /// Seconds.
    var position: TimeInterval
    var name: String
}

/// Spotify's answer about the current track's cover.
struct SpotifyCover: Sendable {
    var name: String
    var url: URL
}

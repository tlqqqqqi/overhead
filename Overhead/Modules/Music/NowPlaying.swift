import Foundation

/// What the Mac's now-playing app reports: one track, whichever app plays it.
struct NowPlaying: Equatable, Sendable {
    enum Shuffle: Equatable, Sendable {
        case unknown, off, albums, tracks

        var isOn: Bool { self == .albums || self == .tracks }
    }

    var title: String
    var artist: String?
    var album: String?
    /// The app playing it.
    var bundleIdentifier: String
    var artwork: Data?
    var artworkMimeType: String?
    /// Seconds; nil when unknown (a live stream).
    var duration: TimeInterval?
    /// Seconds into the track at `timestamp`.
    var elapsed: TimeInterval?
    var playbackRate: Double?
    var timestamp: Date?
    var isPlaying: Bool
    var shuffle: Shuffle = .unknown
    /// The MRCommand ids the player takes now (0 play, 1 pause, 4 next, 5 previous, 26 shuffle);
    /// nil when the player does not say.
    var supportedCommands: Set<Int>? = nil
    /// MRCommand ids the player takes through its own scripting, outside the system's list
    /// (Spotify's seek).
    var scriptedCommands: Set<Int> = []

    /// Same app, same title, artist and album: the same track.
    var trackKey: String {
        [bundleIdentifier, title, artist ?? "", album ?? ""].joined(separator: "\u{1F}")
    }

    /// Seconds into the track at `now`: elapsed plus what the rate played since `timestamp`,
    /// within the track. Frozen when paused; nil when the length or position is unknown.
    func position(at now: Date) -> TimeInterval? {
        guard let duration, duration > 0, let elapsed else { return nil }
        let rate = isPlaying ? (playbackRate ?? 0) : 0
        let played = timestamp.map { rate * now.timeIntervalSince($0) } ?? 0
        return min(max(elapsed + played, 0), duration)
    }
}

/// What the module can ask the playing app to do. Play and pause are explicit, never a toggle:
/// a toggle sent on a stale state does the opposite of what the button showed.
enum NowPlayingCommand: Hashable, Sendable {
    case play, pause, next, previous
    case setShuffle(Bool)
    /// To this many seconds into the track.
    case seek(TimeInterval)
}

/// Why a source gave up.
enum SourceFailure: Equatable, Sendable {
    /// The adapter's files are not in the app (not vendored yet, or removed).
    case unavailable
    /// The process could not be started.
    case couldNotLaunch
    /// The adapter exited with a non-zero status: it is likely broken, so it is not restarted.
    case stopped(status: Int32)
}

/// What a source reports.
enum SourceEvent: Equatable, Sendable {
    /// The current track, or nil when nothing is playing.
    case update(NowPlaying?)
    case failed(SourceFailure)
    /// The player refused a command (YouTube in a browser refuses next and previous).
    case unsupported(NowPlayingCommand)
}

/// Where now-playing data comes from: the adapter in the app, a fake in tests.
@MainActor
protocol NowPlayingSource: AnyObject {
    /// Starts reporting; events arrive on the main actor. Calling it again restarts.
    func start(_ handler: @escaping @MainActor (SourceEvent) -> Void)
    func stop()
    /// Fire and forget: the adapter reports no result; the effect arrives as an update.
    func send(_ command: NowPlayingCommand)
    /// Reads the state once from the player and reports it as an update (nothing when the read
    /// fails). Used to reconcile after a tap and to re-read a missing cover.
    func refresh()
    /// While on, the player is checked often (the widget is on screen); off, rarely.
    func watchClosely(_ on: Bool)
}

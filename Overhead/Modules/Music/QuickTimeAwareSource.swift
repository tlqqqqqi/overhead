import AppKit
import AVFoundation
import os

/// One read of QuickTime Player: its playing document, else its front one.
struct QuickTimeState: Equatable, Sendable {
    static let bundleIdentifier = "com.apple.QuickTimePlayerX"

    /// The document's name, with its extension.
    var name: String
    var isPlaying: Bool
    /// Seconds.
    var currentTime: TimeInterval
    /// Seconds.
    var duration: TimeInterval
    /// The movie's POSIX path; nil for an unsaved recording.
    var path: String?
}

/// QuickTime Player's AppleScript dictionary: the app in the app, a fake in tests. Answers
/// arrive on the main actor.
@MainActor
protocol QuickTimeScripting: AnyObject {
    /// Nil when QuickTime has no document, is not running, or Automation is not allowed.
    func read(_ done: @escaping @MainActor (QuickTimeState?) -> Void)
    /// `play` or `pause` the document named `document`; answers whether QuickTime took it.
    func setPlaying(_ on: Bool, document: String, _ done: @escaping @MainActor (Bool) -> Void)
    /// Sets `current time` (seconds) of the document named `document`.
    func setTime(_ seconds: TimeInterval, document: String, _ done: @escaping @MainActor (Bool) -> Void)
}

/// Whether QuickTime Player runs, and word when it launches or quits.
@MainActor
protocol QuickTimeLaunches: AnyObject {
    func isRunning() -> Bool
    func start(_ handler: @escaping @MainActor (Bool) -> Void)
    func stop()
}

/// A still of a video, as image data.
protocol VideoFrameMaking: Sendable {
    func frame(of path: String, duration: TimeInterval) async -> Data?
}

/// The system's reader (with Spotify's corrections) plus QuickTime Player, which never reports
/// to the system now-playing record (measured). QuickTime is read through its
/// scripting while it runs: every second while the widget is on screen, every 3 s otherwise,
/// never while it is not running.
@MainActor
final class QuickTimeAwareSource: NowPlayingSource {
    enum Pick: Equatable, Sendable { case inner, quickTime }

    static let closeInterval: TimeInterval = 1
    static let farInterval: TimeInterval = 3

    private let inner: NowPlayingSource
    private let scripting: QuickTimeScripting
    private let launches: QuickTimeLaunches
    private let frames: VideoFrameMaking
    private let scheduler: ShellScheduling
    private let clock: () -> TimeInterval
    private let date: () -> Date
    private var handler: (@MainActor (SourceEvent) -> Void)?

    private var reported: NowPlaying?
    private var innerSince: Date?
    private var video: QuickTimeState?
    private var videoReadAt = Date.distantPast
    private var videoSince: Date?
    private var last: Pick = .inner
    private var shown: NowPlaying?
    private var closely = false
    private var poll: ShellCancellable?
    private var logged: String?
    /// The frame of the file at `path`.
    private var frame: (path: String, data: Data)?
    private var frameAskedFor: String?
    /// The running frame generation (tests await it).
    private(set) var frameTask: Task<Void, Never>?

    init(
        inner: NowPlayingSource,
        scripting: QuickTimeScripting = AppleScriptQuickTime(),
        launches: QuickTimeLaunches = WorkspaceQuickTimeLaunches(),
        frames: VideoFrameMaking = AssetVideoFrames(),
        scheduler: ShellScheduling = MainActorScheduler(),
        clock: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        date: @escaping () -> Date = Date.init
    ) {
        self.inner = inner
        self.scripting = scripting
        self.launches = launches
        self.frames = frames
        self.scheduler = scheduler
        self.clock = clock
        self.date = date
    }

    func start(_ handler: @escaping @MainActor (SourceEvent) -> Void) {
        self.handler = handler
        inner.start { [weak self] event in
            guard let self else { return }
            if case .update(let track) = event {
                if track?.isPlaying == true {
                    if self.reported?.isPlaying != true || self.reported?.trackKey != track?.trackKey {
                        self.innerSince = self.date()
                    }
                } else {
                    self.innerSince = nil
                }
                self.reported = track
                self.emit()
            } else {
                self.handler?(event)
            }
        }
        launches.start { [weak self] running in
            guard let self else { return }
            if running {
                self.read()
                self.schedulePoll()
            } else {
                self.poll?.cancel()
                self.poll = nil
                self.video = nil
                self.videoSince = nil
                self.emit()
            }
        }
        if launches.isRunning() {
            read()
            schedulePoll()
        }
    }

    func stop() {
        inner.stop()
        launches.stop()
        poll?.cancel()
        poll = nil
        frameTask?.cancel()
        handler = nil
    }

    func send(_ command: NowPlayingCommand) {
        guard shown?.bundleIdentifier == QuickTimeState.bundleIdentifier, let name = video?.name else {
            return inner.send(command)
        }
        let taken: @MainActor (Bool) -> Void = { [weak self] done in
            guard let self else { return }
            AdapterSource.log.info("QuickTime \(String(describing: command), privacy: .public) \(done ? "taken" : "failed", privacy: .public)")
            guard done else { return self.handler?(.unsupported(command)) ?? () }
            if var video = self.video {
                self.video = Self.applying(command, to: video, elapsedNow: self.elapsedNow(of: video))
                video = self.video!
                if video.isPlaying, self.videoSince == nil { self.videoSince = self.date() }
                if !video.isPlaying { self.videoSince = nil }
                self.videoReadAt = self.date()
            }
            self.emit()
            self.read()
        }
        switch command {
        case .play: scripting.setPlaying(true, document: name, taken)
        case .pause: scripting.setPlaying(false, document: name, taken)
        case .seek(let seconds): scripting.setTime(seconds, document: name, taken)
        default: inner.send(command)
        }
    }

    func refresh() {
        inner.refresh()
        if launches.isRunning() { read() }
    }

    func watchClosely(_ on: Bool) {
        inner.watchClosely(on)
        closely = on
        guard launches.isRunning() else { return }
        if on { read() }
        schedulePoll()
    }

    // MARK: reading

    private func schedulePoll() {
        poll?.cancel()
        let interval = closely ? Self.closeInterval : Self.farInterval
        poll = scheduler.schedule(at: clock() + interval) { [weak self] in
            guard let self else { return }
            self.poll = nil
            guard self.launches.isRunning() else { return }
            self.read()
            self.schedulePoll()
        }
    }

    /// A read is out: no other is queued behind it, so a blocked QuickTime or a pending
    /// Automation prompt cannot pile reads up.
    private var reading = false

    private func read() {
        guard !reading else { return }
        reading = true
        scripting.read { [weak self] state in
            guard let self else { return }
            self.reading = false
            let summary = state.map { "\($0.name) playing=\($0.isPlaying) at \(Int($0.currentTime))s" } ?? "nothing"
            let key = state.map { "\($0.name) \($0.isPlaying)" } ?? "nothing"
            if key != self.logged {
                self.logged = key
                AdapterSource.log.info("QuickTime read: \(summary, privacy: .public)")
            }
            if state?.isPlaying == true {
                if self.video?.isPlaying != true || self.video?.name != state?.name { self.videoSince = self.date() }
            } else {
                self.videoSince = nil
            }
            self.video = state
            self.videoReadAt = self.date()
            self.makeFrame()
            self.emit()
        }
    }

    private func elapsedNow(of video: QuickTimeState) -> TimeInterval {
        guard video.isPlaying else { return video.currentTime }
        return min(video.currentTime + date().timeIntervalSince(videoReadAt), video.duration)
    }

    private func makeFrame() {
        guard let video, let path = video.path, path != frameAskedFor else { return }
        frameAskedFor = path
        let frames = self.frames
        let duration = video.duration
        frameTask?.cancel()
        frameTask = Task { [weak self] in
            let data = await frames.frame(of: path, duration: duration)
            guard let data, !Task.isCancelled, let self else { return }
            self.frame = (path, data)
            self.emit()
        }
    }

    private func emit() {
        let pick = Self.pick(
            inner: reported?.isPlaying, innerSince: innerSince,
            quickTime: video?.isPlaying, quickTimeSince: videoSince, last: last
        )
        last = pick
        var track = reported
        if pick == .quickTime, let video {
            let artwork = frame?.path == video.path ? frame?.data : nil
            track = Self.track(from: video, at: videoReadAt, artwork: artwork)
        }
        shown = track
        handler?(.update(track))
    }

    // MARK: pure rules

    /// Who is shown. `inner` / `quickTime`: nil when absent, else whether it plays.
    /// A playing one beats a paused or absent one; when both play, the later start wins; when
    /// both are paused (or start together), whichever was shown last stays.
    static func pick(inner: Bool?, innerSince: Date?, quickTime: Bool?, quickTimeSince: Date?, last: Pick) -> Pick {
        guard let quickTime else { return .inner }
        guard let inner else { return .quickTime }
        switch (inner, quickTime) {
        case (false, true): return .quickTime
        case (true, false): return .inner
        case (false, false): return last
        case (true, true):
            let a = innerSince ?? .distantPast, b = quickTimeSince ?? .distantPast
            return a == b ? last : (b > a ? .quickTime : .inner)
        }
    }

    static func track(from video: QuickTimeState, at: Date, artwork: Data?) -> NowPlaying {
        let title = (video.name as NSString).deletingPathExtension
        return NowPlaying(
            title: title.isEmpty ? video.name : title,
            artist: "QuickTime Player",
            album: nil,
            bundleIdentifier: QuickTimeState.bundleIdentifier,
            artwork: artwork,
            artworkMimeType: nil,
            duration: video.duration > 0 ? video.duration : nil,
            elapsed: video.currentTime,
            playbackRate: video.isPlaying ? 1 : 0,
            timestamp: at,
            isPlaying: video.isPlaying,
            supportedCommands: [
                NowPlayingCommand.play.commandID, NowPlayingCommand.pause.commandID, NowPlayingCommand.seek(0).commandID,
            ]
        )
    }

    /// The state a taken command leaves, shown before the re-read confirms it.
    static func applying(_ command: NowPlayingCommand, to video: QuickTimeState, elapsedNow: TimeInterval) -> QuickTimeState {
        var video = video
        switch command {
        case .play: video.isPlaying = true; video.currentTime = elapsedNow
        case .pause: video.isPlaying = false; video.currentTime = elapsedNow
        case .seek(let seconds): video.currentTime = min(max(seconds, 0), video.duration)
        default: break
        }
        return video
    }
}

/// QuickTime's launches and quits from the workspace notification center.
@MainActor
final class WorkspaceQuickTimeLaunches: QuickTimeLaunches {
    private var observers: [NSObjectProtocol] = []

    func isRunning() -> Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: QuickTimeState.bundleIdentifier).isEmpty
    }

    func start(_ handler: @escaping @MainActor (Bool) -> Void) {
        stop()
        let center = NSWorkspace.shared.notificationCenter
        for (name, running) in [
            (NSWorkspace.didLaunchApplicationNotification, true),
            (NSWorkspace.didTerminateApplicationNotification, false),
        ] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { note in
                let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                guard app?.bundleIdentifier == QuickTimeState.bundleIdentifier else { return }
                MainActor.assumeIsolated { handler(running) }
            })
        }
    }

    func stop() {
        observers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
        observers = []
    }
}

/// A frame at about 10% into the video, at most 600 px, as JPEG.
struct AssetVideoFrames: VideoFrameMaking {
    func frame(of path: String, duration: TimeInterval) async -> Data? {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: URL(filePath: path)))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 600, height: 600)
        let time = CMTime(seconds: max(duration, 0) * 0.1, preferredTimescale: 600)
        guard let image = try? await generator.image(at: time).image else { return nil }
        return NSBitmapImageRep(cgImage: image).representation(using: .jpeg, properties: [.compressionFactor: 0.8])
    }
}

/// Runs short scripts against QuickTime Player through osascript off the main thread, one at a
/// time. Each checks that QuickTime runs first, so it never launches it. The first use asks for
/// Automation permission; until allowed, reads answer nil.
@MainActor
final class AppleScriptQuickTime: QuickTimeScripting {
    private nonisolated static let app = #"application id "com.apple.QuickTimePlayerX""#
    private nonisolated static let separator: Character = "\u{1F}"
    private let queue = DispatchQueue(label: "Overhead.QuickTimeScripting")
    private let runner: OsascriptRunner

    init(runner: OsascriptRunner = OsascriptRunner(onAutomation: PermissionLog.shared.recorder(.automationQuickTime))) {
        self.runner = runner
    }

    func read(_ done: @escaping @MainActor (QuickTimeState?) -> Void) {
        // Times go out as integer milliseconds: a real's text form follows the locale ("12,5").
        run("""
        if \(Self.app) is running then
            tell \(Self.app)
                if (count of documents) is 0 then return ""
                set d to missing value
                repeat with x in documents
                    if playing of x then
                        set d to contents of x
                        exit repeat
                    end if
                end repeat
                if d is missing value then set d to document 1
                set p to ""
                try
                    set p to POSIX path of (file of d)
                end try
                set s to ASCII character 31
                set t to (round ((current time of d) * 1000)) as text
                set u to (round ((duration of d) * 1000)) as text
                return (name of d) & s & ((playing of d) as text) & s & t & s & u & s & p
            end tell
        end if
        return ""
        """, parse: Self.parse, done)
    }

    func setPlaying(_ on: Bool, document: String, _ done: @escaping @MainActor (Bool) -> Void) {
        run("""
        if \(Self.app) is running then
            tell \(Self.app) to \(on ? "play" : "pause") document \(Self.quoted(document))
            return true
        end if
        """, parse: { $0 == "true" ? true : nil }) { done($0 == true) }
    }

    func setTime(_ seconds: TimeInterval, document: String, _ done: @escaping @MainActor (Bool) -> Void) {
        let time = String(format: "%.3f", locale: Locale(identifier: "en_US_POSIX"), max(seconds, 0))
        run("""
        if \(Self.app) is running then
            tell \(Self.app) to set current time of document \(Self.quoted(document)) to \(time)
            return true
        end if
        """, parse: { $0 == "true" ? true : nil }) { done($0 == true) }
    }

    /// An AppleScript string literal.
    nonisolated static func quoted(_ text: String) -> String {
        "\"" + text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    /// The read script's answer: name, playing, time ms, duration ms, path, split by ASCII 31.
    nonisolated static func parse(_ text: String) -> QuickTimeState? {
        var text = text
        if text.hasSuffix("\n") { text.removeLast() }
        let fields = text.split(separator: separator, omittingEmptySubsequences: false).map(String.init)
        guard fields.count == 5,
              let playing = ["true": true, "false": false][fields[1]],
              let time = milliseconds(fields[2]),
              let duration = milliseconds(fields[3])
        else { return nil }
        return QuickTimeState(
            name: fields[0], isPlaying: playing, currentTime: time, duration: duration,
            path: fields[4].isEmpty ? nil : fields[4]
        )
    }

    private nonisolated static func milliseconds(_ text: String) -> TimeInterval? {
        Double(text.replacingOccurrences(of: ",", with: ".")).map { $0 / 1000 }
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

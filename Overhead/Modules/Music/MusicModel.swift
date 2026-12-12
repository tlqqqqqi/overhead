import AppKit
import Observation
import SwiftUI

/// The music module's state and rules: what plays, since when it is paused, which track was
/// announced, and the widget's mode. The source and the audio outputs are injected, so every
/// rule is tested with fakes and a manual clock.
@MainActor
@Observable
final class MusicModel {
    enum Status: Equatable {
        /// Started, no report yet.
        case loading
        case ready
        case failed(SourceFailure)
    }

    /// What the widget's lower row shows.
    enum Mode: Equatable {
        case controls
        /// The output device list, in place of the controls.
        case devices
    }

    /// What the closed notch shows; a change is reported to the shell.
    struct Live: Equatable {
        var isPlaying: Bool
        var pausedSince: TimeInterval?
        var artwork: ObjectIdentifier?
        var tint: Color
    }

    static let peekKey = "music.track"

    private(set) var status: Status = .loading
    private(set) var track: NowPlaying?
    private(set) var artwork: NSImage?
    private(set) var pausedSince: TimeInterval?
    private(set) var mode: Mode = .controls
    private(set) var devices: [AudioOutputDevice] = []
    private(set) var currentDevice: AudioOutputDevice.ID?
    /// The feature hue: the artwork's tint when there is a cover, else the music hue.
    private(set) var tint: Color = Palette.music

    @ObservationIgnored private let source: NowPlayingSource
    @ObservationIgnored private let outputs: AudioOutputs
    @ObservationIgnored private let resolver: ArtworkResolving?
    @ObservationIgnored var now: () -> TimeInterval = { 0 }
    @ObservationIgnored var onLiveChange: () -> Void = {}
    /// Wall-clock time for the track position; tests replace it.
    @ObservationIgnored var date: () -> Date = Date.init
    /// Runs `fire` after `delay` seconds; tests replace it to fire by hand.
    @ObservationIgnored var after: (TimeInterval, @escaping @MainActor () -> Void) -> Void = { delay, fire in
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(delay))
            fire()
        }
    }
    /// The state a tap asked for and when its hold ends. Until then a disagreeing report is a
    /// stale echo and is overridden; an agreeing one ends the hold early.
    private var pendingPlay: (playing: Bool, until: TimeInterval)?
    @ObservationIgnored private var tapGeneration = 0
    @ObservationIgnored var onPeek: (PeekItem) -> Void = { _ in }
    @ObservationIgnored private var hasReported = false
    @ObservationIgnored private var announcedTrack: String?
    @ObservationIgnored private(set) var visibility: ModuleVisibility = .hidden
    /// The running online cover lookup, if any (tests await it).
    @ObservationIgnored private(set) var lookupTask: Task<Void, Never>?
    /// The player's bytes behind the shown cover; nil when none is shown or it was looked up.
    @ObservationIgnored private var playerArtwork: Data?
    /// Bumped on every track change and player cover, so stale re-reads do nothing.
    @ObservationIgnored private var rereadGeneration = 0

    init(source: NowPlayingSource, outputs: AudioOutputs, artwork: ArtworkResolving? = nil) {
        self.source = source
        self.outputs = outputs
        resolver = artwork
    }

    /// How long a tap's state wins over disagreeing reports. Browsers and Spotify report a
    /// play or pause to the system seconds late, so the hold is long and an
    /// agreeing report ends it early.
    static let playHold: TimeInterval = 4.5
    /// When the player is read during the hold: an agreeing answer ends the hold early, so a
    /// working tap is confirmed even when the stream missed it.
    static let confirmReads: [TimeInterval] = [0.5, 1, 2, 3, 4]
    /// When the state is read once more after a tap, just after the hold. The tap stays shown
    /// until this read (or any report) answers.
    static let reconcileDelay: TimeInterval = 5
    /// A read after the hold that does not answer by then gives way to the reported state.
    static let reconcileTimeout: TimeInterval = 1

    /// What the play/pause button and the notch show: a tap's state during its hold, else the
    /// reported one. The adapter reports "playing" in its own line, sometimes late.
    var isPlaying: Bool {
        guard let track else { return false }
        return pendingPlay?.playing ?? track.isPlaying
    }

    var live: Live? {
        track.map { _ in
            Live(isPlaying: isPlaying, pausedSince: pausedSince, artwork: artwork.map(ObjectIdentifier.init), tint: tint)
        }
    }

    // MARK: Source

    func start() {
        status = .loading
        hasReported = false
        source.start { [weak self] in self?.apply($0) }
    }

    /// Stops the source and forgets the track (Music not in use). `start()` takes the next
    /// first report as a silent baseline again.
    func stop() {
        source.stop()
        let before = live
        cancelLookup()
        rereadGeneration += 1
        pendingPlay = nil
        update(to: nil, announce: false)
        announcedTrack = nil
        if live != before { onLiveChange() }
    }

    /// Starts the source again after a failure (the widget's Retry).
    func retry() {
        source.stop()
        start()
    }

    func visibilityChanged(_ new: ModuleVisibility) {
        visibility = new
        // On screen the player is checked every 2 s, so a missed change shows quickly.
        source.watchClosely(new != .hidden)
        if new == .hidden {
            // The widget starts on its controls next time.
            mode = .controls
        } else {
            refreshOutputs()
            // A source that failed gets one more try; one whose files are missing cannot
            // succeed until the app changes.
            if case .failed(let failure) = status, failure != .unavailable { retry() }
        }
    }

    func apply(_ event: SourceEvent) {
        let before = live
        switch event {
        case .update(let new):
            let isFirst = !hasReported
            hasReported = true
            status = .ready
            update(to: new, announce: !isFirst)
        case .failed(let failure):
            status = .failed(failure)
            update(to: nil, announce: false)
        case .unsupported(let command):
            refused.insert(command)
        }
        if live != before { onLiveChange() }
        AdapterSource.log.info("shown \(self.isPlaying ? "playing" : "paused", privacy: .public), hold \(self.pendingPlay.map { $0.playing ? "playing" : "paused" } ?? "none", privacy: .public)")
    }

    private func update(to new: NowPlaying?, announce: Bool) {
        let old = track
        track = new
        // A seek's target stays shown until the player reports a new position for the track.
        if let hold = seekHold, new?.trackKey != hold.trackKey
            || (new?.elapsed, new?.timestamp) != (hold.staleElapsed, hold.staleTimestamp) {
            seekHold = nil
        }
        // Refusals belong to the player app; another app starts with every button.
        if let new, new.bundleIdentifier != old?.bundleIdentifier { refused = [] }
        // A tap is about the track it was made on; a new track shows as the player reports it.
        if let pending = pendingPlay,
           new == nil || new?.trackKey != old?.trackKey || new?.isPlaying == pending.playing || now() >= pending.until {
            pendingPlay = nil
        }
        updateArtwork(from: old, to: new)
        guard let new else {
            pausedSince = nil
            return
        }
        updatePausedSince()
        // A track is announced when it plays, or at once when it replaces one that was playing
        // (a skip: players can report the new track before "playing" again). The first report
        // after a start only sets the baseline, so launching the app does not peek. While the
        // widget is on screen it shows the new track itself, and the shell would hold the peek
        // until the panel closes.
        let isSkip = old?.isPlaying == true
        guard new.isPlaying || isSkip || !announce else { return }
        if announce, announcedTrack != new.trackKey, visibility == .hidden {
            onPeek(PeekItem(
                key: Self.peekKey,
                text: new.artist.map { "\(new.title) - \($0)" } ?? new.title,
                symbol: "music.note",
                notice: MusicModule.trackChangedNotice.id
            ))
        }
        announcedTrack = new.trackKey
    }

    /// The paused time follows what is shown, a held tap included, so the notch's 2-minute
    /// rule starts at the tap.
    private func updatePausedSince() {
        if track == nil || isPlaying {
            pausedSince = nil
        } else if pausedSince == nil {
            pausedSince = now()
        }
    }

    // MARK: Artwork

    /// When a new track without a usable cover is read again: players often send the artwork
    /// a moment after the title.
    static let artworkRereads: [TimeInterval] = [0.4, 0.8, 1.2, 1.6]

    /// The player's own artwork wins and replaces a looked-up one. A track without a usable
    /// cover (none, or bytes that do not decode) is read again a few times, and its cover is
    /// looked up online at once, because some players (Spotify) never send one. The cover shown
    /// for a track stays until the track changes; a new track drops it at once, since a wrong
    /// cover is worse than none.
    private func updateArtwork(from old: NowPlaying?, to new: NowPlaying?) {
        let sameTrack = old != nil && old?.trackKey == new?.trackKey
        if let data = new?.artwork {
            if sameTrack, data == playerArtwork, artwork != nil { return }
            if let image = Self.decode(data) {
                cancelLookup()
                rereadGeneration += 1
                playerArtwork = data
                setArtwork(image)
                return
            }
        }
        if sameTrack { return }
        cancelLookup()
        playerArtwork = nil
        setArtwork(nil)
        rereadGeneration += 1
        guard let new else { return }
        scheduleRereads(of: new.trackKey)
        // A local video (QuickTime) is never searched for online: its name is private and its
        // frame is its cover.
        guard new.bundleIdentifier != QuickTimeState.bundleIdentifier,
              let artist = new.artist, !artist.isEmpty, let resolver else { return }
        let key = new.trackKey
        lookupTask = Task { [weak self] in
            guard !Task.isCancelled else { return }
            let data = await resolver.cover(artist: artist, title: new.title, album: new.album)
            guard let self, !Task.isCancelled, self.track?.trackKey == key, self.playerArtwork == nil,
                  let data, let image = Self.decode(data) else { return }
            let before = self.live
            self.setArtwork(image)
            if self.live != before { self.onLiveChange() }
        }
    }

    /// An image only if the bytes decode to one with a size.
    private static func decode(_ data: Data) -> NSImage? {
        guard let image = NSImage(data: data), image.size.width > 0, image.size.height > 0 else { return nil }
        return image
    }

    private func scheduleRereads(of key: String) {
        let generation = rereadGeneration
        for delay in Self.artworkRereads {
            after(delay) { [weak self] in
                guard let self, self.rereadGeneration == generation, self.track?.trackKey == key,
                      self.playerArtwork == nil else { return }
                self.source.refresh()
            }
        }
    }

    private func cancelLookup() {
        lookupTask?.cancel()
        lookupTask = nil
    }

    private func setArtwork(_ image: NSImage?) {
        artwork = image
        tint = image.flatMap(ArtworkTint.color(of:)) ?? Palette.music
    }

    // MARK: Controls

    /// Sends play or pause, whichever the button shows, shows it at once and holds it. The
    /// player is read during the hold to confirm it and once after it to reconcile; the tap
    /// stays shown until that last read answers, so the notch never flips back to a stale state
    /// in between (pause, then bars again, then paused).
    func togglePlayPause() {
        guard track != nil else { return }
        let before = live
        let target = !isPlaying
        AdapterSource.log.info("tap \(target ? "play" : "pause", privacy: .public)")
        source.send(target ? .play : .pause)
        pendingPlay = (target, now() + Self.playHold)
        updatePausedSince()
        tapGeneration += 1
        let generation = tapGeneration
        for delay in Self.confirmReads {
            after(delay) { [weak self] in
                guard let self, self.tapGeneration == generation, self.pendingPlay != nil else { return }
                self.source.refresh()
            }
        }
        after(Self.reconcileDelay) { [weak self] in
            guard let self, self.tapGeneration == generation else { return }
            self.source.refresh()
            self.after(Self.reconcileTimeout) { [weak self] in
                guard let self, self.tapGeneration == generation, self.pendingPlay != nil else { return }
                let before = self.live
                self.pendingPlay = nil
                self.updatePausedSince()
                if self.live != before { self.onLiveChange() }
            }
        }
        if live != before { onLiveChange() }
    }
    /// Commands the current player refused (greyed in the widget). The
    /// adapter cannot list them in advance, so a button greys after its first refusal.
    private(set) var refused: Set<NowPlayingCommand> = []

    /// Greyed at once when the player lists its commands without it (YouTube in a browser has
    /// no next or previous), else after its first refusal.
    func supports(_ command: NowPlayingCommand) -> Bool {
        if let listed = track?.supportedCommands, !listed.contains(command.commandID),
           track?.scriptedCommands.contains(command.commandID) != true { return false }
        return !refused.contains(where: { $0.commandID == command.commandID })
    }

    /// A seek's target, shown from `at` on until the player reports a new position or
    /// `seekHold` seconds pass, so the bar does not jump back to the stale position.
    private struct SeekHold: Equatable {
        var target: TimeInterval
        var at: Date
        var trackKey: String
        var staleElapsed: TimeInterval?
        var staleTimestamp: Date?
    }

    private var seekHold: SeekHold?
    @ObservationIgnored private var seekGeneration = 0
    static let seekHoldDuration: TimeInterval = 2

    /// Seconds into the shown track now, a held seek included; nil without a known length.
    func position(at now: Date? = nil) -> TimeInterval? {
        guard let track, let reported = track.position(at: now ?? date()) else { return nil }
        guard let hold = seekHold, let duration = track.duration else { return reported }
        let rate = isPlaying ? (track.playbackRate ?? 1) : 0
        return min(max(hold.target + rate * (now ?? date()).timeIntervalSince(hold.at), 0), duration)
    }

    /// Asks the player to jump to `seconds` (clamped to the track) and holds that position.
    func seek(to seconds: TimeInterval) {
        guard let track, let duration = track.duration, duration > 0, track.elapsed != nil else { return }
        let target = min(max(seconds, 0), duration)
        source.send(.seek(target))
        seekHold = SeekHold(
            target: target, at: date(), trackKey: track.trackKey,
            staleElapsed: track.elapsed, staleTimestamp: track.timestamp
        )
        seekGeneration += 1
        let generation = seekGeneration
        after(Self.seekHoldDuration) { [weak self] in
            guard let self, self.seekGeneration == generation else { return }
            self.seekHold = nil
        }
    }

    func next() { source.send(.next) }
    func previous() { source.send(.previous) }

    func toggleShuffle() {
        source.send(.setShuffle(!(track?.shuffle.isOn ?? false)))
    }

    // MARK: Output devices

    /// Reads the device list and the current output again (cheap; on show, not on a timer).
    func refreshOutputs() {
        devices = outputs.devices()
        currentDevice = outputs.defaultDevice()
    }

    func showDevices() {
        refreshOutputs()
        mode = .devices
    }

    func selectDevice(_ id: AudioOutputDevice.ID) {
        if outputs.setDefault(id) { currentDevice = id }
        mode = .controls
    }

    func showControls() {
        mode = .controls
    }

    /// The current output, for the button's symbol.
    var currentDeviceKind: AudioOutputDevice.Kind {
        devices.first { $0.id == currentDevice }?.kind ?? .other
    }
}

/// What the progress row shows at one moment; nil when the track's length is unknown.
struct MusicProgress: Equatable {
    var fraction: Double
    var elapsed: String
    var remaining: String

    init(fraction: Double, elapsed: String, remaining: String) {
        self.fraction = fraction
        self.elapsed = elapsed
        self.remaining = remaining
    }

    @MainActor
    init?(model: MusicModel, at now: Date) {
        guard let position = model.position(at: now), let duration = model.track?.duration, duration > 0 else { return nil }
        self.init(position: position, duration: duration)
    }

    init(position: TimeInterval, duration: TimeInterval) {
        fraction = min(max(position / duration, 0), 1)
        elapsed = Self.format(position)
        remaining = "-" + Self.format(max(duration - position, 0))
    }

    /// m:ss, or h:mm:ss past an hour; whole seconds, rounded down.
    static func format(_ seconds: TimeInterval) -> String {
        let total = Int(max(seconds, 0))
        let (h, m, s) = (total / 3600, total % 3600 / 60, total % 60)
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }
}

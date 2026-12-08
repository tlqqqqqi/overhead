import Foundation

/// Why a download failed: one short line for the card, yt-dlp's full text for the info view,
/// and the one action that fixes it, when there is one.
struct DownloadFailure: Equatable, Sendable {
    enum Fix: Equatable, Sendable {
        /// macOS blocks reading the browser's cookie database until Overhead has Full Disk
        /// Access; the permission takes effect after Overhead is reopened.
        case fullDiskAccess

        /// System Settings > Privacy & Security > Full Disk Access (the macOS 13+ form).
        var settingsURL: URL {
            URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_AllFiles")!
        }
    }

    var reason: String
    var detail: String
    var fix: Fix?

    init(reason: String, detail: String, fix: Fix? = nil) {
        self.reason = reason
        self.detail = detail
        self.fix = fix
    }

    /// A failure whose full text is its reason (missing tools, a link that is not a web link).
    init(_ reason: String) {
        self.init(reason: reason, detail: reason)
    }

    /// Every next video would fail the same way (cookies, the bot check), so a playlist stops
    /// starting its videos; an unavailable video is not.
    var isSystemic: Bool {
        fix != nil || [YtDlpOutput.keychainFailure, YtDlpOutput.cookieFailure, YtDlpOutput.botCheckFailure].contains(reason)
    }
}

/// What yt-dlp says about the video before downloading it.
struct VideoInfo: Equatable, Sendable {
    var id: String
    var title: String?
    /// A web image; loaded by the card, never saved.
    var thumbnail: URL?
    /// Downloaded one after another and merged: 2 for YouTube's video + audio.
    var parts: Int = 1
    /// The whole size in bytes when the site gives it (exact or approximate).
    var size: Int64?
}

/// One download on the Shelf tab: choosing its options, running, failed or just finished.
struct DownloadCard: Identifiable, Equatable {
    enum Phase: Equatable {
        /// Waiting for the download button; the options are on the card.
        case choosing
        /// Started while `DownloadBoard.limit` downloads run: starts when one ends.
        case queued
        /// Progress 0-1 (nil until the size is known) and the total size in bytes.
        case running(Double?, size: Int64?)
        case failed(DownloadFailure)
        case finished(URL)
    }

    let id: UUID
    let link: URL
    var site: String
    var videoID: String?
    var title: String?
    var thumbnail: URL?
    var phase: Phase
    var options = DownloadOptions()
    /// When it finished or failed, on the shell clock.
    var ended: TimeInterval?
    /// The metadata run's answer; nil while it runs.
    var probe: VideoProbe?
    /// Enqueue order: set when the card is made, begun or retried; the queue runs the lowest.
    var sequence = 0
    /// A YouTube link naming a playlist: its flat run's state; nil for any other link.
    var playlistState: PlaylistState?
    /// The download button takes the whole playlist: from the start on a playlist page, by the
    /// switch on a watch link with `list=`.
    var wholePlaylist = false
    /// A playlist's video: the quality chosen on the playlist card, a ceiling over this
    /// video's own heights.
    var ceiling: DownloadOptions.Quality?
    /// A playlist's video: the playlist's id and title.
    var group: String?
    var groupTitle: String?
    /// Where the file goes; nil for Downloads.
    var folder: URL?
    /// A choosing card's one-line problem (the playlist's folder could not be made).
    var notice: String?
    /// Running: the bytes are in and the VP9 video is being converted to MP4.
    var converting = false

    enum PlaylistState: Equatable {
        case loading
        case ready(PlaylistInfo)
        /// No video to download (all private or deleted).
        case empty
        case failed(DownloadFailure)
    }

    /// The playlist, once its flat run answered.
    var playlist: PlaylistInfo? { if case let .ready(info)? = playlistState { info } else { nil } }

    /// A watch link's card offers "Whole playlist" once its playlist answered.
    var showsPlaylistSwitch: Bool { isChoosing && playlist != nil && !VideoLink.isPlaylistPage(link) }

    /// Made from a playlist: the quality is capped by `ceiling`, never fitted.
    var capQuality: Bool { ceiling != nil }

    /// The quality picker: on a whole-playlist card the fixed ceilings; else Auto alone while
    /// the metadata run is under way, then the video's heights (or the fixed fallback when the
    /// run found none).
    var qualityChoices: [DownloadOptions.Quality] {
        wholePlaylist ? DownloadOptions.Quality.ceilings : probe?.choices ?? [.auto]
    }

    /// The title once yt-dlp gives it, the video id before, the host when the link has none.
    var displayTitle: String { title ?? videoID ?? VideoLink.host(of: link) }

    var isRunning: Bool { if case .running = phase { true } else { false } }

    var isChoosing: Bool { phase == .choosing }

    var isQueued: Bool { phase == .queued }

    var failure: DownloadFailure? { if case let .failed(failure) = phase { failure } else { nil } }

    var file: URL? { if case let .finished(file) = phase { file } else { nil } }
}

/// The download cards and their state machine: a pasted link waits on a choosing card until
/// its download button; up to `limit` downloads run at once and a further one waits
/// queued until one ends (oldest queued first); a failure stays until dismissed or retried; a
/// finished card leaves after `finishedStays` (its file is on the shelf); a cancelled one
/// leaves at once. Events reach their own card by id. Newest first, at most `maxCards` unless
/// more are running, queued or choosing. A playlist card turns into one card per video
/// (`beginPlaylist`); the queue runs cards in enqueue order (`sequence`), not display order.
struct DownloadBoard: Equatable {
    /// The default limit of downloads at once ("Parallel downloads" in Settings).
    static let maxRunning = 3
    static let maxCards = 6
    static let finishedStays: TimeInterval = 120

    enum Outcome: Equatable {
        case ended(DownloadRecord.Result)
    }

    private(set) var cards: [DownloadCard] = []
    /// How many downloads may run at once. Lowering it stops nothing: running cards finish
    /// and only queued ones wait until fewer run.
    var limit = DownloadBoard.maxRunning
    /// The next card's enqueue number.
    private var nextSequence = 0
    /// Playlists whose queued videos wait: one of their videos failed in a way every next one
    /// would (cookies, the bot check), until the user retries one.
    private(set) var pausedGroups: Set<String> = []
    /// Each started playlist's tally until its last video ends.
    private var groups: [String: GroupResult] = [:]

    /// A playlist whose videos all ended.
    struct GroupResult: Equatable {
        var id: String
        var title: String
        var folder: URL
        var finished = 0
        var failed = 0
    }

    /// A playlist's queued videos, shown as one row instead of a card each.
    struct QueuedGroup: Equatable, Identifiable {
        var id: String
        var title: String
        var count: Int
        var paused: Bool
    }

    /// The cards the tab shows: every card but a playlist's queued videos.
    var visibleCards: [DownloadCard] { cards.filter { !($0.isQueued && $0.group != nil) } }

    /// One summary per playlist with queued videos, in the order the cards show.
    var queuedGroups: [QueuedGroup] {
        var order: [String] = []
        var counts: [String: (title: String, count: Int)] = [:]
        for card in cards where card.isQueued {
            guard let group = card.group else { continue }
            if counts[group] == nil { order.append(group) }
            counts[group, default: (card.groupTitle ?? group, 0)].count += 1
        }
        return order.map { QueuedGroup(id: $0, title: counts[$0]?.title ?? $0, count: counts[$0]?.count ?? 0, paused: pausedGroups.contains($0)) }
    }

    /// The newest running card.
    var running: DownloadCard? { cards.first(where: \.isRunning) }

    var runningCards: [DownloadCard] { cards.filter(\.isRunning) }

    private var hasRoom: Bool { cards.count(where: \.isRunning) < max(limit, 1) }

    private var startPhase: DownloadCard.Phase { hasRoom ? .running(nil, size: nil) : .queued }

    /// A new card, running or queued when `limit` already run.
    @discardableResult
    mutating func start(_ link: URL, options: DownloadOptions = DownloadOptions(), now: TimeInterval) -> UUID {
        insert(link, phase: startPhase, options: options)
    }

    /// A new card showing the options; the existing one when that link is already being chosen.
    /// A YouTube link naming a playlist waits for its flat run; a playlist page takes the whole
    /// playlist.
    @discardableResult
    mutating func choose(_ link: URL, options: DownloadOptions, now: TimeInterval) -> UUID? {
        if let existing = cards.first(where: { $0.isChoosing && $0.link == link }) { return existing.id }
        // The same video already running or waiting into the default folder: a second yt-dlp
        // would write the same .part files.
        let videoID = VideoLink.videoID(of: link)
        if let existing = cards.first(where: { card in
            (card.isRunning || card.isQueued) && card.folder == nil
                && (card.link == link || (videoID != nil && card.videoID == videoID))
        }) { return existing.id }
        let id = insert(link, phase: .choosing, options: options)
        if VideoLink.playlistID(of: link) != nil, let index = cards.firstIndex(where: { $0.id == id }) {
            cards[index].playlistState = .loading
            cards[index].wholePlaylist = VideoLink.isPlaylistPage(link)
        }
        return id
    }

    /// The flat run's answer on a choosing card. A watch link's card whose playlist turned out
    /// empty or unreadable goes back to being a video card.
    mutating func setPlaylist(_ id: UUID, _ result: PlaylistProbeResult) {
        guard let index = cards.firstIndex(where: { $0.id == id && $0.isChoosing && $0.playlistState != nil }) else { return }
        let card = cards[index]
        switch result {
        case let .ready(info): cards[index].playlistState = .ready(info)
        case .empty: cards[index].playlistState = .empty
        case let .failed(failure): cards[index].playlistState = .failed(failure)
        }
        if !VideoLink.isPlaylistPage(card.link), cards[index].playlist == nil {
            cards[index].wholePlaylist = false
        }
    }

    /// A choosing card's problem line; nil clears it.
    mutating func setNotice(_ id: UUID, _ notice: String?) {
        guard let index = cards.firstIndex(where: { $0.id == id && $0.isChoosing }) else { return }
        cards[index].notice = notice
    }

    /// A playlist page's retry: its flat run starts over.
    mutating func reloadPlaylist(_ id: UUID) {
        guard let index = cards.firstIndex(where: { $0.id == id && $0.isChoosing && $0.playlistState != nil }) else { return }
        cards[index].playlistState = .loading
    }

    /// The watch-link card's "Whole playlist" switch; only once the playlist answered.
    mutating func setWholePlaylist(_ id: UUID, _ on: Bool) {
        guard let index = cards.firstIndex(where: { $0.id == id && $0.isChoosing }),
              cards[index].playlist != nil, !VideoLink.isPlaylistPage(cards[index].link)
        else { return }
        cards[index].wholePlaylist = on
    }

    /// How many of the playlist's videos already run or wait on the board.
    func alreadyOnBoard(_ info: PlaylistInfo) -> Int {
        let present = Set(cards.filter { $0.isRunning || $0.isQueued }.compactMap(\.videoID))
        return info.entries.count { present.contains($0.id) }
    }

    /// A ready whole-playlist card's download button: the card leaves and each of its videos
    /// not already running or queued gets a card, in playlist order at the top, with the
    /// card's options (its quality as each video's ceiling), saving into `folder`. They join
    /// the queue in that order. Returns the cards that start running now (an older queued one
    /// included); nil when the card is not a ready whole-playlist card.
    mutating func beginPlaylist(_ id: UUID, folder: URL) -> [DownloadCard]? {
        guard let index = cards.firstIndex(where: { $0.id == id && $0.isChoosing && $0.wholePlaylist }),
              let info = cards[index].playlist
        else { return nil }
        let options = cards[index].options
        cards.remove(at: index)
        let present = Set(cards.filter { $0.isRunning || $0.isQueued }.compactMap(\.videoID))
        let entries = info.entries.filter { !present.contains($0.id) }
        let made = entries.map { entry in
            var card = DownloadCard(
                id: UUID(), link: entry.link, site: "YouTube", videoID: entry.id, title: entry.title,
                phase: .queued, options: options
            )
            card.sequence = takeSequence()
            card.ceiling = options.quality
            card.group = info.id
            card.groupTitle = info.title
            card.folder = folder
            return card
        }
        cards.insert(contentsOf: made, at: 0)
        if !made.isEmpty {
            var tally = groups[info.id] ?? GroupResult(id: info.id, title: info.title, folder: folder)
            tally.title = info.title
            tally.folder = folder
            groups[info.id] = tally
        }
        trim()
        return promote()
    }

    /// The playlist's tally once none of its videos runs or waits; given once.
    mutating func endedGroup(_ group: String) -> GroupResult? {
        guard let tally = groups[group], !cards.contains(where: { $0.group == group && ($0.isRunning || $0.isQueued) })
        else { return nil }
        groups[group] = nil
        return tally
    }

    private mutating func takeSequence() -> Int {
        nextSequence += 1
        return nextSequence
    }

    /// A choosing card's options, as changed on it.
    mutating func setOptions(_ id: UUID, _ options: DownloadOptions) {
        guard let index = cards.firstIndex(where: { $0.id == id && $0.isChoosing }) else { return }
        cards[index].options = options
    }

    /// The metadata run's answer: the picker fills in, and a remembered height this video
    /// lacks becomes Auto. A playlist's video takes its highest height under the ceiling;
    /// without heights the ceiling itself caps the sort, never Auto.
    mutating func setProbe(_ id: UUID, _ probe: VideoProbe) {
        guard let index = cards.firstIndex(where: { $0.id == id }) else { return }
        cards[index].probe = probe
        if let ceiling = cards[index].ceiling {
            let heights = probe.formats?.heights ?? []
            cards[index].options.quality = heights.isEmpty ? ceiling : ceiling.capped(to: heights)
        } else {
            cards[index].options.fit(to: probe.choices)
        }
    }

    /// The download button: the choosing card runs, or waits queued.
    @discardableResult
    mutating func begin(_ id: UUID) -> DownloadCard? {
        guard let index = cards.firstIndex(where: { $0.id == id && $0.isChoosing && !$0.wholePlaylist }) else { return nil }
        cards[index].phase = startPhase
        cards[index].sequence = takeSequence()
        return cards[index]
    }

    private mutating func insert(_ link: URL, phase: DownloadCard.Phase, options: DownloadOptions) -> UUID {
        var card = DownloadCard(
            id: UUID(), link: link, site: VideoLink.site(of: link), videoID: VideoLink.videoID(of: link),
            phase: phase, options: options
        )
        card.sequence = takeSequence()
        cards.insert(card, at: 0)
        trim()
        return card.id
    }

    /// Runs a failed card again (or queues it); returns the card, or nil when it did not fail.
    mutating func retry(_ id: UUID, now: TimeInterval) -> DownloadCard? {
        guard let index = cards.firstIndex(where: { $0.id == id }), cards[index].failure != nil else { return nil }
        if let group = cards[index].group {
            // the user retrying one of a paused playlist's videos lets the rest go on.
            pausedGroups.remove(group)
            if cards[index].failure != nil, groups[group] != nil { groups[group]?.failed -= 1 }
        }
        cards[index].phase = startPhase
        cards[index].ended = nil
        cards[index].sequence = takeSequence()
        let card = cards.remove(at: index)
        cards.insert(card, at: 0)
        return card
    }

    /// Queued cards that may run now, in enqueue order; each is marked running. A paused
    /// playlist's videos wait.
    mutating func promote() -> [DownloadCard] {
        var started: [DownloadCard] = []
        while hasRoom, let index = cards.indices
            .filter({ cards[$0].isQueued && !pausedGroups.contains(cards[$0].group ?? "") })
            .min(by: { cards[$0].sequence < cards[$1].sequence }) {
            cards[index].phase = .running(nil, size: nil)
            started.append(cards[index])
        }
        return started
    }

    /// Applies a running card's event; returns the outcome when it ended.
    @discardableResult
    mutating func apply(_ event: DownloadEvent, to id: UUID, now: TimeInterval) -> Outcome? {
        guard let index = cards.firstIndex(where: { $0.id == id && $0.isRunning }) else { return nil }
        switch event {
        case let .info(info):
            if let title = info.title, !title.isEmpty { cards[index].title = title }
            if !info.id.isEmpty { cards[index].videoID = info.id }
            if let thumbnail = info.thumbnail { cards[index].thumbnail = thumbnail }
            return nil
        case let .progress(fraction, size, converting):
            cards[index].phase = .running(fraction, size: size)
            cards[index].converting = converting
            return nil
        case .saved:
            return nil
        case let .finished(file):
            cards[index].converting = false
            cards[index].phase = .finished(file)
            cards[index].ended = now
            if let group = cards[index].group { groups[group]?.finished += 1 }
            return .ended(.finished)
        case let .failed(failure):
            cards[index].converting = false
            cards[index].phase = .failed(failure)
            cards[index].ended = now
            if let group = cards[index].group {
                groups[group]?.failed += 1
                if failure.isSystemic { pausedGroups.insert(group) }
            }
            return .ended(.failed)
        case .cancelled:
            cards.remove(at: index)
            return .ended(.cancelled)
        }
    }

    /// Removes an ended, choosing or queued card; a running one is cancelled instead.
    /// Dismissing the last systemic failure (the pause's cause) of a paused playlist unpauses it
    /// when one of its videos already finished, else drops its queued videos so the playlist
    /// ends.
    mutating func dismiss(_ id: UUID) {
        let group = cards.first { $0.id == id && !$0.isRunning }?.group
        cards.removeAll { $0.id == id && !$0.isRunning }
        guard let group, pausedGroups.contains(group),
              !cards.contains(where: { $0.group == group && $0.failure?.isSystemic == true })
        else { return }
        pausedGroups.remove(group)
        if (groups[group]?.finished ?? 0) == 0 {
            cards.removeAll { $0.group == group && $0.isQueued }
        }
    }

    /// Drops finished cards older than `finishedStays`.
    mutating func expire(now: TimeInterval) {
        cards.removeAll { card in
            guard card.file != nil, let ended = card.ended else { return false }
            return now - ended >= Self.finishedStays
        }
    }

    /// Drops the oldest ended card first; never a running, queued or choosing one, nor the
    /// failure of a playlist still running or paused. A playlist's queued videos (one summary
    /// row) do not count.
    private mutating func trim() {
        let active = Set(cards.filter { $0.isRunning || $0.isQueued }.compactMap(\.group)).union(pausedGroups)
        while visibleCards.count > Self.maxCards,
              let last = cards.lastIndex(where: { card in
                  card.file != nil || (card.failure != nil && !(card.group.map(active.contains) ?? false))
              }) {
            cards.remove(at: last)
        }
    }
}

/// One line of the download history: no link and no file path, only what the card showed.
struct DownloadRecord: Codable, Equatable, Identifiable, Sendable {
    enum Result: String, Codable, Sendable {
        case finished, failed, cancelled
    }

    var id: UUID
    var title: String
    var site: String
    var result: Result
    var date: Date
}

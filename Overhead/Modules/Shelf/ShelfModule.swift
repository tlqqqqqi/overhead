import Foundation
import Observation
import SwiftUI
import UniformTypeIdentifiers

/// The file shelf: files parked in the notch, dragged back out, sent by AirDrop, gone
/// after a day or a restart. A file drag reaching the notch opens the panel on the Shelf.
@MainActor
@Observable
final class ShelfModule: NotchModule {
    /// Where a file drag can land (drop zones).
    enum DropTile: String, CaseIterable, Identifiable {
        /// Parked on the shelf, as a drop on the tab always did.
        case filesTray
        /// Sent as they are, not parked.
        case airDrop
        /// Held for the Convert picker.
        case convert

        var id: String { rawValue }
    }

    let id = "shelf"

    static let sectionSize = CGSize(width: 520, height: 160)
    /// Each download card and the link card add one row of this height to the tab.
    static let cardRowHeight: CGFloat = 72
    /// A choosing card's row: its options take a second line.
    static let choosingRowHeight: CGFloat = ShelfCardLook.choosingHeight + 8
    /// A watch link's "Whole playlist" switch adds a line to its choosing card.
    static let switchRowHeight: CGFloat = ShelfCardLook.switchRow
    /// A playlist's queued videos: one short row.
    static let summaryRowHeight: CGFloat = ShelfCardLook.summaryHeight + 8

    /// Newest first.
    private(set) var items: [ShelfItem] = []
    private(set) var selection: Set<UUID> = []
    /// A file drag from another app is under way: the section shows its drop tiles.
    private(set) var isDragActive = false
    /// The tiles the drag under way is offered (drop zones): Convert only when its
    /// files have a Convert action.
    private(set) var dropTiles: [DropTile] = [.filesTray, .airDrop]
    /// The tile the drag under way would drop on.
    private(set) var aimedTile: DropTile?
    /// The drag session the tiles were offered for.
    @ObservationIgnored private var tilesSession: Int?
    /// Files dropped on the Convert tile, waiting in the picker for an action; it outlasts the
    /// drag and closes on a choice, Cancel or the panel going away.
    private(set) var pendingConvert: [URL]?
    /// One line about the last thing that went wrong; cleared by the next success or dismiss.
    var problem: String?
    /// A page that lists many videos (a profile, a channel, a Mix): yt-dlp would save every
    /// video loose in Downloads, or fail.
    static let notOneVideoProblem = "This page lists many videos. Open one video, reel or post and copy its link"
    /// Download cards: running, failed, just finished.
    private(set) var downloads = DownloadBoard()
    /// The "video link detected" card, when the clipboard held one as the panel opened.
    private(set) var linkOffer: LinkOffer?
    /// Recent downloads, kept by the shelf's lifetime rules.
    private(set) var history: [DownloadRecord] = []
    /// Conversion jobs: their board, their work, their cards.
    let conversions: ConversionCenter

    /// The running downloads together (`downloadTotals`), nil progress when none is known yet.
    var download: DownloadState {
        let running = downloads.runningCards
        guard !running.isEmpty else { return .idle }
        return .running(Self.downloadTotals(running).progress)
    }

    /// Bytes done over total bytes across the running cards: each known fraction weighs its
    /// size; a card whose size is not settled yet weighs the average known size (so it neither
    /// vanishes nor dominates, and the number moves little when its size arrives); with no size
    /// known, the fractions weigh alike. Cards without a fraction are left out; queued and ended
    /// cards do not count. nil progress when no fraction is known.
    static func downloadTotals(_ cards: [DownloadCard]) -> (progress: Double?, running: Int) {
        let running = cards.compactMap { card -> (Double?, Int64?)? in
            if case let .running(progress, size) = card.phase { (progress, size) } else { nil }
        }
        let known = running.compactMap { p, s in p.map { (min(max($0, 0), 1), s) } }
        guard !known.isEmpty else { return (nil, running.count) }
        let sizes = running.compactMap { $0.1 }.filter { $0 > 0 }
        let fallback = sizes.isEmpty ? 1 : Double(sizes.reduce(0, +)) / Double(sizes.count)
        var done = 0.0, total = 0.0
        for (fraction, size) in known {
            let weight = size.flatMap { $0 > 0 ? Double($0) : nil } ?? fallback
            done += fraction * weight
            total += weight
        }
        return (done / total, running.count)
    }

    /// The download shoulder: ring and percentage, plus the count past one running download.
    static func downloadShoulder(progress: Double?, running: Int) -> ShoulderContent {
        ShoulderContent(
            // Before the first byte the amount is unknown: the shell's indeterminate ring.
            lead: .ring(progress: progress),
            trail: progress.map { .value(percent($0)) } ?? .symbol("ellipsis"),
            tint: Palette.download,
            count: running > 1 ? running : nil
        )
    }

    enum DownloadState: Equatable {
        case idle
        /// Progress 0-1, nil while the size is unknown.
        case running(Double?)
    }

    @ObservationIgnored let store: ShelfStore
    /// The offer to fetch yt-dlp and ffmpeg when an action lacks them.
    let tools: ToolSetup
    /// Keeps Overhead's own yt-dlp current; nil leaves it alone.
    @ObservationIgnored private let ytDlpUpdater: YtDlpUpdater?
    @ObservationIgnored private let drags: any DragWatching
    @ObservationIgnored private let sharing: any FileSharing
    @ObservationIgnored private let previewer: any FilePreviewing
    /// Reads a zip's entries for the hover peek: the conversions' archiver.
    @ObservationIgnored private let archiver: any Archiving
    @ObservationIgnored private var context: ModuleContext?
    /// A downloader saving into the given folder, Downloads for nil.
    @ObservationIgnored private let makeDownloader: @MainActor (URL?) -> any VideoDownloading
    /// A Pinterest pin's downloader, saving into the given folder, Downloads for nil.
    @ObservationIgnored private let makePinterestDownloader: @MainActor (URL?) -> any VideoDownloading
    /// One downloader per running card.
    @ObservationIgnored private var downloaders: [UUID: any VideoDownloading] = [:]
    @ObservationIgnored private let makeProber: @MainActor () -> any VideoProbing
    /// One metadata run per card while it runs.
    @ObservationIgnored private var probers: [UUID: any VideoProbing] = [:]
    /// Running cards whose download waits for their metadata run.
    @ObservationIgnored private var awaitingProbe: Set<UUID> = []
    @ObservationIgnored private let makePlaylistProber: @MainActor () -> any PlaylistProbing
    /// One flat playlist run per choosing card while it runs.
    @ObservationIgnored private var playlistProbers: [UUID: any PlaylistProbing] = [:]
    /// Where a playlist's folder is made: the user's Downloads in the app.
    @ObservationIgnored private let downloadsFolder: URL
    @ObservationIgnored private let links: any LinkSource
    @ObservationIgnored private var pruneTimer: Timer?
    @ObservationIgnored private var imports: Task<Void, Never>?
    @ObservationIgnored private let opener: any SystemOpening
    @ObservationIgnored private let options: DownloadOptionsStore
    @ObservationIgnored private var linkMemory = LinkMemory()
    /// Running playlists whose folder already joined the shelf with a first saved video.
    @ObservationIgnored private var linkedGroups: Set<String> = []
    @ObservationIgnored private var visibility: ModuleVisibility = .hidden
    /// The drag session (the drag pasteboard's change count) whose drop a destination already
    /// took: the same mouse-up reaching a second destination (another tile, the shelf body) is
    /// refused; a new session always gets through.
    @ObservationIgnored private var claimedSession: Int?
    @ObservationIgnored private var clipboardCheck: Task<Void, Never>?
    /// The clipboard change count last checked; an unchanged clipboard is not read again.
    @ObservationIgnored private var checkedChangeCount: Int?
    /// The quiet "does this X post hold a video" check.
    @ObservationIgnored private let makeLinkChecker: @MainActor () -> any LinkVideoChecking
    @ObservationIgnored private var linkCheck: (any LinkVideoChecking)?
    /// Spotify and Yandex Music track cards' searches for their YouTube Music match, by card.
    private(set) var trackCards: [UUID: TrackCardState] = [:]
    @ObservationIgnored private var trackSearches: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private let spotifyReader: any StreamedTrackReading
    @ObservationIgnored private let yandexReader: any StreamedTrackReading
    @ObservationIgnored private let musicSearcher: any MusicSearching
    @ObservationIgnored private var settingsObservation: SettingsObservation?
    /// In use (`usageChanged`): the drag watcher runs and opening checks the clipboard.
    @ObservationIgnored private var isWatching = false
    /// The Pocket's side of the drag watcher; nil leaves the Pocket out.
    @ObservationIgnored private let shakes: (any ShakeWatching)?
    @ObservationIgnored private let makePocketPresenter: (@MainActor (PocketModel) -> any PocketPresenting)?
    /// Shake-to-Pocket, built once on attach when `shakes` is given.
    @ObservationIgnored private(set) var pocket: PocketController?
    /// The notch panel is held open on the Convert picker for files the pocket handed over.
    @ObservationIgnored private var holdsPicker = false
    /// Hears Cmd-V while the panel holds the keyboard for the Shelf; a fake in tests.
    @ObservationIgnored var pasteKeys: any PasteKeyMonitoring = LocalPasteKeyMonitor()
    /// The clipboard a Cmd-V reads; a private pasteboard in tests.
    @ObservationIgnored var pasteboard: @MainActor () -> NSPasteboard = { .general }
    /// The keyboard session the pointer on the Shelf holds, for Cmd-V.
    @ObservationIgnored private var pasteSession: KeyboardSession?

    // MARK: - Notices

    static let downloadNotice = Notice(id: "shelf.download", title: "Download progress in the notch",
                                       defaultOn: true, kind: .live)
    static let conversionNotice = Notice(id: "shelf.conversion", title: "Conversion progress in the notch",
                                         defaultOn: true, kind: .live)
    /// A download, or a whole playlist, saved.
    static let downloadedNotice = Notice(id: "shelf.downloaded", title: "Peek when a download finishes",
                                         defaultOn: true, kind: .peek)
    /// A download, or a whole playlist, failed.
    static let downloadFailedNotice = Notice(id: "shelf.downloadFailed", title: "Peek when a download fails",
                                             defaultOn: true, kind: .peek)
    /// A conversion's result saved (linked on the shelf or not).
    static let convertedNotice = Notice(id: "shelf.converted", title: "Peek when a conversion finishes",
                                        defaultOn: true, kind: .peek)
    static let conversionFailedNotice = Notice(id: "shelf.conversionFailed", title: "Peek when a conversion fails",
                                               defaultOn: true, kind: .peek)

    var notices: [Notice] {
        [Self.downloadNotice, Self.conversionNotice, Self.downloadedNotice, Self.downloadFailedNotice,
         Self.convertedNotice, Self.conversionFailedNotice]
    }

    // MARK: - Settings

    /// How many downloads run at once.
    static let parallelDownloadsKey = "shelf.parallelDownloads"
    static let parallelChoices = [1, 2, 3, 4, 5]
    /// The folder downloads and conversion results are saved in, as a plain path; absent means
    /// Downloads.
    static let saveFolderKey = "shelf.saveFolder"
    /// Shake-to-Pocket; absent means on.
    static let pocketKey = "shelf.pocket"

    /// "Shake files to open Pocket". Off: no fast polling and no shake; an open pocket stays
    /// until closed.
    var pocketOn: Bool {
        get { context?.settings.bool(Self.pocketKey) ?? true }
        set { context?.settings.set(Self.pocketKey, .bool(newValue)) }
    }

    var parallelDownloads: Int {
        get {
            guard let stored = context?.settings.int(Self.parallelDownloadsKey) else { return DownloadBoard.maxRunning }
            return min(max(stored, Self.parallelChoices[0]), Self.parallelChoices[Self.parallelChoices.count - 1])
        }
        set { context?.settings.set(Self.parallelDownloadsKey, .int(newValue)) }
    }

    /// The chosen folder's path; nil (Reset) goes back to Downloads.
    var saveFolderPath: String? {
        get { context?.settings.string(Self.saveFolderKey) }
        set { context?.settings.set(Self.saveFolderKey, newValue.map { .string($0) }) }
    }

    /// The chosen folder while it exists as a folder; nil means Downloads (no choice, or the
    /// chosen folder is gone). Read as each job starts.
    private var chosenFolder: URL? {
        guard let path = saveFolderPath, !path.isEmpty else { return nil }
        let url = URL(fileURLWithPath: path, isDirectory: true)
        return Self.isFolder(url) ? url : nil
    }

    /// Where the next download or conversion result is saved.
    var saveFolder: URL { chosenFolder ?? downloadsFolder }

    /// The board follows the limit; a raised limit starts queued downloads at once, a lowered
    /// one stops nothing.
    private func applyLimit() {
        let limit = parallelDownloads
        guard downloads.limit != limit else { return }
        downloads.limit = limit
        startQueued()
        context?.changed()
    }

    /// The app's shelf: Application Support/Overhead/Shelf, real drag detection.
    convenience init() {
        let watcher = SystemDragWatcher()
        self.init(
            store: ShelfStore(root: Self.defaultRoot),
            drags: watcher,
            sharing: AirDropSharing(),
            previewer: QuickLookPreviewer(),
            makeDownloader: { folder in folder.map { YtDlpDownloader(folder: $0) } ?? YtDlpDownloader() },
            makeProber: { YtDlpProber() },
            makePlaylistProber: { YtDlpPlaylistProber() },
            downloadsFolder: FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0],
            links: GeneralPasteboardLinks(),
            opener: WorkspaceOpener(),
            options: DownloadOptionsStore(defaults: .standard),
            convert: ConvertSetup(catalogue: ConvertCatalogue(isAvailable: ConvertAvailability.system, defaults: .standard)),
            shakes: watcher,
            makePocketPresenter: { PocketWindow(model: $0) },
            tools: .system(),
            ytDlpUpdater: YtDlpUpdater()
        )
    }

    init(
        store: ShelfStore,
        drags: any DragWatching,
        sharing: any FileSharing,
        previewer: any FilePreviewing,
        makeDownloader: @escaping @MainActor (URL?) -> any VideoDownloading,
        makeProber: @escaping @MainActor () -> any VideoProbing,
        makePlaylistProber: @escaping @MainActor () -> any PlaylistProbing,
        downloadsFolder: URL,
        links: any LinkSource,
        opener: any SystemOpening = WorkspaceOpener(),
        options: DownloadOptionsStore = DownloadOptionsStore(),
        convert: ConvertSetup = ConvertSetup(),
        makeLinkChecker: @escaping @MainActor () -> any LinkVideoChecking = { YtDlpLinkVideoChecker() },
        spotifyReader: any StreamedTrackReading = SpotifyWebReader(),
        yandexReader: any StreamedTrackReading = YandexMusicReader(),
        musicSearcher: any MusicSearching = YtDlpMusicSearcher(),
        shakes: (any ShakeWatching)? = nil,
        makePocketPresenter: (@MainActor (PocketModel) -> any PocketPresenting)? = nil,
        makePinterestDownloader: @escaping @MainActor (URL?) -> any VideoDownloading = { folder in
            folder.map { PinterestDownloader(folder: $0) } ?? PinterestDownloader()
        },
        tools: ToolSetup = .none(),
        ytDlpUpdater: YtDlpUpdater? = nil
    ) {
        self.tools = tools
        self.ytDlpUpdater = ytDlpUpdater
        self.makePinterestDownloader = makePinterestDownloader
        self.shakes = shakes
        self.makePocketPresenter = makePocketPresenter
        self.options = options
        self.makeLinkChecker = makeLinkChecker
        self.spotifyReader = spotifyReader
        self.yandexReader = yandexReader
        self.musicSearcher = musicSearcher
        self.store = store
        self.drags = drags
        self.sharing = sharing
        self.previewer = previewer
        archiver = convert.backends.archive
        self.makeDownloader = makeDownloader
        self.makeProber = makeProber
        self.makePlaylistProber = makePlaylistProber
        self.downloadsFolder = downloadsFolder
        self.links = links
        self.opener = opener
        items = store.items
        history = store.history
        let fallback = convert.results ?? downloadsFolder
        conversions = ConversionCenter(
            catalogue: convert.catalogue, backends: convert.backends,
            ledger: convert.ledger ?? store.root.deletingLastPathComponent().appendingPathComponent("Convert", isDirectory: true),
            results: { fallback }
        )
        if convert.results == nil {
            conversions.results = { [weak self] in self?.saveFolder ?? fallback }
        }
        let shelf: any ShelfLinking = convert.shelf ?? store
        conversions.addToShelf = { [weak self] url in
            try shelf.addLink(url, source: .dropped)
            self?.refresh()
        }
        tools.changed = { [weak self] in self?.context?.changed() }
    }

    static var defaultRoot: URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return support.appendingPathComponent("Overhead/Shelf", isDirectory: true)
    }

    var totalSize: Int64 { store.totalSize }

    // MARK: - NotchModule

    var section: ModuleSection? {
        ModuleSection(id: .shelf, title: "Shelf", symbol: "tray", size: size, badge: items.isEmpty ? nil : items.count) { [weak self] in
            guard let self else { return AnyView(EmptyView()) }
            return AnyView(ShelfView(module: self))
        }
    }

    /// The cards the tab shows: all but a playlist's queued videos.
    var shownCards: [DownloadCard] { downloads.visibleCards }

    /// One row of the card list: a card, or a playlist's queued videos together.
    enum CardRow: Identifiable, Equatable {
        case card(DownloadCard)
        case queued(DownloadBoard.QueuedGroup)

        var id: String {
            switch self {
            case let .card(card): card.id.uuidString
            case let .queued(group): "queued-\(group.id)"
            }
        }
    }

    /// The shown cards, each playlist's queued row under its last shown card (at the end when
    /// none of its cards shows).
    var cardRows: [CardRow] {
        let cards = shownCards
        var groups = downloads.queuedGroups
        var rows: [CardRow] = []
        for (index, card) in cards.enumerated() {
            rows.append(.card(card))
            guard let group = card.group, !cards[(index + 1)...].contains(where: { $0.group == group }),
                  let found = groups.firstIndex(where: { $0.id == group })
            else { continue }
            rows.append(.queued(groups.remove(at: found)))
        }
        return rows + groups.map(CardRow.queued)
    }

    /// The cards' rows (link card included); a choosing card's row is taller, and taller again
    /// with the playlist switch.
    var cardsHeight: CGFloat {
        let start = (linkOffer == nil ? 0 : Self.cardRowHeight) + (tools.isShown ? Self.cardRowHeight : 0)
            + CGFloat(conversions.board.jobs.count) * Self.cardRowHeight
        return cardRows.reduce(start) { height, row in
            switch row {
            case let .card(card) where card.isChoosing:
                height + Self.choosingRowHeight + (card.showsPlaylistSwitch ? Self.switchRowHeight : 0)
            case .card: height + Self.cardRowHeight
            case .queued: height + Self.summaryRowHeight
            }
        }
    }

    /// How many of the playlist's videos already run or wait on the shelf.
    func alreadyOnBoard(_ info: PlaylistInfo) -> Int { downloads.alreadyOnBoard(info) }

    /// The most the cards may take: the shell's largest open panel less the files part; past
    /// it the card list scrolls.
    static let cardsMaxHeight = ShellLook.openMaxSize.height - sectionSize.height

    /// Recent downloads shows as its own screen in place of the whole tab, with Back, like
    /// System's detail screens. Left whenever the panel closes.
    private(set) var showsHistory = false
    /// The screen's title row and the gap under it.
    static let historyHeaderHeight: CGFloat = 40
    static let historyRowHeight: CGFloat = 28

    func openHistory() {
        guard !showsHistory else { return }
        showsHistory = true
        context?.changed()
    }

    func closeHistory() {
        guard showsHistory else { return }
        showsHistory = false
        context?.changed()
    }

    /// The tab grows by one row per card, up to the shell's largest open size; the history
    /// screen fits its rows, never smaller than the shelf.
    var size: CGSize {
        if showsHistory {
            let rows = Self.historyHeaderHeight + CGFloat(max(history.count, 1)) * Self.historyRowHeight
            return CGSize(width: Self.sectionSize.width, height: min(max(rows, Self.sectionSize.height), ShellLook.openMaxSize.height))
        }
        return CGSize(width: Self.sectionSize.width, height: Self.sectionSize.height + min(cardsHeight, Self.cardsMaxHeight))
    }

    /// Offered for the Home editor; not in the default Home list.
    var widgets: [ModuleWidget] {
        [ModuleWidget(id: "shelf", title: "Shelf", width: 150) { [weak self] in
            guard let self else { return AnyView(EmptyView()) }
            return AnyView(ShelfWidget(module: self))
        }]
    }

    /// The download, while it runs: a progress ring left, the percentage right (the `download`
    /// kind) - the user's pick.
    var liveItems: [LiveItem] {
        var items: [LiveItem] = []
        let running = downloads.runningCards
        if !running.isEmpty {
            let totals = Self.downloadTotals(running)
            items.append(LiveItem(
                feature: LiveFeature(kind: .download),
                shoulder: Self.downloadShoulder(progress: totals.progress, running: totals.running),
                notice: Self.downloadNotice.id
            ))
        }
        // Running conversions share one shoulder of their own (`.conversion`).
        if let conversion = conversions.liveItem { items.append(conversion) }
        return items
    }

    private static func shownPercent(_ card: DownloadCard?) -> String? {
        guard case let .running(progress, _)? = card?.phase else { return nil }
        return progress.map(percent)
    }

    static func percent(_ fraction: Double) -> String {
        "\(Int((min(max(fraction, 0), 1) * 100).rounded(.down)))%"
    }

    func attach(_ context: ModuleContext) {
        self.context = context
        conversions.now = { [weak self] in self?.now ?? 0 }
        conversions.changed = { [weak self] in self?.context?.changed() }
        conversions.peek = { [weak self] in self?.context?.peek($0) }
        conversions.cleanLeftovers()
        DownloadJobFolders.cleanLeftovers(in: downloadsFolder)
        if let chosen = chosenFolder, chosen.standardizedFileURL != downloadsFolder.standardizedFileURL {
            DownloadJobFolders.cleanLeftovers(in: chosen)
        }
        applyLimit()
        settingsObservation = context.settings.observe { [weak self] _ in
            self?.applyLimit()
            self?.syncWatcher()
        }
        drags.onSignal = { [weak self] in self?.dragSignal($0) }
        if pocket == nil, let shakes {
            let model = PocketModel(actions: PocketActions(shelf: self))
            pocket = PocketController(model: model, shakes: shakes, presenter: makePocketPresenter?(model))
        }
        isWatching = true
        syncWatcher()
        prune()
        pruneTimer?.invalidate()
        pruneTimer = Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.prune() }
        }
    }

    /// Opening the panel on the Shelf (or on Home with the shelf widget) checks the clipboard
    /// once for a video link: no polling and no event monitors.
    func visibilityChanged(_ visibility: ModuleVisibility) {
        let opened = self.visibility == .hidden && visibility != .hidden
        self.visibility = visibility
        if visibility != .full { pasteSession?.end() }
        guard visibility != .hidden else {
            showsHistory = false
            pendingConvert = nil
            releasePicker()
            return
        }
        prune()
        expireCards()
        conversions.expire()
        if opened, isWatching { checkClipboard() }
    }

    /// Not in use stops the optional work: the drag watcher and the clipboard's link check
    /// (a pending one is dropped). Owed work goes on: downloads and conversions in flight,
    /// publishing, the shelf's cleanup. Starting again is silent: nothing here peeks.
    func usageChanged(_ inUse: Bool) {
        guard inUse != isWatching else { return }
        isWatching = inUse
        syncWatcher()
        if !inUse {
            endDrag()
            clipboardCheck?.cancel()
            linkCheck?.cancel()
            linkCheck = nil
            // The next open after resuming reads the clipboard again.
            checkedChangeCount = nil
        }
    }

    var settingsContent: AnyView? { AnyView(ShelfSettingsView(module: self)) }

    /// The drag watcher runs while the Shelf is in use (the notch path) or the Pocket is on
    /// (shakes only: the notch path stays off while not in use); it stops when both are off.
    private func syncWatcher() {
        let pocketOn = shakes != nil && self.pocketOn
        if shakes?.pocketEnabled != pocketOn { shakes?.pocketEnabled = pocketOn }
        if isWatching || pocketOn {
            drags.start()
        } else {
            drags.stop()
        }
    }

    // MARK: - Drags

    private func dragSignal(_ signal: DragSignal) {
        switch signal {
        case .started:
            guard isWatching, !isDragActive else { return }
            let files = drags.payload().filter(\.isFileURL)
            dropTiles = convertActions(for: files).isEmpty ? [.filesTray, .airDrop] : DropTile.allCases
            tilesSession = drags.dragSession
            isDragActive = true
            context?.holdPanelOpen(true, showing: .shelf)
        case .ended:
            endDrag()
        }
    }

    /// The drag is over (dropped on a tile, dropped elsewhere, cancelled): the tiles go and the
    /// hold is released; the usual hover rules then decide.
    private func endDrag() {
        guard isDragActive else { return }
        isDragActive = false
        // The pocket's Convert picker keeps its own hold.
        if !holdsPicker { context?.holdPanelOpen(false) }
    }

    /// The tile under a point of the tab, while this drag's drop belongs to the tiles; nil means
    /// the shelf itself. The tiles share the width evenly and their gaps go to the nearest one.
    /// The watcher often sees the button go up before AppKit delivers the drop, so the tiles keep
    /// that drag session's drop after `.ended` took them off the screen.
    private func tile(at point: CGPoint, in size: CGSize) -> DropTile? {
        guard isDragActive || tilesSession == drags.dragSession, size.width > 0 else { return nil }
        let index = Int(point.x / size.width * CGFloat(dropTiles.count))
        return dropTiles[min(max(index, 0), dropTiles.count - 1)]
    }

    /// A drag moved over the tab: lights the tile it is on. True when a drop there would be
    /// taken: Files Tray takes anything, AirDrop and Convert files only; without tiles, the
    /// files screen parks anything.
    func aim(_ kind: ShelfDropKind, at point: CGPoint, in size: CGSize) -> Bool {
        guard let tile = tile(at: point, in: size) else {
            dragLeft()
            return screen == .files
        }
        let takes = tile == .filesTray || kind == .files
        let aimed = takes ? tile : nil
        if aimedTile != aimed { aimedTile = aimed }
        return takes
    }

    /// The drag left the tab or is over.
    func dragLeft() {
        if aimedTile != nil { aimedTile = nil }
    }

    /// A drop on the tab: on the tile under it, or on the shelf when no tiles are offered.
    func drop(_ drops: [ShelfDrop], at point: CGPoint, in size: CGSize) -> Bool {
        dragLeft()
        if let tile = tile(at: point, in: size) { return drop(drops, on: tile) }
        return screen == .files && dropOnShelf(drops)
    }

    /// The first destination of a drag session to claim its drop wins; every later one in the
    /// same session is refused before it schedules anything.
    private func claimDrop() -> Bool {
        let session = drags.dragSession
        guard claimedSession != session else { return false }
        claimedSession = session
        return true
    }

    /// A drop on one of the drag's tiles; false when the tile refuses it (already taken by
    /// another destination, nothing it can use). Synchronous, so the drop destination returns
    /// the real verdict; Files Tray's copying runs on (`settle()` waits for it).
    @discardableResult
    func drop(_ urls: [URL], on tile: DropTile) -> Bool {
        guard claimedSession != drags.dragSession else { return false }
        switch tile {
        case .filesTray:
            guard !urls.isEmpty else { return false }
        case .airDrop:
            guard urls.contains(where: \.isFileURL) else { return false }
        case .convert:
            guard !convertActions(for: urls.filter(\.isFileURL)).isEmpty else { return false }
        }
        guard claimDrop() else { return false }
        endDrag()
        switch tile {
        case .filesTray:
            let previous = imports
            imports = Task { [weak self] in
                await previous?.value
                await self?.drop(urls)
            }
        case .airDrop: airDrop(urls)
        case .convert:
            let files = urls.filter(\.isFileURL)
            // Office files take their PDF export at once; the rest wait in
            // the picker.
            if let smart = conversions.catalogue.smartDefault(for: files) {
                convert(files, action: smart, origin: .dropped)
            } else {
                pendingConvert = files
            }
        }
        return true
    }

    /// A drop on the shelf itself (its tab body, the Home widget): today's drop, unless another
    /// destination already took this drag session's drop. Synchronous, like the tiles' drop, so
    /// the destination returns the real verdict; the copying runs on (`settle()` waits).
    @discardableResult
    func dropOnShelf(_ urls: [URL]) -> Bool {
        guard !urls.isEmpty, claimDrop() else { return false }
        let previous = imports
        imports = Task { [weak self] in
            await previous?.value
            await self?.drop(urls)
        }
        return true
    }

    // MARK: - Pocket

    /// Holds the notch panel open on the Shelf (true) for the Convert picker of files the pocket
    /// handed to Convert, and lets it go (false) on a choice, Cancel or the panel going away:
    /// the pocket sits outside the notch, so nothing else would show the picker, and the drag
    /// end and the pointer leaving must not close it. Set by the app to the shell's
    /// `holdOpenAnywhere` (it also works with no notch screen); unset, the module's own hold.
    @ObservationIgnored var opensConvertPicker: (@MainActor (Bool) -> Void)?

    /// The picker now waits for a choice on the pocket's files: hold the panel on it.
    private func holdPicker() {
        holdsPicker = true
        if let opensConvertPicker {
            opensConvertPicker(true)
        } else {
            context?.holdPanelOpen(true, showing: .shelf)
        }
    }

    /// The picker is gone: its hold goes, unless a notch drag holds the panel itself.
    private func releasePicker() {
        guard holdsPicker else { return }
        holdsPicker = false
        if let opensConvertPicker {
            opensConvertPicker(false)
            if isDragActive { context?.holdPanelOpen(true, showing: .shelf) }
        } else if !isDragActive {
            context?.holdPanelOpen(false)
        }
    }

    /// The pocket's held files moved onto the shelf, as a Files Tray drop copies them in
    /// (originals untouched), with no drag-session claim: the pocket's Files Tray click is not
    /// a drop. Each distinct file (by standardized URL) is copied once and
    /// reported on its own, so the pocket lets go of exactly the committed ones. Web links and
    /// files that cannot be copied fail. Leaves `problem` alone: the pocket shows its own.
    func keep(_ urls: [URL]) async -> [URL: Result<ShelfItem, any Error>] {
        // After copies already queued, so the shelf's order follows the order of arrival.
        await imports?.value
        let root = store.root
        var results: [URL: Result<ShelfItem, any Error>] = [:]
        var seen: Set<URL> = []
        for url in urls where seen.insert(url.standardizedFileURL).inserted {
            guard url.isFileURL else {
                results[url] = .failure(CocoaError(.fileReadUnsupportedScheme))
                continue
            }
            do {
                let staged = try await Task.detached { try ShelfStore.stage(url, in: root) }.value
                results[url] = .success(try store.commit(staged, source: .dropped))
            } catch {
                results[url] = .failure(error)
            }
        }
        refresh()
        return results
    }

    /// A physical drop on one of the pocket's tiles: the Shelf's own tile drop (it validates and
    /// claims this drag session's drop); Convert's picker is then shown through
    /// `opensConvertPicker`.
    @discardableResult
    func dropFromPocket(_ urls: [URL], on tile: DropTile) -> Bool {
        guard drop(urls, on: tile) else { return false }
        if tile == .convert, pendingConvert != nil { holdPicker() }
        return true
    }

    /// The pocket's held files on Convert, by a click: as the Convert tile, but no drag session
    /// is read or claimed. Office files take their PDF export at once; the rest wait in the
    /// picker, shown through `opensConvertPicker`. False when Convert has nothing for them.
    @discardableResult
    func convertHeld(_ urls: [URL]) -> Bool {
        let files = urls.filter(\.isFileURL)
        guard !convertActions(for: files).isEmpty else { return false }
        if let smart = conversions.catalogue.smartDefault(for: files) {
            convert(files, action: smart, origin: .dropped)
        } else {
            pendingConvert = files
            holdPicker()
        }
        return true
    }

    // MARK: - Actions

    /// Files and folders dropped on the shelf are copied in off the main actor, originals kept;
    /// a dropped web link gets a choosing card (the first one).
    func drop(_ urls: [URL]) async {
        if let link = urls.first(where: VideoLink.isWebLink) { choose(link) }
        await importFiles(urls.filter(\.isFileURL), source: .dropped)
    }

    /// Waits for files still being copied in.
    func settle() async {
        await clipboardCheck?.value
        for search in Array(trackSearches.values) { await search.value }
        await imports?.value
        await conversions.settle()
    }

    private func importFiles(_ files: [URL], source: ShelfItem.Source) async {
        let root = store.root
        var failed: [String] = []
        for url in files {
            do {
                let staged = try await Task.detached { try ShelfStore.stage(url, in: root) }.value
                try store.commit(staged, source: source)
            } catch {
                failed.append(url.lastPathComponent)
            }
        }
        refresh()
        if let first = failed.first {
            problem = failed.count == 1 ? "Could not add \(first)" : "Could not add \(failed.count) items"
        } else if !files.isEmpty {
            problem = nil
        }
    }

    // MARK: - Link card

    private func checkClipboard() {
        let count = links.changeCount
        guard count != checkedChangeCount else { return }
        checkedChangeCount = count
        clipboardCheck = Task { [weak self] in
            guard let self else { return }
            let peek = await links.peek()
            // A read that finished after a newer one started (or after the clipboard changed
            // again, or the Shelf went out of use) changes nothing.
            guard isWatching, count == checkedChangeCount, count == links.changeCount else { return }
            let offer = linkMemory.offer(for: peek, changeCount: count)
            linkCheck?.cancel()
            linkCheck = nil
            if let found = offer, let link = found.link, LinkVideoCheck.needsCheck(link) {
                if linkOffer != nil {
                    linkOffer = nil
                    context?.changed()
                }
                guard let probe = LinkVideoCheck.probeLink(link) else { return }
                checkForVideo(found, probe: probe)
                return
            }
            guard offer != linkOffer else { return }
            linkOffer = offer
            context?.changed()
        }
    }

    /// An X post's card is raised once the quiet check finds a video, and only while the
    /// clipboard still holds that post; no video or a failed check shows nothing.
    private func checkForVideo(_ offer: LinkOffer, probe: URL) {
        let checker = makeLinkChecker()
        linkCheck = checker
        checker.check(probe) { [weak self] found in
            guard let self, self.linkCheck === checker else { return }
            self.linkCheck = nil
            guard found, self.checkedChangeCount == offer.changeCount, self.links.changeCount == offer.changeCount,
                  self.linkOffer != offer
            else { return }
            self.linkOffer = offer
            self.context?.changed()
        }
    }

    /// The link card's download button: a choosing card for the link. A link that could not be read silently is read now;
    /// macOS may ask the user once.
    func downloadOffer() {
        guard let offer = linkOffer else { return }
        let link = offer.link ?? links.pastedText().flatMap(Self.parseLink)
        linkMemory.dismiss(offer)
        linkOffer = nil
        context?.changed()
        guard let link else {
            problem = "The clipboard has no web link"
            return
        }
        choose(link)
    }

    func dismissOffer() {
        guard let offer = linkOffer else { return }
        linkMemory.dismiss(offer)
        linkOffer = nil
        context?.changed()
    }

    // MARK: - Download

    /// The "Paste link" button: a click, for a link the card did not offer by itself.
    func pasteLink() {
        guard let link = links.pastedText().flatMap(Self.parseLink) else {
            problem = "The clipboard has no web link"
            return
        }
        choose(link)
    }

    /// A running card's cancel; a queued card just leaves; one waiting for its metadata run
    /// stops that run and ends as cancelled.
    func cancelDownload(_ id: UUID) {
        if let downloader = downloaders[id] {
            downloader.cancel()
        } else if awaitingProbe.remove(id) != nil {
            stopProbe(id)
            downloadEvent(.cancelled, for: id)
        } else {
            dismissCard(id)
        }
    }

    static func isWebLink(_ url: URL) -> Bool { VideoLink.isWebLink(url) }

    /// One web link, or a Spotify link (a "spotify:" URI too) as its plain web link.
    private static func parseLink(_ text: String) -> URL? {
        SpotifyLink.webLink(text) ?? VideoLink.parse(text)
    }

    private var now: TimeInterval { context?.now() ?? 0 }

    /// A choosing card with the last used options; the same link keeps its card. A link naming
    /// a playlist starts the flat run too; a playlist page runs only that.
    private func choose(_ link: URL) {
        if VideoLink.isListOnly(link) {
            problem = SpotifyLink.kind(of: link) == nil ? Self.notOneVideoProblem : TrackCardState.notOneTrack
            context?.changed()
            return
        }
        let chosen = downloads.choose(link, options: startOptions(for: link), now: now)
        // Making a card may have trimmed an old one off the board.
        forgetRemovedCards()
        if let id = chosen,
           let card = downloads.cards.first(where: { $0.id == id }), card.isChoosing {
            if card.playlistState == .loading, playlistProbers[id] == nil { startPlaylistProbe(id, link: link) }
            if let track = SpotifyLink.trackID(of: link) {
                if trackCards[id] == nil { findOnYouTubeMusic(id, track: track, from: spotifyReader) }
            } else if let track = VideoLink.yandexTrackID(link) {
                // yt-dlp's own Yandex Music reader gets an empty answer (issue #52).
                if trackCards[id] == nil { findOnYouTubeMusic(id, track: track, from: yandexReader) }
            } else if PinterestLink.handles(link) {
                // A pin has no quality or subtitles to read: no yt-dlp metadata run.
                if card.probe == nil { downloads.setProbe(id, VideoProbe()) }
            } else if !VideoLink.isPlaylistPage(link), probers[id] == nil, card.probe == nil {
                startProbe(id, link: link)
            }
        }
        problem = nil
        linkMemory.used(link)
        if linkOffer?.link == link { linkOffer = nil }
        context?.changed()
    }


    /// The last used options; a link that is audio by nature (a Yandex Music track) starts on
    /// Audio.
    private func startOptions(for link: URL) -> DownloadOptions {
        var start = options.options
        if VideoLink.prefersAudio(link) { start.kind = .audio }
        return start
    }

    /// Keeps the card's options for the next card; an audio-by-nature link's kind is not kept,
    /// so the next video still starts on what the user last chose for one.
    private func remember(_ card: DownloadCard) {
        var kept = card.options
        if VideoLink.prefersAudio(card.link) { kept.kind = options.options.kind }
        options.options = kept
    }

    /// A choosing card's options, as changed on it; a streamed track stays audio.
    func setOptions(_ id: UUID, _ options: DownloadOptions) {
        var options = options
        if trackCards[id] != nil { options.kind = .audio }
        downloads.setOptions(id, options)
        context?.changed()
    }

    /// A choosing card's download button: starts with its options and keeps them as the next
    /// card's. A whole-playlist card makes its folder first, then becomes its videos.
    func startCard(_ id: UUID) {
        if downloads.cards.first(where: { $0.id == id && $0.isChoosing })?.wholePlaylist == true {
            startPlaylist(id)
            return
        }
        // A streamed track downloads only the match the user sees on the card.
        if let streamed = trackCards[id], streamed.match == nil { return }
        guard let card = downloads.begin(id) else { return }
        // The single video goes; a late playlist answer is not wanted any more.
        stopPlaylistProbe(id)
        remember(card)
        began(card)
    }

    /// The watch-link card's "Whole playlist" switch.
    func setWholePlaylist(_ id: UUID, _ on: Bool) {
        downloads.setWholePlaylist(id, on)
        context?.changed()
    }

    /// A failed flat run's retry, on the same card.
    func retryPlaylist(_ id: UUID) {
        guard let card = downloads.cards.first(where: { $0.id == id && $0.isChoosing }),
              case .failed? = card.playlistState
        else { return }
        downloads.reloadPlaylist(id)
        startPlaylistProbe(id, link: card.link)
        context?.changed()
    }

    /// The folder `<Downloads>/<title> [<id>]` is made (or found) and checked; then the card
    /// becomes one card per video. Failing that, the card stays with the error.
    private func startPlaylist(_ id: UUID) {
        guard let card = downloads.cards.first(where: { $0.id == id && $0.isChoosing }), let info = card.playlist else { return }
        let folder = saveFolder.appendingPathComponent(info.folderName, isDirectory: true)
        do {
            try Self.makeFolder(folder)
        } catch {
            downloads.setNotice(id, "Could not create the folder \(info.folderName)")
            context?.changed()
            return
        }
        guard let started = downloads.beginPlaylist(id, folder: folder) else { return }
        forgetRemovedCards()
        stopPlaylistProbe(id)
        stopProbe(id)
        options.options = card.options
        problem = nil
        linkMemory.used(card.link)
        if linkOffer?.link == card.link { linkOffer = nil }
        context?.changed()
        for card in started { run(card) }
    }

    /// Makes the folder when missing; throws unless a writable folder is there afterwards.
    private static func makeFolder(_ folder: URL) throws {
        let files = FileManager.default
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        var isFolder: ObjCBool = false
        guard files.fileExists(atPath: folder.path, isDirectory: &isFolder), isFolder.boolValue,
              files.isWritableFile(atPath: folder.path)
        else { throw CocoaError(.fileWriteNoPermission) }
    }

    /// The failed card's retry button, with the card's own options.
    func retry(_ id: UUID) {
        guard let card = downloads.retry(id, now: now) else { return }
        began(card)
    }

    /// A card that began: its own downloader when it runs; a queued one waits for `promote`.
    private func began(_ card: DownloadCard) {
        problem = nil
        linkMemory.used(card.link)
        if linkOffer?.link == card.link { linkOffer = nil }
        context?.changed()
        if card.isRunning { run(card) }
    }

    /// The card's metadata run, started as it appears, while the user chooses.
    private func startProbe(_ id: UUID, link: URL) {
        let prober = makeProber()
        probers[id] = prober
        prober.probe(link) { [weak self] probe in self?.probed(id, probe) }
    }

    private func probed(_ id: UUID, _ probe: VideoProbe) {
        probers[id] = nil
        downloads.setProbe(id, probe)
        context?.changed()
        if awaitingProbe.remove(id) != nil, let card = downloads.cards.first(where: { $0.id == id && $0.isRunning }) {
            run(card)
        }
    }

    /// The one cleanup for cards that left the board (dismissed, expired, cancelled or
    /// trimmed): their track search stops and its state goes.
    private func forgetRemovedCards() {
        let present = Set(downloads.cards.map(\.id))
        for id in Array(trackCards.keys) where !present.contains(id) {
            trackSearches.removeValue(forKey: id)?.cancel()
            trackCards[id] = nil
        }
    }

    /// A Spotify or Yandex Music track card: its title and artist from there, then the YouTube
    /// Music match.
    func trackCard(_ id: UUID) -> TrackCardState? { trackCards[id] }

    private func findOnYouTubeMusic(_ id: UUID, track trackID: String, from reader: any StreamedTrackReading) {
        trackCards[id] = TrackCardState(track: nil, phase: .finding)
        trackSearches[id] = Task { [weak self, musicSearcher] in
            guard let track = await reader.track(trackID) else {
                self?.trackFound(id, TrackCardState(track: nil, phase: .failed(TrackCardState.unreadable)))
                return
            }
            self?.trackFound(id, TrackCardState(track: track, phase: .finding))
            let match = await TrackMatcher.find(track, using: musicSearcher)
            guard !Task.isCancelled else { return }
            self?.trackFound(id, TrackCardState(track: track, phase: match.map { .found($0) } ?? .failed(TrackCardState.noMatch)))
        }
    }

    /// Reaches the card only while it is still there.
    private func trackFound(_ id: UUID, _ state: TrackCardState) {
        guard trackCards[id] != nil, downloads.cards.contains(where: { $0.id == id }) else { return }
        trackCards[id] = state
        if state.phase != .finding { trackSearches[id] = nil }
        context?.changed()
    }

    private func stopProbe(_ id: UUID) {
        probers.removeValue(forKey: id)?.cancel()
    }

    private func startPlaylistProbe(_ id: UUID, link: URL) {
        let prober = makePlaylistProber()
        playlistProbers[id] = prober
        prober.probe(link) { [weak self] result in self?.playlistProbed(id, result) }
    }

    /// Reaches the card only while it is still being chosen.
    private func playlistProbed(_ id: UUID, _ result: PlaylistProbeResult) {
        playlistProbers[id] = nil
        downloads.setPlaylist(id, result)
        context?.changed()
    }

    private func stopPlaylistProbe(_ id: UUID) {
        playlistProbers.removeValue(forKey: id)?.cancel()
    }

    /// Starts the card's downloader, or waits while its metadata run is still under way (its
    /// time limit bounds the wait). A playlist's video starts its own run first (its running
    /// slot held meanwhile), so its height is capped before the download starts.
    private func run(_ card: DownloadCard) {
        guard downloaders[card.id] == nil else { return }
        if card.probe == nil, card.capQuality || probers[card.id] != nil {
            awaitingProbe.insert(card.id)
            // The answer may come at once, running the card from `probed`.
            if probers[card.id] == nil { startProbe(card.id, link: card.link) }
            return
        }
        // A playlist's video goes into its folder; any other into the chosen folder (nil:
        // Downloads), read now so a change applies to the next download.
        let folder = card.folder ?? chosenFolder
        let pin = PinterestLink.handles(card.link)
        let downloader = pin ? makePinterestDownloader(folder) : makeDownloader(folder)
        downloaders[card.id] = downloader
        if !pin { ytDlpUpdater?.updateIfDue() }
        let id = card.id
        let link = trackCards[id]?.match?.link ?? card.link
        downloader.start(link, options: card.options, probe: card.probe ?? VideoProbe()) { [weak self] in self?.downloadEvent($0, for: id) }
    }

    /// The card failed for want of yt-dlp or ffmpeg: its downloader said so, or the MP4
    /// conversion after it found no ffmpeg.
    private func lacksTools(_ failure: DownloadFailure, id: UUID) -> Bool {
        downloaders[id]?.missingTools != nil || failure.reason == MP4Conversion.missingTools
    }

    /// Queued cards start as running ones end.
    private func startQueued() {
        for card in downloads.promote() { run(card) }
    }

    func dismissCard(_ id: UUID) {
        if downloads.cards.contains(where: { $0.id == id && !$0.isRunning }) {
            stopProbe(id)
            stopPlaylistProbe(id)
        }
        let group = downloads.cards.first { $0.id == id && !$0.isRunning }?.group
        downloads.dismiss(id)
        forgetRemovedCards()
        if let group, let ended = downloads.endedGroup(group) { playlistEnded(ended) }
        startQueued()
        context?.changed()
    }

    /// The finished card's file in Finder (the original in Downloads, not the shelf copy).
    func reveal(_ id: UUID) {
        guard let file = downloads.cards.first(where: { $0.id == id })?.file else { return }
        opener.reveal(file)
    }

    func openFix(_ fix: DownloadFailure.Fix) {
        opener.open(fix.settingsURL)
    }

    private func expireCards() {
        let before = downloads.cards.count
        downloads.expire(now: now)
        forgetRemovedCards()
        if downloads.cards.count != before { context?.changed() }
    }

    private func downloadEvent(_ event: DownloadEvent, for id: UUID) {
        // An event for no running card changes nothing: no import, no notice.
        guard let card = downloads.cards.first(where: { $0.id == id && $0.isRunning }) else { return }
        let oldPercent = download
        if case let .failed(failure) = event {
            if lacksTools(failure, id: id) {
                tools.offer(.download) { [weak self] in self?.retry(id) }
            } else if YtDlpUpdater.looksLikeExtractorBreak(failure.detail) {
                ytDlpUpdater?.updateIfDue()
            }
        }
        let outcome = downloads.apply(event, to: id, now: now)
        forgetRemovedCards()
        let inPlaylist = card.group != nil
        switch event {
        case .info:
            break
        case let .saved(file):
            // One of a pin's several files: it joins the shelf now, the card runs on.
            context?.changed()
            let previous = imports
            imports = Task { [weak self] in
                await previous?.value
                await self?.importFiles([file], source: .downloaded)
            }
        case .progress:
            // Asked again only when a shown percentage (the card's or the notch's) changes.
            let cardNow = downloads.cards.first { $0.id == id }
            if case let (.running(old), .running(new)) = (oldPercent, download),
               old.map(Self.percent) == new.map(Self.percent),
               Self.shownPercent(card) == Self.shownPercent(cardNow), card.converting == cardNow?.converting { return }
            context?.changed()
        case .finished where inPlaylist:
            // A playlist's videos stay in its folder, which joins the shelf as one linked item
            // with its first saved video; the playlist gives one notice at the end.
            if let folder = card.folder, let group = card.group, linkedGroups.insert(group).inserted,
               (try? store.addLink(folder)) != nil {
                refresh()
            }
            context?.changed()
        case let .finished(file):
            context?.changed()
            context?.peek(PeekItem(
                key: "shelf.download", text: "Downloaded \(file.lastPathComponent)",
                symbol: ShelfSymbols.downloaded, tint: .green, notice: Self.downloadedNotice.id
            ))
            let previous = imports
            imports = Task { [weak self] in
                await previous?.value
                await self?.importFiles([file], source: .downloaded)
            }
        case let .failed(failure) where inPlaylist && !failure.isSystemic:
            context?.changed()
        case .failed:
            context?.changed()
            context?.peek(PeekItem(
                key: "shelf.download", text: "Download failed", symbol: ShelfSymbols.problem, tint: .orange,
                notice: Self.downloadFailedNotice.id
            ))
        case .cancelled:
            context?.changed()
        }
        if case let .ended(result)? = outcome {
            downloaders[id] = nil
            let title = downloads.cards.first { $0.id == card.id }?.displayTitle ?? card.displayTitle
            store.record(title: title, site: card.site, result: result)
            history = store.history
            if let group = card.group, let ended = downloads.endedGroup(group) { playlistEnded(ended) }
            startQueued()
        }
    }

    /// A playlist's last video ended: its folder joins the shelf as a link (the videos are not
    /// copied), and one notice, with the failed count.
    private func playlistEnded(_ result: DownloadBoard.GroupResult) {
        linkedGroups.remove(result.id)
        if result.finished > 0 {
            if (try? store.addLink(result.folder)) != nil { refresh() }
            let failed = result.failed > 0 ? ", \(result.failed) failed" : ""
            context?.peek(PeekItem(
                key: "shelf.download", text: "Playlist downloaded\(failed)", symbol: ShelfSymbols.downloaded, tint: .green,
                notice: Self.downloadedNotice.id
            ))
        } else if result.failed > 0 {
            context?.peek(PeekItem(
                key: "shelf.download", text: "Playlist failed", symbol: ShelfSymbols.problem, tint: .orange,
                notice: Self.downloadFailedNotice.id
            ))
        }
    }

    // MARK: - Convert

    /// The actions Convert offers for these files, the remembered one among them.
    func convertActions(for files: [URL]) -> [ConvertAction] { conversions.catalogue.actions(for: files) }

    /// The most actions the picker offers at once (2-4).
    static let pickerLimit = 4

    /// What the tab shows; the key its screen changes animate on.
    enum Screen: Equatable {
        case files
        case dropTiles
        case convertPicker
        case history
    }

    var screen: Screen {
        if isDragActive { return .dropTiles }
        if pendingConvert != nil { return .convertPicker }
        return showsHistory ? .history : .files
    }

    /// The picker's actions for the files dropped on Convert: the first `pickerLimit` in the
    /// catalogue's order, the type's last choice always among them (in the last place when it
    /// would fall past the limit).
    var pendingConvertActions: [ConvertAction] {
        guard let files = pendingConvert else { return [] }
        var shown = Array(convertActions(for: files).prefix(Self.pickerLimit))
        if let remembered = pendingConvertHighlight, !shown.contains(remembered) {
            shown[shown.count - 1] = remembered
        }
        return shown
    }

    /// The type's last choice, pre-highlighted in the picker; nil before the first.
    var pendingConvertHighlight: ConvertAction? {
        pendingConvert.flatMap(conversions.catalogue.remembered(for:))
    }

    /// Why actions that would fit the dropped files are hidden ("Install ffmpeg ...").
    var pendingConvertNotes: [String] { pendingConvert.map(conversions.catalogue.missingNotes(for:)) ?? [] }

    /// The picker lacks its video and audio actions for want of ffmpeg, and Overhead can fetch it.
    var convertNeedsTools: Bool {
        guard let note = ConvertBackend.ffmpeg.missingNote, pendingConvertNotes.contains(note) else { return false }
        return tools.isShown || !tools.missingBuilds(for: .convert).isEmpty
    }

    /// The picker's Download: fetches ffmpeg at once (the click is the consent); the picker
    /// shows its actions when it is in.
    func downloadConvertTools() {
        if tools.phase == .hidden { tools.offer(.convert) }
        tools.accept()
    }

    /// The picker's choice: the dropped files converted, once; the picker closes.
    func choosePendingConvert(_ action: ConvertAction) {
        guard let files = pendingConvert else { return }
        pendingConvert = nil
        releasePicker()
        convert(files, action: action, origin: .dropped)
    }

    func cancelPendingConvert() {
        pendingConvert = nil
        releasePicker()
    }

    /// The Convert picker's entry: one job per file (or one for an ordered multi-file action),
    /// saved in the results folder (Downloads), then linked on the shelf.
    func convert(_ files: [URL], action: ConvertAction, origin: ConversionOrigin) {
        conversions.convert(files, action: action, origin: origin)
    }

    func retryConversion(_ id: UUID) { conversions.retry(id) }

    func cancelConversion(_ id: UUID) { conversions.cancel(id) }

    func dismissConversion(_ id: UUID) { conversions.dismiss(id) }

    /// The saved result in Finder, where it was published.
    func revealConversion(_ id: UUID) {
        guard let file = conversions.board.jobs.first(where: { $0.id == id })?.result else { return }
        opener.reveal(file)
    }

    // MARK: - Selection

    func select(_ id: UUID) {
        if selection.contains(id) { selection.remove(id) } else { selection.insert(id) }
    }

    /// The selected items' files, in shelf order.
    var selectedFiles: [URL] {
        items.filter { selection.contains($0.id) }.map(fileURL(of:))
    }

    /// What the selection offers, in this order: Compress (its type's own, or a zip), Zip (the
    /// whole selection in one archive), Unzip (each selected .zip). Empty with nothing selected.
    var selectionActions: [ConvertAction] {
        let files = selectedFiles
        guard !files.isEmpty else { return [] }
        // One scan of the catalogue; Compress is picked from it as `compressAction(for:)` would.
        let offered = conversions.catalogue.actions(for: files)
        return [ConvertAction.Role.compress, .zip, .unzip].compactMap { role in offered.first { $0.role == role } }
    }

    /// Starts `action` on the selection (one job per file, Zip one for all), saved to the results
    /// folder; the selection clears. Nothing starts when the selection does not offer it.
    func runOnSelection(_ action: ConvertAction) {
        guard selectionActions.contains(action) else { return }
        let files = selectedFiles
        selection.removeAll()
        convert(files, action: action, origin: .shelf)
    }

    func remove(_ id: UUID) {
        store.remove(id)
        refresh()
    }

    func clearAll() {
        store.clear()
        refresh()
    }

    func fileURL(of item: ShelfItem) -> URL { store.fileURL(of: item) }

    /// The selected items by AirDrop, or the whole shelf when nothing is selected.
    func airDrop() {
        let chosen = selection.isEmpty ? items : items.filter { selection.contains($0.id) }
        airDrop(chosen.map(fileURL(of:)))
    }

    /// Files dropped on the AirDrop target: sent as they are, not parked. Links are ignored.
    func airDrop(_ urls: [URL]) {
        let files = urls.filter(\.isFileURL)
        guard !files.isEmpty else { return }
        guard sharing.canSend(files) else {
            problem = "AirDrop is not available"
            return
        }
        sharing.send(files)
    }

    /// The preview window for a file, parked or linked (a conversion's result); a linked folder
    /// (a playlist, an unzipped zip) is shown in Finder, where it lives.
    func preview(_ item: ShelfItem) {
        let url = fileURL(of: item)
        if item.isLinked, Self.isFolder(url) {
            opener.reveal(url)
        } else {
            previewer.show(url)
        }
    }

    private static func isFolder(_ url: URL) -> Bool {
        var isFolder: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder) && isFolder.boolValue
    }

    /// The most file names a zip's hover peek lists.
    /// Four fit the tab's smallest files area with the title and the count of the rest.
    nonisolated static let zipPeekLimit = 4

    /// What a parked .zip holds, for its hover peek (`ZipPeek.summary`). Read and summed up off
    /// the main actor; cancelling the caller (the hover ending) cancels that work. nil for
    /// anything not a zip, a zip that cannot be read, or a cancelled peek.
    func zipPeek(_ item: ShelfItem) async -> ZipPeek? {
        let url = fileURL(of: item)
        guard ConvertCatalogue.type(of: url)?.conforms(to: .zip) == true else { return nil }
        let archiver = self.archiver
        let work = Task.detached(priority: .userInitiated) { () -> ZipPeek? in
            guard let entries = try? await archiver.list(url), !Task.isCancelled else { return nil }
            return ZipPeek.summary(of: entries, limit: Self.zipPeekLimit)
        }
        return await withTaskCancellationHandler {
            await work.value
        } onCancel: {
            work.cancel()
        }
    }

    /// "3 items, 12.4 MB" for the tab's header.
    static func sizeLine(count: Int, bytes: Int64) -> String {
        guard count > 0 else { return "Empty" }
        let size = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
        return "\(count) \(count == 1 ? "item" : "items"), \(size)"
    }

    // MARK: - Paste and dropped text or pictures

    /// The pointer came onto (or left) the Shelf tab's files screen. On it, the panel takes the
    /// keyboard so Cmd-V reaches the Shelf without a click; off it, the keyboard
    /// goes back to the app that had it, and the usual hover rules close the panel. Only while
    /// the Shelf's own tab is shown and no drag is under way.
    func pointerOnShelf(_ inside: Bool) {
        guard inside else {
            pasteSession?.end()
            return
        }
        guard pasteSession == nil, visibility == .full, !isDragActive else { return }
        let keys = pasteKeys
        guard let session = context?.beginKeyboardSession(onEnd: { [weak self] _ in
            keys.stop()
            self?.pasteSession = nil
        }) else { return }
        pasteSession = session
        keys.start { [weak self] in
            guard let self else { return }
            self.paste(from: self.pasteboard())
        }
    }

    /// Cmd-V on the Shelf tab: copied files are copied in as a drop copies them, a clipboard
    /// holding only a web link gets today's download card, a picture becomes a PNG and text a
    /// .txt named by its first words. Nothing while another tab or Home is shown.
    @discardableResult
    func paste(from pasteboard: NSPasteboard) -> Bool {
        guard visibility == .full else { return false }
        switch ShelfPaste.read(pasteboard) {
        case .files(let urls): return importLater(urls)
        case .link(let link):
            choose(link)
            return true
        case .clip(let clip): return add(clip)
        case .nothing: return false
        }
    }

    /// A drag dropped on one of the tiles: URLs keep today's path (`drop(_:on:)`); text or a
    /// picture lands on Files Tray only.
    @discardableResult
    func drop(_ drops: [ShelfDrop], on tile: DropTile) -> Bool {
        let urls = Self.urls(in: drops)
        if !urls.isEmpty { return drop(urls, on: tile) }
        guard case .clip(let clip) = ShelfPaste.content(of: drops) else { return false }
        return dropClip(clip, on: tile)
    }

    /// A drag dropped on the shelf itself (its tab body, the Home widget).
    @discardableResult
    func dropOnShelf(_ drops: [ShelfDrop]) -> Bool {
        let urls = Self.urls(in: drops)
        if !urls.isEmpty { return dropOnShelf(urls) }
        guard case .clip(let clip) = ShelfPaste.content(of: drops), claimDrop() else { return false }
        return add(clip)
    }

    /// Text or a picture dropped on a tile (the notch's or the pocket's): Files Tray writes it
    /// onto the shelf, once per drag session; AirDrop and Convert take files only.
    @discardableResult
    func dropClip(_ clip: ShelfClip, on tile: DropTile) -> Bool {
        guard tile == .filesTray, claimDrop() else { return false }
        endDrag()
        return add(clip)
    }

    /// Writes a clip as a file the pocket holds (it is not on the shelf), named clear of `taken`.
    func writeLoose(_ clip: ShelfClip, avoiding taken: Set<String>) -> URL? {
        try? store.writeLoose(ShelfPaste.data(for: clip), named: ShelfPaste.name(for: clip, at: Date()), taken: taken)
    }

    func removeLoose(_ url: URL) { store.removeLoose(url) }

    /// A lone web link pasted into the pocket: the download card, as on the Shelf.
    func offerPastedLink(_ link: URL) { choose(link) }

    private func add(_ clip: ShelfClip) -> Bool {
        do {
            try store.add(data: ShelfPaste.data(for: clip), named: ShelfPaste.name(for: clip, at: Date()))
            problem = nil
        } catch {
            problem = "Could not add the pasted \(clip.isImage ? "picture" : "text")"
            return false
        }
        refresh()
        return true
    }

    /// Copies files in after copies already queued, as a drop does, with no drag-session claim.
    private func importLater(_ urls: [URL]) -> Bool {
        guard !urls.isEmpty else { return false }
        let previous = imports
        imports = Task { [weak self] in
            await previous?.value
            await self?.drop(urls)
        }
        return true
    }

    private static func urls(in drops: [ShelfDrop]) -> [URL] {
        drops.compactMap { drop in
            if case .url(let url) = drop { return url }
            return nil
        }
    }

    func prune() {
        if !store.prune().isEmpty || items != store.items { refresh() }
        if history != store.history { history = store.history }
    }

    private func refresh() {
        items = store.items
        selection.formIntersection(Set(items.map(\.id)))
    }
}

import Foundation
@testable import Overhead

/// Records what a module asks of the shell.
@MainActor
final class ContextRecorder {
    struct Hold: Equatable {
        var held: Bool
        var section: SectionID?
    }

    var now: TimeInterval = 0
    private(set) var holds: [Hold] = []
    private(set) var peeks: [PeekItem] = []
    private(set) var shownSections: [SectionID] = []
    private(set) var changes = 0

    /// Keep the recorder alive as long as the module may call it; calls after it is gone are
    /// dropped.
    lazy var context = ModuleContext(
        now: { [weak self] in self?.now ?? 0 },
        changed: { [weak self] in self?.changes += 1 },
        peek: { [weak self] in self?.peeks.append($0) },
        showSection: { [weak self] in self?.shownSections.append($0) },
        holdOpen: { [weak self] in self?.holds.append(Hold(held: $0, section: $1)) }
    )

    /// True while the last hold call holds the panel open.
    var isHeld: Bool { holds.last?.held ?? false }
}

@MainActor
final class FakeDragWatcher: DragWatching {
    var onSignal: ((DragSignal) -> Void)?
    private(set) var isRunning = false
    /// What the drag under way carries, as the drag pasteboard would list it.
    var payloadURLs: [URL] = []
    private(set) var payloadReads = 0

    func payload() -> [URL] {
        payloadReads += 1
        return payloadURLs
    }

    func start() { isRunning = true }
    func stop() { isRunning = false }

    /// The drag pasteboard's change count: each new drag session moves it, `.started` or not.
    var dragSession = 0

    /// `.started` stands for a new drag session reaching the notch.
    func send(_ signal: DragSignal) {
        if signal == .started { dragSession += 1 }
        onSignal?(signal)
    }

    // Pocket, used only when a test hands this watcher over as the module's `shakes`.
    var pocketEnabled = false
    var onShake: ((CGPoint) -> Void)?
    var suppressShake: () -> Bool = { false }

    /// A shake in the drag under way, as the real watcher reports it.
    func shake(at point: CGPoint) {
        guard pocketEnabled, !suppressShake() else { return }
        onShake?(point)
    }
}

extension FakeDragWatcher: ShakeWatching {}

@MainActor
final class FakeSharing: FileSharing {
    var available = true
    private(set) var sent: [[URL]] = []

    func canSend(_ urls: [URL]) -> Bool { available && !urls.isEmpty }
    func send(_ urls: [URL]) { sent.append(urls) }
}

@MainActor
final class FakePreviewer: FilePreviewing {
    private(set) var shown: [URL] = []
    func show(_ url: URL) { shown.append(url) }
}

@MainActor
final class FakeDownloader: VideoDownloading {
    private(set) var started: [URL] = []
    private(set) var startedOptions: [DownloadOptions] = []
    private(set) var probes: [VideoProbe] = []
    private(set) var cancels = 0
    private var onEvent: (@MainActor (DownloadEvent) -> Void)?
    var missingTools: String?
    var isRunning: Bool { onEvent != nil }

    func start(_ link: URL, options: DownloadOptions, probe: VideoProbe, onEvent: @escaping @MainActor (DownloadEvent) -> Void) {
        guard self.onEvent == nil else { return }
        started.append(link)
        startedOptions.append(options)
        probes.append(probe)
        if let missingTools {
            onEvent(.failed(DownloadFailure(missingTools)))
            return
        }
        self.onEvent = onEvent
    }

    func cancel() { cancels += 1 }

    func send(_ event: DownloadEvent) {
        let handler = onEvent
        switch event {
        case .progress, .info, .saved: break
        default: onEvent = nil
        }
        handler?(event)
    }
}

/// The module's downloader factory: a new fake per download, as the app makes a new
/// yt-dlp downloader per card.
@MainActor
final class FakeDownloaders {
    private(set) var made: [FakeDownloader] = []
    /// The folder each downloader was made for, nil for Downloads.
    private(set) var folders: [URL?] = []
    var missingTools: String?

    func make(folder: URL? = nil) -> any VideoDownloading {
        let downloader = FakeDownloader()
        downloader.missingTools = missingTools
        made.append(downloader)
        folders.append(folder)
        return downloader
    }

    var started: [URL] { made.flatMap(\.started) }
    var startedOptions: [DownloadOptions] { made.flatMap(\.startedOptions) }
    var cancels: Int { made.reduce(0) { $0 + $1.cancels } }
    var running: [FakeDownloader] { made.filter(\.isRunning) }
    var probes: [VideoProbe] { made.flatMap(\.probes) }

    /// To the newest running download.
    func send(_ event: DownloadEvent) { running.last?.send(event) }
}

/// One metadata run per choosing card. By default each answers at once with `answer`
/// (nothing found); with `holds` it waits for `finish`.
@MainActor
final class FakeProbers {
    final class Prober: VideoProbing {
        let owner: FakeProbers
        private(set) var link: URL?
        private(set) var cancelled = false
        private var done: (@MainActor (VideoProbe) -> Void)?

        init(owner: FakeProbers) { self.owner = owner }

        func probe(_ link: URL, done: @escaping @MainActor (VideoProbe) -> Void) {
            self.link = link
            if owner.holds { self.done = done } else { done(owner.answer) }
        }

        func cancel() {
            cancelled = true
            done = nil
        }

        func finish(_ probe: VideoProbe) {
            let done = self.done
            self.done = nil
            done?(probe)
        }

        var isWaiting: Bool { done != nil }
    }

    var holds = false
    var answer = VideoProbe()
    private(set) var made: [Prober] = []

    func make() -> any VideoProbing {
        let prober = Prober(owner: self)
        made.append(prober)
        return prober
    }
}

/// One flat playlist run per playlist card; each waits for `finish` unless `answer` is set,
/// which it gives at once.
@MainActor
final class FakePlaylistProbers {
    final class Prober: PlaylistProbing {
        let owner: FakePlaylistProbers
        private(set) var link: URL?
        private(set) var cancelled = false
        private var done: (@MainActor (PlaylistProbeResult) -> Void)?

        init(owner: FakePlaylistProbers) { self.owner = owner }

        func probe(_ link: URL, done: @escaping @MainActor (PlaylistProbeResult) -> Void) {
            self.link = link
            if let answer = owner.answer { done(answer) } else { self.done = done }
        }

        func cancel() {
            cancelled = true
            done = nil
        }

        func finish(_ result: PlaylistProbeResult) {
            let done = self.done
            self.done = nil
            done?(result)
        }

        var isWaiting: Bool { done != nil }
    }

    var answer: PlaylistProbeResult?
    private(set) var made: [Prober] = []

    func make() -> any PlaylistProbing {
        let prober = Prober(owner: self)
        made.append(prober)
        return prober
    }
}

/// The quiet "does this X post hold a video" check; each waits for `finish`.
@MainActor
final class FakeLinkCheckers {
    final class Checker: LinkVideoChecking {
        private(set) var link: URL?
        private(set) var cancelled = false
        private var done: (@MainActor (Bool) -> Void)?

        func check(_ link: URL, done: @escaping @MainActor (Bool) -> Void) {
            self.link = link
            self.done = done
        }

        func cancel() {
            cancelled = true
            done = nil
        }

        func finish(_ found: Bool) {
            let done = self.done
            self.done = nil
            done?(found)
        }
    }

    private(set) var made: [Checker] = []

    func make() -> any LinkVideoChecking {
        let checker = Checker()
        made.append(checker)
        return checker
    }
}

@MainActor
final class FakeLinks: LinkSource {
    /// What "Paste" (an explicit read, which may ask the user) returns.
    var text: String?
    /// What the silent check on panel open finds.
    var peekResult: ClipboardPeek = .nothing
    var changeCount = 0
    private(set) var peeks = 0
    private(set) var reads = 0
    /// With `holdsPeeks`, each silent check waits for `releasePeek`, in any order.
    var holdsPeeks = false
    private var heldPeeks: [CheckedContinuation<ClipboardPeek, Never>?] = []
    var heldPeekCount: Int { heldPeeks.count }

    func peek() async -> ClipboardPeek {
        peeks += 1
        guard holdsPeeks else { return peekResult }
        return await withCheckedContinuation { heldPeeks.append($0) }
    }

    func releasePeek(_ index: Int, _ result: ClipboardPeek) {
        heldPeeks[index]?.resume(returning: result)
        heldPeeks[index] = nil
    }

    func pastedText() -> String? {
        reads += 1
        return text
    }
}

@MainActor
final class FakeOpener: SystemOpening {
    private(set) var opened: [URL] = []
    private(set) var revealed: [URL] = []
    func open(_ url: URL) { opened.append(url) }
    func reveal(_ url: URL) { revealed.append(url) }
}

extension ShelfModule {
    /// The module as the tests before playlists made it: no playlist run ever answers, and a
    /// playlist's folder would go beside the shelf root (a temporary folder), never into the
    /// real Downloads.
    convenience init(
        store: ShelfStore,
        drags: any DragWatching,
        sharing: any FileSharing,
        previewer: any FilePreviewing,
        makeDownloader: @escaping @MainActor (URL?) -> any VideoDownloading,
        makeProber: @escaping @MainActor () -> any VideoProbing,
        links: any LinkSource,
        opener: any SystemOpening = FakeOpener(),
        options: DownloadOptionsStore = DownloadOptionsStore(),
        makeLinkChecker: @escaping @MainActor () -> any LinkVideoChecking = FakeLinkCheckers().make,
        spotifyReader: any StreamedTrackReading = FakeSpotifyReader(),
        yandexReader: any StreamedTrackReading = FakeSpotifyReader(),
        musicSearcher: any MusicSearching = FakeMusicSearcher(),
        makePinterestDownloader: @escaping @MainActor (URL?) -> any VideoDownloading = FakeDownloaders().make
    ) {
        self.init(
            store: store, drags: drags, sharing: sharing, previewer: previewer,
            makeDownloader: makeDownloader, makeProber: makeProber, makePlaylistProber: FakePlaylistProbers().make,
            downloadsFolder: store.root.deletingLastPathComponent().appendingPathComponent("Downloads", isDirectory: true),
            links: links, opener: opener, options: options, makeLinkChecker: makeLinkChecker,
            spotifyReader: spotifyReader, yandexReader: yandexReader, musicSearcher: musicSearcher,
            makePinterestDownloader: makePinterestDownloader
        )
    }

    /// "Paste link", then the new card's download button with the options it shows.
    func pasteAndStart() {
        pasteLink()
        startChoosing()
    }

    /// The download button of the newest choosing card.
    func startChoosing() {
        if let card = downloads.cards.first(where: { $0.phase == .choosing }) { startCard(card.id) }
    }
}

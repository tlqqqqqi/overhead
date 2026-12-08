import AppKit
import SwiftUI
import Testing
import UniformTypeIdentifiers
@testable import Overhead

struct SweepingSegmentTests {
    @Test func theSegmentCrossesTheWholeTrackAndStartsOver() {
        let width: CGFloat = 200
        let segment = width * SweepingSegment.length
        let start = -segment
        let atZero = SweepingSegment.offset(at: 0, width: width)
        #expect(abs(atZero - start) < 0.001, "\(atZero) vs \(start)")
        #expect(abs(SweepingSegment.offset(at: SweepingSegment.period / 2, width: width) - (width - segment) / 2) < 0.001)
        let atPeriod = SweepingSegment.offset(at: SweepingSegment.period, width: width)
        #expect(abs(atPeriod - start) < 0.001, "\(atPeriod) vs \(start)")
    }

    @Test func theRunningLineSaysPercentAndSize() {
        #expect(DownloadCardView.runningLine(site: "YouTube", progress: nil, size: nil) == "YouTube \u{00B7} Starting")
        #expect(DownloadCardView.runningLine(site: "YouTube", progress: nil, size: 687_000_000) == "YouTube \u{00B7} Finishing 687 MB")
        #expect(DownloadCardView.runningLine(site: "YouTube", progress: 0.424, size: nil) == "YouTube \u{00B7} 42%")
        #expect(DownloadCardView.runningLine(site: "YouTube", progress: 0.424, size: 56_000_000)
            .hasPrefix("YouTube \u{00B7} 42% of 56"))
    }
}

/// Renders the Shelf tab's download states to PNGs for a look against the references. Runs
/// only when `OVERHEAD_RENDER_DIR` is set (pass `TEST_RUNNER_OVERHEAD_RENDER_DIR=<dir>` to
/// xcodebuild); writes nowhere else.
@MainActor
struct ShelfRenderTests {
    nonisolated static let folder = ProcessInfo.processInfo.environment["OVERHEAD_RENDER_DIR"]

    @Test(.enabled(if: folder != nil))
    func renderTheDownloadStates() async throws {
        let folder = URL(fileURLWithPath: try #require(Self.folder), isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let temp = try TempDir()

        func makeModule() -> (ShelfModule, FakeDownloaders, FakeLinks) {
            let downloader = FakeDownloaders()
            let links = FakeLinks()
            let module = ShelfModule(
                store: ShelfStore(root: temp.url.appendingPathComponent("Shelf-\(UUID().uuidString)")),
                drags: FakeDragWatcher(), sharing: FakeSharing(), previewer: FakePreviewer(),
                makeDownloader: downloader.make, makeProber: FakeProbers().make, links: links, opener: FakeOpener()
            )
            return (module, downloader, links)
        }

        // 1. A copied video link on an empty shelf.
        do {
            let (module, _, links) = makeModule()
            let shell = ContextRecorder()
            module.attach(shell.context)
            links.peekResult = .text("https://youtu.be/Xy12AbCd-34")
            links.changeCount = 1
            module.visibilityChanged(.full)
            await module.settle()
            try render(ShelfView(module: module), module: module, to: folder.appendingPathComponent("1-link-detected.png"))
            try render(ShelfWidget(module: module).frame(width: 150, height: 120), size: CGSize(width: 150, height: 120),
                       to: folder.appendingPathComponent("1b-widget-link.png"))
        }

        // 2. A running download under a failed one (bot check).
        do {
            let (module, downloader, links) = makeModule()
            let shell = ContextRecorder()
            module.attach(shell.context)
            links.text = "https://www.youtube.com/watch?v=Xy12AbCd-34"
            module.pasteAndStart()
            downloader.send(.failed(YtDlpOutput.failure(from: [
                "ERROR: [youtube] Xy12AbCd-34: Sign in to confirm you\u{2019}re not a bot. This helps protect our community.",
            ], browser: "brave")))
            links.text = "https://vimeo.com/123456"
            module.pasteAndStart()
            downloader.send(.info(VideoInfo(id: "123456", title: "A walk through the old town at dusk", thumbnail: nil)))
            downloader.send(.progress(0.42, size: 56_000_000))
            try render(ShelfView(module: module), module: module, to: folder.appendingPathComponent("2-running-and-failed.png"))
        }

        // 3. Full Disk Access missing, a just-finished download, a starting one.
        do {
            let (module, downloader, links) = makeModule()
            let shell = ContextRecorder()
            module.attach(shell.context)
            let file = try temp.file("Clip [x1].mp4", in: "Downloads")
            links.text = "https://x.com/someone/status/987"
            module.pasteAndStart()
            downloader.send(.info(VideoInfo(id: "987", title: "A short clip", thumbnail: nil)))
            downloader.send(.finished(file))
            await module.settle()
            links.text = "https://www.youtube.com/watch?v=Xy12AbCd-34"
            module.pasteAndStart()
            downloader.send(.failed(YtDlpOutput.failure(from: [
                "ERROR: could not find brave cookies database in \"/Users/someone/Library\"",
            ], browser: "brave")))
            links.text = "https://vimeo.com/42"
            module.pasteAndStart()
            try render(ShelfView(module: module), module: module, to: folder.appendingPathComponent("3-fda-finished-starting.png"))
            // The cards alone: the tab's drop target renders as a placeholder in ImageRenderer.
            try render(VStack(spacing: 8) {
                ForEach(module.downloads.cards) { DownloadCardView(module: module, card: $0) }
            }, size: CGSize(width: 488, height: 3 * 64 + 16), to: folder.appendingPathComponent("3b-cards-only.png"))
        }

        // 3c. Choosing what to download: video options, then audio options under a running one.
        do {
            let (module, _, links) = makeModule()
            let shell = ContextRecorder()
            module.attach(shell.context)
            links.text = "https://www.youtube.com/watch?v=Xy12AbCd-34"
            module.pasteLink()
            try render(ShelfView(module: module), module: module, to: folder.appendingPathComponent("3c-choosing-video.png"))
            links.text = "https://vimeo.com/42"
            module.pasteLink()
            let audio = try #require(module.downloads.cards.first)
            module.setOptions(audio.id, DownloadOptions(kind: .audio, audioFormat: .mp3))
            try render(VStack(spacing: 8) {
                ForEach(module.downloads.cards) { DownloadCardView(module: module, card: $0) }
            }, size: CGSize(width: 488, height: 2 * ShelfCardLook.choosingHeight + 8),
            to: folder.appendingPathComponent("3d-choosing-cards.png"))
        }

        // 4. History and the full error text.
        let records = [
            DownloadRecord(id: UUID(), title: "A walk through the old town at dusk", site: "Vimeo", result: .finished, date: Date().addingTimeInterval(-300)),
            DownloadRecord(id: UUID(), title: "Xy12AbCd-34", site: "YouTube", result: .failed, date: Date().addingTimeInterval(-1800)),
            DownloadRecord(id: UUID(), title: "A short clip", site: "X", result: .cancelled, date: Date().addingTimeInterval(-7200)),
        ]
        try render(RecentDownloadsScreen(records: records) {}, size: CGSize(width: 488, height: 160),
                   to: folder.appendingPathComponent("4-history.png"))
        // The rows alone: ImageRenderer leaves a ScrollView empty.
        try render(VStack(spacing: 0) { ForEach(records) { HistoryRow(record: $0) } }, size: CGSize(width: 488, height: 84),
                   to: folder.appendingPathComponent("4b-history-rows.png"))
        let card = DownloadCard(
            id: UUID(), link: URL(string: "https://youtu.be/Xy12AbCd-34")!, site: "YouTube", videoID: "Xy12AbCd-34",
            phase: .failed(DownloadFailure(
                reason: "YouTube asks to sign in (bot check); a VPN often causes this",
                detail: "WARNING: [youtube] No title found in player responses\nERROR: [youtube] Xy12AbCd-34: Sign in to confirm you\u{2019}re not a bot. This helps protect our community."
            ))
        )
        try render(DownloadDetailView(card: card) {}, size: CGSize(width: 488, height: 104),
                   to: folder.appendingPathComponent("5-detail.png"))
    }

    /// The playlist choosing card (loading, ready, failed), the watch link's "Whole playlist"
    /// switch off and on, and a started playlist with its queued summary row.
    @Test(.enabled(if: folder != nil))
    func renderThePlaylistCards() async throws {
        let folder = URL(fileURLWithPath: try #require(Self.folder), isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let temp = try TempDir()
        let downloads = temp.url.appendingPathComponent("Downloads", isDirectory: true)
        try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
        let info = PlaylistInfo(
            id: "PLrender", title: "Evening talks on city design, season two", thumbnail: nil,
            entries: (1...12).map { PlaylistEntry(id: "vid-\($0)", title: "Talk \($0): streets and squares") },
            unavailable: 2
        )

        func makeModule() -> (ShelfModule, FakePlaylistProbers, FakeLinks) {
            let playlists = FakePlaylistProbers()
            let links = FakeLinks()
            let probers = FakeProbers()
            probers.holds = true
            let module = ShelfModule(
                store: ShelfStore(root: temp.url.appendingPathComponent("Shelf-\(UUID().uuidString)")),
                drags: FakeDragWatcher(), sharing: FakeSharing(), previewer: FakePreviewer(),
                makeDownloader: FakeDownloaders().make, makeProber: probers.make, makePlaylistProber: playlists.make,
                downloadsFolder: downloads, links: links, opener: FakeOpener(), options: DownloadOptionsStore()
            )
            module.attach(ContextRecorder().context)
            return (module, playlists, links)
        }

        func renderCards(_ module: ShelfModule, _ name: String) throws {
            try render(CardList(module: module), size: CGSize(width: 488, height: module.cardsHeight - 8),
                       to: folder.appendingPathComponent(name))
        }

        // Loading, then ready with the ceiling picker, then a failed run.
        do {
            let (module, playlists, links) = makeModule()
            links.text = "https://www.youtube.com/playlist?list=PLrender"
            module.pasteLink()
            try renderCards(module, "6a-playlist-loading.png")
            let id = try #require(module.downloads.cards.first?.id)
            module.setOptions(id, DownloadOptions(kind: .video, quality: .height(1080)))
            playlists.made[0].finish(.ready(info))
            try renderCards(module, "6b-playlist-ready.png")
            try render(ShelfView(module: module), module: module, to: folder.appendingPathComponent("6b-playlist-ready-tab.png"))
        }
        do {
            let (module, playlists, links) = makeModule()
            links.text = "https://www.youtube.com/playlist?list=PLrender"
            module.pasteLink()
            playlists.made[0].finish(.failed(DownloadFailure(YtDlpOutput.botCheckFailure)))
            try renderCards(module, "6c-playlist-failed.png")
        }

        // A watch link with the list: the switch row, off then on.
        do {
            let (module, playlists, links) = makeModule()
            links.text = "https://www.youtube.com/watch?v=vid-3&list=PLrender"
            module.pasteLink()
            playlists.made[0].finish(.ready(info))
            try renderCards(module, "6d-watch-list-switch-off.png")
            module.setWholePlaylist(try #require(module.downloads.cards.first?.id), true)
            try renderCards(module, "6e-watch-list-switch-on.png")
        }

        // Started: three running videos, the other nine as one row.
        do {
            let (module, playlists, links) = makeModule()
            links.text = "https://www.youtube.com/playlist?list=PLrender"
            module.pasteLink()
            playlists.made[0].finish(.ready(info))
            module.startChoosing()
            try renderCards(module, "6f-playlist-started.png")
        }
    }

    /// Drop zones: the three tiles for a convertible file, two for a web link, and the
    /// Convert picker after a drop on Convert.
    @Test(.enabled(if: folder != nil))
    func renderTheDropTiles() throws {
        let folder = URL(fileURLWithPath: try #require(Self.folder), isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let temp = try TempDir()
        let photo = temp.url.appendingPathComponent("Holiday photo.png")
        try Data("png".utf8).write(to: photo)

        func makeModule(payload: [URL]) -> ShelfModule {
            let drags = FakeDragWatcher()
            drags.payloadURLs = payload
            let module = ShelfModule(
                store: ShelfStore(root: temp.url.appendingPathComponent("Shelf-\(UUID().uuidString)")),
                drags: drags, sharing: FakeSharing(), previewer: FakePreviewer(),
                makeDownloader: FakeDownloaders().make, makeProber: FakeProbers().make, links: FakeLinks(), opener: FakeOpener()
            )
            module.attach(ContextRecorder().context)
            drags.send(.started)
            return module
        }

        // The tiles' faces as DropTargets lays them out: a drop destination itself does not render.
        func faces(_ module: ShelfModule, targeted: ShelfModule.DropTile? = nil) -> some View {
            HStack(spacing: 12) {
                ForEach(module.dropTiles) { tile in
                    DropTileFace(symbol: tile.symbol, title: tile.title, hue: tile.hue, isTargeted: tile == targeted)
                }
            }
        }

        let three = makeModule(payload: [photo])
        try render(faces(three), module: three, to: folder.appendingPathComponent("8a-drop-three-tiles.png"))
        try render(faces(three, targeted: .convert), module: three, to: folder.appendingPathComponent("8a2-drop-convert-targeted.png"))
        let two = makeModule(payload: [URL(string: "https://youtu.be/Xy12AbCd-34")!])
        try render(faces(two), module: two, to: folder.appendingPathComponent("8b-drop-link-two-tiles.png"))
        #expect(three.drop([photo], on: .convert))
        try render(ShelfView(module: three), module: three, to: folder.appendingPathComponent("8c-convert-picker.png"))
    }

    /// The Convert picker: the remembered choice as the one primary button, and the line on a
    /// missing backend.
    @Test(.enabled(if: folder != nil))
    func renderTheConvertPicker() throws {
        let folder = URL(fileURLWithPath: try #require(Self.folder), isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let temp = try TempDir()
        let photo = temp.url.appendingPathComponent("Holiday photo.png")
        let clip = temp.url.appendingPathComponent("Screen recording 2026-12-07.mov")
        for url in [photo, clip] { try Data("x".utf8).write(to: url) }

        func face(_ files: [URL], catalogue: ConvertCatalogue) -> some View {
            let actions = Array(catalogue.actions(for: files).prefix(ShelfModule.pickerLimit))
            return ConvertPickerFace(
                files: files, actions: actions, highlight: catalogue.remembered(for: files),
                notes: catalogue.missingNotes(for: files), choose: { _ in }, cancel: {}
            )
        }
        let size = CGSize(width: ShelfModule.sectionSize.width - 32, height: ShelfModule.sectionSize.height - 56)

        let remembering = ConvertCatalogue()
        remembering.remember(.pngToHEIC, for: [photo])
        try render(face([photo], catalogue: remembering), size: size, to: folder.appendingPathComponent("8d-picker-remembered.png"))
        try render(face([photo, photo], catalogue: ConvertCatalogue()), size: size, to: folder.appendingPathComponent("8e-picker-two-files.png"))
        let noFFmpeg = ConvertCatalogue(isAvailable: { $0 != .ffmpeg })
        try render(face([clip], catalogue: noFFmpeg), size: size, to: folder.appendingPathComponent("8f-picker-missing-ffmpeg.png"))
    }

    /// The header's selection actions: a photo selected (Compress, Zip), a zip selected (Zip,
    /// Unzip).
    @Test(.enabled(if: folder != nil))
    func renderTheSelectionActions() async throws {
        let folder = URL(fileURLWithPath: try #require(Self.folder), isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let temp = try TempDir()
        for (name, file) in [("photo.png", "9a-selection-photo.png"), ("math.zip", "9b-selection-zip.png")] {
            let original = try temp.file(name, bytes: 2_400_000, in: "Desktop-\(name)")
            let module = ShelfModule(
                store: ShelfStore(root: temp.url.appendingPathComponent("Shelf-\(UUID().uuidString)")),
                drags: FakeDragWatcher(), sharing: FakeSharing(), previewer: FakePreviewer(),
                makeDownloader: FakeDownloaders().make, makeProber: FakeProbers().make, links: FakeLinks(), opener: FakeOpener()
            )
            module.attach(ContextRecorder().context)
            await module.drop([original])
            await module.settle()
            module.select(try #require(module.items.first).id)
            // The header alone: the tab's drop destination renders as a placeholder.
            try render(ShelfHeader(module: module) {}.frame(maxHeight: .infinity, alignment: .top),
                       size: CGSize(width: ShelfModule.sectionSize.width - 32, height: 40), to: folder.appendingPathComponent(file))
        }
    }

    /// A zip's hover peek: a long zip (capped, with the rest counted) and a short one.
    @Test(.enabled(if: folder != nil))
    func renderTheZipPeek() throws {
        let folder = URL(fileURLWithPath: try #require(Self.folder), isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let long = ZipPeek(names: (1...ShelfModule.zipPeekLimit).map { "math/Lesson \($0) - limits and derivatives.pdf" }, more: 9)
        try render(ZipPeekCard(name: "math.zip", peek: long).frame(maxHeight: .infinity, alignment: .top),
                   size: CGSize(width: ZipPeekCard.width, height: 104), to: folder.appendingPathComponent("10a-zip-peek.png"))
        try render(ZipPeekCard(name: "notes.zip", peek: ZipPeek(names: ["notes.txt"], more: 0)).frame(maxHeight: .infinity, alignment: .top),
                   size: CGSize(width: ZipPeekCard.width, height: 104), to: folder.appendingPathComponent("10b-zip-peek-short.png"))
    }

    /// The tab's content area: the section size less the shell's 16 pt sides and bottom and the
    /// 32 pt camera strip plus 8 pt (DESIGN.md, Spacing).
    /// The Shelf with a pasted text item and a pasted picture beside a dropped file.
    @Test(.enabled(if: folder != nil))
    func renderPastedItems() async throws {
        let folder = URL(fileURLWithPath: try #require(Self.folder), isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let temp = try TempDir()
        let module = ShelfModule(
            store: ShelfStore(root: temp.url.appendingPathComponent("Shelf")),
            drags: FakeDragWatcher(), sharing: FakeSharing(), previewer: FakePreviewer(),
            makeDownloader: FakeDownloaders().make, makeProber: FakeProbers().make, links: FakeLinks(), opener: FakeOpener()
        )
        let shell = ContextRecorder()
        module.attach(shell.context)
        module.visibilityChanged(.full)
        module.dropOnShelf([try temp.file("Quarterly report.pdf", bytes: 2_000)])
        await module.settle()
        module.paste(from: TestPasteboard().text("Meeting notes for Friday\n- budget\n- hiring").board)
        module.paste(from: TestPasteboard().data(PasteFixtures.bitmap(width: 320, height: 200).tiffRepresentation!, .tiff).board)
        // ShelfView's files screen draws as ImageRenderer's "unsupported" placeholder (its drag
        // source and drop destination), so the tiles are drawn as the row draws them: the
        // thumbnail and the one-line name, 72 pt wide.
        let row = HStack(alignment: .top, spacing: 4) {
            ForEach(module.items) { item in
                VStack(spacing: 4) {
                    ShelfThumbnail(url: module.fileURL(of: item))
                    Text(item.name).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
                }
                .frame(width: 72)
                .padding(4)
            }
        }
        try render(row, size: CGSize(width: 300, height: 80), to: folder.appendingPathComponent("paste-1-shelf.png"))
    }

    private func render(_ view: some View, module: ShelfModule, to url: URL) throws {
        let size = module.size
        try render(view, size: CGSize(width: size.width - 32, height: size.height - 56), to: url)
    }

    private func render(_ view: some View, size: CGSize, to url: URL) throws {
        let content = view
            .frame(width: size.width, height: size.height)
            .padding(16)
            .background(Color.black)
            .environment(\.colorScheme, .dark)
        let renderer = ImageRenderer(content: content)
        renderer.scale = 2
        let image = try #require(renderer.cgImage)
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
    }
}

/// The download bar keeps one track from start to finish: each mode is a look of the same
/// layers, so a change animates instead of swapping views.
struct ProgressBarLookTests {
    @Test func startingSweepsWithTheFillWaitingAtZero() {
        #expect(ProgressBarLook(progress: nil, size: nil) == ProgressBarLook(fill: 0, fillOpacity: 0, sweepOpacity: 1))
    }

    @Test func bytesFillToTheFractionAndHideTheSweep() {
        #expect(ProgressBarLook(progress: 0.42, size: 100) == ProgressBarLook(fill: 0.42, fillOpacity: 1, sweepOpacity: 0))
    }

    @Test func finishingSweepsOverADimmedFullFill() {
        #expect(ProgressBarLook(progress: nil, size: 100) == ProgressBarLook(fill: 1, fillOpacity: 0.35, sweepOpacity: 1))
    }

    @Test func theFillStaysWithinTheTrack() {
        #expect(ProgressBarLook(progress: 1.4, size: nil).fill == 1)
        #expect(ProgressBarLook(progress: -1, size: nil).fill == 0)
    }
}

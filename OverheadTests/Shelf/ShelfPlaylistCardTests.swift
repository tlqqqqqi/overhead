import Foundation
import Testing
@testable import Overhead

/// What the tab lists for playlists: the choosing card's rows and count line, and one summary
/// row for a playlist's queued videos, placed under its last shown card.
@MainActor
struct ShelfPlaylistCardTests {
    private let temp: TempDir
    private let downloader = FakeDownloaders()
    private let playlists = FakePlaylistProbers()
    private let links = FakeLinks()
    private let shell = ContextRecorder()
    private let module: ShelfModule

    init() throws {
        temp = try TempDir()
        let downloads = temp.url.appendingPathComponent("Downloads", isDirectory: true)
        try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
        let probers = FakeProbers()
        probers.answer = VideoProbe()
        module = ShelfModule(
            store: ShelfStore(root: temp.url.appendingPathComponent("Shelf")),
            drags: FakeDragWatcher(), sharing: FakeSharing(), previewer: FakePreviewer(),
            makeDownloader: downloader.make, makeProber: probers.make, makePlaylistProber: playlists.make,
            downloadsFolder: downloads, links: links, opener: FakeOpener(), options: DownloadOptionsStore()
        )
        module.attach(shell.context)
    }

    private func info(_ count: Int) -> PlaylistInfo {
        PlaylistInfo(
            id: "PLa", title: "Evening talks", thumbnail: nil,
            entries: (1...count).map { PlaylistEntry(id: "PLa-v\($0)", title: "Video \($0)") }, unavailable: 2
        )
    }

    private func paste(_ text: String) {
        links.text = text
        module.pasteLink()
    }

    @Test func theCountLineSaysVideosUnavailableAndAlreadyQueued() {
        #expect(DownloadCardView.playlistLine(info(1), alreadyOnBoard: 0) == "1 video, 2 unavailable")
        var plain = info(12)
        plain.unavailable = 0
        #expect(DownloadCardView.playlistLine(plain, alreadyOnBoard: 0) == "12 videos")
        #expect(DownloadCardView.playlistLine(info(12), alreadyOnBoard: 3) == "12 videos, 2 unavailable, 3 already on the shelf")
    }

    @Test func aWatchLinksCardGrowsBySwitchRowOnlyOnceThePlaylistAnswers() throws {
        let base = ShelfModule.sectionSize.height
        paste("https://www.youtube.com/watch?v=PLa-v2&list=PLa")
        #expect(module.size.height == base + ShelfModule.choosingRowHeight)
        try #require(playlists.made.first).finish(.ready(info(3)))
        #expect(module.size.height == base + ShelfModule.choosingRowHeight + ShelfModule.switchRowHeight)
    }

    @Test func aPlaylistPageCardHasNoSwitchRow() throws {
        paste("https://www.youtube.com/playlist?list=PLa")
        try #require(playlists.made.first).finish(.ready(info(3)))
        #expect(module.size.height == ShelfModule.sectionSize.height + ShelfModule.choosingRowHeight)
    }

    @Test func queuedPlaylistVideosAreOneRowUnderThePlaylistsLastShownCard() throws {
        links.text = "https://vimeo.com/1"
        module.pasteAndStart()
        paste("https://www.youtube.com/playlist?list=PLa")
        try #require(playlists.made.first).finish(.ready(info(10)))
        module.startChoosing()
        let rows = module.cardRows
        let kinds = rows.map { row -> String in
            switch row {
            case let .card(card): card.videoID ?? "?"
            case let .queued(group): "queued \(group.count) \(group.title)"
            }
        }
        // The single holds one of the three slots: two videos run, eight wait.
        #expect(kinds == ["PLa-v1", "PLa-v2", "queued 8 Evening talks", "1"])
        #expect(module.size.height == ShelfModule.sectionSize.height + min(
            3 * ShelfModule.cardRowHeight + ShelfModule.summaryRowHeight, ShelfModule.cardsMaxHeight
        ))
    }
}

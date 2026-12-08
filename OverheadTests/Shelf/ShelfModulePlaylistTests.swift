import Foundation
import Testing
@testable import Overhead

/// A playlist link on the Shelf tab: its flat run, the whole-playlist start into its own
/// folder in Downloads, each video capped by the chosen quality, one notice at the end.
@MainActor
struct ShelfModulePlaylistTests {
    private let temp: TempDir
    private let downloader = FakeDownloaders()
    private let probers = FakeProbers()
    private let playlists = FakePlaylistProbers()
    private let links = FakeLinks()
    private let shell = ContextRecorder()
    private let options = DownloadOptionsStore()
    private let downloads: URL
    private let module: ShelfModule

    private let page = "https://www.youtube.com/playlist?list=PLa"
    private let watch = "https://www.youtube.com/watch?v=PLa-v2&list=PLa"

    init() throws {
        temp = try TempDir()
        downloads = temp.url.appendingPathComponent("Downloads", isDirectory: true)
        try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
        module = ShelfModule(
            store: ShelfStore(root: temp.url.appendingPathComponent("Shelf")),
            drags: FakeDragWatcher(), sharing: FakeSharing(), previewer: FakePreviewer(),
            makeDownloader: downloader.make, makeProber: probers.make, makePlaylistProber: playlists.make,
            downloadsFolder: downloads, links: links, opener: FakeOpener(), options: options
        )
        module.attach(shell.context)
    }

    private func info(_ count: Int, title: String = "Evening talks: part 1/2") -> PlaylistInfo {
        PlaylistInfo(
            id: "PLa", title: title, thumbnail: nil,
            entries: (1...count).map { PlaylistEntry(id: "PLa-v\($0)", title: "Video \($0)") }, unavailable: 0
        )
    }

    private var card: DownloadCard? { module.downloads.cards.first }

    private func paste(_ text: String) {
        links.text = text
        module.pasteLink()
    }

    /// A playlist page's ready card.
    private func readyPage(_ count: Int, quality: DownloadOptions.Quality = .auto) throws -> UUID {
        paste(page)
        let id = try #require(card?.id)
        module.setOptions(id, DownloadOptions(kind: .video, quality: quality))
        try #require(playlists.made.first).finish(.ready(info(count)))
        return id
    }

    private func watchLink(_ n: Int) -> URL { VideoLink.watchLink(videoID: "PLa-v\(n)") }

    @Test func aPlaylistPageRunsOnlyTheFlatRun() throws {
        paste(page)
        #expect(playlists.made.count == 1)
        #expect(playlists.made.first?.link == URL(string: page))
        #expect(probers.made.isEmpty)
        #expect(card?.playlistState == .loading)
        #expect(card?.wholePlaylist == true)
        module.startCard(try #require(card?.id))
        #expect(downloader.made.isEmpty)
        #expect(card?.isChoosing == true)
    }

    @Test func aWatchLinkWithAListStartsBothRunsAndOffersTheSwitchOnlyOnceThePlaylistAnswers() throws {
        paste(watch)
        #expect(playlists.made.count == 1)
        #expect(probers.made.count == 1)
        let id = try #require(card?.id)
        module.setWholePlaylist(id, true)
        #expect(card?.wholePlaylist == false)
        try #require(playlists.made.first).finish(.ready(info(3)))
        #expect(card?.playlist == info(3))
        module.setWholePlaylist(id, true)
        #expect(card?.wholePlaylist == true)
    }

    @Test func aMixLinkStartsNoPlaylistRun() {
        paste("https://www.youtube.com/watch?v=abc&list=RDabc")
        #expect(playlists.made.isEmpty)
        #expect(probers.made.count == 1)
    }

    /// yt-dlp downloads every video of a list page even with `--no-playlist`, loose in
    /// Downloads; a list that is no playlist (a Mix, Watch later, Liked) never becomes a card.
    @Test(arguments: [
        "https://www.youtube.com/playlist?list=RDabc",
        "https://music.youtube.com/playlist?list=RDMMabc",
        "https://www.youtube.com/playlist?list=WL",
        "https://www.youtube.com/playlist?list=LL",
    ])
    func aListPageThatIsNoPlaylistMakesNoCardWhetherPastedOrDropped(_ text: String) async throws {
        paste(text)
        #expect(module.downloads.cards.isEmpty)
        #expect(module.problem == ShelfModule.notOneVideoProblem)
        await module.drop([try #require(URL(string: text))])
        #expect(module.downloads.cards.isEmpty)
        #expect(downloader.made.isEmpty)
        #expect(playlists.made.isEmpty)
        #expect(probers.made.isEmpty)
    }

    /// A profile or channel of a known site lists many videos (an Instagram
    /// profile failed with "Unable to extract data"): no card, one line saying what to copy.
    @Test(arguments: [
        "https://www.instagram.com/someone",
        "https://www.tiktok.com/@someone",
        "https://www.youtube.com/@channel",
    ])
    func aProfileOfAKnownSiteMakesNoCard(_ text: String) async throws {
        paste(text)
        #expect(module.downloads.cards.isEmpty)
        #expect(module.problem == ShelfModule.notOneVideoProblem)
        await module.drop([try #require(URL(string: text))])
        #expect(module.downloads.cards.isEmpty)
        #expect(probers.made.isEmpty)
    }

    @Test func aLinkOfAnUnknownSiteStillGoesToYtDlp() {
        paste("https://example.com/some/clip")
        #expect(module.downloads.cards.count == 1)
        #expect(module.problem == nil)
    }

    @Test func aYouTubeMusicPlaylistTakesTheWholePlaylistPath() throws {
        let link = "https://music.youtube.com/playlist?list=RDCLAK5uy_x"
        paste(link)
        #expect(playlists.made.first?.link == URL(string: link))
        #expect(card?.wholePlaylist == true)
        #expect(card?.playlistState == .loading)
        #expect(probers.made.isEmpty)
    }

    @Test func theSingleVideoDownloadsWhateverTheFlatRunDoesAndALateAnswerIsDropped() throws {
        paste(watch)
        module.startCard(try #require(card?.id))
        #expect(downloader.started == [URL(string: watch)!])
        #expect(downloader.folders == [nil])
        #expect(playlists.made.first?.cancelled == true)
        playlists.made.first?.finish(.ready(info(3)))
        #expect(module.downloads.cards.count == 1)
        #expect(card?.isRunning == true)
        #expect(card?.playlistState == .loading)
    }

    @Test func aFailedFlatRunIsRetriedOnTheSameCard() throws {
        paste(page)
        let id = try #require(card?.id)
        try #require(playlists.made.first).finish(.failed(DownloadFailure("Could not read the playlist")))
        #expect(card?.playlistState == .failed(DownloadFailure("Could not read the playlist")))
        module.retryPlaylist(id)
        #expect(playlists.made.count == 2)
        #expect(card?.id == id)
        #expect(card?.playlistState == .loading)
    }

    @Test func theWholePlaylistGoesIntoItsOwnFolderThreeAtATime() throws {
        let id = try readyPage(5)
        module.startCard(id)
        let folder = downloads.appendingPathComponent("Evening talks- part 1-2 [PLa]", isDirectory: true)
        var isFolder: ObjCBool = false
        #expect(FileManager.default.fileExists(atPath: folder.path, isDirectory: &isFolder) && isFolder.boolValue)
        #expect(downloader.started == [watchLink(1), watchLink(2), watchLink(3)])
        #expect(downloader.folders.map { $0?.standardizedFileURL } == Array(repeating: folder.standardizedFileURL, count: 3))
        #expect(module.downloads.cards.count == 5)
        #expect(options.options.quality == .auto)
    }

    @Test func aSecondClickOnDownloadStartsNothingMore() throws {
        let id = try readyPage(5)
        module.startCard(id)
        module.startCard(id)
        #expect(downloader.made.count == 3)
        #expect(module.downloads.cards.count == 5)
    }

    @Test func aFolderThatCannotBeMadeKeepsTheCardWithTheError() throws {
        try FileManager.default.removeItem(at: downloads)
        try Data().write(to: downloads)
        let id = try readyPage(3)
        module.startCard(id)
        #expect(downloader.made.isEmpty)
        #expect(card?.id == id)
        #expect(card?.isChoosing == true)
        #expect(card?.notice?.hasPrefix("Could not create the folder") == true)
    }

    @Test func eachCappedVideoReadsItsHeightsFirstAndTakesTheHighestUnderTheCeiling() throws {
        probers.holds = true
        let id = try readyPage(4, quality: .height(1440))
        module.startCard(id)
        #expect(probers.made.map(\.link) == [watchLink(1), watchLink(2), watchLink(3)])
        #expect(downloader.made.isEmpty)
        // The running slots are held while the videos are read.
        #expect(module.downloads.runningCards.count == 3)
        let formats = VideoFormats(heights: [2160, 1440, 1080].map { HeightChoice(height: $0, codec: .avc1) })
        probers.made[0].finish(VideoProbe(formats: formats))
        #expect(downloader.started == [watchLink(1)])
        #expect(downloader.startedOptions.map(\.quality) == [.height(1440)])
        #expect(downloader.probes == [VideoProbe(formats: formats)])
    }

    @Test func aMetadataRunAnsweringAtOnceStartsExactlyOneDownload() throws {
        let id = try readyPage(3, quality: .height(720))
        probers.answer = VideoProbe(formats: VideoFormats(heights: [HeightChoice(height: 1080, codec: .avc1)]))
        module.startCard(id)
        #expect(downloader.started == [watchLink(1), watchLink(2), watchLink(3)])
        #expect(downloader.startedOptions.map(\.quality) == Array(repeating: .height(1080), count: 3))
    }

    @Test func cancellingAVideoWhileItIsReadEndsItOnceAndStartsTheNextOnce() throws {
        probers.holds = true
        let id = try readyPage(5)
        module.startCard(id)
        let first = try #require(module.downloads.cards.first { $0.videoID == "PLa-v1" })
        module.cancelDownload(first.id)
        #expect(probers.made[0].cancelled)
        #expect(module.downloads.cards.contains { $0.id == first.id } == false)
        #expect(module.history.map(\.result) == [.cancelled])
        #expect(probers.made.map(\.link) == [watchLink(1), watchLink(2), watchLink(3), watchLink(4)])
        #expect(module.downloads.runningCards.count == 3)
        probers.made[0].finish(VideoProbe())
        #expect(downloader.made.isEmpty)
        #expect(probers.made.count == 4)
    }

    @Test func playlistVideosStayInTheirFolderAndTheLastOneGivesOneNotice() async throws {
        let id = try readyPage(2)
        module.startCard(id)
        let folder = downloads.appendingPathComponent("Evening talks- part 1-2 [PLa]", isDirectory: true)
        let file = folder.appendingPathComponent("Video 1 [PLa-v1].mp4")
        try Data(repeating: 1, count: 8).write(to: file)
        downloader.made[0].send(.finished(file))
        await module.settle()
        // The folder joins the shelf as one linked item as soon as its first video is saved.
        #expect(module.items.map(\.linkedPath) == [folder.standardizedFileURL.path])
        #expect(shell.peeks.isEmpty)
        downloader.made[1].send(.failed(DownloadFailure("Video unavailable")))
        await module.settle()
        #expect(module.items.map(\.linkedPath) == [folder.standardizedFileURL.path])
        #expect(shell.peeks == [PeekItem(
            key: "shelf.download", text: "Playlist downloaded, 1 failed", symbol: ShelfSymbols.downloaded, tint: .green,
            notice: "shelf.downloaded"
        )])
        #expect(FileManager.default.fileExists(atPath: file.path))
    }

    @Test func aBlockedPlaylistSaysSoOnce() throws {
        let id = try readyPage(5)
        module.startCard(id)
        let blocked = DownloadFailure(reason: "Overhead needs Full Disk Access", detail: "x", fix: .fullDiskAccess)
        downloader.made[0].send(.failed(blocked))
        #expect(shell.peeks.map(\.text) == ["Download failed"])
        // The rest of the playlist waits.
        #expect(downloader.made.count == 3)
    }

    @Test func dismissingAPausedPlaylistsFailureWithNothingFinishedEndsItWithOneNotice() async throws {
        let id = try readyPage(4)
        module.startCard(id)
        let blocked = DownloadFailure(reason: "Overhead needs Full Disk Access", detail: "x", fix: .fullDiskAccess)
        downloader.made[0].send(.failed(blocked))
        downloader.made[1].send(.failed(DownloadFailure("Video unavailable")))
        downloader.made[2].send(.failed(DownloadFailure("Video unavailable")))
        await module.settle()
        #expect(shell.peeks.last?.text != "Playlist failed")
        let failed = try #require(module.downloads.cards.first { $0.videoID == "PLa-v1" })
        module.dismissCard(failed.id)
        #expect(downloader.made.count == 3)
        #expect(module.downloads.queuedGroups.isEmpty)
        #expect(shell.peeks.last?.text == "Playlist failed")
    }

    @Test func dismissingAPausedPlaylistsFailureAfterAVideoFinishedStartsTheRest() async throws {
        let id = try readyPage(4)
        module.startCard(id)
        let blocked = DownloadFailure(reason: "Overhead needs Full Disk Access", detail: "x", fix: .fullDiskAccess)
        downloader.made[0].send(.failed(blocked))
        let file = downloads.appendingPathComponent("Evening talks- part 1-2 [PLa]/v2.mp4")
        try Data(repeating: 1, count: 8).write(to: file)
        downloader.made[1].send(.finished(file))
        await module.settle()
        #expect(downloader.made.count == 3)
        let failed = try #require(module.downloads.cards.first { $0.videoID == "PLa-v1" })
        module.dismissCard(failed.id)
        #expect(downloader.started.last == watchLink(4))
    }
}

struct PlaylistFolderNameTests {
    private func name(_ title: String, id: String = "PLa") -> String {
        PlaylistInfo(id: id, title: title, thumbnail: nil, entries: [], unavailable: 0).folderName
    }

    @Test func slashesAndColonsAreReplacedAndTheIDKeepsTwoListsApart() {
        #expect(name("Evening talks: part 1/2") == "Evening talks- part 1-2 [PLa]")
        #expect(name("Evening talks: part 1/2", id: "PLb") == "Evening talks- part 1-2 [PLb]")
    }

    @Test func leadingDotsAreDroppedSoTheFolderIsNotHidden() {
        #expect(name("..hidden list") == "hidden list [PLa]")
        #expect(name("...") == "[PLa]")
    }

    @Test func aLongTitleIsCutTo120BytesOnACharacterBoundary() {
        let folder = name(String(repeating: "\u{00E9}", count: 100))
        let title = folder.replacingOccurrences(of: " [PLa]", with: "")
        #expect(title == String(repeating: "\u{00E9}", count: 60))
        #expect(name(String(repeating: "a", count: 119) + "\u{00E9}") == String(repeating: "a", count: 119) + " [PLa]")
    }
}

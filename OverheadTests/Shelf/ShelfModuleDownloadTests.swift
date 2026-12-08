import Foundation
import SwiftUI
import Testing
@testable import Overhead

@MainActor
struct ShelfModuleDownloadTests {
    private let temp: TempDir
    private let downloader = FakeDownloaders()
    private let links = FakeLinks()
    private let shell = ContextRecorder()
    private let module: ShelfModule

    private let options = DownloadOptionsStore()

    init() throws {
        temp = try TempDir()
        let clock = StoreClock()
        let store = ShelfStore(
            root: temp.url.appendingPathComponent("Shelf"), now: { clock.now }, bootTime: { clock.bootTime }
        )
        module = ShelfModule(
            store: store, drags: FakeDragWatcher(), sharing: FakeSharing(), previewer: FakePreviewer(),
            makeDownloader: downloader.make, makeProber: FakeProbers().make, links: links, options: options
        )
        module.attach(shell.context)
    }

    private var downloadItem: LiveItem? { module.liveItems.first { $0.feature.kind == .download } }

    @Test func pastingAWebLinkStartsADownloadShownInTheNotch() throws {
        links.text = "  https://example.com/watch?v=1\n"
        module.pasteAndStart()
        #expect(downloader.started == [URL(string: "https://example.com/watch?v=1")!])
        let item = try #require(downloadItem)
        // Before the first byte the amount is unknown: the shell's indeterminate ring.
        #expect(item.shoulder.lead == .ring(progress: nil))
        #expect(item.shoulder.trail == .symbol("ellipsis"))
        #expect(module.download == .running(nil))
        #expect(module.downloads.cards.first?.phase == .running(nil, size: nil))
        #expect(shell.changes > 0)
    }

    @Test func pastingALinkShowsAChoosingCardWithoutStarting() throws {
        links.text = "https://www.youtube.com/watch?v=Xy12AbCd-34"
        module.pasteLink()
        #expect(downloader.started.isEmpty)
        let card = try #require(module.downloads.cards.first)
        #expect(card.phase == .choosing)
        #expect(card.options == DownloadOptions())
        #expect(module.download == .idle)
        #expect(module.liveItems.isEmpty)
        #expect(shell.changes > 0)
    }

    @Test func theDownloadButtonStartsWithTheChosenOptionsAndRemembersThem() throws {
        links.text = "https://example.com/v"
        module.pasteLink()
        let card = try #require(module.downloads.cards.first)
        let audio = DownloadOptions(kind: .audio, audioFormat: .mp3)
        module.setOptions(card.id, audio)
        module.startCard(card.id)
        #expect(downloader.started == [URL(string: "https://example.com/v")!])
        #expect(downloader.startedOptions == [audio])
        #expect(module.downloads.running?.id == card.id)
        #expect(options.options == audio)
    }

    @Test func theRememberedOptionsPreselectTheNextCard() throws {
        let chosen = DownloadOptions(kind: .video, quality: .height(720), subtitles: true)
        options.options = chosen
        links.text = "https://example.com/v"
        module.pasteLink()
        #expect(module.downloads.cards.first?.options == chosen)
    }

    @Test func pastingTheSameLinkAgainKeepsTheOneCard() throws {
        links.text = "https://example.com/v"
        module.pasteLink()
        let card = try #require(module.downloads.cards.first)
        module.setOptions(card.id, DownloadOptions(kind: .audio))
        module.pasteLink()
        #expect(module.downloads.cards.count == 1)
        #expect(module.downloads.cards.first?.options.kind == .audio)
    }

    private func start(_ links: [String]) {
        for link in links {
            self.links.text = link
            module.pasteAndStart()
        }
    }

    private func card(_ link: String) -> DownloadCard? {
        module.downloads.cards.first { $0.link == URL(string: link)! }
    }

    @Test func threeDownloadsRunAtOnceAndAFourthQueuesUntilOneEnds() throws {
        let urls = (1...4).map { "https://example.com/\($0)" }
        start(urls)
        #expect(downloader.started == urls.prefix(3).map { URL(string: $0)! })
        #expect(module.problem == nil)
        #expect(card(urls[3])?.phase == .queued)
        downloader.made[1].send(.finished(URL(fileURLWithPath: "/tmp/2.mp4")))
        #expect(downloader.started.last == URL(string: urls[3])!)
        #expect(card(urls[3])?.isRunning == true)
        #expect(module.downloads.runningCards.count == 3)
    }

    @Test func eachDownloadsEventsReachOnlyItsOwnCard() throws {
        start(["https://example.com/a", "https://example.com/b"])
        downloader.made[1].send(.progress(0.5, size: 100))
        downloader.made[0].send(.failed(DownloadFailure("No")))
        #expect(card("https://example.com/b")?.phase == .running(0.5, size: 100))
        #expect(card("https://example.com/a")?.failure?.reason == "No")
        #expect(module.history.count == 1)
    }

    @Test func cancelStopsOnlyItsOwnDownloadAndAQueuedCardJustLeaves() throws {
        let urls = (1...4).map { "https://example.com/\($0)" }
        start(urls)
        module.cancelDownload(try #require(card(urls[1])).id)
        #expect(downloader.made.map(\.cancels) == [0, 1, 0])
        module.cancelDownload(try #require(card(urls[3])).id)
        #expect(card(urls[3]) == nil)
        #expect(downloader.made.count == 3)
    }

    @Test func theNotchShowsTheAverageOfTheKnownFractions() {
        start(["https://example.com/a", "https://example.com/b", "https://example.com/c"])
        #expect(module.download == .running(nil))
        downloader.made[0].send(.progress(0.2))
        downloader.made[1].send(.progress(0.6))
        #expect(module.download == .running(0.4))
        #expect(downloadItem?.shoulder.trail == .value("40%"))
    }

    @Test func manyCardsKeepTheTabWithinTheShellsLargestSize() {
        start((1...5).map { "https://example.com/\($0)" })
        #expect(module.shownCards.count == 5)
        #expect(module.size.height == ShellLook.openMaxSize.height)
    }

    @Test func retryReusesTheCardsOptions() throws {
        links.text = "https://example.com/v"
        module.pasteLink()
        let card = try #require(module.downloads.cards.first)
        let audio = DownloadOptions(kind: .audio, audioFormat: .m4a)
        module.setOptions(card.id, audio)
        module.startCard(card.id)
        options.options = DownloadOptions()
        downloader.send(.failed(DownloadFailure("No")))
        module.retry(card.id)
        #expect(downloader.startedOptions == [audio, audio])
    }

    @Test func aChoosingCardMakesTheTabTaller() throws {
        links.text = "https://example.com/v"
        module.pasteLink()
        #expect(module.size.height == ShelfModule.sectionSize.height + ShelfModule.choosingRowHeight)
        module.startCard(try #require(module.downloads.cards.first).id)
        #expect(module.size.height == ShelfModule.sectionSize.height + ShelfModule.cardRowHeight)
    }

    @Test func progressShowsAsAPercentage() throws {
        links.text = "https://example.com/v"
        module.pasteAndStart()
        downloader.send(.progress(0.424, size: 50_000_000))
        #expect(downloadItem?.shoulder.trail == .value("42%"))
        #expect(module.downloads.cards.first?.phase == .running(0.424, size: 50_000_000))
        #expect(downloadItem?.shoulder.lead == .ring(progress: 0.424))
        #expect(module.download == .running(0.424))
    }

    @Test func theShellIsAskedAgainOnlyWhenThePercentageChanges() {
        links.text = "https://example.com/v"
        module.pasteAndStart()
        downloader.send(.progress(0.421))
        let after = shell.changes
        downloader.send(.progress(0.424))
        downloader.send(.progress(0.429))
        #expect(shell.changes == after)
        downloader.send(.progress(0.43))
        #expect(shell.changes == after + 1)
    }

    /// Merging ends with no fraction, and so does the start of the MP4 conversion: the card's
    /// line must still change to "Converting to MP4".
    @Test func theConversionPhaseRedrawsTheCardWithoutAPercentageChange() {
        links.text = "https://example.com/v"
        module.pasteAndStart()
        downloader.send(.progress(nil, size: 100))
        let after = shell.changes
        downloader.send(.progress(nil, size: nil, converting: true))
        #expect(shell.changes == after + 1)
        #expect(module.downloads.cards.first?.converting == true)
    }

    @Test func aFinishedDownloadLandsOnTheShelfKeepsTheDownloadAndPeeks() async throws {
        links.text = "https://example.com/v"
        module.pasteAndStart()
        let file = try temp.file("clip [1].mp4", bytes: 12, in: "Downloads")

        downloader.send(.finished(file))
        await module.settle()

        #expect(downloadItem == nil)
        #expect(module.download == .idle)
        #expect(module.items.map(\.name) == ["clip [1].mp4"])
        #expect(module.items.first?.source == .downloaded)
        #expect(FileManager.default.fileExists(atPath: file.path))
        #expect(shell.peeks == [PeekItem(
            key: "shelf.download", text: "Downloaded clip [1].mp4", symbol: ShelfSymbols.downloaded, tint: .green,
            notice: "shelf.downloaded"
        )])
    }

    @Test func aFailedDownloadSaysWhyOnItsCardAndPeeks() {
        links.text = "https://example.com/v"
        module.pasteAndStart()
        downloader.send(.failed(DownloadFailure("Video unavailable")))
        #expect(downloadItem == nil)
        #expect(module.download == .idle)
        #expect(module.problem == nil)
        #expect(module.downloads.cards.first?.failure?.reason == "Video unavailable")
        #expect(shell.peeks == [PeekItem(
            key: "shelf.download", text: "Download failed", symbol: ShelfSymbols.problem, tint: .orange,
            notice: "shelf.downloadFailed"
        )])
    }

    @Test func aCancelledDownloadLeavesQuietly() throws {
        links.text = "https://example.com/v"
        module.pasteAndStart()
        module.cancelDownload(try #require(module.downloads.running).id)
        #expect(downloader.cancels == 1)
        downloader.send(.cancelled)
        #expect(downloadItem == nil)
        #expect(module.problem == nil)
        #expect(shell.peeks.isEmpty)
    }

    @Test func aClipboardWithoutAWebLinkSaysSo() {
        for text in [nil, "", "hello there", "file:///etc/hosts", "ftp://example.com/x"] {
            links.text = text
            module.pasteAndStart()
            #expect(module.problem == "The clipboard has no web link")
        }
        #expect(downloader.started.isEmpty)
        #expect(module.liveItems.isEmpty)
    }

    @Test func missingToolsShowTheInstallLine() {
        downloader.missingTools = "Install yt-dlp: brew install yt-dlp"
        links.text = "https://example.com/v"
        module.pasteAndStart()
        #expect(module.downloads.cards.first?.failure?.reason == "Install yt-dlp: brew install yt-dlp")
        #expect(module.download == .idle)
        #expect(module.liveItems.isEmpty)
    }

    @Test func aDroppedLinkBecomesAChoosingCardAndDroppedFilesPark() async throws {
        let file = try temp.file("a.txt")
        await module.drop([file, URL(string: "https://example.com/v")!])
        #expect(downloader.started.isEmpty)
        #expect(module.downloads.cards.first?.phase == .choosing)
        #expect(module.items.map(\.name) == ["a.txt"])
    }
}

@MainActor
struct ShelfDownloadHueTests {
    @Test func theDownloadRingUsesTheDownloadHue() throws {
        let temp = try TempDir()
        let links = FakeLinks()
        let module = ShelfModule(
            store: ShelfStore(root: temp.url.appendingPathComponent("Shelf")),
            drags: FakeDragWatcher(), sharing: FakeSharing(), previewer: FakePreviewer(),
            makeDownloader: FakeDownloaders().make, makeProber: FakeProbers().make, links: links
        )
        let shell = ContextRecorder()
        module.attach(shell.context)
        links.text = "https://example.com/v"
        module.pasteAndStart()
        #expect(module.liveItems.first?.shoulder.tint == Palette.download)
    }
}

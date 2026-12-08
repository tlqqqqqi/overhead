import Foundation
import Testing
@testable import Overhead

@MainActor
struct ShelfModuleLinkTests {
    private let temp: TempDir
    private let downloader = FakeDownloaders()
    private let links = FakeLinks()
    private let opener = FakeOpener()
    private let shell = ContextRecorder()
    private let module: ShelfModule
    private let video = "https://youtu.be/Xy12AbCd-34"

    init() throws {
        temp = try TempDir()
        let clock = StoreClock()
        module = ShelfModule(
            store: ShelfStore(root: temp.url.appendingPathComponent("Shelf"), now: { clock.now }, bootTime: { clock.bootTime }),
            drags: FakeDragWatcher(), sharing: FakeSharing(), previewer: FakePreviewer(),
            makeDownloader: downloader.make, makeProber: FakeProbers().make, links: links, opener: opener
        )
        module.attach(shell.context)
    }

    private func open(_ visibility: ModuleVisibility = .full) async {
        module.visibilityChanged(visibility)
        await module.settle()
    }

    private func close() { module.visibilityChanged(.hidden) }

    @Test func openingTheShelfWithAVideoLinkCopiedOffersIt() async {
        links.peekResult = .text(video)
        links.changeCount = 3
        await open()
        #expect(module.linkOffer == LinkOffer(changeCount: 3, link: URL(string: video), host: "youtu.be"))
        #expect(shell.changes > 0)
    }

    @Test func openingHomeWithTheShelfWidgetAlsoChecks() async {
        links.peekResult = .text(video)
        await open(.glance)
        #expect(module.linkOffer != nil)
    }

    @Test func theClipboardIsReadOnlyWhenThePanelOpens() async {
        links.peekResult = .text(video)
        #expect(links.peeks == 0)
        await open()
        #expect(links.peeks == 1)
        module.visibilityChanged(.glance)
        await module.settle()
        #expect(links.peeks == 1)
        close()
        links.changeCount += 1
        await open()
        #expect(links.peeks == 2)
    }

    @Test func anUnchangedClipboardIsNotReadAgain() async {
        links.peekResult = .text(video)
        links.changeCount = 3
        await open()
        close()
        await open()
        #expect(links.peeks == 1)
        #expect(module.linkOffer != nil)
    }

    @Test func downloadingTheOfferStartsItAndRemovesTheCard() async {
        links.peekResult = .text(video)
        await open()
        module.downloadOffer()
        module.startChoosing()
        #expect(downloader.started == [URL(string: video)!])
        #expect(module.linkOffer == nil)
        #expect(module.downloads.cards.count == 1)
    }

    @Test func theOffersDownloadButtonShowsTheChoicesFirst() async {
        links.peekResult = .text(video)
        await open()
        module.downloadOffer()
        #expect(downloader.started.isEmpty)
        #expect(module.linkOffer == nil)
        #expect(module.downloads.cards.first?.phase == .choosing)
        #expect(module.downloads.cards.first?.link == URL(string: video))
    }

    @Test func aDismissedLinkIsNotOfferedAgain() async {
        links.peekResult = .text(video)
        links.changeCount = 3
        await open()
        module.dismissOffer()
        #expect(module.linkOffer == nil)
        close()
        links.changeCount = 4
        await open()
        #expect(module.linkOffer == nil)
    }

    @Test func aDownloadedLinkIsNotOfferedAgain() async {
        links.peekResult = .text(video)
        links.changeCount = 3
        await open()
        module.downloadOffer()
        module.startChoosing()
        downloader.send(.cancelled)
        close()
        links.changeCount = 4
        await open()
        #expect(module.linkOffer == nil)
    }

    @Test func aHiddenLinkIsReadOnlyWhenArtClicksDownload() async {
        links.peekResult = .hiddenWebLink
        links.text = video
        await open()
        #expect(module.linkOffer == LinkOffer(changeCount: 0, link: nil, host: nil))
        #expect(links.reads == 0)
        module.downloadOffer()
        module.startChoosing()
        #expect(links.reads == 1)
        #expect(downloader.started == [URL(string: video)!])
    }

    @Test func aHiddenLinkThatIsNotAWebLinkSaysSo() async {
        links.peekResult = .hiddenWebLink
        links.text = "hello"
        await open()
        module.downloadOffer()
        module.startChoosing()
        #expect(downloader.started.isEmpty)
        #expect(module.linkOffer == nil)
        #expect(module.problem == "The clipboard has no web link")
    }

    @Test func theSectionGrowsWithEachCard() async {
        let base = ShelfModule.sectionSize.height
        #expect(module.section?.size.height == base)
        links.peekResult = .text(video)
        await open()
        #expect(module.section?.size.height == base + ShelfModule.cardRowHeight)
        module.downloadOffer()
        module.startChoosing()
        #expect(module.section?.size.height == base + ShelfModule.cardRowHeight)
    }
}

@MainActor
struct ShelfModuleCardTests {
    private let temp: TempDir
    private let downloader = FakeDownloaders()
    private let links = FakeLinks()
    private let opener = FakeOpener()
    private let shell = ContextRecorder()
    private let module: ShelfModule
    private let link = URL(string: "https://www.youtube.com/watch?v=Xy12AbCd-34")!

    init() throws {
        temp = try TempDir()
        let clock = StoreClock()
        module = ShelfModule(
            store: ShelfStore(root: temp.url.appendingPathComponent("Shelf"), now: { clock.now }, bootTime: { clock.bootTime }),
            drags: FakeDragWatcher(), sharing: FakeSharing(), previewer: FakePreviewer(),
            makeDownloader: downloader.make, makeProber: FakeProbers().make, links: links, opener: opener
        )
        module.attach(shell.context)
    }

    private func startAndFail(_ failure: DownloadFailure) {
        links.text = link.absoluteString
        module.pasteAndStart()
        downloader.send(.failed(failure))
    }

    @Test func aFailedDownloadIsACardNotAHeaderLine() throws {
        startAndFail(DownloadFailure(reason: "Video unavailable", detail: "ERROR: Video unavailable"))
        let card = try #require(module.downloads.cards.first)
        #expect(card.phase == .failed(DownloadFailure(reason: "Video unavailable", detail: "ERROR: Video unavailable")))
        #expect(module.problem == nil)
        #expect(module.history.first?.result == .failed)
        #expect(module.history.first?.title == "Xy12AbCd-34")
        #expect(module.history.first?.site == "YouTube")
    }

    @Test func retryStartsTheSameLinkAgain() throws {
        startAndFail(DownloadFailure("No"))
        let card = try #require(module.downloads.cards.first)
        module.retry(card.id)
        #expect(downloader.started == [link, link])
        #expect(module.downloads.running?.id == card.id)
    }

    @Test func dismissRemovesTheCard() throws {
        startAndFail(DownloadFailure("No"))
        module.dismissCard(try #require(module.downloads.cards.first).id)
        #expect(module.downloads.cards.isEmpty)
    }

    @Test func theFullDiskAccessFixOpensItsSettingsPane() throws {
        startAndFail(DownloadFailure(reason: "Overhead needs Full Disk Access to read Brave cookies", detail: "x", fix: .fullDiskAccess))
        module.openFix(.fullDiskAccess)
        #expect(opener.opened == [DownloadFailure.Fix.fullDiskAccess.settingsURL])
    }

    @Test func aFinishedCardRevealsTheDownloadedFile() async throws {
        links.text = link.absoluteString
        module.pasteAndStart()
        downloader.send(.info(VideoInfo(id: "Xy12AbCd-34", title: "A talk", thumbnail: nil)))
        let file = try temp.file("A talk [Xy12AbCd-34].mp4", in: "Downloads")
        downloader.send(.finished(file))
        await module.settle()
        let card = try #require(module.downloads.cards.first)
        module.reveal(card.id)
        #expect(opener.revealed == [file])
        #expect(module.items.map(\.name) == ["A talk [Xy12AbCd-34].mp4"])
        #expect(module.history.first?.title == "A talk")
        #expect(module.history.first?.result == .finished)
    }

    @Test func aCancelledDownloadIsRecordedAndLeavesNoCard() throws {
        links.text = link.absoluteString
        module.pasteAndStart()
        module.cancelDownload(try #require(module.downloads.running).id)
        downloader.send(.cancelled)
        #expect(module.downloads.cards.isEmpty)
        #expect(module.history.first?.result == .cancelled)
    }
}

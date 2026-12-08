import Foundation
import Testing
@testable import Overhead

/// A Pinterest link's card, its own downloader, and every file of a pin on the shelf.
@MainActor
struct ShelfModulePinterestTests {
    private let temp: TempDir
    private let videos = FakeDownloaders()
    private let pins = FakeDownloaders()
    private let probers = FakeProbers()
    private let links = FakeLinks()
    private let shell = ContextRecorder()
    private let module: ShelfModule
    private let pin = "https://ru.pinterest.com/pin/123456789012345678/"

    init() throws {
        temp = try TempDir()
        let clock = StoreClock()
        module = ShelfModule(
            store: ShelfStore(root: temp.url.appendingPathComponent("Shelf"), now: { clock.now }, bootTime: { clock.bootTime }),
            drags: FakeDragWatcher(), sharing: FakeSharing(), previewer: FakePreviewer(),
            makeDownloader: videos.make, makeProber: probers.make, links: links,
            makePinterestDownloader: pins.make
        )
        module.attach(shell.context)
    }

    @Test(arguments: ["https://ru.pinterest.com/pin/123456789012345678/", "https://pin.it/Ab3dE5f"])
    func aCopiedPinLinkRaisesTheDownloadCard(_ link: String) async {
        links.peekResult = .text(link)
        links.changeCount = 2
        module.visibilityChanged(.full)
        await module.settle()
        #expect(module.linkOffer?.link == URL(string: link))
        module.downloadOffer()
        let card = module.downloads.cards.first
        #expect(card?.phase == .choosing)
        #expect(card?.site == "Pinterest")
    }

    @Test func aPinCardRunsNoYtDlpMetadataRun() throws {
        links.text = pin
        module.pasteLink()
        #expect(probers.made.isEmpty)
        #expect(module.downloads.cards.first?.probe == VideoProbe())
    }

    @Test func aPinDownloadsThroughThePinterestDownloader() throws {
        links.text = pin
        module.pasteAndStart()
        #expect(pins.started == [URL(string: pin)!])
        #expect(videos.started.isEmpty)
    }

    @Test func otherLinksStillGoToYtDlp() throws {
        links.text = "https://youtu.be/Xy12AbCd-34"
        module.pasteAndStart()
        #expect(videos.started == [URL(string: "https://youtu.be/Xy12AbCd-34")!])
        #expect(pins.started.isEmpty)
    }

    @Test func aMultiItemPinAddsEveryFileToTheShelf() async throws {
        links.text = pin
        module.pasteAndStart()
        let one = try temp.file("Trip - 1 - 01.jpg", in: "Downloads")
        let two = try temp.file("Trip - 1 - 02.gif", in: "Downloads")
        let three = try temp.file("Trip - 1 - 03.mp4", in: "Downloads")
        pins.send(.saved(one))
        pins.send(.saved(two))
        #expect(module.downloads.cards.first?.isRunning == true)
        pins.send(.finished(three))
        await module.settle()
        #expect(module.items.map(\.name).sorted() == ["Trip - 1 - 01.jpg", "Trip - 1 - 02.gif", "Trip - 1 - 03.mp4"])
        #expect(module.downloads.cards.first?.phase == .finished(three))
        #expect(shell.peeks.count == 1)
    }
}

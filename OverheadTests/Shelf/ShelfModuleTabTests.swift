import AppKit
import Foundation
import Testing
@testable import Overhead

@MainActor
struct ShelfModuleTabTests {
    private let temp: TempDir
    private let sharing = FakeSharing()
    private let previewer = FakePreviewer()
    private let module: ShelfModule

    init() throws {
        temp = try TempDir()
        let clock = StoreClock()
        let store = ShelfStore(
            root: temp.url.appendingPathComponent("Shelf"), now: { clock.now }, bootTime: { clock.bootTime }
        )
        module = ShelfModule(store: store, drags: FakeDragWatcher(), sharing: sharing, previewer: previewer,
            makeDownloader: FakeDownloaders().make, makeProber: FakeProbers().make, links: FakeLinks())
        module.attach(ContextRecorder().context)
    }

    @Test func airDropSendsTheSelectedItems() async throws {
        await module.drop([try temp.file("a.txt"), try temp.file("b.txt")])
        let a = try #require(module.items.first { $0.name == "a.txt" })
        module.select(a.id)

        module.airDrop()

        #expect(sharing.sent == [[module.fileURL(of: a)]])
    }

    @Test func airDropWithNothingSelectedSendsTheWholeShelf() async throws {
        await module.drop([try temp.file("a.txt"), try temp.file("b.txt")])
        module.airDrop()
        #expect(sharing.sent.first.map(Set.init) == Set(module.items.map(module.fileURL(of:))))
    }

    @Test func airDropUnavailableSaysSo() async throws {
        await module.drop([try temp.file("a.txt")])
        sharing.available = false
        module.airDrop()
        #expect(sharing.sent.isEmpty)
        #expect(module.problem == "AirDrop is not available")
    }

    @Test func filesDroppedOnTheAirDropTargetGoStraightToAirDrop() throws {
        let a = try temp.file("a.txt")
        module.airDrop([a, URL(string: "https://example.com/v")!])
        #expect(sharing.sent == [[a]])
        #expect(module.items.isEmpty)
    }

    @Test func previewShowsTheShelfCopy() async throws {
        await module.drop([try temp.file("a.txt")])
        let item = try #require(module.items.first)
        module.preview(item)
        #expect(previewer.shown == [module.fileURL(of: item)])
    }

    @Test func theSizeLineReadsLikeFinder() {
        #expect(ShelfModule.sizeLine(count: 0, bytes: 0) == "Empty")
        #expect(ShelfModule.sizeLine(count: 1, bytes: 2_000_000).hasPrefix("1 item"))
        #expect(ShelfModule.sizeLine(count: 3, bytes: 2_000_000).hasPrefix("3 items"))
    }

    @Test func everySymbolTheShelfUsesExists() {
        for name in ShelfSymbols.all {
            #expect(NSImage(systemSymbolName: name, accessibilityDescription: nil) != nil, "\(name)")
        }
    }
}

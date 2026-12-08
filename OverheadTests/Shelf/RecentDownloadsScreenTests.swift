import Foundation
import Testing
@testable import Overhead

/// Recent downloads is its own screen of the Shelf tab, with Back, like System's detail
/// screens: it replaces the whole tab and the tab fits its rows.
@MainActor
struct RecentDownloadsScreenTests {
    private let temp: TempDir

    init() throws {
        temp = try TempDir()
    }

    private func module(records: Int) -> ShelfModule {
        let store = ShelfStore(root: temp.url.appendingPathComponent("Shelf-\(UUID().uuidString)"))
        for index in 0..<records {
            store.record(title: "Video \(index)", site: "YouTube", result: .finished)
        }
        let module = ShelfModule(
            store: store, drags: FakeDragWatcher(), sharing: FakeSharing(), previewer: FakePreviewer(),
            makeDownloader: FakeDownloaders().make, makeProber: FakeProbers().make, links: FakeLinks(), opener: FakeOpener()
        )
        module.attach(ContextRecorder().context)
        module.visibilityChanged(.full)
        return module
    }

    @Test func openingShowsTheScreenAndBackReturnsToTheShelfAtItsOwnSize() {
        let module = module(records: 3)
        let shelfSize = module.size
        #expect(!module.showsHistory)
        module.openHistory()
        #expect(module.showsHistory)
        module.closeHistory()
        #expect(!module.showsHistory)
        #expect(module.size == shelfSize)
    }

    @Test func theScreenGrowsWithItsRowsUpToTheLargestPanel() {
        let few = module(records: 2)
        few.openHistory()
        #expect(few.size.height == ShelfModule.sectionSize.height)

        let ten = module(records: 10)
        ten.openHistory()
        #expect(ten.size.height == ShelfModule.historyHeaderHeight + 10 * ShelfModule.historyRowHeight)
        #expect(ten.size.height > ShelfModule.sectionSize.height)

        let many = module(records: 30)
        many.openHistory()
        #expect(many.size.height == ShellLook.openMaxSize.height)
    }

    @Test func closingThePanelLeavesTheScreen() {
        let module = module(records: 3)
        module.openHistory()
        module.visibilityChanged(.hidden)
        #expect(!module.showsHistory)
    }
}

import Foundation
import Testing
@testable import Overhead

@MainActor
struct ShelfModuleDragTests {
    private let temp: TempDir
    private let clock = StoreClock()
    private let drags = FakeDragWatcher()
    private let shell = ContextRecorder()
    private let module: ShelfModule

    init() throws {
        temp = try TempDir()
        let clock = self.clock
        let store = ShelfStore(
            root: temp.url.appendingPathComponent("Shelf"), now: { clock.now }, bootTime: { clock.bootTime }
        )
        module = ShelfModule(store: store, drags: drags, sharing: FakeSharing(), previewer: FakePreviewer(),
            makeDownloader: FakeDownloaders().make, makeProber: FakeProbers().make, links: FakeLinks())
        module.attach(shell.context)
    }

    @Test func theModuleKeepsItsIdAndOffersTheShelfSection() {
        #expect(module.id == "shelf")
        #expect(module.section?.id == .shelf)
        #expect(module.section?.size == CGSize(width: 520, height: 160))
        #expect(module.widgets.map(\.id) == ["shelf"])
    }

    @Test func attachingStartsWatchingDrags() {
        #expect(drags.isRunning)
    }

    @Test func aFileDragHoldsThePanelOpenOnTheShelfAndReleasesIt() {
        drags.send(.started)
        #expect(shell.holds == [.init(held: true, section: .shelf)])
        #expect(module.isDragActive)

        drags.send(.ended)
        #expect(shell.holds == [.init(held: true, section: .shelf), .init(held: false, section: nil)])
        #expect(!module.isDragActive)
    }

    @Test func aDragEndWithoutAStartAsksNothing() {
        drags.send(.ended)
        #expect(shell.holds.isEmpty)
    }

    @Test func aRepeatedStartHoldsOnce() {
        drags.send(.started)
        drags.send(.started)
        drags.send(.ended)
        drags.send(.ended)
        #expect(shell.holds.map(\.held) == [true, false])
    }

    /// the Shelf tab shows how many files it holds.
    @Test func theTabCarriesTheNumberOfFiles() async throws {
        #expect(module.section?.badge == nil)
        await module.drop([try temp.file("a.txt", bytes: 3), try temp.file("b.txt", bytes: 4)])
        #expect(module.section?.badge == 2)
    }

    @Test func droppedFilesLandOnTheShelfAndTheOriginalsStay() async throws {
        let a = try temp.file("a.txt", bytes: 3)
        let b = try temp.file("b.txt", bytes: 4)

        await module.drop([a, b])

        #expect(Set(module.items.map(\.name)) == ["a.txt", "b.txt"])
        #expect(module.totalSize == 7)
        #expect(FileManager.default.fileExists(atPath: a.path))
        #expect(module.problem == nil)
    }

    @Test func aDropThatCannotBeCopiedSaysSoInOneLine() async {
        await module.drop([temp.url.appendingPathComponent("missing.txt")])
        #expect(module.items.isEmpty)
        #expect(module.problem == "Could not add missing.txt")
    }

    @Test func removingAndClearing() async throws {
        await module.drop([try temp.file("a.txt"), try temp.file("b.txt")])
        let first = try #require(module.items.first)
        module.select(first.id)
        #expect(module.selection == [first.id])

        module.remove(first.id)
        #expect(module.items.count == 1)
        #expect(module.selection.isEmpty)

        module.clearAll()
        #expect(module.items.isEmpty)
    }

    @Test func selectionToggles() async throws {
        await module.drop([try temp.file("a.txt"), try temp.file("b.txt")])
        let ids = module.items.map(\.id)
        module.select(ids[0])
        module.select(ids[1])
        #expect(module.selection == Set(ids))
        module.select(ids[0])
        #expect(module.selection == [ids[1]])
    }

    @Test func showingTheSectionPrunesExpiredItems() async throws {
        await module.drop([try temp.file("old.txt")])
        clock.now += 24 * 3600
        module.visibilityChanged(.full)
        #expect(module.items.isEmpty)
    }
}

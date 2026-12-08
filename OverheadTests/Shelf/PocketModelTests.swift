import Foundation
import Testing
@testable import Overhead

/// A keep that waits until the test releases it, so a test can act while a close is under way.
@MainActor
final class GatedKeep {
    private let shelf: ShelfModule
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private(set) var calls: [[URL]] = []

    init(shelf: ShelfModule) { self.shelf = shelf }

    var waitingCount: Int { waiting.count }

    func keep(_ urls: [URL]) async -> [URL: Result<ShelfItem, any Error>] {
        calls.append(urls)
        await withCheckedContinuation { waiting.append($0) }
        return await shelf.keep(urls)
    }

    func release() {
        let all = waiting
        waiting = []
        all.forEach { $0.resume() }
    }
}

/// Yields until `condition` holds (bounded), for work the model started in its own task.
@MainActor
func until(_ condition: () -> Bool) async {
    for _ in 0..<500 where !condition() { await Task.yield() }
}

/// The pocket's held references, its hand-off to the Shelf on close and its tiles.
@MainActor
struct PocketModelTests {
    private let temp: TempDir
    private let drags = FakeDragWatcher()
    private let sharing = FakeSharing()
    private let shell = ContextRecorder()
    private let shelf: ShelfModule

    init() throws {
        temp = try TempDir()
        let clock = StoreClock()
        let store = ShelfStore(
            root: temp.url.appendingPathComponent("Shelf"), now: { clock.now }, bootTime: { clock.bootTime }
        )
        shelf = ShelfModule(
            store: store, drags: drags, sharing: sharing, previewer: FakePreviewer(),
            makeDownloader: FakeDownloaders().make, makeProber: FakeProbers().make,
            makePlaylistProber: FakePlaylistProbers().make,
            downloadsFolder: temp.url.appendingPathComponent("Downloads", isDirectory: true), links: FakeLinks(),
            opener: FakeOpener(),
            convert: ConvertSetup(
                catalogue: ConvertCatalogue(),
                backends: ConversionBackends(
                    image: FakeImageConverter(), pdf: FakePDFTool(), media: FakeMediaConverter(),
                    archive: FakeArchiver(), office: FakeOfficeExporter()
                ),
                ledger: temp.url.appendingPathComponent("Convert", isDirectory: true)
            )
        )
        shelf.attach(shell.context)
    }

    private func pocket(keep: (@MainActor ([URL]) async -> [URL: Result<ShelfItem, any Error>])? = nil) -> PocketModel {
        var actions = PocketActions(shelf: shelf)
        if let keep { actions.keep = keep }
        let model = PocketModel(actions: actions)
        model.open()
        return model
    }

    private func shelfNames() -> [String] { shelf.items.map(\.name).sorted() }

    // MARK: - Holding

    @Test func sameNameInTwoFoldersStaysTwoEntriesAndTheSameFileTwiceOnce() throws {
        let a = try temp.file("report.txt", in: "one")
        let b = try temp.file("report.txt", in: "two")
        let model = pocket()

        #expect(model.add([a, b]))
        model.add([a, URL(fileURLWithPath: a.path + "/../report.txt")])
        model.add([URL(fileURLWithPath: temp.url.path + "/one/./report.txt")])

        #expect(model.entries.map(\.url) == [a.standardizedFileURL, b.standardizedFileURL])
        #expect(model.entries.allSatisfy { $0.state == .held })
        #expect(Set(model.entries.map(\.id)).count == 2)
    }

    @Test func webLinksAndMissingFilesAreNotHeld() throws {
        let model = pocket()
        #expect(!model.add([URL(string: "https://example.com/a.png")!]))
        #expect(!model.add([temp.url.appendingPathComponent("missing.txt")]))
        #expect(model.entries.isEmpty)
    }

    @Test func aDropOnACollapsedPocketExpandsIt() throws {
        let model = pocket()
        model.isCollapsed = true
        model.add([try temp.file("a.txt")])
        #expect(!model.isCollapsed)
    }

    // MARK: - Collapse (the _ button)

    @Test func collapsingKeepsEveryItemHeldAndTouchesNoShelf() throws {
        let a = try temp.file("a.txt")
        let model = pocket()
        var closed = 0
        model.onClosed = { closed += 1 }
        model.add([a])

        model.collapse()

        #expect(model.isCollapsed)
        #expect(model.isOpen)
        #expect(model.entries.map(\.url) == [a.standardizedFileURL])
        #expect(model.entries.map(\.state) == [.held])
        #expect(shelf.items.isEmpty)
        #expect(closed == 0)
    }

    // MARK: - Files Tray hand-off

    @Test func aPartialFailureKeepsTheFailedOneAndRetryLeavesOneCopyEach() async throws {
        let good = try temp.file("good.txt")
        let locked = try temp.file("locked.txt")
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: locked.path) }
        let model = pocket()
        model.add([good, locked])

        await model.filesTray()

        #expect(shelfNames() == ["good.txt"])
        #expect(model.isOpen)
        #expect(model.entries.map(\.url) == [locked.standardizedFileURL])
        #expect(model.entries.first?.state == .failed(.notKept))

        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: locked.path)
        await model.retry()
        await model.retry()

        #expect(shelfNames() == ["good.txt", "locked.txt"])
        #expect(model.entries.isEmpty)
        #expect(model.isOpen)
        #expect(FileManager.default.fileExists(atPath: good.path))
        #expect(drags.dragSession == 0)
    }

    @Test func aSecondFilesTrayClickWhileTheFirstRunsImportsNothingTwice() async throws {
        let gate = GatedKeep(shelf: shelf)
        let model = pocket(keep: gate.keep)
        model.add([try temp.file("a.txt")])

        let first = Task { await model.filesTray() }
        await until { gate.waitingCount == 1 }
        await model.filesTray()
        gate.release()
        await first.value

        #expect(gate.calls.count == 1)
        #expect(shelfNames() == ["a.txt"])
        #expect(model.entries.isEmpty)
    }

    @Test func arrivalsDuringFilesTrayAreKeptHeldAndNotImported() async throws {
        let gate = GatedKeep(shelf: shelf)
        let model = pocket(keep: gate.keep)
        let a = try temp.file("a.txt")
        let late = try temp.file("late.txt")
        model.add([a])

        let moving = Task { await model.filesTray() }
        await until { gate.waitingCount == 1 }
        #expect(model.entries.first?.state == .pending)
        model.add([late, a])
        gate.release()
        await moving.value

        #expect(gate.calls == [[a.standardizedFileURL]])
        #expect(shelfNames() == ["a.txt"])
        #expect(model.entries.map(\.url) == [late.standardizedFileURL])
        #expect(model.entries.first?.state == .held)
    }

    @Test func aVanishedFileShowsFailedBlocksNothingAndRemoveDropsIt() async throws {
        let gone = try temp.file("gone.txt")
        let kept = try temp.file("kept.txt")
        let model = pocket()
        model.add([gone, kept])
        try FileManager.default.removeItem(at: gone)

        await model.filesTray()

        #expect(shelfNames() == ["kept.txt"])
        #expect(model.entries.map(\.state) == [.failed(.vanished)])

        let id = try #require(model.entries.first?.id)
        model.remove(id)
        #expect(model.entries.isEmpty)
        #expect(model.isOpen)
    }

    @Test func aVanishedFileIsNotSentByAirDrop() throws {
        let gone = try temp.file("gone.txt")
        let kept = try temp.file("kept.txt")
        let model = pocket()
        model.add([gone, kept])
        try FileManager.default.removeItem(at: gone)

        model.airDrop()

        #expect(sharing.sent == [[kept.standardizedFileURL]])
        #expect(model.entries.map(\.state) == [.failed(.vanished), .held])
    }

    // MARK: - Discard (the x button)

    @Test func discardForgetsHeldItemsAndLeavesTheShelfAndOriginalsAlone() throws {
        let a = try temp.file("a.txt")
        let model = pocket()
        var closed = 0
        model.onClosed = { closed += 1 }
        model.add([a])

        model.discard()
        model.discard()

        #expect(model.entries.isEmpty)
        #expect(!model.isOpen)
        #expect(closed == 1)
        #expect(shelf.items.isEmpty)
        #expect(FileManager.default.fileExists(atPath: a.path))
    }

    @Test func discardAfterAPartialFailureDropsTheFailedEntryAndRetryDoesNothing() async throws {
        let good = try temp.file("good.txt")
        let locked = try temp.file("locked.txt")
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: locked.path) }
        let model = pocket()
        model.add([good, locked])
        await model.filesTray()
        #expect(model.entries.map(\.state) == [.failed(.notKept)])

        model.discard()
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: locked.path)
        await model.retry()

        #expect(model.entries.isEmpty)
        #expect(!model.isOpen)
        #expect(shelfNames() == ["good.txt"])
    }

    @Test func discardDuringFilesTrayLetsStartedCopiesFinishButNothingSurvives() async throws {
        let gate = GatedKeep(shelf: shelf)
        let model = pocket(keep: gate.keep)
        var closed = 0
        model.onClosed = { closed += 1 }
        let a = try temp.file("a.txt")
        model.add([a])

        let moving = Task { await model.filesTray() }
        await until { gate.waitingCount == 1 }
        model.add([try temp.file("late.txt")])
        model.discard()
        #expect(model.entries.isEmpty)
        #expect(!model.isOpen)
        gate.release()
        await moving.value

        #expect(shelfNames() == ["a.txt"])
        #expect(model.entries.isEmpty)
        #expect(!model.isOpen)
        #expect(closed == 1)
        #expect(gate.calls.count == 1)
    }

    /// A Files Tray copy from before a discard finishing after the pocket reopened touches
    /// nothing of the new pocket, even for the same file.
    @Test func anOldFilesTrayCompletionLeavesAReopenedPocketAlone() async throws {
        let gate = GatedKeep(shelf: shelf)
        let model = pocket(keep: gate.keep)
        let a = try temp.file("a.txt")
        model.add([a])

        let moving = Task { await model.filesTray() }
        await until { gate.waitingCount == 1 }
        model.discard()
        model.open()
        model.add([a])
        gate.release()
        await moving.value

        #expect(shelfNames() == ["a.txt"])
        #expect(model.entries.map(\.state) == [.held])
        #expect(model.isOpen)
    }

    // MARK: - Tiles on held items

    @Test func filesTrayMovesTheSelectionOnlyAndRemovesEachOnCommit() async throws {
        let a = try temp.file("a.txt")
        let b = try temp.file("b.txt")
        let model = pocket()
        model.add([a, b])
        let second = try #require(model.entries.last?.id)
        model.toggleSelection(second)

        await model.filesTray()

        #expect(shelfNames() == ["b.txt"])
        #expect(model.entries.map(\.url) == [a.standardizedFileURL])
        #expect(model.selection.isEmpty)
        #expect(model.isOpen)
    }

    @Test func airDropAndConvertKeepTheItemsHeld() throws {
        let picture = try temp.file("photo.png")
        try Data("original".utf8).write(to: picture)
        let model = pocket()
        var pickerShown = 0
        shelf.opensConvertPicker = { if $0 { pickerShown += 1 } }
        model.add([picture])

        model.airDrop()
        #expect(model.heldTiles == [.filesTray, .airDrop, .convert])
        #expect(model.convert())

        #expect(sharing.sent == [[picture.standardizedFileURL]])
        #expect(shelf.pendingConvert == [picture.standardizedFileURL])
        #expect(pickerShown == 1)
        #expect(model.entries.map(\.state) == [.held])
        #expect(shelf.items.isEmpty)
    }

    @Test func anEmptyPocketGetsNoConvertTileAndConvertsNothing() {
        let model = pocket()
        #expect(model.heldTiles == [.filesTray, .airDrop])
        #expect(!model.convert())
        #expect(shelf.pendingConvert == nil)
    }

    /// Codex P1-4: a click on held items never reads or changes the Shelf's drag-session claim.
    @Test func tileClicksLeaveTheShelfClaimAloneWithAndWithoutADrag() async throws {
        let a = try temp.file("a.txt")
        let b = try temp.file("b.txt")
        let model = pocket()
        model.add([a])

        // No drag under way.
        model.airDrop()
        await model.filesTray()
        #expect(shelfNames() == ["a.txt"])

        // During drag B: a held-item click, then B's real drop on the Shelf is still accepted.
        let c = try temp.file("c.txt")
        model.add([c])
        drags.payloadURLs = [b]
        drags.send(.started)
        model.airDrop()
        await model.filesTray()
        #expect(shelf.dropOnShelf([b]))
        await shelf.settle()

        #expect(shelfNames() == ["a.txt", "b.txt", "c.txt"])
        #expect(drags.payloadReads == 1)
    }

    // MARK: - Physical drops on the pocket's tiles

    @Test func aPhysicalDropOnAPocketTileGoesThroughTheShelfClaim() async throws {
        let b = try temp.file("b.txt")
        let model = pocket()
        drags.payloadURLs = [b]
        drags.send(.started)

        #expect(model.dropOnTile([b], tile: .filesTray))
        #expect(!model.dropOnTile([b], tile: .airDrop))
        #expect(!shelf.dropOnShelf([b]))
        await shelf.settle()

        #expect(shelfNames() == ["b.txt"])
        #expect(model.entries.isEmpty)
        #expect(sharing.sent.isEmpty)
    }

    @Test func aPhysicalConvertDropOnThePocketOpensThePicker() throws {
        let picture = try temp.file("photo.png")
        let model = pocket()
        var pickerShown = 0
        shelf.opensConvertPicker = { if $0 { pickerShown += 1 } }
        drags.payloadURLs = [picture]
        drags.send(.started)

        #expect(model.dropOnTile([picture], tile: .convert))
        #expect(shelf.pendingConvert == [picture])
        #expect(pickerShown == 1)
    }

    // MARK: - Shelf entry point

    @Test func keepCopiesEachFileOnceAndReportsPerFile() async throws {
        let a = try temp.file("a.txt")
        let missing = temp.url.appendingPathComponent("missing.txt")

        let results = await shelf.keep([a, a, missing])

        #expect(shelfNames() == ["a.txt"])
        #expect(results.count == 2)
        #expect((try? results[a]?.get())?.name == "a.txt")
        if case .failure = results[missing] {} else { Issue.record("missing file should fail") }
        #expect(drags.dragSession == 0)
        #expect(FileManager.default.fileExists(atPath: a.path))
    }
}

import AppKit
import Foundation
import Testing
@testable import Overhead

/// Dragging held files out of the pocket.
@MainActor
struct PocketDragSourceTests {
    @MainActor
    final class KeepRecorder {
        private(set) var calls: [[URL]] = []
        func keep(_ urls: [URL]) async -> [URL: Result<ShelfItem, any Error>] {
            calls.append(urls)
            return [:]
        }
    }

    private let temp: TempDir
    private let keeper = KeepRecorder()
    private let model: PocketModel
    private var kept: [[URL]] { keeper.calls }

    init() throws {
        temp = try TempDir()
        let keeper = self.keeper
        model = PocketModel(actions: PocketActions(
            keep: { await keeper.keep($0) }, airDrop: { _ in }, convert: { _ in false }, canConvert: { _ in false },
            dropOnTile: { _, _ in false }
        ))
        model.open()
    }

    private func hold(_ names: String...) throws -> [URL] {
        let urls = try names.map { try temp.file($0) }
        model.add(urls)
        return urls.map(\.standardizedFileURL)
    }

    private func source(_ entry: UUID? = nil, inside: Bool = false) -> PocketDragSource? {
        PocketDragSource(model: model, entry: entry, isInsidePocket: { _ in inside })
    }

    // MARK: - The pure decision

    @Test func onlyAnAcceptedDropElsewhereRemoves() {
        #expect(PocketDragOutcome(operation: .copy, droppedBack: false, handledByOwnDestination: false) == .remove)
        #expect(PocketDragOutcome(operation: .move, droppedBack: false, handledByOwnDestination: false) == .remove)
        #expect(PocketDragOutcome(operation: [], droppedBack: false, handledByOwnDestination: false) == .keep)
        #expect(PocketDragOutcome(operation: .copy, droppedBack: true, handledByOwnDestination: false) == .keep)
        #expect(PocketDragOutcome(operation: .copy, droppedBack: false, handledByOwnDestination: true) == .keep)
    }

    // MARK: - Through the source

    @Test func anAcceptedDropElsewhereRemovesTheCapturedEntriesOnce() throws {
        let urls = try hold("a.txt", "b.txt", "c.txt")
        model.toggleSelection(model.entries[0].id)
        model.toggleSelection(model.entries[1].id)
        let drag = try #require(source())
        #expect(drag.urls == Array(urls.prefix(2)))
        #expect(model.isDraggingOut)

        drag.finish(operation: .copy, at: .zero)
        drag.finish(operation: .copy, at: .zero)

        #expect(model.entries.map(\.url) == [urls[2]])
        #expect(!model.isDraggingOut)
    }

    @Test func aDragOfOneTileCarriesOnlyThatEntry() throws {
        let urls = try hold("a.txt", "b.txt")
        let drag = try #require(source(model.entries[1].id))
        #expect(drag.urls == [urls[1]])
        #expect(drag.draggingItems().count == 1)
    }

    @Test func aDragOfAllMakesOneItemPerFileAndOffersCopy() throws {
        _ = try hold("a.txt", "b.txt")
        let drag = try #require(source())
        let items = drag.draggingItems()
        #expect(items.count == 2)
        #expect(items.map { ($0.item as? NSURL) as URL? } == drag.urls)
        #expect(drag.offeredOperations == .copy)
    }

    @Test func noneAndEscKeepTheEntries() throws {
        let urls = try hold("a.txt")
        let refused = try #require(source())
        refused.finish(operation: [], at: .zero)
        #expect(model.entries.map(\.url) == urls)
        #expect(!model.isDraggingOut)

        // Esc ends the session with no operation as well, wherever the pointer is.
        let cancelled = try #require(source())
        cancelled.finish(operation: [], at: NSPoint(x: 40, y: 40))
        #expect(model.entries.map(\.url) == urls)
        #expect(model.entries.allSatisfy { $0.state == .held })
    }

    @Test func aDropBackIntoThePocketKeepsThem() throws {
        let urls = try hold("a.txt")
        let byPoint = try #require(source(inside: true))
        byPoint.finish(operation: .copy, at: .zero)
        #expect(model.entries.map(\.url) == urls)

        // The hold area accepting the pocket's own drag marks it as dropped back.
        let byDrop = try #require(source())
        #expect(model.add(urls))
        byDrop.finish(operation: .copy, at: .zero)
        #expect(model.entries.map(\.url) == urls)
    }

    @Test func aDropOnThePocketsOwnTileLeavesTheOutcomeToThatTile() throws {
        let urls = try hold("a.txt")
        let drag = try #require(source())

        #expect(model.claimOwnDrop() == model.entries.map(\.id))
        #expect(model.claimOwnDrop() == nil)
        drag.finish(operation: .copy, at: .zero)

        #expect(model.entries.map(\.url) == urls)
        #expect(model.claimOwnDrop() == nil)
    }

    @Test func dragsOntoTheOwnFilesTrayTileGoThroughTheHeldPathNotTheShelfClaim() async throws {
        let urls = try hold("a.txt", "b.txt")
        let drag = try #require(source(model.entries[0].id))

        #expect(model.dropOnTile([urls[0]], tile: .filesTray))
        drag.finish(operation: .copy, at: .zero)
        await until { !kept.isEmpty && model.entries.first?.state != .pending }

        // Only the dragged entry went to keep; this keep commits nothing, so it stays (failed),
        // and the accepted drag did not remove it.
        #expect(kept == [[urls[0]]])
        #expect(model.entries.map(\.state) == [.failed(.notKept), .held])
    }

    @Test func discardDuringADragOutKeepsTheDragSafe() throws {
        _ = try hold("a.txt", "b.txt")
        let drag = try #require(source())
        var closed = 0
        model.onClosed = { closed += 1 }

        model.discard()
        #expect(model.isDraggingOut)
        drag.finish(operation: .copy, at: .zero)
        drag.finish(operation: .copy, at: .zero)

        #expect(model.entries.isEmpty)
        #expect(!model.isDraggingOut)
        #expect(!model.isOpen)
        #expect(closed == 1)
        #expect(kept.isEmpty)
    }

    @Test func aSecondDragWhileOneIsUnderWayIsRefused() throws {
        _ = try hold("a.txt")
        let first = source()
        #expect(first != nil)
        #expect(source() == nil)
    }

    @Test func anEmptyPocketStartsNoDrag() {
        #expect(source() == nil)
        #expect(!model.isDraggingOut)
    }

    @Test func filesTrayDuringAnAcceptedDragRemovesOnce() async throws {
        _ = try hold("a.txt")
        let drag = try #require(source())

        // The keep records the snapshot and commits nothing, so the entry would fail there; the
        // accepted drag already took it out.
        let moving = Task { await model.filesTray() }
        await until { !kept.isEmpty }
        drag.finish(operation: .copy, at: .zero)
        await moving.value

        #expect(model.entries.isEmpty)
        #expect(model.isOpen)
    }

    @Test func filesTrayDuringARefusedDragLeavesTheFilesTrayOutcome() async throws {
        let urls = try hold("a.txt")
        let drag = try #require(source())

        let moving = Task { await model.filesTray() }
        await until { !kept.isEmpty }
        drag.finish(operation: [], at: .zero)
        await moving.value

        #expect(kept == [urls])
        #expect(model.entries.map(\.state) == [.failed(.notKept)])
        #expect(model.isOpen)
    }

    @Test func emptyingThePocketByDraggingLeavesItOpen() throws {
        _ = try hold("a.txt")
        var closed = 0
        model.onClosed = { closed += 1 }
        let drag = try #require(source())
        drag.finish(operation: .copy, at: .zero)

        #expect(model.entries.isEmpty)
        #expect(model.isOpen)
        #expect(closed == 0)
    }

    @Test func theSourceIsRetainedUntilTheSessionEnds() throws {
        _ = try hold("a.txt")
        weak var weakSource: PocketDragSource?
        do {
            let drag = source()
            drag?.retainUntilEnded()
            weakSource = drag
        }
        #expect(weakSource != nil)
        weakSource?.finish(operation: [], at: .zero)
        #expect(weakSource == nil)
    }
}

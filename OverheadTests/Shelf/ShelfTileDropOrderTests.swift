import AppKit
import SwiftUI
import Testing
@testable import Overhead

/// An AppKit drag walked through the Shelf's real view tree. The tiles fade in over the files
/// screen, and the drag watcher polls the mouse button, so it can report the drag's end before
/// AppKit delivers the drop; the tile under the pointer must take the file every time (#50).
@MainActor
@Suite(.serialized)
struct ShelfTileDropOrderTests {
    enum Order: String, CaseIterable, Sendable {
        /// The drop comes while the tiles are still fading in over the files screen.
        case rightAfterTheTilesAppear
        /// The button-up is polled before AppKit delivers the drop.
        case endedBeforeDrop
        /// Polled after the drop was delivered, while SwiftUI may still load its payload.
        case endedRightAfterDrop
        /// Polled long after.
        case endedLate
    }

    private let temp: TempDir
    private let drags = FakeDragWatcher()
    private let sharing = FakeSharing()
    private let shell = ContextRecorder()
    private let module: ShelfModule

    init() throws {
        temp = try TempDir()
        let clock = StoreClock()
        module = ShelfModule(
            store: ShelfStore(root: temp.url.appendingPathComponent("Shelf"), now: { clock.now }, bootTime: { clock.bootTime }),
            drags: drags, sharing: sharing, previewer: FakePreviewer(),
            makeDownloader: FakeDownloaders().make, makeProber: FakeProbers().make, links: FakeLinks()
        )
        module.attach(shell.context)
    }

    @Test(arguments: ShelfModule.DropTile.allCases, Order.allCases)
    func theTileUnderThePointerTakesTheFile(tile: ShelfModule.DropTile, order: Order) async throws {
        let file = try temp.file("photo.png", bytes: 8)
        let (window, host) = shelfWindow()
        defer { window.close() }
        // The files screen is up before the drag, as when the panel was left on the Shelf.
        try await settle(host)
        drags.payloadURLs = [file]
        drags.send(.started)
        if order == .rightAfterTheTilesAppear {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(50))
        } else {
            try await settle(host)
        }
        #expect(module.dropTiles == ShelfModule.DropTile.allCases)

        let index = try #require(ShelfModule.DropTile.allCases.firstIndex(of: tile))
        let point = NSPoint(x: host.bounds.width * (CGFloat(index) + 0.5) / 3, y: host.bounds.height / 2)
        let drag = SyntheticDrag(window: window, location: point) { $0.writeObjects([file as NSURL]) }
        let first = try #require(Self.destination(in: host, at: point))
        drag.lastOperation = first.draggingEntered(drag)
        #expect(drag.lastOperation == .copy)
        #expect(module.aimedTile == tile)

        if order == .endedBeforeDrop {
            drags.send(.ended)
            try await settle(host)
        }
        let performed = try drop(drag, in: host, from: first)
        if order == .endedRightAfterDrop { drags.send(.ended) }
        try await settle(host)
        if order == .endedLate { drags.send(.ended) }
        await module.settle()

        #expect(performed)
        #expect(module.aimedTile == nil)
        // A picture file stays that file, not a pasted picture.
        #expect(module.items.map(\.name) == (tile == .filesTray ? ["photo.png"] : []))
        #expect(sharing.sent == (tile == .airDrop ? [[file]] : []))
        #expect(module.pendingConvert == (tile == .convert ? [file] : nil))
    }

    @Test func textIsRefusedByAirDropAndTakenByFilesTray() async throws {
        let (window, host) = shelfWindow()
        defer { window.close() }
        drags.send(.started)
        try await settle(host)
        #expect(module.dropTiles == [.filesTray, .airDrop])

        let onAirDrop = SyntheticDrag(window: window, location: NSPoint(x: 400, y: 80)) { $0.setString("Some words", forType: .string) }
        let zone = try #require(Self.destination(in: host, at: onAirDrop.draggingLocation))
        #expect(zone.draggingEntered(onAirDrop) == [])
        #expect(module.aimedTile == nil)

        let onTray = SyntheticDrag(window: window, location: NSPoint(x: 100, y: 80)) { $0.setString("Some words", forType: .string) }
        onTray.lastOperation = zone.draggingEntered(onTray)
        #expect(try drop(onTray, in: host, from: zone))
        #expect(module.items.map(\.name) == ["Some words.txt"])
    }

    /// A picture dragged in its own format only, with no file or link behind it.
    @Test(arguments: ["public.jpeg", "com.compuserve.gif", "public.heic", "public.image"])
    func aPictureInAnyFormatIsReadAsAPicture(type: String) throws {
        let pasteboard = NSPasteboard(name: .init("overhead-tests-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        pasteboard.setData(PasteFixtures.tiff, forType: NSPasteboard.PasteboardType(type))
        #expect(ShelfDrop.kind(of: pasteboard) == .other)
        // AppKit may hand it over converted to PNG or TIFF: any picture will do.
        guard case .image(let data)? = ShelfDrop.read(pasteboard).first else {
            Issue.record("not read as a picture")
            return
        }
        #expect(ShelfPaste.png(from: data) != nil)
    }

    @Test func withNoTilesADropAnywhereOnTheTabParks() async throws {
        let file = try temp.file("notes.txt", bytes: 8)
        let (window, host) = shelfWindow()
        defer { window.close() }
        try await settle(host)
        let drag = SyntheticDrag(window: window, location: NSPoint(x: 400, y: 80)) { $0.writeObjects([file as NSURL]) }
        drags.dragSession += 1
        let zone = try #require(Self.destination(in: host, at: drag.draggingLocation))
        drag.lastOperation = zone.draggingEntered(drag)
        #expect(try drop(drag, in: host, from: zone))
        await module.settle()
        #expect(module.items.map(\.name) == ["notes.txt"])
        #expect(sharing.sent.isEmpty)
    }

    private func shelfWindow() -> (NSWindow, NSView) {
        let size = ShelfModule.sectionSize
        let host = NSHostingView(rootView: ShelfView(module: module).frame(width: size.width, height: size.height))
        host.frame = CGRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFrontRegardless()
        return (window, host)
    }

    /// The release as AppKit does it: on the destination under the pointer now, entered first
    /// when it changed, and only if it agreed to the operation.
    private func drop(_ drag: SyntheticDrag, in host: NSView, from first: NSView) throws -> Bool {
        let target = try #require(Self.destination(in: host, at: drag.draggingLocation))
        if target !== first {
            first.draggingExited(drag)
            drag.lastOperation = target.draggingEntered(drag)
        } else {
            drag.lastOperation = target.draggingUpdated(drag)
        }
        let performed = drag.lastOperation != [] && target.prepareForDragOperation(drag) && target.performDragOperation(drag)
        if performed { target.concludeDragOperation(drag) }
        target.draggingEnded(drag)
        return performed
    }

    /// The frontmost view registered for drags under `point` (window coordinates).
    private static func destination(in view: NSView, at point: NSPoint) -> NSView? {
        guard view.bounds.contains(view.convert(point, from: nil)) else { return nil }
        for child in view.subviews.reversed() {
            if let found = destination(in: child, at: point) { return found }
        }
        return view.registeredDraggedTypes.isEmpty ? nil : view
    }

    private func settle(_ host: NSView) async throws {
        host.layoutSubtreeIfNeeded()
        host.displayIfNeeded()
        try await Task.sleep(for: .milliseconds(400))
        host.layoutSubtreeIfNeeded()
    }
}

/// What AppKit hands a drop destination, for a drag from another app.
@MainActor
final class SyntheticDrag: NSObject, @MainActor NSDraggingInfo {
    let draggingPasteboard: NSPasteboard
    let draggingLocation: NSPoint
    weak var draggingDestinationWindow: NSWindow?
    let draggingSourceOperationMask: NSDragOperation = [.copy, .generic, .link]
    var draggedImageLocation: NSPoint { draggingLocation }
    var draggedImage: NSImage? { nil }
    var draggingSource: Any? { nil }
    let draggingSequenceNumber = Int.random(in: 1...1_000_000)
    var draggingFormation: NSDraggingFormation = .default
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }

    /// NSView's default `draggingUpdated` reads the last answer back from AppKit's own drag object.
    var lastOperation: NSDragOperation = .copy
    @objc(_lastDragDestinationOperation) func lastDragDestinationOperation() -> UInt { lastOperation.rawValue }

    init(window: NSWindow, location: NSPoint, write: (NSPasteboard) -> Void) {
        draggingPasteboard = NSPasteboard(name: .init("overhead-tests-\(UUID().uuidString)"))
        draggingPasteboard.clearContents()
        write(draggingPasteboard)
        draggingLocation = location
        draggingDestinationWindow = window
    }

    func slideDraggedImage(to screenPoint: NSPoint) {}
    func resetSpringLoading() {}
    func enumerateDraggingItems(
        options: NSDraggingItemEnumerationOptions, for view: NSView?, classes: [AnyClass],
        searchOptions: [NSPasteboard.ReadingOptionKey: Any], using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void
    ) {
        draggingPasteboard.enumerateDraggingItems(classes, block)
    }
}

private extension NSPasteboard {
    func enumerateDraggingItems(_ classes: [AnyClass], _ block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {
        var stop: ObjCBool = false
        for (index, item) in (pasteboardItems ?? []).enumerated() {
            block(NSDraggingItem(pasteboardWriter: item), index, &stop)
            if stop.boolValue { return }
        }
    }
}

import AppKit
import Observation

/// What the pocket asks of the Shelf. `init(shelf:)` wires the real module; tests replace
/// single closures.
@MainActor
struct PocketActions {
    /// Copies the files onto the shelf, one result per file (`ShelfModule.keep`).
    var keep: @MainActor ([URL]) async -> [URL: Result<ShelfItem, any Error>]
    /// Sends the files by AirDrop, as they are.
    var airDrop: @MainActor ([URL]) -> Void
    /// Hands the files to Convert (smart default or the picker); false when it has nothing.
    var convert: @MainActor ([URL]) -> Bool
    /// Whether Convert has an action for these files (the Convert tile shows).
    var canConvert: @MainActor ([URL]) -> Bool
    /// A physical drop on one of the pocket's tiles, through the Shelf's claim.
    var dropOnTile: @MainActor ([URL], ShelfModule.DropTile) -> Bool
    /// Writes pasted or dropped text or a picture as a file the pocket owns, named
    /// clear of the given names; nil when it could not be written.
    var materialise: @MainActor (ShelfClip, Set<String>) -> URL? = { _, _ in nil }
    /// Deletes a file `materialise` wrote.
    var discardOwned: @MainActor (URL) -> Void = { _ in }
    /// A pasted clipboard holding only a web link: the Shelf's download card, as today.
    var offerLink: @MainActor (URL) -> Void = { _ in }
    /// Text or a picture dropped on one of the pocket's tiles, through the Shelf's claim.
    var dropClipOnTile: @MainActor (ShelfClip, ShelfModule.DropTile) -> Bool = { _, _ in false }
}

extension PocketActions {
    init(shelf: ShelfModule) {
        self.init(
            keep: { [weak shelf] urls in await shelf?.keep(urls) ?? [:] },
            airDrop: { [weak shelf] in shelf?.airDrop($0) },
            convert: { [weak shelf] in shelf?.convertHeld($0) ?? false },
            canConvert: { [weak shelf] in !(shelf?.convertActions(for: $0).isEmpty ?? true) },
            dropOnTile: { [weak shelf] in shelf?.dropFromPocket($0, on: $1) ?? false },
            materialise: { [weak shelf] in shelf?.writeLoose($0, avoiding: $1) },
            discardOwned: { [weak shelf] in shelf?.removeLoose($0) },
            offerLink: { [weak shelf] in shelf?.offerPastedLink($0) },
            dropClipOnTile: { [weak shelf] in shelf?.dropClip($0, on: $1) ?? false }
        )
    }
}

/// Shake-to-Pocket: files parked by reference while a drag goes on. Items leave only on
/// a confirmed outcome: a committed Shelf copy (Files Tray, the one
/// explicit way onto the Shelf) or an accepted drag-out. AirDrop and Convert leave them held.
/// Collapsing keeps everything; `discard()` is the only close and forgets everything.
///
/// Held-item clicks (`filesTray`, `airDrop`, `convert`) never read or change the Shelf's
/// drag-session claim; a physical drop on a tile goes through `dropOnTile`, which does (codex
/// P1-4). Everything runs on the main actor, so each step between awaits is atomic; a Files
/// Tray completion only touches the still-pending entries of its own snapshot, by id (ids are
/// never reused, so a completion after a discard and reopen touches nothing).
@MainActor
@Observable
final class PocketModel {
    struct Entry: Identifiable, Equatable {
        enum State: Equatable {
            /// Parked; draggable and offered to the tiles.
            case held
            /// In a Files Tray snapshot, being copied onto the shelf.
            case pending
            /// Not moved: the file vanished (Remove), or its copy failed (Retry or Remove).
            case failed(Failure)
        }

        enum Failure: Equatable {
            case vanished
            case notKept
        }

        let id: UUID
        /// Standardized file URL; the pocket's dedupe key.
        let url: URL
        var state: State
        /// The pocket wrote this file itself (pasted or dropped text or a picture): it is
        /// deleted when the entry leaves, the pocket closes, or the app next starts.
        var owned = false

        var name: String { url.lastPathComponent }

        var isFailed: Bool {
            if case .failed = state { return true }
            return false
        }
    }

    /// In arrival order.
    private(set) var entries: [Entry] = []
    private(set) var selection: Set<UUID> = []
    var isCollapsed = false
    /// False after `discard()`; `open()` starts again.
    private(set) var isOpen = false
    /// A drag from the pocket is under way (`SystemDragWatcher.suppressShake` is set).
    var isDraggingOut: Bool { dragOut != nil }

    /// Called once per `discard()` of an open pocket.
    @ObservationIgnored var onClosed: (() -> Void)?

    @ObservationIgnored private let actions: PocketActions
    @ObservationIgnored private let isReachable: (URL) -> Bool
    /// Owned files whose entries left by a drag-out: the receiving app may still be copying
    /// them, so they go when the pocket closes (or at the next launch), not at once.
    @ObservationIgnored private var leftovers: [URL] = []
    /// The drag-out under way, if any.
    private(set) var dragOut: DragOut?

    /// The entries one drag-out carries, captured when it began.
    struct DragOut: Equatable {
        let token: UUID
        let ids: [UUID]
        /// The pocket's hold area took the drop back.
        var droppedBack = false
        /// One of the pocket's own tiles took the drop and acted on the held items itself.
        var handledByOwnDestination = false
    }

    init(actions: PocketActions, isReachable: @escaping (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) }) {
        self.actions = actions
        self.isReachable = isReachable
    }

    // MARK: - Lifecycle

    /// The pocket opened (or moved by a later shake): expanded, ready for drops.
    func open() {
        isOpen = true
        isCollapsed = false
    }

    /// The (_) button: down to the pill; every item stays held, nothing goes to the Shelf.
    func collapse() { isCollapsed = true }

    /// The (x) button, the pocket's only close: forgets every entry (held, failed, pending)
    /// without touching the Shelf or the originals (the pocket holds references only). Copies a
    /// Files Tray click already started still finish on the Shelf; their completion finds no
    /// entry of its own left. A drag-out under way stays safe: its end finds nothing to remove.
    func discard() {
        guard isOpen else { return }
        for entry in entries where entry.owned { actions.discardOwned(entry.url) }
        leftovers.forEach(actions.discardOwned)
        leftovers = []
        entries = []
        selection = []
        isOpen = false
        isCollapsed = false
        onClosed?()
    }

    /// Files Tray again for the entries whose copy failed (Retry).
    func retry() async {
        await moveToShelf(entries.filter { $0.state == .failed(.notKept) }.map(\.id))
    }

    // MARK: - Holding

    /// A physical drop on the hold area: readable file URLs, each once (by standardized URL),
    /// order kept. A file whose earlier attempt failed is held again. Expands a collapsed pocket.
    /// True when the drop carried any file the pocket holds now.
    @discardableResult
    func add(_ urls: [URL]) -> Bool {
        let files = urls.filter(\.isFileURL).map(\.standardizedFileURL).filter(isReachable)
        guard !files.isEmpty else { return false }
        if let drag = dragOut, drag.ids.contains(where: { id in files.contains { $0 == entry(id: id)?.url } }) {
            dragOut?.droppedBack = true
        }
        for url in files {
            if let index = entries.firstIndex(where: { $0.url == url }) {
                if case .failed = entries[index].state { entries[index].state = .held }
            } else {
                entries.append(Entry(id: UUID(), url: url, state: .held))
            }
        }
        isCollapsed = false
        return true
    }

    /// Drops an entry that is not being copied (a vanished file, a failed copy, a held one).
    func remove(_ id: UUID) {
        guard let index = entries.firstIndex(where: { $0.id == id }), entries[index].state != .pending else { return }
        let entry = entries.remove(at: index)
        selection.remove(id)
        if entry.owned { actions.discardOwned(entry.url) }
    }

    // MARK: - Paste and dropped text or pictures

    /// Cmd-V while the pocket is open: files are held as a drop holds them, a lone web link
    /// goes to the Shelf's download card, text or a picture becomes a file the pocket owns.
    /// False when the pocket is closed or the clipboard brings nothing.
    @discardableResult
    func paste(from pasteboard: NSPasteboard) -> Bool {
        guard isOpen else { return false }
        return take(ShelfPaste.read(pasteboard))
    }

    /// A drop on the hold area: files as `add`, text or a picture as an owned file.
    @discardableResult
    func drop(_ drops: [ShelfDrop]) -> Bool {
        let urls = drops.compactMap { drop -> URL? in
            if case .url(let url) = drop { return url }
            return nil
        }
        if !urls.isEmpty { return add(urls) }
        return take(ShelfPaste.content(of: drops))
    }

    /// A drop on one of the pocket's tiles: URLs as `dropOnTile(_:tile:)`; text or a picture
    /// through the Shelf's tile drop.
    @discardableResult
    func dropOnTile(_ drops: [ShelfDrop], tile: ShelfModule.DropTile) -> Bool {
        let urls = drops.compactMap { drop -> URL? in
            if case .url(let url) = drop { return url }
            return nil
        }
        if !urls.isEmpty { return dropOnTile(urls, tile: tile) }
        guard case .clip(let clip) = ShelfPaste.content(of: drops) else { return false }
        return actions.dropClipOnTile(clip, tile)
    }

    private func take(_ content: PastedContent) -> Bool {
        switch content {
        case .files(let urls): return add(urls)
        case .link(let link):
            actions.offerLink(link)
            return true
        case .clip(let clip): return addClip(clip)
        case .nothing: return false
        }
    }

    private func addClip(_ clip: ShelfClip) -> Bool {
        guard isOpen, let url = actions.materialise(clip, Set(entries.map(\.name))) else { return false }
        entries.append(Entry(id: UUID(), url: url.standardizedFileURL, state: .held, owned: true))
        isCollapsed = false
        return true
    }

    /// Delete on a selection: drops the selected items (not those being copied) from the
    /// pocket only; the files stay where they are. Returns how many left.
    @discardableResult
    func removeSelected() -> Int {
        let ids = entries.filter { selection.contains($0.id) && $0.state != .pending }.map(\.id)
        for id in ids { remove(id) }
        selection = selection.filter { id in entries.contains { $0.id == id } }
        return ids.count
    }

    func toggleSelection(_ id: UUID) {
        guard entries.contains(where: { $0.id == id }) else { return }
        if selection.contains(id) { selection.remove(id) } else { selection.insert(id) }
    }

    func clearSelection() { selection = [] }

    // MARK: - Tiles on held items (clicks)

    /// The tiles the held items are offered: Convert only when it has an action for them.
    var heldTiles: [ShelfModule.DropTile] {
        let urls = targets(revalidate: false).map(\.url)
        return !urls.isEmpty && actions.canConvert(urls) ? ShelfModule.DropTile.allCases : [.filesTray, .airDrop]
    }

    /// Files Tray: the targets copied onto the shelf; each leaves only when its copy committed,
    /// the rest stay `.failed(.notKept)` for `retry()`. Vanished files are marked and skipped.
    func filesTray() async {
        let ids = targets(revalidate: true).map(\.id)
        selection = []
        await moveToShelf(ids)
    }

    /// AirDrop: the targets sent as they are; they stay held.
    func airDrop() {
        let urls = targets(revalidate: true).map(\.url)
        guard !urls.isEmpty else { return }
        actions.airDrop(urls)
    }

    /// Convert: the targets handed to Convert; they stay held. False when it has nothing.
    @discardableResult
    func convert() -> Bool {
        let urls = targets(revalidate: true).map(\.url)
        guard !urls.isEmpty else { return false }
        return actions.convert(urls)
    }

    // MARK: - Physical drops on the pocket's tiles

    /// A drag dropped on one of the pocket's tiles. The pocket's own drag-out runs the held
    /// action on its captured entries (`claimOwnDrop`; Files Tray then removes each on its
    /// commit); any other drag goes through the Shelf's tile drop and its claim. Synchronous, so the destination returns the real verdict.
    @discardableResult
    func dropOnTile(_ urls: [URL], tile: ShelfModule.DropTile) -> Bool {
        guard let ids = claimOwnDrop() else { return actions.dropOnTile(urls, tile) }
        let previous = selection
        selection = Set(ids)
        defer { selection = previous.intersection(entries.map(\.id)) }
        switch tile {
        case .filesTray:
            let snapshot = ids
            Task { await self.moveToShelf(snapshot) }
            return true
        case .airDrop:
            airDrop()
            return true
        case .convert:
            return convert()
        }
    }

    /// The pocket's own drag-out landed on one of its own destinations: its captured ids, and
    /// the drag source will not remove them (that destination's outcome decides). nil when no
    /// pocket drag is under way, it went back to the hold area, or it was already claimed.
    func claimOwnDrop() -> [UUID]? {
        guard let drag = dragOut, !drag.handledByOwnDestination, !drag.droppedBack else { return nil }
        dragOut?.handledByOwnDestination = true
        return drag.ids
    }

    // MARK: - Drag out (PocketDragSource)

    /// Captures what a drag-out carries: one entry, or the selection (all held when none), held
    /// and still reachable. nil when nothing can go or a drag is already under way.
    func beginDragOut(entry: UUID?) -> DragOut? {
        guard dragOut == nil else { return nil }
        let chosen = entry.map { revalidated([$0]).filter { $0.state == .held } } ?? targets(revalidate: true)
        guard !chosen.isEmpty else { return nil }
        let drag = DragOut(token: UUID(), ids: chosen.map(\.id))
        dragOut = drag
        return drag
    }

    /// Ends the drag-out `token`, once. When `PocketDragOutcome` says remove, its captured
    /// entries still here leave (pending ones too: their Files Tray completion then finds
    /// nothing of theirs to touch, so nothing is removed twice). An emptied pocket stays open.
    func endDragOut(drag token: UUID, endedInsidePocket: Bool, operation: NSDragOperation) {
        guard let drag = dragOut, drag.token == token else { return }
        dragOut = nil
        let outcome = PocketDragOutcome(
            operation: operation, droppedBack: drag.droppedBack || endedInsidePocket,
            handledByOwnDestination: drag.handledByOwnDestination
        )
        guard outcome == .remove else { return }
        let gone = Set(drag.ids)
        leftovers += entries.filter { gone.contains($0.id) && $0.owned }.map(\.url)
        entries.removeAll { gone.contains($0.id) }
        selection.subtract(gone)
    }

    func entry(id: UUID) -> Entry? { entries.first { $0.id == id } }

    // MARK: - Shared

    /// The held entries a click acts on: the selection, or all held when none is selected.
    /// With `revalidate`, a file that vanished is marked failed and left out.
    private func targets(revalidate: Bool) -> [Entry] {
        let chosen = entries.filter { $0.state == .held && (selection.isEmpty || selection.contains($0.id)) }
        return revalidate ? revalidated(chosen.map(\.id)) : chosen
    }

    /// The held entries among `ids` whose file is still there; the rest are marked vanished.
    private func revalidated(_ ids: [UUID]) -> [Entry] {
        var kept: [Entry] = []
        for id in ids {
            guard let index = entries.firstIndex(where: { $0.id == id }),
                  entries[index].state == .held || entries[index].state == .failed(.notKept)
            else { continue }
            if isReachable(entries[index].url) {
                kept.append(entries[index])
            } else {
                entries[index].state = .failed(.vanished)
                selection.remove(id)
            }
        }
        return kept
    }

    /// Copies the entries `ids` onto the shelf: snapshot as pending, one keep, then each
    /// leaves on its committed copy or is marked not kept. Touches only its own snapshot.
    private func moveToShelf(_ ids: [UUID]) async {
        let snapshot = revalidated(ids)
        guard !snapshot.isEmpty else { return }
        for entry in snapshot {
            if let index = entries.firstIndex(where: { $0.id == entry.id }) { entries[index].state = .pending }
        }
        let results = await actions.keep(snapshot.map(\.url))
        for entry in snapshot {
            guard let index = entries.firstIndex(where: { $0.id == entry.id }), entries[index].state == .pending
            else { continue }
            if case .success = results[entry.url] {
                let left = entries.remove(at: index)
                selection.remove(entry.id)
                if left.owned { actions.discardOwned(left.url) }
            } else {
                entries[index].state = .failed(.notKept)
            }
        }
    }
}

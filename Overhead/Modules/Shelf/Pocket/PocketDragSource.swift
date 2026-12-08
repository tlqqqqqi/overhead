import AppKit

/// How a drag-out from the pocket ended, for its captured entries (pure).
enum PocketDragOutcome: Equatable {
    /// Taken by another destination: the entries leave the pocket.
    case remove
    /// Refused, cancelled with Esc (both end with no operation), dropped back into the pocket,
    /// or taken by one of the pocket's own tiles (that tile's outcome decides): the entries stay.
    case keep

    init(operation: NSDragOperation, droppedBack: Bool, handledByOwnDestination: Bool) {
        self = operation.isEmpty || droppedBack || handledByOwnDestination ? .keep : .remove
    }
}

/// The AppKit side of dragging held files out of the pocket: one `NSDraggingItem` per file,
/// copy offered, and the model told once when the session ends. `begin` retains the source
/// until `draggingSession(_:endedAt:operation:)`.
@MainActor
final class PocketDragSource: NSObject, NSDraggingSource {
    /// The files the drag carries, in pocket order.
    let urls: [URL]
    /// What the source allows, in every context.
    let offeredOperations: NSDragOperation = .copy

    private weak var model: PocketModel?
    private let token: UUID
    /// Whether a screen point lies inside the pocket window (a drop back into it).
    private let isInsidePocket: (NSPoint) -> Bool
    private var ended = false
    private var keepAlive: PocketDragSource?

    /// Captures `entry`, or the selection (all held when none), from `model`. nil when nothing
    /// can be dragged or a pocket drag is already under way.
    init?(model: PocketModel, entry: UUID?, isInsidePocket: @escaping (NSPoint) -> Bool) {
        guard let drag = model.beginDragOut(entry: entry) else { return nil }
        self.model = model
        token = drag.token
        urls = drag.ids.compactMap { model.entry(id: $0)?.url }
        self.isInsidePocket = isInsidePocket
        super.init()
    }

    /// One dragging item per file (the file URL on the drag pasteboard), each framed at `frame`
    /// in the starting view's coordinates, fanned out slightly, with the file's icon.
    func draggingItems(frame: NSRect = NSRect(x: 0, y: 0, width: 48, height: 48)) -> [NSDraggingItem] {
        urls.enumerated().map { index, url in
            let item = NSDraggingItem(pasteboardWriter: url as NSURL)
            let offset = CGFloat(min(index, 4)) * 4
            item.setDraggingFrame(
                frame.offsetBy(dx: offset, dy: -offset), contents: NSWorkspace.shared.icon(forFile: url.path)
            )
            return item
        }
    }

    /// The thin glue for the pocket's view: starts the session from `event` (the
    /// mouse-down or the first drag event) in `view`. nil when nothing can be dragged.
    @discardableResult
    static func begin(
        in view: NSView, event: NSEvent, model: PocketModel, entry: UUID?, frame: NSRect,
        isInsidePocket: @escaping (NSPoint) -> Bool
    ) -> PocketDragSource? {
        guard let source = PocketDragSource(model: model, entry: entry, isInsidePocket: isInsidePocket) else {
            return nil
        }
        source.retainUntilEnded()
        view.beginDraggingSession(with: source.draggingItems(frame: frame), event: event, source: source)
        return source
    }

    /// Keeps the source alive until the session ends.
    func retainUntilEnded() {
        if !ended { keepAlive = self }
    }

    /// The session ended at `point` (screen coordinates) with `operation`; acts once.
    func finish(operation: NSDragOperation, at point: NSPoint) {
        guard !ended else { return }
        ended = true
        model?.endDragOut(drag: token, endedInsidePocket: isInsidePocket(point), operation: operation)
        keepAlive = nil
    }

    // MARK: - NSDraggingSource

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        switch context {
        case .outsideApplication, .withinApplication: offeredOperations
        @unknown default: offeredOperations
        }
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        finish(operation: operation, at: screenPoint)
    }
}

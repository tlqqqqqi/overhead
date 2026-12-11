import AppKit
import SwiftUI

/// A drop destination read straight from the drag pasteboard, for files, links, text and
/// pictures (`ShelfDrop`).
///
/// Not SwiftUI's `dropDestination`, for two reasons. A destination inside a view that is fading
/// out stays in front of its replacement, and AppKit drops on the uppermost one: the Shelf's own
/// area took the drops meant for the tiles. And a dragged picture file arrives there as its
/// image data, without its name or location. So a screen that changes during a drag keeps one
/// zone over all of it, which asks where the pointer is.
struct ShelfDropZone: NSViewRepresentable {
    /// Whether a drag carrying this would be taken at this point (top-left origin) of a zone
    /// this size; called on every move.
    var aim: (ShelfDropKind, CGPoint, CGSize) -> Bool
    /// The drag left, ended or was dropped.
    var left: () -> Void
    /// False when the drop is refused.
    var drop: ([ShelfDrop], CGPoint, CGSize) -> Bool

    func makeNSView(context: Context) -> ShelfDropView { ShelfDropView(zone: self) }
    func updateNSView(_ view: ShelfDropView, context: Context) { view.zone = self }
}

/// What a drag carries, as far as a destination needs to know before the drop.
enum ShelfDropKind: Equatable {
    case files
    /// Web links, text or pictures.
    case other
}

final class ShelfDropView: NSView {
    var zone: ShelfDropZone
    /// Read once as the drag enters; nil when it brings nothing usable.
    private var kind: ShelfDropKind?

    init(zone: ShelfDropZone) {
        self.zone = zone
        super.init(frame: .zero)
        registerForDraggedTypes(ShelfDrop.pasteboardTypes)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        kind = ShelfDrop.kind(of: sender.draggingPasteboard)
        return operation(for: sender)
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation { operation(for: sender) }
    override func draggingExited(_ sender: (any NSDraggingInfo)?) { leave() }
    override func draggingEnded(_ sender: any NSDraggingInfo) { leave() }
    override func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool { true }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        let drops = ShelfDrop.read(sender.draggingPasteboard)
        guard !drops.isEmpty else { return false }
        return zone.drop(drops, point(of: sender), bounds.size)
    }

    private func operation(for sender: any NSDraggingInfo) -> NSDragOperation {
        let mask = sender.draggingSourceOperationMask
        guard let kind, let operation = [NSDragOperation.copy, .generic, .link].first(where: mask.contains),
              zone.aim(kind, point(of: sender), bounds.size)
        else { return [] }
        return operation
    }

    private func leave() {
        kind = nil
        zone.left()
    }

    private func point(of sender: any NSDraggingInfo) -> CGPoint { convert(sender.draggingLocation, from: nil) }
}

extension View {
    /// Takes drops on a view that stays in place: lit while a usable drag is over it.
    func shelfDrop(
        filesOnly: Bool = false, isTargeted: Binding<Bool> = .constant(false), action: @escaping ([ShelfDrop]) -> Bool
    ) -> some View {
        background {
            ShelfDropZone { kind, _, _ in
                let takes = !filesOnly || kind == .files
                if isTargeted.wrappedValue != takes { isTargeted.wrappedValue = takes }
                return takes
            } left: {
                if isTargeted.wrappedValue { isTargeted.wrappedValue = false }
            } drop: { drops, _, _ in
                action(drops)
            }
        }
    }
}

import AppKit
import SwiftUI

/// The pocket's contents (DESIGN.md, Pocket): a grab handle with (_) and (x), the dashed hold
/// area with the held files, and the Shelf's three drop tiles. Collapsed, only a pill with the
/// count shows. Parts sit where `PocketLayout` puts them, so the window's placement and the
/// drawing agree. `isLive` false leaves out the drop destinations and the AppKit glue, which
/// ImageRenderer cannot draw (render tests).
struct PocketView: View {
    let model: PocketModel
    let state: PocketWindowState
    /// Whether a screen point lies in the pocket window (a drag-out dropped back into it).
    var isInsidePocket: (NSPoint) -> Bool = { _ in false }
    var isLive = true

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shown = false

    private var parts: PocketLayout.Parts { PocketLayout.parts(state.arrangement) }

    var body: some View {
        ZStack(alignment: .topLeading) {
            if model.isCollapsed {
                collapsedPill
                    .transition(PocketMotion.reveal(reduced: reduceMotion))
            } else {
                expanded
                    .transition(PocketMotion.reveal(reduced: reduceMotion))
            }
        }
        .frame(width: PocketLayout.size.width, height: PocketLayout.size.height, alignment: .topLeading)
        .opacity(shown || !isLive ? 1 : 0)
        .scaleEffect(shown || !isLive || reduceMotion ? 1 : 0.92)
        .animation(PocketMotion.content(reduced: reduceMotion), value: model.isCollapsed)
        .animation(PocketMotion.content(reduced: reduceMotion), value: state.arrangement)
        .onChange(of: model.isCollapsed) { wasCollapsed, isCollapsed in
            if wasCollapsed, !isCollapsed, isLive { state.onExpand?() }
        }
        .onChange(of: state.appearances, initial: true) {
            // The window is already at its final frame: only the contents spring in.
            shown = false
            withAnimation(PocketMotion.appear(reduced: reduceMotion)) { shown = true }
        }
    }

    // MARK: - Expanded

    private var expanded: some View {
        ZStack(alignment: .topLeading) {
            // Glass underneath, the dark base over it so the contents read on any desktop.
            Color.clear
                .glassEffect(.regular, in: RoundedRectangle(cornerRadius: PocketLook.radius, style: .continuous))
                .frame(width: PocketLayout.size.width, height: PocketLayout.size.height)
            RoundedRectangle(cornerRadius: PocketLook.radius, style: .continuous)
                .fill(PocketLook.base)
                .overlay(
                    RoundedRectangle(cornerRadius: PocketLook.radius, style: .continuous)
                        .strokeBorder(.white.opacity(0.08), lineWidth: 1)
                )
                .frame(width: PocketLayout.size.width, height: PocketLayout.size.height)

            header.place(parts.header)
            PocketHoldArea(model: model, isInsidePocket: isInsidePocket, isLive: isLive).place(parts.holdArea)
            tiles.place(parts.tiles)
        }
    }

    private var header: some View {
        ZStack {
            PocketGrabHandle(isLive: isLive)
                .frame(width: 120, height: PocketLayout.headerHeight)
            HStack(spacing: 0) {
                ShelfIconButton(symbol: "minus", label: "Collapse Pocket") {
                    model.collapse()
                }
                .frame(width: PocketLayout.headerHeight, height: PocketLayout.headerHeight)
                Spacer(minLength: 0)
                if model.entries.contains(where: { $0.state == .held }) {
                    PocketCount(model: model, isInsidePocket: isInsidePocket, isLive: isLive)
                        .padding(.trailing, 6)
                }
                ShelfIconButton(symbol: "xmark", label: "Close Pocket and forget its files") {
                    model.discard()
                }
                .frame(width: PocketLayout.headerHeight, height: PocketLayout.headerHeight)
            }
        }
    }

    private var tiles: some View {
        let clickable = Set(model.entries.contains { $0.state == .held } ? model.heldTiles : [])
        return HStack(spacing: PocketLayout.tileSpacing) {
            ForEach(ShelfModule.DropTile.allCases) { tile in
                PocketTile(tile: tile, canClick: clickable.contains(tile), isLive: isLive) {
                    switch tile {
                    case .filesTray: Task { await model.filesTray() }
                    case .airDrop: model.airDrop()
                    case .convert: model.convert()
                    }
                } onDrop: { drops in
                    model.dropOnTile(drops, tile: tile)
                }
            }
        }
    }

    // MARK: - Collapsed

    private var collapsedPill: some View {
        PocketPill(model: model, isLive: isLive)
            .frame(width: PocketLook.pillSize.width, height: PocketLook.pillSize.height)
            .place(CGRect(
                x: parts.holdArea.midX - PocketLook.pillSize.width / 2, y: parts.holdArea.midY - PocketLook.pillSize.height / 2,
                width: PocketLook.pillSize.width, height: PocketLook.pillSize.height
            ))
    }
}

extension EnvironmentValues {
    /// Draws an item as hovered (render tests: ImageRenderer has no pointer).
    @Entry var pocketHoverPreview: UUID? = nil
}

/// The pocket's look values (DESIGN.md, Pocket).
enum PocketLook {
    /// The hold area's and the collapsed pill's badge: the pocket's own mark, apart from the
    /// Shelf's tray, so holding a file here never looks like putting it on the Shelf.
    static let badge = "square.on.square.dashed"

    /// Tile titles in the pocket: Files Tray reads "Shelf", where the files go.
    static func title(of tile: ShelfModule.DropTile) -> String {
        tile == .filesTray ? "Shelf" : tile.title
    }

    static let radius: CGFloat = 20
    static let holdRadius: CGFloat = 14
    /// The dark base under the glass.
    static let base = Color.black.opacity(0.6)
    static var pillSize: CGSize { PocketLayout.pillSize }

    /// The Shelf's remove badge on an item: on hover for a held one, always on a failed one,
    /// never while it is being copied.
    static func showsRemoveBadge(state: PocketModel.Entry.State, isHovered: Bool) -> Bool {
        switch state {
        case .held: isHovered
        case .pending: false
        case .failed: true
        }
    }
    static let thumbnail: CGFloat = 36
    static let cellWidth: CGFloat = 62
}

/// The shell's spring for the contents (DESIGN.md Motion: a slight bounce on open only);
/// Reduce Motion: a fade.
enum PocketMotion {
    static func appear(reduced: Bool) -> Animation {
        reduced ? .easeInOut(duration: 0.2) : MotionPreset.default.shapeOpen.animation
    }

    static func content(reduced: Bool) -> Animation { ShelfMotion.content(reduced: reduced) }

    static func reveal(reduced: Bool) -> AnyTransition { ShelfMotion.reveal(reduced: reduced) }
}

private extension View {
    /// Puts the view at `rect` (top-left origin) in its parent ZStack.
    func place(_ rect: CGRect) -> some View {
        frame(width: rect.width, height: rect.height).offset(x: rect.minX, y: rect.minY)
    }
}

// MARK: - Hold area

private struct PocketHoldArea: View {
    let model: PocketModel
    let isInsidePocket: (NSPoint) -> Bool
    let isLive: Bool
    @State private var isTargeted = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var failed: [PocketModel.Entry] { model.entries.filter(\.isFailed) }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: PocketLook.holdRadius, style: .continuous)
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(isTargeted ? AnyShapeStyle(Palette.fill(Palette.shelf)) : AnyShapeStyle(Palette.shelf.opacity(0.06)), in: shape)
            .overlay(
                shape.strokeBorder(
                    Palette.shelf.opacity(isTargeted ? 0.9 : 0.45),
                    style: StrokeStyle(lineWidth: 1.5, dash: [5, 4])
                )
            )
            .contentShape(shape)
            .modifier(HoldDrop<ShelfDrop>(isLive: isLive, isTargeted: $isTargeted) { model.drop($0) })
            .animation(ShelfMotion.content(reduced: reduceMotion), value: isTargeted)
            .animation(ShelfMotion.removal(reduced: reduceMotion), value: model.entries.map(\.id))
            .accessibilityLabel("Pocket: drop files here")
    }

    @ViewBuilder private var content: some View {
        if model.entries.isEmpty {
            VStack(spacing: 6) {
                Image(systemName: PocketLook.badge)
                    .font(.system(size: 20, weight: .medium))
                    .foregroundStyle(Palette.shelf)
                Text("Drop files here")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
            }
        } else {
            VStack(spacing: 0) {
                // Scrolls only when the files do not fit.
                ViewThatFits(in: .horizontal) {
                    cells
                    ScrollView(.horizontal, showsIndicators: false) { cells }
                }
                .frame(maxHeight: .infinity)
                if !failed.isEmpty { failureLine }
            }
        }
    }

    private var cells: some View {
        HStack(spacing: 4) {
            ForEach(model.entries) { entry in
                PocketItemCell(model: model, entry: entry, isInsidePocket: isInsidePocket, isLive: isLive)
                    .transition(ShelfMotion.fileTile(reduced: reduceMotion))
            }
        }
        .padding(.horizontal, 6)
    }

    /// One line under the items while some could not be added: why, and Retry.
    private var failureLine: some View {
        let notKept = failed.filter { $0.state == .failed(.notKept) }.count
        let vanished = failed.count - notKept
        return HStack(spacing: 6) {
            Image(systemName: "exclamationmark.circle.fill")
                .foregroundStyle(Palette.critical)
            Text(notKept > 0 ? "Could not add \(notKept) to the Shelf" : "\(vanished) moved or deleted")
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer(minLength: 0)
            if notKept > 0 {
                Button("Retry") { Task { await model.retry() } }
                    .buttonStyle(.plain)
                    .foregroundStyle(Palette.shelf)
                    .fontWeight(.semibold)
            }
        }
        .font(.system(size: 11))
        .padding(.horizontal, 10)
        .padding(.bottom, 6)
    }
}

/// The hold area's drop destination: readable files go to the pocket, and so do dragged text
/// and pictures (`ShelfDrop`).
private struct HoldDrop<Payload: Transferable>: ViewModifier {
    let isLive: Bool
    @Binding var isTargeted: Bool
    let onDrop: ([Payload]) -> Bool

    func body(content: Content) -> some View {
        if isLive {
            content.dropDestination(for: Payload.self) { urls, _ in
                onDrop(urls)
            } isTargeted: {
                isTargeted = $0
            }
        } else {
            content
        }
    }
}

/// A held file: its thumbnail and name; click to select, drag to take it (or the selection,
/// when it is selected) out. A failed one carries a red mark and Remove.
private struct PocketItemCell: View {
    let model: PocketModel
    let entry: PocketModel.Entry
    let isInsidePocket: (NSPoint) -> Bool
    let isLive: Bool

    private var isSelected: Bool { model.selection.contains(entry.id) }
    @State private var isHovered = false
    @Environment(\.pocketHoverPreview) private var hoverPreview

    var body: some View {
        VStack(spacing: 4) {
            ShelfThumbnail(url: entry.url, side: PocketLook.thumbnail)
                .opacity(entry.isFailed || entry.state == .pending ? 0.45 : 1)
                .overlay {
                    if entry.state == .pending {
                        ProgressView().controlSize(.small)
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    if entry.isFailed {
                        Image(systemName: "exclamationmark.circle.fill")
                            .font(.system(size: 13))
                            .foregroundStyle(.white, Palette.critical)
                            .offset(x: 4, y: 4)
                    }
                }
            Text(entry.state == .failed(.vanished) ? "Missing" : entry.name)
                .font(.system(size: 10))
                .foregroundStyle(entry.isFailed ? .secondary : .primary)
                .lineLimit(2)
                .truncationMode(.middle)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
        }
        .padding(.vertical, 5)
        .padding(.horizontal, 3)
        .frame(width: PocketLook.cellWidth)
        .background(isSelected ? AnyShapeStyle(Palette.fill(Palette.shelf)) : AnyShapeStyle(.clear),
                    in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay {
            if isLive, entry.state == .held {
                PocketDragArea(
                    model: model, entry: entry.id, isInsidePocket: isInsidePocket,
                    selectionDrag: { model.selection.contains(entry.id) },
                    onHover: { isHovered = $0 }
                ) {
                    model.toggleSelection(entry.id)
                }
            }
        }
        .overlay(alignment: .topTrailing) {
            if PocketLook.showsRemoveBadge(state: entry.state, isHovered: isHovered || hoverPreview == entry.id) {
                TileButton(symbol: ShelfSymbols.remove, label: "Remove \(entry.name) from Pocket") {
                    model.remove(entry.id)
                }
                .offset(x: 6, y: -6)
                .help("Remove from Pocket (the file stays where it is)")
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(entry.name)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// The held count beside (x); dragging it takes everything held (or the selection) out.
private struct PocketCount: View {
    let model: PocketModel
    let isInsidePocket: (NSPoint) -> Bool
    let isLive: Bool

    var body: some View {
        let count = model.selection.isEmpty ? model.entries.filter { $0.state == .held }.count : model.selection.count
        Text(model.selection.isEmpty ? "\(count) held" : "\(count) selected")
            .font(.system(size: 11, weight: .medium).monospacedDigit())
            .foregroundStyle(.secondary)
            .padding(.horizontal, 8)
            .frame(height: 22)
            .background(.fill.quinary, in: Capsule())
            .overlay {
                if isLive {
                    PocketDragArea(model: model, entry: nil, isInsidePocket: isInsidePocket, selectionDrag: { true }) {}
                }
            }
            .help(model.selection.isEmpty ? "Drag all out" : "Drag the selection out")
    }
}

// MARK: - Tiles

private struct PocketTile: View {
    let tile: ShelfModule.DropTile
    /// The held files can go there by a click.
    let canClick: Bool
    let isLive: Bool
    let onClick: () -> Void
    let onDrop: ([ShelfDrop]) -> Bool
    @State private var isTargeted = false

    var body: some View {
        tileButton
            .accessibilityLabel(tile.title)
            .help(canClick ? "Send the held files to \(tile.title)" : "Drop files on \(tile.title)")
    }

    /// Files Tray also takes dragged text and pictures; AirDrop and Convert take files
    /// only, so they do not light up for text.
    @ViewBuilder private var tileButton: some View {
        if tile == .filesTray {
            button.modifier(HoldDrop<ShelfDrop>(isLive: isLive, isTargeted: $isTargeted, onDrop: onDrop))
        } else {
            button.modifier(HoldDrop<URL>(isLive: isLive, isTargeted: $isTargeted) { onDrop($0.map(ShelfDrop.url)) })
        }
    }

    private var button: some View {
        Button(action: onClick) {
            DropTileFace(symbol: tile.symbol, title: PocketLook.title(of: tile), hue: tile.hue, isTargeted: isTargeted)
                .opacity(canClick || isTargeted ? 1 : 0.55)
        }
        .buttonStyle(.plain)
        .disabled(!canClick)
    }
}

// MARK: - Collapsed pill

private struct PocketPill: View {
    let model: PocketModel
    let isLive: Bool
    @State private var isTargeted = false

    var body: some View {
        Button { model.isCollapsed = false } label: {
            HStack(spacing: 6) {
                Image(systemName: PocketLook.badge)
                    .foregroundStyle(Palette.shelf)
                Text("\(model.entries.count)")
                    .font(.system(size: 13, weight: .semibold).monospacedDigit())
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(isTargeted ? AnyShapeStyle(Palette.fill(Palette.shelf)) : AnyShapeStyle(PocketLook.base), in: Capsule())
            .background { Color.clear.glassEffect(.regular, in: Capsule()) }
            .overlay(Capsule().strokeBorder(.white.opacity(0.08), lineWidth: 1))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .overlay { if isLive { PillMoveArea { model.isCollapsed = false } } }
        .modifier(HoldDrop<ShelfDrop>(isLive: isLive, isTargeted: $isTargeted) { model.drop($0) })
        .accessibilityLabel("Pocket, \(model.entries.count) held. Expand")
        .help("Click to expand, drag to move")
    }
}

// MARK: - AppKit glue

/// The grab handle: a press here moves the window (the window server drags it).
private struct PocketGrabHandle: View {
    let isLive: Bool

    var body: some View {
        Capsule()
            .fill(.white.opacity(0.28))
            .frame(width: 36, height: 5)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay { if isLive { WindowGrabArea() } }
            .accessibilityLabel("Move Pocket")
    }
}

private struct WindowGrabArea: NSViewRepresentable {
    final class GrabView: NSView {
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseDown(with event: NSEvent) { window?.performDrag(with: event) }
        override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }
    }

    func makeNSView(context: Context) -> GrabView { GrabView() }
    func updateNSView(_ view: GrabView, context: Context) {}
}

/// A press on a held file: a click selects, a drag starts `PocketDragSource` with the file, or
/// with the selection (all held when none) when `selectionDrag` says so.
private struct PocketDragArea: NSViewRepresentable {
    let model: PocketModel
    let entry: UUID?
    let isInsidePocket: (NSPoint) -> Bool
    let selectionDrag: () -> Bool
    var onHover: (Bool) -> Void = { _ in }
    let onClick: () -> Void

    final class DragView: NSView {
        var start: (NSView, NSEvent) -> Void = { _, _ in }
        var onClick: () -> Void = {}
        var onHover: (Bool) -> Void = { _ in }
        private var down: NSEvent?

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        /// Hover is tracked here: this view covers the item, so SwiftUI's hover may not see it.
        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            trackingAreas.forEach(removeTrackingArea)
            addTrackingArea(NSTrackingArea(
                rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self
            ))
        }

        override func mouseEntered(with event: NSEvent) { onHover(true) }
        override func mouseExited(with event: NSEvent) { onHover(false) }

        override func mouseDown(with event: NSEvent) { down = event }

        override func mouseDragged(with event: NSEvent) {
            guard let down else { return }
            let moved = hypot(event.locationInWindow.x - down.locationInWindow.x,
                              event.locationInWindow.y - down.locationInWindow.y)
            guard moved > 3 else { return }
            self.down = nil
            start(self, event)
        }

        override func mouseUp(with event: NSEvent) {
            if down != nil { onClick() }
            down = nil
        }
    }

    func makeNSView(context: Context) -> DragView {
        let view = DragView()
        updateNSView(view, context: context)
        return view
    }

    func updateNSView(_ view: DragView, context: Context) {
        let model = model, entry = entry, isInsidePocket = isInsidePocket, selectionDrag = selectionDrag
        view.onClick = onClick
        view.onHover = onHover
        view.start = { view, event in
            PocketDragSource.begin(
                in: view, event: event, model: model, entry: selectionDrag() ? nil : entry,
                frame: view.bounds, isInsidePocket: isInsidePocket
            )
        }
    }
}

/// The collapsed pill as the pocket's handle: a drag moves the window with
/// the pointer and lets it come to rest on a screen; a press that barely moves is a click.
private struct PillMoveArea: NSViewRepresentable {
    let onClick: () -> Void

    final class MoveView: NSView {
        var onClick: () -> Void = {}
        private var start: (mouse: CGPoint, frame: CGRect)?
        private var moving = false

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }

        override func mouseDown(with event: NSEvent) {
            guard let window else { return }
            start = (NSEvent.mouseLocation, window.frame)
            moving = false
        }

        override func mouseDragged(with event: NSEvent) {
            guard let start, let window else { return }
            let now = NSEvent.mouseLocation
            if !moving, PocketLayout.isPillClick(from: start.mouse, to: now) { return }
            moving = true
            window.setFrame(PocketLayout.dragged(frame: start.frame, from: start.mouse, to: now),
                            display: true, animate: false)
        }

        override func mouseUp(with event: NSEvent) {
            defer { start = nil; moving = false }
            guard start != nil else { return }
            if moving {
                (window as? PocketWindow)?.settlePill()
            } else {
                onClick()
            }
        }
    }

    func makeNSView(context: Context) -> MoveView {
        let view = MoveView()
        view.onClick = onClick
        return view
    }

    func updateNSView(_ view: MoveView, context: Context) { view.onClick = onClick }
}

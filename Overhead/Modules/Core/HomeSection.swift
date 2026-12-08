import SwiftUI

/// Home: the first section, a row of the modules' widgets with thin dividers. A click on a
/// widget's background opens that module's section; the widget's own controls act in place.
///
/// In edit mode (`PanelController.isEditing`) the widgets wobble (a still outline under Reduce
/// Motion), show an (x) on hover, drag to reorder, and a + after the row lists hidden widgets.
/// Their own controls rest meanwhile. A removed widget's place stays as a dashed empty slot
/// until editing ends; a click on it opens the widgets list to fill it.
struct HomeSection: View {
    struct Item: Identifiable {
        var id: String
        var widget: ModuleWidget
        /// The module's own section, if it has one.
        var section: SectionID?
    }

    /// An empty place in the row while editing, as wide as the widget that left it.
    struct Slot {
        var slot: HomeSlot
        var width: CGFloat
    }

    let items: [Item]
    /// Shown only while editing.
    var slots: [Slot] = []
    /// Nil only where nothing drives the panel (a bare render).
    weak var controller: PanelController?
    /// The widget under the pointer; set by hover (a render may start with one).
    @State var hovered: String?

    @State private var frames: [String: CGRect] = [:]
    @State private var pressing: String?

    static let space = "home"
    static let plusSize: CGFloat = 24

    private var editing: Bool { controller?.isEditing ?? false }

    /// The items in the order a drag shows now.
    private var ordered: [Item] {
        guard let order = controller?.editPreviewWidgets, editing else { return items }
        let byID = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let known = order.compactMap { byID[$0] }
        return known + items.filter { !order.contains($0.id) }
    }

    /// The row as drawn: widgets, and while editing the empty slots in their places.
    private var entries: [HomeLayout.Entry] {
        HomeLayout.row(widgets: ordered.map(\.id), slots: editing ? slots.map(\.slot) : [])
    }

    var body: some View {
        let byID = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let widths = Dictionary(slots.map { ($0.slot, $0.width) }, uniquingKeysWith: { first, _ in first })
        let row = entries
        return Group {
            if row.isEmpty {
                HStack(spacing: 10) {
                    Text("Nothing to show yet")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                    // An empty Home still takes widgets.
                    if editing, let controller {
                        addButton(controller).transition(.scale(scale: 0.6).combined(with: .opacity))
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HStack(spacing: 0) {
                    ForEach(Array(row.enumerated()), id: \.element) { index, entry in
                        if index > 0 {
                            Rectangle()
                                .fill(.white.opacity(0.12))
                                .frame(width: 1)
                                .padding(.vertical, 6)
                                .padding(.horizontal, (HomeLayout.dividerWidth - 1) / 2)
                                .opacity(editing ? 0 : 1)
                        }
                        switch entry {
                        case .widget(let id):
                            if let item = byID[id] { widget(item, phase: index) }
                        case .slot(let slot):
                            if let controller {
                                EmptySlot(width: widths[slot] ?? ModuleHost.fallbackSlotWidth) {
                                    controller.openChooser(for: slot)
                                }
                                .transition(.opacity)
                            }
                        }
                    }
                }
                // On the row itself, so the + follows its end however wide the body is.
                .overlay(alignment: .trailing) {
                    if editing, let controller {
                        addButton(controller)
                            // In the body's side padding, just past the row (an offset: an
                            // overlay's alignment guide was ignored and put the + over the last
                            // widget).
                            .offset(x: Self.plusSize + 5)
                            .transition(.scale(scale: 0.6).combined(with: .opacity))
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .coordinateSpace(.named(Self.space))
                .animation(.spring(response: 0.3, dampingFraction: 0.85), value: row)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: editing)
    }

    private func widget(_ item: Item, phase: Int) -> some View {
        let isDragged = controller?.edit.dragging?.item == .widget(item.id)
        return item.widget.content()
            .frame(width: item.widget.width)
            .frame(maxHeight: .infinity)
            .allowsHitTesting(!editing)
            .background {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(.white.opacity(editing ? 0.04 : 0))
                    .padding(-4)
            }
            .contentShape(Rectangle())
            .modifier(Wobbling(active: editing, phase: phase, cornerRadius: 16))
            .opacity(isDragged ? 0.35 : 1)
            .overlay(alignment: .topTrailing) {
                if editing, hovered == item.id, let controller {
                    RemoveBadge(title: item.widget.title) { controller.removeWidget(item.id) }
                        .offset(x: 8, y: -8)
                        .transition(.scale(scale: 0.5).combined(with: .opacity))
                }
            }
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.space)) } action: { frames[item.id] = $0 }
            .onHover { inside in
                if inside { hovered = item.id } else if hovered == item.id { hovered = nil }
            }
            .onTapGesture {
                if !editing, let section = item.section { controller?.select(section) }
            }
            .simultaneousGesture(drag(item), including: editing ? .all : .subviews)
            .accessibilityActions {
                if let controller {
                    Button("Move Earlier") { controller.moveWidget(item.id, by: -1) }
                    Button("Move Later") { controller.moveWidget(item.id, by: 1) }
                    if editing { Button("Remove \(item.widget.title)") { controller.removeWidget(item.id) } }
                }
            }
    }

    /// While editing: press, move and release feed the edit session; a drag moves the widget.
    private func drag(_ item: Item) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.space))
            .onChanged { value in
                guard let controller else { return }
                if pressing != item.id {
                    pressing = item.id
                    let index = controller.homeWidgets.firstIndex { $0.id == item.id }
                    controller.editPress(.widget(item.id), index: index, at: value.startLocation)
                }
                controller.editMove(to: value.location)
                if controller.edit.dragging != nil {
                    let midpoints = ordered.compactMap { frames[$0.id]?.midX }.sorted()
                    controller.editDragMoved(to: EditSession.targetIndex(for: value.location.x, midpoints: midpoints, first: 0))
                }
            }
            .onEnded { _ in
                pressing = nil
                controller?.editRelease()
            }
    }

    private func addButton(_ controller: PanelController) -> some View {
        Button {
            controller.toggleChooser(.widgets)
        } label: {
            Image(systemName: "plus")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.primary)
                .frame(width: Self.plusSize, height: Self.plusSize)
                .background(Circle().fill(.fill.quaternary))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Add a Widget")
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(NotchRootView.space)) } action: {
            controller.editFootprint[.widgetPlus] = $0
        }
    }
}

/// A removed widget's place while editing: the Shelf drop area's dashed rounded frame
/// in the neutral edit tint, with a + in the middle. A click opens the widgets list to fill it.
private struct EmptySlot: View {
    let width: CGFloat
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        Button(action: action) {
            Image(systemName: "plus")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(.white.opacity(hovered ? 0.08 : 0.04), in: shape)
                .overlay(
                    shape.strokeBorder(.white.opacity(hovered ? 0.6 : 0.35), style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
                )
                .padding(-4)
                .contentShape(shape)
        }
        .buttonStyle(.plain)
        .frame(width: width)
        .frame(maxHeight: .infinity)
        .onHover { hovered = $0 }
        .animation(.easeOut(duration: 0.15), value: hovered)
        .accessibilityLabel("Add a widget here")
    }
}

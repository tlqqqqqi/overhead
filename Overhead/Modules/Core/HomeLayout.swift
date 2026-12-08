import CoreGraphics

/// Which widgets Home shows and how wide the row is. Pure, so it is tested.
enum HomeLayout {
    struct Result: Equatable {
        /// Module ids, left to right.
        var ids: [String]
        /// The body width for the row.
        var width: CGFloat
        /// The row's own width, side padding included, before the smallest body applies.
        var rowWidth: CGFloat = 0
    }

    /// The row's inset from the body's sides (the shell's own content padding).
    static let sidePadding: CGFloat = ShellLook.earRadius + 16
    /// A 1 pt divider with 12 pt of air on each side.
    static let dividerWidth: CGFloat = 25
    /// Home's body height, camera strip included: a wide, low row.
    static let bodyHeight: CGFloat = 170
    /// The widest Home body: widgets past it wait at the end (Settings tags them "No room").
    static let maxWidth: CGFloat = ShellLook.openMaxSize.width

    /// Orders the offered widgets by the home list (those outside it come last, as offered),
    /// and drops from the end what does not fit in `maxWidth`.
    static func place(offers: [(id: String, width: CGFloat)], order: [String], maxWidth: CGFloat) -> Result {
        let rank = Dictionary(order.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        let sorted = offers.enumerated().sorted { a, b in
            let ra = rank[a.element.id] ?? order.count + a.offset
            let rb = rank[b.element.id] ?? order.count + b.offset
            return ra < rb
        }.map(\.element)

        var ids: [String] = []
        var width = 2 * sidePadding
        for offer in sorted {
            let added = offer.width + (ids.isEmpty ? 0 : dividerWidth)
            guard width + added <= maxWidth else { break }
            ids.append(offer.id)
            width += added
        }
        guard !ids.isEmpty else { return Result(ids: [], width: ShellLook.openSize.width, rowWidth: width) }
        return Result(ids: ids, width: max(width, ShellLook.openMinSize.width), rowWidth: width)
    }

    /// A place in Home's row while editing: a widget, or an empty slot a removal left.
    enum Entry: Hashable {
        case widget(String)
        case slot(HomeSlot)
    }

    /// The row as drawn: each slot at its position, the widgets in order around them. A slot
    /// past the widgets goes last.
    static func row(widgets: [String], slots: [HomeSlot]) -> [Entry] {
        var pending = slots.sorted { $0.position < $1.position }[...]
        var rest = widgets[...]
        var entries: [Entry] = []
        while !pending.isEmpty || !rest.isEmpty {
            if let slot = pending.first, slot.position <= entries.count || rest.isEmpty {
                entries.append(.slot(slot))
                pending.removeFirst()
            } else if let id = rest.popFirst() {
                entries.append(.widget(id))
            }
        }
        return entries
    }

    /// The placed widgets with the edit mode's empty slots added: the width grows by each slot
    /// and its divider. Slots never push a widget out: one past `maxWidth` is dropped.
    static func withSlots(
        _ placed: Result, slots: [(slot: HomeSlot, width: CGFloat)], maxWidth: CGFloat
    ) -> (slots: [HomeSlot], width: CGFloat) {
        var count = placed.ids.count
        var width = placed.rowWidth
        var kept: [HomeSlot] = []
        for item in slots.sorted(by: { $0.slot.position < $1.slot.position }) {
            let added = item.width + (count == 0 ? 0 : dividerWidth)
            guard width + added <= maxWidth else { continue }
            kept.append(item.slot)
            width += added
            count += 1
        }
        guard !kept.isEmpty else { return ([], placed.width) }
        return (kept, max(width, ShellLook.openMinSize.width))
    }
}

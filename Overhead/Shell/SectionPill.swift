import SwiftUI

/// The Liquid Glass pill under the open body (DESIGN.md, Section pill): one 15 pt symbol per
/// section; the selected one also shows its name and an accent icon on a glass lens that
/// morphs between tabs. Clicks never take keyboard focus (the panel is never key).
///
/// Edit mode: a long press (`EditSession.longPressDuration`) on
/// any tab starts it and never switches tabs. Tabs other than the pinned Home wobble (a still
/// outline under Reduce Motion), show an (x) on hover and drag to reorder; a + at the end lists
/// the hidden tabs. Every press goes through `PanelController`'s `EditSession`.
struct SectionPill: View {
    let controller: PanelController
    /// The tab under the pointer; set by hover (a render may start with one).
    @State var hovered: SectionID?

    @Namespace private var lens
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Tab frames in the pill's space, for the drop index while dragging.
    @State private var frames: [SectionID: CGRect] = [:]
    @State private var pressing: SectionID?

    static let space = "pill"

    private var selection: SectionSelection { controller.selection }
    private var editing: Bool { controller.isEditing }

    var body: some View {
        GlassEffectContainer(spacing: 8) {
            HStack(spacing: 2) {
                ForEach(Array(controller.editPreviewTabs.enumerated()), id: \.element.id) { offset, section in
                    tab(section, phase: offset)
                }
                if editing {
                    addButton
                        .transition(.scale(scale: 0.6).combined(with: .opacity))
                }
            }
            .padding(3)
        }
        .glassEffect(.clear, in: Capsule())
        .coordinateSpace(.named(Self.space))
        .animation(reduceMotion ? .easeInOut(duration: 0.2) : .spring(response: 0.35, dampingFraction: 1), value: selection.selected)
        .animation(reduceMotion ? .easeInOut(duration: 0.2) : .spring(response: 0.3, dampingFraction: 0.85), value: controller.editPreviewTabs.map(\.id))
        .animation(.easeInOut(duration: 0.2), value: editing)
    }

    private func tab(_ section: ModuleSection, phase: Int) -> some View {
        let isSelected = section.id == selection.selected
        let pinned = section.id == .home
        let isDragged = controller.edit.dragging?.item == .tab(section.id)
        return HStack(spacing: 6) {
            Image(systemName: section.symbol)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(isSelected ? Color.accentColor : (hovered == section.id ? .primary : .secondary))
                .overlay(alignment: .topTrailing) {
                    // The (x) takes the notice badge's corner and hides the badge while it
                    // shows, so it is never drawn under it.
                    if editing, !pinned, hovered == section.id {
                        RemoveBadge(title: section.title) { controller.removeTab(section.id) }
                            .offset(x: RemoveBadge.cornerOffset.width, y: RemoveBadge.cornerOffset.height)
                            .transition(.scale(scale: 0.5).combined(with: .opacity))
                    } else if let badge = section.badge, badge > 0 {
                        Text(badge > 99 ? "99+" : "\(badge)")
                            .font(.system(size: 9, weight: .bold).monospacedDigit())
                            .foregroundStyle(.white)
                            .padding(.horizontal, 3.5)
                            .frame(minWidth: 14, minHeight: 14)
                            .background(Capsule().fill(Color.accentColor))
                            .offset(x: 8, y: -6)
                            .contentTransition(.numericText())
                            .transition(.scale.combined(with: .opacity))
                    }
                }
                .animation(.spring(response: 0.3, dampingFraction: 0.8), value: section.badge)
            if isSelected {
                Text(section.title)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .fixedSize()
            }
        }
        // The panel's own wiggle (Home's widgets use the same modifier), on the tab's content:
        // the glass behind it never rotates, so the tab jiggles instead of bobbing.
        .modifier(Wobbling(active: editing && !pinned, phase: phase, cornerRadius: 15, outlineOutset: CGSize(width: 10, height: 6)))
        .padding(.horizontal, 10)
        .frame(height: 30)
        .contentShape(Capsule())
        // The lens is the selected tab's own glass, so its label renders on top of it;
        // the shared id morphs it from tab to tab.
        .glassEffect(isSelected ? .regular : .identity, in: Capsule())
        .glassEffectID(isSelected ? "lens" : section.id.rawValue, in: lens)
        .opacity(isDragged ? 0.35 : 1)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.space)) } action: { frames[section.id] = $0 }
        .onHover { inside in
            if inside { hovered = section.id } else if hovered == section.id { hovered = nil }
        }
        .gesture(press(section, pinned: pinned))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityLabel(section.badge.map { $0 > 0 ? "\(section.title), \($0)" : section.title } ?? section.title)
        .accessibilityAction { controller.select(section.id) }
        .accessibilityActions {
            if !pinned {
                Button("Move Earlier") { controller.moveTab(section.id, by: -1) }
                Button("Move Later") { controller.moveTab(section.id, by: 1) }
                if editing { Button("Remove \(section.title)") { controller.removeTab(section.id) } }
            }
        }
    }

    /// Press, move and release in the pill's space, fed to the edit session: a click selects,
    /// a long press starts edit mode, a drag while editing moves the tab.
    private func press(_ section: ModuleSection, pinned: Bool) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.space))
            .onChanged { value in
                if pressing != section.id {
                    pressing = section.id
                    let index = controller.sections.firstIndex { $0.id == section.id }
                    controller.editPress(.tab(section.id), index: pinned ? nil : index, at: value.startLocation)
                }
                controller.editMove(to: value.location)
                if controller.edit.dragging != nil {
                    let midpoints = controller.editPreviewTabs.compactMap { frames[$0.id]?.midX }.sorted()
                    controller.editDragMoved(to: EditSession.targetIndex(for: value.location.x, midpoints: midpoints, first: 1))
                }
            }
            .onEnded { _ in
                pressing = nil
                controller.editRelease()
            }
    }

    private var addButton: some View {
        Button {
            controller.toggleChooser(.tabs)
        } label: {
            Image(systemName: "plus")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.primary)
                .frame(width: 30, height: 30)
                .background(Circle().fill(.fill.quaternary))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Add a Tab")
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(NotchRootView.space)) } action: {
            controller.editFootprint[.tabPlus] = $0
        }
    }
}

/// The edit-mode wobble on a tab or widget (`EditWobble`); under Reduce Motion a still 1 pt
/// outline marks edit mode instead. The view's identity never changes, so widget state
/// survives entering and leaving edit mode.
struct Wobbling: ViewModifier {
    let active: Bool
    let phase: Int
    let cornerRadius: CGFloat
    /// How far the Reduce Motion outline reaches past the content: a tab's wiggle is on its
    /// bare icon and label, its outline on the whole 30 pt tab.
    var outlineOutset = CGSize.zero
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.editReduceMotion) private var reduceMotionOverride
    private var reduceMotion: Bool { reduceMotionOverride ?? systemReduceMotion }

    func body(content: Content) -> some View {
        TimelineView(.animation(paused: !active || reduceMotion)) { context in
            let angle = active
                ? EditWobble.angle(at: context.date.timeIntervalSinceReferenceDate, phase: phase, reduceMotion: reduceMotion)
                : 0
            content.rotationEffect(.degrees(angle))
        }
        .overlay {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(.white.opacity(0.28), lineWidth: 1)
                .padding(.horizontal, -outlineOutset.width)
                .padding(.vertical, -outlineOutset.height)
                .opacity(active && reduceMotion ? 1 : 0)
                .allowsHitTesting(false)
        }
    }
}

/// The (x) on a tab or widget in edit mode, as on shelf files: a 16 pt dark circle with a
/// black ring so it reads over anything.
struct RemoveBadge: View {
    /// Places its 16 pt disc over a tab's notice badge (14 pt, offset 8 and -6 from the icon's
    /// top-right corner): the same centre, its 24 pt hit area around it.
    static let cornerOffset = CGSize(width: 13, height: -11)

    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.system(size: 8, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 16, height: 16)
                .background(Circle().fill(Color(white: 0.28)))
                .overlay(Circle().stroke(.black, lineWidth: 1.5))
                .frame(width: 24, height: 24)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Remove \(title)")
    }
}

/// A + list in edit mode, read as a picker: a title, then the tabs or widgets that are off
/// the pill or Home, each with its module's symbol; a click adds one. A widget with no room on
/// Home is listed dimmed with a "No room" tag and a note says what to do, so an add never
/// vanishes. With nothing to add the list says where everything is.
struct EditChooserView: View {
    let kind: EditChooser
    let choices: [EditChoice]
    let pick: (String) -> Void

    static let width: CGFloat = 220
    static let rowHeight: CGFloat = 26
    static let titleHeight: CGFloat = 24
    static let noteHeight: CGFloat = 40
    static let padding: CGFloat = 5

    var title: String { kind == .tabs ? "Add a Tab" : "Add a Widget" }
    var empty: String { kind == .tabs ? "Every tab is in the pill" : "Every widget is on Home" }
    /// Shown when a widget has no room.
    static let fullNote = "Home is full. Remove a widget to make room."

    static func showsNote(_ choices: [EditChoice]) -> Bool { choices.contains { !$0.fits } }

    static func height(for kind: EditChooser, choices: [EditChoice]) -> CGFloat {
        titleHeight + CGFloat(max(choices.count, 1)) * rowHeight + (showsNote(choices) ? noteHeight : 0) + 2 * padding
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 9)
                .frame(height: Self.titleHeight)
            if choices.isEmpty {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.circle")
                        .font(.system(size: 12, weight: .medium))
                        .frame(width: 16)
                    Text(empty).font(.system(size: 13))
                }
                .foregroundStyle(.secondary)
                .padding(.horizontal, 9)
                .frame(height: Self.rowHeight)
            }
            ForEach(choices) { choice in
                ChooserRow(symbol: choice.symbol, title: choice.title, tag: choice.fits ? nil : "No room") { pick(choice.id) }
                    .disabled(!choice.fits)
            }
            if Self.showsNote(choices) {
                Divider().padding(.horizontal, 6).padding(.vertical, 4)
                Text(Self.fullNote)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 9)
                    .frame(height: Self.noteHeight - 9, alignment: .topLeading)
            }
        }
        .padding(Self.padding)
        .frame(width: Self.width, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color(white: 0.16).opacity(0.96)))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.white.opacity(0.15), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.45), radius: 15, y: 10)
    }
}

/// One row of a small in-panel menu: hover fills it with the accent, as a menu does.
struct ChooserRow: View {
    /// An empty name keeps the symbol's place free, as beside a menu's check mark.
    var symbol: String?
    let title: String
    var shortcut: String?
    /// A small grey tag on the right, as on a row that cannot be picked ("No room").
    var tag: String?
    let action: () -> Void
    @State private var hovered = false
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if let symbol {
                    Image(systemName: symbol.isEmpty ? "checkmark" : symbol)
                        .opacity(symbol.isEmpty ? 0 : 1)
                        .font(.system(size: 12, weight: .medium))
                        .frame(width: 16)
                }
                Text(title).font(.system(size: 13))
                Spacer(minLength: 8)
                if let tag {
                    Text(tag).font(.system(size: 11)).foregroundStyle(.tertiary)
                }
                if let shortcut {
                    Text(shortcut)
                        .font(.system(size: 12))
                        .foregroundStyle(hovered ? AnyShapeStyle(.white.opacity(0.8)) : AnyShapeStyle(.tertiary))
                }
            }
            .foregroundStyle(lit ? AnyShapeStyle(.white) : isEnabled ? AnyShapeStyle(.primary) : AnyShapeStyle(.tertiary))
            .padding(.horizontal, 9)
            .frame(height: EditChooserView.rowHeight)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(lit ? Color.accentColor : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
    }

    /// Hover lights an enabled row only.
    private var lit: Bool { hovered && isEnabled }
}

private struct EditReduceMotionKey: EnvironmentKey {
    static let defaultValue: Bool? = nil
}

extension EnvironmentValues {
    /// Overrides the system's Reduce Motion for the edit wobble (the system value is read-only;
    /// renders set this one).
    var editReduceMotion: Bool? {
        get { self[EditReduceMotionKey.self] }
        set { self[EditReduceMotionKey.self] = newValue }
    }
}

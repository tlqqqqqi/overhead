import AppKit
import SwiftUI

/// The Calendar module's small controls, red and white: no system-accent blue.
/// Selection and the one prominent button are calendar red with white text; the rest sit on the
/// `surfaceHover` fill. Hover brightens, press shrinks a little, both on DESIGN.md springs.
enum CalendarMotion {
    /// The selection pill: the pill lens's spring (0.35 / 1.0).
    static func lens(_ reduceMotion: Bool) -> Animation {
        reduceMotion ? .easeInOut(duration: 0.2) : .spring(response: 0.35, dampingFraction: 1.0)
    }

    /// Hover and press: the Lively content spring (0.25 / 1.0).
    static func feedback(_ reduceMotion: Bool) -> Animation {
        reduceMotion ? .easeInOut(duration: 0.2) : .spring(response: 0.25, dampingFraction: 1.0)
    }

    /// Press scale; Reduce Motion keeps the size.
    static func pressScale(_ pressed: Bool, _ reduceMotion: Bool) -> CGFloat {
        pressed && !reduceMotion ? 0.95 : 1
    }
}

// MARK: Segmented control

/// A segmented control whose red selection pill slides between segments. With no selection
/// (a date none of the shortcuts match) the pill fades out and every segment is secondary.
struct SlidingSegments<Value: Hashable>: View {
    let items: [(value: Value, title: String)]
    let selection: Value?
    /// Segments share the width equally (Event / Task); otherwise each fits its title.
    var equalWidths = false
    let select: (Value) -> Void

    @Namespace private var pill
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 0) {
            ForEach(items, id: \.value) { item in
                Button { select(item.value) } label: {
                    Text(item.title)
                        .lineLimit(1)
                        .padding(.horizontal, 10)
                        .frame(maxWidth: equalWidths ? .infinity : nil)
                        .frame(height: 24)
                }
                .buttonStyle(SegmentStyle(selected: item.value == selection, pill: pill))
                .accessibilityAddTraits(item.value == selection ? .isSelected : [])
            }
        }
        .font(.system(size: 12, weight: .semibold))
        .padding(2)
        .background(.fill.quaternary, in: Capsule())
        .animation(CalendarMotion.lens(reduceMotion), value: selection)
    }
}

private struct SegmentStyle: ButtonStyle {
    let selected: Bool
    let pill: Namespace.ID

    func makeBody(configuration: Configuration) -> some View {
        SegmentBody(configuration: configuration, selected: selected, pill: pill)
    }
}

private struct SegmentBody: View {
    let configuration: ButtonStyleConfiguration
    let selected: Bool
    let pill: Namespace.ID
    @State private var hovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        configuration.label
            .foregroundStyle(selected ? AnyShapeStyle(.white) : hovered ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
            .background {
                if selected {
                    Capsule().fill(Palette.calendar)
                        .matchedGeometryEffect(id: "pill", in: pill)
                        .transition(.opacity)
                } else if hovered {
                    Capsule().fill(.fill.tertiary)
                }
            }
            .contentShape(Capsule())
            .brightness(configuration.isPressed ? -0.08 : 0)
            .scaleEffect(CalendarMotion.pressScale(configuration.isPressed, reduceMotion))
            .onHover { hovered = $0 }
            .animation(CalendarMotion.feedback(reduceMotion), value: hovered)
            .animation(CalendarMotion.feedback(reduceMotion), value: configuration.isPressed)
    }
}

// MARK: Buttons

/// A compact capsule button: `primary` is the one red button (dimmed, not hidden, while
/// disabled), `tinted` red text on the red tint, `secondary` the quiet `surfaceHover` capsule,
/// `quiet` a borderless control that only shows its capsule on hover.
struct CalendarButtonStyle: ButtonStyle {
    enum Role { case primary, tinted, secondary, quiet }
    let role: Role

    func makeBody(configuration: Configuration) -> some View {
        CalendarButtonBody(configuration: configuration, role: role)
    }
}

private struct CalendarButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let role: CalendarButtonStyle.Role
    @State private var hovered = false
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var foreground: AnyShapeStyle {
        switch role {
        case .primary: AnyShapeStyle(Color.white.opacity(isEnabled ? 1 : 0.6))
        case .tinted: AnyShapeStyle(Palette.calendar)
        case .secondary, .quiet: isEnabled ? AnyShapeStyle(.primary) : AnyShapeStyle(.tertiary)
        }
    }

    private var fill: AnyShapeStyle {
        switch role {
        case .primary: AnyShapeStyle(Palette.calendar.opacity(isEnabled ? 1 : 0.4))
        case .tinted: AnyShapeStyle(Palette.fill(Palette.calendar))
        case .secondary: hovered && isEnabled ? AnyShapeStyle(.fill.tertiary) : AnyShapeStyle(.fill.quaternary)
        case .quiet: hovered && isEnabled ? AnyShapeStyle(.fill.quaternary) : AnyShapeStyle(.clear)
        }
    }

    var body: some View {
        let active = isEnabled && (role == .primary || role == .tinted)
        configuration.label
            .foregroundStyle(foreground)
            .background(fill, in: Capsule())
            .contentShape(Capsule())
            .brightness(active && hovered ? 0.08 : 0)
            .brightness(configuration.isPressed ? -0.08 : 0)
            .scaleEffect(CalendarMotion.pressScale(configuration.isPressed, reduceMotion))
            .onHover { hovered = $0 }
            .animation(CalendarMotion.feedback(reduceMotion), value: hovered)
            .animation(CalendarMotion.feedback(reduceMotion), value: configuration.isPressed)
    }
}

/// A button's title with its key on the right: "esc" for Cancel, the return symbol for Add.
struct KeyHintLabel: View {
    enum Key { case escape, returnKey }
    let title: String
    let key: Key

    var body: some View {
        HStack(spacing: 6) {
            Text(title).font(.system(size: 13, weight: .semibold))
            Group {
                switch key {
                case .escape: Text("esc").font(.system(size: 10, weight: .semibold, design: .rounded))
                case .returnKey: Image(systemName: "return").font(.system(size: 10, weight: .bold))
                }
            }
            .opacity(0.6)
            .accessibilityHidden(true)
        }
        .lineLimit(1)
        .padding(.horizontal, 14)
        .frame(height: 28)
    }
}

// MARK: Pills around system controls

/// A capsule on the `surfaceHover` fill that brightens on hover: the date field and the
/// duration and calendar menus read as things to click.
private struct HoverPill: ViewModifier {
    @State private var hovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 10)
            .frame(height: 26)
            .background(hovered ? AnyShapeStyle(.fill.tertiary) : AnyShapeStyle(.fill.quaternary), in: Capsule())
            .contentShape(Capsule())
            .onHover { hovered = $0 }
            .animation(CalendarMotion.feedback(reduceMotion), value: hovered)
    }
}

extension View {
    func calendarHoverPill() -> some View { modifier(HoverPill()) }
}

/// The date (and time) as a pill: a calendar symbol and the borderless system date field,
/// edited by typing and the arrow keys as before. A click anywhere on the pill starts editing.
struct DateFieldPill: View {
    @Binding var date: Date
    var showsTime: Bool
    /// The time alone, for a task's time of day.
    var timeOnly = false
    var symbol = "calendar"
    var accessibilityLabel: String

    @State private var handle = DateFieldHandle()

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
            BorderlessDateField(date: $date, showsTime: showsTime, timeOnly: timeOnly, handle: handle)
                .fixedSize()
                .accessibilityLabel(accessibilityLabel)
        }
        .calendarHoverPill()
        .onTapGesture { handle.focus() }
    }
}

@MainActor
final class DateFieldHandle {
    weak var picker: NSDatePicker?

    func focus() {
        guard let picker, let window = picker.window, window.firstResponder !== picker else { return }
        window.makeFirstResponder(picker)
    }
}

/// NSDatePicker in its text-field style without bezel, border, background or focus ring, so
/// the pill around it is the control's only shape.
private struct BorderlessDateField: NSViewRepresentable {
    @Binding var date: Date
    let showsTime: Bool
    let timeOnly: Bool
    let handle: DateFieldHandle

    func makeCoordinator() -> Coordinator { Coordinator(date: $date) }

    func makeNSView(context: Context) -> NSDatePicker {
        let picker = NSDatePicker()
        picker.datePickerStyle = .textField
        picker.datePickerMode = .single
        picker.isBezeled = false
        picker.isBordered = false
        picker.drawsBackground = false
        picker.focusRingType = .none
        picker.font = .systemFont(ofSize: 13)
        picker.textColor = .labelColor
        picker.target = context.coordinator
        picker.action = #selector(Coordinator.changed(_:))
        handle.picker = picker
        return picker
    }

    func updateNSView(_ picker: NSDatePicker, context: Context) {
        context.coordinator.date = $date
        let elements: NSDatePicker.ElementFlags = timeOnly ? [.hourMinute]
            : showsTime ? [.yearMonthDay, .hourMinute] : [.yearMonthDay]
        if picker.datePickerElements != elements { picker.datePickerElements = elements }
        if picker.dateValue != date { picker.dateValue = date }
        handle.picker = picker
    }

    @MainActor
    final class Coordinator: NSObject {
        var date: Binding<Date>
        init(date: Binding<Date>) { self.date = date }

        @objc func changed(_ sender: NSDatePicker) { date.wrappedValue = sender.dateValue }
    }
}

// MARK: Toggle

/// A check toggle in red and white: a red filled check when on, an empty circle when off,
/// in a quiet capsule that shows on hover.
struct CalendarCheckToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            HStack(spacing: 5) {
                Image(systemName: configuration.isOn ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(configuration.isOn ? AnyShapeStyle(Palette.calendar) : AnyShapeStyle(.secondary))
                    .contentTransition(.symbolEffect(.replace))
                configuration.label
            }
            .padding(.horizontal, 8)
            .frame(height: 26)
        }
        .buttonStyle(CalendarButtonStyle(role: .quiet))
        .accessibilityAddTraits(configuration.isOn ? .isSelected : [])
    }
}

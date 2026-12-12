import SwiftUI

// MARK: Draft

enum NewItemKind: Equatable, Sendable {
    case event, task

    /// The day chips this kind offers: tasks may also have no date.
    var chips: [DayChip] { self == .event ? [.today, .tomorrow, .nextWeek] : [.today, .tomorrow, .nextWeek, .noDate] }
}

/// A quick day choice in the New sheet.
enum DayChip: Equatable, Sendable {
    case today, tomorrow, nextWeek, noDate

    var title: String {
        switch self {
        case .today: "Today"
        case .tomorrow: "Tomorrow"
        case .nextWeek: "Next week"
        case .noDate: "No date"
        }
    }

    /// Days after today, nil for No date.
    var offset: Int? {
        switch self {
        case .today: 0
        case .tomorrow: 1
        case .nextWeek: 7
        case .noDate: nil
        }
    }
}

/// An event's length; the end follows from it, so it can never come before the start.
enum EventDuration: Int, CaseIterable, Identifiable, Sendable {
    case minutes15 = 15, minutes30 = 30, minutes45 = 45, hour1 = 60, hour1_5 = 90, hour2 = 120

    var id: Int { rawValue }
    var minutes: Int { rawValue }

    var title: String {
        switch self {
        case .minutes15, .minutes30, .minutes45: "\(rawValue) min"
        case .hour1: "1 h"
        case .hour1_5: "1.5 h"
        case .hour2: "2 h"
        }
    }
}

/// Where new items may go, read when the sheet opens: writable calendars and lists only.
struct NewItemDestinations: Equatable, Sendable {
    var eventAccess: CalendarAccess
    var reminderAccess: CalendarAccess
    var calendars: [CalendarList]
    var lists: [CalendarList]
    var defaultCalendarID: String?
    var defaultListID: String?

    /// Write-only event access cannot list calendars: the store's default takes the event.
    var eventsGoToStoreDefault: Bool { eventAccess == .writeOnly }
}

/// Why Add is disabled.
enum NewItemBlocker: Equatable, Sendable {
    case emptyTitle
    case noWritableCalendar
    case noWritableList
    case noAccess(CalendarEntity)

    /// The line the sheet shows in place of the destination menu; nil for an empty title,
    /// which only disables Add.
    var message: String? {
        switch self {
        case .emptyTitle: nil
        case .noWritableCalendar: "No writable calendar"
        case .noWritableList: "No writable list"
        case .noAccess(.events): "Calendar is not connected"
        case .noAccess(.reminders): "Reminders is not connected"
        }
    }
}

/// The item an edit draft saves into: an event occurrence (repeating ones ask for the span) or
/// a reminder.
enum EditTarget: Equatable, Sendable {
    case event(OccurrenceKey, isRecurring: Bool)
    case task(String)
}

/// What the New sheet edits. It outlives the sheet when the keyboard is lost involuntarily,
/// so the next + (or Edit on the same item) restores it.
struct NewItemDraft: Equatable, Sendable {
    var kind: NewItemKind
    /// nil for a new item; set when the sheet edits an existing one (kind fixed, Save).
    var editing: EditTarget?
    var title = ""
    /// Location or meeting link: an http(s) link is saved as the event's URL, anything else as
    /// its location.
    var location = ""
    var start: Date
    /// Picking a duration drops an edited event's own length.
    var duration: EventDuration = .minutes30 { didSet { ownLength = nil } }
    /// An edited event's length when it is none of the duration choices (or it is all-day).
    private(set) var ownLength: TimeInterval?
    /// Kept from an edited all-day event; new events are never all-day.
    private(set) var isAllDay = false
    /// The edited event's location field as it was filled, and what it stood for: an untouched
    /// field keeps both the event's location and its URL.
    private var original: OriginalLocation?

    private struct OriginalLocation: Equatable, Sendable {
        var text: String
        var location: String?
        var url: URL?
    }
    var calendarID: String?
    /// The task's civil day (its start), nil = No date.
    var taskDay: Date?
    var taskHasTime = false
    /// The task's time of day, used when `taskHasTime`.
    var taskTime: Date
    var listID: String?

    /// A fresh draft: the event starts at the next quarter hour (now when on one) for 30 min;
    /// on a chosen day other than today, at that time on that day. The task is due that day,
    /// without a time.
    init(kind: NewItemKind, now: Date, day: Date?, calendar: Calendar) {
        self.kind = kind
        let floor = calendar.date(from: calendar.dateComponents([.year, .month, .day, .hour, .minute], from: now)) ?? now
        let minute = calendar.component(.minute, from: floor)
        let onQuarter = floor == now && minute % 15 == 0
        let rounded = onQuarter ? floor : calendar.date(byAdding: .minute, value: 15 - minute % 15, to: floor) ?? floor
        let today = calendar.startOfDay(for: now)
        let targetDay = day.map { calendar.startOfDay(for: $0) } ?? today
        start = targetDay == today ? rounded : Self.moving(rounded, to: targetDay, calendar: calendar)
        taskDay = targetDay
        taskTime = rounded
    }

    /// The draft of an existing event: its fields, its own length when no choice matches.
    init(editing event: CalendarEvent) {
        kind = .event
        editing = .event(event.key, isRecurring: event.isRecurring)
        title = event.title
        location = event.url?.absoluteString ?? event.location ?? ""
        original = OriginalLocation(text: location, location: event.location, url: event.url)
        start = event.start
        taskTime = event.start
        isAllDay = event.isAllDay
        calendarID = event.calendarID
        let length = event.end.timeIntervalSince(event.start)
        if !event.isAllDay, let match = EventDuration.allCases.first(where: { TimeInterval($0.minutes * 60) == length }) {
            duration = match
        } else {
            ownLength = max(0, length)
        }
    }

    /// The draft of an existing task: its civil day, its time when it has one, its list.
    init(editing task: CalendarTask, now: Date, calendar: Calendar) {
        kind = .task
        editing = .task(task.id)
        title = task.title
        start = now
        let due = task.due?.date(in: calendar)
        taskDay = due.map { calendar.startOfDay(for: $0) }
        taskHasTime = task.due?.hasTime == true
        taskTime = taskHasTime ? (due ?? now) : now
        listID = task.listID
    }

    var end: Date { start.addingTimeInterval(ownLength ?? TimeInterval(duration.minutes * 60)) }

    /// The duration menu's label: the choice, or an edited event's own length.
    var lengthTitle: String {
        if isAllDay { return "All day" }
        guard let ownLength else { return duration.title }
        let minutes = Int((ownLength / 60).rounded())
        if minutes < 60 { return "\(minutes) min" }
        return minutes % 60 == 0 ? "\(minutes / 60) h" : "\(minutes / 60) h \(minutes % 60) min"
    }

    private static func moving(_ moment: Date, to day: Date, calendar: Calendar) -> Date {
        let time = calendar.dateComponents([.hour, .minute], from: moment)
        return calendar.date(bySettingHour: time.hour ?? 0, minute: time.minute ?? 0, second: 0, of: day) ?? day
    }

    private static func day(_ chip: DayChip, now: Date, calendar: Calendar) -> Date? {
        guard let offset = chip.offset else { return nil }
        return calendar.date(byAdding: .day, value: offset, to: calendar.startOfDay(for: now))
    }

    /// A chip sets the day by calendar arithmetic (DST safe) and keeps the time. Events ignore
    /// No date.
    mutating func apply(_ chip: DayChip, now: Date, calendar: Calendar) {
        let day = Self.day(chip, now: now, calendar: calendar)
        switch kind {
        case .event:
            guard let day else { return }
            start = Self.moving(start, to: day, calendar: calendar)
        case .task:
            taskDay = day
            if day == nil { taskHasTime = false }
        }
    }

    /// The chip matching the draft's day, if any.
    func selectedChip(now: Date, calendar: Calendar) -> DayChip? {
        let day: Date? = kind == .event ? calendar.startOfDay(for: start) : taskDay.map { calendar.startOfDay(for: $0) }
        return kind.chips.first { Self.day($0, now: now, calendar: calendar) == day }
    }

    /// Points the calendar and list at a writable one: a still-writable choice stays, else the
    /// source's default, else the first writable.
    mutating func adopt(_ destinations: NewItemDestinations) {
        calendarID = Self.pick(calendarID, destinations.defaultCalendarID, destinations.calendars)
        listID = Self.pick(listID, destinations.defaultListID, destinations.lists)
    }

    private static func pick(_ current: String?, _ preferred: String?, _ writable: [CalendarList]) -> String? {
        let ids = writable.map(\.id)
        if let current, ids.contains(current) { return current }
        if let preferred, ids.contains(preferred) { return preferred }
        return ids.first
    }

    var trimmedTitle: String { title.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// nil when Add may save.
    func blocker(_ destinations: NewItemDestinations) -> NewItemBlocker? {
        switch kind {
        case .event:
            if destinations.eventsGoToStoreDefault {
                break
            } else if destinations.eventAccess != .full {
                return .noAccess(.events)
            } else if calendarID.map({ id in destinations.calendars.contains { $0.id == id } }) != true {
                return .noWritableCalendar
            }
        case .task:
            if destinations.reminderAccess != .full {
                return .noAccess(.reminders)
            } else if listID.map({ id in destinations.lists.contains { $0.id == id } }) != true {
                return .noWritableList
            }
        }
        return trimmedTitle.isEmpty ? .emptyTitle : nil
    }

    private var link: URL? {
        let text = location.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: text), let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http", url.host() != nil else { return nil }
        return url
    }

    func newEvent() -> NewEvent {
        let text = location.trimmingCharacters(in: .whitespacesAndNewlines)
        if let original, original.text.trimmingCharacters(in: .whitespacesAndNewlines) == text {
            return NewEvent(title: trimmedTitle, start: start, end: end, isAllDay: isAllDay, calendarID: calendarID,
                            location: original.location, url: original.url)
        }
        let url = link
        // The field showed the link of an event that also has a location: a new link or an
        // emptied field changes the link only, never the room behind it.
        if let kept = original?.location, original?.url != nil, url != nil || text.isEmpty {
            return NewEvent(title: trimmedTitle, start: start, end: end, isAllDay: isAllDay, calendarID: calendarID,
                            location: kept, url: url)
        }
        return NewEvent(title: trimmedTitle, start: start, end: end, isAllDay: isAllDay, calendarID: calendarID,
                        location: url == nil && !text.isEmpty ? text : nil, url: url)
    }

    /// A date-only due date floats (no zone); a timed one carries the current zone.
    func newReminder(calendar: Calendar) -> NewReminder {
        var due: DueDate?
        if let taskDay {
            var comps = calendar.dateComponents([.year, .month, .day], from: taskDay)
            if taskHasTime {
                let time = calendar.dateComponents([.hour, .minute], from: taskTime)
                comps.hour = time.hour
                comps.minute = time.minute
                comps.timeZone = calendar.timeZone
            }
            due = DueDate(comps)
        }
        return NewReminder(title: trimmedTitle, due: due, listID: listID)
    }
}

// MARK: Sheet

/// The New sheet over the Calendar section (DESIGN.md: black body, calendar red as accent, no
/// card): red and white controls from CalendarControls.swift around system menus and date fields. Esc in an open menu closes the menu (the system's menu
/// tracking takes it); otherwise Esc cancels. Return adds.
struct NewItemSheet: View {
    let module: CalendarModule
    /// False in render tests: focus needs a window.
    var focusesTitle = true
    @FocusState private var focus: NewItemFocus?

    private var draft: Binding<NewItemDraft> {
        Binding(get: { module.newItemDraft ?? NewItemDraft(kind: .event, now: .now, day: nil, calendar: .current) },
                set: { module.newItemDraft = $0 })
    }

    private var kind: NewItemKind { draft.wrappedValue.kind }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                if module.isEditing {
                    // Editing keeps the item's kind: a title instead of the switch.
                    Text(kind == .event ? "Edit Event" : "Edit Task")
                        .font(.system(size: 15, weight: .semibold))
                        .lineLimit(1)
                        .accessibilityAddTraits(.isHeader)
                } else {
                    SlidingSegments(items: [(NewItemKind.event, "Event"), (.task, "Task")], selection: kind,
                                    equalWidths: true) { draft.wrappedValue.kind = $0 }
                        .frame(width: 136)
                        .accessibilityLabel("Kind")
                }
                Spacer(minLength: 8)
                SlidingSegments(items: kind.chips.map { ($0, $0.title) }, selection: module.selectedNewItemChip) {
                    module.chooseDay($0)
                }
                .fixedSize()
                .accessibilityLabel("Day")
            }
            NewItemField(placeholder: kind == .event ? "Event title" : "Task title", text: draft.title,
                         symbol: nil, focus: $focus, field: .title)
            if kind == .event {
                NewItemField(placeholder: "Location or meeting link", text: draft.location, symbol: "link",
                             focus: $focus, field: .location)
                eventRow
            } else {
                taskRow
            }
            Spacer(minLength: 0)
            if let error = module.newItemError {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Palette.warning)
                    Text(error).foregroundStyle(.secondary).lineLimit(1)
                }
                .font(.system(size: 12))
            }
            if module.saveSpanAsked {
                spanQuestion
            } else {
                buttons
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color.black)
        .onExitCommand { module.cancelNewItem() }
        .onAppear {
            guard focusesTitle else { return }
            // The panel becomes key in this turn; the field takes focus on the next one.
            DispatchQueue.main.async { focus = .title }
        }
    }

    private var saveTitle: String {
        if module.isEditing { return module.writeInFlight ? "Saving" : "Save" }
        return module.writeInFlight ? "Adding" : "Add"
    }

    /// Compact and right-aligned: the quiet Cancel, then the one red button.
    private var buttons: some View {
        HStack(spacing: 8) {
            Spacer(minLength: 0)
            Button { module.cancelNewItem() } label: { KeyHintLabel(title: "Cancel", key: .escape) }
                .buttonStyle(CalendarButtonStyle(role: .secondary))
                .keyboardShortcut(.cancelAction)
            Button { module.addNewItem() } label: { KeyHintLabel(title: saveTitle, key: .returnKey) }
                .buttonStyle(CalendarButtonStyle(role: .primary))
                .disabled(!module.canAddNewItem)
                .keyboardShortcut(.defaultAction)
        }
    }

    /// A repeating event's Save asks here, inline: the panel never shows a system alert.
    private var spanQuestion: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("This is a repeating event. Save the change for:")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                Button { module.cancelSpanChoice() } label: { KeyHintLabel(title: "Cancel", key: .escape) }
                    .buttonStyle(CalendarButtonStyle(role: .secondary))
                    .keyboardShortcut(.cancelAction)
                Button { module.saveEdit(span: .futureEvents) } label: {
                    Text("All Future Events").font(.system(size: 13, weight: .semibold))
                        .padding(.horizontal, 14).frame(height: 28)
                }
                .buttonStyle(CalendarButtonStyle(role: .tinted))
                Button { module.saveEdit(span: .thisEvent) } label: { KeyHintLabel(title: "This Event", key: .returnKey) }
                    .buttonStyle(CalendarButtonStyle(role: .primary))
                    .keyboardShortcut(.defaultAction)
            }
        }
    }

    @ViewBuilder
    private var eventRow: some View {
        HStack(spacing: 8) {
            DateFieldPill(date: draft.start, showsTime: !draft.wrappedValue.isAllDay, accessibilityLabel: "Starts")
            Spacer(minLength: 8)
            if draft.wrappedValue.isAllDay {
                Label("All day", systemImage: "clock").foregroundStyle(.secondary).fixedSize()
            } else {
                durationMenu
            }
            destinationMenu
        }
        .font(.system(size: 13))
        .frame(height: 28)
    }

    private var durationMenu: some View {
        Menu {
            Picker("Duration", selection: draft.duration) {
                ForEach(EventDuration.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            Label(draft.wrappedValue.lengthTitle, systemImage: "clock")
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .calendarHoverPill()
        .accessibilityLabel("Duration")
    }

    @ViewBuilder
    private var taskRow: some View {
        HStack(spacing: 8) {
            if draft.wrappedValue.taskDay != nil {
                DateFieldPill(date: Binding(get: { draft.wrappedValue.taskDay ?? .now },
                                            set: { draft.wrappedValue.taskDay = Calendar.current.startOfDay(for: $0) }),
                              showsTime: false, accessibilityLabel: "Due")
                Toggle("Time", isOn: draft.taskHasTime)
                    .toggleStyle(CalendarCheckToggleStyle())
                    .fixedSize()
                if draft.wrappedValue.taskHasTime {
                    DateFieldPill(date: draft.taskTime, showsTime: true, timeOnly: true, symbol: "clock",
                                  accessibilityLabel: "Time")
                }
            } else {
                Text("No date").foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            destinationMenu
        }
        .font(.system(size: 13))
        .frame(height: 28)
    }

    /// The calendar or list menu: writable ones only, each with its colour dot; or the reason
    /// there is nowhere to add.
    @ViewBuilder
    private var destinationMenu: some View {
        if let destinations = module.newItemDestinations {
            let lists = kind == .event ? destinations.calendars : destinations.lists
            let chosen = kind == .event ? draft.wrappedValue.calendarID : draft.wrappedValue.listID
            if let message = module.newItemBlocker?.message {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.circle").foregroundStyle(Palette.warning)
                    Text(message).foregroundStyle(.secondary)
                }
                .lineLimit(1)
                .fixedSize()
            } else if kind == .event && destinations.eventsGoToStoreDefault {
                Text("Default calendar").foregroundStyle(.secondary).lineLimit(1)
            } else {
                Menu {
                    ForEach(lists) { list in
                        Button {
                            if kind == .event { draft.wrappedValue.calendarID = list.id } else { draft.wrappedValue.listID = list.id }
                        } label: {
                            if list.id == chosen { Label(list.title, systemImage: "checkmark") } else { Text(list.title) }
                        }
                    }
                } label: {
                    Text(lists.first { $0.id == chosen }?.title ?? "").lineLimit(1)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .padding(.leading, 14)
                .overlay(alignment: .leading) {
                    Circle().fill((lists.first { $0.id == chosen }?.color ?? CalendarColor(red: 1, green: 1, blue: 1, alpha: 1)).markColor)
                        .frame(width: 8, height: 8)
                        .allowsHitTesting(false)
                }
                .calendarHoverPill()
                .accessibilityLabel(kind == .event ? "Calendar" : "List")
            }
        } else {
            Text("Calendar").foregroundStyle(.secondary).redacted(reason: .placeholder)
        }
    }
}

/// A one-line text field on the group surface, radius 8; the title field is taller and shows
/// focus with a calendar-red outline.
private enum NewItemFocus: Hashable {
    case title, location
}

private struct NewItemField: View {
    let placeholder: String
    @Binding var text: String
    let symbol: String?
    var focus: FocusState<NewItemFocus?>.Binding
    let field: NewItemFocus

    private var emphasised: Bool { field == .title }
    private var focused: Bool { focus.wrappedValue == field }

    var body: some View {
        HStack(spacing: 8) {
            if let symbol {
                Image(systemName: symbol).font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
            }
            TextField(placeholder, text: $text)
                .textFieldStyle(.plain)
                .font(.system(size: emphasised ? 15 : 13, weight: emphasised ? .semibold : .regular))
                .focused(focus, equals: field)
        }
        .padding(.horizontal, 10)
        .frame(height: emphasised ? 32 : 28)
        .background(.fill.quaternary, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay {
            if focused {
                RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Palette.calendar, lineWidth: 1.5)
            }
        }
    }
}

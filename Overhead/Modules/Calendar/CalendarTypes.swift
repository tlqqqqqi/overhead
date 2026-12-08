import Foundation

/// Calendar events and Reminders tasks are granted separately.
enum CalendarEntity: Sendable, Hashable {
    case events, reminders
}

/// One entity's access, as macOS reports it. `writeOnly` exists only for events.
enum CalendarAccess: Sendable, Equatable {
    case notDetermined, denied, restricted, writeOnly, full

    var canRead: Bool { self == .full }
}

struct CalendarAccessState: Sendable, Equatable {
    var events: CalendarAccess
    var reminders: CalendarAccess

    subscript(entity: CalendarEntity) -> CalendarAccess {
        get { entity == .events ? events : reminders }
        set { if entity == .events { events = newValue } else { reminders = newValue } }
    }
}

/// A calendar's or list's colour as plain components, so snapshots stay Sendable.
struct CalendarColor: Sendable, Hashable {
    var red: Double, green: Double, blue: Double, alpha: Double
}

/// A calendar (events) or a list (reminders). Subscribed, birthday and some shared ones are
/// read-only; nothing is added to them.
struct CalendarList: Sendable, Hashable, Identifiable {
    let id: String
    var title: String
    var color: CalendarColor
    var entity: CalendarEntity
    var isWritable: Bool
}

/// A row's identity: the event plus the occurrence it is. EventKit's `occurrenceDate` stays the
/// same when one occurrence of a series is moved, so the key survives that edit.
struct OccurrenceKey: Sendable, Hashable {
    let eventID: String
    let occurrence: Date
}

struct CalendarEvent: Sendable, Hashable, Identifiable {
    let key: OccurrenceKey
    var title: String
    var start: Date
    var end: Date
    var isAllDay: Bool
    var calendarID: String
    var color: CalendarColor
    var location: String?
    var url: URL?
    var notes: String?
    /// Part of a repeating series (EventKit `hasRecurrenceRules`): an edit or delete asks
    /// "This event / All future events".
    var isRecurring: Bool = false

    var id: OccurrenceKey { key }

    /// An event belongs to every moment range it overlaps; one ending exactly at `from` does
    /// not (an event ending at midnight is not on the next day). A zero-length event belongs
    /// where it starts.
    func overlaps(from: Date, to: Date) -> Bool {
        if start == end { return start >= from && start < to }
        return start < to && end > from
    }
}

/// A reminder's due date as Reminders keeps it: date components, a time only when set, and an
/// optional time zone (nil = floating, read in the current zone).
struct DueDate: Sendable, Hashable {
    /// Year, month, day and, for a timed due date, hour and minute (second when set).
    let components: DateComponents
    let timeZone: TimeZone?

    init?(_ source: DateComponents) {
        guard let year = source.year, let month = source.month, let day = source.day else { return nil }
        var kept = DateComponents(year: year, month: month, day: day)
        if let hour = source.hour {
            kept.hour = hour
            kept.minute = source.minute ?? 0
            kept.second = source.second
        }
        components = kept
        timeZone = source.timeZone
    }

    var hasTime: Bool { components.hour != nil }

    /// The instant of a timed due date, or the start of the civil day of a date-only one, both
    /// in `calendar`'s zone unless the due date carries its own zone.
    func date(in calendar: Calendar) -> Date? {
        var cal = calendar
        if hasTime, let zone = timeZone { cal.timeZone = zone }
        return cal.date(from: components)
    }

    /// Whether the due date falls in [from, to). Date-only due dates compare by civil day:
    /// their day starts inside the range.
    func isDue(from: Date, to: Date, calendar: Calendar) -> Bool {
        guard let date = date(in: calendar) else { return false }
        return date >= from && date < to
    }

    /// Overdue test: a timed due date is before the moment; a date-only one only once its whole
    /// civil day is before the moment's day.
    func isBefore(_ moment: Date, calendar: Calendar) -> Bool {
        guard let date = date(in: calendar) else { return false }
        return hasTime ? date < moment : date < calendar.startOfDay(for: moment)
    }

    /// What EventKit is given on save: it requires the Gregorian calendar on due components.
    var componentsForSaving: DateComponents {
        var saved = components
        saved.calendar = Calendar(identifier: .gregorian)
        saved.timeZone = timeZone
        return saved
    }
}

struct CalendarTask: Sendable, Hashable, Identifiable {
    let id: String
    var title: String
    var due: DueDate?
    var isDone: Bool
    var completedAt: Date?
    var listID: String
    var color: CalendarColor
}

/// A new event, or an event's edited fields (`updateEvent`: nil calendar keeps it where it is;
/// notes are not edited).
struct NewEvent: Sendable, Hashable {
    var title: String
    var start: Date
    var end: Date
    var isAllDay: Bool
    /// nil = the default calendar for new events.
    var calendarID: String?
    var location: String?
    var url: URL?
}

/// A new task, or a task's edited fields (`updateReminder`: nil due clears the date, nil list
/// keeps the task where it is).
struct NewReminder: Sendable, Hashable {
    var title: String
    var due: DueDate?
    /// nil = the default list for new reminders.
    var listID: String?
}

/// How much of a repeating event an edit or delete changes. A single event ignores it.
enum EditSpan: Sendable, Hashable {
    case thisEvent, futureEvents
}

enum CalendarSourceError: Error, Equatable {
    case noAccess(CalendarEntity)
    case notWritable
    case notFound
    case emptyTitle
    case invalidDates
    case saveFailed(String)
}

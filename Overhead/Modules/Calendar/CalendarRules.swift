import Foundation

/// One event occurrence as the rules see it. The adapter maps its own snapshots onto this.
struct AgendaInputEvent: Equatable {
    var id: String
    var title: String
    var start: Date
    var end: Date
    var allDay: Bool
}

/// One reminder as the rules see it. `due` keeps the reminder's own date components:
/// no hour means a date-only task, compared by civil day.
struct AgendaInputTask: Equatable {
    var id: String
    var title: String
    var due: DateComponents?
    var done: Bool

    var hasTime: Bool { due?.hour != nil }
}

struct AgendaRow: Equatable {
    enum Kind: Equatable { case event, task }

    /// Unique per occurrence: event id plus occurrence start, or task id.
    var key: String
    var kind: Kind
    var id: String
    var title: String
    /// Sort and display time; nil for untimed tasks.
    var time: Date?
    var timed: Bool
    var overdue: Bool
}

enum AgendaBuilder {
    /// Start and end of the civil day containing `date`, by calendar arithmetic (DST safe).
    static func bounds(of date: Date, calendar: Calendar) -> (start: Date, end: Date) {
        let start = calendar.startOfDay(for: date)
        let end = calendar.date(byAdding: .day, value: 1, to: start) ?? start.addingTimeInterval(86_400)
        return (start, end)
    }

    static func overlaps(_ event: AgendaInputEvent, dayStart: Date, dayEnd: Date) -> Bool {
        if event.end <= event.start { return event.start >= dayStart && event.start < dayEnd }
        return event.start < dayEnd && event.end > dayStart
    }

    /// Absolute due moment of a timed task, in the task's own time zone when it has one.
    static func dueDate(of task: AgendaInputTask, calendar: Calendar) -> Date? {
        guard var comps = task.due else { return nil }
        var cal = calendar
        if let tz = comps.timeZone { cal.timeZone = tz }
        comps.timeZone = nil
        comps.calendar = nil
        return cal.date(from: comps)
    }

    /// Civil day of a date-only task, as (year, month, day), compared without time zones.
    private static func civilDay(_ c: DateComponents) -> [Int]? {
        guard let y = c.year, let m = c.month, let d = c.day else { return nil }
        return [y, m, d]
    }

    private static func civilDay(of date: Date, calendar: Calendar) -> [Int] {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return [c.year ?? 0, c.month ?? 0, c.day ?? 0]
    }

    private static func before(_ a: [Int], _ b: [Int]) -> Bool { a.lexicographicallyPrecedes(b) }

    static func rows(for day: Date, events: [AgendaInputEvent], tasks: [AgendaInputTask],
                     calendar: Calendar, now: Date) -> [AgendaRow] {
        let (dayStart, dayEnd) = bounds(of: day, calendar: calendar)
        let isToday = calendar.isDate(day, inSameDayAs: now)
        let thisDay = civilDay(of: day, calendar: calendar)
        let today = civilDay(of: now, calendar: calendar)

        // (section, row): 0 carried-over overdue tasks, 1 all-day events, 2 untimed tasks, 3 timed.
        var ranked: [(Int, AgendaRow)] = []

        for e in events where overlaps(e, dayStart: dayStart, dayEnd: dayEnd) {
            let key = "event:\(e.id)@\(e.start.timeIntervalSinceReferenceDate)"
            let row = AgendaRow(key: key, kind: .event, id: e.id, title: e.title,
                                time: e.allDay ? nil : max(e.start, dayStart), timed: !e.allDay,
                                overdue: false)
            ranked.append((e.allDay ? 1 : 3, row))
        }

        for t in tasks where !t.done {
            guard let due = t.due else { continue }
            let key = "task:\(t.id)"
            if t.hasTime, let at = dueDate(of: t, calendar: calendar) {
                if at >= dayStart && at < dayEnd {
                    ranked.append((3, AgendaRow(key: key, kind: .task, id: t.id, title: t.title,
                                                time: at, timed: true, overdue: at < now)))
                } else if isToday && at < dayStart {
                    ranked.append((0, AgendaRow(key: key, kind: .task, id: t.id, title: t.title,
                                                time: at, timed: false, overdue: true)))
                }
            } else if let civil = civilDay(due) {
                if civil == thisDay {
                    ranked.append((2, AgendaRow(key: key, kind: .task, id: t.id, title: t.title,
                                                time: nil, timed: false, overdue: before(civil, today))))
                } else if isToday && before(civil, thisDay) {
                    ranked.append((0, AgendaRow(key: key, kind: .task, id: t.id, title: t.title,
                                                time: nil, timed: false, overdue: true)))
                }
            }
        }

        var seen = Set<String>()
        let unique = ranked.enumerated().filter { seen.insert($0.element.1.key).inserted }
        return unique.sorted { a, b in
            let (ra, rb) = (a.element, b.element)
            if ra.0 != rb.0 { return ra.0 < rb.0 }
            let (ta, tb) = (ra.1.time ?? .distantPast, rb.1.time ?? .distantPast)
            if ra.0 == 3 || ra.0 == 0, ta != tb { return ta < tb }
            if ra.1.kind != rb.1.kind { return ra.1.kind == .event }
            return a.offset < b.offset
        }.map { $0.element.1 }
    }
}

/// Weeks of one month, Monday first. Days of other months are nil (not drawn).
struct MonthGrid: Equatable {
    struct Day: Equatable {
        var date: Date
        var day: Int
        var isToday: Bool
        var hasDot: Bool
    }

    var weeks: [[Day?]]

    init(month: Date, calendar: Calendar, now: Date,
         events: [AgendaInputEvent] = [], tasks: [AgendaInputTask] = []) {
        let first = calendar.date(from: calendar.dateComponents([.year, .month], from: month))
            ?? calendar.startOfDay(for: month)
        let count = calendar.range(of: .day, in: .month, for: first)?.count ?? 0
        let lead = (calendar.component(.weekday, from: first) + 5) % 7 // Monday = 0
        let farPast = Date.distantPast // no carry-over: dots mark a day's own items only

        var cells: [Day?] = Array(repeating: nil, count: lead)
        for offset in 0..<count {
            guard let date = calendar.date(byAdding: .day, value: offset, to: first) else { continue }
            let rows = AgendaBuilder.rows(for: date, events: events, tasks: tasks,
                                          calendar: calendar, now: farPast)
            cells.append(Day(date: date, day: offset + 1,
                             isToday: calendar.isDate(date, inSameDayAs: now),
                             hasDot: !rows.isEmpty))
        }
        while cells.count % 7 != 0 { cells.append(nil) }
        weeks = stride(from: 0, to: cells.count, by: 7).map { Array(cells[$0..<$0 + 7]) }
    }
}

enum MeetingLink {
    private static let exactHosts: Set<String> = [
        "meet.google.com", "teams.microsoft.com", "teams.live.com", "facetime.apple.com",
    ]
    private static let domainHosts = ["zoom.us", "webex.com"]

    static func isMeeting(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https", let host = url.host?.lowercased() else { return false }
        if exactHosts.contains(host) { return true }
        return domainHosts.contains { host == $0 || host.hasSuffix("." + $0) }
    }

    /// First video link: the event URL, then its location, then its notes.
    static func find(url: URL?, location: String?, notes: String?) -> URL? {
        if let url, isMeeting(url) { return url }
        for text in [location, notes] {
            if let found = firstLink(in: text) { return found }
        }
        return nil
    }

    private static func firstLink(in text: String?) -> URL? {
        guard let text, !text.isEmpty,
              let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
        else { return nil }
        let range = NSRange(text.startIndex..., in: text)
        return detector.matches(in: text, range: range).lazy.compactMap(\.url).first(where: isMeeting)
    }
}

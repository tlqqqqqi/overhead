import Foundation

/// One upcoming occurrence as the reminder rules see it. `id` is the occurrence id
/// (`CalendarMapping.id(of:)`); the title is only used for the peek's text, never stored.
struct MeetingEvent: Equatable {
    var id: String
    var title: String
    var start: Date
    var allDay: Bool
}

/// One reminder peek: one meeting, or several that share the moment ("3 meetings now").
struct MeetingPeek: Equatable {
    enum Moment: String {
        /// Ten minutes before the start.
        case soon
        /// At the start.
        case now
    }

    var moment: Moment
    var start: Date
    var eventIDs: [String]
    var text: String

    /// One key per moment and start, so the start can withdraw a still-queued "in 10 min".
    var key: String { Self.key(moment, start: start) }

    static func key(_ moment: Moment, start: Date) -> String {
        "calendar.meeting.\(moment.rawValue).\(Int(start.timeIntervalSince1970))"
    }
}

/// Meeting reminders: two peeks
/// per timed event - `lead` before (ten minutes unless Settings says otherwise) and at the start. Pure: the caller hands in the wall
/// time and the events of a bounded horizon, and schedules a wake at `nextMoment`.
///
/// - A moment peeks only within `lateness` after it: one missed by a clock jump or sleep is
///   skipped, so a start peek comes at most 60 s late and an event first seen under ten minutes
///   away gets only the start peek.
/// - Each (occurrence, moment, start) peeks once; `fired` is what the caller saves to keep that
///   across a relaunch, pruned after a day.
/// - Several meetings at one moment give one peek.
/// - At the start, a still-queued "in 10 min" for that start is withdrawn; an occurrence that is
///   moved or deleted withdraws its queued "in 10 min" and its pending moments go with it.
/// - All-day events never peek.
struct MeetingReminders {
    /// How long before the start the first peek comes, unless Settings says otherwise.
    static let defaultLead: TimeInterval = 600
    var lead: TimeInterval = MeetingReminders.defaultLead
    static let lateness: TimeInterval = 60
    /// How far ahead the caller fetches events; refreshed at least at every day rollover.
    static let horizon: TimeInterval = 86_400
    /// How long a fired record is kept.
    static let memory: TimeInterval = 86_400

    /// Fired moments, by "occurrence|moment|start", with the moment's time (for pruning).
    private(set) var fired: [String: Date]
    private var events: [MeetingEvent] = []
    /// "In 10 min" peeks handed out whose start has not come: they may still wait in the queue.
    private var queuedSoon: [String: (start: Date, ids: [String])] = [:]

    init(fired: [String: Date] = [:]) { self.fired = fired }

    /// Replaces the horizon's events. Returns the keys of queued "in 10 min" peeks to withdraw
    /// because one of their meetings is gone or moved.
    mutating func setEvents(_ new: [MeetingEvent], now: Date) -> [String] {
        events = new.filter { !$0.allDay }
        let starts = Dictionary(events.map { ($0.id, $0.start) }, uniquingKeysWith: { a, _ in a })
        var withdraw: [String] = []
        for (key, queued) in queuedSoon where queued.ids.contains(where: { starts[$0] != queued.start }) {
            withdraw.append(key)
            queuedSoon[key] = nil
        }
        return withdraw.sorted()
    }

    /// The peeks due at `now` (each recorded as fired) and the queued keys to withdraw.
    mutating func due(at now: Date) -> (peeks: [MeetingPeek], withdraw: [String]) {
        var withdraw: [String] = []
        for (key, queued) in queuedSoon where queued.start <= now {
            withdraw.append(key)
            queuedSoon[key] = nil
        }
        var groups: [MeetingPeek.Moment: [Date: [MeetingEvent]]] = [:]
        for event in events {
            for moment in [MeetingPeek.Moment.soon, .now] {
                let at = time(of: moment, start: event.start)
                let record = Self.record(event, moment)
                guard fired[record] == nil, at <= now, now < at + Self.lateness else { continue }
                fired[record] = at
                groups[moment, default: [:]][event.start, default: []].append(event)
            }
        }
        var peeks: [MeetingPeek] = []
        for moment in [MeetingPeek.Moment.soon, .now] {
            for (start, members) in (groups[moment] ?? [:]).sorted(by: { $0.key < $1.key }) {
                let peek = MeetingPeek(moment: moment, start: start, eventIDs: members.map(\.id),
                                       text: text(moment, members))
                peeks.append(peek)
                if moment == .soon { queuedSoon[peek.key] = (start, peek.eventIDs) }
            }
        }
        return (peeks, withdraw.sorted())
    }

    /// The next moment after `now` that has not fired; nil when nothing is ahead.
    func nextMoment(after now: Date) -> Date? {
        var next: Date?
        for event in events {
            for moment in [MeetingPeek.Moment.soon, .now] {
                let at = time(of: moment, start: event.start)
                guard at > now, fired[Self.record(event, moment)] == nil else { continue }
                next = min(next ?? at, at)
            }
        }
        return next
    }

    /// Forgets fired moments older than a day.
    mutating func prune(now: Date) {
        fired = fired.filter { now.timeIntervalSince($0.value) <= Self.memory }
    }

    private func time(of moment: MeetingPeek.Moment, start: Date) -> Date {
        moment == .soon ? start - lead : start
    }

    private static func record(_ event: MeetingEvent, _ moment: MeetingPeek.Moment) -> String {
        "\(event.id)|\(moment.rawValue)|\(Int(event.start.timeIntervalSince1970))"
    }

    private func text(_ moment: MeetingPeek.Moment, _ members: [MeetingEvent]) -> String {
        let when = moment == .soon ? "in \(Int((lead / 60).rounded())) min" : "now"
        guard members.count == 1 else { return "\(members.count) meetings \(when)" }
        let title = members[0].title.trimmingCharacters(in: .whitespacesAndNewlines)
        return "\(title.isEmpty ? "Meeting" : title) \(when)"
    }
}

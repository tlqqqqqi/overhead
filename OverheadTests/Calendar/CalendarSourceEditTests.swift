import EventKit
import Foundation
import Testing
@testable import Overhead

/// Edit and delete through the real adapter on the fake store.

private func berlin() -> Calendar {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = TimeZone(identifier: "Europe/Berlin")!
    return c
}

private func at(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 0, _ min: Int = 0) -> Date {
    berlin().date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: min))!
}

private let blue = CalendarColor(red: 0, green: 0, blue: 1, alpha: 1)

private func event(_ id: String, _ start: Date, calendar: String = "home", recurring: Bool = false) -> CalendarEvent {
    CalendarEvent(key: OccurrenceKey(eventID: id, occurrence: start), title: id, start: start, end: start + 3600,
                  isAllDay: false, calendarID: calendar, color: blue, location: nil, url: nil, notes: nil,
                  isRecurring: recurring)
}

private func task(_ id: String, list: String = "todo", due: DueDate? = nil, done: Bool = false) -> CalendarTask {
    CalendarTask(id: id, title: id, due: due, isDone: done, completedAt: nil, listID: list, color: blue)
}

private func list(_ id: String, writable: Bool, _ entity: CalendarEntity) -> CalendarList {
    CalendarList(id: id, title: id, color: blue, entity: entity, isWritable: writable)
}

private func changes(_ title: String = "Standup", calendar: String? = nil, start: Date = at(2026, 12, 8, 10)) -> NewEvent {
    NewEvent(title: title, start: start, end: start + 1800, isAllDay: false, calendarID: calendar,
             location: "Room 2", url: nil)
}

/// Two occurrences of one repeating event, a plain one, and one in a read-only calendar.
private func store(_ body: (inout FakeEventStore.State) -> Void = { _ in }) -> FakeEventStore {
    var s = FakeEventStore.State()
    s.status = [.events: .full, .reminders: .full]
    s.containers[.events] = [list("home", writable: true, .events), list("work", writable: true, .events),
                             list("holidays", writable: false, .events)]
    s.containers[.reminders] = [list("todo", writable: true, .reminders), list("shopping", writable: true, .reminders),
                                list("shared", writable: false, .reminders)]
    s.events = [event("standup", at(2026, 12, 7, 9), recurring: true),
                event("standup", at(2026, 12, 8, 9), recurring: true),
                event("lunch", at(2026, 12, 7, 12)),
                event("christmas", at(2026, 12, 25), calendar: "holidays")]
    s.incomplete = [task("milk", due: DueDate(DateComponents(year: 2026, month: 12, day: 7, hour: 9, minute: 0))),
                    task("locked", list: "shared")]
    s.completed = [task("done", done: true)]
    body(&s)
    return FakeEventStore(s)
}

private func source(_ backend: FakeEventStore) -> EventKitCalendarSource {
    EventKitCalendarSource(backend: backend, calendar: berlin())
}

private let secondStandup = OccurrenceKey(eventID: "standup", occurrence: at(2026, 12, 8, 9))

// MARK: - One-item snapshots

struct CalendarSourceSnapshotTests {
    @Test func anOccurrenceIsReadByItsKeyNotItsFirstOccurrence() async throws {
        let s = source(store())
        let found = try await s.event(secondStandup)
        #expect(found?.start == at(2026, 12, 8, 9))
        #expect(found?.isRecurring == true)
        #expect(try await s.event(OccurrenceKey(eventID: "standup", occurrence: at(2026, 12, 9, 9))) == nil)
    }

    @Test func aReminderIsReadByItsID() async throws {
        let s = source(store())
        #expect(try await s.reminder("milk")?.due?.hasTime == true)
        #expect(try await s.reminder("done")?.isDone == true)
        #expect(try await s.reminder("nope") == nil)
    }

    @Test func snapshotsNeedFullAccessToTheirEntity() async {
        let backend = store { $0.status = [.events: .writeOnly, .reminders: .denied] }
        let s = source(backend)
        await #expect(throws: CalendarSourceError.noAccess(.events)) { try await s.event(secondStandup) }
        await #expect(throws: CalendarSourceError.noAccess(.reminders)) { try await s.reminder("milk") }
    }
}

// MARK: - Events

struct CalendarSourceEventEditTests {
    @Test func anUpdatePassesTheSpanAndTargetsTheExactOccurrence() async throws {
        let backend = store()
        let s = source(backend)
        try await s.updateEvent(secondStandup, changes("  Standup moved  "), span: .thisEvent)
        try await s.updateEvent(secondStandup, changes(), span: .futureEvents)
        let updates = backend.read { $0.edits.updatedEvents }
        #expect(updates.map(\.key) == [secondStandup, secondStandup])
        #expect(updates.map(\.span) == [.thisEvent, .futureEvents])
        #expect(updates.first?.changes.title == "Standup moved")
        // No calendar in the changes keeps the event where it is.
        #expect(updates.allSatisfy { $0.calendarID == "home" })
    }

    @Test func anUpdateMayMoveTheEventToAnotherWritableCalendar() async throws {
        let backend = store()
        try await source(backend).updateEvent(secondStandup, changes(calendar: "work"), span: .thisEvent)
        #expect(backend.read { $0.edits.updatedEvents.first?.calendarID } == "work")
        #expect(try await source(backend).event(secondStandup)?.calendarID == "work")
    }

    @Test func aReadOnlyDestinationOrSourceCalendarIsRefused() async {
        let backend = store()
        let s = source(backend)
        await #expect(throws: CalendarSourceError.notWritable) {
            try await s.updateEvent(secondStandup, changes(calendar: "holidays"), span: .thisEvent)
        }
        let christmas = OccurrenceKey(eventID: "christmas", occurrence: at(2026, 12, 25))
        await #expect(throws: CalendarSourceError.notWritable) {
            try await s.updateEvent(christmas, changes(calendar: "home"), span: .thisEvent)
        }
        await #expect(throws: CalendarSourceError.notWritable) { try await s.deleteEvent(christmas, span: .thisEvent) }
        #expect(backend.read { $0.edits.updatedEvents.isEmpty && $0.edits.deletedEvents.isEmpty })
    }

    @Test func anUpdateIsCheckedLikeANewEvent() async {
        let backend = store()
        let s = source(backend)
        await #expect(throws: CalendarSourceError.emptyTitle) {
            try await s.updateEvent(secondStandup, changes("   "), span: .thisEvent)
        }
        var backwards = changes()
        backwards.end = backwards.start - 60
        await #expect(throws: CalendarSourceError.invalidDates) {
            try await s.updateEvent(secondStandup, backwards, span: .thisEvent)
        }
        #expect(backend.read { $0.edits.updatedEvents.isEmpty })
    }

    @Test func aDeletePassesTheSpanAndRemovesThatOccurrenceOnly() async throws {
        let backend = store()
        let s = source(backend)
        try await s.deleteEvent(secondStandup, span: .futureEvents)
        let deletes = backend.read { $0.edits.deletedEvents }
        #expect(deletes.map(\.key) == [secondStandup])
        #expect(deletes.map(\.span) == [.futureEvents])
        #expect(try await s.event(secondStandup) == nil)
        #expect(try await s.event(OccurrenceKey(eventID: "standup", occurrence: at(2026, 12, 7, 9))) != nil)
    }

    @Test func anUnknownOccurrenceIsNotFound() async {
        let s = source(store())
        let gone = OccurrenceKey(eventID: "nope", occurrence: at(2026, 12, 7, 9))
        await #expect(throws: CalendarSourceError.notFound) { try await s.deleteEvent(gone, span: .thisEvent) }
        await #expect(throws: CalendarSourceError.notFound) { try await s.updateEvent(gone, changes(), span: .thisEvent) }
    }

    @Test func eventEditsNeedFullEventAccess() async {
        let backend = store { $0.status[.events] = .writeOnly }
        let s = source(backend)
        await #expect(throws: CalendarSourceError.noAccess(.events)) {
            try await s.updateEvent(secondStandup, changes(), span: .thisEvent)
        }
        await #expect(throws: CalendarSourceError.noAccess(.events)) { try await s.deleteEvent(secondStandup, span: .thisEvent) }
        #expect(backend.read { $0.edits.updatedEvents.isEmpty && $0.edits.deletedEvents.isEmpty })
    }

    @Test func aStoreFailureComesBackAsACalendarSourceError() async {
        let backend = store { $0.edits.failure = .saveFailed("locked") }
        await #expect(throws: CalendarSourceError.saveFailed("locked")) {
            try await source(backend).deleteEvent(secondStandup, span: .thisEvent)
        }
    }
}

// MARK: - Reminders

struct CalendarSourceReminderEditTests {
    @Test func anUpdateTrimsTheTitleAndCanClearTheDueDate() async throws {
        let backend = store()
        let s = source(backend)
        try await s.updateReminder("milk", NewReminder(title: "  Oat milk ", due: nil, listID: nil))
        let update = backend.read { $0.edits.updatedReminders.first }
        #expect(update?.id == "milk")
        #expect(update?.changes.title == "Oat milk")
        #expect(update?.changes.due == nil)
        #expect(update?.listID == "todo")
        #expect(try await s.reminder("milk")?.due == nil)
    }

    @Test func anUpdateMayMoveToAnotherWritableListButNotAReadOnlyOne() async throws {
        let backend = store()
        let s = source(backend)
        try await s.updateReminder("milk", NewReminder(title: "Milk", due: nil, listID: "shopping"))
        #expect(backend.read { $0.edits.updatedReminders.first?.listID } == "shopping")
        await #expect(throws: CalendarSourceError.notWritable) {
            try await s.updateReminder("milk", NewReminder(title: "Milk", due: nil, listID: "shared"))
        }
        await #expect(throws: CalendarSourceError.notWritable) {
            try await s.updateReminder("locked", NewReminder(title: "x", due: nil, listID: "todo"))
        }
        await #expect(throws: CalendarSourceError.notWritable) { try await s.deleteReminder("locked") }
        await #expect(throws: CalendarSourceError.emptyTitle) {
            try await s.updateReminder("milk", NewReminder(title: " ", due: nil, listID: nil))
        }
    }

    @Test func aDeleteRemovesTheTaskAndAnUnknownIDIsNotFound() async throws {
        let backend = store()
        let s = source(backend)
        try await s.deleteReminder("done")
        #expect(backend.read { $0.edits.deletedReminders } == ["done"])
        #expect(try await s.reminder("done") == nil)
        await #expect(throws: CalendarSourceError.notFound) { try await s.deleteReminder("done") }
        await #expect(throws: CalendarSourceError.notFound) {
            try await s.updateReminder("nope", NewReminder(title: "x", due: nil, listID: nil))
        }
    }

    @Test func reminderEditsNeedFullReminderAccess() async {
        let backend = store { $0.status[.reminders] = .denied }
        let s = source(backend)
        await #expect(throws: CalendarSourceError.noAccess(.reminders)) {
            try await s.updateReminder("milk", NewReminder(title: "x", due: nil, listID: nil))
        }
        await #expect(throws: CalendarSourceError.noAccess(.reminders)) { try await s.deleteReminder("milk") }
        #expect(backend.read { $0.edits.updatedReminders.isEmpty && $0.edits.deletedReminders.isEmpty })
    }
}

// MARK: - EventKit side

struct EventKitBackendEditTests {
    @Test func spansMapToEventKitSpans() {
        #expect(EKSpan(EditSpan.thisEvent) == .thisEvent)
        #expect(EKSpan(EditSpan.futureEvents) == .futureEvents)
    }

    @Test func theOccurrenceIsPickedByIdentifierAndOccurrenceDate() {
        typealias Item = (id: String?, occurrence: Date?, tag: String)
        let items: [Item] = [("standup", at(2026, 12, 7, 9), "first"), ("other", at(2026, 12, 8, 9), "other"),
                             ("standup", at(2026, 12, 8, 9), "second"), ("standup", nil, "broken")]
        let picked = EventKitBackend.occurrence(secondStandup, in: items, id: \.id, occurrence: \.occurrence)
        #expect(picked?.tag == "second")
        let missing = OccurrenceKey(eventID: "standup", occurrence: at(2026, 12, 9, 9))
        #expect(EventKitBackend.occurrence(missing, in: items, id: \.id, occurrence: \.occurrence) == nil)
    }

    @Test func theOccurrenceDateMatchesWithinASecondAndTheClosestWins() {
        typealias Item = (id: String?, occurrence: Date?, tag: String)
        let base = at(2026, 12, 8, 9)
        let key = OccurrenceKey(eventID: "standup", occurrence: base)
        let near: [Item] = [("standup", base + 0.4, "near")]
        #expect(EventKitBackend.occurrence(key, in: near, id: \.id, occurrence: \.occurrence)?.tag == "near")
        let far: [Item] = [("standup", base + 2, "far")]
        #expect(EventKitBackend.occurrence(key, in: far, id: \.id, occurrence: \.occurrence) == nil)
        let two: [Item] = [("standup", base + 0.8, "farther"), ("standup", base - 0.3, "closer"), ("other", base, "other")]
        #expect(EventKitBackend.occurrence(key, in: two, id: \.id, occurrence: \.occurrence)?.tag == "closer")
    }

    @Test func theLookupWindowContainsAnOccurrenceMovedWithinItsWeek() {
        let window = EventKitBackend.occurrenceWindow(around: at(2026, 12, 8, 9))
        #expect(window.start <= at(2026, 12, 2) && window.end >= at(2026, 12, 15))
    }

    @Test func aRepeatingEventIsSnapshottedAsRecurring() throws {
        let store = EKEventStore()
        let single = EKEvent(eventStore: store)
        single.title = "once"
        single.startDate = at(2026, 12, 7, 9)
        single.endDate = at(2026, 12, 7, 10)
        let weekly = EKEvent(eventStore: store)
        weekly.title = "weekly"
        weekly.startDate = at(2026, 12, 7, 9)
        weekly.endDate = at(2026, 12, 7, 10)
        weekly.addRecurrenceRule(EKRecurrenceRule(recurrenceWith: .weekly, interval: 1, end: nil))
        #expect(try #require(EventKitBackend.snapshot(single)).isRecurring == false)
        #expect(try #require(EventKitBackend.snapshot(weekly)).isRecurring == true)
    }
}

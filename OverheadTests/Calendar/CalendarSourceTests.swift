import EventKit
import Foundation
import Security
import Testing
@testable import Overhead

/// A Gregorian calendar pinned to one zone so civil days do not depend on the test Mac.
private func berlin() -> Calendar {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = TimeZone(identifier: "Europe/Berlin")!
    return c
}

private func at(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 0, _ min: Int = 0, in cal: Calendar = berlin()) -> Date {
    cal.date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: min))!
}

private func task(_ id: String, due: DueDate?, done: Bool = false) -> CalendarTask {
    CalendarTask(id: id, title: id, due: due, isDone: done, completedAt: nil, listID: "list",
                 color: CalendarColor(red: 1, green: 0, blue: 0, alpha: 1))
}

private func dateOnly(_ y: Int, _ m: Int, _ d: Int) -> DueDate {
    DueDate(DateComponents(year: y, month: m, day: d))!
}

private func timed(_ y: Int, _ m: Int, _ d: Int, _ h: Int, _ min: Int, zone: String? = nil) -> DueDate {
    var c = DateComponents(year: y, month: m, day: d, hour: h, minute: min)
    c.timeZone = zone.flatMap(TimeZone.init(identifier:))
    return DueDate(c)!
}

private func event(_ id: String, _ start: Date, _ end: Date, allDay: Bool = false) -> CalendarEvent {
    CalendarEvent(key: OccurrenceKey(eventID: id, occurrence: start), title: id, start: start, end: end,
                  isAllDay: allDay, calendarID: "cal", color: CalendarColor(red: 0, green: 0, blue: 1, alpha: 1),
                  location: nil, url: nil, notes: nil)
}

private func list(_ id: String, writable: Bool, _ entity: CalendarEntity = .events) -> CalendarList {
    CalendarList(id: id, title: id, color: CalendarColor(red: 0, green: 1, blue: 0, alpha: 1),
                 entity: entity, isWritable: writable)
}

private func fullStore(_ body: (inout FakeEventStore.State) -> Void = { _ in }) -> FakeEventStore {
    var s = FakeEventStore.State()
    s.status = [.events: .full, .reminders: .full]
    body(&s)
    return FakeEventStore(s)
}

// MARK: - Access

struct CalendarAccessMappingTests {
    @Test func everyEventKitStatusMapsToItsOwnState() {
        #expect(CalendarAccess(EKAuthorizationStatus.notDetermined) == .notDetermined)
        #expect(CalendarAccess(EKAuthorizationStatus.denied) == .denied)
        #expect(CalendarAccess(EKAuthorizationStatus.restricted) == .restricted)
        #expect(CalendarAccess(EKAuthorizationStatus.writeOnly) == .writeOnly)
        #expect(CalendarAccess(EKAuthorizationStatus.fullAccess) == .full)
    }

    @Test func eventsAndRemindersAreReportedSeparately() async {
        let store = fullStore { $0.status = [.events: .writeOnly, .reminders: .denied] }
        let source = EventKitCalendarSource(backend: store, calendar: berlin())
        let state = await source.authorization()
        #expect(state.events == .writeOnly)
        #expect(state.reminders == .denied)
    }

    @Test func aGrantResetsTheStoreOnceAndReportsFull() async {
        let store = FakeEventStore()
        let source = EventKitCalendarSource(backend: store, calendar: berlin())
        let result = await source.requestAccess(.reminders)
        #expect(result == .full)
        #expect(store.read { $0.requests } == [.reminders])
        #expect(store.read { $0.resets } == 1)
        #expect(await source.authorization().events == .notDetermined)
    }

    @Test func aRefusalLeavesTheStoreAloneAndReportsDenied() async {
        let store = FakeEventStore()
        store.update { $0.grants[.events] = false }
        let source = EventKitCalendarSource(backend: store, calendar: berlin())
        #expect(await source.requestAccess(.events) == .denied)
        #expect(store.read { $0.resets } == 0)
    }

    @Test func aDecidedEntityIsNotAskedAgain() async {
        let store = FakeEventStore()
        store.update { $0.status = [.events: .denied, .reminders: .full] }
        let source = EventKitCalendarSource(backend: store, calendar: berlin())
        #expect(await source.requestAccess(.events) == .denied)
        #expect(await source.requestAccess(.reminders) == .full)
        #expect(store.read { $0.requests }.isEmpty)
    }

    @Test func writeOnlyEventsAskForFullAccess() async {
        let store = FakeEventStore()
        store.update { $0.status[.events] = .writeOnly }
        let source = EventKitCalendarSource(backend: store, calendar: berlin())
        #expect(await source.requestAccess(.events) == .full)
        #expect(store.read { $0.resets } == 1)
    }

    @Test func readsWithoutFullAccessThrowAndNeverTouchTheStore() async {
        let store = fullStore { $0.status = [.events: .writeOnly, .reminders: .denied] }
        let source = EventKitCalendarSource(backend: store, calendar: berlin())
        await #expect(throws: CalendarSourceError.noAccess(.events)) {
            try await source.events(from: at(2026, 12, 5), to: at(2026, 12, 6))
        }
        await #expect(throws: CalendarSourceError.noAccess(.reminders)) {
            try await source.undatedReminders()
        }
        #expect(store.read { $0.eventRanges.isEmpty && $0.reminderQueries.isEmpty })
        #expect(await source.calendars().isEmpty)
        #expect(await source.lists().isEmpty)
    }
}

// MARK: - Events

struct CalendarSourceEventTests {
    @Test func aDayGetsEveryEventThatOverlapsItButNotOneEndingAtItsMidnight() async throws {
        let day = (at(2026, 12, 5), at(2026, 12, 6))
        let store = fullStore {
            $0.events = [
                event("yesterday-to-midnight", at(2026, 12, 4, 20), at(2026, 12, 5)),
                event("multi-day", at(2026, 12, 3, 9), at(2026, 12, 7, 9)),
                event("late", at(2026, 12, 5, 22), at(2026, 12, 6, 1)),
                event("instant", at(2026, 12, 5, 10), at(2026, 12, 5, 10)),
                event("tomorrow", at(2026, 12, 6), at(2026, 12, 6, 1)),
            ]
        }
        let source = EventKitCalendarSource(backend: store, calendar: berlin())
        let ids = try await source.events(from: day.0, to: day.1).map(\.key.eventID)
        #expect(ids == ["multi-day", "instant", "late"])
    }

    @Test func aRangeLongerThanFourYearsIsFetchedInPieces() async throws {
        let store = fullStore()
        let source = EventKitCalendarSource(backend: store, calendar: berlin())
        _ = try await source.events(from: at(2020, 1, 1), to: at(2030, 1, 1))
        let ranges = store.read { $0.eventRanges }
        #expect(ranges.count == 3)
        #expect(ranges.allSatisfy { $0.duration <= 4 * 365 * 86_400 })
        #expect(ranges.first?.start == at(2020, 1, 1))
        #expect(ranges.last?.end == at(2030, 1, 1))
    }

    @Test func anOccurrenceKeyIsTheEventPlusItsOccurrence() {
        let a = OccurrenceKey(eventID: "standup", occurrence: at(2026, 12, 5, 9))
        let b = OccurrenceKey(eventID: "standup", occurrence: at(2026, 12, 6, 9))
        #expect(a != b)
        #expect(a == OccurrenceKey(eventID: "standup", occurrence: at(2026, 12, 5, 9)))
    }
}

// MARK: - Reminder dates

struct DueDateTests {
    @Test func dateOnlyAndTimedDueDatesKeepTheirComponentsAndZone() {
        let day = dateOnly(2026, 12, 5)
        #expect(day.hasTime == false)
        #expect(day.timeZone == nil)
        #expect(day.components.day == 5)
        let tokyo = timed(2026, 12, 5, 9, 30, zone: "Asia/Tokyo")
        #expect(tokyo.hasTime)
        #expect(tokyo.timeZone?.identifier == "Asia/Tokyo")
        #expect(tokyo.components.hour == 9 && tokyo.components.minute == 30)
    }

    @Test func componentsWithoutADayAreNotADueDate() {
        #expect(DueDate(DateComponents(hour: 9)) == nil)
    }

    @Test func aZonedTimeIsThatInstantAndAFloatingTimeIsLocal() {
        let cal = berlin()
        // 09:30 in Tokyo is 01:30 in Berlin in December.
        #expect(timed(2026, 12, 5, 9, 30, zone: "Asia/Tokyo").date(in: cal) == at(2026, 12, 5, 1, 30))
        #expect(timed(2026, 12, 5, 9, 30).date(in: cal) == at(2026, 12, 5, 9, 30))
    }

    @Test func aDateOnlyDueDateBelongsToItsCivilDay() {
        let cal = berlin()
        let due = dateOnly(2026, 12, 5)
        #expect(due.isDue(from: at(2026, 12, 5), to: at(2026, 12, 6), calendar: cal))
        #expect(!due.isDue(from: at(2026, 12, 6), to: at(2026, 12, 7), calendar: cal))
        #expect(!due.isDue(from: at(2026, 12, 4), to: at(2026, 12, 5), calendar: cal))
    }

    @Test func dateOnlyIsOverdueOnlyFromTheNextDayTimedFromItsMinute() {
        let cal = berlin()
        let laterToday = at(2026, 12, 5, 23, 59)
        #expect(!dateOnly(2026, 12, 5).isBefore(laterToday, calendar: cal))
        #expect(dateOnly(2026, 12, 4).isBefore(laterToday, calendar: cal))
        #expect(timed(2026, 12, 5, 9, 0).isBefore(at(2026, 12, 5, 9, 1), calendar: cal))
        #expect(!timed(2026, 12, 5, 9, 0).isBefore(at(2026, 12, 5, 9, 0), calendar: cal))
    }

    @Test func componentsForSavingUseTheGregorianCalendarAndKeepTheZone() {
        let saved = timed(2026, 12, 5, 9, 30, zone: "Asia/Tokyo").componentsForSaving
        #expect(saved.calendar?.identifier == .gregorian)
        #expect(saved.timeZone?.identifier == "Asia/Tokyo")
        #expect(dateOnly(2026, 12, 5).componentsForSaving.hour == nil)
    }
}

// MARK: - Reminder queries

struct CalendarSourceReminderTests {
    private let day = (at(2026, 12, 5), at(2026, 12, 6))

    @Test func aDayListsItsDueTasksDoneOrNotAndNothingElse() async throws {
        let store = fullStore {
            $0.incomplete = [task("today", due: dateOnly(2026, 12, 5)), task("tomorrow", due: dateOnly(2026, 12, 6)),
                             task("undated", due: nil), task("timed", due: timed(2026, 12, 5, 18, 0))]
            $0.completed = [task("done-today", due: dateOnly(2026, 12, 5), done: true),
                            task("done-last-week", due: dateOnly(2026, 11, 28), done: true)]
        }
        let source = EventKitCalendarSource(backend: store, calendar: berlin())
        let ids = Set(try await source.reminders(dueFrom: day.0, to: day.1).map(\.id))
        #expect(ids == ["today", "timed", "done-today"])
    }

    @Test func theDayQueryIsWidenedSoZonedAndDateOnlyDueDatesAreNotLost() async throws {
        let store = fullStore()
        let source = EventKitCalendarSource(backend: store, calendar: berlin())
        _ = try await source.reminders(dueFrom: day.0, to: day.1)
        let queries = store.read { $0.reminderQueries }
        guard case let .incomplete(from?, to?) = queries.first(where: { if case .incomplete = $0 { true } else { false } })
        else { Issue.record("no bounded incomplete query"); return }
        #expect(from < day.0 && to > day.1)
    }

    @Test func overdueIsUnfinishedAndDatedBeforeTheMoment() async throws {
        let now = at(2026, 12, 5, 12)
        let store = fullStore {
            $0.incomplete = [task("yesterday", due: dateOnly(2026, 12, 4)), task("today", due: dateOnly(2026, 12, 5)),
                             task("this-morning", due: timed(2026, 12, 5, 9, 0)), task("undated", due: nil)]
        }
        let source = EventKitCalendarSource(backend: store, calendar: berlin())
        let ids = Set(try await source.incompleteReminders(dueBefore: now).map(\.id))
        #expect(ids == ["yesterday", "this-morning"])
    }

    @Test func undatedListsOnlyUnfinishedTasksWithoutADueDate() async throws {
        let store = fullStore {
            $0.incomplete = [task("undated", due: nil), task("dated", due: dateOnly(2026, 12, 5))]
        }
        let source = EventKitCalendarSource(backend: store, calendar: berlin())
        #expect(try await source.undatedReminders().map(\.id) == ["undated"])
    }
}

// MARK: - Writes

struct CalendarSourceWriteTests {
    private func draft(calendar: String? = nil, title: String = "Lunch") -> NewEvent {
        NewEvent(title: title, start: at(2026, 12, 5, 12), end: at(2026, 12, 5, 13), isAllDay: false,
                 calendarID: calendar, location: nil, url: nil)
    }

    @Test func aReadOnlyCalendarIsReportedNotWritableAndRefused() async {
        let store = fullStore {
            $0.containers[.events] = [list("holidays", writable: false), list("home", writable: true)]
            $0.defaults[.events] = "holidays"
        }
        let source = EventKitCalendarSource(backend: store, calendar: berlin())
        let calendars = await source.calendars()
        #expect(calendars.first(where: { $0.id == "holidays" })?.isWritable == false)
        #expect(await source.defaultCalendar() == nil)
        await #expect(throws: CalendarSourceError.notWritable) { try await source.addEvent(draft(calendar: "holidays")) }
        await #expect(throws: CalendarSourceError.notWritable) { try await source.addEvent(draft()) }
        #expect(store.read { $0.savedEvents.isEmpty })
    }

    @Test func aWritableCalendarTakesTheEventWithATrimmedTitle() async throws {
        let store = fullStore {
            $0.containers[.events] = [list("home", writable: true)]
            $0.defaults[.events] = "home"
        }
        let source = EventKitCalendarSource(backend: store, calendar: berlin())
        #expect(await source.defaultCalendar()?.id == "home")
        _ = try await source.addEvent(draft(title: "  Lunch  "))
        let saved = store.read { $0.savedEvents }
        #expect(saved.count == 1 && saved.first?.0.title == "Lunch" && saved.first?.1 == "home")
    }

    @Test func anEmptyTitleOrEndBeforeStartIsRefused() async {
        let store = fullStore { $0.containers[.events] = [list("home", writable: true)]; $0.defaults[.events] = "home" }
        let source = EventKitCalendarSource(backend: store, calendar: berlin())
        await #expect(throws: CalendarSourceError.emptyTitle) { try await source.addEvent(draft(title: "   ")) }
        let backwards = NewEvent(title: "x", start: at(2026, 12, 5, 13), end: at(2026, 12, 5, 12), isAllDay: false,
                                 calendarID: nil, location: nil, url: nil)
        await #expect(throws: CalendarSourceError.invalidDates) { try await source.addEvent(backwards) }
    }

    @Test func writeOnlyEventAccessAddsToTheDefaultCalendarItCannotRead() async throws {
        let store = fullStore { $0.status[.events] = .writeOnly }
        let source = EventKitCalendarSource(backend: store, calendar: berlin())
        _ = try await source.addEvent(draft())
        #expect(store.read { $0.savedEvents.first?.1 } == .some(nil))
    }

    @Test func aReadOnlyListRefusesAReminder() async {
        let store = fullStore {
            $0.containers[.reminders] = [list("shared", writable: false, .reminders)]
            $0.defaults[.reminders] = "shared"
        }
        let source = EventKitCalendarSource(backend: store, calendar: berlin())
        await #expect(throws: CalendarSourceError.notWritable) {
            try await source.addReminder(NewReminder(title: "Milk", due: nil, listID: nil))
        }
    }

    @Test func tickingNeedsFullReminderAccess() async throws {
        let store = fullStore { $0.incomplete = [task("a", due: nil)] }
        let source = EventKitCalendarSource(backend: store, calendar: berlin())
        try await source.setCompleted("a", true)
        #expect(store.read { $0.completions.map(\.0) } == ["a"])
        store.update { $0.status[.reminders] = .denied }
        await #expect(throws: CalendarSourceError.noAccess(.reminders)) { try await source.setCompleted("a", false) }
    }
}

// MARK: - Bundle contract

struct CalendarBundleTests {
    @Test func theAppExplainsItsCalendarAndRemindersUse() {
        for key in ["NSCalendarsFullAccessUsageDescription", "NSRemindersFullAccessUsageDescription"] {
            let text = Bundle.main.object(forInfoDictionaryKey: key) as? String
            #expect(text?.isEmpty == false, "missing \(key)")
        }
    }

    @Test func theHardenedRuntimeMayReachCalendars() {
        guard let task = SecTaskCreateFromSelf(nil) else { Issue.record("no SecTask"); return }
        let value = SecTaskCopyValueForEntitlement(task, "com.apple.security.personal-information.calendars" as CFString, nil)
        #expect(value as? Bool == true)
    }
}

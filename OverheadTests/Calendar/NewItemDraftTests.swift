import Foundation
import Testing
@testable import Overhead

/// The New sheet's draft on its own: chips, duration, validation and what Add saves.
struct NewItemDraftTests {
    private let cal = CalendarFixture.calendar
    private func date(_ day: Int, _ hour: Int = 0, _ minute: Int = 0) -> Date { CalendarFixture.date(day, hour, minute) }

    private let ready = NewItemDestinations(eventAccess: .full, reminderAccess: .full,
                                            calendars: NewItemFixture.calendars.filter(\.isWritable),
                                            lists: CalendarFixture.lists.filter(\.isWritable),
                                            defaultCalendarID: "cal-2", defaultListID: "list-1")

    @Test func aFreshEventStartsAtTheNextQuarterHourForHalfAnHour() {
        let draft = NewItemDraft(kind: .event, now: date(5, 10, 7), day: nil, calendar: cal)
        #expect(draft.start == date(5, 10, 15))
        #expect(draft.duration == .minutes30)
        #expect(draft.end == date(5, 10, 45))
        #expect(NewItemDraft(kind: .event, now: date(5, 10), day: nil, calendar: cal).start == date(5, 10))
        #expect(draft.taskDay == date(5))
        #expect(!draft.taskHasTime)
    }

    @Test func aFreshDraftOnAnotherChosenDayKeepsTheTimeOnThatDay() {
        let draft = NewItemDraft(kind: .event, now: date(5, 10, 7), day: date(9), calendar: cal)
        #expect(draft.start == date(9, 10, 15))
        #expect(draft.taskDay == date(9))
    }

    @Test func eventChipsMoveTheStartToThatCivilDayKeepingTheTime() {
        var draft = NewItemDraft(kind: .event, now: date(5, 10, 7), day: nil, calendar: cal)
        let now = date(5, 10, 7)
        draft.apply(.tomorrow, now: now, calendar: cal)
        #expect(draft.start == date(6, 10, 15))
        #expect(draft.selectedChip(now: now, calendar: cal) == .tomorrow)
        draft.apply(.nextWeek, now: now, calendar: cal)
        #expect(draft.start == date(12, 10, 15))
        #expect(draft.selectedChip(now: now, calendar: cal) == .nextWeek)
        draft.apply(.today, now: now, calendar: cal)
        #expect(draft.start == date(5, 10, 15))
        #expect(draft.selectedChip(now: now, calendar: cal) == .today)
        // "No date" is a task chip; an event keeps its day.
        draft.apply(.noDate, now: now, calendar: cal)
        #expect(draft.start == date(5, 10, 15))
        #expect(NewItemKind.event.chips == [.today, .tomorrow, .nextWeek])
        #expect(NewItemKind.task.chips == [.today, .tomorrow, .nextWeek, .noDate])
    }

    @Test func aDayMatchingNoShortcutSelectsNoSegment() {
        let now = date(5, 10, 7)
        var event = NewItemDraft(kind: .event, now: now, day: date(8), calendar: cal)
        #expect(event.selectedChip(now: now, calendar: cal) == nil)
        event.apply(.tomorrow, now: now, calendar: cal)
        #expect(event.selectedChip(now: now, calendar: cal) == .tomorrow)
        var task = NewItemDraft(kind: .task, now: now, day: date(20), calendar: cal)
        #expect(task.selectedChip(now: now, calendar: cal) == nil)
        task.taskDay = date(12, 15)
        #expect(task.selectedChip(now: now, calendar: cal) == .nextWeek)
    }

    @Test func theShortcutsReadAsWords() {
        #expect(NewItemKind.task.chips.map(\.title) == ["Today", "Tomorrow", "Next week", "No date"])
    }

    @Test func aDayAcrossTheDSTChangeKeepsItsWallTime() {
        var berlin = Calendar(identifier: .gregorian)
        berlin.timeZone = TimeZone(identifier: "Europe/Berlin")!
        // Saturday 28 March 2026, 9:00; clocks go forward on Sunday the 29th.
        let now = berlin.date(from: DateComponents(year: 2026, month: 3, day: 28, hour: 9))!
        var draft = NewItemDraft(kind: .event, now: now, day: nil, calendar: berlin)
        draft.apply(.tomorrow, now: now, calendar: berlin)
        #expect(draft.start == berlin.date(from: DateComponents(year: 2026, month: 3, day: 29, hour: 9)))
    }

    @Test func taskChipsSetTheDueDayAndNoDateClearsIt() {
        let now = date(5, 10, 7)
        var draft = NewItemDraft(kind: .task, now: now, day: nil, calendar: cal)
        draft.title = "Pay rent"
        draft.listID = "list-1"
        draft.apply(.tomorrow, now: now, calendar: cal)
        #expect(draft.taskDay == date(6))
        #expect(draft.newReminder(calendar: cal).due == DueDate(DateComponents(year: 2026, month: 12, day: 6)))
        draft.apply(.nextWeek, now: now, calendar: cal)
        #expect(draft.taskDay == date(12))
        draft.apply(.noDate, now: now, calendar: cal)
        #expect(draft.taskDay == nil)
        #expect(draft.selectedChip(now: now, calendar: cal) == .noDate)
        #expect(draft.newReminder(calendar: cal).due == nil)
        draft.apply(.today, now: now, calendar: cal)
        #expect(draft.taskDay == date(5))
    }

    @Test func everyDurationSetsTheEndAfterTheStart() {
        var draft = NewItemDraft(kind: .event, now: date(5, 10), day: nil, calendar: cal)
        let minutes = EventDuration.allCases.map(\.minutes)
        #expect(minutes == [15, 30, 45, 60, 90, 120])
        #expect(EventDuration.allCases.map(\.title) == ["15 min", "30 min", "45 min", "1 h", "1.5 h", "2 h"])
        for duration in EventDuration.allCases {
            draft.duration = duration
            #expect(draft.end == draft.start.addingTimeInterval(TimeInterval(duration.minutes * 60)))
            #expect(draft.end > draft.start)
        }
    }

    @Test func addNeedsATrimmedTitleAndAWritableDestination() {
        var event = NewItemDraft(kind: .event, now: date(5, 10), day: nil, calendar: cal)
        event.adopt(ready)
        #expect(event.blocker(ready) == .emptyTitle)
        event.title = "  \n\t "
        #expect(event.blocker(ready) == .emptyTitle)
        event.title = " Lunch "
        #expect(event.blocker(ready) == nil)

        var noCalendars = ready
        noCalendars.calendars = []
        noCalendars.defaultCalendarID = nil
        event.adopt(noCalendars)
        #expect(event.blocker(noCalendars) == .noWritableCalendar)
        var notConnected = noCalendars
        notConnected.eventAccess = .denied
        #expect(event.blocker(notConnected) == .noAccess(.events))

        var task = NewItemDraft(kind: .task, now: date(5, 10), day: nil, calendar: cal)
        task.title = "Pay rent"
        var noLists = ready
        noLists.lists = []
        noLists.defaultListID = nil
        task.adopt(noLists)
        #expect(task.blocker(noLists) == .noWritableList)
        task.adopt(ready)
        #expect(task.blocker(ready) == nil)
    }

    @Test func writeOnlyEventsGoToTheStoresDefaultCalendar() {
        let writeOnly = NewItemDestinations(eventAccess: .writeOnly, reminderAccess: .full, calendars: [], lists: [],
                                            defaultCalendarID: nil, defaultListID: nil)
        var draft = NewItemDraft(kind: .event, now: date(5, 10), day: nil, calendar: cal)
        draft.title = "Lunch"
        draft.adopt(writeOnly)
        #expect(draft.blocker(writeOnly) == nil)
        #expect(draft.newEvent().calendarID == nil)
    }

    @Test func destinationsDefaultToTheSourcesDefaultThenTheFirstWritableAndKeepAStillWritableChoice() {
        var draft = NewItemDraft(kind: .event, now: date(5, 10), day: nil, calendar: cal)
        draft.adopt(ready)
        #expect(draft.calendarID == "cal-2")
        #expect(draft.listID == "list-1")
        draft.calendarID = "cal-1"
        draft.adopt(ready)
        #expect(draft.calendarID == "cal-1")

        var noDefault = ready
        noDefault.defaultCalendarID = nil
        var fresh = NewItemDraft(kind: .event, now: date(5, 10), day: nil, calendar: cal)
        fresh.adopt(noDefault)
        #expect(fresh.calendarID == "cal-1")
        // A choice that became read-only is replaced.
        fresh.calendarID = "cal-ro"
        fresh.adopt(ready)
        #expect(fresh.calendarID == "cal-2")
    }

    @Test func anEventSavesTheTrimmedTitleTimesCalendarAndLocationOrLink() {
        var draft = NewItemDraft(kind: .event, now: date(5, 10, 7), day: nil, calendar: cal)
        draft.title = "  Lunch with Ann "
        draft.duration = .hour1
        draft.calendarID = "cal-1"
        draft.location = " Cafe on the corner "
        #expect(draft.newEvent() == NewEvent(title: "Lunch with Ann", start: date(5, 10, 15), end: date(5, 11, 15),
                                             isAllDay: false, calendarID: "cal-1", location: "Cafe on the corner", url: nil))
        draft.location = " https://meet.example.com/abc "
        let linked = draft.newEvent()
        #expect(linked.url == URL(string: "https://meet.example.com/abc"))
        #expect(linked.location == nil)
        draft.location = "   "
        #expect(draft.newEvent().location == nil)
        #expect(draft.newEvent().url == nil)
    }

    /// Audit: an event with a room and a link shows the link; changing the link erased the
    /// room. A new link keeps the room; clearing the link keeps it too.
    @Test func changingTheLinkOfAnEventWithARoomKeepsTheRoom() {
        let start = date(5, 10)
        let event = CalendarEvent(
            key: OccurrenceKey(eventID: "e", occurrence: start), title: "Standup", start: start, end: start + 1800,
            isAllDay: false, calendarID: "cal-1", color: CalendarColor(red: 0, green: 0, blue: 1, alpha: 1),
            location: "Room 4", url: URL(string: "https://meet.example.com/old"), notes: nil
        )
        var draft = NewItemDraft(editing: event)
        #expect(draft.location == "https://meet.example.com/old")
        draft.location = "https://meet.example.com/new"
        #expect(draft.newEvent().url == URL(string: "https://meet.example.com/new"))
        #expect(draft.newEvent().location == "Room 4")
        draft.location = ""
        #expect(draft.newEvent().url == nil)
        #expect(draft.newEvent().location == "Room 4")
    }

    @Test func aTimedTaskSavesItsDayAndTimeInTheZoneAnUntimedOneOnlyTheDay() {
        var draft = NewItemDraft(kind: .task, now: date(5, 10), day: nil, calendar: cal)
        draft.title = " Call the bank "
        draft.listID = "list-1"
        draft.apply(.tomorrow, now: date(5, 10), calendar: cal)
        #expect(draft.newReminder(calendar: cal) == NewReminder(title: "Call the bank",
                                                                 due: DueDate(DateComponents(year: 2026, month: 12, day: 6)),
                                                                 listID: "list-1"))
        draft.taskHasTime = true
        draft.taskTime = date(5, 16, 30)
        var timed = DateComponents(year: 2026, month: 12, day: 6, hour: 16, minute: 30)
        timed.timeZone = cal.timeZone
        let due = draft.newReminder(calendar: cal).due
        #expect(due == DueDate(timed))
        #expect(due?.hasTime == true)
    }
}

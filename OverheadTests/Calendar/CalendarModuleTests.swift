import AppKit
import Foundation
import Testing
@testable import Overhead

@MainActor
final class FakeCalendarOpener: CalendarOpening {
    private(set) var apps: [CalendarApp] = []
    private(set) var urls: [URL] = []
    func openApp(_ app: CalendarApp) { apps.append(app) }
    func open(_ url: URL) { urls.append(url) }
}

/// Fixed test data: Saturday 5 December 2026, 10:00 in the test machine's zone. Nothing real.
enum CalendarFixture {
    static let calendar = Calendar.current
    static func date(_ day: Int, _ hour: Int = 0, _ minute: Int = 0, month: Int = 12) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour, minute: minute))!
    }

    static let now = date(5, 10)
    static let red = CalendarColor(red: 1, green: 0, blue: 0, alpha: 1)
    static let blue = CalendarColor(red: 0, green: 0, blue: 1, alpha: 1)

    static func event(_ id: String, _ title: String, day: Int = 5, hour: Int, hours: Int = 1,
                      url: URL? = nil, location: String? = nil, allDay: Bool = false) -> CalendarEvent {
        let start = allDay ? date(day) : date(day, hour)
        let end = allDay ? date(day + 1) : date(day, hour + hours)
        return CalendarEvent(key: OccurrenceKey(eventID: id, occurrence: start), title: title, start: start, end: end,
                             isAllDay: allDay, calendarID: "cal-1", color: red, location: location, url: url, notes: nil)
    }

    static func task(_ id: String, _ title: String, day: Int? = 5, hour: Int? = nil, done: Bool = false,
                     list: String = "list-1") -> CalendarTask {
        let due = day.flatMap { DueDate(DateComponents(year: 2026, month: 12, day: $0, hour: hour, minute: hour == nil ? nil : 0)) }
        return CalendarTask(id: id, title: title, due: due, isDone: done, completedAt: nil, listID: list, color: blue)
    }

    static let calendars = [CalendarList(id: "cal-1", title: "Work", color: red, entity: .events, isWritable: true)]
    static let lists = [
        CalendarList(id: "list-1", title: "Tasks", color: blue, entity: .reminders, isWritable: true),
        CalendarList(id: "list-ro", title: "Shared", color: blue, entity: .reminders, isWritable: false),
    ]

    static func source(events: CalendarAccess = .full, reminders: CalendarAccess = .full,
                       eventList: [CalendarEvent]? = nil, taskList: [CalendarTask]? = nil) async -> FakeCalendarSource {
        let source = FakeCalendarSource()
        await source.update {
            $0.access = CalendarAccessState(events: events, reminders: reminders)
            $0.eventList = eventList ?? [event("e1", "Standup", hour: 9, url: URL(string: "https://meet.google.com/abc-defg-hij")),
                                         event("e2", "Review", hour: 14)]
            $0.taskList = taskList ?? [task("t1", "Send notes"), task("t2", "Old task", day: 3),
                                       task("t3", "Monday task", day: 7)]
            $0.calendarList = calendars
            $0.reminderLists = lists
        }
        return source
    }

    /// A module attached to a recorder, clock at `now`, own notification centre.
    @MainActor
    static func module(_ source: FakeCalendarSource, opener: FakeCalendarOpener = FakeCalendarOpener(),
                       center: NotificationCenter = NotificationCenter(),
                       clock: @escaping () -> Date = { CalendarFixture.now }) -> (CalendarModule, ContextRecorder) {
        let module = CalendarModule(source: source, opener: opener, wallClock: clock, calendar: calendar, notifications: center,
                                    defaults: ReminderFixture.defaults(on: false))
        let shell = ContextRecorder()
        ReminderFixture.switchOff(shell.context.settings)
        module.attach(shell.context)
        return (module, shell)
    }
}

@MainActor
private func spin(until condition: () async -> Bool) async {
    for _ in 0..<2_000 {
        if await condition() { return }
        await Task.yield()
    }
}

@MainActor
struct CalendarMappingTests {
    @Test func anEventMapsToTheRulesInputKeyedByItsOccurrence() {
        let event = CalendarFixture.event("e1", "Standup", hour: 9)
        let input = CalendarMapping.input(event)
        #expect(input == AgendaInputEvent(id: CalendarMapping.id(of: event.key), title: "Standup",
                                          start: event.start, end: event.end, allDay: false))
        let moved = OccurrenceKey(eventID: "e1", occurrence: event.start.addingTimeInterval(86_400))
        #expect(CalendarMapping.id(of: moved) != input.id)
    }

    @Test func aTaskKeepsItsDueComponentsZoneAndDoneState() {
        var comps = DateComponents(year: 2026, month: 12, day: 5, hour: 9, minute: 30)
        comps.timeZone = TimeZone(identifier: "Asia/Tokyo")
        let task = CalendarTask(id: "t1", title: "Call", due: DueDate(comps), isDone: true, completedAt: nil,
                                listID: "l", color: CalendarFixture.blue)
        let input = CalendarMapping.input(task, done: true)
        #expect(input.id == "t1")
        #expect(input.title == "Call")
        #expect(input.done)
        #expect(input.due?.hour == 9 && input.due?.minute == 30 && input.due?.day == 5)
        #expect(input.due?.timeZone == TimeZone(identifier: "Asia/Tokyo"))
        #expect(CalendarMapping.input(CalendarFixture.task("t2", "Undated", day: nil), done: false).due == nil)
    }

    @Test func darkListColoursAreLiftedToReadOnBlackAndBrightOnesKept() {
        let navy = CalendarColor(red: 0, green: 0, blue: 0.5, alpha: 1)
        #expect(navy.onBlack.luminance >= CalendarColor.minimumLuminanceOnBlack - 0.001)
        #expect(navy.onBlack.blue > navy.onBlack.red)
        let orange = CalendarColor(red: 1, green: 0.58, blue: 0, alpha: 1)
        #expect(orange.onBlack == orange)
    }

    @Test func theHeaderReadsWeekdayDayMonthAndYear() {
        let header = CalendarHeader(day: CalendarFixture.now, calendar: CalendarFixture.calendar)
        #expect(header == CalendarHeader(weekday: "SAT", day: "5", month: "DEC", year: "2026"))
    }
}

@MainActor
struct CalendarModuleAccessTests {
    @Test func bothFullShowsTodaysEventsAndTasksWithOverdueAndNoNotices() async {
        let source = await CalendarFixture.source()
        let (module, _) = CalendarFixture.module(source)
        module.visibilityChanged(.full)
        await module.settle()
        #expect(module.isLoaded)
        #expect(module.notice(.events) == nil && module.notice(.reminders) == nil)
        let titles = module.agenda.map(\.title)
        #expect(Set(titles) == ["Standup", "Review", "Send notes", "Old task"])
        #expect(module.agenda.first { $0.title == "Old task" }?.overdue == true)
        #expect(module.agenda.first { $0.title == "Standup" }?.meetingLink?.host == "meet.google.com")
        #expect(module.agenda.first { $0.title == "Review" }?.meetingLink == nil)
    }

    @Test func eventsOnlyShowsEventsAndAPrivacyNoticeForReminders() async {
        let source = await CalendarFixture.source(reminders: .denied)
        let (module, _) = CalendarFixture.module(source)
        module.visibilityChanged(.full)
        await module.settle()
        #expect(module.agenda.map(\.title) == ["Standup", "Review"])
        #expect(module.notice(.events) == nil)
        #expect(module.notice(.reminders) == .openSettings)
        #expect(await source.reminderFetches == 0)
    }

    @Test func remindersOnlyShowsTasksAndConnectForUndecidedEvents() async {
        let source = await CalendarFixture.source(events: .notDetermined)
        let (module, _) = CalendarFixture.module(source)
        module.visibilityChanged(.full)
        await module.settle()
        #expect(Set(module.agenda.map(\.title)) == ["Send notes", "Old task"])
        #expect(module.notice(.events) == .connect)
        #expect(module.notice(.reminders) == nil)
        #expect(await source.eventFetches == 0)
    }

    @Test func bothDeniedOrRestrictedShowNoRowsAndTheirNotices() async {
        let source = await CalendarFixture.source(events: .denied, reminders: .restricted)
        let (module, _) = CalendarFixture.module(source)
        module.visibilityChanged(.full)
        await module.settle()
        #expect(module.agenda.isEmpty)
        #expect(module.notice(.events) == .openSettings)
        #expect(module.notice(.reminders) == .restricted)
    }

    @Test func undecidedAccessOffersConnectAndNeverPromptsOnItsOwn() async {
        let source = await CalendarFixture.source(events: .notDetermined, reminders: .notDetermined)
        let (module, _) = CalendarFixture.module(source)
        module.visibilityChanged(.glance)
        await module.settle()
        module.visibilityChanged(.full)
        await module.settle()
        #expect(module.notice(.events) == .connect)
        #expect(module.notice(.reminders) == .connect)
        #expect(await source.requests.isEmpty)
    }

    @Test func writeOnlyEventsOfferConnectAndReadNothing() async {
        let source = await CalendarFixture.source(events: .writeOnly)
        let (module, _) = CalendarFixture.module(source)
        module.visibilityChanged(.full)
        await module.settle()
        #expect(module.notice(.events) == .connect)
        #expect(await source.eventFetches == 0)
        #expect(!module.agenda.contains { $0.kind == .event })
    }

    @Test func connectAsksForThatEntityOnlyAndLoadsIt() async {
        let source = await CalendarFixture.source(events: .notDetermined, reminders: .notDetermined)
        let (module, _) = CalendarFixture.module(source)
        module.visibilityChanged(.full)
        await module.settle()
        await module.connect(.reminders).value
        await module.settle()
        #expect(await source.requests == [.reminders])
        #expect(module.notice(.reminders) == nil)
        #expect(module.notice(.events) == .connect)
        #expect(module.agenda.contains { $0.title == "Send notes" })
    }

    @Test func revokedAccessIsRecheckedOnActivationAndItsDataCleared() async {
        let source = await CalendarFixture.source()
        let center = NotificationCenter()
        let (module, _) = CalendarFixture.module(source, center: center)
        module.visibilityChanged(.full)
        await module.settle()
        #expect(module.agenda.contains { $0.kind == .event })
        await source.update { $0.access.events = .denied }
        center.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        await spin { module.notice(.events) != nil }
        await module.settle()
        #expect(!module.agenda.contains { $0.kind == .event })
        #expect(module.agenda.contains { $0.title == "Send notes" })
        #expect(module.notice(.events) == .openSettings)
    }

    @Test func privacySettingsOpenTheEntitysPane() async {
        let source = await CalendarFixture.source(events: .denied, reminders: .denied)
        let opener = FakeCalendarOpener()
        let (module, _) = CalendarFixture.module(source, opener: opener)
        module.openPrivacySettings(.events)
        module.openPrivacySettings(.reminders)
        #expect(opener.urls.map(\.absoluteString) == [
            "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_Calendars",
            "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_Reminders",
        ])
    }
}

@MainActor
struct CalendarModuleBehaviourTests {
    private func loaded(taskList: [CalendarTask]? = nil, opener: FakeCalendarOpener = FakeCalendarOpener(),
                        center: NotificationCenter = NotificationCenter()) async -> (CalendarModule, FakeCalendarSource) {
        let source = await CalendarFixture.source(taskList: taskList)
        let (module, _) = CalendarFixture.module(source, opener: opener, center: center)
        module.visibilityChanged(.full)
        await module.settle()
        return (module, source)
    }

    @Test func aDayOfUntimedTasksOnlyHasNoTimeColumn() async {
        let (module, _) = await loaded(taskList: [CalendarFixture.task("t1", "test")])
        let source = await CalendarFixture.source(eventList: [], taskList: [CalendarFixture.task("t1", "test")])
        let (bare, _) = CalendarFixture.module(source)
        bare.visibilityChanged(.full)
        await bare.settle()
        #expect(bare.agenda.map(\.title) == ["test"])
        #expect(bare.agenda[0].timeText == nil)
        #expect(!bare.agendaShowsTimes)
        #expect(module.agendaShowsTimes)
    }

    @Test func openCalendarAppOpensAppleCalendar() async {
        let opener = FakeCalendarOpener()
        let (module, _) = await loaded(opener: opener)
        module.openCalendarApp()
        #expect(opener.apps == [.calendar])
    }

    @Test func aTickCompletesTheTaskAndKeepsItShownTicked() async throws {
        let (module, source) = await loaded()
        let task = try #require(module.toggle("t1"))
        #expect(module.agenda.first { $0.sourceID == "t1" }?.done == true)
        await task.value
        let completions = await source.completions
        #expect(completions.count == 1 && completions[0] == ("t1", true))
        #expect(module.agenda.first { $0.sourceID == "t1" }?.done == true)
        #expect(module.writeInFlight == false)
    }

    @Test func aFailedTickRevertsItsCheckbox() async throws {
        let (module, source) = await loaded()
        await source.update { $0.failWrites = true }
        let task = try #require(module.toggle("t1"))
        #expect(module.agenda.first { $0.sourceID == "t1" }?.done == true)
        await task.value
        #expect(module.agenda.first { $0.sourceID == "t1" }?.done == false)
        #expect(await source.completions.isEmpty)
    }

    @Test func aFailedTickDoesNotKeepALaterExternalCompletionVisible() async throws {
        let (module, source) = await loaded()
        await source.update { $0.failWrites = true }
        let task = try #require(module.toggle("t1"))
        await task.value
        #expect(module.agenda.first { $0.sourceID == "t1" }?.done == false)
        await source.update { s in
            if let i = s.taskList.firstIndex(where: { $0.id == "t1" }) { s.taskList[i].isDone = true }
        }
        source.postChange()
        await spin { await source.reminderFetches > 1 }
        await module.settle()
        #expect(module.agenda.first { $0.sourceID == "t1" } == nil)
    }

    @Test func aSecondTickWhileOneIsInFlightIsRefused() async throws {
        let (module, source) = await loaded()
        await source.update { $0.holdWrites = true }
        let first = try #require(module.toggle("t1"))
        await spin { await source.heldWriteCount == 1 }
        #expect(module.writeInFlight)
        #expect(module.toggle("t2") == nil)
        #expect(module.agenda.first { $0.sourceID == "t2" }?.done == false)
        await source.releaseWrites()
        await first.value
        #expect(await source.completions.map(\.0) == ["t1"])
        #expect(module.toggle("t2") != nil)
    }

    @Test func aTaskInAReadOnlyListCannotBeTicked() async {
        let (module, _) = await loaded(taskList: [CalendarFixture.task("ro", "Shared task", list: "list-ro")])
        #expect(module.agenda.first { $0.sourceID == "ro" }?.canTick == false)
        #expect(module.toggle("ro") == nil)
    }

    @Test func aChangeNotificationRefreshesOnce() async {
        let (module, source) = await loaded()
        #expect(await source.eventFetches == 1)
        await source.update { $0.eventList.append(CalendarFixture.event("e3", "Lunch", hour: 12)) }
        source.postChange()
        await spin { await source.eventFetches >= 2 }
        await module.settle()
        for _ in 0..<50 { await Task.yield() }
        #expect(await source.eventFetches == 2)
        #expect(module.agenda.contains { $0.title == "Lunch" })
    }

    @Test func leavingTheSectionStopsFetching() async {
        let center = NotificationCenter()
        let (module, source) = await loaded(center: center)
        module.visibilityChanged(.hidden)
        source.postChange()
        center.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        for _ in 0..<200 { await Task.yield() }
        await module.settle()
        #expect(await source.eventFetches == 1)
        module.visibilityChanged(.full)
        await module.settle()
        #expect(await source.eventFetches == 2)
    }

    @Test func choosingADayShowsThatDaysAgenda() async {
        let (module, _) = await loaded()
        module.select(CalendarFixture.date(7))
        #expect(module.agenda.map(\.title) == ["Monday task"])
        #expect(module.header.day == "7")
        module.select(CalendarFixture.date(8))
        #expect(module.agenda.isEmpty)
        #expect(module.isSelectedToday == false)
    }

    @Test func theMonthMarksTodayTheChoiceAndDaysWithItems() async throws {
        let (module, _) = await loaded()
        let days = module.month.weeks.joined().compactMap { $0 }
        #expect(days.count == 31)
        #expect(days.first { $0.isToday }?.day == 5)
        #expect(Set(days.filter(\.hasDot).map(\.day)) == [3, 5, 7])
        module.select(CalendarFixture.date(7))
        #expect(module.isSelected(CalendarFixture.date(7)))
        #expect(!module.isSelected(CalendarFixture.date(5)))
    }

    @Test func openingAnItemOpensItsAppAndJoinOpensTheMeeting() async throws {
        let opener = FakeCalendarOpener()
        let (module, _) = await loaded(opener: opener)
        let standup = try #require(module.agenda.first { $0.title == "Standup" })
        let task = try #require(module.agenda.first { $0.title == "Send notes" })
        module.open(standup)
        module.open(task)
        module.join(standup)
        #expect(opener.apps == [.calendar, .reminders])
        #expect(opener.urls == [URL(string: "https://meet.google.com/abc-defg-hij")!])
    }

    @Test func aFailedReadShowsAnErrorThatRetryClears() async {
        let source = await CalendarFixture.source()
        let failing = FailingEventsSource(inner: source)
        let module = CalendarModule(source: failing, opener: FakeCalendarOpener(), wallClock: { CalendarFixture.now },
                                    calendar: CalendarFixture.calendar, notifications: NotificationCenter(),
                                    defaults: ReminderFixture.defaults(on: false))
        let shell = ContextRecorder()
        ReminderFixture.switchOff(shell.context.settings)
        module.attach(shell.context)
        module.visibilityChanged(.full)
        await module.settle()
        #expect(module.failure != nil)
        await failing.heal()
        module.retry()
        await module.settle()
        #expect(module.failure == nil)
        #expect(module.agenda.contains { $0.title == "Standup" })
    }
}

/// Wraps the fake so events fail with a store error until healed.
actor FailingEventsSource: CalendarSource {
    let inner: FakeCalendarSource
    private var failing = true
    init(inner: FakeCalendarSource) { self.inner = inner }
    func heal() { failing = false }
    nonisolated var changes: AsyncStream<Void> { inner.changes }
    func authorization() async -> CalendarAccessState { await inner.authorization() }
    func requestAccess(_ entity: CalendarEntity) async -> CalendarAccess { await inner.requestAccess(entity) }
    func events(from: Date, to: Date) async throws -> [CalendarEvent] {
        if failing { throw CalendarSourceError.saveFailed("store") }
        return try await inner.events(from: from, to: to)
    }
    func reminders(dueFrom: Date, to: Date) async throws -> [CalendarTask] { try await inner.reminders(dueFrom: dueFrom, to: to) }
    func incompleteReminders(dueBefore: Date) async throws -> [CalendarTask] { try await inner.incompleteReminders(dueBefore: dueBefore) }
    func undatedReminders() async throws -> [CalendarTask] { try await inner.undatedReminders() }
    func setCompleted(_ taskID: String, _ done: Bool) async throws { try await inner.setCompleted(taskID, done) }
    func addEvent(_ event: NewEvent) async throws -> OccurrenceKey { try await inner.addEvent(event) }
    func addReminder(_ reminder: NewReminder) async throws -> String { try await inner.addReminder(reminder) }
    func calendars() async -> [CalendarList] { await inner.calendars() }
    func lists() async -> [CalendarList] { await inner.lists() }
    func defaultCalendar() async -> CalendarList? { await inner.defaultCalendar() }
    func defaultList() async -> CalendarList? { await inner.defaultList() }
}

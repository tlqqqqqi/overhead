import Foundation
import Testing
@testable import Overhead

/// The Home widget: the next two events, up to three of today's open tasks, then
/// "N more". Clock: Saturday 5 December 2026, 10:00.
@MainActor
struct CalendarWidgetTests {
    private func glancing(_ source: FakeCalendarSource) async -> (CalendarModule, ContextRecorder) {
        let (module, shell) = CalendarFixture.module(source)
        module.visibilityChanged(.glance)
        await module.settle()
        return (module, shell)
    }

    @Test func theWidgetIsOfferedAtItsWidth() async {
        let (module, _) = CalendarFixture.module(await CalendarFixture.source())
        let widget = module.widgets.first
        #expect(module.widgets.count == 1)
        #expect(widget?.id == "calendar")
        #expect(widget?.width == CalendarModule.widgetWidth)
    }

    /// Home must keep Calendar while music plays: Music, System, Timer and Calendar at their real
    /// widths fit in the widest body.
    @Test func calendarFitsOnHomeWhileMusicPlays() {
        let result = HomeLayout.place(
            offers: [
                ("music", MusicModule.widgetWidth), ("system", SystemHomeWidget.width),
                ("timer", 255), ("calendar", CalendarModule.widgetWidth),
            ],
            order: ModuleHost.defaultHomeOrder, maxWidth: ShellLook.openMaxSize.width
        )
        #expect(result.ids == ["music", "system", "timer", "calendar"])
    }

    @Test func itShowsTheNextTwoEventsThatHaveNotEnded() async {
        let source = await CalendarFixture.source(eventList: [
            CalendarFixture.event("early", "Breakfast", hour: 8),
            CalendarFixture.event("off", "Offsite", hour: 0, allDay: true),
            CalendarFixture.event("now", "Ends at ten", hour: 9),
            CalendarFixture.event("b", "Lunch", hour: 12),
            CalendarFixture.event("a", "Planning", hour: 11),
            CalendarFixture.event("c", "Review", hour: 15),
        ], taskList: [])
        let (module, _) = await glancing(source)
        #expect(module.widgetEvents.map(\.title) == ["Planning", "Lunch"])
        #expect(module.widgetEvents.allSatisfy { $0.isToday })
    }

    @Test func anEventUnderWayCountsAndLaterDaysFillTheBudget() async {
        let source = await CalendarFixture.source(eventList: [
            CalendarFixture.event("long", "Workshop", hour: 9, hours: 3),
            CalendarFixture.event("mon", "Monday sync", day: 7, hour: 9),
            CalendarFixture.event("tue", "Tuesday sync", day: 8, hour: 9),
        ], taskList: [])
        let (module, _) = await glancing(source)
        #expect(module.widgetEvents.map(\.title) == ["Workshop", "Monday sync"])
        let monday = module.widgetEvents[1]
        #expect(!monday.isToday)
        #expect(monday.timeText.hasPrefix("Mon "))
        #expect(module.widgetEvents[0].timeText.contains("–"))
    }

    @Test func eventsOfTheFirstDaysOfNextMonthAreFetchedToo() async {
        let lateMonth = CalendarFixture.date(30, 10)
        let source = await CalendarFixture.source(eventList: [
            CalendarFixture.event("jan", "New year call", day: 2 + 31, hour: 9),
        ], taskList: [])
        let (module, _) = CalendarFixture.module(source, clock: { lateMonth })
        module.visibilityChanged(.glance)
        await module.settle()
        #expect(module.widgetEvents.map(\.title) == ["New year call"])
    }

    @Test func itShowsThreeOpenTasksForTodayAndCountsTheRest() async {
        let source = await CalendarFixture.source(eventList: [], taskList: [
            CalendarFixture.task("t1", "One"),
            CalendarFixture.task("t2", "Two"),
            CalendarFixture.task("t3", "Three", day: 3),
            CalendarFixture.task("t4", "Four", hour: 16),
            CalendarFixture.task("t5", "Five"),
            CalendarFixture.task("done", "Done already", done: true),
            CalendarFixture.task("mon", "Monday", day: 7),
            CalendarFixture.task("undated", "Someday", day: nil),
        ])
        let (module, _) = await glancing(source)
        #expect(module.widgetTasks.count == CalendarModule.widgetTaskBudget)
        #expect(module.widgetMoreTasks == 2)
        let shown = Set(module.widgetTasks.map(\.sourceID))
        #expect(shown.isSubset(of: ["t1", "t2", "t3", "t4", "t5"]))
        // The overdue task is carried over first, as on the tab.
        #expect(module.widgetTasks.first?.sourceID == "t3")
    }

    @Test func noMoreLineWhenEverythingFits() async {
        let source = await CalendarFixture.source(eventList: [], taskList: [CalendarFixture.task("t1", "One")])
        let (module, _) = await glancing(source)
        #expect(module.widgetTasks.map(\.title) == ["One"])
        #expect(module.widgetMoreTasks == 0)
    }

    @Test func theWidgetShowsTodayEvenWhenTheTabChoseAnotherDay() async {
        let source = await CalendarFixture.source()
        let (module, _) = CalendarFixture.module(source)
        module.visibilityChanged(.full)
        await module.settle()
        module.select(CalendarFixture.date(7))
        #expect(module.widgetTasks.map(\.sourceID).sorted() == ["t1", "t2"])
    }

    @Test func aTickFromTheWidgetCompletesTheTaskAndKeepsItShown() async throws {
        let source = await CalendarFixture.source(eventList: [], taskList: [
            CalendarFixture.task("t1", "One"), CalendarFixture.task("t2", "Two"),
        ])
        let (module, _) = await glancing(source)
        let row = try #require(module.widgetTasks.first { $0.sourceID == "t1" })
        let write = try #require(module.toggle(row.sourceID))
        #expect(module.widgetTasks.first { $0.sourceID == "t1" }?.done == true)
        #expect(module.toggle("t2") == nil)
        await write.value
        #expect(await source.completions.map(\.0) == ["t1"])
        #expect(module.widgetTasks.first { $0.sourceID == "t1" }?.done == true)
    }

    @Test func aFailedTickFromTheWidgetReverts() async throws {
        let source = await CalendarFixture.source(eventList: [], taskList: [CalendarFixture.task("t1", "One")])
        await source.update { $0.failWrites = true }
        let (module, _) = await glancing(source)
        let write = try #require(module.toggle("t1"))
        await write.value
        #expect(module.widgetTasks.first?.done == false)
    }

    @Test func connectOnTheWidgetOpensTheTabAndNeverAsks() async {
        let source = await CalendarFixture.source(events: .notDetermined, reminders: .notDetermined)
        let (module, shell) = await glancing(source)
        #expect(module.notice(.events) == .connect)
        #expect(module.notice(.reminders) == .connect)
        module.openTab()
        for _ in 0..<50 { await Task.yield() }
        #expect(shell.shownSections == [.calendar])
        #expect(await source.requests.isEmpty)
        #expect(module.widgetEvents.isEmpty && module.widgetTasks.isEmpty)
    }

    @Test func aDeniedEntityLeavesTheOtherOnTheWidget() async {
        let source = await CalendarFixture.source(events: .denied)
        let (module, _) = await glancing(source)
        #expect(module.widgetEvents.isEmpty)
        #expect(module.notice(.events) == .openSettings)
        #expect(Set(module.widgetTasks.map(\.sourceID)) == ["t1", "t2"])
    }
}

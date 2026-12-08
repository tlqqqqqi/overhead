import Foundation
import Testing
@testable import Overhead

@MainActor
private func spin(until condition: () async -> Bool) async {
    for _ in 0..<2_000 {
        if await condition() { return }
        await Task.yield()
    }
}

/// The expanded view: the section grows to the largest body, with the month left
/// and the chosen day or the "No date" list right. Clock: Saturday 5 December 2026, 10:00.
@MainActor
struct CalendarExpandedTests {
    private static let undated = [
        CalendarFixture.task("u1", "Read a book", day: nil),
        CalendarFixture.task("u2", "Call a plumber", day: nil),
        CalendarFixture.task("u3", "Old idea", day: nil, done: true),
        CalendarFixture.task("t1", "Send notes"),
    ]

    private func shown(taskList: [CalendarTask]? = nil, reminders: CalendarAccess = .full)
        async -> (CalendarModule, FakeCalendarSource, ContextRecorder) {
        let source = await CalendarFixture.source(reminders: reminders, taskList: taskList ?? Self.undated)
        let (module, shell) = CalendarFixture.module(source)
        module.visibilityChanged(.full)
        await module.settle()
        return (module, source, shell)
    }

    @Test func expandGrowsTheSectionToTheLargestBodyAndCollapseReturns() async throws {
        let (module, _, shell) = await shown()
        #expect(module.section?.size == CalendarModule.size)
        let before = shell.changes
        module.setExpanded(true)
        #expect(module.isExpanded)
        #expect(module.section?.size == CGSize(width: 1040, height: 380))
        #expect(module.section?.size == ShellLook.openMaxSize)
        #expect(shell.changes == before + 1)
        module.setExpanded(false)
        #expect(module.section?.size == CalendarModule.size)
        #expect(shell.changes == before + 2)
        module.setExpanded(false)
        #expect(shell.changes == before + 2)
    }

    @Test func leavingTheSectionCollapsesIt() async {
        let (module, _, shell) = await shown()
        module.setExpanded(true)
        module.showList(.noDate)
        let before = shell.changes
        module.visibilityChanged(.hidden)
        #expect(!module.isExpanded)
        #expect(module.listMode == .day)
        #expect(module.section?.size == CalendarModule.size)
        #expect(shell.changes == before + 1)
    }

    @Test func noDateIsFetchedOnlyWhenShown() async {
        let (module, source, _) = await shown()
        module.showList(.noDate)
        await module.settle()
        #expect(await source.undatedFetches == 0, "collapsed: the No date list is not on screen")
        module.setExpanded(true)
        await module.settle()
        #expect(await source.undatedFetches == 1)
        #expect(module.undatedItems?.map(\.title) == ["Call a plumber", "Read a book"])
        #expect(module.undatedItems?.allSatisfy { $0.kind == .task && $0.time == nil } == true)
    }

    @Test func dayModeNeverFetchesNoDate() async {
        let (module, source, _) = await shown()
        module.setExpanded(true)
        await module.settle()
        module.showList(.day)
        await module.settle()
        #expect(await source.undatedFetches == 0)
        #expect(module.undatedItems == nil)
    }

    @Test func noDateIsCachedUntilTheStoreChanges() async {
        let (module, source, _) = await shown()
        module.setExpanded(true)
        module.showList(.noDate)
        await module.settle()
        module.showList(.day)
        module.showList(.noDate)
        module.setExpanded(false)
        module.setExpanded(true)
        await module.settle()
        #expect(await source.undatedFetches == 1)

        await source.update { $0.taskList.append(CalendarFixture.task("u4", "Water plants", day: nil)) }
        source.postChange()
        await spin { await source.undatedFetches >= 2 }
        await module.settle()
        for _ in 0..<50 { await Task.yield() }
        #expect(await source.undatedFetches == 2)
        #expect(module.undatedItems?.contains { $0.title == "Water plants" } == true)
    }

    @Test func aChangeWhileNoDateIsNotShownOnlyDropsTheCache() async {
        let (module, source, _) = await shown()
        module.setExpanded(true)
        module.showList(.noDate)
        await module.settle()
        module.showList(.day)
        source.postChange()
        await spin { await source.eventFetches >= 2 }
        await module.settle()
        #expect(await source.undatedFetches == 1)
        module.showList(.noDate)
        await module.settle()
        #expect(await source.undatedFetches == 2)
    }

    @Test func remindersWithoutAccessFetchNoDateNever() async {
        let (module, source, _) = await shown(reminders: .denied)
        module.setExpanded(true)
        module.showList(.noDate)
        await module.settle()
        #expect(await source.undatedFetches == 0)
        #expect(module.notice(.reminders) == .openSettings)
    }

    @Test func theSwitchChoosesBetweenTheDayAndNoDate() async {
        let (module, _, _) = await shown()
        module.setExpanded(true)
        #expect(module.listMode == .day)
        #expect(module.agenda.map(\.title).contains("Send notes"))
        module.showList(.noDate)
        await module.settle()
        #expect(module.listMode == .noDate)
        #expect(module.undatedItems?.map(\.sourceID).contains("t1") == false)
        module.showList(.day)
        #expect(module.listMode == .day)
    }

    @Test func theTodayButtonReturnsToToday() async {
        let (module, _, _) = await shown()
        module.setExpanded(true)
        module.select(CalendarFixture.date(8))
        #expect(!module.isSelectedToday)
        #expect(module.dayTitle != "Today")
        module.goToToday()
        #expect(module.isSelectedToday)
        #expect(module.selectedDay == CalendarFixture.calendar.startOfDay(for: CalendarFixture.now))
        #expect(module.dayTitle == "Today")
    }

    @Test func anUndatedTaskCanBeTickedAndRevertsOnFailure() async throws {
        let (module, source, _) = await shown()
        module.setExpanded(true)
        module.showList(.noDate)
        await module.settle()
        let write = try #require(module.toggle("u1"))
        #expect(module.undatedItems?.first { $0.sourceID == "u1" }?.done == true)
        await write.value
        #expect(await source.completions.map(\.0) == ["u1"])
        #expect(module.undatedItems?.first { $0.sourceID == "u1" }?.done == true)

        await source.update { $0.failWrites = true }
        let failing = try #require(module.toggle("u2"))
        await failing.value
        #expect(module.undatedItems?.first { $0.sourceID == "u2" }?.done == false)
    }

    @Test func fiveHundredTasksBuildTheListsQuickly() async {
        var tasks: [CalendarTask] = []
        for i in 0..<500 {
            tasks.append(CalendarFixture.task("d\(i)", "Dated \(i)", hour: i % 2 == 0 ? nil : 8 + i % 12))
            tasks.append(CalendarFixture.task("u\(i)", "Undated \(i)", day: nil))
        }
        let (module, _, _) = await shown(taskList: tasks)
        module.setExpanded(true)
        module.showList(.noDate)
        await module.settle()
        let clock = ContinuousClock()
        let elapsed = clock.measure {
            #expect(module.agenda.count == 502)
            #expect(module.undatedItems?.count == 500)
            #expect(module.widgetTasks.count == 3)
            #expect(module.month.weeks.isEmpty == false)
        }
        #expect(elapsed < .seconds(2), "took \(elapsed)")
    }
}

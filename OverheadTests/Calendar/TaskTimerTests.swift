import Foundation
import Testing
@testable import Overhead

/// A task on the Timer: a duration per reminder, play through the narrow
/// capability, "Timer busy" when refused, and the finish opening the tab on the task.
@MainActor
struct TaskTimerTests {
    private func rig(defaults: UserDefaults = ReminderFixture.defaults(on: false)) async -> ReminderFixture.Rig {
        let rig = await ReminderFixture.rig(await CalendarFixture.source(), at: CalendarFixture.now, defaults: defaults)
        rig.module.visibilityChanged(.full)
        await rig.module.settle()
        return rig
    }

    private func task(_ module: CalendarModule, _ title: String) throws -> AgendaItem {
        try #require(module.agenda.first { $0.title == title })
    }

    @Test func aDurationIsTwentyFiveMinutesUntilSetAndIsKeptPerReminder() async {
        let defaults = ReminderFixture.defaults(on: false)
        let rig = await rig(defaults: defaults)
        #expect(rig.module.duration(for: "t1") == 25)
        rig.module.setDuration(10, for: "t1")
        #expect(rig.module.duration(for: "t1") == 10)
        #expect(rig.module.duration(for: "t2") == 25)
        #expect(CalendarModule.durationChoices == [5, 10, 15, 25, 45, 60])
        let again = await self.rig(defaults: defaults)
        #expect(again.module.duration(for: "t1") == 10)
        #expect((defaults.dictionary(forKey: CalendarModule.Keys.durations) as? [String: Int]) == ["t1": 10])
    }

    @Test func playStartsTheTimerForTheTasksDurationLabelledWithItsTitle() async throws {
        let rig = await rig()
        rig.module.setDuration(45, for: "t1")
        let result = rig.module.startTimer(for: try task(rig.module, "Send notes"))
        #expect(result == .started)
        #expect(rig.shell.timerStarts == [.init(minutes: 45, label: "Send notes", originID: "t1")])
        #expect(rig.module.timerBusyID == nil)
    }

    @Test func aBusyTimerShowsTimerBusyOnTheRowBriefly() async throws {
        let rig = await rig()
        rig.shell.timerResult = .busy
        #expect(rig.module.startTimer(for: try task(rig.module, "Send notes")) == .busy)
        #expect(rig.module.timerBusyID == "t1")
        #expect(rig.scheduler.pending.map(\.delay) == [CalendarModule.busyNoticeLife])
        rig.scheduler.fire()
        #expect(rig.module.timerBusyID == nil)
    }

    @Test func theRowMenuStartsTheTimerWithTheRowsDuration() async throws {
        let rig = await rig()
        rig.module.setDuration(10, for: "t1")
        let subject = AgendaMenuSubject(try task(rig.module, "Send notes"))
        let entry = try #require(rig.module.menuEntries(for: subject).first { $0.action == .startTimer })
        #expect(entry.title == "Start Timer (10 min)")
        #expect(entry.enabled)
        rig.module.perform(.startTimer, on: subject)
        #expect(rig.shell.timerStarts == [.init(minutes: 10, label: "Send notes", originID: "t1")])
    }

    @Test func eventsHaveNoTimerEntry() async throws {
        let rig = await rig()
        let standup = try #require(rig.module.agenda.first { $0.title == "Standup" })
        #expect(!rig.module.menuEntries(for: AgendaMenuSubject(standup)).contains { $0.action == .startTimer })
    }

    @Test func theFinishOpensTheTabOnTheTasksDay() async {
        let rig = await rig()
        rig.module.visibilityChanged(.hidden)
        rig.module.timerFinished(originID: "t3")
        rig.module.visibilityChanged(.full)
        await rig.module.settle()
        #expect(rig.module.isSelected(CalendarFixture.date(7)))
        #expect(rig.module.highlightedID == "t3")
    }

    @Test func anOverdueTaskIsHighlightedOnToday() async {
        let rig = await rig()
        rig.module.visibilityChanged(.hidden)
        rig.module.timerFinished(originID: "t2")
        rig.module.visibilityChanged(.full)
        await rig.module.settle()
        #expect(rig.module.isSelectedToday)
        #expect(rig.module.highlightedID == "t2")
    }

    @Test func aTaskThatIsGoneOpensTheDay() async {
        let rig = await rig()
        rig.module.select(CalendarFixture.date(7))
        rig.module.visibilityChanged(.hidden)
        rig.module.timerFinished(originID: "deleted")
        rig.module.visibilityChanged(.full)
        await rig.module.settle()
        #expect(rig.module.isSelectedToday)
        #expect(rig.module.highlightedID == nil)
    }

    @Test func aFinishWhileTheTabIsShownHighlightsAtOnce() async {
        let rig = await rig()
        rig.module.timerFinished(originID: "t1")
        await rig.module.settle()
        #expect(rig.module.highlightedID == "t1")
    }
}

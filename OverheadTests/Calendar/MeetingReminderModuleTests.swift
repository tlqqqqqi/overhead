import AppKit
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

/// Meeting reminders wired into the module: its own horizon fetch while the tab
/// is hidden, a delay scheduler separate from the wall clock, refreshes on system changes.
@MainActor
struct MeetingReminderModuleTests {
    private static let start = CalendarFixture.date(5, 10, 30)

    private func source(_ events: [CalendarEvent]? = nil, events access: CalendarAccess = .full) async -> FakeCalendarSource {
        await CalendarFixture.source(
            events: access,
            eventList: events ?? [CalendarFixture.event("m1", "Standup", hour: 10, hours: 1)
                .moved(to: Self.start)]
        )
    }

    @Test func peeksTenMinutesBeforeAndAtTheStartWhileTheTabIsHidden() async throws {
        let rig = await ReminderFixture.rig(await source(), at: CalendarFixture.now)
        #expect(rig.scheduler.pending.map(\.delay) == [20 * 60])

        rig.clock.now = Self.start - 600
        rig.scheduler.fire()
        let soon = try #require(rig.shell.peeks.last)
        #expect(soon.text == "Standup in 10 min")
        #expect(soon.section == .calendar)
        #expect(rig.scheduler.pending.map(\.delay) == [600])

        rig.clock.now = Self.start
        rig.scheduler.fire()
        #expect(rig.shell.peeks.map(\.text) == ["Standup in 10 min", "Standup now"])
        // A still-queued "in 10 min" is withdrawn at the start.
        #expect(rig.shell.withdrawn == [soon.key])
        #expect(rig.scheduler.pending.isEmpty)
    }

    @Test func turnedOffItNeitherFetchesNorPeeks() async {
        let source = await source()
        let rig = await ReminderFixture.rig(source, at: Self.start - 600, defaults: ReminderFixture.defaults(on: false))
        rig.scheduler.fire()
        #expect(rig.shell.peeks.isEmpty)
        #expect(rig.scheduler.pending.isEmpty)
        #expect(await source.eventFetches == 0)
    }

    @Test func withoutFullEventsAccessNothingPeeks() async {
        let rig = await ReminderFixture.rig(await source(events: .denied), at: Self.start - 600)
        rig.scheduler.fire()
        #expect(rig.shell.peeks.isEmpty)
        #expect(rig.scheduler.pending.isEmpty)
    }

    @Test func wakingAfterBothMomentsPeeksTheStartOnlyWithinAMinute() async {
        let rig = await ReminderFixture.rig(await source(), at: CalendarFixture.now)
        // Asleep across 10:20 and 10:30; the delay timer did not fire. Woken at 10:30:40.
        rig.clock.now = Self.start + 40
        rig.workspace.post(name: NSWorkspace.didWakeNotification, object: nil)
        await spin { rig.shell.peeks.count >= 1 }
        await rig.module.settle()
        #expect(rig.shell.peeks.map(\.text) == ["Standup now"])
    }

    @Test func wakingMoreThanAMinuteAfterTheStartStaysQuiet() async throws {
        let source = await source()
        let rig = await ReminderFixture.rig(source, at: CalendarFixture.now)
        rig.clock.now = Self.start + 120
        rig.workspace.post(name: NSWorkspace.didWakeNotification, object: nil)
        await spin { await source.eventFetches >= 2 }
        await rig.module.settle()
        #expect(rig.shell.peeks.isEmpty)
    }

    @Test func aClockJumpPastTheTenMinuteMomentSkipsIt() async {
        let source = await source()
        let rig = await ReminderFixture.rig(source, at: CalendarFixture.now)
        rig.clock.now = Self.start - 300
        rig.center.post(name: .NSSystemClockDidChange, object: nil)
        await spin { await source.eventFetches >= 2 }
        await rig.module.settle()
        #expect(rig.shell.peeks.isEmpty)
        #expect(rig.scheduler.pending.map(\.delay) == [300])
    }

    @Test func aTimeZoneChangeAndTheDayRolloverFetchTheHorizonAgain() async {
        let source = await source()
        let rig = await ReminderFixture.rig(source, at: CalendarFixture.now)
        #expect(await source.eventFetches == 1)
        rig.center.post(name: .NSSystemTimeZoneDidChange, object: nil)
        await spin { await source.eventFetches >= 2 }
        rig.center.post(name: .NSCalendarDayChanged, object: nil)
        await spin { await source.eventFetches >= 3 }
        #expect(await source.eventFetches == 3)
    }

    @Test func aDeletedMeetingWithdrawsItsQueuedPeekAndNeverPeeksAtItsStart() async throws {
        let source = await source()
        let rig = await ReminderFixture.rig(source, at: Self.start - 600)
        let soon = try #require(rig.shell.peeks.last)
        await source.update { $0.eventList = [] }
        source.postChange()
        await spin { rig.shell.withdrawn == [soon.key] }
        #expect(rig.shell.withdrawn == [soon.key])
        #expect(rig.scheduler.pending.isEmpty)
        rig.clock.now = Self.start
        rig.scheduler.fire()
        #expect(rig.shell.peeks.count == 1)
    }

    @Test func aMovedMeetingPeeksAtItsNewTime() async throws {
        let source = await source()
        let rig = await ReminderFixture.rig(source, at: CalendarFixture.now)
        let later = Self.start + 3600
        await source.update { $0.eventList = [CalendarFixture.event("m1", "Standup", hour: 11).moved(to: later)] }
        source.postChange()
        await spin { rig.scheduler.pending.map(\.delay) == [later.timeIntervalSince(CalendarFixture.now) - 600] }
        #expect(rig.scheduler.pending.map(\.delay) == [later.timeIntervalSince(CalendarFixture.now) - 600])
    }

    @Test func aMomentPeeksOnceAcrossARelaunchTheSameDay() async {
        let defaults = ReminderFixture.defaults()
        let first = await ReminderFixture.rig(await source(), at: Self.start - 600, defaults: defaults)
        #expect(first.shell.peeks.map(\.text) == ["Standup in 10 min"])
        // Overhead relaunched 20 s later.
        let second = await ReminderFixture.rig(await source(), at: Self.start - 580, defaults: defaults)
        #expect(second.shell.peeks.isEmpty)
        #expect(second.scheduler.pending.map(\.delay) == [580])
    }

    @Test func severalMeetingsAtOneMomentPeekOnceAndOpenTheDay() async throws {
        let events = ["Standup", "Review", "Sync"].enumerated().map { i, title in
            CalendarFixture.event("m\(i)", title, hour: 10).moved(to: Self.start)
        }
        let rig = await ReminderFixture.rig(await source(events), at: Self.start)
        let peek = try #require(rig.shell.peeks.last)
        #expect(rig.shell.peeks.map(\.text) == ["3 meetings now"])
        #expect(peek.section == .calendar)
        rig.module.visibilityChanged(.full)
        await rig.module.settle()
        #expect(rig.module.isSelectedToday)
        #expect(rig.module.highlightedID == nil)
    }

    @Test func hoveringAMeetingPeekOpensTheTabOnThatEvent() async throws {
        // A meeting tomorrow at 00:05, peeked at 23:55 today.
        let tomorrow = CalendarFixture.date(6, 0, 5)
        let event = CalendarFixture.event("m1", "Late call", day: 6, hour: 0).moved(to: tomorrow)
        let rig = await ReminderFixture.rig(await source([event]), at: tomorrow - 600)
        #expect(rig.shell.peeks.map(\.text) == ["Late call in 10 min"])
        rig.module.visibilityChanged(.full)
        await rig.module.settle()
        #expect(rig.module.isSelected(tomorrow))
        #expect(rig.module.highlightedID == CalendarMapping.id(of: event.key))
        // Leaving the tab drops the highlight.
        rig.module.visibilityChanged(.hidden)
        #expect(rig.module.highlightedID == nil)
    }
}

extension CalendarEvent {
    /// The same event starting at `start` (an hour long), with the occurrence key following.
    func moved(to start: Date) -> CalendarEvent {
        CalendarEvent(key: OccurrenceKey(eventID: key.eventID, occurrence: start), title: title, start: start,
                      end: start + 3600, isAllDay: isAllDay, calendarID: calendarID, color: color,
                      location: location, url: url, notes: notes)
    }
}

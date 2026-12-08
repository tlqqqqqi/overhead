import Foundation
import Testing
@testable import Overhead

/// Calendar in Settings: its two meeting peeks are notices, and they are the meeting
/// reminders' only switch (the old key migrates into them); turning them on later does not peek
/// a moment already due; how long before a meeting the first peek comes is a value in Settings.
@MainActor
struct CalendarSettingsTests {
    private static let start = CalendarFixture.date(5, 10, 30)

    private func source() async -> FakeCalendarSource {
        await CalendarFixture.source(
            events: .full,
            eventList: [CalendarFixture.event("m1", "Standup", hour: 10, hours: 1).moved(to: Self.start)]
        )
    }

    private func rig(at now: Date, defaults: UserDefaults = scratchDefaults(),
                     prepare: (SettingsStore) -> Void = { _ in }) async -> ReminderFixture.Rig {
        await ReminderFixture.rig(await source(), at: now, defaults: defaults, prepare: prepare)
    }

    @Test func itDeclaresTheTwoMeetingPeeks() async {
        let notices = await rig(at: CalendarFixture.now).module.notices
        #expect(notices.map(\.id) == ["calendar.meetingSoon", "calendar.meetingNow"])
        #expect(notices.allSatisfy { $0.kind == .peek && $0.defaultOn })
    }

    @Test func eachPeekCarriesItsNotice() async {
        let rig = await rig(at: CalendarFixture.now)
        rig.clock.now = Self.start - 600
        rig.scheduler.fire()
        rig.clock.now = Self.start
        rig.scheduler.fire()
        #expect(rig.shell.peeks.map(\.notice) == ["calendar.meetingSoon", "calendar.meetingNow"])
    }

    @Test(arguments: [nil, true, false] as [Bool?])
    func theOldReminderSwitchMovesIntoTheNotices(legacy: Bool?) async {
        let defaults = scratchDefaults()
        if let legacy { defaults.set(legacy, forKey: CalendarModule.Keys.meetingReminders) }
        let rig = await rig(at: CalendarFixture.now, defaults: defaults)
        let overrides = rig.shell.settings.document.noticeOverrides
        #expect(overrides["calendar.meetingSoon"] == legacy)
        #expect(overrides["calendar.meetingNow"] == legacy)
    }

    @Test func turningTheNoticesOnLaterDoesNotPeekAMomentAlreadyDue() async {
        let rig = await rig(at: Self.start - 590) { settings in
            settings.setNotice("calendar.meetingSoon", on: false)
            settings.setNotice("calendar.meetingNow", on: false)
        }
        #expect(rig.scheduler.pending.isEmpty)
        rig.shell.settings.setNotice("calendar.meetingSoon", on: true)
        await rig.module.settle()
        #expect(rig.shell.peeks.isEmpty, "turning it on is a silent baseline")
        #expect(rig.scheduler.pending.map(\.delay) == [590])
        rig.clock.now = Self.start
        rig.scheduler.fire()
        #expect(rig.shell.peeks.map(\.text) == ["Standup now"])
    }

    @Test func theReminderLeadReadsAndWritesThroughTheStore() async {
        let rig = await rig(at: CalendarFixture.now)
        #expect(rig.module.reminderMinutes == 10)
        rig.module.reminderMinutes = 5
        #expect(rig.shell.settings.int(CalendarModule.reminderMinutesKey) == 5)
        await rig.module.settle()
        rig.clock.now = Self.start - 300
        rig.scheduler.fire()
        #expect(rig.shell.peeks.map(\.text) == ["Standup in 5 min"])
    }

    @Test func itHasASettingsPage() async {
        #expect(await rig(at: CalendarFixture.now).module.settingsContent != nil)
    }
}

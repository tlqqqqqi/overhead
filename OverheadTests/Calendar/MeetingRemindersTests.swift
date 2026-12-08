import Foundation
import Testing
@testable import Overhead

/// The meeting reminder rules with a manual wall clock. Synthetic meetings only.
struct MeetingRemindersTests {
    /// 09:00 on a fixed day, in seconds since 1970 (zone does not matter to the rules).
    private static let nine = Date(timeIntervalSince1970: 2_000_000_000)

    private static func meeting(_ id: String, _ title: String = "Standup", at start: Date = nine,
                                allDay: Bool = false) -> MeetingEvent {
        MeetingEvent(id: id, title: title, start: start, allDay: allDay)
    }

    private static func rules(_ events: [MeetingEvent], now: Date, fired: [String: Date] = [:]) -> MeetingReminders {
        var rules = MeetingReminders(fired: fired)
        _ = rules.setEvents(events, now: now)
        return rules
    }

    @Test func tenMinutesBeforeAndAtTheStartEachPeekOnce() {
        var rules = Self.rules([Self.meeting("e1")], now: Self.nine - 3600)
        #expect(rules.nextMoment(after: Self.nine - 3600) == Self.nine - 600)

        let soon = rules.due(at: Self.nine - 600)
        #expect(soon.peeks.map(\.text) == ["Standup in 10 min"])
        #expect(soon.peeks.first?.moment == .soon)
        #expect(soon.peeks.first?.eventIDs == ["e1"])
        #expect(rules.due(at: Self.nine - 590).peeks.isEmpty)
        #expect(rules.nextMoment(after: Self.nine - 590) == Self.nine)

        let start = rules.due(at: Self.nine + 1)
        #expect(start.peeks.map(\.text) == ["Standup now"])
        #expect(rules.due(at: Self.nine + 2).peeks.isEmpty)
        #expect(rules.nextMoment(after: Self.nine + 2) == nil)
    }

    @Test func aWallClockJumpPastTheTenMinuteMomentSkipsIt() {
        var rules = Self.rules([Self.meeting("e1")], now: Self.nine - 3600)
        // The clock jumps from 08:00 to 08:52: the 08:50 moment is two minutes late.
        #expect(rules.due(at: Self.nine - 480).peeks.isEmpty)
        #expect(rules.nextMoment(after: Self.nine - 480) == Self.nine)
        #expect(rules.due(at: Self.nine).peeks.map(\.text) == ["Standup now"])
    }

    @Test func anEventFirstSeenUnderTenMinutesAwayGetsOnlyTheStartPeek() {
        var rules = Self.rules([Self.meeting("e1")], now: Self.nine - 300)
        #expect(rules.due(at: Self.nine - 300).peeks.isEmpty)
        #expect(rules.due(at: Self.nine).peeks.map(\.moment) == [.now])
    }

    @Test func afterSleepAStartPeekFiresOnlyWithinSixtySecondsOfTheStart() {
        var late = Self.rules([Self.meeting("e1")], now: Self.nine - 3600)
        // Asleep across both moments; woken 50 s after the start.
        #expect(late.due(at: Self.nine + 50).peeks.map(\.text) == ["Standup now"])

        var tooLate = Self.rules([Self.meeting("e1")], now: Self.nine - 3600)
        #expect(tooLate.due(at: Self.nine + 61).peeks.isEmpty)
        #expect(tooLate.nextMoment(after: Self.nine + 61) == nil)
    }

    @Test func meetingsAtOneMomentGiveOnePeek() {
        let events = [Self.meeting("e1"), Self.meeting("e2", "Review"), Self.meeting("e3", "Sync"),
                      Self.meeting("e4", "Later", at: Self.nine + 1800)]
        var rules = Self.rules(events, now: Self.nine - 3600)
        let soon = rules.due(at: Self.nine - 600).peeks
        #expect(soon.map(\.text) == ["3 meetings in 10 min"])
        #expect(Set(soon[0].eventIDs) == ["e1", "e2", "e3"])
        let now = rules.due(at: Self.nine).peeks
        #expect(now.map(\.text) == ["3 meetings now"])
        #expect(now[0].key != soon[0].key)
    }

    @Test func aQueuedTenMinutePeekIsWithdrawnAtTheStart() {
        var rules = Self.rules([Self.meeting("e1")], now: Self.nine - 3600)
        let soon = rules.due(at: Self.nine - 600).peeks
        let start = rules.due(at: Self.nine)
        #expect(start.withdraw == soon.map(\.key))
        #expect(rules.due(at: Self.nine + 5).withdraw.isEmpty)
    }

    @Test func aDeletedOccurrenceDropsItsPendingPeeksAndWithdrawsAQueuedOne() {
        var rules = Self.rules([Self.meeting("e1"), Self.meeting("e2", "Review", at: Self.nine + 3600)],
                               now: Self.nine - 3600)
        let soon = rules.due(at: Self.nine - 600).peeks
        let withdrawn = rules.setEvents([Self.meeting("e2", "Review", at: Self.nine + 3600)], now: Self.nine - 300)
        #expect(withdrawn == soon.map(\.key))
        #expect(rules.due(at: Self.nine).peeks.isEmpty)
        #expect(rules.nextMoment(after: Self.nine - 300) == Self.nine + 3000)
    }

    @Test func aMovedOccurrencePeeksAtItsNewTimeOnly() {
        var rules = Self.rules([Self.meeting("e1")], now: Self.nine - 3600)
        let soon = rules.due(at: Self.nine - 600).peeks
        // Moved an hour later: the queued "in 10 min" goes, the old start never peeks.
        let withdrawn = rules.setEvents([Self.meeting("e1", at: Self.nine + 3600)], now: Self.nine - 300)
        #expect(withdrawn == soon.map(\.key))
        #expect(rules.due(at: Self.nine).peeks.isEmpty)
        #expect(rules.due(at: Self.nine + 3000).peeks.map(\.text) == ["Standup in 10 min"])
        #expect(rules.due(at: Self.nine + 3600).peeks.map(\.text) == ["Standup now"])
    }

    @Test func allDayEventsNeverPeek() {
        var rules = Self.rules([Self.meeting("a1", "Holiday", allDay: true)], now: Self.nine - 3600)
        #expect(rules.nextMoment(after: Self.nine - 3600) == nil)
        #expect(rules.due(at: Self.nine - 600).peeks.isEmpty)
        #expect(rules.due(at: Self.nine).peeks.isEmpty)
    }

    @Test func oncePerMomentSurvivesARelaunchThroughTheFiredRecord() {
        var first = Self.rules([Self.meeting("e1")], now: Self.nine - 700)
        #expect(first.due(at: Self.nine - 600).peeks.count == 1)
        // Relaunched 20 s later with the saved record: the same moment does not peek again.
        var second = Self.rules([Self.meeting("e1")], now: Self.nine - 580, fired: first.fired)
        #expect(second.due(at: Self.nine - 580).peeks.isEmpty)
        #expect(second.due(at: Self.nine).peeks.map(\.moment) == [.now])
    }

    @Test func theFiredRecordIsPrunedAfterADay() {
        var rules = Self.rules([Self.meeting("e1")], now: Self.nine - 700)
        _ = rules.due(at: Self.nine - 600)
        _ = rules.due(at: Self.nine)
        #expect(rules.fired.count == 2)
        rules.prune(now: Self.nine + 86_400 + 1)
        #expect(rules.fired.isEmpty)
    }

    @Test func anUntitledMeetingIsCalledMeeting() {
        var rules = Self.rules([Self.meeting("e1", "  ")], now: Self.nine - 700)
        #expect(rules.due(at: Self.nine - 600).peeks.map(\.text) == ["Meeting in 10 min"])
    }
}

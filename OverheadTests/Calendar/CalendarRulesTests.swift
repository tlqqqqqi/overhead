import Foundation
import Testing
@testable import Overhead

private let berlin: Calendar = {
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = TimeZone(identifier: "Europe/Berlin")!
    return cal
}()

private func at(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 0, _ min: Int = 0) -> Date {
    berlin.date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: min))!
}

private func event(_ id: String, _ start: Date, _ end: Date, allDay: Bool = false) -> AgendaInputEvent {
    AgendaInputEvent(id: id, title: id, start: start, end: end, allDay: allDay)
}

private func task(_ id: String, _ y: Int, _ m: Int, _ d: Int, _ h: Int? = nil, done: Bool = false) -> AgendaInputTask {
    AgendaInputTask(id: id, title: id,
                    due: DateComponents(year: y, month: m, day: d, hour: h, minute: h == nil ? nil : 0),
                    done: done)
}

struct AgendaBuilderTests {
    private func rows(_ day: Date, _ events: [AgendaInputEvent] = [], _ tasks: [AgendaInputTask] = [],
                      now: Date) -> [AgendaRow] {
        AgendaBuilder.rows(for: day, events: events, tasks: tasks, calendar: berlin, now: now)
    }

    @Test func timedTaskFromEarlierTodayIsOverdueAndStaysInTimeOrder() {
        let now = at(2026, 12, 5, 11)
        let r = rows(now, [event("standup", at(2026, 12, 5, 10), at(2026, 12, 5, 10, 30))],
                     [task("call", 2026, 12, 5, 9), task("later", 2026, 12, 5, 15)], now: now)
        #expect(r.map(\.id) == ["call", "standup", "later"])
        #expect(r.map(\.overdue) == [true, false, false])
    }

    @Test func taskFromYesterdayShowsOnTodayOnlyAsOverdueFirst() {
        let now = at(2026, 12, 5, 11)
        let tasks = [task("old", 2026, 12, 4), task("today", 2026, 12, 5), task("doneOld", 2026, 12, 3, done: true)]
        let today = rows(now, [event("allday", at(2026, 12, 5), at(2026, 12, 6), allDay: true),
                               event("meet", at(2026, 12, 5, 9), at(2026, 12, 5, 10))], tasks, now: now)
        #expect(today.map(\.id) == ["old", "allday", "today", "meet"])
        #expect(today.first?.overdue == true)
        #expect(today.first?.timed == false)
        let tomorrow = rows(at(2026, 12, 6), [], tasks, now: now)
        #expect(tomorrow.isEmpty)
        let yesterday = rows(at(2026, 12, 4), [], tasks, now: now)
        #expect(yesterday.map(\.id) == ["old"])
    }

    @Test func multiDayEventShowsOnEveryDayItOverlaps() {
        let now = at(2026, 12, 1)
        let trip = event("trip", at(2026, 12, 5, 18), at(2026, 12, 7, 9))
        for d in 5...7 { #expect(rows(at(2026, 12, d), [trip], now: now).map(\.id) == ["trip"]) }
        #expect(rows(at(2026, 12, 4), [trip], now: now).isEmpty)
        #expect(rows(at(2026, 12, 8), [trip], now: now).isEmpty)
    }

    @Test func eventEndingAtMidnightIsNotOnTheNextDay() {
        let now = at(2026, 12, 1)
        let late = event("late", at(2026, 12, 5, 22), at(2026, 12, 6))
        let allDay = event("holiday", at(2026, 12, 5), at(2026, 12, 6), allDay: true)
        #expect(rows(at(2026, 12, 5), [late, allDay], now: now).map(\.id) == ["holiday", "late"])
        #expect(rows(at(2026, 12, 6), [late, allDay], now: now).isEmpty)
    }

    @Test func duplicatesCollapseByRowKey() {
        let now = at(2026, 12, 1)
        let e = event("a", at(2026, 12, 5, 9), at(2026, 12, 5, 10))
        #expect(rows(at(2026, 12, 5), [e, e], now: now).count == 1)
    }

    @Test(arguments: [(3, 29, 23), (10, 25, 25)])
    func dstDayBoundaries(month: Int, day: Int, hours: Int) {
        let now = at(2026, 1, 1)
        let (start, end) = AgendaBuilder.bounds(of: at(2026, month, day, 12), calendar: berlin)
        #expect(end.timeIntervalSince(start) == Double(hours) * 3600)
        let lateEvent = event("late", at(2026, month, day, 23), at(2026, month, day + 1))
        #expect(rows(at(2026, month, day), [lateEvent], now: now).count == 1)
        #expect(rows(at(2026, month, day + 1), [lateEvent], now: now).isEmpty)
    }
}

struct MonthGridTests {
    @Test func monthStartingOnSundayHasSixBlanksBeforeTheFirst() {
        // 2026-03-01 is a Sunday.
        let g = MonthGrid(month: at(2026, 3, 10), calendar: berlin, now: at(2026, 3, 10))
        #expect(g.weeks.first?.prefix(6).allSatisfy { $0 == nil } == true)
        #expect(g.weeks.first?[6]?.day == 1)
        #expect(g.weeks.flatMap { $0 }.compactMap { $0 }.count == 31)
        #expect(g.weeks.allSatisfy { $0.count == 7 })
        let dst = g.weeks.flatMap { $0 }.compactMap { $0 }.first { $0.day == 29 }!
        #expect(berlin.component(.day, from: dst.date) == 29)
        #expect(g.weeks.flatMap { $0 }.compactMap { $0 }.first { $0.isToday }?.day == 10)
    }

    @Test func monthStartingOnMondayHasNoBlanks() {
        // 2026-06-01 is a Monday.
        let g = MonthGrid(month: at(2026, 6, 1), calendar: berlin, now: at(2026, 1, 1))
        #expect(g.weeks.first?.first??.day == 1)
        #expect(g.weeks.last?.last! == nil)
    }

    @Test func dotsMarkDaysWithEventsOrTasks() {
        let events = [event("trip", at(2026, 10, 24, 20), at(2026, 10, 26, 0))]
        let tasks = [task("t", 2026, 10, 2), task("x", 2026, 10, 3, done: true)]
        let g = MonthGrid(month: at(2026, 10, 1), calendar: berlin, now: at(2026, 1, 1),
                          events: events, tasks: tasks)
        let dotted = g.weeks.flatMap { $0 }.compactMap { $0 }.filter(\.hasDot).map(\.day)
        #expect(dotted == [2, 24, 25])
    }
}

struct MeetingLinkTests {
    private func url(_ s: String) -> URL { URL(string: s)! }

    @Test func urlFieldWinsThenLocationThenNotes() {
        #expect(MeetingLink.find(url: url("https://zoom.us/j/1"), location: "https://meet.google.com/abc",
                                 notes: nil) == url("https://zoom.us/j/1"))
        #expect(MeetingLink.find(url: nil, location: "Room 4, https://meet.google.com/abc-defg",
                                 notes: "https://zoom.us/j/2") == url("https://meet.google.com/abc-defg"))
        #expect(MeetingLink.find(url: nil, location: "", notes: "Agenda https://example.com\nJoin: https://us02web.zoom.us/j/9?pwd=x")
                == url("https://us02web.zoom.us/j/9?pwd=x"))
    }

    @Test(arguments: ["https://teams.microsoft.com/l/x", "https://teams.live.com/meet/1",
                      "https://facetime.apple.com/join#v=1", "https://acme.webex.com/meet/a",
                      "https://webex.com/x", "https://ZOOM.US/j/3"])
    func knownHostsAccepted(_ s: String) {
        #expect(MeetingLink.find(url: url(s), location: nil, notes: nil) != nil)
    }

    @Test(arguments: ["https://zoom.us.evil.com/j/1", "https://evilzoom.us/j/1", "http://zoom.us/j/1",
                      "https://meet.google.com.evil.com/x", "https://example.com/zoom.us"])
    func lookalikesAndHttpRejected(_ s: String) {
        #expect(MeetingLink.find(url: url(s), location: s, notes: s) == nil)
    }
}

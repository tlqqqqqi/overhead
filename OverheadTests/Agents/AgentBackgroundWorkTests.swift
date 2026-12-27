import Foundation
import Testing
@testable import Overhead

struct CronScheduleTests {
    static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()

    /// Friday 2026-12-25, UTC.
    static func at(_ hour: Int, _ minute: Int, _ second: Int = 0, day: Int = 25) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute, second: second))!
    }

    static func next(_ text: String, after date: Date, within limit: TimeInterval = 86_400) -> Date? {
        CronSchedule(text)?.next(after: date, within: limit, calendar: calendar)
    }

    @Test func theNextMatchingMinuteIsFound() {
        #expect(Self.next("30 15 25 12 *", after: Self.at(15, 0, 20)) == Self.at(15, 30))
        #expect(Self.next("*/5 * * * *", after: Self.at(15, 0)) == Self.at(15, 5))
        #expect(Self.next("7,40-42 * * * *", after: Self.at(15, 7)) == Self.at(15, 40))
        #expect(Self.next("0 9 * * 1-5", after: Self.at(10, 0), within: 4 * 86_400) == Self.at(9, 0, day: 28))
        #expect(Self.next("0 0 * * 7", after: Self.at(10, 0), within: 4 * 86_400) == Self.at(0, 0, day: 27))
    }

    @Test func aDayAndAWeekdayTogetherMeanEither() {
        #expect(Self.next("0 0 31 * 6", after: Self.at(10, 0), within: 9 * 86_400) == Self.at(0, 0, day: 26))
    }

    @Test func nothingPastTheLimit() {
        #expect(Self.next("30 15 * * *", after: Self.at(15, 0), within: 1_799) == nil)
        #expect(Self.next("30 15 * * *", after: Self.at(15, 0), within: 1_800) == Self.at(15, 30))
    }

    @Test(arguments: ["", "* * * *", "60 * * * *", "* * 0 * *", "a * * * *", "*/0 * * * *", "5-1 * * * *", "1, * * * *", "@daily"])
    func whatIsNotACronIsNil(_ text: String) {
        #expect(CronSchedule(text) == nil)
    }
}

struct AgentBackgroundWorkTests {
    static let key = AgentSessions.SessionID(agent: .claude, sessionId: "s")

    /// A Claude hook line as the bridge sends it.
    static func message(_ event: String, tasks: String? = nil, crons: String? = nil) throws -> HookMessage {
        let extra = (tasks.map { #","background_tasks":\#($0)"# } ?? "") + (crons.map { #","session_crons":\#($0)"# } ?? "")
        let native = #"{"session_id":"s","cwd":"/p","hook_event_name":"\#(event)","prompt":"Go","tool_name":"Bash"\#(extra)}"#
        let line = #"{"v":1,"mode":"event","agent":"claude","id":"0123456789abcdef0123456789abcdef","pid":42,"event":\#(native)}"#
        return try #require(HookMessage.decode(Data(line.utf8)))
    }

    static let running = #"[{"id":"a","type":"shell","status":"running","description":"d","command":"secret"}]"#

    @Test func theArraysAreReducedToACountAndATime() throws {
        let stop = try Self.message("Stop", tasks: #"[{"id":"a","status":"running"},{"id":"b","status":"completed"},{"id":"c"}]"#,
                                    crons: #"[{"id":"x","schedule":"* * * * *","recurring":true},{"id":"y","schedule":"bad"}]"#)
        #expect(stop.backgroundTasks == 2)
        #expect((0...60).contains(try #require(stop.wakeUp).due.timeIntervalSinceNow))
        #expect(try Self.message("Stop").backgroundTasks == nil)
        #expect(try Self.message("Stop", tasks: "[]").backgroundTasks == 0)
        #expect(!String(describing: try Self.message("Stop", tasks: Self.running)).contains("secret"))
    }

    @Test func aTurnThatEndsWithARunningTaskLeavesWorkUntilAStopWithoutOne() throws {
        var sessions = AgentSessions()
        _ = sessions.receive(try Self.message("UserPromptSubmit"), now: 0)
        _ = sessions.receive(try Self.message("Stop", tasks: Self.running), now: 10)
        #expect(sessions.background[Self.key]?.work == AgentBackgroundWork(tasks: 1, since: 10))
        // The finished session leaves the list; its work stays known.
        _ = sessions.prune(now: 200) { _ in true }
        #expect(sessions.sessions.isEmpty)
        #expect(sessions.background.count == 1)
        // The task ended and woke the agent: at work, then done.
        _ = sessions.receive(try Self.message("PreToolUse"), now: 300)
        #expect(sessions.background.isEmpty)
        #expect(sessions.unblocked(now: 300).count == 1)
        _ = sessions.receive(try Self.message("Stop", tasks: "[]", crons: "[]"), now: 310)
        #expect(sessions.background.isEmpty)
    }

    /// Claude Code starts a recurring task late by up to half the gap to its next run, 30 min at
    /// most; one that runs every five minutes, and a single one, on time.
    @Test(arguments: [("*/10 * * * *", true, 300.0), ("*/5 * * * *", true, 0), ("7,37 * * * *", true, 900),
                      ("0 * * * *", true, 1800), ("0 9 * * *", true, 1800), ("0 9 * * *", false, 0)])
    func aRecurringWakeUpMayComeLate(_ schedule: String, _ recurring: Bool, _ delay: TimeInterval) throws {
        let wakeUp = try #require(HookMessage.wakeUp([["schedule": schedule, "recurring": recurring]], after: CronScheduleTests.at(15, 1)))
        #expect(wakeUp.delay == delay)
    }

    @Test func theFirstWakeUpWithinADayIsKept() throws {
        let from = CronScheduleTests.at(15, 1)
        let calendar = Calendar.current
        let hour = calendar.component(.hour, from: from), minute = calendar.component(.minute, from: from)
        let crons = [["schedule": "\(minute) \((hour + 9) % 24) * * *", "recurring": false], ["schedule": "\(minute) \((hour + 5) % 24) * * *", "recurring": false]]
        #expect(try #require(HookMessage.wakeUp(crons, after: from)).due == from + 5 * 3600)
        #expect(HookMessage.wakeUp([["schedule": "bad"]], after: from) == nil)
    }

    @Test func aSubagentThatStopsLaterUpdatesTheCountNotTheTurnsEnd() throws {
        var sessions = AgentSessions()
        _ = sessions.receive(try Self.message("Stop", tasks: #"[{"id":"a"},{"id":"b"}]"#), now: 10)
        _ = sessions.receive(try Self.message("SubagentStop", tasks: Self.running), now: 50)
        #expect(sessions.background[Self.key]?.work == AgentBackgroundWork(tasks: 1, since: 10))
        _ = sessions.receive(try Self.message("SubagentStop", tasks: "[]"), now: 60)
        #expect(sessions.background.isEmpty)
    }

    @Test func anEndedSessionOrAGoneProcessLeavesNothing() throws {
        var sessions = AgentSessions()
        _ = sessions.receive(try Self.message("Stop", tasks: Self.running), now: 10)
        _ = sessions.receive(try Self.message("SessionEnd"), now: 20)
        #expect(sessions.background.isEmpty)
        _ = sessions.receive(try Self.message("Stop", tasks: Self.running), now: 30)
        _ = sessions.prune(now: 31) { _ in false }
        #expect(sessions.background.isEmpty)
    }

    @Test func aSessionWaitingForAnApprovalIsNotUnblocked() {
        var sessions = AgentSessions()
        _ = sessions.receive(agentHook("PermissionRequest", mode: .permission, id: "a", tool: "Bash", summary: "ls"), now: 0)
        #expect(sessions.working.count == 1)
        #expect(sessions.unblocked(now: 0).isEmpty)
    }
}

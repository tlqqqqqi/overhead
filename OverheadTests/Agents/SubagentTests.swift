import Foundation
import Testing
@testable import Overhead

/// A session's subagents: SubagentStart and SubagentStop nest them one level under the
/// session, the parent's Agent call names their task, their own tool calls name their step.
struct SubagentTests {
    /// The parent's Agent tool call, as the bridge decodes it.
    private func spawn(_ description: String, type: String?, session: String = "s1", useId: String) -> HookMessage {
        var message = agentHook("PreToolUse", session: session, tool: "Agent", summary: description, toolUseId: useId)
        message.toolSubagentType = type
        return message
    }

    @Test func aStartedSubagentIsNestedUnderItsSessionWithTheTaskItWasGiven() throws {
        var sessions = AgentSessions()
        _ = sessions.receive(agentHook("UserPromptSubmit", prompt: "Build it"), now: 0)
        _ = sessions.receive(spawn("Find timezone handling", type: "Explore", useId: "t1"), now: 1)
        _ = sessions.receive(agentHook("SubagentStart", subagentId: "a1", subagentType: "Explore"), now: 2)
        let session = try #require(sessions.sessions.first)
        #expect(session.subagents.map(\.id) == ["a1"])
        #expect(session.subagents.first?.type == "Explore")
        #expect(session.subagents.first?.task == "Find timezone handling")
        #expect(session.subagents.first?.state == .running)
    }

    @Test func aStopFinishesOnlyItsOwnSubagent() throws {
        var sessions = AgentSessions()
        _ = sessions.receive(agentHook("SubagentStart", subagentId: "a1", subagentType: "Explore"), now: 1)
        _ = sessions.receive(agentHook("SubagentStart", subagentId: "a2", subagentType: "Plan"), now: 2)
        _ = sessions.receive(agentHook("SubagentStop", subagentId: "a1", subagentType: "Explore"), now: 3)
        let session = try #require(sessions.sessions.first)
        #expect(session.subagents.map(\.state) == [.done, .running])
    }

    @Test func aStopForAnUnknownSubagentChangesNothing() throws {
        var sessions = AgentSessions()
        _ = sessions.receive(agentHook("SubagentStart", subagentId: "a1", subagentType: "Explore"), now: 1)
        _ = sessions.receive(agentHook("SubagentStop", subagentId: "zz", subagentType: "Explore"), now: 2)
        let session = try #require(sessions.sessions.first)
        #expect(session.subagents.map(\.id) == ["a1"])
        #expect(session.subagents.map(\.state) == [.running])
    }

    @Test func twoSubagentsOfOneTypeTakeTheirTasksInOrder() throws {
        var sessions = AgentSessions()
        _ = sessions.receive(spawn("FEAT-18: Convert picker", type: "general-purpose", useId: "t1"), now: 1)
        _ = sessions.receive(spawn("FEAT-19: subtitles", type: "general-purpose", useId: "t2"), now: 1)
        _ = sessions.receive(agentHook("SubagentStart", subagentId: "a1", subagentType: "general-purpose"), now: 2)
        _ = sessions.receive(agentHook("SubagentStart", subagentId: "a2", subagentType: "general-purpose"), now: 2)
        _ = sessions.receive(agentHook("SubagentStop", subagentId: "a2", subagentType: "general-purpose"), now: 3)
        let session = try #require(sessions.sessions.first)
        #expect(session.subagents.map(\.task) == ["FEAT-18: Convert picker", "FEAT-19: subtitles"])
        #expect(session.subagents.map(\.state) == [.running, .done])
    }

    @Test func aSubagentOfAnotherTypeDoesNotTakeTheTask() throws {
        var sessions = AgentSessions()
        _ = sessions.receive(spawn("Draft questions", type: "general-purpose", useId: "t1"), now: 1)
        _ = sessions.receive(agentHook("SubagentStart", subagentId: "a1", subagentType: "Explore"), now: 2)
        _ = sessions.receive(agentHook("SubagentStart", subagentId: "a2", subagentType: "general-purpose"), now: 2)
        let session = try #require(sessions.sessions.first)
        #expect(session.subagents.map(\.task) == [nil, "Draft questions"])
    }

    @Test func aSubagentsOwnToolCallIsWhatItRunsNow() throws {
        var sessions = AgentSessions()
        _ = sessions.receive(agentHook("SubagentStart", subagentId: "a1", subagentType: "Explore"), now: 1)
        _ = sessions.receive(agentHook("PreToolUse", tool: "Bash", summary: "rg -n Timezone", toolUseId: "u1", subagentId: "a1"), now: 2)
        let session = try #require(sessions.sessions.first)
        #expect(session.subagents.first?.current == "rg -n Timezone")
    }

    @Test func theTurnEndingFinishesEverySubagentStillShownRunning() throws {
        var sessions = AgentSessions()
        _ = sessions.receive(agentHook("SubagentStart", subagentId: "a1", subagentType: "Explore"), now: 1)
        _ = sessions.receive(agentHook("Stop"), now: 2)
        let session = try #require(sessions.sessions.first)
        #expect(session.subagents.map(\.state) == [.done])
    }

    @Test func aNewTurnStartsWithoutTheLastTurnsSubagents() throws {
        var sessions = AgentSessions()
        _ = sessions.receive(agentHook("SubagentStart", subagentId: "a1", subagentType: "Explore"), now: 1)
        _ = sessions.receive(agentHook("SubagentStop", subagentId: "a1", subagentType: "Explore"), now: 2)
        _ = sessions.receive(agentHook("Stop"), now: 3)
        _ = sessions.receive(agentHook("UserPromptSubmit", prompt: "Next"), now: 4)
        _ = sessions.receive(agentHook("SubagentStart", subagentId: "a2", subagentType: "Explore"), now: 5)
        let session = try #require(sessions.sessions.first)
        #expect(session.subagents.map(\.id) == ["a2"])
    }

    @Test func theAgentCallsSubagentTypeIsDecodedFromTheWire() throws {
        let event = #"{"session_id":"abc","cwd":"/tmp/p","hook_event_name":"PreToolUse","tool_name":"Agent","tool_use_id":"t1","tool_input":{"description":"Find timezone handling","prompt":"Look for every place...","subagent_type":"Explore"}}"#
        let line = #"{"v":1,"mode":"event","agent":"claude","id":"0123456789abcdef0123456789abcdef","pid":500,"event":"# + event + "}"
        let message = try #require(HookMessage.decode(Data(line.utf8)))
        #expect(message.toolSubagentType == "Explore")
        #expect(message.toolSummary == "Find timezone handling")
    }

    // MARK: Review

    @Test func aRepeatedStartIsIgnoredAndLeavesTheNextTaskToItsOwner() throws {
        var sessions = AgentSessions()
        _ = sessions.receive(spawn("Task A", type: "Explore", useId: "t1"), now: 1)
        _ = sessions.receive(spawn("Task B", type: "Explore", useId: "t2"), now: 1)
        _ = sessions.receive(agentHook("SubagentStart", subagentId: "A", subagentType: "Explore"), now: 2)
        _ = sessions.receive(agentHook("SubagentStart", subagentId: "A", subagentType: "Explore"), now: 2)
        _ = sessions.receive(agentHook("SubagentStart", subagentId: "B", subagentType: "Explore"), now: 2)
        _ = sessions.receive(agentHook("SubagentStop", subagentId: "A", subagentType: "Explore"), now: 3)
        let session = try #require(sessions.sessions.first)
        #expect(session.subagents.map(\.task) == ["Task A", "Task B"])
        #expect(session.subagents.first?.state == .done)
        #expect(session.steps.filter { $0.subagentId == "A" }.count == 1)
        #expect(!session.steps.contains { $0.subagentId == "A" && $0.state == .running })
    }

    @Test func aFailedSpawnLeavesNoTaskForTheNextOne() throws {
        var sessions = AgentSessions()
        _ = sessions.receive(spawn("Broken task", type: "Explore", useId: "t1"), now: 1)
        var failure = agentHook("PostToolUseFailure", tool: "Agent", summary: "Broken task", toolUseId: "t1")
        failure.toolSubagentType = "Explore"
        _ = sessions.receive(failure, now: 2)
        _ = sessions.receive(spawn("Good task", type: "Explore", useId: "t2"), now: 3)
        _ = sessions.receive(agentHook("SubagentStart", subagentId: "A", subagentType: "Explore"), now: 4)
        #expect(sessions.sessions.first?.subagents.map(\.task) == ["Good task"])
    }

    @Test func aSpawnDeniedByAutoModeLeavesNoTask() throws {
        var sessions = AgentSessions()
        _ = sessions.receive(spawn("Denied task", type: "Explore", useId: "t1"), now: 1)
        _ = sessions.receive(agentHook("PermissionDenied", tool: "Agent", summary: "Denied task", toolUseId: "t1"), now: 2)
        _ = sessions.receive(spawn("Good task", type: "Explore", useId: "t2"), now: 3)
        _ = sessions.receive(agentHook("SubagentStart", subagentId: "A", subagentType: "Explore"), now: 4)
        #expect(sessions.sessions.first?.subagents.map(\.task) == ["Good task"])
    }

    @Test func aSpawnDeniedInTheNotchLeavesNoTask() throws {
        var sessions = AgentSessions()
        _ = sessions.receive(spawn("Denied task", type: "Explore", useId: "t1"), now: 1)
        _ = sessions.receive(agentHook("PermissionRequest", mode: .permission, id: "r1", tool: "Agent", summary: "Denied task"), now: 1)
        #expect(sessions.decide("r1", .deny) == .deny)
        _ = sessions.receive(spawn("Good task", type: "Explore", useId: "t2"), now: 3)
        _ = sessions.receive(agentHook("SubagentStart", subagentId: "A", subagentType: "Explore"), now: 4)
        #expect(sessions.sessions.first?.subagents.map(\.task) == ["Good task"])
    }

    @Test func aToolCallBeforeTheStartMakesAProvisionalRowTheStartCompletes() throws {
        var sessions = AgentSessions()
        _ = sessions.receive(spawn("Find timezones", type: "Explore", useId: "t1"), now: 1)
        _ = sessions.receive(agentHook("PreToolUse", tool: "Bash", summary: "rg -n tz", toolUseId: "u1", subagentId: "A"), now: 2)
        var session = try #require(sessions.sessions.first)
        #expect(session.subagents.map(\.id) == ["A"])
        #expect(session.subagents.first?.state == .running)
        #expect(session.subagents.first?.current == "rg -n tz")
        _ = sessions.receive(agentHook("SubagentStart", subagentId: "A", subagentType: "Explore"), now: 3)
        session = try #require(sessions.sessions.first)
        #expect(session.subagents.count == 1)
        #expect(session.subagents.first?.type == "Explore")
        #expect(session.subagents.first?.task == "Find timezones")
        #expect(session.subagents.first?.current == "rg -n tz")
    }

    @Test func aBackgroundSubagentWorkingAfterTheTurnBoundaryShowsAgain() throws {
        var sessions = AgentSessions()
        _ = sessions.receive(agentHook("SubagentStart", subagentId: "A", subagentType: "Explore"), now: 1)
        _ = sessions.receive(agentHook("Stop"), now: 2)
        _ = sessions.receive(agentHook("UserPromptSubmit", prompt: "Next"), now: 3)
        #expect(sessions.sessions.first?.subagents.isEmpty == true)
        _ = sessions.receive(agentHook("PreToolUse", tool: "Bash", summary: "ls", toolUseId: "u1", subagentId: "A"), now: 4)
        let session = try #require(sessions.sessions.first)
        #expect(session.subagents.count == 1)
        #expect(session.subagents.first?.state == .running)
        #expect(session.subagents.first?.current == "ls")
    }

    @Test func aLateToolCallAfterItsOwnStopLeavesTheSubagentDone() throws {
        var sessions = AgentSessions()
        _ = sessions.receive(agentHook("SubagentStart", subagentId: "A", subagentType: "Explore"), now: 1)
        _ = sessions.receive(agentHook("SubagentStop", subagentId: "A", subagentType: "Explore"), now: 2)
        _ = sessions.receive(agentHook("PreToolUse", tool: "Bash", summary: "ls", toolUseId: "u1", subagentId: "A"), now: 3)
        #expect(sessions.sessions.first?.subagents.map(\.state) == [.done])
        // Past a turn boundary too: it does not come back as a new row.
        _ = sessions.receive(agentHook("Stop"), now: 4)
        _ = sessions.receive(agentHook("UserPromptSubmit", prompt: "Next"), now: 5)
        _ = sessions.receive(agentHook("PreToolUse", tool: "Bash", summary: "ls", toolUseId: "u2", subagentId: "A"), now: 6)
        #expect(sessions.sessions.first?.subagents.isEmpty == true)
    }

    @Test func aBackgroundSubagentStillReportsWorkAfterItsParentStops() throws {
        var sessions = AgentSessions()
        _ = sessions.receive(agentHook("SubagentStart", subagentId: "A", subagentType: "Explore"), now: 1)
        _ = sessions.receive(agentHook("Stop"), now: 2)
        _ = sessions.receive(agentHook("PreToolUse", tool: "Bash", summary: "ls", toolUseId: "u1", subagentId: "A"), now: 3)
        #expect(sessions.sessions.first?.subagents.map(\.state) == [.running])
    }
}

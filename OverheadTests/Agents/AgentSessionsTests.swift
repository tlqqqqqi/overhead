import Foundation
import Testing
@testable import Overhead

/// A hook message as the bridge delivers it, with test defaults.
func agentHook(
    _ event: String,
    mode: HookMessage.Mode = .event,
    agent: AgentKind = .claude,
    id: String = "",
    session: String = "s1",
    cwd: String = "/tmp/project",
    pid: Int32 = 500,
    tool: String? = nil,
    summary: String? = nil,
    toolUseId: String? = nil,
    prompt: String? = nil,
    subagentId: String? = nil,
    subagentType: String? = nil,
    lastReply: String? = nil,
    detail: String? = nil,
    description: String? = nil
) -> HookMessage {
    HookMessage(
        mode: mode, agent: agent, requestId: id.isEmpty ? UUID().uuidString : id, pid: pid,
        event: event, sessionId: session, cwd: cwd, toolName: tool, toolSummary: summary,
        toolUseId: toolUseId, prompt: prompt, subagentId: subagentId, subagentType: subagentType,
        lastReply: lastReply, toolDetail: detail, toolDescription: description
    )
}

func agentPermission(_ id: String, session: String = "s1", agent: AgentKind = .claude, tool: String = "Bash", summary: String = "npm test") -> HookMessage {
    agentHook("PermissionRequest", mode: .permission, agent: agent, id: id, session: session, tool: tool, summary: summary)
}

struct AgentSessionsTests {
    @Test func approvalsQueueInArrivalOrder() {
        var sessions = AgentSessions()
        #expect(sessions.receive(agentPermission("a"), now: 1).accepted)
        #expect(sessions.receive(agentPermission("b", session: "s2"), now: 2).accepted)
        #expect(sessions.approvals.map(\.id) == ["a", "b"])
        #expect(sessions.approvals.first?.toolName == "Bash")
        #expect(sessions.approvals.first?.summary == "npm test")
        #expect(sessions.approvals.first?.folder == "project")
    }

    @Test func anApprovalKeepsTheWholeCommandAndItsDescription() {
        var sessions = AgentSessions()
        let message = agentHook(
            "PermissionRequest", mode: .permission, id: "a", tool: "Bash", summary: "ssh host ls",
            detail: "ssh host \\\n  ls -la", description: "List the server's home folder"
        )
        _ = sessions.receive(message, now: 1)
        #expect(sessions.approvals.first?.detail == "ssh host \\\n  ls -la")
        #expect(sessions.approvals.first?.description == "List the server's home folder")
        // Without a detail the summary stands in.
        _ = sessions.receive(agentPermission("b", session: "s2"), now: 2)
        #expect(sessions.approvals.last?.detail == "npm test")
        #expect(sessions.approvals.last?.description == nil)
    }

    @Test func aDecisionIsMatchedByRequestIdAndRemovesOnlyThatRequest() {
        var sessions = AgentSessions()
        _ = sessions.receive(agentPermission("a"), now: 1)
        _ = sessions.receive(agentPermission("b", session: "s2"), now: 2)
        #expect(sessions.decide("b", .deny) == .deny)
        #expect(sessions.approvals.map(\.id) == ["a"])
    }

    @Test func anUnknownIdIsIgnored() {
        var sessions = AgentSessions()
        _ = sessions.receive(agentPermission("a"), now: 1)
        #expect(sessions.decide("zzz", .allow) == nil)
        #expect(sessions.approvals.map(\.id) == ["a"])
    }

    @Test func aSecondAnswerIsIgnored() {
        var sessions = AgentSessions()
        _ = sessions.receive(agentPermission("a"), now: 1)
        #expect(sessions.decide("a", .allow) == .allow)
        #expect(sessions.decide("a", .deny) == nil)
        #expect(sessions.approvals.isEmpty)
    }

    @Test func aDuplicateRequestIdIsRefused() {
        var sessions = AgentSessions()
        _ = sessions.receive(agentPermission("a"), now: 1)
        #expect(!sessions.receive(agentPermission("a", session: "s2"), now: 2).accepted)
        #expect(sessions.approvals.count == 1)
    }

    @Test func toolsThatNeedRewrittenInputAreLeftToTheTerminal() {
        var sessions = AgentSessions()
        #expect(!sessions.receive(agentPermission("a", tool: "AskUserQuestion"), now: 1).accepted)
        #expect(!sessions.receive(agentPermission("b", tool: "ExitPlanMode"), now: 1).accepted)
        #expect(sessions.approvals.isEmpty)
    }

    @Test func theQueueIsCapped() {
        var sessions = AgentSessions()
        for index in 0..<AgentSessions.approvalCap {
            #expect(sessions.receive(agentPermission("r\(index)", session: "s\(index)"), now: 1).accepted)
        }
        #expect(!sessions.receive(agentPermission("over"), now: 1).accepted)
        #expect(sessions.approvals.count == AgentSessions.approvalCap)
    }

    @Test func aClosedConnectionDropsItsRequest() {
        var sessions = AgentSessions()
        _ = sessions.receive(agentPermission("a"), now: 1)
        sessions.connectionClosed("a", now: 2)
        #expect(sessions.approvals.isEmpty)
        #expect(sessions.decide("a", .allow) == nil)
    }

    @Test func stepsFollowToolCallsAndMarkDoneAndFailed() {
        var sessions = AgentSessions()
        _ = sessions.receive(agentHook("UserPromptSubmit", prompt: "Fix the tests"), now: 1)
        _ = sessions.receive(agentHook("PreToolUse", tool: "Bash", summary: "npm test", toolUseId: "t1"), now: 2)
        _ = sessions.receive(agentHook("PreToolUse", tool: "Edit", summary: "App.swift", toolUseId: "t2"), now: 3)
        _ = sessions.receive(agentHook("PostToolUse", tool: "Bash", summary: "npm test", toolUseId: "t1"), now: 4)
        _ = sessions.receive(agentHook("PostToolUseFailure", tool: "Edit", summary: "App.swift", toolUseId: "t2"), now: 5)
        let session = try! #require(sessions.sessions.first)
        #expect(session.instruction == "Fix the tests")
        #expect(session.phase == .working)
        #expect(session.steps.map(\.state) == [.done, .failed])
        #expect(session.steps.map(\.summary) == ["npm test", "App.swift"])
    }

    @Test func aTurnStartsAtTheInstructionOrItsFirstWork() {
        var sessions = AgentSessions()
        _ = sessions.receive(agentHook("SessionStart"), now: 1)
        _ = sessions.receive(agentHook("PreToolUse", tool: "Bash", summary: "ls"), now: 5)
        _ = sessions.receive(agentHook("PreToolUse", tool: "Bash", summary: "ls"), now: 9)
        #expect(sessions.sessions.first?.turnStartedAt == 5)
        _ = sessions.receive(agentHook("Stop"), now: 10)
        _ = sessions.receive(agentHook("UserPromptSubmit", prompt: "Next"), now: 20)
        _ = sessions.receive(agentHook("PreToolUse", tool: "Bash", summary: "ls"), now: 25)
        #expect(sessions.sessions.first?.turnStartedAt == 20)
    }

    @Test func theStepCountKeepsCountingPastTheCap() {
        var sessions = AgentSessions()
        _ = sessions.receive(agentHook("UserPromptSubmit", prompt: "Go"), now: 0)
        for index in 0..<(AgentSessions.stepCap + 3) {
            _ = sessions.receive(agentHook("PreToolUse", tool: "Bash", summary: "c\(index)"), now: 1)
        }
        #expect(sessions.sessions.first?.stepCount == AgentSessions.stepCap + 3)
        // A new turn (after the last one ended) counts from zero.
        _ = sessions.receive(agentHook("Stop"), now: 2)
        _ = sessions.receive(agentHook("UserPromptSubmit", prompt: "Again"), now: 3)
        #expect(sessions.sessions.first?.stepCount == 0)
    }

    @Test func aWorkingSessionWithNoToolRunningIsThinking() {
        var sessions = AgentSessions()
        _ = sessions.receive(agentHook("UserPromptSubmit", prompt: "Go"), now: 0)
        #expect(sessions.sessions.first?.isThinking == true)
        _ = sessions.receive(agentHook("PreToolUse", tool: "Bash", summary: "ls", toolUseId: "t"), now: 1)
        #expect(sessions.sessions.first?.isThinking == false)
        _ = sessions.receive(agentHook("PostToolUse", tool: "Bash", summary: "ls", toolUseId: "t"), now: 2)
        #expect(sessions.sessions.first?.isThinking == true)
        _ = sessions.receive(agentHook("Stop"), now: 3)
        #expect(sessions.sessions.first?.isThinking == false)
    }

    @Test func aStepWithoutAToolUseIdIsMatchedByTool() {
        var sessions = AgentSessions()
        _ = sessions.receive(agentHook("PreToolUse", tool: "Bash", summary: "ls"), now: 1)
        _ = sessions.receive(agentHook("PostToolUse", tool: "Bash", summary: "ls"), now: 2)
        #expect(sessions.sessions.first?.steps.map(\.state) == [.done])
    }

    @Test func subagentsAreSteps() {
        var sessions = AgentSessions()
        _ = sessions.receive(agentHook("SubagentStart", subagentId: "g1", subagentType: "Explore"), now: 1)
        #expect(sessions.sessions.first?.steps.last?.state == .running)
        _ = sessions.receive(agentHook("SubagentStop", subagentId: "g1", subagentType: "Explore"), now: 2)
        #expect(sessions.sessions.first?.steps.map(\.state) == [.done])
        #expect(sessions.sessions.first?.steps.first?.title == "Explore")
    }

    @Test func aNewInstructionStartsAFreshStepList() {
        var sessions = AgentSessions()
        _ = sessions.receive(agentHook("PreToolUse", tool: "Bash", summary: "ls"), now: 1)
        _ = sessions.receive(agentHook("PostToolUse", tool: "Bash", summary: "ls"), now: 2)
        // Quiet past the mid-turn window with nothing running: an interrupted turn (Claude
        // Code sends no Stop on Esc), so the prompt starts a new one.
        _ = sessions.receive(agentHook("UserPromptSubmit", prompt: "Next"), now: 2 + AgentSessions.midTurnQuiet + 1)
        #expect(sessions.sessions.first?.steps.isEmpty == true)
    }

    /// A second message 3 s after the first, before any tool ran,
    /// peeked "started" again.
    @Test func aSecondMessageBeforeAnyToolContinuesTheTurn() {
        var sessions = AgentSessions()
        _ = sessions.receive(agentHook("UserPromptSubmit", prompt: "test1"), now: 0)
        let effect = sessions.receive(agentHook("UserPromptSubmit", prompt: "ping"), now: 3)
        #expect(effect.started == nil)
        #expect(sessions.sessions.first?.instruction == "ping")
    }

    @Test func aSlashCommandDoesNotStartATurn() {
        var sessions = AgentSessions()
        _ = sessions.receive(agentHook("UserPromptSubmit", prompt: "<command-name>/clear</command-name>"), now: 0)
        #expect(sessions.sessions.first?.isWorking == false)
        let effect = sessions.receive(agentHook("UserPromptSubmit", prompt: "fix the build"), now: 1)
        #expect(effect.started != nil)
    }

    @Test func aPromptTypedMidTurnKeepsTheSteps() {
        var sessions = AgentSessions()
        _ = sessions.receive(agentHook("UserPromptSubmit", prompt: "Go"), now: 0)
        _ = sessions.receive(agentHook("PreToolUse", tool: "Bash", summary: "ls"), now: 1)
        _ = sessions.receive(agentHook("PostToolUse", tool: "Bash", summary: "ls"), now: 2)
        let effect = sessions.receive(agentHook("UserPromptSubmit", prompt: "and this"), now: 5)
        #expect(effect.started == nil)
        #expect(sessions.sessions.first?.steps.count == 1)
        #expect(sessions.sessions.first?.instruction == "and this")
    }

    @Test func stepsAreCappedKeepingTheNewest() {
        var sessions = AgentSessions()
        for index in 0..<(AgentSessions.stepCap + 5) {
            _ = sessions.receive(agentHook("PreToolUse", tool: "Bash", summary: "cmd \(index)"), now: Double(index))
        }
        let steps = try! #require(sessions.sessions.first?.steps)
        #expect(steps.count == AgentSessions.stepCap)
        #expect(steps.last?.summary == "cmd \(AgentSessions.stepCap + 4)")
        #expect(steps.first?.summary == "cmd 5")
    }

    @Test func stopFinishesTheTurnAndReportsIt() {
        var sessions = AgentSessions()
        _ = sessions.receive(agentHook("PreToolUse", tool: "Bash", summary: "ls"), now: 1)
        let effect = sessions.receive(agentHook("Stop"), now: 2)
        #expect(effect.finished?.folder == "project")
        #expect(sessions.sessions.first?.phase == .finished(failed: false))
        #expect(sessions.working.isEmpty)
    }

    @Test func sessionEndRemovesTheSession() {
        var sessions = AgentSessions()
        _ = sessions.receive(agentHook("PreToolUse", tool: "Bash", summary: "ls"), now: 1)
        _ = sessions.receive(agentHook("SessionEnd"), now: 2)
        #expect(sessions.sessions.isEmpty)
    }

    @Test func sessionsOfDifferentAgentsAreKeptApart() {
        var sessions = AgentSessions()
        _ = sessions.receive(agentHook("PreToolUse", agent: .claude, tool: "Bash", summary: "ls"), now: 1)
        _ = sessions.receive(agentHook("PreToolUse", agent: .codex, tool: "Bash", summary: "ls"), now: 2)
        #expect(sessions.sessions.map(\.agent) == [.claude, .codex])
    }

    // MARK: Liveness

    @Test func aSessionWhoseProcessIsGoneIsDroppedWithItsRequests() {
        var sessions = AgentSessions()
        _ = sessions.receive(agentHook("PreToolUse", pid: 77, tool: "Bash", summary: "ls"), now: 1)
        _ = sessions.receive(agentHook("PermissionRequest", mode: .permission, id: "a", pid: 77, tool: "Bash", summary: "ls"), now: 2)
        _ = sessions.receive(agentHook("PreToolUse", session: "s2", pid: 88, tool: "Bash", summary: "ls"), now: 2)
        let dropped = sessions.prune(now: 3) { $0 != 77 }
        #expect(sessions.sessions.map(\.id.sessionId) == ["s2"])
        #expect(dropped == ["a"])
        #expect(sessions.approvals.isEmpty)
    }

    @Test func aSilentSessionIsDroppedAfterTenMinutes() {
        var sessions = AgentSessions()
        _ = sessions.receive(agentHook("UserPromptSubmit", prompt: "Go"), now: 0)
        _ = sessions.prune(now: AgentSessions.silenceLimit - 1) { _ in true }
        #expect(sessions.sessions.count == 1)
        _ = sessions.receive(agentHook("Notification"), now: 100)
        _ = sessions.prune(now: 100 + AgentSessions.silenceLimit + 1) { _ in true }
        #expect(sessions.sessions.isEmpty)
    }

    // MARK: Answered in the terminal

    @Test func theSessionMovingOnClearsItsRequest() {
        var sessions = AgentSessions()
        _ = sessions.receive(agentPermission("a"), now: 1)
        _ = sessions.receive(agentPermission("b", session: "s2"), now: 1)
        let effect = sessions.receive(agentHook("PostToolUse", tool: "Bash", summary: "npm test"), now: 2)
        #expect(effect.dismissed == ["a"])
        #expect(sessions.approvals.map(\.id) == ["b"])
        #expect(sessions.decide("a", .allow) == nil)
    }

    @Test func anotherParallelToolFinishingLeavesTheRequest() {
        var sessions = AgentSessions()
        _ = sessions.receive(agentPermission("a"), now: 1)
        let effect = sessions.receive(agentHook("PostToolUse", tool: "Read", summary: "README.md"), now: 2)
        #expect(effect.dismissed.isEmpty)
        #expect(sessions.approvals.map(\.id) == ["a"])
    }

    @Test func aToolStartingDoesNotClearTheRequest() {
        // An async PreToolUse can arrive after the request it preceded.
        var sessions = AgentSessions()
        _ = sessions.receive(agentPermission("a"), now: 1)
        _ = sessions.receive(agentHook("PreToolUse", tool: "Bash", summary: "npm test"), now: 1.1)
        #expect(sessions.approvals.map(\.id) == ["a"])
    }

    @Test func aNewPromptOrTheTurnEndingClearsTheRequests() {
        for event in ["UserPromptSubmit", "Stop", "StopFailure", "SessionEnd", "PermissionDenied"] {
            var sessions = AgentSessions()
            _ = sessions.receive(agentPermission("a"), now: 1)
            let effect = sessions.receive(agentHook(event), now: 2)
            #expect(effect.dismissed == ["a"], "\(event)")
            #expect(sessions.approvals.isEmpty, "\(event)")
        }
    }

    // MARK: Leftover running rows (a retried command showed twice, the first
    // still spinning - a denied or lapsed request never gets a PostToolUse).

    @Test func aRetriedCommandClosesItsLeftoverRow() {
        var sessions = AgentSessions()
        _ = sessions.receive(agentHook("PreToolUse", tool: "Bash", summary: "git push"), now: 1)
        _ = sessions.receive(agentHook("PreToolUse", tool: "Bash", summary: "git push"), now: 50)
        #expect(sessions.sessions.first?.steps.map(\.state) == [.failed, .running])
    }

    @Test func aDeniedRequestClosesItsRow() {
        var sessions = AgentSessions()
        _ = sessions.receive(agentHook("PreToolUse", tool: "Bash", summary: "git push"), now: 1)
        _ = sessions.receive(agentPermission("a", summary: "git push"), now: 1.1)
        _ = sessions.decide("a", .deny)
        #expect(sessions.sessions.first?.steps.map(\.state) == [.failed])
    }

    @Test func aLapsedRequestClosesItsRow() {
        var sessions = AgentSessions()
        _ = sessions.receive(agentHook("PreToolUse", tool: "Bash", summary: "git push"), now: 1)
        _ = sessions.receive(agentPermission("a", summary: "git push"), now: 1.1)
        sessions.connectionClosed("a", now: 2)
        #expect(sessions.sessions.first?.steps.map(\.state) == [.failed])
    }

    @Test func anAllowedRequestLeavesItsRowRunning() {
        var sessions = AgentSessions()
        _ = sessions.receive(agentHook("PreToolUse", tool: "Bash", summary: "git push"), now: 1)
        _ = sessions.receive(agentPermission("a", summary: "git push"), now: 1.1)
        _ = sessions.decide("a", .allow)
        #expect(sessions.sessions.first?.steps.map(\.state) == [.running])
    }

    @Test func theTurnEndingClosesEveryRunningRow() {
        var sessions = AgentSessions()
        _ = sessions.receive(agentHook("PreToolUse", tool: "Bash", summary: "a"), now: 1)
        _ = sessions.receive(agentHook("PreToolUse", tool: "Bash", summary: "b"), now: 2)
        _ = sessions.receive(agentHook("PostToolUse", tool: "Bash", summary: "b"), now: 3)
        _ = sessions.receive(agentHook("Stop"), now: 4)
        #expect(sessions.sessions.first?.steps.allSatisfy { $0.state != .running } == true)
    }
}

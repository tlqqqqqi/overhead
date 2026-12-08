import Foundation
import Testing
@testable import Overhead

/// Which prompts are the user's, how long a session stays on the page and which one is shown.
struct AgentPromptFilterTests {
    @Test(arguments: [
        "<agent-message from=\"a2d62fc0a157a031a\"> [Subagent hand-back] The tests pass",
        "<task-notification> <task-id>be04miyo6</task-id> <tool-use-id>toolu_015j7</tool-use-id>",
        "<system-reminder>Context left</system-reminder>",
        "<local-command-stdout>ok</local-command-stdout>",
        "<command-name>/clear</command-name> <command-message>clear</command-message>",
        "   <local-command-caveat>Caveat</local-command-caveat>",
        "",
        "   ",
    ])
    func wrapperTextIsNotAPrompt(_ raw: String) {
        #expect(AgentSessions.userPrompt(raw) == nil)
    }

    @Test(arguments: [
        ("fix the <b> tag in the header", "fix the <b> tag in the header"),
        ("  some ci has failed ", "some ci has failed"),
        ("<3 thanks, ship it", "<3 thanks, ship it"),
        ("< not a tag", "< not a tag"),
    ])
    func realPromptsAreKept(_ raw: String, _ expected: String) {
        #expect(AgentSessions.userPrompt(raw) == expected)
    }

    @Test func aWrapperMessageKeepsTheLastRealPrompt() throws {
        var sessions = AgentSessions()
        _ = sessions.receive(agentHook("UserPromptSubmit", prompt: "add the switcher"), now: 1)
        _ = sessions.receive(agentHook("UserPromptSubmit", prompt: "<task-notification> <task-id>x</task-id>"), now: 2)
        let session = try #require(sessions.sessions.first)
        #expect(session.instruction == "add the switcher")
        #expect(session.isWorking)
    }

    @Test func aSessionThatOnlyEverGotWrapperTextHasNoInstruction() throws {
        var sessions = AgentSessions()
        _ = sessions.receive(agentHook("UserPromptSubmit", prompt: "<agent-message from=\"a\">done</agent-message>"), now: 1)
        #expect(try #require(sessions.sessions.first).instruction == nil)
    }
}

struct AgentLifecycleTests {
    @Test func stopShowsDoneWithTheLastReplyThenTheSessionLeaves() throws {
        var sessions = AgentSessions()
        _ = sessions.receive(agentHook("UserPromptSubmit", prompt: "Go"), now: 0)
        _ = sessions.receive(agentHook("Stop", lastReply: "All tests pass."), now: 10)
        let done = try #require(sessions.sessions.first)
        #expect(done.phase == .finished(failed: false))
        #expect(done.lastReply == "All tests pass.")
        #expect(done.finishedAt == 10)

        _ = sessions.prune(now: 10 + AgentSessions.doneLinger - 1) { _ in true }
        #expect(sessions.sessions.count == 1)
        _ = sessions.prune(now: 10 + AgentSessions.doneLinger + 1) { _ in true }
        #expect(sessions.sessions.isEmpty)
    }

    @Test func aFinishedSessionOnScreenStaysUntilItIsNoLongerShown() {
        var sessions = AgentSessions()
        _ = sessions.receive(agentHook("Stop"), now: 0)
        let id = AgentSessions.SessionID(agent: .claude, sessionId: "s1")
        _ = sessions.prune(now: AgentSessions.doneLinger + 30, shown: [id]) { _ in true }
        #expect(sessions.sessions.count == 1)
        _ = sessions.prune(now: AgentSessions.doneLinger + 31, shown: []) { _ in true }
        #expect(sessions.sessions.isEmpty)
    }

    @Test func aNewPromptAfterDoneKeepsTheSession() throws {
        var sessions = AgentSessions()
        _ = sessions.receive(agentHook("Stop", lastReply: "Done."), now: 0)
        _ = sessions.receive(agentHook("UserPromptSubmit", prompt: "Again"), now: 5)
        let session = try #require(sessions.sessions.first)
        #expect(session.finishedAt == nil)
        #expect(session.lastReply == nil)
        _ = sessions.prune(now: 5 + AgentSessions.doneLinger + 1) { _ in true }
        #expect(sessions.sessions.count == 1)
    }

    @Test func aFailedTurnLingersLikeADoneOne() {
        var sessions = AgentSessions()
        _ = sessions.receive(agentHook("StopFailure"), now: 0)
        _ = sessions.prune(now: AgentSessions.doneLinger + 1) { _ in true }
        #expect(sessions.sessions.isEmpty)
    }

    @Test func sessionEndRemovesADoneSessionAtOnce() {
        var sessions = AgentSessions()
        _ = sessions.receive(agentHook("Stop"), now: 0)
        _ = sessions.receive(agentHook("SessionEnd"), now: 1)
        #expect(sessions.sessions.isEmpty)
    }

    @Test func aSilentSessionNotMidToolLeavesAfterTheSilenceLimit() {
        var sessions = AgentSessions()
        _ = sessions.receive(agentHook("UserPromptSubmit", prompt: "Go"), now: 0)
        _ = sessions.prune(now: AgentSessions.silenceLimit - 1) { _ in true }
        #expect(sessions.sessions.count == 1)
        _ = sessions.prune(now: AgentSessions.silenceLimit + 1) { _ in true }
        #expect(sessions.sessions.isEmpty)
    }

    @Test func aLongToolKeepsItsSessionPastTheSilenceLimit() {
        var sessions = AgentSessions()
        _ = sessions.receive(agentHook("PreToolUse", tool: "Bash", summary: "xcodebuild test"), now: 0)
        _ = sessions.prune(now: AgentSessions.silenceLimit + 1) { _ in true }
        #expect(sessions.sessions.count == 1)
        _ = sessions.prune(now: AgentSessions.busySilenceLimit + 1) { _ in true }
        #expect(sessions.sessions.isEmpty)
    }
}

struct AgentSessionChoiceTests {
    private func id(_ session: String, _ agent: AgentKind = .claude) -> AgentSessions.SessionID {
        AgentSessions.SessionID(agent: agent, sessionId: session)
    }

    @Test func theMostRecentlyActiveSessionIsShownFirst() {
        var sessions = AgentSessions()
        _ = sessions.receive(agentHook("PreToolUse", session: "a", tool: "Bash"), now: 1)
        _ = sessions.receive(agentHook("PreToolUse", session: "b", tool: "Bash"), now: 2)
        _ = sessions.receive(agentHook("PreToolUse", session: "c", tool: "Bash"), now: 3)
        _ = sessions.receive(agentHook("PostToolUse", session: "a", tool: "Bash"), now: 4)
        #expect(sessions.order(pinned: nil) == [id("a"), id("c"), id("b")])
    }

    @Test func aSessionNeedingApprovalComesBeforeAnyOther() {
        var sessions = AgentSessions()
        _ = sessions.receive(agentPermission("r1", session: "a"), now: 1)
        _ = sessions.receive(agentHook("PreToolUse", session: "b", tool: "Bash"), now: 5)
        #expect(sessions.order(pinned: nil).first == id("a"))
    }

    @Test func aSessionArtChoseIsShownFirstWhileItExists() {
        var sessions = AgentSessions()
        _ = sessions.receive(agentHook("PreToolUse", session: "a", tool: "Bash"), now: 1)
        _ = sessions.receive(agentPermission("r1", session: "b"), now: 2)
        #expect(sessions.order(pinned: id("a")).first == id("a"))
        #expect(sessions.order(pinned: id("gone")).first == id("b"))
    }

    @Test func newsIsAnApprovalOrAFinishedTurn() {
        var sessions = AgentSessions()
        _ = sessions.receive(agentPermission("r1", session: "a"), now: 1)
        _ = sessions.receive(agentHook("Stop", session: "b"), now: 2)
        _ = sessions.receive(agentHook("StopFailure", session: "c"), now: 3)
        _ = sessions.receive(agentHook("PreToolUse", session: "d", tool: "Bash"), now: 4)
        #expect(sessions.news(id("a")) == .approval)
        #expect(sessions.news(id("b")) == .done)
        #expect(sessions.news(id("c")) == .failed)
        #expect(sessions.news(id("d")) == nil)
    }
}

@MainActor
struct AgentModuleSessionTests {
    private func make() -> (AgentsModule, AgentFakeServer) {
        let server = AgentFakeServer()
        let module = AgentsModule(server: server, isAlive: { _ in true }, usage: AgentFakeUsageSource())
        module.attach(ModuleContext(now: { 0 }, changed: {}, peek: { _ in }, showSection: { _ in }, holdOpen: { _, _ in }))
        return (module, server)
    }

    @Test func choosingASessionShowsItAndANewApprovalTakesOver() {
        let (module, server) = make()
        server.send(agentHook("PreToolUse", session: "a", tool: "Bash"))
        server.send(agentHook("PreToolUse", session: "b", tool: "Bash"))
        let a = AgentSessions.SessionID(agent: .claude, sessionId: "a")
        let b = AgentSessions.SessionID(agent: .claude, sessionId: "b")
        module.select(a)
        #expect(module.shownSessions.first == a)
        server.send(agentPermission("r1", session: "b"))
        #expect(module.shownSessions.first == b)
    }

    @Test func splitShowsUpToFiveSessionsAndOtherwiseOne() {
        let (module, server) = make()
        server.send(agentHook("PreToolUse", session: "a", tool: "Bash"))
        #expect(module.shownSessions.count == 1)
        module.isSplit = true
        #expect(module.shownSessions.count == 1)
        server.send(agentHook("PreToolUse", session: "b", tool: "Bash"))
        #expect(module.shownSessions.count == 2)
        for id in ["c", "d", "e", "f"] { server.send(agentHook("PreToolUse", session: id, tool: "Bash")) }
        #expect(module.shownSessions.count == 5)
        module.isSplit = false
        #expect(module.shownSessions.count == 1)
    }

    /// The section grows with the panes shown (2...5) up to the shell's cap; otherwise it keeps its size.
    @Test func theSectionWidensWithThePanesUpToTheCap() {
        let (module, server) = make()
        let usual = AgentsModule.sectionSize
        server.send(agentHook("PreToolUse", session: "a", tool: "Bash"))
        server.send(agentHook("PreToolUse", session: "b", tool: "Bash"))
        #expect(module.section?.size == usual)
        module.isSplit = true
        #expect(module.section?.size == usual)
        var last = usual.width
        for id in ["c", "d", "e"] {
            server.send(agentHook("PreToolUse", session: id, tool: "Bash"))
            let size = module.section?.size ?? .zero
            #expect(size.width > last)
            #expect(size.height == usual.height)
            last = size.width
        }
        #expect(last == ShellLook.openMaxSize.width)
        server.send(agentHook("PreToolUse", session: "f", tool: "Bash"))
        #expect(module.section?.size.width == ShellLook.openMaxSize.width)
        module.isSplit = false
        #expect(module.section?.size == usual)
    }

    @Test func theApprovalPeekNamesTheProjectAndBranch() throws {
        let repo = FileManager.default.temporaryDirectory.appendingPathComponent("peek-\(UUID().uuidString)/Atlas")
        defer { try? FileManager.default.removeItem(at: repo.deletingLastPathComponent()) }
        try FileManager.default.createDirectory(at: repo.appendingPathComponent(".git"), withIntermediateDirectories: true)
        try "ref: refs/heads/ATL-10-editor\n".write(to: repo.appendingPathComponent(".git/HEAD"), atomically: true, encoding: .utf8)
        let (module, server) = make()
        server.send(agentHook("PermissionRequest", mode: .permission, id: "r1", cwd: repo.path, tool: "Bash", summary: "npm test"))
        let item = try #require(module.liveItems.first { $0.feature.kind == .agentApproval })
        #expect(item.peek?.text == "Claude in Atlas · ATL-10-editor: run npm test")
    }

    @Test func theTitleIsTheProjectNotThePrompt() throws {
        let (module, server) = make()
        server.send(agentHook("UserPromptSubmit", cwd: "/nonexistent-overhead-test/scratchpad", prompt: "<task-notification>x"))
        let session = try #require(module.sessions.sessions.first)
        #expect(module.title(of: session) == "scratchpad")
        #expect(session.instruction == nil)
    }
}

struct HookMessageReplyTests {
    @Test func theStopEventCarriesTheLastReply() throws {
        let line = #"{"v":1,"mode":"event","agent":"codex","id":"0123456789abcdef0123456789abcdef","pid":42,"event":{"hook_event_name":"Stop","session_id":"s","cwd":"/tmp","last_assistant_message":"H4 fixed.\nAll green."}}"#
        let message = try #require(HookMessage.decode(Data(line.utf8)))
        #expect(message.lastReply == "H4 fixed. All green.")
    }
}

struct IndeterminateSweepTests {
    @Test func theSegmentStaysShortAndInsideTheTrack() {
        for step in 0..<200 {
            let segment = IndeterminateSweep.segment(at: Double(step) * 0.017)
            #expect(segment.start >= 0 && segment.end <= 1)
            #expect(segment.end >= segment.start)
            #expect(segment.end - segment.start <= IndeterminateSweep.length + 1e-9)
        }
    }

    @Test func theSegmentTravelsLeftToRightAndRepeats() {
        let period = IndeterminateSweep.period
        let early = IndeterminateSweep.segment(at: period * 0.3)
        let late = IndeterminateSweep.segment(at: period * 0.7)
        #expect(late.start > early.start)
        let again = IndeterminateSweep.segment(at: period * 1.3)
        #expect(abs(again.start - early.start) < 1e-9 && abs(again.end - early.end) < 1e-9)
    }

    @Test func reduceMotionHoldsAPartialSegment() {
        let still = IndeterminateSweep.still
        #expect(still.start >= 0 && still.end < 1 && still.end > still.start)
    }
}

/// A split pane keeps a short history: the newest steps, newest last, in every phase.
@MainActor
struct SessionCardHistoryTests {
    @Test func aPaneListsTheLatestStepsNewestLast() throws {
        let server = AgentFakeServer()
        let module = AgentsModule(server: server, isAlive: { _ in true }, usage: AgentFakeUsageSource())
        module.attach(ModuleContext(now: { 0 }, changed: {}, peek: { _ in }, showSection: { _ in }, holdOpen: { _, _ in }))
        server.send(agentHook("UserPromptSubmit", session: "a", prompt: "Fix the build"))
        for index in 0..<9 {
            server.send(agentHook("PreToolUse", session: "a", tool: "Bash", summary: "step \(index)", toolUseId: "t\(index)"))
            server.send(agentHook("PostToolUse", session: "a", tool: "Bash", summary: "step \(index)", toolUseId: "t\(index)"))
        }
        let session = try #require(module.sessions.sessions.first)
        let history = SessionCard.history(session)
        #expect(history.count == SessionCard.historyLimit)
        #expect(SessionCard.historyLimit >= 4)
        #expect(history.last?.summary == session.steps.last?.summary)
        #expect(history.map(\.summary) == session.steps.suffix(SessionCard.historyLimit).map(\.summary))
        server.send(agentHook("Stop", session: "a"))
        let done = try #require(module.sessions.sessions.first)
        #expect(SessionCard.history(done).count == SessionCard.historyLimit)
    }
}

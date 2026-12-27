import Foundation
import Testing
@testable import Overhead

/// Which sessions keep the Mac awake: at work, and not waiting for the user.
@MainActor
struct AgentWorkTests {
    private final class Clock { var now: TimeInterval = 0 }
    private let clock = Clock()
    private let server = AgentFakeServer()
    private let children = FakeChildProcesses()
    private let settings = SettingsStore(backend: InMemorySettingsBackend())

    private func make(isAlive: @escaping (Int32) -> Bool = { _ in true }) -> AgentsModule {
        let module = AgentsModule(server: server, isAlive: isAlive, usage: AgentFakeUsageSource(), processes: children)
        module.attach(ModuleContext(
            now: { [clock] in clock.now }, settings: settings, changed: {}, peek: { _ in }, showSection: { _ in },
            holdOpen: { _, _ in }))
        return module
    }

    private func agents(_ module: AgentsModule) -> Int {
        module.keepAwakeWork(now: clock.now, processes: { [] }, folder: { _ in nil }).agents
    }

    private func send(_ message: HookMessage, at time: TimeInterval) {
        clock.now = time
        server.send(message)
    }

    private func request(tool: String = "Bash", agent: AgentKind = .claude) -> HookMessage {
        agentHook("PermissionRequest", mode: .permission, agent: agent, id: "r", tool: tool, summary: "make", detail: "make")
    }

    private func runMake() {
        children.children[500] = [ChildProcess(pid: 900, command: "/bin/zsh -c eval 'make' < /dev/null")]
    }

    // MARK: Interrupts

    @Test func anInterruptEndsTheTurnAtOnceAndQuietly() throws {
        let module = make()
        send(agentHook("UserPromptSubmit", prompt: "Go"), at: 0)
        send(agentHook("PreToolUse", tool: "Bash", summary: "make"), at: 1)
        #expect(agents(module) == 1)
        var sessions = module.sessions
        #expect(sessions.receive(agentHook("Interrupt"), now: 2).finished == nil)
        send(agentHook("Interrupt"), at: 2)
        #expect(agents(module) == 0)
        #expect(try #require(module.sessions.sessions.first).steps.allSatisfy { $0.state != .running })
        send(agentHook("PostToolUse", tool: "Bash", summary: "make"), at: 3)
        #expect(agents(module) == 0)
        clock.now = 3 + AgentSessions.doneLinger
        module.checkLiveness()
        #expect(module.sessions.sessions.isEmpty)
    }

    @Test func anInterruptWithdrawsTheRequest() {
        let module = make()
        send(request(), at: 0)
        send(agentHook("Interrupt"), at: 1)
        #expect(module.sessions.approvals.isEmpty)
        #expect(server.dismissed == ["r"])
    }

    // MARK: After the turn

    /// Claude Code feeds a background subagent's result in as a prompt: Claude works on it, though
    /// nobody typed and no tool has run yet.
    @Test(arguments: ["<task-notification> <task-id>x</task-id>", "<agent-message from=\"a\">done</agent-message>"])
    func aBackgroundResultStartsWorkQuietly(_ prompt: String) throws {
        let module = make()
        send(agentHook("UserPromptSubmit", prompt: "Review it"), at: 0)
        send(agentHook("Stop", lastReply: "Waiting."), at: 10)
        #expect(module.sessions.unblocked(now: 10).isEmpty)
        var sessions = module.sessions
        #expect(sessions.receive(agentHook("UserPromptSubmit", prompt: prompt), now: 300).started == nil)
        send(agentHook("UserPromptSubmit", prompt: prompt), at: 300)
        #expect(module.sessions.unblocked(now: 300).count == 1)
        #expect(try #require(module.sessions.sessions.first).instruction == "Review it")
        send(agentHook("Stop", lastReply: "Done."), at: 600)
        #expect(module.sessions.unblocked(now: 600).isEmpty)
    }

    /// A slash command such as /clear runs no turn.
    @Test func aCommandWrapperStartsNoWork() {
        let module = make()
        send(agentHook("UserPromptSubmit", prompt: "Go"), at: 0)
        send(agentHook("Stop", lastReply: "Done."), at: 1)
        send(agentHook("UserPromptSubmit", prompt: "<command-name>/clear</command-name>"), at: 5)
        #expect(module.sessions.unblocked(now: 5).isEmpty)
    }

    /// Hooks run side by side: a tool's end may come after the Stop. A new tool is new work, for a
    /// Stop hook can continue a turn with no new prompt.
    @Test(arguments: ["PostToolUse", "PostToolUseFailure"])
    func aToolsEndAfterTheTurnIsNoNewWork(_ event: String) {
        let module = make()
        send(agentHook("PreToolUse", tool: "Bash", summary: "make"), at: 0)
        send(agentHook("Stop", lastReply: "Done."), at: 1)
        send(agentHook(event, tool: "Bash", summary: "make"), at: 1.1)
        #expect(agents(module) == 0)
        #expect(module.sessions.sessions.first?.lastReply == "Done.")
        send(agentHook("PreToolUse", tool: "Bash", summary: "make"), at: 2)
        #expect(agents(module) == 1)
    }

    // MARK: Waiting for the user

    @Test(arguments: ["AskUserQuestion", "ExitPlanMode"])
    func aQuestionHoldsNothingUntilItIsAnswered(_ tool: String) {
        let module = make()
        send(agentHook("PreToolUse", tool: tool, summary: tool), at: 0)
        #expect(agents(module) == 0)
        send(agentHook("PermissionRequest", mode: .permission, id: "q", tool: tool, summary: tool), at: 0.1)
        #expect(agents(module) == 0)
        send(agentHook("PostToolUse", tool: tool, summary: tool), at: 60)
        #expect(agents(module) == 1)
    }

    /// A plan turned down sends no event of its own: the agent's next tool tells.
    @Test func theAgentsNextToolMeansTheQuestionIsOver() {
        let module = make()
        send(agentHook("PreToolUse", tool: "ExitPlanMode", summary: "ExitPlanMode"), at: 0)
        // One that ran beside it tells nothing.
        send(agentHook("PreToolUse", tool: "Read", summary: "a.swift"), at: 1)
        #expect(agents(module) == 0)
        send(agentHook("PreToolUse", tool: "Read", summary: "c.swift"), at: 61)
        #expect(agents(module) == 1)
    }

    /// The bridge gives up after 100 s, the terminal goes on asking.
    @Test func aRequestTheBridgeGaveUpOnStillWaits() {
        let module = make()
        send(request(), at: 0)
        clock.now = 100
        server.close("r")
        #expect(module.sessions.approvals.isEmpty)
        #expect(agents(module) == 0)
        module.probeTerminalAnswers()
        #expect(agents(module) == 0)
        runMake()
        module.probeTerminalAnswers()
        #expect(agents(module) == 1)
    }

    /// The agent hung up itself: answered elsewhere.
    @Test func aRequestTheAgentWithdrewIsOver() {
        let module = make()
        send(request(), at: 0)
        clock.now = 3
        server.close("r")
        #expect(agents(module) == 1)
    }

    @Test func aRequestLeftToTheTerminalWaitsToo() {
        settings.setNotice(AgentsModule.approvalNotice.id, on: false)
        let module = make()
        send(request(), at: 0)
        #expect(module.sessions.approvals.isEmpty)
        #expect(agents(module) == 0)
        runMake()
        module.probeTerminalAnswers()
        #expect(agents(module) == 1)
        #expect(server.dismissed == ["r"])
    }

    @Test func switchingApprovalsOffLeavesTheAgentWaiting() {
        let module = make()
        send(request(), at: 0)
        settings.setNotice(AgentsModule.approvalNotice.id, on: false)
        #expect(module.sessions.approvals.isEmpty)
        #expect(agents(module) == 0)
    }

    /// Nothing tells when another agent's command was allowed in its terminal: it must not lose
    /// the Mac in the middle of a build.
    @Test func aCommandWhoseStartCannotBeSeenCountsAsWork() {
        let module = make()
        send(request(tool: "Bash", agent: .codex), at: 0)
        #expect(agents(module) == 0)
        clock.now = 100
        server.close("r")
        #expect(agents(module) == 1)
    }

    /// Turning a request down in the terminal neither sends an event nor stops the bridge, whose
    /// deadline comes later: the agent has long gone on.
    @Test func aRequestTurnedDownInTheTerminalDoesNotBlockWhatFollows() {
        let module = make()
        send(request(), at: 0)
        send(agentHook("PreToolUse", tool: "Bash", summary: "build"), at: 15)
        #expect(agents(module) == 1)
        clock.now = 100
        server.close("r")
        #expect(agents(module) == 1)
    }

    @Test func aSubagentThatStoppedAsksNoMore() {
        let module = make()
        send(agentHook("UserPromptSubmit", prompt: "Go"), at: 0)
        send(agentHook("SubagentStart", subagentId: "g"), at: 0)
        send(agentHook("PermissionRequest", mode: .permission, id: "r", tool: "Bash", summary: "make", subagentId: "g"), at: 1)
        #expect(agents(module) == 1)
        send(agentHook("SubagentStop", subagentId: "g"), at: 20)
        clock.now = 101
        server.close("r")
        #expect(agents(module) == 1)
    }

    /// A question stops the one who asks, and the session that waits for it; not what runs beside.
    @Test func whatRunsBesideAQuestionIsStillWork() {
        let module = make()
        send(agentHook("UserPromptSubmit", prompt: "Go"), at: 0)
        send(agentHook("PreToolUse", tool: "Agent", summary: "a"), at: 1)
        send(agentHook("SubagentStart", subagentId: "a"), at: 1)
        send(agentHook("SubagentStart", subagentId: "b"), at: 1)
        send(agentHook("PermissionRequest", mode: .permission, id: "r", tool: "Bash", summary: "make", subagentId: "a"), at: 2)
        #expect(agents(module) == 1)
        send(agentHook("SubagentStop", subagentId: "b"), at: 30)
        #expect(agents(module) == 0)
    }

    private func question(from subagent: String?) -> HookMessage {
        agentHook("PermissionRequest", mode: .permission, id: "q", tool: "Bash", summary: "make", subagentId: subagent)
    }

    /// A subagent in the background goes on after the turn: when it asks, nobody else works.
    @Test func aQuestionAfterTheTurnHoldsNothing() {
        let module = make()
        send(agentHook("UserPromptSubmit", prompt: "Go"), at: 0)
        send(agentHook("SubagentStart", subagentId: "a"), at: 1)
        send(agentHook("Stop"), at: 2)
        send(agentHook("PreToolUse", tool: "Bash", summary: "make", subagentId: "a"), at: 10)
        #expect(agents(module) == 1)
        send(question(from: "a"), at: 10.1)
        #expect(agents(module) == 0)
    }

    /// The list of steps is cut at its cap; the call the session waits for is not forgotten.
    @Test func aQuestionAfterManyToolsHoldsNothing() {
        let module = make()
        send(agentHook("UserPromptSubmit", prompt: "Go"), at: 0)
        send(agentHook("PreToolUse", tool: "Agent", summary: "a", toolUseId: "spawn"), at: 1)
        send(agentHook("SubagentStart", subagentId: "a"), at: 1)
        for i in 0...AgentSessions.stepCap {
            send(agentHook("PreToolUse", tool: "Read", summary: "\(i)", toolUseId: "\(i)", subagentId: "a"), at: 2)
            send(agentHook("PostToolUse", tool: "Read", summary: "\(i)", toolUseId: "\(i)", subagentId: "a"), at: 2)
        }
        send(question(from: "a"), at: 3)
        #expect(agents(module) == 0)
        // The call came back: the session itself works again.
        send(agentHook("PostToolUse", tool: "Agent", summary: "a", toolUseId: "spawn"), at: 4)
        #expect(agents(module) == 1)
    }

    /// Not every subagent tells that it stopped: one that went silent holds nothing beside a question.
    @Test func aSilentSubagentBesideAQuestionHoldsTenMinutesOnly() {
        let module = make()
        send(agentHook("UserPromptSubmit", prompt: "Go"), at: 0)
        send(agentHook("PreToolUse", tool: "WebFetch", summary: "url", toolUseId: "f", subagentId: "w"), at: 1)
        send(agentHook("PostToolUse", tool: "WebFetch", summary: "url", toolUseId: "f", subagentId: "w"), at: 2)
        send(agentHook("PreToolUse", tool: "AskUserQuestion", summary: "AskUserQuestion"), at: 10)
        #expect(agents(module) == 1)
        clock.now = 2 + AgentSessions.silenceLimit + 1
        module.checkLiveness()
        #expect(agents(module) == 0)
        clock.now = 50_000
        module.checkLiveness()
        #expect(agents(module) == 0)
    }

    /// Many tools of one subagent do not push out the long build of another.
    @Test func aLongBuildBesideAQuestionOutlastsTheListOfSteps() {
        let module = make()
        send(agentHook("UserPromptSubmit", prompt: "Go"), at: 0)
        for id in ["a", "b", "c"] { send(agentHook("SubagentStart", subagentId: id), at: 1) }
        send(agentHook("PreToolUse", tool: "AskUserQuestion", summary: "AskUserQuestion"), at: 2)
        send(agentHook("PreToolUse", tool: "Bash", summary: "make", toolUseId: "build", subagentId: "b"), at: 10)
        for i in 0...AgentSessions.stepCap {
            send(agentHook("PreToolUse", tool: "Read", summary: "\(i)", toolUseId: "\(i)", subagentId: "c"), at: 11)
            send(agentHook("PostToolUse", tool: "Read", summary: "\(i)", toolUseId: "\(i)", subagentId: "c"), at: 11)
        }
        send(agentHook("SubagentStop", subagentId: "c"), at: 12)
        clock.now = 2400
        module.checkLiveness()
        #expect(agents(module) == 1)
        #expect(module.sessions.sessions.first?.steps.count == AgentSessions.stepCap)
    }

    /// The turn ends while a subagent in the background asks: it is no background work until answered.
    @Test func aSubagentsQuestionOutlastsTheTurn() throws {
        let module = make()
        send(agentHook("UserPromptSubmit", prompt: "Go"), at: 0)
        send(agentHook("SubagentStart", subagentId: "a"), at: 1)
        send(question(from: "a"), at: 2)
        var stop = agentHook("Stop")
        stop.backgroundTasks = 2
        send(stop, at: 3)
        #expect(module.sessions.approvals.count == 1)
        func tasks() -> Int {
            module.keepAwakeWork(now: clock.now, processes: { [] }, folder: { _ in nil }).background.reduce(0) { $0 + $1.tasks }
        }
        #expect(tasks() == 1)
        clock.now = 102
        server.close("q")
        clock.now = 300
        module.checkLiveness()
        #expect(tasks() == 1)
        runMake()
        module.probeTerminalAnswers()
        #expect(tasks() == 2)
        #expect(agents(module) == 0)
    }

    @Test func aSubagentStartedAgainWorksBesideAQuestion() {
        let module = make()
        send(agentHook("UserPromptSubmit", prompt: "Go"), at: 0)
        send(agentHook("SubagentStart", subagentId: "b"), at: 1)
        send(agentHook("SubagentStop", subagentId: "b"), at: 2)
        send(agentHook("SubagentStart", subagentId: "b"), at: 10)
        send(agentHook("PreToolUse", tool: "AskUserQuestion", summary: "AskUserQuestion"), at: 11)
        #expect(agents(module) == 1)
        send(agentHook("SubagentStop", subagentId: "b"), at: 20)
        #expect(agents(module) == 0)
    }

    @Test(arguments: [(AgentKind.codex, "apply_patch"), (.opencode, "edit"), (.claude, "Edit")])
    func anEditLeftToTheTerminalHoldsNothing(_ agent: AgentKind, _ tool: String) {
        settings.setNotice(AgentsModule.approvalNotice.id, on: false)
        let module = make()
        send(request(tool: tool, agent: agent), at: 0)
        #expect(agents(module) == 0)
    }

    /// Claude tells what runs in the background only at a Stop, so its processes are looked at.
    @Test(arguments: ["AskUserQuestion", "Interrupt", "StopFailure"])
    func aBuildInTheBackgroundOutlastsAQuestionOrABrokenTurn(_ event: String) throws {
        let module = make()
        send(agentHook("UserPromptSubmit", prompt: "Go"), at: 0)
        var start = agentHook("PreToolUse", tool: "Bash", summary: "make")
        start.runsCommand = true
        send(start, at: 1)
        var end = agentHook("PostToolUse", tool: "Bash", summary: "make")
        end.runsCommand = true
        let build = UserProcess(pid: 900, parent: 500, name: "make", started: Date())
        send(end, at: 2)
        send(event == "AskUserQuestion" ? agentHook("PreToolUse", tool: event, summary: event) : agentHook(event), at: 10)
        let work = module.keepAwakeWork(now: 10, processes: { [build] }, folder: { _ in nil }, arguments: { _ in AgentCommandsTests.toolShell })
        #expect(work.agents == 0)
        #expect(try #require(work.background.first) == AgentBackgroundWork(tasks: 1, since: 10))
    }

    /// Answered after a quarter of an hour: the build that starts then is work.
    @Test func aLateAnswerIsNoticed() {
        let module = make()
        send(agentHook("PreToolUse", tool: "Bash", summary: "make"), at: 0)
        send(request(), at: 0)
        clock.now = 100
        server.close("r")
        clock.now = 900
        module.checkLiveness()
        #expect(agents(module) == 0)
        runMake()
        module.probeTerminalAnswers()
        #expect(agents(module) == 1)
        clock.now = 900 + AgentSessions.busySilenceLimit
        module.checkLiveness()
        #expect(agents(module) == 1)
    }

    /// Only Claude's shell shows that it started; a tool that may run for long counts as work.
    @Test func aLongToolLeftToTheTerminalCountsAsWork() {
        let module = make()
        send(request(tool: "mcp__browser__crawl"), at: 0)
        clock.now = 100
        server.close("r")
        #expect(agents(module) == 1)
    }

    /// As omp's extension reports them: the count at the end of the turn, then each change.
    @Test func ompsBackgroundJobsHoldUntilTheyEnd() throws {
        let module = make()
        func omp(_ event: String, _ tasks: String) throws -> HookMessage {
            let line = #"{"v":1,"mode":"event","agent":"omp","id":"0123456789abcdef0123456789abcdef","pid":500,"event":{"hook_event_name":"\#(event)","session_id":"s1","cwd":"/p","background_tasks":\#(tasks)}}"#
            return try #require(HookMessage.decode(Data(line.utf8)))
        }
        func tasks() -> Int {
            module.keepAwakeWork(now: clock.now, processes: { [] }, folder: { _ in nil }).background.reduce(0) { $0 + $1.tasks }
        }
        send(agentHook("UserPromptSubmit", agent: .omp, prompt: "Go"), at: 0)
        send(try omp("Stop", #"[{"status":"running"}]"#), at: 10)
        #expect(agents(module) == 0)
        #expect(tasks() == 1)
        clock.now = 100
        module.checkLiveness()
        #expect(module.sessions.sessions.isEmpty)
        send(try omp("SubagentStop", "[]"), at: 120)
        #expect(tasks() == 0)
        // The report alone brings no session back to the list.
        #expect(module.sessions.sessions.isEmpty)
    }

    /// omp counts its own jobs only, not what a command let go with `&`.
    @Test func whatOmpDoesNotListIsStillFound() {
        let module = make()
        var start = agentHook("PreToolUse", agent: .omp, tool: "Bash", summary: "make &"), end = agentHook("PostToolUse", agent: .omp, tool: "Bash", summary: "make &")
        start.runsCommand = true
        end.runsCommand = true
        let build = UserProcess(pid: 900, parent: 1, name: "make", started: Date())
        func tasks() -> Int {
            module.keepAwakeWork(now: clock.now, processes: { [build] }, folder: { _ in "/tmp/project" }, arguments: { _ in nil })
                .background.reduce(0) { $0 + $1.tasks }
        }
        send(start, at: 1)
        send(end, at: 2)
        var stop = agentHook("Stop", agent: .omp), jobsEnd = agentHook("SubagentStop", agent: .omp)
        stop.backgroundTasks = 0
        send(stop, at: 3)
        #expect(tasks() == 1)
        // Its own job beside it: the report counts while there is one, the process after it.
        stop.backgroundTasks = 1
        send(stop, at: 4)
        #expect(tasks() == 1)
        jobsEnd.backgroundTasks = 0
        send(jobsEnd, at: 5)
        #expect(tasks() == 1)
    }

    /// A job's result wakes omp with no prompt; the model may think long before its first tool.
    @Test func ompWokenByAJobIsAtWork() {
        let module = make()
        send(agentHook("UserPromptSubmit", agent: .omp, prompt: "Go"), at: 0)
        send(agentHook("Stop", agent: .omp), at: 1)
        #expect(agents(module) == 0)
        send(agentHook("TurnStart", agent: .omp), at: 200)
        #expect(agents(module) == 1)
        send(agentHook("Stop", agent: .omp), at: 400)
        #expect(agents(module) == 0)
    }

    /// Overhead started while an agent waited for its jobs.
    @Test func jobsOfASessionNotYetKnownCountAndListNothing() {
        let module = make()
        var left = agentHook("SubagentStop", agent: .omp)
        left.backgroundTasks = 1
        send(left, at: 10)
        #expect(module.sessions.sessions.isEmpty)
        #expect(module.sessions.background.values.map(\.work) == [AgentBackgroundWork(tasks: 1, since: 10)])
        left.backgroundTasks = 0
        send(left, at: 20)
        #expect(module.sessions.sessions.isEmpty && module.sessions.background.isEmpty)
    }

    @Test func ompsOwnQuestionHoldsNothing() {
        let module = make()
        send(agentHook("PreToolUse", agent: .omp, tool: "ask", summary: "ask"), at: 0)
        #expect(agents(module) == 0)
        send(agentHook("PostToolUse", agent: .omp, tool: "ask", summary: "ask"), at: 60)
        #expect(agents(module) == 1)
    }

    // MARK: Hooks beside an interrupt

    @Test(arguments: ["PreToolUse", "SubagentStart"])
    func aStartOvertakenByTheInterruptIsNoNewWork(_ event: String) {
        let module = make()
        send(agentHook("UserPromptSubmit", prompt: "Go"), at: 0)
        send(agentHook("Interrupt"), at: 1)
        send(agentHook(event, tool: "Bash", summary: "make", subagentId: event == "SubagentStart" ? "g" : nil), at: 1.1)
        #expect(agents(module) == 0)
        send(agentHook("UserPromptSubmit", prompt: "Again"), at: 1.5)
        send(agentHook(event, tool: "Bash", summary: "make"), at: 1.6)
        #expect(agents(module) == 1)
    }

    /// A message queued during the turn is sent right after Esc.
    @Test func anInterruptOvertakenByTheNextPromptEndsNothing() {
        let module = make()
        func prompted(_ event: String, _ id: String) -> HookMessage {
            var message = agentHook(event, prompt: "Go")
            message.promptId = id
            return message
        }
        send(prompted("UserPromptSubmit", "1"), at: 0)
        send(prompted("UserPromptSubmit", "2"), at: 60)
        send(prompted("Interrupt", "1"), at: 60.1)
        #expect(agents(module) == 1)
        send(prompted("Interrupt", "2"), at: 60.2)
        #expect(agents(module) == 0)
    }

    // MARK: Silence

    @Test func aSilentAgentGoesOnAfterAnEventThatIsNoWork() {
        let module = make()
        send(agentHook("UserPromptSubmit", prompt: "Go"), at: 0)
        clock.now = 700
        module.checkLiveness()
        send(agentHook("SubagentStop", subagentId: "g"), at: 710)
        #expect(agents(module) == 1)
    }

    /// The list drops a session after ten silent minutes; a long thought still needs the Mac.
    @Test func aSilentAgentHoldsForAnHourWhileItsProcessLives() {
        var living = true
        let module = make { _ in living }
        func check(at time: TimeInterval) -> Int {
            clock.now = time
            module.checkLiveness()
            return agents(module)
        }
        send(agentHook("UserPromptSubmit", prompt: "Go"), at: 0)
        #expect(check(at: 700) == 1)
        #expect(module.sessions.sessions.isEmpty)
        #expect(check(at: 3600) == 1)
        #expect(check(at: 3601) == 0)

        send(agentHook("UserPromptSubmit", prompt: "Go"), at: 4000)
        #expect(check(at: 4700) == 1)
        send(agentHook("Stop"), at: 4701)
        #expect(agents(module) == 0)

        send(agentHook("UserPromptSubmit", prompt: "Go"), at: 5000)
        #expect(check(at: 5700) == 1)
        living = false
        #expect(check(at: 5710) == 0)
    }

    @Test func aSilentQuestionHoldsNothing() {
        let module = make()
        send(agentHook("PreToolUse", tool: "AskUserQuestion", summary: "AskUserQuestion"), at: 0)
        clock.now = AgentSessions.busySilenceLimit + 1
        module.checkLiveness()
        #expect(agents(module) == 0)
    }

    // MARK: Wake-ups

    /// Kept as a date: the shell's clock stands still while the Mac sleeps.
    @Test func aWakeUpKeepsItsTimeThroughASleep() throws {
        let module = make()
        var stop = agentHook("Stop")
        let due = Date(timeIntervalSince1970: 1_800_000_000)
        stop.wakeUp = ScheduledWakeUp(due: due, delay: 300)
        send(stop, at: 0)
        // An hour later by the date, the shell's clock went on for ten seconds only.
        clock.now = 10
        let work = module.keepAwakeWork(now: 50_000, date: due - 600, processes: { [] }, folder: { _ in nil }).background
        #expect(try #require(work.first).nextWakeUp == 50_600)
        #expect(work.first?.wakeUpDelay == 300)
    }
}

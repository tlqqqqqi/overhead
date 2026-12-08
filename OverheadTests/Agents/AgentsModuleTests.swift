import Foundation
import SwiftUI
import Testing
@testable import Overhead

@MainActor
final class AgentFakeServer: AgentServing {
    var handler: (@MainActor @Sendable (AgentServerEvent) -> Void)?
    var failsToStart = false
    var answered: [(String, AgentSessions.Decision)] = []
    var dismissed: [String] = []

    struct Failure: Error {}

    func start(_ handler: @escaping @MainActor @Sendable (AgentServerEvent) -> Void) throws {
        if failsToStart { throw Failure() }
        self.handler = handler
    }

    func stop() { handler = nil }
    func answer(_ id: String, _ decision: AgentSessions.Decision) { answered.append((id, decision)) }
    func dismiss(_ id: String) { dismissed.append(id) }

    func send(_ message: HookMessage) { handler?(.message(message)) }
    func close(_ id: String) { handler?(.closed(id)) }
}

@MainActor
struct AgentsModuleTests {
    final class Shell {
        var now: TimeInterval = 0
        var peeks: [PeekItem] = []
        var changes = 0
        var alive: Set<Int32> = [500]
        var holds: [(Bool, SectionID?)] = []
    }

    private func make(server: AgentFakeServer = AgentFakeServer()) -> (AgentsModule, AgentFakeServer, Shell) {
        let shell = Shell()
        let module = AgentsModule(server: server, isAlive: { shell.alive.contains($0) }, usage: AgentFakeUsageSource())
        module.attach(ModuleContext(
            now: { shell.now },
            changed: { shell.changes += 1 },
            peek: { shell.peeks.append($0) },
            showSection: { _ in },
            holdOpen: { shell.holds.append(($0, $1)) }
        ))
        return (module, server, shell)
    }

    private func kinds(_ module: AgentsModule) -> [FeatureKind] { module.liveItems.map(\.feature.kind) }

    @Test func nothingIsLiveWithoutSessions() {
        let (module, _, _) = make()
        #expect(module.liveItems.isEmpty)
        #expect(module.section?.id == .agents)
        #expect(module.section?.symbol == "sparkles")
        #expect(module.id == "agents")
        #expect(module.widgets.map(\.id) == ["agents.usage"])
        let size = module.section?.size ?? .zero
        #expect(size.width >= ShellLook.openMinSize.width && size.width <= ShellLook.openMaxSize.width)
        #expect(size.height >= ShellLook.openMinSize.height && size.height <= ShellLook.openMaxSize.height)
    }

    @Test func aPermissionRequestIsAnUrgentBlueItemThatPeeksWhatAndWhere() throws {
        let (module, server, shell) = make()
        let changes = shell.changes
        server.send(agentPermission("a", summary: "npm test"))
        let item = try #require(module.liveItems.first)
        #expect(item.feature.kind == .agentApproval)
        #expect(item.shoulder.lead == .image(name: "AgentLogoClaude", template: false))
        #expect(item.shoulder.tint == Palette.agentApproval)
        #expect(item.shoulder.trail == nil)
        #expect(item.peek?.text == "Claude in project: run npm test")
        #expect(item.peek?.tint == Palette.agentApproval)
        #expect(item.peek?.logo == PeekItem.Logo(name: "AgentLogoClaude", template: false))
        // a raised hand says "asks", not the generic sparkle.
        #expect(item.peek?.symbol == "hand.raised.fill")
        #expect(item.peek?.section == .agents)
        #expect(shell.changes > changes)
        // The shell peeks the first one from the live item; no second peek.
        #expect(shell.peeks.isEmpty)
    }

    /// several waiting requests show sparkles, not a count.
    @Test func aFurtherRequestShowsSparklesAndPeeksItself() throws {
        let (module, server, shell) = make()
        server.send(agentPermission("a"))
        server.send(agentPermission("b", session: "s2", agent: .codex, tool: "Edit", summary: "App.swift"))
        let item = try #require(module.liveItems.first { $0.feature.kind == .agentApproval })
        #expect(item.shoulder.trail == .symbol("sparkles"))
        // The oldest stays in front.
        #expect(item.peek?.text == "Claude in project: run npm test")
        #expect(shell.peeks.map(\.text) == ["Codex in project: Edit App.swift"])
        #expect(shell.peeks.first?.key == "live.agentApproval")
        #expect(shell.peeks.first?.logo?.name == ProviderLogo(.codex).assetName)
        #expect(shell.peeks.first?.section == .agents)
    }

    @Test func allowAnswersTheBridgeOnceAndTheItemGoes() {
        let (module, server, _) = make()
        server.send(agentPermission("a"))
        module.answer("a", .allow)
        module.answer("a", .deny)
        #expect(server.answered.map(\.0) == ["a"])
        #expect(server.answered.map(\.1) == [.allow])
        #expect(!kinds(module).contains(.agentApproval))
    }

    @Test func aRequestTheNotchCannotAnswerIsLeftToTheTerminalAtOnce() {
        let (module, server, _) = make()
        server.send(agentPermission("a", tool: "AskUserQuestion"))
        #expect(server.dismissed == ["a"])
        #expect(!kinds(module).contains(.agentApproval))
    }

    @Test func aBridgeHangingUpDropsItsRequest() {
        let (module, server, _) = make()
        server.send(agentPermission("a"))
        server.close("a")
        #expect(!kinds(module).contains(.agentApproval))
        module.answer("a", .allow)
        #expect(server.answered.isEmpty)
    }

    @Test func answeredInTheTerminalTheRequestIsDismissed() {
        let (module, server, _) = make()
        server.send(agentPermission("a"))
        server.send(agentHook("PostToolUse", tool: "Bash", summary: "npm test"))
        #expect(server.dismissed == ["a"])
        #expect(!kinds(module).contains(.agentApproval))
    }

    /// no "working" state in the notch - only approvals, and the finish peek.
    @Test func aWorkingSessionPutsNothingInTheNotch() {
        let (module, server, _) = make()
        server.send(agentHook("PreToolUse", agent: .codex, tool: "Bash", summary: "ls"))
        server.send(agentHook("PreToolUse", session: "s2", tool: "Bash", summary: "ls"))
        #expect(module.liveItems.isEmpty)
    }

    @Test func aWaitingSessionBesideAWorkingOneShowsOnlyTheApproval() {
        let (module, server, _) = make()
        server.send(agentHook("PreToolUse", session: "s2", tool: "Bash", summary: "ls"))
        server.send(agentPermission("a"))
        #expect(kinds(module) == [.agentApproval])
    }

    @Test func theTurnEndingPeeksAndTheWorkingItemGoes() {
        let (module, server, shell) = make()
        server.send(agentHook("PreToolUse", tool: "Bash", summary: "ls"))
        server.send(agentHook("Stop"))
        #expect(module.liveItems.isEmpty)
        #expect(shell.peeks.map(\.text) == ["Claude finished in project"])
        #expect(shell.peeks.first?.key == "agents.finished")
    }

    /// clicking the logo in the notch opens the request.
    @Test func clickingTheApprovalShoulderOpensThatRequest() throws {
        let (module, server, shell) = make()
        server.send(agentHook("PreToolUse", session: "s2", tool: "Bash", summary: "ls"))
        server.send(agentPermission("a"))
        module.page = .usage
        module.select(AgentSessions.SessionID(agent: .claude, sessionId: "s2"))
        let item = try #require(module.liveItems.first { $0.feature.kind == .agentApproval })
        let action = try #require(item.action)
        action.perform()
        #expect(module.page == .progress)
        #expect(module.shownSessions.first == AgentSessions.SessionID(agent: .claude, sessionId: "s1"))
        // Opened on the Agents tab, then left to the usual hover rules.
        #expect(shell.holds.map(\.0) == [true, false])
        #expect(shell.holds.first?.1 == .agents)
    }

    /// the notch speaks when an agent begins, asks or stops.
    @Test func aRealPromptPeeksThatTheTurnBegan() {
        let (module, server, shell) = make()
        defer { withExtendedLifetime(module) {} }
        server.send(agentHook("UserPromptSubmit", prompt: "<command-name>/clear</command-name>"))
        #expect(shell.peeks.isEmpty)
        server.send(agentHook("UserPromptSubmit", prompt: "fix the build"))
        #expect(shell.peeks.map(\.text) == ["Claude started in project"])
        #expect(shell.peeks.first?.key == "agents.started")
        #expect(module.liveItems.isEmpty)
    }

    /// the finish peek carries the agent's logo and a tick in its own hue, and
    /// opens onto that session.
    @Test func theFinishPeekShowsTheLogoAndATickInTheAgentsHue() throws {
        let (module, server, shell) = make()
        defer { withExtendedLifetime(module) {} }
        server.send(agentHook("PreToolUse", agent: .codex, session: "c1", tool: "Bash", summary: "ls"))
        server.send(agentHook("PreToolUse", session: "s1", tool: "Bash", summary: "ls"))
        server.send(agentHook("Stop", agent: .codex, session: "c1"))
        let peek = try #require(shell.peeks.last)
        #expect(peek.logo == PeekItem.Logo(name: "AgentLogoOpenAI", template: true))
        #expect(peek.symbol == "checkmark.circle.fill")
        #expect(peek.tint == Palette.codex)
        #expect(peek.section == .agents)
        #expect(module.shownSessions.first == AgentSessions.SessionID(agent: .codex, sessionId: "c1"))
    }

    /// a message typed while the agent works peeked "started" as if a new
    /// turn began. A prompt into a working session continues the turn: no peek, steps and
    /// timer stay, only the shown prompt changes.
    @Test func aPromptSentWhileTheAgentWorksDoesNotPeekOrResetTheTurn() throws {
        let (module, server, shell) = make()
        defer { withExtendedLifetime(module) {} }
        shell.now = 100
        server.send(agentHook("UserPromptSubmit", prompt: "Build it"))
        server.send(agentHook("PreToolUse", tool: "Bash", summary: "make"))
        shell.now = 130
        server.send(agentHook("UserPromptSubmit", prompt: "also fix the icon"))
        #expect(shell.peeks.map(\.text) == ["Claude started in project"])
        let session = try #require(module.sessions.sessions.first)
        #expect(session.instruction == "also fix the icon")
        #expect(session.steps.count == 1)
        #expect(session.turnStartedAt == 100)
        // After the turn ends, the next prompt is a new turn again.
        server.send(agentHook("Stop"))
        server.send(agentHook("UserPromptSubmit", prompt: "next task"))
        #expect(shell.peeks.map(\.text).last == "Claude started in project")
        #expect(shell.peeks.filter { $0.text == "Claude started in project" }.count == 2)
    }

    @Test func aTurnEndingOnAnErrorSaysSo() {
        let (module, server, shell) = make()
        defer { withExtendedLifetime(module) {} }
        server.send(agentHook("PreToolUse", tool: "Bash", summary: "ls"))
        server.send(agentHook("StopFailure"))
        #expect(shell.peeks.map(\.text) == ["Claude stopped on an error in project"])
    }

    /// the Agents tab shows how many agents are working, like the Shelf
    /// tab's file count.
    @Test func theTabCountsWorkingAgents() {
        let (module, server, _) = make()
        defer { withExtendedLifetime(module) {} }
        #expect(module.section?.badge == nil)
        server.send(agentHook("PreToolUse", session: "s1", pid: 500, tool: "Bash", summary: "ls"))
        server.send(agentHook("PreToolUse", session: "s2", pid: 500, tool: "Bash", summary: "ls"))
        #expect(module.section?.badge == 2)
        server.send(agentHook("Stop", session: "s1", pid: 500))
        #expect(module.section?.badge == 1)
    }

    @Test func aDeadSessionIsDroppedOnTheLivenessCheck() {
        let (module, server, shell) = make()
        server.send(agentHook("PermissionRequest", mode: .permission, id: "a", pid: 77, tool: "Bash", summary: "ls"))
        server.send(agentHook("PreToolUse", session: "s2", pid: 500, tool: "Bash", summary: "ls"))
        shell.now = 30
        module.checkLiveness()
        #expect(server.dismissed == ["a"])
        #expect(module.liveItems.isEmpty)
        // Its tool is still running: only the long limit drops it.
        #expect(module.sessions.working.count == 1)
        shell.now = 30 + AgentSessions.busySilenceLimit + 1
        module.checkLiveness()
        #expect(module.sessions.working.isEmpty)
    }

    @Test func theTurnsElapsedTimeFollowsTheShellClock() throws {
        let (module, server, shell) = make()
        shell.now = 100
        server.send(agentHook("UserPromptSubmit", prompt: "Go"))
        shell.now = 165
        server.send(agentHook("PreToolUse", tool: "Bash", summary: "ls"))
        let session = try #require(module.sessions.sessions.first)
        #expect(module.elapsed(session) == 65)
        #expect(AgentsModule.elapsedText(65) == "1:05")
        #expect(AgentsModule.elapsedText(3725) == "1:02:05")
    }

    @Test func eachAgentHasItsHue() {
        #expect(AgentKind.claude.hue == Palette.claude)
        #expect(AgentKind.codex.hue == Palette.codex)
    }

    @Test func eventsUseTheShellClock() {
        let (module, server, shell) = make()
        shell.now = 1234
        server.send(agentHook("PreToolUse", tool: "Bash", summary: "ls"))
        #expect(module.sessions.sessions.first?.lastEvent == 1234)
    }

    @Test func showingTheModuleReadsUsageOnceAMinuteAtMost() async {
        let (module, _, _) = make()
        let source = module.usageSource as! AgentFakeUsageSource
        let reading = AgentUsage(agent: .claude, windows: [UsageWindow(label: "5 hours", usedPercent: 40, resetsAt: nil)], updatedAt: Date())
        source.readings[.claude] = reading
        await module.refreshUsage()
        #expect(source.reads == [.claude, .codex])
        #expect(module.usage.state(.claude, now: Date()) == .current(reading))
        #expect(module.usage.state(.codex, now: Date()) == .unavailable)
        await module.refreshUsage()
        #expect(source.reads.count == 2)
        await module.refreshUsage(force: true)
        #expect(source.reads.count == 4)
    }

    @Test func aHiddenModuleReadsNoUsage() async {
        let (module, _, _) = make()
        let source = module.usageSource as! AgentFakeUsageSource
        module.visibilityChanged(.hidden)
        try? await Task.sleep(for: .milliseconds(50))
        #expect(source.reads.isEmpty)
        module.visibilityChanged(.glance)
        for _ in 0..<100 where source.reads.count < 2 { try? await Task.sleep(for: .milliseconds(10)) }
        #expect(source.reads == [.claude, .codex])
    }

    @Test func aServerThatCannotStartIsAnErrorState() {
        let server = AgentFakeServer()
        server.failsToStart = true
        let (module, _, _) = make(server: server)
        #expect(module.serverError != nil)
        server.failsToStart = false
        module.restartServer()
        #expect(module.serverError == nil)
    }

    // MARK: Expanded command

    @Test func expandingTheCommandGrowsTheSectionByACappedAmountAndFoldingRestoresIt() {
        let (module, server, _) = make()
        let command = "cd /tmp/project\nnpm ci\nnpm run build\nnpm test"
        server.send(agentHook("PermissionRequest", mode: .permission, id: "r1", tool: "Bash", summary: "cd /tmp/project", detail: command))
        let folded = module.sectionSize
        #expect(module.expandedApproval == nil)

        module.toggleExpanded("r1")
        #expect(module.expandedApproval == "r1")
        let grown = module.sectionSize.height - folded.height
        #expect(grown > 0)
        #expect(grown <= AgentsModule.commandMaxHeight)
        #expect(module.sectionSize.height <= ShellLook.openMaxSize.height)
        #expect(module.section?.size == module.sectionSize)

        module.toggleExpanded("r1")
        #expect(module.expandedApproval == nil)
        #expect(module.sectionSize == folded)
    }

    @Test func aVeryLongCommandNeverPushesTheSectionPastTheShellsTallestSize() {
        let (module, server, _) = make()
        let command = (1...200).map { "echo line \($0)" }.joined(separator: "\n")
        server.send(agentHook("PermissionRequest", mode: .permission, id: "r1", tool: "Bash", summary: "echo", detail: command))
        module.toggleExpanded("r1")
        #expect(AgentsModule.expandedCommandHeight(module.sessions.approvals[0], width: module.sectionSize.width) == AgentsModule.commandMaxHeight)
        #expect(module.sectionSize.height == ShellLook.openMaxSize.height)
    }

    @Test func aNewRequestStartsFolded() {
        let (module, server, _) = make()
        server.send(agentHook("PermissionRequest", mode: .permission, id: "r1", tool: "Bash", summary: "a", detail: "a\nb\nc\nd"))
        let folded = module.sectionSize
        module.toggleExpanded("r1")
        module.answer("r1", .allow)
        server.send(agentHook("PermissionRequest", mode: .permission, id: "r2", tool: "Bash", summary: "b", detail: "a\nb\nc\nd"))
        #expect(module.isExpanded("r2") == false)
        #expect(module.sectionSize == folded)
    }
}

/// Usage readings handed out on request, counting the reads.
final class AgentFakeUsageSource: AgentUsageSource, @unchecked Sendable {
    var readings: [AgentKind: AgentUsage] = [:]
    private(set) var reads: [AgentKind] = []

    func read(_ agent: AgentKind, codexPath: String?) async -> AgentUsage? {
        reads.append(agent)
        return readings[agent]
    }
}

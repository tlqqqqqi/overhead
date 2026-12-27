import Foundation
import Testing
@testable import Overhead

/// The overview of every session: a grid of mini cards grouped by project, offered once
/// there are more sessions than the switcher shows; a card opens that session's detail.
@MainActor
struct AgentsOverviewTests {
    final class Clock { var now: TimeInterval = 0 }

    private func make(alive: @escaping (Int32) -> Bool = { _ in true }) -> (AgentsModule, AgentFakeServer, Clock) {
        let server = AgentFakeServer()
        let clock = Clock()
        let module = AgentsModule(server: server, isAlive: alive, usage: AgentFakeUsageSource())
        module.attach(ModuleContext(now: { clock.now }, changed: {}, peek: { _ in }, showSection: { _ in }, holdOpen: { _, _ in }))
        return (module, server, clock)
    }

    /// `<root>/<project>` on `branch`, and its worktrees in `<root>/<project>/.worktrees/<name>`.
    private static func repo(_ project: String, branch: String = "main", worktrees: [String] = []) -> String {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("overhead-overview-\(UUID().uuidString)/\(project)")
        let fm = FileManager.default
        try? fm.createDirectory(at: root.appendingPathComponent(".git"), withIntermediateDirectories: true)
        try? "ref: refs/heads/\(branch)\n".write(to: root.appendingPathComponent(".git/HEAD"), atomically: true, encoding: .utf8)
        for name in worktrees {
            let gitdir = root.appendingPathComponent(".git/worktrees/\(name)")
            let folder = root.appendingPathComponent(".worktrees/\(name)")
            try? fm.createDirectory(at: gitdir, withIntermediateDirectories: true)
            try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
            try? "ref: refs/heads/\(name)\n".write(to: gitdir.appendingPathComponent("HEAD"), atomically: true, encoding: .utf8)
            try? "gitdir: \(gitdir.path)\n".write(to: folder.appendingPathComponent(".git"), atomically: true, encoding: .utf8)
        }
        return root.path
    }

    private func start(_ server: AgentFakeServer, _ session: String, cwd: String, agent: AgentKind = .claude, prompt: String = "Do it") {
        server.send(agentHook("UserPromptSubmit", agent: agent, session: session, cwd: cwd, prompt: prompt))
    }

    private func id(_ session: String, _ agent: AgentKind = .claude) -> AgentSessions.SessionID {
        AgentSessions.SessionID(agent: agent, sessionId: session)
    }

    // MARK: Grouping

    @Test func sessionsAreGroupedByProjectAndAWorktreeFoldsIntoItsProject() {
        let (module, server, _) = make()
        let overhead = Self.repo("Overhead", worktrees: ["FEAT-20-agents"])
        let edge = Self.repo("Atlas", branch: "tasks-ui")
        start(server, "a", cwd: overhead)
        start(server, "b", cwd: edge)
        start(server, "c", cwd: overhead + "/.worktrees/FEAT-20-agents")
        let groups = module.overviewGroups
        #expect(Set(groups.map(\.project)) == ["Overhead", "Atlas"])
        let overheadGroup = groups.first { $0.project == "Overhead" }
        #expect(Set(overheadGroup?.cards.map(\.branch) ?? []) == ["main", "FEAT-20-agents"])
        #expect(groups.first { $0.project == "Atlas" }?.cards.map(\.branch) == ["tasks-ui"])
    }

    @Test func aFolderOutsideARepositoryIsItsOwnProject() {
        let (module, server, _) = make()
        start(server, "a", cwd: "/tmp/scratch-notes")
        #expect(module.overviewGroups.map(\.project) == ["scratch-notes"])
        #expect(module.overviewGroups.first?.cards.first?.branch == "scratch-notes")
    }

    /// Claude Code asks in the terminal only: the session waits for the user, however long.
    @Test func aQuestionInTheTerminalNeedsYouUntilItIsAnswered() throws {
        let (module, server, clock) = make()
        start(server, "a", cwd: "/tmp/notes")
        server.send(agentHook("PreToolUse", session: "a", cwd: "/tmp/notes", tool: "AskUserQuestion", summary: "AskUserQuestion", toolUseId: "q"))
        clock.now = 50_000
        module.checkLiveness()
        let asking = try #require(module.overviewGroups.first?.cards.first)
        #expect(asking.state == .needsYou)
        #expect(asking.step == "Waiting for you")
        server.send(agentHook("PostToolUse", session: "a", cwd: "/tmp/notes", tool: "AskUserQuestion", summary: "AskUserQuestion", toolUseId: "q"))
        #expect(module.overviewGroups.first?.cards.first?.state == .working)
    }

    // MARK: Ordering

    @Test func needsYouComesFirstThenWorkingThenTheMostRecent() {
        let (module, server, clock) = make()
        let repo = Self.repo("Overhead")
        start(server, "done-old", cwd: repo)
        server.send(agentHook("Stop", session: "done-old", cwd: repo))
        clock.now = 10
        start(server, "working", cwd: repo)
        clock.now = 20
        start(server, "done-new", cwd: repo)
        server.send(agentHook("Stop", session: "done-new", cwd: repo))
        clock.now = 30
        start(server, "asks", cwd: repo)
        clock.now = 40
        // Working again, and the newest event of all, still after the one that asks.
        server.send(agentHook("PreToolUse", session: "working", cwd: repo, tool: "Bash", summary: "ls", toolUseId: "u1"))
        server.send(agentHook("PermissionRequest", mode: .permission, id: "r1", session: "asks", cwd: repo, tool: "Bash", summary: "npm test"))
        let cards = module.overviewGroups.flatMap(\.cards)
        #expect(cards.map(\.id.sessionId) == ["asks", "working", "done-new", "done-old"])
    }

    @Test func groupsFollowTheirMostUrgentSession() {
        let (module, server, _) = make()
        let quiet = Self.repo("Quiet")
        let busy = Self.repo("Busy")
        start(server, "q", cwd: quiet)
        server.send(agentHook("Stop", session: "q", cwd: quiet))
        start(server, "b", cwd: busy)
        server.send(agentHook("PermissionRequest", mode: .permission, id: "r1", session: "b", cwd: busy, tool: "Bash", summary: "ls"))
        #expect(module.overviewGroups.map(\.project) == ["Busy", "Quiet"])
    }

    // MARK: The button

    @Test func theAllSessionsButtonAppearsOnlyAboveWhatTheSwitcherShows() {
        let (module, server, _) = make()
        let repo = Self.repo("Overhead")
        for index in 0..<AgentsSessionSwitcher.maxIcons {
            start(server, "s\(index)", cwd: repo)
        }
        #expect(!module.offersOverview)
        start(server, "one-more", cwd: repo)
        #expect(module.offersOverview)
    }

    @Test func theButtonStaysWhileTheOverviewIsOpenSoItCanBeClosed() {
        let (module, server, _) = make()
        let repo = Self.repo("Overhead")
        for index in 0...AgentsSessionSwitcher.maxIcons { start(server, "s\(index)", cwd: repo) }
        module.toggleOverview()
        #expect(module.overview == .grid)
        server.send(agentHook("SessionEnd", session: "s0", cwd: repo))
        server.send(agentHook("SessionEnd", session: "s1", cwd: repo))
        #expect(module.offersOverview)
        module.toggleOverview()
        #expect(module.overview == .off)
        #expect(!module.offersOverview)
    }

    // MARK: Cards

    @Test func aCardCarriesStateStepSubagentsAndElapsed() throws {
        let (module, server, clock) = make()
        let repo = Self.repo("Overhead", branch: "FEAT-20-agents")
        start(server, "a", cwd: repo, prompt: "Build the overview")
        server.send(agentHook("SubagentStart", session: "a", cwd: repo, subagentId: "x1", subagentType: "Explore"))
        server.send(agentHook("SubagentStart", session: "a", cwd: repo, subagentId: "x2", subagentType: "Plan"))
        clock.now = 75
        server.send(agentHook("PreToolUse", session: "a", cwd: repo, tool: "Bash", summary: "xcodebuild test", toolUseId: "u1"))
        let card = try #require(module.overviewGroups.first?.cards.first)
        #expect(card.state == .working)
        #expect(card.step == "xcodebuild test")
        #expect(card.subagents == 2)
        #expect(card.elapsed == 75)
        #expect(card.branch == "FEAT-20-agents")
        #expect(card.agent == .claude)
    }

    @Test func eachStateReadsAsItsOwnWordAndStep() throws {
        let (module, server, _) = make()
        let repo = Self.repo("Overhead")
        start(server, "asks", cwd: repo)
        server.send(agentHook("PermissionRequest", mode: .permission, id: "r1", session: "asks", cwd: repo, tool: "Bash", summary: "npm test"))
        start(server, "thinks", cwd: repo)
        start(server, "done", cwd: repo, prompt: "Write the release notes")
        server.send(agentHook("Stop", session: "done", cwd: repo, lastReply: "Notes written."))
        start(server, "failed", cwd: repo, prompt: "Ship it")
        server.send(agentHook("StopFailure", session: "failed", cwd: repo))
        server.send(agentHook("SessionStart", session: "idle", cwd: repo))
        let cards = Dictionary(uniqueKeysWithValues: module.overviewGroups.flatMap(\.cards).map { ($0.id.sessionId, $0) })
        #expect(cards["asks"]?.state == .needsYou)
        #expect(cards["asks"]?.step == "run npm test")
        #expect(cards["thinks"]?.state == .working)
        #expect(cards["thinks"]?.step == "Thinking...")
        #expect(cards["done"]?.state == .done)
        #expect(cards["done"]?.step == "Write the release notes")
        #expect(cards["failed"]?.state == .failed)
        #expect(cards["idle"]?.state == .idle)
        #expect(cards["idle"]?.step == "Waiting for a prompt")
        #expect(AgentsOverview.CardState.needsYou.word == "Needs you")
        #expect(AgentsOverview.CardState.working.word == "Working")
        #expect(AgentsOverview.CardState.done.word == "Done")
        #expect(AgentsOverview.CardState.idle.word == "Idle")
    }

    @Test func aFinishedSessionIsNeverShownWorkingEvenWithASubagentLeftOpen() throws {
        let (module, server, _) = make()
        let repo = Self.repo("Overhead")
        start(server, "a", cwd: repo)
        server.send(agentHook("SubagentStart", session: "a", cwd: repo, subagentId: "x1", subagentType: "Explore"))
        server.send(agentHook("Stop", session: "a", cwd: repo))
        let card = try #require(module.overviewGroups.first?.cards.first)
        #expect(card.state == .done)
        #expect(module.sessions.sessions.first?.subagents.allSatisfy { $0.state == .done } == true)
    }

    @Test func aDeadSessionLeavesTheGrid() {
        var alive: Set<Int32> = [500, 501]
        let (module, server, _) = make(alive: { alive.contains($0) })
        let repo = Self.repo("Overhead")
        server.send(agentHook("UserPromptSubmit", session: "a", cwd: repo, pid: 500, prompt: "Go"))
        server.send(agentHook("UserPromptSubmit", session: "b", cwd: repo, pid: 501, prompt: "Go"))
        alive.remove(501)
        module.checkLiveness()
        #expect(module.overviewGroups.flatMap(\.cards).map(\.id.sessionId) == ["a"])
    }

    // MARK: Card to detail and back

    @Test func aCardOpensItsDetailAndBackReturnsToTheGrid() throws {
        let (module, server, _) = make()
        let repo = Self.repo("Overhead")
        for index in 0...AgentsSessionSwitcher.maxIcons { start(server, "s\(index)", cwd: repo) }
        module.toggleOverview()
        module.openDetail(id("s3"))
        #expect(module.overview == .detail(id("s3")))
        #expect(module.overviewDetail?.id == id("s3"))
        module.backToOverview()
        #expect(module.overview == .grid)
    }

    @Test func aDetailWhoseSessionWentAwayShowsTheGridAgain() {
        let (module, server, _) = make()
        let repo = Self.repo("Overhead")
        for index in 0...AgentsSessionSwitcher.maxIcons { start(server, "s\(index)", cwd: repo) }
        module.toggleOverview()
        module.openDetail(id("s3"))
        server.send(agentHook("SessionEnd", session: "s3", cwd: repo))
        #expect(module.overviewDetail == nil)
        #expect(module.overview == .grid)
        // The same id coming back does not jump into its detail on its own.
        start(server, "s3", cwd: repo)
        #expect(module.overview == .grid)
    }

    @Test func aDetailWhoseSessionIsPrunedShowsTheGridAgain() {
        var alive: Set<Int32> = [500, 501]
        let (module, server, _) = make(alive: { alive.contains($0) })
        let repo = Self.repo("Overhead")
        for index in 0...AgentsSessionSwitcher.maxIcons {
            server.send(agentHook("UserPromptSubmit", session: "s\(index)", cwd: repo, pid: index == 3 ? 501 : 500, prompt: "Go"))
        }
        module.toggleOverview()
        module.openDetail(id("s3"))
        alive.remove(501)
        module.checkLiveness()
        #expect(module.overview == .grid)
    }

    @Test func anotherSessionsRequestTakesTheDetailOver() {
        let (module, server, _) = make()
        let repo = Self.repo("Overhead")
        for index in 0...AgentsSessionSwitcher.maxIcons { start(server, "s\(index)", cwd: repo) }
        module.toggleOverview()
        module.openDetail(id("s3"))
        server.send(agentHook("PermissionRequest", mode: .permission, id: "r1", session: "s5", cwd: repo, tool: "Bash", summary: "npm test"))
        #expect(module.overview == .detail(id("s5")))
        #expect(module.overviewDetail?.id == id("s5"))
    }

    @Test func showingARequestOpensItsSessionsDetail() {
        let (module, server, _) = make()
        let repo = Self.repo("Overhead")
        for index in 0...AgentsSessionSwitcher.maxIcons { start(server, "s\(index)", cwd: repo) }
        server.send(agentHook("PermissionRequest", mode: .permission, id: "r1", session: "s5", cwd: repo, tool: "Bash", summary: "npm test"))
        module.toggleOverview()
        module.openDetail(id("s3"))
        module.showRequest(id("s5"))
        #expect(module.overviewDetail?.id == id("s5"))
    }

    @Test func twoRepositoriesOfOneNameAreTwoGroups() {
        let (module, server, _) = make()
        let first = Self.repo("api", worktrees: ["feature"])
        let second = Self.repo("api")
        start(server, "a", cwd: first)
        start(server, "b", cwd: second)
        start(server, "c", cwd: first + "/.worktrees/feature")
        let groups = module.overviewGroups
        #expect(groups.count == 2)
        #expect(groups.map(\.project) == ["api", "api"])
        let firstGroup = groups.first { $0.cards.contains { $0.id == id("a") } }
        #expect(Set(firstGroup?.cards.map(\.id.sessionId) ?? []) == ["a", "c"])
    }

    @Test func theSplitViewAndOneToFiveSessionsAreUntouched() {
        let (module, server, _) = make()
        let repo = Self.repo("Overhead")
        for index in 0..<5 { start(server, "s\(index)", cwd: repo) }
        let width = module.sectionSize.width
        module.isSplit = true
        #expect(module.shownSessions.count == 5)
        #expect(module.overview == .off)
        #expect(!module.offersOverview)
        #expect(module.sectionSize.width > width)
    }

    // MARK: Layout

    @Test func thirtySessionsFitTheLargestPanelAndScrollInside() {
        let (module, server, _) = make()
        let projects = [Self.repo("Overhead", worktrees: (1...12).map { "wt-\($0)" }), Self.repo("Atlas"), Self.repo("sandbox-tool")]
        for index in 0..<30 {
            let cwd = index < 12 ? projects[0] + "/.worktrees/wt-\(index + 1)" : projects[index % 3]
            start(server, "s\(index)", cwd: cwd, agent: index % 4 == 0 ? .codex : .claude)
        }
        module.isSplit = true
        module.toggleOverview()
        let size = module.sectionSize
        #expect(size.width <= ShellLook.openMaxSize.width)
        #expect(size.height <= ShellLook.openMaxSize.height)
        #expect(module.overviewGroups.flatMap(\.cards).count == 30)
        // Four cards a row, each wide enough for a branch name.
        let card = AgentsOverview.cardWidth(sectionWidth: size.width)
        #expect(card >= 150)
        #expect(4 * card + 3 * AgentsOverview.spacing <= size.width - AgentsOverview.sectionInset)
        // Taller than the panel holds: the grid scrolls instead of growing the panel.
        #expect(AgentsOverview.contentHeight(module.overviewGroups) > size.height)
    }
}

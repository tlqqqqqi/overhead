import Foundation
import Testing
@testable import Overhead

struct AgentCommandsTests {
    static let start = Date(timeIntervalSince1970: 1_800_000_000)

    static func message(_ event: String, agent: AgentKind = .codex, session: String = "s", tool: String? = nil, cwd: String = "/work/app") -> HookMessage {
        HookMessage(mode: .event, agent: agent, requestId: "", pid: 500, event: event, sessionId: session, cwd: cwd,
                    toolName: tool, runsCommand: HookMessage.runsCommand(tool: tool, input: nil))
    }

    /// A turn whose shell tool ran from second 10 to 20 and which ended at 30.
    static func ended(agent: AgentKind = .codex, cwd: String = "/work/app") -> AgentCommands {
        var commands = AgentCommands()
        for (event, tool, at) in [("UserPromptSubmit", nil, 0.0), ("PreToolUse", "Bash", 10), ("PostToolUse", "Bash", 20), ("Stop", nil, 30)] {
            commands.note(message(event, agent: agent, tool: tool, cwd: cwd), isWorking: event != "Stop", now: at, date: start + at)
        }
        return commands
    }

    static func process(_ pid: Int32, parent: Int32, at: TimeInterval, name: String = "node") -> UserProcess {
        UserProcess(pid: pid, parent: parent, name: name, started: start + at)
    }

    /// How Claude Code runs a command; `shells` are the processes that look like that.
    static let toolShell = ["/bin/zsh", "-c", "source /snapshot.sh && eval 'make' < /dev/null"]

    private func tasks(_ commands: AgentCommands, _ processes: [UserProcess], folder: String? = nil, shells: Set<Int32> = []) -> [Int] {
        commands.left(processes: { processes }, folder: { _ in folder },
                      arguments: { shells.contains($0) ? Self.toolShell : ["/usr/bin/other"] }).map(\.tasks)
    }

    static let agent = process(500, parent: 400, at: -900, name: "codex")

    @Test(arguments: AgentKind.allCases.filter { $0 != .claude })
    func aCommandStillUnderTheAgentIsWork(_ kind: AgentKind) {
        let shell = Self.process(600, parent: 500, at: 11, name: "zsh"), build = Self.process(601, parent: 600, at: 12)
        #expect(tasks(Self.ended(agent: kind), [Self.agent, shell, build]) == [1])
        #expect(Self.ended(agent: kind).left(processes: { [Self.agent, shell] }, folder: { _ in nil }, arguments: { _ in nil }).first?.since == 30)
    }

    @Test func claudeReportsItsOwn() {
        var commands = Self.ended(agent: .claude)
        let build = [Self.agent, Self.process(600, parent: 500, at: 11)]
        #expect(tasks(commands, build, shells: [600]) == [1])
        var stop = Self.message("Stop", agent: .claude)
        stop.backgroundTasks = 0
        commands.note(stop, isWorking: false, now: 31, date: Self.start + 31)
        #expect(tasks(commands, build, shells: [600]) == [])
    }

    /// Codex starts its host for code mode with the first command, and keeps it. What that host
    /// runs is a command.
    @Test func codexsOwnHelperIsNoCommand() {
        let host = Self.process(600, parent: 500, at: 10, name: "codex-code-mode-"), build = Self.process(601, parent: 600, at: 12)
        #expect(tasks(Self.ended(), [Self.agent, host]) == [])
        #expect(tasks(Self.ended(), [Self.agent, host, build]) == [1])
        #expect(tasks(Self.ended(), [Self.agent, Self.process(602, parent: 500, at: 12, name: "codex")]) == [1])
        // A program of the project may be called so too.
        #expect(tasks(Self.ended(), [Self.agent, Self.process(602, parent: 500, at: 12, name: "codex-build")]) == [1])
        #expect(tasks(Self.ended(), [Self.process(603, parent: 1, at: 12, name: "codex-build")], folder: "/work/app") == [1])
    }

    /// A shell whose arguments cannot be read may run a command: better awake than asleep under it.
    @Test func anUnreadableShellOfClaudeCounts() {
        func left(_ name: String) -> Int {
            Self.ended(agent: .claude).left(processes: { [Self.agent, Self.process(600, parent: 500, at: 11, name: name)] },
                                            folder: { _ in nil }, arguments: { _ in nil }).count
        }
        #expect(left("zsh") == 1)
        #expect(left("node") == 0)
    }

    /// Claude Code starts its git watcher, and a server, at any time: only its shells run commands.
    @Test func onlyClaudesShellsRunCommands() {
        let commands = Self.ended(agent: .claude)
        let watcher = Self.process(600, parent: 500, at: 11, name: "sh"), git = Self.process(601, parent: 600, at: 11, name: "git")
        let shell = Self.process(700, parent: 500, at: 11, name: "zsh"), build = Self.process(701, parent: 700, at: 12)
        #expect(tasks(commands, [Self.agent, watcher, git], shells: [700]) == [])
        #expect(tasks(commands, [Self.agent, watcher, git, shell, build], shells: [700]) == [1])
    }

    @Test func helpersAreNotCommands() {
        let before = Self.process(600, parent: 500, at: -800), between = Self.process(601, parent: 500, at: 5)
        let caffeinate = Self.process(602, parent: 500, at: 11, name: "caffeinate")
        #expect(tasks(Self.ended(), [Self.agent, before, between, caffeinate]) == [])
    }

    @Test func aCommandUnderAnOlderHelperCounts() {
        let server = Self.process(600, parent: 500, at: -800), command = Self.process(601, parent: 600, at: 12)
        #expect(tasks(Self.ended(), [Self.agent, server, command]) == [1])
    }

    @Test func aCommandLetGoCountsInsideTheProjectOnly() {
        let command = [Self.agent, Self.process(600, parent: 1, at: 11)]
        #expect(tasks(Self.ended(), command, folder: "/work/app") == [1])
        #expect(tasks(Self.ended(), command, folder: "/work/app/web") == [1])
        #expect(tasks(Self.ended(), command, folder: "/work/app2") == [])
        #expect(tasks(Self.ended(), command, folder: "/") == [])
        #expect(tasks(Self.ended(cwd: NSHomeDirectory()), command, folder: NSHomeDirectory()) == [])
        #expect(tasks(Self.ended(cwd: "/"), command, folder: "/work") == [])
    }

    @Test func aCommandInAnotherTerminalIsNotTheAgents() {
        #expect(tasks(Self.ended(), [Self.agent, Self.process(600, parent: 450, at: 11)], folder: "/work/app") == [])
    }

    /// Codex's app serves every session from one process.
    @Test func twoSessionsOfOneProcessCountACommandOnce() {
        var commands = Self.ended()
        for (event, tool, at) in [("PreToolUse", "Bash", 11.0), ("Stop", nil, 40)] {
            commands.note(Self.message(event, session: "t", tool: tool), isWorking: event != "Stop", now: at, date: Self.start + at)
        }
        #expect(tasks(commands, [Self.agent, Self.process(600, parent: 500, at: 12)]) == [1])
    }

    @Test func aNewTurnIsWorkItselfAndKeepsWhatStillRuns() {
        var commands = Self.ended()
        let left = [Self.agent, Self.process(600, parent: 500, at: 11)]
        commands.note(Self.message("UserPromptSubmit"), isWorking: true, now: 50, date: Self.start + 50)
        #expect(tasks(commands, left) == [])
        commands.note(Self.message("Stop"), isWorking: false, now: 60, date: Self.start + 60)
        #expect(tasks(commands, left) == [1])
    }

    @Test func parallelShellsKeepTheWindowOpen() {
        var commands = AgentCommands()
        for (event, at) in [("PreToolUse", 10.0), ("PreToolUse", 11), ("PostToolUse", 12), ("PostToolUse", 40)] {
            commands.note(Self.message(event, tool: "Bash"), isWorking: true, now: at, date: Self.start + at)
        }
        commands.note(Self.message("Stop"), isWorking: false, now: 60, date: Self.start + 60)
        #expect(tasks(commands, [Self.agent, Self.process(600, parent: 500, at: 30)]) == [1])
        #expect(tasks(commands, [Self.agent, Self.process(600, parent: 500, at: 50)]) == [])
    }

    /// A command turned down in the terminal never reports its end. The agent's next tool tells:
    /// a helper that starts later is not that command.
    @Test func aCommandTurnedDownLeavesNoWindowOpen() {
        var commands = AgentCommands()
        for (event, tool, id, at) in [("PreToolUse", "Bash", "denied", 10.0), ("PreToolUse", "Bash", "b", 60), ("PostToolUse", "Bash", "b", 70), ("Stop", nil, nil, 200)] as [(String, String?, String?, Double)] {
            var message = Self.message(event, tool: tool)
            message.toolUseId = id
            commands.note(message, isWorking: event != "Stop", now: at, date: Self.start + at)
        }
        #expect(tasks(commands, [Self.agent, Self.process(600, parent: 500, at: 65)]) == [1])
        #expect(tasks(commands, [Self.agent, Self.process(600, parent: 500, at: 120)]) == [])
    }

    /// Asking, the agent starts nothing: what appears then is a helper.
    @Test func whatStartsDuringAQuestionIsNoCommand() {
        var commands = AgentCommands()
        commands.note(Self.message("PreToolUse", tool: "Bash"), isWorking: true, now: 10, date: Self.start + 10)
        func left(at time: TimeInterval) -> Int {
            commands.left(asking: [AgentSessions.SessionID(agent: .codex, sessionId: "s"): (since: 20, date: Self.start + 20)],
                          processes: { [Self.agent, Self.process(600, parent: 500, at: time)] }, folder: { _ in nil }, arguments: { _ in nil }).count
        }
        #expect(left(at: 11) == 1)
        #expect(left(at: 60) == 0)
    }

    /// Esc sends no Stop; the session goes quiet instead.
    @Test func anInterruptedTurnStillLeavesItsCommands() {
        var commands = AgentCommands()
        commands.note(Self.message("PreToolUse", tool: "Bash"), isWorking: true, now: 10, date: Self.start + 10)
        let left = [Self.agent, Self.process(600, parent: 500, at: 11)]
        commands.settle(working: [AgentSessions.SessionID(agent: .codex, sessionId: "s")])
        #expect(tasks(commands, left) == [])
        commands.settle(working: [])
        #expect(tasks(commands, left) == [1])
        #expect(tasks(commands, [Self.agent, Self.process(600, parent: 500, at: 300)]) == [])
    }

    /// Hooks run side by side: the last tool's end may come after the Stop.
    @Test func anEventThatOvertookTheStopLosesNothing() {
        var commands = Self.ended()
        commands.note(Self.message("PostToolUse", tool: "Bash"), isWorking: true, now: 30.1, date: Self.start + 30.1)
        commands.settle(working: [])
        #expect(tasks(commands, [Self.agent, Self.process(600, parent: 500, at: 11)]) == [1])
    }

    @Test func aServerFromTheStartOfALongTurnIsRemembered() {
        var commands = AgentCommands()
        for i in 0..<600 {
            for (event, offset) in [("PreToolUse", 0.0), ("PostToolUse", 1)] {
                let at = Double(i) * 10 + offset
                commands.note(Self.message(event, tool: "Bash"), isWorking: true, now: at, date: Self.start + at)
            }
        }
        commands.note(Self.message("Stop"), isWorking: false, now: 6000, date: Self.start + 6000)
        #expect(tasks(commands, [Self.agent, Self.process(600, parent: 500, at: 0.5)]) == [1])
    }

    /// OpenCode sends a finished tool's name without its input.
    @Test func aFinishedShellIsKnownByItsNameAlone() throws {
        let line = #"{"v":1,"mode":"event","agent":"opencode","id":"0123456789abcdef0123456789abcdef","pid":42,"event":{"hook_event_name":"PostToolUse","session_id":"s","tool_name":"bash","tool_use_id":"t"}}"#
        #expect(try #require(HookMessage.decode(Data(line.utf8))).runsCommand)
    }

    @Test func anOldTurnIsForgotten() {
        var old = Self.ended(), gone = Self.ended()
        old.prune(now: 31 + KeepAwakePolicy.backgroundLimit) { _ in true }
        gone.prune(now: 31) { _ in false }
        gone.prune(now: 31 + KeepAwakePolicy.backgroundLimit) { _ in false }
        #expect(old.turns.isEmpty && gone.turns.isEmpty)
    }

    /// Quit with `SessionEnd`, or just gone: a build it let go runs on. Its process id may be
    /// somebody else's by now, so what is under that id says nothing.
    @Test(arguments: [true, false])
    func aCommandLetGoOutlivesItsAgent(_ saysSo: Bool) {
        var commands = Self.ended()
        if saysSo { commands.note(Self.message("SessionEnd"), isWorking: false, now: 40, date: Self.start + 40) }
        commands.prune(now: 41) { _ in false }
        commands.prune(now: 42) { _ in true }
        let letGo = Self.process(600, parent: 1, at: 11), under = Self.process(601, parent: 500, at: 12)
        #expect(tasks(commands, [letGo], folder: "/work/app") == [1])
        #expect(tasks(commands, [letGo], folder: "/elsewhere") == [])
        #expect(tasks(commands, [under], folder: "/work/app") == [])
        #expect(commands.left(processes: { [letGo] }, folder: { _ in "/work/app" }, arguments: { _ in nil }).first?.since == 30)
    }

    /// Killed in the middle of a turn: the turn ended with its last word.
    @Test func anAgentThatDiedAtWorkLeavesItsCommands() {
        var commands = AgentCommands()
        commands.note(Self.message("PreToolUse", tool: "Bash"), isWorking: true, now: 10, date: Self.start + 10)
        commands.prune(now: 20) { _ in false }
        #expect(tasks(commands, [Self.process(600, parent: 1, at: 11)], folder: "/work/app") == [1])
    }

    @Test func nothingIsListedWithoutACommand() {
        var commands = AgentCommands()
        commands.note(Self.message("Stop"), isWorking: false, now: 1, date: Self.start)
        #expect(commands.left(processes: { Issue.record("listed"); return [] }, folder: { _ in nil }, arguments: { _ in nil }).isEmpty)
    }

    @Test func eachHarnessNamesItsShell() {
        for tool in ["Bash", "bash", "exec", "exec_command", "run_command"] { #expect(HookMessage.runsCommand(tool: tool, input: nil)) }
        #expect(HookMessage.runsCommand(tool: "Something", input: ["CommandLine": "make"]))
        #expect(HookMessage.runsCommand(tool: "shell_v2", input: ["cmd": ["make", "all"]]))
        #expect(!HookMessage.runsCommand(tool: "Edit", input: ["command": "create"]))
        #expect(!HookMessage.runsCommand(tool: "WebSearch", input: ["query": "make"]))
        #expect(!HookMessage.runsCommand(tool: nil, input: nil))
    }

    /// Real processes, this test's own process standing in for the agent: one left under it, one
    /// let go by its shell.
    @MainActor @Test func realCommandsAreFoundUntilTheyEnd() async throws {
        let folder = try TempDir()
        let server = AgentFakeServer()
        let module = AgentsModule(server: server, isAlive: { _ in true }, usage: AgentFakeUsageSource())
        func send(_ event: String, _ tool: String? = nil) {
            var message = Self.message(event, agent: .omp, tool: tool, cwd: folder.url.path)
            message.pid = getpid()
            server.send(message)
        }
        module.attach(ModuleContext(now: { 0 }, changed: {}, peek: { _ in }, showSection: { _ in }, holdOpen: { _, _ in }))
        // Other tests start processes under this one too, `sleep` among them.
        var own: Set<Int32> = []
        func left() -> Int { module.keepAwakeWork(now: 0, processes: {
            UserProcess.all().filter { own.contains($0.pid) }
        }).background.reduce(0) { $0 + $1.tasks } }

        send("UserPromptSubmit")
        send("PreToolUse", "bash")
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/bin/sleep")
        child.arguments = ["47.25"]
        child.currentDirectoryURL = folder.url
        try child.run()
        let shell = Process(), output = Pipe()
        shell.executableURL = URL(fileURLWithPath: "/bin/sh")
        shell.arguments = ["-c", "sleep 47.75 >/dev/null 2>&1 & echo $!"]
        shell.currentDirectoryURL = folder.url
        shell.standardOutput = output
        try shell.run()
        let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        let letGo = try #require(Int32(text.trimmingCharacters(in: .whitespacesAndNewlines)))
        defer { child.terminate(); kill(letGo, SIGTERM) }
        own = [child.processIdentifier, letGo]
        shell.waitUntilExit()
        send("PostToolUse", "bash")
        send("Stop")

        func settles(to count: Int) async -> Bool {
            let deadline = ContinuousClock.now + .seconds(5)
            while left() != count, ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(50)) }
            return left() == count
        }
        #expect(await settles(to: 2))
        kill(letGo, SIGTERM)
        #expect(await settles(to: 1))
        child.terminate()
        child.waitUntilExit()
        #expect(await settles(to: 0))
    }
}

import Foundation
import Testing
@testable import Overhead

/// Claude Code's own child for an allowed Bash command, as seen with Claude Code v2.1.337.
private func claudeShell(_ quoted: String, shell: String = "/bin/zsh") -> String {
    "\(shell) -c source /Users/me/.claude/shell-snapshots/snapshot-zsh-1.sh && setopt NO_EXTENDED_GLOB "
        + "2>/dev/null || true && eval \(quoted) < /dev/null && pwd -P >| /tmp/claude-ab12-cwd"
}

struct TerminalAnswerMatcherTests {
    @Test func theObservedChildMatchesItsCommand() {
        let child = claudeShell("'mkdir hooktest-two && sleep 25'")
        #expect(TerminalAnswer.matches(command: "mkdir hooktest-two && sleep 25", processCommand: child))
    }

    @Test func bashOrShRunningItMatchesToo() {
        #expect(TerminalAnswer.matches(command: "ls", processCommand: claudeShell("'ls'", shell: "/bin/bash")))
        #expect(TerminalAnswer.matches(command: "ls", processCommand: claudeShell("'ls'", shell: "/bin/sh")))
    }

    @Test func singleQuotesInTheCommandAreMatchedEscaped() {
        let command = "echo 'hi there' && grep -n 'a b' f"
        let child = claudeShell("'echo '\\''hi there'\\'' && grep -n '\\''a b'\\'' f'")
        #expect(TerminalAnswer.matches(command: command, processCommand: child))
        // The other common escaping of a quote inside single quotes.
        let other = claudeShell("'echo '\"'\"'hi there'\"'\"' && grep -n '\"'\"'a b'\"'\"' f'")
        #expect(TerminalAnswer.matches(command: command, processCommand: other))
    }

    @Test func newlinesDollarsAndBackslashesAreLiteral() {
        let command = "ssh host \\\n  ls -la $HOME\nprintf '%s\\n' \"$PATH\""
        let child = claudeShell("'ssh host \\\n  ls -la $HOME\nprintf '\\''%s\\n'\\'' \"$PATH\"'")
        #expect(TerminalAnswer.matches(command: command, processCommand: child))
    }

    @Test func aLongerCommandThatStartsWithItDoesNotMatch() {
        let child = claudeShell("'sleep 25'")
        #expect(!TerminalAnswer.matches(command: "sleep 2", processCommand: child))
        // A command that ends where a longer one only has a quote of its own.
        let quoted = claudeShell("'echo a'\\''b'")
        #expect(!TerminalAnswer.matches(command: "echo a", processCommand: quoted))
        #expect(TerminalAnswer.matches(command: "echo a'b", processCommand: quoted))
    }

    @Test func otherChildrenOfTheAgentDoNotMatch() {
        let command = "npm test"
        #expect(!TerminalAnswer.matches(command: command, processCommand: "/bin/sh /Users/me/.claude/hooks/overhead-bridge.sh permission claude"))
        #expect(!TerminalAnswer.matches(command: command, processCommand: "node /opt/mcp/server.js --stdio"))
        #expect(!TerminalAnswer.matches(command: command, processCommand: "caffeinate -i -w 123"))
        #expect(!TerminalAnswer.matches(command: command, processCommand: claudeShell("'npm run build'")))
        // The command named elsewhere in an argument is not its eval.
        #expect(!TerminalAnswer.matches(command: command, processCommand: "grep 'npm test' log.txt"))
        #expect(!TerminalAnswer.matches(command: "", processCommand: claudeShell("''")))
    }

    @Test func aWordGluedAfterTheClosingQuoteIsAnotherCommand() {
        #expect(!TerminalAnswer.matches(command: "foo", processCommand: claudeShell("'foo'bar")))
        #expect(!TerminalAnswer.matches(command: "foo", processCommand: "/bin/zsh -c eval 'foo'bar"))
        #expect(TerminalAnswer.matches(command: "foo", processCommand: "/bin/zsh -c eval 'foo'"))
        #expect(TerminalAnswer.matches(command: "foo", processCommand: "/bin/zsh -c eval 'foo'\n"))
    }

    @Test func aNonShellChildNamingTheEvalDoesNotMatch() {
        let needle = "eval 'npm test' < /dev/null"
        #expect(!TerminalAnswer.matches(command: "npm test", processCommand: "/usr/bin/grep -F \(needle) log.txt"))
        #expect(!TerminalAnswer.matches(command: "npm test", processCommand: "/opt/helper --why \(needle)"))
        #expect(!TerminalAnswer.matches(command: "npm test", processCommand: "/opt/zshelper -c \(needle)"))
    }
}

/// Children of agent processes, set by each test.
final class FakeChildProcesses: ChildProcessListing {
    var children: [Int32: [ChildProcess]] = [:]
    var asked: [Int32] = []

    func children(of pid: Int32) -> [ChildProcess] {
        asked.append(pid)
        return children[pid] ?? []
    }
}

@MainActor
struct TerminalAnswerModuleTests {
    final class Shell {
        var now: TimeInterval = 0
        var peeks: [PeekItem] = []
        var withdrawn: [String] = []
    }

    private func make() -> (AgentsModule, AgentFakeServer, FakeChildProcesses, Shell) {
        let server = AgentFakeServer(), processes = FakeChildProcesses(), shell = Shell()
        let module = AgentsModule(
            server: server, isAlive: { _ in true }, usage: AgentFakeUsageSource(), processes: processes
        )
        module.attach(ModuleContext(
            now: { shell.now },
            changed: {},
            peek: { shell.peeks.append($0) },
            showSection: { _ in },
            holdOpen: { _, _ in },
            withdraw: { shell.withdrawn.append($0) }
        ))
        return (module, server, processes, shell)
    }

    private func request(_ id: String, command: String = "ssh host uptime", agent: AgentKind = .claude, tool: String = "Bash", session: String = "s1") -> HookMessage {
        agentHook("PermissionRequest", mode: .permission, agent: agent, id: id, session: session, pid: 500, tool: tool, summary: command, detail: command)
    }

    private func running(_ command: String, pid: Int32 = 900) -> ChildProcess {
        ChildProcess(pid: pid, command: claudeShell("'\(command.replacingOccurrences(of: "'", with: "'\\''"))'"))
    }

    @Test func aBashRequestAllowedInTheTerminalIsDismissedOnTheNextTickWithNoReply() {
        let (module, server, processes, shell) = make()
        server.send(agentHook("PreToolUse", pid: 500, tool: "Bash", summary: "ssh host uptime"))
        server.send(request("a"))
        module.probeTerminalAnswers()
        #expect(module.sessions.approvals.map(\.id) == ["a"])

        processes.children[500] = [running("ssh host uptime")]
        module.probeTerminalAnswers()
        #expect(module.sessions.approvals.isEmpty)
        #expect(server.dismissed == ["a"])
        #expect(server.answered.isEmpty)
        #expect(shell.withdrawn == ["live.agentApproval"])
        // The command runs: its row is not failed.
        #expect(module.sessions.sessions.first?.steps.map(\.state) == [.running])
    }

    @Test func otherChildrenLeaveTheRequestWaiting() {
        let (module, server, processes, _) = make()
        server.send(request("a"))
        processes.children[500] = [
            running("ssh other uptime"),
            ChildProcess(pid: 901, command: "node /opt/mcp/server.js --stdio"),
            ChildProcess(pid: 902, command: "/bin/sh /Users/me/.claude/hooks/overhead-bridge.sh permission claude"),
        ]
        module.probeTerminalAnswers()
        #expect(module.sessions.approvals.map(\.id) == ["a"])
        #expect(server.dismissed.isEmpty)
    }

    @Test func codexAndOtherToolsAreNeverProbed() {
        let (module, server, processes, _) = make()
        server.send(request("c", agent: .codex, session: "c1"))
        server.send(request("e", tool: "Edit", session: "s2"))
        processes.children[500] = [running("ssh host uptime")]
        module.probeTerminalAnswers()
        #expect(processes.asked.isEmpty)
        #expect(module.sessions.approvals.map(\.id) == ["c", "e"])
    }

    @Test func theSameCommandAlreadyRunningBeforeTheRequestDoesNotCount() {
        let (module, server, processes, _) = make()
        processes.children[500] = [running("ssh host uptime", pid: 800)]
        server.send(request("a"))
        module.probeTerminalAnswers()
        #expect(module.sessions.approvals.map(\.id) == ["a"])

        processes.children[500]?.append(running("ssh host uptime", pid: 801))
        module.probeTerminalAnswers()
        #expect(module.sessions.approvals.isEmpty)
    }

    @Test func itsPostToolUseLaterClosesTheRowAndBringsNothingBack() {
        let (module, server, processes, _) = make()
        server.send(agentHook("PreToolUse", pid: 500, tool: "Bash", summary: "ssh host uptime"))
        server.send(request("a"))
        processes.children[500] = [running("ssh host uptime")]
        module.probeTerminalAnswers()
        server.send(agentHook("PostToolUse", pid: 500, tool: "Bash", summary: "ssh host uptime"))
        #expect(module.sessions.approvals.isEmpty)
        #expect(server.dismissed == ["a"])
        #expect(module.sessions.sessions.first?.steps.map(\.state) == [.done])
        module.answer("a", .allow)
        #expect(server.answered.isEmpty)
    }

    @Test func oneNewChildAnswersOnlyTheOldestOfTwoIdenticalRequests() {
        let (module, server, processes, _) = make()
        server.send(request("a"))
        server.send(request("b"))
        processes.children[500] = [running("ssh host uptime")]
        module.probeTerminalAnswers()
        #expect(module.sessions.approvals.map(\.id) == ["b"])
        #expect(server.dismissed == ["a"])
        // The same child never answers the second one later.
        module.probeTerminalAnswers()
        #expect(module.sessions.approvals.map(\.id) == ["b"])
        processes.children[500]?.append(running("ssh host uptime", pid: 901))
        module.probeTerminalAnswers()
        #expect(module.sessions.approvals.isEmpty)
    }

    @Test func aChildUnreadableWhenTheRequestArrivedNeverCounts() {
        let (module, server, processes, _) = make()
        processes.children[500] = [ChildProcess(pid: 800, command: nil)]
        server.send(request("a"))
        processes.children[500] = [running("ssh host uptime", pid: 800)]
        module.probeTerminalAnswers()
        #expect(module.sessions.approvals.map(\.id) == ["a"])
        #expect(server.dismissed.isEmpty)
    }

    @Test func anotherRequestStillWaitingKeepsItsPeek() {
        let (module, server, processes, shell) = make()
        server.send(request("a"))
        server.send(request("b", command: "make deploy", session: "s2"))
        processes.children[500] = [running("ssh host uptime")]
        module.probeTerminalAnswers()
        #expect(module.sessions.approvals.map(\.id) == ["b"])
        #expect(shell.withdrawn.isEmpty)
    }
}

struct TerminalAnswerSessionTests {
    @Test func answeredInTheTerminalLeavesTheRowRunning() {
        var sessions = AgentSessions()
        _ = sessions.receive(agentHook("PreToolUse", tool: "Bash", summary: "npm test"), now: 1)
        _ = sessions.receive(agentPermission("a"), now: 2)
        let first = sessions.answeredInTerminal("a", now: 2)
        let again = sessions.answeredInTerminal("a", now: 2)
        #expect(first)
        #expect(!again)
        #expect(sessions.approvals.isEmpty)
        #expect(sessions.sessions.first?.steps.map(\.state) == [.running])
    }
}

/// The live lister against a real child of this test process, left to end on its own.
struct LiveChildProcessesTests {
    @Test func itSeesOurOwnShellChildAndItsEval() throws {
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/bin/sh")
        child.arguments = ["-c", "eval 'sleep 1 && echo '\\''done'\\''' < /dev/null"]
        child.standardOutput = FileHandle.nullDevice
        try child.run()
        defer { child.waitUntilExit() }
        let listed = LiveChildProcesses().children(of: getpid())
        let found = try #require(listed.first { $0.pid == child.processIdentifier }?.command)
        #expect(TerminalAnswer.matches(command: "sleep 1 && echo 'done'", processCommand: found))
        #expect(!TerminalAnswer.matches(command: "sleep 1", processCommand: found))
        #expect(LiveChildProcesses().children(of: 1).allSatisfy { $0.pid > 0 })
    }
}

import Darwin
import Foundation

/// A process of this user: enough to tell who started it and when.
struct UserProcess: Equatable, Sendable {
    var pid: Int32
    var parent: Int32
    var name: String
    var started: Date

    /// Every process of this user now.
    static func all() -> [UserProcess] {
        let estimate = proc_listallpids(nil, 0)
        guard estimate > 0 else { return [] }
        // Room for those that start meanwhile; unused slots stay 0.
        var pids = [pid_t](repeating: 0, count: Int(estimate) + 64)
        _ = pids.withUnsafeMutableBytes { proc_listallpids($0.baseAddress, Int32($0.count)) }
        let size = Int32(MemoryLayout<proc_bsdinfo>.stride), user = getuid()
        return pids.compactMap { pid in
            var info = proc_bsdinfo()
            guard pid > 1, proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size,
                  info.pbi_uid == user, info.pbi_status != UInt32(SZOMB) else { return nil }
            let name = withUnsafeBytes(of: &info.pbi_comm) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            let started = TimeInterval(info.pbi_start_tvsec) + TimeInterval(info.pbi_start_tvusec) / 1e6
            return UserProcess(pid: pid, parent: Int32(bitPattern: info.pbi_ppid), name: name, started: Date(timeIntervalSince1970: started))
        }
    }
}

/// The commands agents leave running when their turn ends or stops at a question, where they do not
/// say so themselves: Claude Code does at a Stop only, the others never. A command is a process that started while the agent ran a
/// shell tool, and either still belongs to the agent or was let go inside the project's folder.
/// So helpers (MCP and language servers), which start outside shell tools, do not count; those an
/// agent starts together with a command are told apart by how it runs them.
struct AgentCommands: Equatable {
    /// Hooks arrive a little before or after what they report.
    static let slack: TimeInterval = 2
    /// A long turn runs hundreds of commands, and a server from its start may still run.
    static let windowCap = 2000
    /// These hold nothing up themselves.
    static let ignored: Set<String> = ["caffeinate"]

    struct Turn: Equatable {
        var pid: Int32
        var cwd: String
        /// When shell tools ran, oldest first; the last may still be open.
        var windows: [Window] = []
        /// On the shell clock; nil while the agent works.
        var endedAt: TimeInterval?
        /// The agent told itself what is left. omp lists its own jobs only, not what a command let go
        /// with `&`: for the others the report counts while it names some.
        var isReported = false
        /// The agent's process is gone and its id may be another's: only what it let go counts.
        var isGone = false
        /// The agent's last word, on both clocks.
        var lastEvent: (now: TimeInterval, date: Date)

        static func == (a: Turn, b: Turn) -> Bool {
            a.pid == b.pid && a.cwd == b.cwd && a.windows == b.windows && a.endedAt == b.endedAt && a.isGone == b.isGone
                && a.isReported == b.isReported
                && a.lastEvent == b.lastEvent
        }
    }

    struct Window: Equatable {
        var from: Date
        var to: Date?
        /// Shell tools still running.
        var open: [Shell] = []
    }

    struct Shell: Equatable {
        var toolUseId: String?
        var caller: String?
        var from: Date
    }

    private(set) var turns: [AgentSessions.SessionID: Turn] = [:]

    mutating func note(_ message: HookMessage, isWorking: Bool, now: TimeInterval, date: Date) {
        let key = AgentSessions.SessionID(agent: message.agent, sessionId: message.sessionId)
        // Nothing new begins, and what still runs counts on from the turn's end.
        if message.event == "SessionEnd" {
            if turns[key]?.endedAt == nil { end(key, now: now, date: date) }
            return
        }
        var turn = turns[key] ?? Turn(pid: message.pid, cwd: message.cwd, lastEvent: (now, date))
        turn.pid = message.pid
        turn.isGone = false
        turn.lastEvent = (now, date)
        if !message.cwd.isEmpty { turn.cwd = message.cwd }
        // One turned down in the terminal never ends by itself: its caller's next tool tells.
        if message.event == "PreToolUse" {
            turn.close(at: date) { $0.caller == message.subagentId && date.timeIntervalSince($0.from) > AgentSessions.sideBySide }
        }
        switch message.event {
        case "PreToolUse" where message.runsCommand && isWorking:
            let shell = Shell(toolUseId: message.toolUseId, caller: message.subagentId, from: date)
            if let last = turn.windows.indices.last, turn.windows[last].to == nil {
                turn.windows[last].open.append(shell)
            } else {
                turn.windows.append(Window(from: date, open: [shell]))
                turn.windows.removeFirst(max(0, turn.windows.count - Self.windowCap))
            }
        case "PostToolUse", "PostToolUseFailure", "PermissionDenied":
            if message.runsCommand, let shells = turn.windows.last?.open,
               let ended = shells.first(where: { $0.toolUseId == message.toolUseId && $0.caller == message.subagentId })
                ?? shells.first(where: { $0.toolUseId == nil || message.toolUseId == nil }) {
                var isDone = false
                turn.close(at: date) { shell in
                    guard !isDone, shell == ended else { return false }
                    isDone = true
                    return true
                }
            }
        case "Stop", "StopFailure", "Interrupt":
            turn.isReported = Self.isReported(message)
            if let last = turn.windows.indices.last, turn.windows[last].to == nil { turn.windows[last].to = date }
            turn.endedAt = now
        case "SubagentStop" where turn.endedAt != nil && message.backgroundTasks != nil:
            turn.isReported = Self.isReported(message)
        default:
            break
        }
        if isWorking { (turn.endedAt, turn.isReported) = (nil, false) }
        turns[key] = turn
    }

    private static func isReported(_ message: HookMessage) -> Bool {
        message.backgroundTasks.map { message.agent == .claude || $0 > 0 } ?? false
    }

    /// Ends the turns of sessions no longer at work that never said so: an interrupt sends no
    /// Stop, and an event that overtook the Stop looks like new work until the session goes quiet.
    mutating func settle(working: Set<AgentSessions.SessionID>) {
        for (key, turn) in turns where turn.endedAt == nil && !working.contains(key) {
            end(key, now: turn.lastEvent.now, date: turn.lastEvent.date)
        }
    }

    private mutating func end(_ key: AgentSessions.SessionID, now: TimeInterval, date: Date) {
        guard let turn = turns[key] else { return }
        turns[key]?.endedAt = now
        if let last = turn.windows.indices.last, turn.windows[last].to == nil { turns[key]?.windows[last].to = date }
    }

    /// Notes the agents that are gone, whose turns have ended with them, and forgets turns too
    /// old to hold anything.
    mutating func prune(now: TimeInterval, isAlive: (Int32) -> Bool) {
        for (key, turn) in turns where !turn.isGone && !isAlive(turn.pid) {
            turns[key]?.isGone = true
            if turn.endedAt == nil { end(key, now: turn.lastEvent.now, date: turn.lastEvent.date) }
        }
        turns = turns.filter { _, turn in turn.endedAt.map { now - $0 <= KeepAwakePolicy.backgroundLimit } ?? true }
    }

    /// Turns that ended, or stopped at a question at the time in `asking`, with a command still
    /// running. `processes` and `folder` are asked only when
    /// some turn ran one.
    func left(asking: [AgentSessions.SessionID: (since: TimeInterval, date: Date)] = [:], processes: () -> [UserProcess], folder: (Int32) -> String?,
              arguments: (Int32) -> [String]?) -> [AgentBackgroundWork] {
        let ended = turns.compactMap { key, turn -> (agent: AgentKind, turn: Turn, since: TimeInterval, until: Date)? in
            guard !turn.isReported, !turn.windows.isEmpty else { return nil }
            if let endedAt = turn.endedAt { return (key.agent, turn, endedAt, .distantFuture) }
            // Whoever asks starts nothing: what appears meanwhile is a helper.
            return asking[key].map { (key.agent, turn, $0.since, $0.date) }
        }
        .sorted { $0.since > $1.since }
        guard !ended.isEmpty else { return [] }
        let all = processes()
        let byPID = Dictionary(all.map { ($0.pid, $0) }, uniquingKeysWith: { first, _ in first })
        // One agent process may serve several sessions: a command counts once.
        var claimed: Set<Int32> = []
        return ended.compactMap { agent, turn, since, until in
            let own = all.filter { process in
                !claimed.contains(process.pid) && process.pid != turn.pid && !Self.ignored.contains(process.name)
                    && (process.parent == 1 || (!turn.isGone && Self.belongs(process, to: turn.pid, of: agent, in: byPID, arguments: arguments)))
                    && !Self.isHelper(process, of: agent, pid: turn.pid)
                    && turn.ran(at: process.started) && process.started <= until
                    && (process.parent != 1 || Self.isInside(turn.cwd, folder(process.pid)))
            }
            let pids = Set(own.map(\.pid))
            claimed.formUnion(pids)
            // A shell and what it runs are one command.
            let commands = own.count { !pids.contains($0.parent) }
            return commands > 0 ? AgentBackgroundWork(tasks: commands, since: since) : nil
        }
    }

    /// Under the agent, and for Claude Code under a shell of its Bash tool: it starts watchers and
    /// servers of its own at any time.
    private static func belongs(
        _ process: UserProcess, to pid: Int32, of agent: AgentKind, in processes: [Int32: UserProcess], arguments: (Int32) -> [String]?
    ) -> Bool {
        var top = process
        for _ in 0..<32 {
            if top.parent == pid {
                guard agent == .claude else { return true }
                // One that cannot be read may run a command: better awake than asleep under it.
                return arguments(top.pid).map { TerminalAnswer.isCommandShell($0.joined(separator: " ")) }
                    ?? TerminalAnswer.shells.contains(top.name)
            }
            guard let next = processes[top.parent] else { return false }
            top = next
        }
        return false
    }

    /// Codex's own `codex-code-mode-host`, which stays once started; macOS cuts the name.
    private static func isHelper(_ process: UserProcess, of agent: AgentKind, pid: Int32) -> Bool {
        agent == .codex && process.parent == pid && process.name.hasPrefix("codex-code-mode")
    }

    /// Its shell is gone (`command &`, `nohup`), so launchd is its parent; it still works in the
    /// project. A session in the home folder or above says nothing about whose it is.
    private static func isInside(_ cwd: String, _ folder: String?) -> Bool {
        guard !cwd.isEmpty, let folder else { return false }
        let project = URL(fileURLWithPath: cwd).resolvingSymlinksInPath().path
        guard !(NSHomeDirectory() + "/").hasPrefix(project == "/" ? project : project + "/") else { return false }
        let place = URL(fileURLWithPath: folder).resolvingSymlinksInPath().path
        return place == project || place.hasPrefix(project + "/")
    }
}

extension AgentCommands.Turn {
    /// Ends these shells, and the window with the last of them.
    fileprivate mutating func close(at date: Date, where match: (AgentCommands.Shell) -> Bool) {
        guard let last = windows.indices.last, windows[last].to == nil else { return }
        windows[last].open.removeAll(where: match)
        if windows[last].open.isEmpty { windows[last].to = date }
    }

    fileprivate func ran(at date: Date) -> Bool {
        windows.contains { window in
            date >= window.from.addingTimeInterval(-AgentCommands.slack)
                && window.to.map { date <= $0.addingTimeInterval(AgentCommands.slack) } ?? true
        }
    }
}

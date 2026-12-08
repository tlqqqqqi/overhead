import Foundation

/// The agents' sessions, their steps and the approvals waiting for the user. Plain rules, fed hook
/// messages and a clock; the module owns one and the server answers what it decides.
///
/// Never allow by default: a request leaves the queue only by the user's answer, its connection
/// closing, its session moving on or its command starting (answered in the terminal) or its
/// session going away.
struct AgentSessions: Equatable {
    static let stepCap = 50
    /// A session with no event for this long, and no tool running, is gone, so nothing shows
    /// "working" forever.
    static let silenceLimit: TimeInterval = 600
    /// A tool still running (a long build) holds its session this long without an event.
    static let busySilenceLimit: TimeInterval = 7200
    /// A finished turn shows "Done" (or the error) and the last reply this long, then leaves;
    /// longer while the user has it on screen. No history is kept.
    static let doneLinger: TimeInterval = 60
    /// More waiting requests than this are left to the terminal.
    static let approvalCap = 16
    /// Their `allow` needs a rewritten input the notch cannot give.
    static let terminalOnlyTools: Set<String> = ["AskUserQuestion", "ExitPlanMode"]

    enum Decision: String, Equatable, Sendable { case allow, deny }

    struct SessionID: Hashable, Sendable {
        var agent: AgentKind
        var sessionId: String
    }

    struct Step: Equatable, Identifiable {
        enum State: Equatable { case running, done, failed }
        let id: Int
        /// Tool name, or the subagent's type.
        var title: String
        var summary: String
        var state: State
        var toolUseId: String?
        var subagentId: String?
    }

    /// A subagent the session started, nested one level under it.
    struct Subagent: Equatable, Identifiable {
        enum State: Equatable { case running, done }
        /// `agent_id`.
        let id: String
        /// `agent_type`: Explore, Plan, general-purpose...
        var type: String
        /// The description the parent's Agent call gave it.
        var task: String?
        /// Its latest tool call, one line.
        var current: String?
        var state: State
        /// Its own SubagentStop came: a late tool event cannot run it again. A subagent only
        /// marked done because its parent's turn ended can (it may work in the background).
        var stopped = false
        /// Seen first in a tool event, before its SubagentStart: the start fills type and task.
        var provisional = false
    }

    /// An Agent tool call not yet matched to the subagent it starts.
    struct PendingTask: Equatable {
        var type: String
        var description: String
        /// The Agent call's `tool_use_id`, to retire it when the call fails or is denied.
        var toolUseId: String?
    }

    /// Subagents kept per session; the oldest finished ones go first.
    static let subagentCap = 24
    /// Agent tools whose `description` names a subagent's task (`Task` is the older name).
    static let spawnTools: Set<String> = ["Agent", "Task"]

    struct Session: Equatable, Identifiable {
        enum Phase: Equatable {
            /// Started, nothing asked yet.
            case idle
            case working
            /// The turn ended; `failed` when it ended on an error.
            case finished(failed: Bool)
        }

        let id: SessionID
        var cwd: String
        var pid: Int32
        /// the user's last real prompt, never wrapper text (`userPrompt`).
        var instruction: String?
        /// The agent's final reply of the finished turn.
        var lastReply: String?
        /// When the last turn ended; nil while working or idle.
        var finishedAt: TimeInterval?
        var steps: [Step] = []
        var phase: Phase = .idle
        var lastEvent: TimeInterval
        /// When the current (or last) turn began: its instruction, or its first work.
        var turnStartedAt: TimeInterval
        /// Steps started this turn, past the cap too.
        var stepCount = 0
        var subagents: [Subagent] = []
        /// Agent calls waiting for their SubagentStart, oldest first.
        var pendingTasks: [PendingTask] = []
        /// Subagents that stopped on their own and left the list: a late tool event of theirs
        /// does not bring them back. The newest `subagentCap * 4`.
        var stoppedSubagents: [String] = []
        var agent: AgentKind { id.agent }
        /// Working with no tool or subagent running: the model is thinking.
        var isThinking: Bool { isWorking && !steps.contains { $0.state == .running } }
        var folder: String { AgentSessions.folder(of: cwd) }
        var isWorking: Bool { phase == .working }
    }

    /// Why a session's switcher icon carries a dot.
    enum News: Equatable { case approval, done, failed }

    struct Approval: Equatable, Identifiable {
        /// The bridge's request id.
        let id: String
        var session: SessionID
        var cwd: String
        var toolName: String
        var summary: String
        /// The whole input, shown when the card's command is expanded.
        var detail: String
        var description: String?
        var receivedAt: TimeInterval
        var agent: AgentKind { session.agent }
        var folder: String { AgentSessions.folder(of: cwd) }
    }

    /// What one message did, for the module to act on.
    struct Effect: Equatable {
        /// For a permission request: false means answer nothing (the terminal asks).
        var accepted = false
        /// A turn that just ended.
        var finished: Session?
        /// A turn the user just began with a real prompt (wrapper prompts do not count).
        var started: Session?
        /// Requests dropped because their session moved on: close their connections.
        var dismissed: [String] = []
    }

    /// In order of their first event.
    private(set) var sessions: [Session] = []
    /// Oldest first.
    private(set) var approvals: [Approval] = []
    private var nextStepID = 0

    var working: [Session] { sessions.filter(\.isWorking) }

    static func folder(of cwd: String) -> String {
        let name = (cwd as NSString).lastPathComponent
        return name.isEmpty ? cwd : name
    }

    /// The prompt as the user typed it, or nil for text the agent itself feeds in as a prompt:
    /// a message that starts with an XML-like tag (`<agent-message ...>`, `<task-notification>`,
    /// `<system-reminder>`, `<local-command-...>`, `<command-name>`), or nothing at all.
    static func userPrompt(_ raw: String?) -> String? {
        guard let text = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        let scalars = Array(text.unicodeScalars.prefix(64))
        if scalars.count > 2, scalars[0] == "<", CharacterSet.letters.contains(scalars[1]) {
            let nameChars = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_:."))
            var index = 2
            while index < scalars.count, nameChars.contains(scalars[index]) { index += 1 }
            if index < scalars.count, scalars[index] == ">" || scalars[index] == "/" || CharacterSet.whitespaces.contains(scalars[index]) {
                return nil
            }
        }
        return text
    }

    /// The sessions in the order the page shows them: the one the user chose while it exists, then
    /// those with a waiting request (oldest request first), then the most recently active.
    func order(pinned: SessionID?) -> [SessionID] {
        let waiting = approvals.map(\.session)
        let ranked = sessions.sorted { a, b in
            let wa = waiting.firstIndex(of: a.id), wb = waiting.firstIndex(of: b.id)
            switch (wa, wb) {
            case let (x?, y?): return x < y
            case (_?, nil): return true
            case (nil, _?): return false
            default: return a.lastEvent > b.lastEvent
            }
        }.map(\.id)
        guard let pinned, ranked.contains(pinned) else { return ranked }
        return [pinned] + ranked.filter { $0 != pinned }
    }

    /// A waiting request, or a turn that ended.
    func news(_ id: SessionID) -> News? {
        if approvals.contains(where: { $0.session == id }) { return .approval }
        switch sessions.first(where: { $0.id == id })?.phase {
        case .finished(failed: false): return .done
        case .finished(failed: true): return .failed
        default: return nil
        }
    }

    mutating func receive(_ message: HookMessage, now: TimeInterval) -> Effect {
        var effect = Effect()
        let key = SessionID(agent: message.agent, sessionId: message.sessionId)
        let quietBefore = sessions.first(where: { $0.id == key }).map { now - $0.lastEvent } ?? .infinity
        let index = touch(key, message: message, now: now)

        switch message.event {
        case "PermissionRequest":
            startWorking(index, now: now)
            effect.accepted = enqueue(message, key: key, now: now)
        case "UserPromptSubmit" where continuesTurn(index, key: key, quietFor: quietBefore):
            // Typed while the agent works: the same turn goes on - no start
            // peek, steps, timer and waiting requests stay; only the shown prompt changes.
            sessions[index].instruction = Self.userPrompt(message.prompt) ?? sessions[index].instruction
        case "UserPromptSubmit" where Self.userPrompt(message.prompt) == nil:
            // Wrapper text (a slash command such as /clear): no turn runs, but a request
            // still waiting is over.
            effect.dismissed = dismiss { $0.session == key }
        case "UserPromptSubmit":
            effect.dismissed = dismiss { $0.session == key }
            sessions[index].instruction = Self.userPrompt(message.prompt) ?? sessions[index].instruction
            sessions[index].lastReply = nil
            sessions[index].finishedAt = nil
            sessions[index].steps = []
            sessions[index].stepCount = 0
            // A subagent still running (in the background) carries over; finished ones go.
            let stopped = sessions[index].subagents.filter(\.stopped).map(\.id)
            sessions[index].stoppedSubagents = Array((sessions[index].stoppedSubagents + stopped).suffix(Self.subagentCap * 4))
            sessions[index].subagents.removeAll { $0.state == .done }
            sessions[index].pendingTasks = []
            sessions[index].phase = .working
            sessions[index].turnStartedAt = now
            if Self.userPrompt(message.prompt) != nil { effect.started = sessions[index] }
        case "PreToolUse":
            startWorking(index, now: now)
            noteSubagentWork(message, at: index)
            // The same command again: the earlier row was denied or lapsed and never closed.
            closeRunning(at: index) { $0.subagentId == nil && $0.title == (message.toolName ?? "Tool") && $0.summary == (message.toolSummary ?? "") }
            append(Step(
                id: 0, title: message.toolName ?? "Tool", summary: message.toolSummary ?? "",
                state: .running, toolUseId: message.toolUseId
            ), to: index)
        case "PostToolUse", "PostToolUseFailure":
            let failed = message.event == "PostToolUseFailure"
            effect.dismissed = dismiss {
                $0.session == key && $0.toolName == message.toolName && $0.summary == message.toolSummary
            }
            startWorking(index, now: now)
            finishStep(message, failed: failed, at: index)
            if failed { retireSpawn(message, at: index) }
        case "PermissionDenied":
            retireSpawn(message, at: index)
            closeRows(of: approvals.filter { $0.session == key })
            effect.dismissed = dismiss { $0.session == key }
        case "SubagentStart":
            startWorking(index, now: now)
            // A repeated start changes nothing: no second step, no task taken from another.
            if startSubagent(message, at: index) {
                append(Step(
                    id: 0, title: message.subagentType ?? "Subagent", summary: "Subagent",
                    state: .running, subagentId: message.subagentId
                ), to: index)
            }
        case "SubagentStop":
            if let step = sessions[index].steps.lastIndex(where: {
                $0.state == .running && $0.subagentId != nil && $0.subagentId == message.subagentId
            }) {
                sessions[index].steps[step].state = .done
            }
            if let subagent = sessions[index].subagents.firstIndex(where: { $0.id == message.subagentId }) {
                sessions[index].subagents[subagent].state = .done
                sessions[index].subagents[subagent].stopped = true
            }
        case "Stop", "StopFailure":
            effect.dismissed = dismiss { $0.session == key }
            // The turn is over: nothing still runs (denied or lapsed tools never report).
            closeRunning(at: index) { _ in true }
            // Nor does a subagent show running under a finished session; one that still works
            // in the background runs again at its next tool call.
            for subagent in sessions[index].subagents.indices { sessions[index].subagents[subagent].state = .done }
            sessions[index].pendingTasks = []
            sessions[index].phase = .finished(failed: message.event == "StopFailure")
            sessions[index].finishedAt = now
            sessions[index].lastReply = message.lastReply
            effect.finished = sessions[index]
        case "SessionEnd":
            effect.dismissed = dismiss { $0.session == key }
            sessions.remove(at: index)
        default:
            break
        }
        return effect
    }

    /// the user's answer. Returns the decision to send when the request is still waiting; nil for
    /// an unknown id or a request already answered or dropped.
    mutating func decide(_ id: String, _ decision: Decision) -> Decision? {
        guard let index = approvals.firstIndex(where: { $0.id == id }) else { return nil }
        let approval = approvals.remove(at: index)
        if decision == .deny {
            closeRows(of: [approval])
            // A denied Agent call starts no subagent: its task must not go to the next one.
            if Self.spawnTools.contains(approval.toolName),
               let session = sessions.firstIndex(where: { $0.id == approval.session }),
               let pending = sessions[session].pendingTasks.lastIndex(where: { $0.description == approval.summary }) {
                sessions[session].pendingTasks.remove(at: pending)
            }
        }
        return decision
    }

    /// the user allowed the request in the terminal (its command started): it leaves the queue and
    /// its step keeps running until its PostToolUse. False when it was no longer waiting.
    mutating func answeredInTerminal(_ id: String) -> Bool {
        dismiss { $0.id == id } != []
    }

    /// The bridge hung up (its deadline, or the agent cancelled the hook).
    mutating func connectionClosed(_ id: String) {
        closeRows(of: approvals.filter { $0.id == id })
        approvals.removeAll { $0.id == id }
    }

    /// Drops sessions whose process is gone, whose finished turn has lingered long enough
    /// (unless `shown` on screen now), or that have been silent too long, with their requests.
    /// Returns the dropped request ids, whose connections must be closed.
    mutating func prune(now: TimeInterval, shown: Set<SessionID> = [], isAlive: (Int32) -> Bool) -> [String] {
        let gone = Set(sessions.filter { isGone($0, now: now, shown: shown) || !isAlive($0.pid) }.map(\.id))
        guard !gone.isEmpty else { return [] }
        sessions.removeAll { gone.contains($0.id) }
        return dismiss { gone.contains($0.session) }
    }

    // MARK: Private

    private func isGone(_ session: Session, now: TimeInterval, shown: Set<SessionID>) -> Bool {
        if let finishedAt = session.finishedAt, now - finishedAt > Self.doneLinger, !shown.contains(session.id) {
            return true
        }
        let busy = session.steps.contains { $0.state == .running }
        return now - session.lastEvent > (busy ? Self.busySilenceLimit : Self.silenceLimit)
    }

    /// A message typed while the agent works continues its turn. Claude Code sends no Stop
    /// on an interrupt (Esc), so "still working" alone cannot tell; the turn must have no
    /// waiting request (one cannot type past a permission dialog) and have a tool running or
    /// have acted within `midTurnQuiet` (a second message 3 s after the first, before any
    /// tool, continues too - trace).
    private func continuesTurn(_ index: Int, key: SessionID, quietFor: TimeInterval) -> Bool {
        let session = sessions[index]
        guard session.isWorking, !approvals.contains(where: { $0.session == key })
        else { return false }
        return session.steps.contains { $0.state == .running } || quietFor < Self.midTurnQuiet
    }

    static let midTurnQuiet: TimeInterval = 20

    private mutating func touch(_ key: SessionID, message: HookMessage, now: TimeInterval) -> Int {
        if let index = sessions.firstIndex(where: { $0.id == key }) {
            sessions[index].lastEvent = now
            if !message.cwd.isEmpty { sessions[index].cwd = message.cwd }
            sessions[index].pid = message.pid
            return index
        }
        sessions.append(Session(id: key, cwd: message.cwd, pid: message.pid, lastEvent: now, turnStartedAt: now))
        return sessions.count - 1
    }

    /// A subagent starts: it takes the oldest waiting Agent call of its type as its task. A row
    /// made from an earlier tool event is completed; a repeated start changes nothing. True
    /// when this was the subagent's first start.
    private mutating func startSubagent(_ message: HookMessage, at index: Int) -> Bool {
        guard let id = message.subagentId, !id.isEmpty else { return true }
        let type = message.subagentType ?? "Subagent"
        let known = sessions[index].subagents.firstIndex { $0.id == id }
        if let known, !sessions[index].subagents[known].provisional { return false }
        var task: String?
        if let pending = sessions[index].pendingTasks.firstIndex(where: { $0.type == type }) {
            let description = sessions[index].pendingTasks.remove(at: pending).description
            task = description.isEmpty ? nil : description
        }
        if let known {
            sessions[index].subagents[known].type = type
            sessions[index].subagents[known].task = task
            sessions[index].subagents[known].provisional = false
            return true
        }
        sessions[index].subagents.append(Subagent(id: id, type: type, task: task, current: nil, state: .running))
        trimSubagents(at: index)
        return true
    }

    private mutating func trimSubagents(at index: Int) {
        while sessions[index].subagents.count > Self.subagentCap {
            let drop = sessions[index].subagents.firstIndex { $0.state == .done } ?? 0
            sessions[index].subagents.remove(at: drop)
        }
    }

    /// An Agent call from the session waits for its subagent; a tool call from inside a
    /// subagent is what that subagent runs now (a subagent first seen here gets a provisional
    /// row). One that stopped on its own stays done.
    private mutating func noteSubagentWork(_ message: HookMessage, at index: Int) {
        if let id = message.subagentId, !id.isEmpty {
            let line = AgentSessions.stepLine(title: message.toolName ?? "Tool", summary: message.toolSummary ?? "")
            if let subagent = sessions[index].subagents.firstIndex(where: { $0.id == id }) {
                guard !sessions[index].subagents[subagent].stopped else { return }
                sessions[index].subagents[subagent].current = line
                sessions[index].subagents[subagent].state = .running
            } else if !sessions[index].stoppedSubagents.contains(id) {
                sessions[index].subagents.append(Subagent(
                    id: id, type: message.subagentType ?? "Subagent", task: nil, current: line,
                    state: .running, provisional: true
                ))
                trimSubagents(at: index)
            }
            return
        }
        if let tool = message.toolName, Self.spawnTools.contains(tool) {
            let description = message.toolSummary == tool ? "" : (message.toolSummary ?? "")
            sessions[index].pendingTasks.append(PendingTask(
                type: message.toolSubagentType ?? "general-purpose", description: description,
                toolUseId: message.toolUseId
            ))
            if sessions[index].pendingTasks.count > Self.subagentCap { sessions[index].pendingTasks.removeFirst() }
        }
    }

    /// An Agent call that failed or was denied starts no subagent: its waiting task goes.
    private mutating func retireSpawn(_ message: HookMessage, at index: Int) {
        guard message.subagentId == nil, let tool = message.toolName, Self.spawnTools.contains(tool) else { return }
        let pending = sessions[index].pendingTasks
        let match = message.toolUseId.flatMap { useId in pending.firstIndex { $0.toolUseId == useId } }
            ?? pending.firstIndex { $0.description == (message.toolSummary ?? "") }
        if let match { sessions[index].pendingTasks.remove(at: match) }
    }

    /// A step in one line: Bash's command alone, any other tool as "Edit  App.swift".
    static func stepLine(title: String, summary: String) -> String {
        if summary.isEmpty { return title }
        return title == "Bash" ? summary : "\(title)  \(summary)"
    }

    private mutating func startWorking(_ index: Int, now: TimeInterval) {
        guard !sessions[index].isWorking else { return }
        sessions[index].phase = .working
        sessions[index].finishedAt = nil
        sessions[index].lastReply = nil
        sessions[index].turnStartedAt = now
    }

    private mutating func enqueue(_ message: HookMessage, key: SessionID, now: TimeInterval) -> Bool {
        let tool = message.toolName ?? ""
        guard !tool.isEmpty,
              !Self.terminalOnlyTools.contains(tool),
              approvals.count < Self.approvalCap,
              !approvals.contains(where: { $0.id == message.requestId })
        else { return false }
        approvals.append(Approval(
            id: message.requestId, session: key, cwd: message.cwd, toolName: tool,
            summary: message.toolSummary ?? tool,
            detail: message.toolDetail ?? message.toolSummary ?? tool,
            description: message.toolDescription, receivedAt: now
        ))
        return true
    }

    /// Marks the running rows of these requests' commands failed: a denied or lapsed request
    /// never gets its PostToolUse.
    private mutating func closeRows(of requests: [Approval]) {
        for request in requests {
            guard let index = sessions.firstIndex(where: { $0.id == request.session }) else { continue }
            closeRunning(at: index) {
                $0.subagentId == nil && $0.title == request.toolName && $0.summary == request.summary
            }
        }
    }

    private mutating func closeRunning(at index: Int, where match: (Step) -> Bool) {
        for step in sessions[index].steps.indices
        where sessions[index].steps[step].state == .running && match(sessions[index].steps[step]) {
            sessions[index].steps[step].state = .failed
        }
    }

    private mutating func dismiss(where match: (Approval) -> Bool) -> [String] {
        let ids = approvals.filter(match).map(\.id)
        approvals.removeAll(where: match)
        return ids
    }

    private mutating func append(_ step: Step, to index: Int) {
        let step = Step(
            id: nextStepID, title: step.title, summary: step.summary, state: step.state,
            toolUseId: step.toolUseId, subagentId: step.subagentId
        )
        nextStepID += 1
        sessions[index].steps.append(step)
        sessions[index].stepCount += 1
        if sessions[index].steps.count > Self.stepCap {
            sessions[index].steps.removeFirst(sessions[index].steps.count - Self.stepCap)
        }
    }

    private mutating func finishStep(_ message: HookMessage, failed: Bool, at index: Int) {
        let steps = sessions[index].steps
        let match: Int?
        if let useId = message.toolUseId, let byId = steps.lastIndex(where: { $0.toolUseId == useId }) {
            match = byId
        } else {
            match = steps.lastIndex { $0.state == .running && $0.subagentId == nil && $0.title == message.toolName }
        }
        if let match {
            sessions[index].steps[match].state = failed ? .failed : .done
        } else {
            append(Step(
                id: 0, title: message.toolName ?? "Tool", summary: message.toolSummary ?? "",
                state: failed ? .failed : .done, toolUseId: message.toolUseId
            ), to: index)
        }
    }
}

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
    /// A working session that went silent leaves the list, but keeps the Mac awake this long after
    /// its last event: the model may think or write for long without a tool.
    static let quietLimit: TimeInterval = 3600
    /// The bridge gives up on a request after 100 s; one that hangs up sooner was answered or withdrawn.
    static let bridgePatience: TimeInterval = 95
    /// Tools that run side by side report within this.
    static let sideBySide: TimeInterval = 5
    /// Hooks sent about when the user interrupts may come in the wrong order within this.
    static let interruptSlack: TimeInterval = 2
    /// A finished turn shows "Done" (or the error) and the last reply this long, then leaves;
    /// longer while the user has it on screen. No history is kept.
    static let doneLinger: TimeInterval = 60
    /// More waiting requests than this are left to the terminal.
    static let approvalCap = 16
    /// Their `allow` needs a rewritten input the notch cannot give.
    static let terminalOnlyTools: Set<String> = ["AskUserQuestion", "ExitPlanMode"]
    /// Tools that end soon after they are allowed.
    /// Lowercased: the harnesses write them differently.
    static let quickTools: Set<String> = [
        "read", "edit", "write", "multiedit", "notebookedit", "apply_patch", "patch", "glob", "grep", "webfetch", "websearch",
    ]

    /// The tool is a question to the user, which only the terminal shows.
    static func isQuestion(_ tool: String?, _ agent: AgentKind) -> Bool {
        terminalOnlyTools.contains(tool ?? "") || (agent == .omp && tool == "ask")
    }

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
        /// The subagent that runs the tool; nil for the session itself.
        var caller: String?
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
        var lastEvent: TimeInterval = 0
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

    struct Prompt: Equatable {
        var id: String?
        var at: TimeInterval
    }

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
        /// The turn of the session itself runs; a subagent in the background may go on after it.
        var isInTurn = false
        /// Its own Agent calls that have not come back: it waits for those subagents.
        var openSpawns: Set<String> = []
        /// The last event of the session itself, not of a subagent.
        var ownEvent: TimeInterval = 0
        /// The newest prompt, and when it came.
        var prompt: Prompt?
        /// When the user interrupted the turn; nil once a new one begins.
        var interruptedAt: TimeInterval?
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
        /// The subagent that asks; nil for the session itself.
        var subagentId: String?
        /// Its answer in the terminal can be told: Claude's shell shows, a quick tool soon reports.
        /// Any other tool may run for long with nothing to see.
        var showsItsAnswer = true
        /// The one who asked has gone on: turned down in the terminal, which sends no event.
        var isOver = false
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
    /// Questions only the terminal asks: the notch cannot, may not, or gave up. Kept until
    /// something shows that the user answered.
    private(set) var unanswered: [Approval] = []
    /// Working sessions dropped for their silence, for Keep awake.
    private(set) var quiet: [SessionID: QuietRecord] = [:]
    /// What finished turns left running or scheduled, for Keep awake. Kept apart from `sessions`,
    /// which drop a finished turn after a minute.
    private(set) var background: [SessionID: BackgroundRecord] = [:]
    private var nextStepID = 0

    struct BackgroundRecord: Equatable {
        var work: AgentBackgroundWork
        var wakeUp: ScheduledWakeUp?
        var pid: Int32
    }

    struct QuietRecord: Equatable {
        var pid: Int32
        var lastEvent: TimeInterval
    }

    /// Sessions where something works that nobody has to answer first.
    func unblocked(now: TimeInterval) -> [Session] { working.filter { !isBlocked($0, now: now) } }

    /// Sessions that only wait for the user, and since when.
    func asking(now: TimeInterval) -> [SessionID: TimeInterval] {
        Dictionary(uniqueKeysWithValues: working.filter { isBlocked($0, now: now) }.map { session in
            (session.id, questions(of: session.id).map(\.receivedAt).min() ?? session.lastEvent)
        })
    }

    /// Subagents that wait for the user: the agent counts them among its background tasks.
    func askingSubagents(of id: SessionID) -> Int {
        Set(questions(of: id).compactMap(\.subagentId)).count
    }

    /// A question of the session's own or of a subagent's waits for the user, here or in the terminal.
    func asks(_ id: SessionID) -> Bool { !questions(of: id).isEmpty }

    private func questions(of id: SessionID) -> [Approval] {
        (approvals + unanswered).filter { $0.session == id && !$0.isOver }
    }

    /// A question stops the one who asks, and the session while it waits for that subagent; not
    /// the subagents beside it. Beside a question only what gave a sign of life counts: a session
    /// that asks is kept for as long as it takes, so nothing else would end the hold.
    private func isBlocked(_ session: Session, now: TimeInterval) -> Bool {
        let askers = Set(questions(of: session.id).map(\.subagentId))
        guard !askers.isEmpty else { return false }
        func isAlive(_ caller: String?, _ lastEvent: TimeInterval) -> Bool {
            let busy = session.steps.contains { $0.state == .running && $0.caller == caller && $0.subagentId == nil }
            return now - lastEvent <= (busy ? Self.busySilenceLimit : Self.silenceLimit)
        }
        if session.subagents.contains(where: { $0.state == .running && !askers.contains($0.id) && isAlive($0.id, $0.lastEvent) }) {
            return false
        }
        return askers.contains(nil) || !session.isInTurn || !session.openSpawns.isEmpty || !isAlive(nil, session.ownEvent)
    }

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

    /// A background task or subagent reports back: Claude Code hands it to the session as a prompt.
    static func isBackgroundResult(_ raw: String?) -> Bool {
        let text = raw?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return ["<task-notification", "<agent-message"].contains(where: text.hasPrefix) && userPrompt(text) == nil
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
        // The turn has long left the list, or ended before Overhead started: only what it left
        // running changes.
        if message.event == "SubagentStop", quietBefore == .infinity, quiet[key] == nil {
            if message.backgroundTasks != nil { noteBackground(message, key: key, since: background[key]?.work.since ?? now) }
            return effect
        }
        let index = touch(key, message: message, now: now)
        // It was at work all the time, whatever this event is.
        if quiet.removeValue(forKey: key) != nil { startWorking(index, now: now) }
        if isOutOfOrder(message, sessions[index], now: now) { return effect }
        if message.event == "UserPromptSubmit" {
            sessions[index].prompt = Prompt(id: message.promptId, at: now)
            sessions[index].interruptedAt = nil
        }

        switch message.event {
        case "PermissionRequest":
            startWorking(index, now: now)
            effect.accepted = enqueue(message, key: key, now: now)
        case "UserPromptSubmit" where continuesTurn(index, key: key, quietFor: quietBefore):
            // Typed while the agent works: the same turn goes on - no start
            // peek, steps, timer and waiting requests stay; only the shown prompt changes.
            unanswered.removeAll { $0.session == key }
            sessions[index].instruction = Self.userPrompt(message.prompt) ?? sessions[index].instruction
        case "UserPromptSubmit" where Self.isBackgroundResult(message.prompt):
            // Claude goes on with what came back: a turn nobody typed, so no start peek.
            effect.dismissed = dismiss { $0.session == key }
            startWorking(index, now: now)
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
        case "TurnStart":
            startWorking(index, now: now)
        case "PreToolUse":
            startWorking(index, now: now)
            // The agent goes on after a question of its own: it was answered, or turned down.
            endQuestions { $0.session == key && $0.subagentId == message.subagentId && now - $0.receivedAt > Self.sideBySide }
            if Self.isQuestion(message.toolName, key.agent) { leaveToTerminal(approval(message, key: key, now: now)) }
            noteSubagentWork(message, at: index)
            // The same command again: the earlier row was denied or lapsed and never closed.
            closeRunning(at: index) { $0.subagentId == nil && $0.title == (message.toolName ?? "Tool") && $0.summary == (message.toolSummary ?? "") }
            append(Step(
                id: 0, title: message.toolName ?? "Tool", summary: message.toolSummary ?? "",
                state: .running, toolUseId: message.toolUseId, caller: message.subagentId
            ), to: index)
        case "PostToolUse", "PostToolUseFailure":
            let failed = message.event == "PostToolUseFailure"
            effect.dismissed = dismiss {
                $0.session == key && $0.toolName == message.toolName && $0.summary == message.toolSummary
            }
            // Hooks run side by side: one that comes after the turn's end is no new work.
            if sessions[index].finishedAt == nil { startWorking(index, now: now) }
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
            if let id = message.subagentId { endQuestions { $0.session == key && $0.subagentId == id } }
            if let step = sessions[index].steps.lastIndex(where: {
                $0.state == .running && $0.subagentId != nil && $0.subagentId == message.subagentId
            }) {
                sessions[index].steps[step].state = .done
            }
            if let subagent = sessions[index].subagents.firstIndex(where: { $0.id == message.subagentId }) {
                sessions[index].subagents[subagent].state = .done
                sessions[index].subagents[subagent].stopped = true
            }
            // After the turn's end it tells what is left; the turn still ended when it did.
            if let record = background[key], message.backgroundTasks != nil {
                noteBackground(message, key: key, since: record.work.since)
            }
        case "Stop", "StopFailure", "Interrupt":
            // A subagent in the background goes on asking after the turn.
            let isStop = message.event == "Stop"
            effect.dismissed = dismiss { $0.session == key && !(isStop && $0.subagentId != nil) }
            // The turn is over: nothing still runs (denied or lapsed tools never report).
            closeRunning(at: index) { _ in true }
            // Nor does a subagent show running under a finished session; one that still works
            // in the background runs again at its next tool call.
            for subagent in sessions[index].subagents.indices { sessions[index].subagents[subagent].state = .done }
            sessions[index].pendingTasks = []
            // The user who interrupts knows it: no news, no "Done".
            let isInterrupt = message.event == "Interrupt"
            sessions[index].phase = isInterrupt ? .idle : .finished(failed: message.event == "StopFailure")
            sessions[index].finishedAt = now
            if isInterrupt { sessions[index].interruptedAt = now }
            sessions[index].lastReply = message.lastReply
            if !isInterrupt { effect.finished = sessions[index] }
            noteBackground(message, key: key, since: now)
        case "SessionEnd":
            effect.dismissed = dismiss { $0.session == key }
            sessions.remove(at: index)
            background[key] = nil
        default:
            break
        }
        noteLife(message, key: key, now: now)
        // At work again: the next Stop says anew what is left.
        if sessions.contains(where: { $0.id == key && $0.isWorking }) { background[key] = nil }
        return effect
    }

    /// Who gave a sign of life, and whether the session itself is in a turn.
    private mutating func noteLife(_ message: HookMessage, key: SessionID, now: TimeInterval) {
        guard let index = sessions.firstIndex(where: { $0.id == key }) else { return }
        if let id = message.subagentId, !id.isEmpty {
            if let subagent = sessions[index].subagents.firstIndex(where: { $0.id == id }) { sessions[index].subagents[subagent].lastEvent = now }
            return
        }
        sessions[index].ownEvent = now
        sessions[index].isInTurn = switch message.event {
        case "Stop", "StopFailure", "Interrupt": false
        case "UserPromptSubmit", "TurnStart", "PreToolUse", "PermissionRequest": sessions[index].isWorking
        default: sessions[index].isInTurn
        }
        guard sessions[index].isInTurn else { sessions[index].openSpawns = []; return }
        guard Self.spawnTools.contains(message.toolName ?? "") else { return }
        let call = message.toolUseId ?? message.toolSummary ?? ""
        switch message.event {
        case "PreToolUse": sessions[index].openSpawns.insert(call)
        case "PostToolUse", "PostToolUseFailure", "PermissionDenied": sessions[index].openSpawns.remove(call)
        default: break
        }
    }

    private mutating func noteBackground(_ message: HookMessage, key: SessionID, since: TimeInterval) {
        let tasks = message.backgroundTasks ?? 0
        guard tasks > 0 || message.wakeUp != nil else {
            background[key] = nil
            return
        }
        background[key] = BackgroundRecord(
            work: AgentBackgroundWork(tasks: tasks, since: since), wakeUp: message.wakeUp, pid: message.pid)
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
    mutating func answeredInTerminal(_ id: String, now: TimeInterval) -> Bool {
        let wasLeft = unanswered.contains { $0.id == id }
        // Its silence counts from here.
        if let request = (approvals + unanswered).first(where: { $0.id == id }),
           let index = sessions.firstIndex(where: { $0.id == request.session }) { sessions[index].lastEvent = now }
        return dismiss { $0.id == id } != [] || wasLeft
    }

    /// The notch lets go of the request and the terminal goes on asking. False when it was no
    /// longer waiting.
    mutating func handToTerminal(_ id: String) -> Bool {
        guard let index = approvals.firstIndex(where: { $0.id == id }) else { return false }
        leaveToTerminal(approvals.remove(at: index))
        return true
    }

    /// The bridge hung up: at its deadline the terminal still asks, before it the agent itself
    /// cancelled the hook.
    mutating func connectionClosed(_ id: String, now: TimeInterval) {
        guard let index = approvals.firstIndex(where: { $0.id == id }) else { return }
        let approval = approvals.remove(at: index)
        if now - approval.receivedAt >= Self.bridgePatience, approval.showsItsAnswer, !approval.isOver {
            leaveToTerminal(approval)
        } else {
            closeRows(of: [approval])
        }
    }

    /// Questions that no longer wait. One the notch still shows keeps its card until its bridge
    /// hangs up, for nothing says so for certain.
    private mutating func endQuestions(where match: (Approval) -> Bool) {
        closeRows(of: unanswered.filter(match))
        unanswered.removeAll(where: match)
        for index in approvals.indices where match(approvals[index]) { approvals[index].isOver = true }
    }

    /// Hooks run side by side: a tool that began just before an interrupt may tell so after it, and
    /// an interrupt may come after the prompt that followed it.
    private func isOutOfOrder(_ message: HookMessage, _ session: Session, now: TimeInterval) -> Bool {
        switch message.event {
        case "PreToolUse", "SubagentStart":
            return session.interruptedAt.map { now - $0 < Self.interruptSlack } ?? false
        case "Interrupt":
            guard let prompt = session.prompt, let current = prompt.id, let id = message.promptId else { return false }
            return id != current && now - prompt.at < Self.interruptSlack
        default:
            return false
        }
    }

    private mutating func leaveToTerminal(_ approval: Approval) {
        let isKnown = unanswered.contains {
            $0.session == approval.session && $0.subagentId == approval.subagentId
                && $0.toolName == approval.toolName && $0.summary == approval.summary
        }
        if approval.showsItsAnswer, !approval.isOver, !isKnown { unanswered.append(approval) }
    }

    /// Drops sessions whose process is gone, whose finished turn has lingered long enough
    /// (unless `shown` on screen now), or that have been silent too long, with their requests.
    /// Returns the dropped request ids, whose connections must be closed.
    mutating func prune(now: TimeInterval, shown: Set<SessionID> = [], isAlive: (Int32) -> Bool) -> [String] {
        background = background.filter { isAlive($0.value.pid) }
        let gone = Set(sessions.filter { isGone($0, now: now, shown: shown) || !isAlive($0.pid) }.map(\.id))
        for session in unblocked(now: now) where gone.contains(session.id) {
            quiet[session.id] = QuietRecord(pid: session.pid, lastEvent: session.lastEvent)
        }
        quiet = quiet.filter { isAlive($0.value.pid) && now - $0.value.lastEvent <= Self.quietLimit }
        guard !gone.isEmpty else { return [] }
        sessions.removeAll { gone.contains($0.id) }
        return dismiss { gone.contains($0.session) }
    }

    // MARK: Private

    private func isGone(_ session: Session, now: TimeInterval, shown: Set<SessionID>) -> Bool {
        // It waits for the user as long as it takes.
        if !questions(of: session.id).isEmpty { return false }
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
        sessions[index].stoppedSubagents.removeAll { $0 == id }
        if let known, sessions[index].subagents[known].stopped {
            // Started again after its end.
            sessions[index].subagents[known].stopped = false
            sessions[index].subagents[known].state = .running
            return true
        }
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
        sessions[index].interruptedAt = nil
    }

    private mutating func enqueue(_ message: HookMessage, key: SessionID, now: TimeInterval) -> Bool {
        let tool = message.toolName ?? ""
        guard !tool.isEmpty, !approvals.contains(where: { $0.id == message.requestId }) else { return false }
        let request = approval(message, key: key, now: now)
        guard !Self.isQuestion(tool, key.agent), approvals.count < Self.approvalCap else {
            leaveToTerminal(request)
            return false
        }
        approvals.append(request)
        return true
    }

    private func approval(_ message: HookMessage, key: SessionID, now: TimeInterval) -> Approval {
        let tool = message.toolName ?? ""
        return Approval(
            id: message.requestId, session: key, cwd: message.cwd, toolName: tool,
            summary: message.toolSummary ?? tool,
            detail: message.toolDetail ?? message.toolSummary ?? tool,
            description: message.toolDescription, receivedAt: now, subagentId: message.subagentId,
            showsItsAnswer: Self.isQuestion(tool, key.agent) || Self.quickTools.contains(tool.lowercased()) || (key.agent == .claude && tool == "Bash")
        )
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
        unanswered.removeAll(where: match)
        return ids
    }

    private mutating func append(_ step: Step, to index: Int) {
        let step = Step(
            id: nextStepID, title: step.title, summary: step.summary, state: step.state,
            toolUseId: step.toolUseId, subagentId: step.subagentId, caller: step.caller
        )
        nextStepID += 1
        sessions[index].steps.append(step)
        sessions[index].stepCount += 1
        if sessions[index].steps.count > Self.stepCap {
            // A running one tells that its tool may be silent for long: it goes last.
            sessions[index].steps.remove(at: sessions[index].steps.firstIndex { $0.state != .running } ?? 0)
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

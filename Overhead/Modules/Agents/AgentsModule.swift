import os
import Darwin
import Foundation
import Observation
import SwiftUI

/// Claude Code and Codex in the notch: permission requests answered with Allow or Deny,
/// the sessions at work and their steps, and how much of each subscription is left.
///
/// Hook messages arrive through `AgentServing` (the bridge script and a Unix socket); the rules
/// live in `AgentSessions`. Never allow by default: a request ends only by the user's answer, or with
/// no decision so the agent's terminal prompt takes over.
@MainActor
@Observable
final class AgentsModule: NotchModule {
    let id = "agents"

    /// How often dead or silent sessions are dropped.
    static let livenessInterval: TimeInterval = 10
    /// How often a waiting Claude Bash request is checked for being answered in the terminal.
    static let terminalProbeInterval: TimeInterval = 1
    static let approvalTint = Palette.agentApproval

    /// Usage is read again at most this often while the module is on screen.
    static let usageInterval: TimeInterval = 60

    private(set) var sessions = AgentSessions()
    private(set) var usage = UsageStore()
    private(set) var isReadingUsage = false
    private(set) var visibility = ModuleVisibility.hidden
    /// Why the socket could not be opened; the tab shows it with a retry.
    private(set) var serverError: String?

    /// The session the user chose in the switcher; a new request for approval clears it.
    private(set) var pinned: AgentSessions.SessionID?
    /// Up to five sessions side by side instead of one.
    var isSplit = false { didSet { context?.changed() } }
    /// Every session as a grid, or one session opened from it.
    var overview = AgentsOverview.Mode.off { didSet { context?.changed() } }

    @ObservationIgnored private var places = RepoPlaceCache()
    @ObservationIgnored private let server: any AgentServing
    @ObservationIgnored private let isAlive: (Int32) -> Bool
    @ObservationIgnored let usageSource: any AgentUsageSource
    @ObservationIgnored private var context: ModuleContext?
    @ObservationIgnored private var livenessTimer: Timer?
    @ObservationIgnored private var terminalProbeTimer: Timer?
    @ObservationIgnored private let processes: any ChildProcessListing
    /// What agents left running without reporting it, for Keep awake.
    @ObservationIgnored private var commands = AgentCommands()
    /// Per waiting request, the agent's children already running its command when it arrived:
    /// an earlier run of the same command is not the answer.
    @ObservationIgnored private var terminalBaseline: [String: Set<Int32>] = [:]
    @ObservationIgnored private let runsTimers: Bool
    @ObservationIgnored private var lastUsageRead: Date?

    /// The real module. Under hosted tests the app is launched too: there it stays inert, so
    /// no test touches the real socket, the status line file or a Codex process.
    convenience init() {
        let testing = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
        self.init(
            server: testing ? InertAgentServer() : AgentSocketServer(),
            isAlive: AgentsModule.processIsAlive,
            usage: testing ? InertUsageSource() : LiveUsageSource(),
            processes: testing ? NoChildProcesses() : LiveChildProcesses(),
            runsTimers: !testing
        )
    }

    init(
        server: any AgentServing, isAlive: @escaping (Int32) -> Bool, usage: any AgentUsageSource,
        processes: any ChildProcessListing = NoChildProcesses(), runsTimers: Bool = false
    ) {
        self.server = server
        self.processes = processes
        self.isAlive = isAlive
        self.usageSource = usage
        self.runsTimers = runsTimers
    }

    /// `kill(pid, 0)`: the process exists (EPERM still means it exists).
    nonisolated static func processIsAlive(_ pid: Int32) -> Bool {
        guard pid > 1 else { return true }
        return kill(pid, 0) == 0 || errno == EPERM
    }

    private var now: TimeInterval { context?.now() ?? ProcessInfo.processInfo.systemUptime }

    // MARK: NotchModule

    enum Page: Equatable { case progress, usage }

    static let log = Logger(subsystem: "Overhead", category: "Agents")
    static let sectionSize = CGSize(width: 640, height: 320)
    /// At most five split panes side by side; at five they are about 190 pt each.
    static let maxSplitPanes = 5
    static let splitPaneWidth: CGFloat = 200
    static let splitPaneSpacing: CGFloat = 12
    static let splitSectionInset: CGFloat = 40
    static let widgetWidth: CGFloat = 150

    /// Which view of the tab is shown.
    var page = Page.progress

    var section: ModuleSection? {
        // The tab counts the agents at work, like the Shelf tab's files.
        let working = sessions.working.count
        return ModuleSection(
            id: .agents, title: "Agents", symbol: "sparkles", size: sectionSize, badge: working > 0 ? working : nil
        ) { [unowned self] in
            AnyView(AgentsSectionView(module: self))
        }
    }

    /// The usual size, widened while the split view has more panes than it holds, up to the
    /// shell's widest open size.
    var sectionSize: CGSize {
        let panes = CGFloat(isSplit ? min(sessions.sessions.count, Self.maxSplitPanes) : 1)
        let needed = panes * Self.splitPaneWidth + (panes - 1) * Self.splitPaneSpacing + Self.splitSectionInset
        let base = overview == .off ? Self.sectionSize.width : AgentsOverview.width
        let width = min(max(base, needed), ShellLook.openMaxSize.width)
        return CGSize(width: width, height: Self.sectionSize.height + expandedExtraHeight(width: width))
    }

    // MARK: Expanded command

    /// The request whose command is shown whole; any other request, a new one included, is folded.
    private(set) var expandedApproval: String?

    /// Monospaced 12 pt: one line of the command, and the widest an expanded block grows before
    /// it scrolls inside.
    static let commandLineHeight: CGFloat = 15
    static let commandMaxHeight: CGFloat = 150
    static let commandFoldedLines = 2
    /// The width of a monospaced 12 pt character, for the wrap estimate.
    static let commandCharWidth: CGFloat = 7.3
    /// The section's horizontal insets, the card's and the command's padding and the chevron.
    static let commandChrome: CGFloat = 56 + 24 + 12 + 28
    static let commandTextPadding: CGFloat = 8

    func isExpanded(_ id: String) -> Bool {
        expandedApproval == id && sessions.approvals.first?.id == id
    }

    func toggleExpanded(_ id: String) {
        expandedApproval = isExpanded(id) ? nil : id
        context?.changed()
    }

    /// Lines the command takes at this section width: its own lines, each wrapped by an estimate.
    static func commandLines(_ approval: AgentSessions.Approval, width: CGFloat) -> Int {
        let text = approval.toolName == "Bash" ? approval.detail : "\(approval.toolName)  \(approval.detail)"
        let perLine = max(1, Int((width - commandChrome) / commandCharWidth))
        return text.split(separator: "\n", omittingEmptySubsequences: false)
            .reduce(0) { $0 + max(1, Int((Double($1.count) / Double(perLine)).rounded(.up))) }
    }

    /// The expanded command's height: the whole text, capped at `commandMaxHeight` (past it, it scrolls).
    static func expandedCommandHeight(_ approval: AgentSessions.Approval, width: CGFloat) -> CGFloat {
        min(CGFloat(commandLines(approval, width: width)) * commandLineHeight + commandTextPadding, commandMaxHeight)
    }

    /// What the expanded command adds over its two folded lines, so the section never exceeds the
    /// shell's tallest open size.
    private func expandedExtraHeight(width: CGFloat) -> CGFloat {
        guard let approval = sessions.approvals.first, isExpanded(approval.id) else { return 0 }
        let folded = CGFloat(Self.commandFoldedLines) * Self.commandLineHeight
        let extra = max(0, Self.expandedCommandHeight(approval, width: width) - folded)
        return min(extra, ShellLook.openMaxSize.height - Self.sectionSize.height)
    }

    var widgets: [ModuleWidget] {
        [ModuleWidget(id: "agents.usage", title: "Agent usage", width: Self.widgetWidth) { [unowned self] in
            AnyView(AgentsUsageWidget(module: self))
        }]
    }

    /// The sessions on the Progress page: the first by the plain rule (`AgentSessions.order`),
    /// or up to the first five in the split view.
    var shownSessions: [AgentSessions.SessionID] {
        Array(sessions.order(pinned: pinned).prefix(isSplit ? Self.maxSplitPanes : 1))
    }

    func select(_ id: AgentSessions.SessionID) {
        pinned = id
    }

    /// Opens the panel on the Agents tab with the session's request in view.
    func showRequest(_ id: AgentSessions.SessionID) {
        pinned = id
        routeOverview(to: id)
        page = .progress
        context?.openPanel(showing: .agents)
    }

    /// A peek about a session brings it to the front when the tab is not being looked at.
    private func front(_ id: AgentSessions.SessionID) {
        guard visibility != .full else { return }
        pinned = id
        routeOverview(to: id)
        page = .progress
    }

    /// "Overhead · feature-branch": the project and branch of the session's folder, never its prompt.
    func title(of session: AgentSessions.Session) -> String {
        let title = place(of: session.cwd)
        return title.isEmpty ? session.agent.name : title
    }

    /// The project and branch of a working folder, read once per folder.
    func place(of cwd: String) -> String {
        repoPlace(of: cwd).title
    }

    func repoPlace(of cwd: String) -> RepoPlace {
        places.place(for: cwd)
    }

    /// Only approvals reach the notch; a working session stays in the Agents tab.
    var liveItems: [LiveItem] {
        var items: [LiveItem] = []
        if let first = sessions.approvals.first {
            let count = sessions.approvals.count
            let logo = ProviderLogo(first.agent)
            items.append(LiveItem(
                feature: LiveFeature(kind: .agentApproval),
                shoulder: ShoulderContent(
                    lead: .image(name: logo.assetName, template: logo.tint == .label),
                    // Several waiting: sparkles, not a count.
                    trail: count > 1 ? .symbol("sparkles") : nil,
                    tint: Self.approvalTint
                ),
                peek: approvalPeek(first),
                // A click on the logo opens the request.
                action: ShoulderAction(symbol: "arrow.down.right.and.arrow.up.left", label: "Show the request") { [weak self] in
                    self?.showRequest(first.session)
                },
                notice: Self.approvalNotice.id
            ))
        }
        return items
    }

    /// A waiting request in the shoulder and its peek. Off, the bridge answers "no decision" at
    /// once, so Claude Code and Codex show their own prompt: a request is never held where no
    /// control can answer it.
    static let approvalNotice = Notice(id: "agents.approval", title: "Approval requests", defaultOn: true, kind: .live)
    static let startedNotice = Notice(id: "agents.started", title: "Agent started", defaultOn: true, kind: .peek)
    static let finishedNotice = Notice(id: "agents.finished", title: "Agent finished", defaultOn: true, kind: .peek)
    var notices: [Notice] { [Self.approvalNotice, Self.startedNotice, Self.finishedNotice] }

    /// A Codex executable chosen in Settings, migrated from `module.agents.codexPath`.
    static let codexPathKey = "agents.codexPath"
    @ObservationIgnored private var settingsObservation: SettingsObservation?

    private var approvalsOn: Bool { context?.settings.isOn(Self.approvalNotice) ?? true }

    /// The Codex executable chosen in Settings; nil finds it in the usual places.
    var codexPath: String? {
        get { context?.settings.string(Self.codexPathKey) }
        set { context?.settings.set(Self.codexPathKey, newValue.map(SettingValue.string)) }
    }

    var settingsContent: AnyView? { AnyView(AgentsSettingsView(module: self)) }

    func attach(_ context: ModuleContext) {
        self.context = context
        context.settings.migrateString(legacyKey: "module.agents.codexPath", to: Self.codexPathKey)
        settingsObservation = context.settings.observe { [weak self] _ in self?.handOffIfApprovalsOff() }
        startServer()
        guard runsTimers else { return }
        livenessTimer = Timer.scheduledTimer(withTimeInterval: Self.livenessInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkLiveness() }
        }
        terminalProbeTimer = Timer.scheduledTimer(withTimeInterval: Self.terminalProbeInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.probeTerminalAnswers() }
        }
    }

    func visibilityChanged(_ visibility: ModuleVisibility) {
        self.visibility = visibility
        guard visibility != .hidden else { return }
        Task { await refreshUsage() }
    }

    // MARK: Keep awake

    /// What holds the Mac awake, its times moved from the shell clock to Keep awake's, where it
    /// is `now`.
    func keepAwakeWork(
        now other: TimeInterval, date: Date = Date(), processes: () -> [UserProcess] = UserProcess.all,
        folder: (Int32) -> String? = ProcessLookup.workingDirectory(of:),
        arguments: (Int32) -> [String]? = ProcessArguments.of
    ) -> (agents: Int, background: [AgentBackgroundWork]) {
        let shift = other - now
        let reported = sessions.background.map { id, record in
            var work = record.work
            work.tasks = max(0, work.tasks - sessions.askingSubagents(of: id))
            work.nextWakeUp = record.wakeUp.map { other + $0.due.timeIntervalSince(date) }
            work.wakeUpDelay = record.wakeUp?.delay ?? 0
            return work
        }
        let asking = sessions.asking(now: now).mapValues { (since: $0, date: date + ($0 - now)) }
        let left = reported + commands.left(asking: asking, processes: processes, folder: folder, arguments: arguments)
        return (sessions.unblocked(now: now).count + sessions.quiet.count, left.map {
            var work = $0
            work.since += shift
            return work
        })
    }

    func announceKeepAwake(_ text: String) {
        context?.peek(PeekItem(key: "agents.keepAwake", text: text, symbol: "bolt.slash.fill", tint: .orange))
    }

    // MARK: Actions

    /// How long the session's current (or last) turn has run, on the shell clock.
    func elapsed(_ session: AgentSessions.Session) -> TimeInterval {
        let end = session.isWorking ? now : session.lastEvent
        return max(0, end - session.turnStartedAt)
    }

    /// "0:42", "12:05", "1:02:05".
    static func elapsedText(_ seconds: TimeInterval) -> String {
        let total = Int(seconds)
        let (hours, minutes, secs) = (total / 3600, total / 60 % 60, total % 60)
        let tail = String(format: "%02d", secs)
        return hours > 0 ? "\(hours):" + String(format: "%02d", minutes) + ":" + tail : "\(minutes):" + tail
    }

    /// Approvals just switched off: every waiting request goes back to the agent's own prompt.
    private func handOffIfApprovalsOff() {
        guard !approvalsOn, !sessions.approvals.isEmpty else { return }
        for id in sessions.approvals.map(\.id) where sessions.handToTerminal(id) {
            server.dismiss(id)
        }
        context?.withdrawPeek("live.agentApproval")
        context?.changed()
    }

    /// Reads the usage of the kinds that have one, unless a read ran in the last minute (or one is running).
    func refreshUsage(force: Bool = false) async {
        guard !isReadingUsage else { return }
        if !force, let last = lastUsageRead, Date().timeIntervalSince(last) < Self.usageInterval { return }
        isReadingUsage = true
        lastUsageRead = Date()
        for agent in AgentKind.withUsage {
            usage.record(agent, await usageSource.read(agent, codexPath: context?.settings.string(Self.codexPathKey)))
        }
        isReadingUsage = false
    }

    /// the user's answer from the tab. A request already answered or gone is ignored.
    func answer(_ id: String, _ decision: AgentSessions.Decision) {
        guard let decision = sessions.decide(id, decision) else { return }
        server.answer(id, decision)
        settleOverview()
        context?.changed()
    }

    func restartServer() {
        server.stop()
        startServer()
    }

    /// Drops sessions whose process is gone, that went silent or whose finished turn has been
    /// shown long enough (kept while on screen), with their requests.
    func checkLiveness() {
        var onScreen: Set<AgentSessions.SessionID> = visibility == .full && page == .progress ? Set(shownSessions) : []
        if visibility == .full, page == .progress, case .detail(let id) = overview { onScreen.insert(id) }
        let dropped = sessions.prune(now: now, shown: onScreen, isAlive: isAlive)
        commands.settle(working: Set(sessions.working.map(\.id)))
        commands.prune(now: now, isAlive: isAlive)
        dropped.forEach(server.dismiss)
        settleOverview()
        context?.changed()
    }

    /// A waiting Claude Bash request whose command the agent has started was allowed in the
    /// terminal: it leaves the queue, its bridge is hung up on with no reply and its
    /// step runs on until its PostToolUse. Codex and other tools are left to their events.
    /// One the notch no longer holds is watched too: the agent works again from then on.
    func probeTerminalAnswers() {
        let requests = sessions.unanswered + sessions.approvals, held = Set(sessions.approvals.map(\.id))
        let waiting = Set(requests.map(\.id))
        terminalBaseline = terminalBaseline.filter { waiting.contains($0.key) }
        var answered: [String] = []
        // One child answers one request, the oldest waiting: a claimed pid is never reused.
        var claimed: [Int32: Set<Int32>] = [:]
        for approval in requests where Self.isProbed(approval) {
            guard let pid = agentPID(approval) else { continue }
            let before = terminalBaseline[approval.id] ?? []
            if let child = processes.children(of: pid).first(where: {
                !before.contains($0.pid) && !claimed[pid, default: []].contains($0.pid)
                    && $0.command.map { TerminalAnswer.matches(command: approval.detail, processCommand: $0) } == true
            }) {
                answered.append(approval.id)
                claimed[pid, default: []].insert(child.pid)
            }
        }
        // Claimed children stay spent for every request still waiting on the same agent.
        for approval in requests where !answered.contains(approval.id) {
            guard let pid = agentPID(approval), let spent = claimed[pid] else { continue }
            terminalBaseline[approval.id, default: []].formUnion(spent)
        }
        guard !answered.isEmpty else { return }
        for id in answered where sessions.answeredInTerminal(id, now: now) {
            terminalBaseline[id] = nil
            if held.contains(id) { server.dismiss(id) }
            Self.log.info("request answered in the terminal")
        }
        if sessions.approvals.isEmpty { context?.withdrawPeek("live.agentApproval") }
        settleOverview()
        context?.changed()
    }

    private static func isProbed(_ approval: AgentSessions.Approval) -> Bool {
        approval.agent == .claude && approval.toolName == "Bash"
    }

    private func agentPID(_ approval: AgentSessions.Approval) -> Int32? {
        sessions.sessions.first { $0.id == approval.session }?.pid
    }

    // MARK: Private

    private func startServer() {
        do {
            try server.start { [weak self] event in self?.handle(event) }
            serverError = nil
        } catch {
            serverError = "Overhead cannot listen for agents."
        }
        context?.changed()
    }

    private func handle(_ event: AgentServerEvent) {
        switch event {
        case .message(let message):
            let hadApprovals = !sessions.approvals.isEmpty
            if message.event == "UserPromptSubmit" { places.forget(message.cwd) }
            let before = sessions.sessions.first { $0.id.sessionId == message.sessionId && $0.id.agent == message.agent }
            let effect = sessions.receive(message, now: now)
            commands.note(message, isWorking: sessions.working.contains {
                $0.id.sessionId == message.sessionId && $0.id.agent == message.agent
            }, now: now, date: Date())
            Self.log.info("""
                event \(message.event, privacy: .public) session \(String(message.sessionId.suffix(6)), privacy: .public) \
                before \(before.map { "\($0.phase)" } ?? "new", privacy: .public) steps \(before?.stepCount ?? 0) \
                running \(before?.steps.contains { $0.state == .running } ?? false) \
                quiet \(before.map { Int(self.now - $0.lastEvent) } ?? -1) started \(effect.started != nil) \
                finished \(effect.finished != nil)
                """)
            effect.dismissed.forEach(server.dismiss)
            if message.mode == .permission {
                recordBaseline(message.requestId)
                if effect.accepted, !approvalsOn, sessions.handToTerminal(message.requestId) {
                    server.dismiss(message.requestId)
                } else if !effect.accepted {
                    server.dismiss(message.requestId)
                } else {
                    // A new request takes the page over from the user's choice.
                    pinned = nil
                }
                if effect.accepted, hadApprovals, let approval = sessions.approvals.first(where: { $0.id == message.requestId }) {
                    // The shell peeks only when the kind first appears; later requests peek here.
                    context?.peek(approvalPeek(approval))
                }
            }
            if let started = effect.started {
                front(started.id)
                context?.peek(startedPeek(started))
            }
            if let finished = effect.finished {
                front(finished.id)
                context?.peek(finishedPeek(finished))
            }
        case .closed(let id):
            sessions.connectionClosed(id, now: now)
        }
        settleOverview()
        context?.changed()
    }

    private func recordBaseline(_ id: String) {
        guard let approval = (sessions.approvals + sessions.unanswered).first(where: { $0.id == id }), Self.isProbed(approval),
              let pid = agentPID(approval)
        else { return }
        // A child whose arguments cannot be read yet is in the baseline too: it was already there.
        terminalBaseline[id] = Set(processes.children(of: pid).filter {
            $0.command.map { TerminalAnswer.matches(command: approval.detail, processCommand: $0) } ?? true
        }.map(\.pid))
    }

    private func approvalPeek(_ approval: AgentSessions.Approval) -> PeekItem {
        PeekItem(
            key: "live.agentApproval",
            text: "\(approval.agent.name) in \(place(of: approval.cwd)): \(Self.action(approval))",
            // The request itself: a raised hand, after the agent's logo.
            symbol: "hand.raised.fill",
            tint: Self.approvalTint,
            logo: Self.peekLogo(approval.agent),
            section: .agents,
            notice: Self.approvalNotice.id
        )
    }

    private func startedPeek(_ session: AgentSessions.Session) -> PeekItem {
        PeekItem(
            key: "agents.started",
            text: "\(session.agent.name) started in \(title(of: session))",
            symbol: "play.circle.fill",
            tint: session.agent.hue,
            logo: Self.peekLogo(session.agent),
            section: .agents,
            notice: Self.startedNotice.id
        )
    }

    private func finishedPeek(_ session: AgentSessions.Session) -> PeekItem {
        let failed = session.phase == .finished(failed: true)
        return PeekItem(
            key: "agents.finished",
            text: failed
                ? "\(session.agent.name) stopped on an error in \(title(of: session))"
                : "\(session.agent.name) finished in \(title(of: session))",
            symbol: failed ? "exclamationmark.triangle.fill" : "checkmark.circle.fill",
            tint: failed ? .orange : session.agent.hue,
            logo: Self.peekLogo(session.agent),
            section: .agents,
            notice: Self.finishedNotice.id
        )
    }

    private static func peekLogo(_ agent: AgentKind) -> PeekItem.Logo {
        let logo = ProviderLogo(agent)
        return PeekItem.Logo(name: logo.assetName, template: logo.tint == .label)
    }

    /// "run npm test", "Edit App.swift", "WebSearch".
    static func action(_ approval: AgentSessions.Approval) -> String {
        if approval.toolName == "Bash" { return "run \(approval.summary)" }
        if approval.summary == approval.toolName || approval.summary.isEmpty { return approval.toolName }
        return "\(approval.toolName) \(approval.summary)"
    }
}

/// Listens nowhere: the module inside the hosted test app.
@MainActor
final class InertAgentServer: AgentServing {
    func start(_ handler: @escaping @MainActor @Sendable (AgentServerEvent) -> Void) throws {}
    func stop() {}
    func answer(_ id: String, _ decision: AgentSessions.Decision) {}
    func dismiss(_ id: String) {}
}

/// Reads nothing: the module inside the hosted test app.
struct InertUsageSource: AgentUsageSource {
    func read(_ agent: AgentKind, codexPath: String?) async -> AgentUsage? { nil }
}

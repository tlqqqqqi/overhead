import SwiftUI

/// Every session at once: once there are more
/// sessions than the switcher shows, the header offers "All sessions", a scrolling grid of mini
/// cards, four a row, grouped by project under sticky headers. A card opens that session's
/// detail with its subagents nested under it, and "All sessions" leads back.
@MainActor
enum AgentsOverview {
    enum Mode: Equatable {
        case off
        case grid
        case detail(AgentSessions.SessionID)
    }

    /// The state a card shows as a dot and a word. Waiting for the user is the calm approval blue.
    enum CardState: Equatable {
        case needsYou, working, done, failed, idle

        var word: String {
            switch self {
            case .needsYou: "Needs you"
            case .working: "Working"
            case .done: "Done"
            case .failed: "Error"
            case .idle: "Idle"
            }
        }

        /// Needs you first, then working, then the rest by how recent.
        var rank: Int {
            switch self {
            case .needsYou: 0
            case .working: 1
            case .done, .failed, .idle: 2
            }
        }
    }

    struct Card: Equatable, Identifiable {
        let id: AgentSessions.SessionID
        var agent: AgentKind
        /// The branch or worktree; the folder outside a repository.
        var branch: String
        var project: String
        /// The repository's root (the main one for a worktree): what the card is grouped by.
        var root: String
        var cwd: String
        /// What it does now, one line.
        var step: String
        var state: CardState
        var subagents: Int
        var elapsed: TimeInterval
    }

    /// One repository: two projects of one name are two groups.
    struct Group: Equatable, Identifiable {
        var project: String
        var root: String
        var cards: [Card]
        var id: String { root }
    }

    static let columns = 4
    /// The section's width while the overview is open: four cards with a branch name each.
    static let width: CGFloat = 760
    static let spacing: CGFloat = 8
    /// The section's horizontal insets in the panel.
    static let sectionInset: CGFloat = 56
    static let cardHeight: CGFloat = 66
    static let headerHeight: CGFloat = 26

    /// Offered once the switcher's icons no longer show every session.
    static func isOffered(sessionCount: Int) -> Bool {
        sessionCount > AgentsSessionSwitcher.maxIcons
    }

    static func cardWidth(sectionWidth: CGFloat) -> CGFloat {
        let columns = CGFloat(Self.columns)
        return ((sectionWidth - sectionInset - (columns - 1) * spacing) / columns).rounded(.down)
    }

    /// The grid's whole height; past the section's height it scrolls inside.
    static func contentHeight(_ groups: [Group]) -> CGFloat {
        groups.reduce(0) { total, group in
            let rows = CGFloat((group.cards.count + columns - 1) / columns)
            return total + headerHeight + rows * cardHeight + max(0, rows - 1) * spacing + spacing
        }
    }

    static func state(_ session: AgentSessions.Session, in sessions: AgentSessions) -> CardState {
        if sessions.approvals.contains(where: { $0.session == session.id }) || sessions.asks(session.id) { return .needsYou }
        switch session.phase {
        case .working: return .working
        case .finished(failed: false): return .done
        case .finished(failed: true): return .failed
        case .idle: return .idle
        }
    }

    static func step(_ session: AgentSessions.Session, state: CardState, in sessions: AgentSessions) -> String {
        switch state {
        case .needsYou:
            return sessions.approvals.first { $0.session == session.id }.map(AgentsModule.action) ?? "Waiting for you"
        case .working:
            guard let step = session.steps.last(where: { $0.state == .running }) else { return "Thinking..." }
            return AgentSessions.stepLine(title: step.title, summary: step.summary)
        case .done, .failed:
            return session.instruction ?? session.lastReply ?? state.word
        case .idle:
            return "Waiting for a prompt"
        }
    }

    /// The cards grouped by project: inside a group needs-you first (oldest request first),
    /// then working, then the most recent; a group stands where its most urgent card would.
    static func groups(
        _ sessions: AgentSessions, place: (String) -> RepoPlace, elapsed: (AgentSessions.Session) -> TimeInterval
    ) -> [Group] {
        let waiting = sessions.approvals.map(\.session)
        let cards = sessions.sessions.map { session -> (Card, TimeInterval, Int) in
            let state = state(session, in: sessions)
            let repo = place(session.cwd)
            let folder = AgentSessions.folder(of: session.cwd)
            let project = repo.project.isEmpty ? (folder.isEmpty ? session.agent.name : folder) : repo.project
            let card = Card(
                id: session.id, agent: session.agent, branch: repo.branch ?? project, project: project,
                root: repo.root.isEmpty ? project : repo.root, cwd: session.cwd, step: step(session, state: state, in: sessions), state: state,
                subagents: session.subagents.count, elapsed: elapsed(session)
            )
            return (card, session.lastEvent, waiting.firstIndex(of: session.id) ?? Int.max)
        }
        let ranked = cards.sorted { a, b in
            if a.0.state.rank != b.0.state.rank { return a.0.state.rank < b.0.state.rank }
            if a.2 != b.2 { return a.2 < b.2 }
            return a.1 > b.1
        }.map(\.0)
        var groups: [Group] = []
        for card in ranked {
            if let index = groups.firstIndex(where: { $0.root == card.root }) {
                groups[index].cards.append(card)
            } else {
                groups.append(Group(project: card.project, root: card.root, cards: [card]))
            }
        }
        return groups
    }
}

extension AgentsModule {
    /// The "All sessions" button: above the switcher's capacity, or while the overview is open
    /// so it can be closed.
    var offersOverview: Bool {
        AgentsOverview.isOffered(sessionCount: sessions.sessions.count) || overview != .off
    }

    var overviewGroups: [AgentsOverview.Group] {
        AgentsOverview.groups(sessions, place: { repoPlace(of: $0) }, elapsed: { elapsed($0) })
    }

    /// The session a card opened, while it exists.
    var overviewDetail: AgentSessions.Session? {
        guard case .detail(let id) = overview else { return nil }
        return sessions.sessions.first { $0.id == id }
    }

    func toggleOverview() {
        overview = overview == .off ? .grid : .off
    }

    func openDetail(_ id: AgentSessions.SessionID) {
        overview = .detail(id)
    }

    func backToOverview() {
        overview = .grid
    }

    /// An open detail follows the user to the session it is sent to (a request, a peek).
    func routeOverview(to id: AgentSessions.SessionID) {
        guard case .detail(let shown) = overview, shown != id else { return }
        overview = .detail(id)
    }

    /// After any change: a detail whose session is gone goes back to the grid (so the same id
    /// coming back does not reopen it), and the request on top always sits above its own
    /// session's detail.
    func settleOverview() {
        guard case .detail(let id) = overview else { return }
        if !sessions.sessions.contains(where: { $0.id == id }) {
            overview = .grid
        } else if let first = sessions.approvals.first, first.session != id {
            overview = .detail(first.session)
        }
    }
}

// MARK: Views

/// The header's "All sessions" button: a grid toggle with the session count on its corner.
struct AgentsOverviewButton: View {
    let module: AgentsModule
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let count = module.sessions.sessions.count
        AgentsToggle(symbol: "square.grid.2x2", label: "All sessions (\(count))", isOn: module.overview != .off) {
            withAnimation(AgentsMotion.content(reduceMotion: reduceMotion)) { module.toggleOverview() }
        }
        .overlay(alignment: .topTrailing) {
            Text("\(count)")
                .font(.system(size: 9, weight: .bold))
                .monospacedDigit()
                .foregroundStyle(.white)
                .padding(.horizontal, 4)
                .padding(.vertical, 1)
                .background(Capsule().fill(Color.accentColor))
                .offset(x: 5, y: -3)
                .allowsHitTesting(false)
                .contentTransition(.numericText())
        }
    }
}

/// Every session as a mini card, grouped by project under sticky headers, scrolling inside the
/// section.
struct AgentsOverviewGrid: View {
    let module: AgentsModule
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.agentsOverviewEager) private var eager

    var body: some View {
        let groups = module.overviewGroups
        let columns = Array(
            repeating: GridItem(.flexible(), spacing: AgentsOverview.spacing, alignment: .top),
            count: AgentsOverview.columns
        )
        if eager {
            // ImageRenderer draws neither an AppKit-backed ScrollView nor lazy content: the
            // renders lay the same cards out at once, clipped to the section.
            Color.clear
                .overlay(alignment: .topLeading) {
                    VStack(alignment: .leading, spacing: AgentsOverview.spacing) {
                        ForEach(groups) { group in
                            OverviewGroupHeader(project: group.project, root: group.root, count: group.cards.count)
                            LazyVGridFallback(cards: group.cards, columns: columns, open: open)
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
                .clipped()
        } else {
            ScrollView(.vertical) {
                LazyVGrid(columns: columns, alignment: .leading, spacing: AgentsOverview.spacing, pinnedViews: [.sectionHeaders]) {
                    ForEach(groups) { group in
                        Section {
                            ForEach(group.cards) { card in
                                OverviewCard(card: card) { open(card.id) }
                                    .transition(.opacity)
                            }
                        } header: {
                            OverviewGroupHeader(project: group.project, root: group.root, count: group.cards.count)
                        }
                    }
                }
                .animation(AgentsMotion.content(reduceMotion: reduceMotion), value: groups.flatMap(\.cards).map(\.id))
            }
            .scrollIndicators(.automatic)
        }
    }

    private func open(_ id: AgentSessions.SessionID) {
        withAnimation(AgentsMotion.content(reduceMotion: reduceMotion)) { module.openDetail(id) }
    }
}

/// The renders' grid: rows of four built at once.
private struct LazyVGridFallback: View {
    let cards: [AgentsOverview.Card]
    let columns: [GridItem]
    let open: (AgentSessions.SessionID) -> Void

    var body: some View {
        Grid(horizontalSpacing: AgentsOverview.spacing, verticalSpacing: AgentsOverview.spacing) {
            ForEach(Array(stride(from: 0, to: cards.count, by: columns.count)), id: \.self) { start in
                GridRow {
                    ForEach(0..<columns.count, id: \.self) { offset in
                        if start + offset < cards.count {
                            let card = cards[start + offset]
                            OverviewCard(card: card) { open(card.id) }
                        } else {
                            Color.clear.frame(height: AgentsOverview.cardHeight)
                        }
                    }
                }
            }
        }
    }
}

private struct AgentsOverviewEagerKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// Lays the grid out at once instead of lazily, for ImageRenderer.
    var agentsOverviewEager: Bool {
        get { self[AgentsOverviewEagerKey.self] }
        set { self[AgentsOverviewEagerKey.self] = newValue }
    }
}

struct OverviewGroupHeader: View {
    let project: String
    /// The repository's folder, on hover: tells two projects of one name apart.
    let root: String
    let count: Int

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(project)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
                .help(root)
            Text("\(count)")
                .font(.system(size: 11, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(.tertiary)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 4)
        .frame(height: AgentsOverview.headerHeight, alignment: .bottom)
        .padding(.bottom, 2)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.black)
        .accessibilityAddTraits(.isHeader)
    }
}

/// The state as a dot and a word.
struct OverviewStateLabel: View {
    let state: AgentsOverview.CardState
    let agent: AgentKind

    var body: some View {
        HStack(spacing: 5) {
            Circle().fill(Self.color(state, agent: agent)).frame(width: 7, height: 7)
            Text(state.word)
                .foregroundStyle(state == .working ? Color.primary : Self.color(state, agent: agent))
        }
        .font(.system(size: 11, weight: .semibold))
        .lineLimit(1)
        .fixedSize()
    }

    static func color(_ state: AgentsOverview.CardState, agent: AgentKind) -> Color {
        switch state {
        case .needsYou: Palette.agentApproval
        case .working: agent.hue
        case .done: .green
        case .failed: Palette.warning
        case .idle: .secondary
        }
    }
}

/// One session in the grid: logo and branch, what it does now, then its state, subagents and
/// time. The whole card opens its detail.
struct OverviewCard: View {
    let card: AgentsOverview.Card
    let open: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 7) {
                    AgentLogoView(agent: card.agent, size: 13)
                    Text(card.branch)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Text(card.step)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                HStack(spacing: 6) {
                    OverviewStateLabel(state: card.state, agent: card.agent)
                    Spacer(minLength: 4)
                    Text(trail)
                        .font(.system(size: 10, weight: .medium, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity, minHeight: AgentsOverview.cardHeight, maxHeight: AgentsOverview.cardHeight, alignment: .topLeading)
            .background(
                isHovered ? AnyShapeStyle(.fill.quaternary) : AnyShapeStyle(.fill.quinary),
                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
            )
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .animation(.easeInOut(duration: 0.15), value: isHovered)
        }
        .buttonStyle(AgentsPressStyle())
        .onHover { isHovered = $0 }
        .help("\(card.project) · \(card.branch)\n\(card.root)\n\(card.step)")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(card.agent.name), \(card.project) \(card.branch), \(card.state.word), \(card.step)")
        .accessibilityAddTraits(.isButton)
    }

    private var trail: String {
        let time = AgentsModule.elapsedText(card.elapsed)
        return card.subagents > 0 ? "\(card.subagents) sub  \(time)" : time
    }
}

/// A card's session: today's detail, its subagents nested under it in place of the step rows
/// ("All sessions" leads back from the header).
struct OverviewDetail: View {
    let module: AgentsModule
    let session: AgentSessions.Session

    var body: some View {
        SessionDetail(
            session: session, title: module.title(of: session), elapsed: module.elapsed(session),
            compact: !module.sessions.approvals.isEmpty, subagents: session.subagents
        )
    }
}

/// "< All sessions" in the accent, with a hover fill: in the header while a card's detail shows.
struct AgentsOverviewBackButton: View {
    let module: AgentsModule
    @State private var isHovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private func action() {
        withAnimation(AgentsMotion.content(reduceMotion: reduceMotion)) { module.backToOverview() }
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: "chevron.left").font(.system(size: 10, weight: .semibold))
                Text("All sessions").font(.system(size: 12, weight: .medium))
            }
            .foregroundStyle(Color.accentColor)
            .padding(.horizontal, 6)
            .frame(height: 22)
            .background(isHovered ? AnyShapeStyle(.fill.quaternary) : AnyShapeStyle(.clear), in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(AgentsPressStyle())
        .onHover { isHovered = $0 }
        .padding(.leading, -6)
        .frame(height: 28)
        .accessibilityLabel("Back to all sessions")
        .help("Back to all sessions")
    }
}

/// The session's subagents, one level under it, as many as `limit` rows: running first, then
/// the most recent; past the limit the last row says how many more.
struct SubagentList: View {
    static let rowHeight: CGFloat = 20
    let subagents: [AgentSessions.Subagent]
    let agent: AgentKind
    let limit: Int

    /// The rows for `limit` lines: running first, then the most recent; past the limit the last
    /// line says how many more (on the one row itself when only one line fits).
    static func shown(_ subagents: [AgentSessions.Subagent], limit: Int) -> (rows: [AgentSessions.Subagent], more: Int) {
        let ordered = subagents.filter { $0.state == .running } + subagents.filter { $0.state == .done }.reversed()
        guard ordered.count > limit else { return (ordered, 0) }
        let rows = Array(ordered.prefix(max(1, limit - 1)))
        return (rows, ordered.count - rows.count)
    }

    var body: some View {
        let (rows, more) = Self.shown(subagents, limit: limit)
        let inline = more > 0 && rows.count >= limit
        VStack(alignment: .leading, spacing: 0) {
            ForEach(rows) { subagent in
                SubagentRow(subagent: subagent, agent: agent, more: inline && subagent.id == rows.last?.id ? more : 0)
            }
            if more > 0, !inline {
                Text("\(more) more subagent\(more == 1 ? "" : "s")")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.tertiary)
                    .padding(.leading, 20)
                    .frame(height: Self.rowHeight)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Subagents")
    }
}

struct SubagentRow: View {
    let subagent: AgentSessions.Subagent
    let agent: AgentKind
    /// Subagents not listed, said after this row's text.
    var more = 0

    var body: some View {
        HStack(spacing: 8) {
            TreeElbow()
                .stroke(.white.opacity(0.14), lineWidth: 1)
                .frame(width: 12, height: SubagentList.rowHeight)
            Text(subagent.type)
                .font(.system(size: 10, weight: .medium, design: .monospaced))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .padding(.horizontal, 5)
                .padding(.vertical, 1)
                .background(.fill.quinary, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                .fixedSize()
            (Text(subagent.task ?? subagent.current ?? "")
                .foregroundStyle(.primary)
             + Text(subagent.task != nil && subagent.current != nil ? "  \(subagent.current ?? "")" : "")
                .foregroundStyle(.secondary))
                .font(.system(size: 12))
                .lineLimit(1)
                .truncationMode(.tail)
                .help([subagent.task, subagent.current].compactMap { $0 }.joined(separator: "\n"))
            Spacer(minLength: 6)
            if more > 0 {
                Text("+\(more)")
                    .font(.system(size: 11, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(.tertiary)
                    .help("\(more) more subagent\(more == 1 ? "" : "s")")
            }
            OverviewStateLabel(state: subagent.state == .running ? .working : .done, agent: agent)
        }
        .frame(height: SubagentList.rowHeight)
        .accessibilityElement(children: .combine)
    }
}

/// The nested row's elbow: down from the parent, then right.
private struct TreeElbow: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX + 4, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.minX + 4, y: rect.midY - 4))
        path.addQuadCurve(to: CGPoint(x: rect.minX + 8, y: rect.midY), control: CGPoint(x: rect.minX + 4, y: rect.midY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
        return path
    }
}

import SwiftUI

/// Indeterminate progress: agents report no percentage, so the bar never
/// fills. A short segment sweeps left to right across the track and starts again; under
/// Reduce Motion a partial segment holds still. Fractions of the track, 0...1.
enum IndeterminateSweep {
    struct Segment: Equatable {
        var start: Double
        var end: Double
    }

    /// One pass across the track.
    static let period: TimeInterval = 1.6
    /// The segment's length.
    static let length: Double = 0.25
    /// Reduce Motion: a static partial segment, still visibly "not full".
    static let still = Segment(start: 0, end: 0.3)

    /// The segment at time `t`: it enters from the left edge and leaves at the right, clipped
    /// to the track.
    static func segment(at t: TimeInterval) -> Segment {
        let phase = (t / period).truncatingRemainder(dividingBy: 1)
        let unit = phase < 0 ? phase + 1 : phase
        let head = -length + unit * (1 + length)
        return Segment(start: min(1, max(0, head)), end: min(1, max(0, head + length)))
    }
}

/// The thin track in a dim hue with the sweeping segment in the hue.
struct SweepBar: View {
    let hue: Color
    var height: CGFloat = 4
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { proxy in
            TimelineView(.animation(paused: reduceMotion)) { context in
                let segment = reduceMotion
                    ? IndeterminateSweep.still
                    : IndeterminateSweep.segment(at: context.date.timeIntervalSinceReferenceDate)
                ZStack(alignment: .leading) {
                    Capsule().fill(hue.opacity(0.18))
                    Capsule()
                        .fill(hue)
                        .frame(width: max(0, proxy.size.width * (segment.end - segment.start)))
                        .offset(x: proxy.size.width * segment.start)
                }
            }
        }
        .frame(height: height)
        .accessibilityLabel("In progress")
    }
}

// MARK: Page

/// Progress: waiting approvals on top, then the shown session filling the rest, or up to five
/// session cards side by side in the split view.
struct AgentsProgressPage: View {
    let module: AgentsModule
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let approvals = module.sessions.approvals
        let all = module.sessions.sessions
        let shown = module.shownSessions.compactMap { id in all.first { $0.id == id } }
        let motion = AgentsMotion.content(reduceMotion: reduceMotion)
        Group {
            if let error = module.serverError {
                AgentsErrorState(text: error, action: "Retry") { module.restartServer() }
            } else if approvals.isEmpty, all.isEmpty {
                AgentsEmptyState(text: "No agents running")
            } else {
                // Never draws past the section: the approval takes its height first and the
                // sessions fill the rest, each split card dropping its oldest steps to fit. A
                // scroll view around both would give the cards their full height and cut them.
                content(approvals: approvals, shown: shown)
                .animation(motion, value: approvals.map(\.id))
                .animation(motion, value: module.shownSessions)
                .animation(motion, value: module.overview)
            }
        }
        .animation(motion, value: module.serverError)
        .animation(motion, value: approvals.isEmpty && all.isEmpty)
    }

    @ViewBuilder
    private func content(approvals: [AgentSessions.Approval], shown: [AgentSessions.Session]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if let first = approvals.first {
                ApprovalGroup(
                    approval: first, place: module.place(of: first.cwd), waiting: Array(approvals.dropFirst()),
                    isExpanded: { module.isExpanded($0) },
                    commandHeight: { AgentsModule.expandedCommandHeight($0, width: module.sectionSize.width) },
                    toggle: { module.toggleExpanded($0) }
                ) { id, decision in
                    module.answer(id, decision)
                }
                .id(first.id)
                .layoutPriority(1)
                .transition(AgentsMotion.row(reduceMotion: reduceMotion))
            }
            // One clock for the elapsed times; ticks only while shown.
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                if module.overview != .off {
                    if let session = module.overviewDetail {
                        OverviewDetail(module: module, session: session)
                            .id(session.id)
                            .transition(.opacity)
                    } else {
                        AgentsOverviewGrid(module: module)
                            .transition(.opacity)
                    }
                } else if shown.count > 1 {
                    HStack(alignment: .top, spacing: 12) {
                        ForEach(shown) { session in
                            SessionCard(session: session, title: module.title(of: session), elapsed: module.elapsed(session))
                                .transition(.opacity)
                        }
                    }
                } else if let session = shown.first {
                    SessionDetail(
                        session: session, title: module.title(of: session), elapsed: module.elapsed(session),
                        compact: !approvals.isEmpty
                    )
                    .id(session.id)
                    .transition(.opacity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }
}

/// The header's session switcher: a split-view toggle (two or more sessions), then one small
/// round icon per session with its provider's logo, the shown one ringed in its hue, a dot
/// on the corner for news (approval blue, done green, failed orange).
struct AgentsSessionSwitcher: View {
    static let maxIcons = 6
    let module: AgentsModule
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let sessions = Array(module.sessions.sessions.prefix(Self.maxIcons))
        let shown = Set(module.shownSessions)
        HStack(spacing: 6) {
            if module.offersOverview {
                AgentsOverviewButton(module: module)
                    .padding(.trailing, 2)
                    .transition(.opacity)
            }
            if module.sessions.sessions.count > 1 {
                AgentsToggle(symbol: "rectangle.split.2x1", label: "Side by side", isOn: module.isSplit && module.overview == .off) {
                    withAnimation(AgentsMotion.content(reduceMotion: reduceMotion)) {
                        // From the overview, the toggle shows the split it names.
                        if module.overview != .off { module.overview = .off; module.isSplit = true } else { module.isSplit.toggle() }
                    }
                }
                .padding(.trailing, 2)
            }
            if (sessions.count > 1 || module.isSplit) && module.overview == .off {
                ForEach(sessions) { session in
                    SessionIcon(
                        agent: session.agent,
                        isShown: shown.contains(session.id),
                        news: module.sessions.news(session.id),
                        title: module.title(of: session)
                    ) {
                        withAnimation(AgentsMotion.content(reduceMotion: reduceMotion)) { module.select(session.id) }
                    }
                    .transition(.opacity.combined(with: .scale(scale: 0.8)))
                }
            }
        }
        .padding(.trailing, 6)
        .animation(AgentsMotion.content(reduceMotion: reduceMotion), value: sessions.map(\.id))
        .animation(AgentsMotion.content(reduceMotion: reduceMotion), value: module.offersOverview)
    }
}

struct SessionIcon: View {
    let agent: AgentKind
    let isShown: Bool
    let news: AgentSessions.News?
    let title: String
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            AgentLogoView(agent: agent, size: 14)
                .frame(width: 28, height: 28)
                .background(Circle().fill(isHovered || isShown ? AnyShapeStyle(.fill.tertiary) : AnyShapeStyle(.fill.quaternary)))
                .overlay {
                    if isShown {
                        Circle().strokeBorder(agent.hue.opacity(0.9), lineWidth: 1.5)
                    }
                }
                .overlay(alignment: .topTrailing) {
                    if let news {
                        Circle()
                            .fill(Self.color(news))
                            .frame(width: 7, height: 7)
                            .offset(x: 1, y: -1)
                            .transition(.scale.combined(with: .opacity))
                    }
                }
                .contentShape(Circle())
                .animation(.easeInOut(duration: 0.2), value: isShown)
                .animation(.easeInOut(duration: 0.2), value: news)
        }
        .buttonStyle(AgentsPressStyle())
        .onHover { isHovered = $0 }
        .help(title)
        .accessibilityLabel("\(agent.name), \(title)")
        .accessibilityAddTraits(isShown ? .isSelected : [])
    }

    static func color(_ news: AgentSessions.News) -> Color {
        switch news {
        case .approval: Palette.agentApproval
        case .done: .green
        case .failed: Palette.warning
        }
    }
}

// MARK: One session

/// The status at a session's top right: a hue dot and "Working", or the turn's end.
struct SessionStatus: View {
    let session: AgentSessions.Session

    var body: some View {
        HStack(spacing: 5) {
            switch session.phase {
            case .working:
                Circle().fill(session.agent.hue).frame(width: 6, height: 6)
                Text("Working").foregroundStyle(session.agent.hue)
            case .idle:
                Text("Idle").foregroundStyle(.secondary)
            case .finished(failed: false):
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                Text("Done").foregroundStyle(.secondary)
            case .finished(failed: true):
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Palette.warning)
                Text("Error").foregroundStyle(.secondary)
            }
        }
        .font(.system(size: 12, weight: .semibold))
        .lineLimit(1)
        .fixedSize()
    }
}

/// The one shown session, filling the page: logo, "Project · branch" and status; the prompt in
/// the hue; while working the latest steps, "Thinking..." large, the step count and the sweep;
/// when finished the steps and "Done" beside the agent's last reply.
struct SessionDetail: View {
    static let visibleSteps = 3
    let session: AgentSessions.Session
    let title: String
    let elapsed: TimeInterval
    /// An approval sits above: fewer steps.
    var compact = false
    /// The overview's detail: the session's subagents nested in place of its step rows,
    /// as many as the height holds.
    var subagents: [AgentSessions.Subagent] = []
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let hue = session.agent.hue
        let motion = AgentsMotion.content(reduceMotion: reduceMotion)
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 8) {
                AgentLogoView(agent: session.agent, size: 16)
                Text(title)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(session.cwd)
                Spacer(minLength: 8)
                SessionStatus(session: session)
                Text(AgentsModule.elapsedText(elapsed))
                    .font(.system(size: 12, weight: .medium, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .contentTransition(.numericText())
                    .animation(motion, value: Int(elapsed))
            }
            if let instruction = session.instruction {
                Text(instruction)
                    .font(.system(size: 13))
                    .foregroundStyle(hue)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help(instruction)
            }
            switch session.phase {
            case .finished:
                finished
            case .working:
                working(hue: hue, motion: motion)
            case .idle:
                Text("Waiting for a prompt")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .animation(motion, value: session.phase)
    }

    private func working(hue: Color, motion: Animation) -> some View {
        let steps = Array(session.steps.suffix(compact ? 1 : Self.visibleSteps))
        return VStack(alignment: .leading, spacing: 6) {
            if !subagents.isEmpty {
                nestedSubagents
                    .frame(maxHeight: .infinity, alignment: .topLeading)
            } else if !steps.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(steps.enumerated()), id: \.element.id) { offset, step in
                        StepRow(step: step, hue: hue)
                            .opacity(1 - Double(steps.count - 1 - offset) * 0.25)
                            .transition(AgentsMotion.row(reduceMotion: reduceMotion))
                    }
                }
                .animation(motion, value: steps.map(\.id))
                .animation(motion, value: steps.map(\.state))
            }
            Text(session.isThinking ? "Thinking..." : "Working...")
                .font(.system(size: compact ? 17 : 22, weight: .bold))
                .foregroundStyle(.primary)
                .contentTransition(.opacity)
            Text("Steps: \(session.stepCount)")
                .font(.system(size: 12, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .contentTransition(.numericText())
            if subagents.isEmpty { Spacer(minLength: 8) }
            SweepBar(hue: hue)
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }

    /// As many subagent rows as fit, at least one.
    private var nestedSubagents: some View {
        ViewThatFits(in: .vertical) {
            ForEach(Array(stride(from: subagents.count, through: 1, by: -1)), id: \.self) { limit in
                SubagentList(subagents: subagents, agent: session.agent, limit: limit)
            }
        }
    }

    private var finished: some View {
        let failed = session.phase == .finished(failed: true)
        let steps = Array(session.steps.suffix(compact ? 2 : 4))
        return HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                if subagents.isEmpty {
                    ForEach(steps) { step in
                        StepRow(step: step, hue: session.agent.hue)
                    }
                } else {
                    nestedSubagents
                }
                HStack(spacing: 8) {
                    Image(systemName: failed ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                        .foregroundStyle(failed ? Palette.warning : .green)
                        .font(.system(size: 13, weight: .semibold))
                        .frame(width: 14)
                    Text(failed ? "Stopped on an error" : "Done")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.primary)
                }
                .frame(height: 22)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let reply = session.lastReply, !reply.isEmpty {
                ReplyBubble(text: reply, lines: compact ? 2 : 5)
                    .frame(width: 260)
                    .transition(.opacity)
            }
        }
    }
}

/// The agent's last reply after a turn: a rounded gray bubble, a few lines.
struct ReplyBubble: View {
    let text: String
    let lines: Int

    var body: some View {
        Text(text)
            .font(.system(size: 13))
            .foregroundStyle(.primary)
            .lineLimit(lines)
            .truncationMode(.tail)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(.fill.quinary, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .help(text)
    }
}

/// One of up to five sessions side by side: title and status, the prompt in gray, the latest
/// steps (newest last), then "Thinking..." with the step count and time, and the sweep; or
/// "Done" and the reply.
struct SessionCard: View {
    /// The most steps a pane lists; fewer show when its height runs out.
    static let historyLimit = 6
    let session: AgentSessions.Session
    let title: String
    let elapsed: TimeInterval

    var body: some View {
        let hue = session.agent.hue
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                AgentLogoView(agent: session.agent, size: 14)
                Text(title)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(session.cwd)
                Spacer(minLength: 6)
                SessionStatus(session: session)
            }
            Text(session.instruction ?? " ")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
            // The newest steps, newest last, as many as the pane's height holds.
            let steps = Self.history(session)
            ViewThatFits(in: .vertical) {
                ForEach(Array(stride(from: steps.count, through: 0, by: -1)), id: \.self) { count in
                    stepList(Array(steps.suffix(count)), hue: hue)
                }
            }
            .padding(.top, steps.isEmpty ? 0 : 6)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(.bottom, 6)
            switch session.phase {
            case .working:
                Text(session.isThinking ? "Thinking..." : "Working...")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(.primary)
                Text("Steps: \(session.stepCount)  ·  \(AgentsModule.elapsedText(elapsed))")
                    .font(.system(size: 12, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                SweepBar(hue: hue).padding(.top, 8)
            case .finished(let failed):
                Text(failed ? "Stopped on an error" : "Done")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(.primary)
                Text(session.lastReply ?? "Steps: \(session.stepCount)  ·  \(AgentsModule.elapsedText(elapsed))")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            case .idle:
                Text("Waiting for a prompt")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(.fill.quinary, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(.white.opacity(0.06)))
    }

    private func stepList(_ steps: [AgentSessions.Step], hue: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(steps) { step in
                StepRow(step: step, hue: hue)
                    .transition(.opacity)
            }
        }
    }

    static func history(_ session: AgentSessions.Session) -> [AgentSessions.Step] {
        Array(session.steps.suffix(historyLimit))
    }
}

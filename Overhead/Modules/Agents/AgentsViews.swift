import SwiftUI

/// The motion of the tab's content: critically damped, never bouncing (DESIGN.md, Motion);
/// a short cross-fade under Reduce Motion.
enum AgentsMotion {
    static func content(reduceMotion: Bool) -> Animation {
        reduceMotion ? .easeInOut(duration: 0.2) : .spring(response: 0.35, dampingFraction: 1)
    }

    /// Rows arrive from above and fade; under Reduce Motion they only fade.
    static func row(reduceMotion: Bool) -> AnyTransition {
        reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .top))
    }
}

/// The Agents tab: Progress (waiting approvals on top, then one session filling the page, or
/// two side by side; a switcher picks it) and Usage (a ring per agent), switched by two round toggles. DESIGN.md: black body,
/// type scale, feature hues - Claude orange, Codex blue, approvals calm blue.
struct AgentsSectionView: View {
    let module: AgentsModule
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                if module.page == .progress, module.overviewDetail != nil {
                    AgentsOverviewBackButton(module: module)
                        .transition(.opacity)
                } else {
                    Image(systemName: module.page == .progress ? "list.bullet" : "gauge.with.dots.needle.50percent")
                        .font(.system(size: 11, weight: .semibold))
                        .contentTransition(.symbolEffect(.replace))
                    Text(module.page == .progress ? "Progress" : "Usage")
                        .font(.system(size: 11, weight: .semibold))
                        .contentTransition(.opacity)
                }
                Spacer()
                if module.page == .progress {
                    AgentsSessionSwitcher(module: module)
                        .transition(.opacity)
                }
                AgentsToggle(symbol: "list.bullet", label: "Progress", isOn: module.page == .progress) {
                    show(.progress)
                }
                AgentsToggle(symbol: "gauge.with.dots.needle.50percent", label: "Usage", isOn: module.page == .usage) {
                    show(.usage)
                    Task { await module.refreshUsage() }
                }
            }
            .foregroundStyle(.secondary)
            ZStack(alignment: .topLeading) {
                switch module.page {
                case .progress: AgentsProgressPage(module: module).transition(.opacity)
                case .usage: AgentsUsagePage(module: module).transition(.opacity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func show(_ page: AgentsModule.Page) {
        withAnimation(AgentsMotion.content(reduceMotion: reduceMotion)) { module.page = page }
    }
}

// MARK: Progress

/// The oldest request, calm blue, with Allow (its one prominent button) and Deny; later
/// requests wait below it.
struct ApprovalGroup: View {
    let approval: AgentSessions.Approval
    /// "Overhead · feature-branch".
    let place: String
    let waiting: [AgentSessions.Approval]
    var isExpanded: (String) -> Bool = { _ in false }
    var commandHeight: (AgentSessions.Approval) -> CGFloat = { _ in AgentsModule.commandMaxHeight }
    var toggle: (String) -> Void = { _ in }
    let answer: (String, AgentSessions.Decision) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                AgentLogoView(agent: approval.agent, size: 13)
                    .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 2 }
                Text(approval.agent.name)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.primary)
                Text("asks in \(place)")
                    .font(.system(size: 13))
                    .foregroundStyle(Palette.agentApproval)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help(approval.cwd)
            }
            if let description = approval.description {
                Text(description)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            ApprovalCommand(approval: approval, expanded: isExpanded(approval.id), height: commandHeight(approval)) {
                toggle(approval.id)
            }
            HStack(spacing: 8) {
                if !waiting.isEmpty {
                    Text("\(waiting.count) more waiting")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .contentTransition(.numericText())
                        .help(waiting.map { "\($0.agent.name) in \($0.folder): \(AgentsModule.action($0))" }.joined(separator: "\n"))
                }
                Spacer()
                Button("Deny") { answer(approval.id, .deny) }
                    .buttonStyle(AgentsCapsuleButtonStyle(hue: nil))
                Button("Allow") { answer(approval.id, .allow) }
                    .buttonStyle(AgentsCapsuleButtonStyle(hue: Palette.agentApproval))
            }
        }
        .padding(12)
        .background(.fill.quinary, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(approval.agent.name) asks to \(AgentsModule.action(approval)) in \(place)")
    }
}

/// The request's command: two lines; the chevron (or a click on the text) shows it whole and
/// folds it again. Expanded, it takes the whole text's height up to 150 pt and scrolls inside past
/// that; the height comes from the module's estimate, never from a squeezed proposal, which once
/// showed four lines as a clipped sliver. The module keeps the expanded request,
/// so a new request starts folded and the section grows to fit.
private struct ApprovalCommand: View {
    let approval: AgentSessions.Approval
    let expanded: Bool
    /// The expanded block's height (`AgentsModule.expandedCommandHeight`).
    let height: CGFloat
    let toggle: () -> Void

    private var text: String {
        let body = expanded ? approval.detail : approval.summary
        return approval.toolName == "Bash" ? body : "\(approval.toolName)  \(body)"
    }

    var body: some View {
        HStack(alignment: .top, spacing: 4) {
            Group {
                if expanded {
                    if height < AgentsModule.commandMaxHeight {
                        fullText
                    } else {
                        ScrollView { fullText }
                            .frame(height: AgentsModule.commandMaxHeight)
                    }
                } else {
                    Text(text)
                        .lineLimit(2)
                        .truncationMode(.tail)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                        .onTapGesture(perform: toggle)
                }
            }
            .font(.system(size: 12, design: .monospaced))
            .foregroundStyle(.primary)
            ChevronButton(expanded: expanded, action: toggle)
        }
        .padding(.leading, 8)
        .padding(.vertical, 4)
        .padding(.trailing, 4)
        .fixedSize(horizontal: false, vertical: true)
        .background(.fill.quinary, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .animation(.spring(response: 0.3, dampingFraction: 0.85), value: expanded)
        .id(approval.id)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(approval.detail)
    }

    private var fullText: some View {
        Text(text)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .textSelection(.enabled)
            .padding(.vertical, 4)
    }
}

/// The fold/unfold control: a 24 pt round hit area with a hover fill and a soft press.
private struct ChevronButton: View {
    let expanded: Bool
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: "chevron.down")
                .font(.system(size: 11, weight: .semibold))
                .rotationEffect(.degrees(expanded ? 180 : 0))
                .frame(width: 24, height: 24)
                .background(hovered ? AnyShapeStyle(.fill.tertiary) : AnyShapeStyle(.clear), in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(SoftPress())
        .foregroundStyle(hovered ? .primary : .secondary)
        .onHover { hovered = $0 }
        .focusable(false)
        .help(expanded ? "Fold the command" : "Show the whole command")
        .accessibilityLabel(expanded ? "Fold the command" : "Show the whole command")
    }
}

private struct SoftPress: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.9 : 1)
            .opacity(configuration.isPressed ? 0.7 : 1)
            .animation(.spring(response: 0.2, dampingFraction: 0.7), value: configuration.isPressed)
    }
}

struct PhaseMark: View {
    let phase: AgentSessions.Session.Phase

    var body: some View {
        Group {
            switch phase {
            case .finished(failed: false):
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                    .accessibilityLabel("Done")
            case .finished(failed: true):
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Palette.warning)
                    .accessibilityLabel("Stopped on an error")
            case .idle:
                Image(systemName: "moon.zzz").foregroundStyle(.secondary)
                    .accessibilityLabel("Idle")
            case .working:
                EmptyView()
            }
        }
        .font(.system(size: 11, weight: .semibold))
        .transition(.opacity)
    }
}

struct StepRow: View {
    let step: AgentSessions.Step
    let hue: Color

    var body: some View {
        HStack(spacing: 8) {
            Group {
                switch step.state {
                case .running: Image(systemName: "circle.dotted").foregroundStyle(hue)
                case .done: Image(systemName: "checkmark").foregroundStyle(.green)
                case .failed: Image(systemName: "xmark").foregroundStyle(.red)
                }
            }
            .font(.system(size: 11, weight: .semibold))
            .frame(width: 14)
            .contentTransition(.symbolEffect(.replace))
            Text(step.summary.isEmpty || step.title == "Bash" ? (step.summary.isEmpty ? step.title : step.summary) : "\(step.title)  \(step.summary)")
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(step.state == .running ? .primary : .secondary)
                .lineLimit(1)
                .truncationMode(.tail)
                .help(step.summary)
        }
        .frame(height: 20)
        .accessibilityElement(children: .combine)
    }
}

// MARK: Usage

struct AgentsUsagePage: View {
    let module: AgentsModule

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            HStack(alignment: .top, spacing: 32) {
                ForEach(AgentKind.withUsage, id: \.self) { agent in
                    AgentUsageTile(
                        agent: agent,
                        state: module.usage.state(agent, now: context.date),
                        isLoading: module.isReadingUsage,
                        now: context.date
                    )
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

/// One agent: a thick ring of its tightest window around its symbol tile, the name under it
/// and "NN% left"; "Unavailable" without data, dimmed with its age when stale.
struct AgentUsageTile: View {
    let agent: AgentKind
    let state: UsageStore.State
    let isLoading: Bool
    let now: Date

    var body: some View {
        let window = state.usage?.windows.min { $0.leftPercent < $1.leftPercent }
        VStack(spacing: 6) {
            AgentRing(agent: agent, left: window?.leftPercent, isStale: state.isStale, diameter: 72)
            Text(agent.name)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.primary)
            if let window {
                Text("\(Int(window.leftPercent.rounded()))% left")
                    .font(.system(size: 12))
                    .monospacedDigit()
                    .foregroundStyle(state.isStale ? .tertiary : .secondary)
                    .contentTransition(.numericText())
                Group {
                    if let usage = state.usage, state.isStale {
                        Text("updated \(UsageFormat.age(of: usage.updatedAt, now: now))")
                    } else if let resets = window.resetsAt {
                        Text("\(window.label), resets \(UsageFormat.reset(resets, now: now))")
                    } else {
                        Text(window.label)
                    }
                }
                .font(.system(size: 10, weight: .medium, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(.tertiary)
            } else {
                Text(isLoading ? "Reading" : "Unavailable")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .redacted(reason: isLoading ? .placeholder : [])
            }
        }
        .frame(minWidth: 120)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(window.map { "\(agent.name): \(Int($0.leftPercent.rounded())) percent of \($0.label) left" } ?? "\(agent.name): usage unavailable")
    }
}

/// A thick ring in the agent's hue (`warning` under 10% left, gray when stale) around the
/// agent's logo; the ring animates to each new value. Without a reading the ring is a faint
/// dashed outline and the logo is dimmed, so it reads as unavailable, not as 0% left.
struct AgentRing: View {
    let agent: AgentKind
    let left: Double?
    let isStale: Bool
    let diameter: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let lineWidth = diameter * 0.08
        ZStack {
            if let left {
                Circle().stroke(.fill.quaternary, lineWidth: lineWidth)
                Circle()
                    .trim(from: 0, to: min(1, max(0, left / 100)))
                    .stroke(fill, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            } else {
                Circle()
                    .inset(by: lineWidth / 2)
                    .stroke(.fill.tertiary, style: StrokeStyle(lineWidth: max(1.5, lineWidth * 0.35), lineCap: .round, dash: [2, 5]))
            }
            AgentLogoView(agent: agent, size: diameter * 0.46, dimmed: left == nil)
        }
        .frame(width: diameter, height: diameter)
        .animation(AgentsMotion.content(reduceMotion: reduceMotion), value: left)
        .animation(AgentsMotion.content(reduceMotion: reduceMotion), value: isStale)
    }

    private var fill: Color {
        if isStale { return Color(white: 0.45) }
        return (left ?? 100) < 10 ? Palette.warning : agent.hue
    }
}

enum UsageFormat {
    /// "14:30" today, "Mon 14:30" later.
    static func reset(_ date: Date, now: Date) -> String {
        if Calendar.current.isDate(date, inSameDayAs: now) {
            return date.formatted(.dateTime.hour().minute())
        }
        return date.formatted(.dateTime.weekday(.abbreviated).hour().minute())
    }

    /// "3 min ago", "2 h ago".
    static func age(of date: Date, now: Date) -> String {
        let minutes = max(0, Int(now.timeIntervalSince(date) / 60))
        return minutes < 120 ? "\(minutes) min ago" : "\(minutes / 60) h ago"
    }
}

// MARK: Home widget

/// `agents.usage`: the agent with the least left, as its ring, name and "NN% left".
struct AgentsUsageWidget: View {
    let module: AgentsModule

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            if let lowest = module.usage.lowest(now: context.date) {
                VStack(spacing: 6) {
                    AgentRing(agent: lowest.agent, left: lowest.window.leftPercent, isStale: lowest.isStale, diameter: 60)
                    VStack(spacing: 2) {
                        Text(lowest.agent.name)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.primary)
                        Text("\(Int(lowest.window.leftPercent.rounded()))% left")
                            .font(.system(size: 12))
                            .monospacedDigit()
                            .foregroundStyle(lowest.isStale ? .tertiary : .secondary)
                            .contentTransition(.numericText())
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(lowest.agent.name): \(Int(lowest.window.leftPercent.rounded())) percent of \(lowest.window.label) left")
            } else {
                VStack(spacing: 6) {
                    Image(systemName: "gauge.with.dots.needle.50percent")
                        .font(.system(size: 20, weight: .medium))
                        .symbolRenderingMode(.hierarchical)
                        .foregroundStyle(.secondary)
                    Text(module.isReadingUsage ? "Reading usage" : "Usage unavailable")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }
}

// MARK: States and controls

struct AgentsEmptyState: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct AgentsErrorState: View {
    let text: String
    let action: String
    let perform: () -> Void

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(Palette.warning)
                Text(text)
                    .font(.system(size: 13))
                    .foregroundStyle(.primary)
            }
            Button(action, action: perform)
                .buttonStyle(AgentsCapsuleButtonStyle(hue: nil))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// With a hue: the prominent button, hue text on a 22% hue fill (Palette.fill). Without: the
/// gray secondary capsule. 13 semibold, press 0.94.
struct AgentsCapsuleButtonStyle: ButtonStyle {
    let hue: Color?

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(hue ?? Color.primary)
            .padding(.horizontal, 16)
            .frame(minHeight: 28)
            .background {
                if let hue {
                    Capsule().fill(Palette.fill(hue))
                } else {
                    Capsule().fill(.fill.quaternary)
                }
            }
            .contentShape(Capsule())
            .scaleEffect(configuration.isPressed ? 0.94 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 1), value: configuration.isPressed)
    }
}

/// A round 28 pt toggle; the active one is tinted (accent on its 22% fill), the other gray
/// with `surfaceHover` on hover.
struct AgentsToggle: View {
    let symbol: String
    let label: String
    let isOn: Bool
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .semibold))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(isOn ? Color.accentColor : (isHovered ? Color.primary : Color.secondary))
                .frame(width: 28, height: 28)
                .background {
                    if isOn {
                        Circle().fill(Palette.fill(.accentColor))
                    } else if isHovered {
                        Circle().fill(.fill.quaternary)
                    }
                }
                .contentShape(Circle())
                .animation(.easeInOut(duration: 0.2), value: isOn)
                .animation(.easeInOut(duration: 0.15), value: isHovered)
        }
        .buttonStyle(AgentsPressStyle())
        .onHover { isHovered = $0 }
        .accessibilityLabel(label)
        .accessibilityAddTraits(isOn ? .isSelected : [])
        .help(label)
    }
}

struct AgentsPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.94 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 1), value: configuration.isPressed)
    }
}

import SwiftUI

extension CalendarColor {
    var color: Color { Color(.sRGB, red: red, green: green, blue: blue, opacity: alpha) }

    /// Lowest relative luminance a list or calendar colour keeps on the black body; pure red
    /// (0.21) stays as it is, navy and dark purple are lifted.
    static let minimumLuminanceOnBlack = 0.18

    /// WCAG relative luminance of the sRGB colour.
    var luminance: Double {
        func linear(_ c: Double) -> Double { c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
    }

    /// The colour as drawn on black: unchanged when readable, else mixed with white just enough.
    var onBlack: CalendarColor {
        guard luminance < Self.minimumLuminanceOnBlack else { return self }
        func mixed(_ t: Double) -> CalendarColor {
            CalendarColor(red: red + (1 - red) * t, green: green + (1 - green) * t, blue: blue + (1 - blue) * t, alpha: alpha)
        }
        var (low, high) = (0.0, 1.0)
        for _ in 0..<20 {
            let mid = (low + high) / 2
            if mixed(mid).luminance < Self.minimumLuminanceOnBlack { low = mid } else { high = mid }
        }
        return mixed(high)
    }

    /// For marks on the black body: checkboxes, dots.
    var markColor: Color { onBlack.color }
}

/// The section's content: the tab, or the expanded view when the module is expanded.
struct CalendarSectionView: View {
    let module: CalendarModule

    var body: some View {
        ZStack(alignment: .top) {
            Group {
                if module.isExpanded {
                    CalendarExpandedView(module: module)
                } else {
                    CalendarTabView(module: module)
                }
            }
            .accessibilityHidden(module.isComposing)
            if module.isComposing, module.newItemDraft != nil {
                NewItemSheet(module: module)
                    .frame(maxWidth: module.isExpanded ? CalendarModule.size.width - 32 : .infinity,
                           maxHeight: CalendarModule.size.height - 56)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .background(Color.black)
                    .transition(.opacity)
            }
        }
    }
}

/// A row's right-click menu (`CalendarModule.menuEntries`).
struct AgendaRowMenu: ViewModifier {
    let subject: AgendaMenuSubject
    let module: CalendarModule

    func body(content: Content) -> some View {
        content.contextMenu {
            let entries = module.menuEntries(for: subject)
            ForEach(entries.indices, id: \.self) { i in
                Button(entries[i].title) { module.perform(entries[i].action, on: subject) }
                    .disabled(!entries[i].enabled)
            }
        }
    }
}

extension View {
    func agendaMenu(_ subject: AgendaMenuSubject, module: CalendarModule) -> some View {
        modifier(AgendaRowMenu(subject: subject, module: module))
    }
}

/// The Calendar tab (about 580 x 290): header, the chosen day's agenda left, the month right.
/// DESIGN.md: black body, calendar hue red, no cards. `scrolls` is false in render tests only
/// (ImageRenderer leaves a ScrollView empty).
struct CalendarTabView: View {
    let module: CalendarModule
    var scrolls = true

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            CalendarHeaderView(header: module.header, isExpanded: false, toggleExpanded: { module.setExpanded(true) },
                               add: { module.beginNewItem() })
            HStack(alignment: .top, spacing: 16) {
                AgendaColumn(module: module, scrolls: scrolls)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                // A six-week month gets shorter rows so it fits under the two-line header.
                MonthView(module: module, rowHeight: module.month.weeks.count > 5 ? 25 : 30)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

/// "SAT 5" left; on the right, the expand and + buttons above "DEC 2026".
struct CalendarHeaderView: View {
    let header: CalendarHeader
    var isExpanded = false
    var toggleExpanded: () -> Void = {}
    var add: () -> Void = {}

    var body: some View {
        HStack(alignment: .lastTextBaseline, spacing: 6) {
            Text(header.weekday).foregroundStyle(Palette.calendar)
            Text(header.day).foregroundStyle(.primary).monospacedDigit()
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 2) {
                HStack(spacing: 6) {
                    CircleButton(symbol: isExpanded ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                                 label: isExpanded ? "Collapse" : "Expand", action: toggleExpanded)
                    CircleButton(symbol: "plus", label: "New event or task", action: add)
                }
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(header.month).foregroundStyle(Palette.calendar)
                    Text(header.year).foregroundStyle(.primary).monospacedDigit()
                }
            }
        }
        .font(.system(size: 15, weight: .semibold))
        .lineLimit(1)
    }
}

/// A small icon button on a subtle filled circle: 24 pt, symbol centred, lighter on hover.
private struct CircleButton: View {
    let symbol: String
    let label: String
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.primary)
                .frame(width: 24, height: 24)
                .background(hovered ? AnyShapeStyle(.fill.tertiary) : AnyShapeStyle(.fill.quaternary), in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .help(label)
        .accessibilityLabel(label)
    }
}

// MARK: Agenda

private struct AgendaColumn: View {
    let module: CalendarModule
    let scrolls: Bool

    private var notices: [(CalendarEntity, AccessNotice)] {
        [CalendarEntity.events, .reminders].compactMap { entity in module.notice(entity).map { (entity, $0) } }
    }

    var body: some View {
        if module.access == nil {
            LoadingAgenda()
        } else if let failure = module.failure {
            AgendaError(reason: failure) { module.retry() }
        } else {
            let items = module.agenda
            VStack(alignment: .leading, spacing: 8) {
                if items.isEmpty {
                    if notices.isEmpty || notices.count == 1 {
                        AgendaEmpty(isToday: module.isSelectedToday, add: { module.beginNewItem() })
                    }
                } else {
                    rows(items)
                }
                ForEach(notices, id: \.0) { entity, notice in
                    AccessNoticeRow(entity: entity, notice: notice, module: module)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .overlay(alignment: .bottom) {
                if let line = module.agendaLine {
                    AgendaLineView(line: line, module: module).id(line)
                }
            }
            .animation(.spring(duration: 0.35, bounce: 0.15), value: module.agendaLine)
        }
    }

    @ViewBuilder
    private func rows(_ items: [AgendaItem]) -> some View {
        let list = VStack(alignment: .leading, spacing: 0) {
            let showsTimes = items.contains { $0.timeText != nil }
            ForEach(items) { AgendaRowView(item: $0, module: module, showsTime: showsTimes) }
        }
        if scrolls {
            ScrollView(.vertical) { list }.scrollIndicators(.never)
        } else {
            list
        }
    }
}

struct AgendaRowView: View {
    let item: AgendaItem
    let module: CalendarModule
    /// The time column is drawn only when some row of the day has a time.
    var showsTime = true
    @State private var hovered = false

    var body: some View {
        if module.deleteSpanAskedID == item.sourceID {
            DeleteSpanQuestion(subject: AgendaMenuSubject(item), module: module, compact: false)
                .padding(.leading, 8)
                .frame(height: 28)
                .background(Palette.fill(Palette.calendar), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        } else {
            row
        }
    }

    private var row: some View {
        HStack(spacing: 8) {
            if item.kind == .task {
                Button { module.toggle(item.sourceID) } label: {
                    Image(systemName: item.done ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 14, weight: .regular))
                        .foregroundStyle(item.color.markColor)
                        .contentTransition(.symbolEffect(.replace))
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!item.canTick || (module.writeInFlight && !item.done))
                .opacity(item.canTick ? 1 : 0.4)
                .accessibilityLabel(item.done ? "Mark \(item.title) not done" : "Mark \(item.title) done")
            } else {
                Circle().fill(item.color.markColor).frame(width: 6, height: 6).frame(width: 24)
            }
            Button { module.open(item) } label: {
                HStack(spacing: 8) {
                    if showsTime { timeLabel }
                    Text(item.title)
                        .font(.system(size: 13))
                        .foregroundStyle(item.done ? .tertiary : .primary)
                        .strikethrough(item.done)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .help(item.title)
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint(item.kind == .event ? "Opens Calendar" : "Opens Reminders")
            if item.kind == .task, !item.done {
                TaskTimerControls(item: item, module: module,
                                  shown: hovered || module.highlightedID == item.sourceID || module.timerBusyID == item.sourceID)
            }
            if item.meetingLink != nil {
                Button("Join") { module.join(item) }
                    .buttonStyle(.plain)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Palette.calendar)
                    .padding(.horizontal, 10)
                    .frame(height: 22)
                    .background(Palette.fill(Palette.calendar), in: Capsule())
            }
        }
        .padding(.trailing, 4)
        .frame(height: 28)
        .background(rowFill, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .onHover { hovered = $0 }
        .agendaMenu(AgendaMenuSubject(item), module: module)
    }

    /// The row a peek opened the tab on keeps a calendar-red fill until the tab is left.
    private var rowFill: AnyShapeStyle {
        if module.highlightedID == item.sourceID { return AnyShapeStyle(Palette.fill(Palette.calendar)) }
        return hovered ? AnyShapeStyle(.fill.quaternary) : AnyShapeStyle(.clear)
    }

    @ViewBuilder
    private var timeLabel: some View {
        let text = item.timeText ?? ""
        // The column stays when empty, so every title starts at one edge.
        Text(text)
            .font(.system(size: 11, weight: .semibold, design: .rounded))
            .monospacedDigit()
            .foregroundStyle(item.overdue ? AnyShapeStyle(Palette.critical) : AnyShapeStyle(.secondary))
            .lineLimit(1)
            .frame(width: 52, alignment: .leading)
    }
}

/// A task row's duration chip and play button, shown on hover (and on the highlighted row):
/// the chip opens 5 / 10 / 15 / 25 / 45 / 60 min, play runs the task on the Timer. When the
/// Timer refuses, "Timer busy" takes their place for a moment.
private struct TaskTimerControls: View {
    let item: AgendaItem
    let module: CalendarModule
    let shown: Bool

    var body: some View {
        let minutes = module.duration(for: item.sourceID)
        HStack(spacing: 2) {
            if module.timerBusyID == item.sourceID {
                Text("Timer busy")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .transition(.opacity)
            } else {
                Menu {
                    Picker("Duration", selection: Binding(
                        get: { minutes }, set: { module.setDuration($0, for: item.sourceID) }
                    )) {
                        ForEach(CalendarModule.durationChoices, id: \.self) { Text("\($0) min").tag($0) }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                } label: {
                    Text("\(minutes)m")
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .padding(.horizontal, 8)
                .frame(height: 20)
                .background(.fill.quaternary, in: Capsule())
                .help("Timer duration")
                .accessibilityLabel("Timer duration, \(minutes) minutes")
                Button { module.startTimer(for: item) } label: {
                    Image(systemName: "play.fill")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Palette.timer)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Start Timer (\(minutes) min)")
                .accessibilityLabel("Start Timer for \(item.title), \(minutes) minutes")
            }
        }
        .opacity(shown ? 1 : 0)
        .allowsHitTesting(shown)
        .animation(.easeOut(duration: 0.15), value: shown)
        .animation(.easeOut(duration: 0.15), value: module.timerBusyID)
    }
}

/// A repeating event's row asks before a delete: This Event, All Future (events) and Cancel,
/// inline (the panel never shows a system alert). `compact` for the widget.
struct DeleteSpanQuestion: View {
    let subject: AgendaMenuSubject
    let module: CalendarModule
    let compact: Bool

    var body: some View {
        HStack(spacing: compact ? 6 : 8) {
            // The tab's half-width column fits a symbol, not a word, before the three choices.
            if compact {
                Text("Delete:").foregroundStyle(.secondary).lineLimit(1).fixedSize()
            } else {
                Image(systemName: "trash").foregroundStyle(.secondary).accessibilityLabel("Delete")
            }
            Spacer(minLength: 0)
            choice(compact ? "This" : "This Event", strong: true) { module.delete(subject, span: .thisEvent) }
            choice("All Future", strong: false) { module.delete(subject, span: .futureEvents) }
            choice("Cancel", strong: false) { module.cancelDelete() }
        }
        .font(.system(size: compact ? 11 : 12, weight: .semibold))
    }

    private func choice(_ title: String, strong: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .lineLimit(1)
                .foregroundStyle(strong ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
                .padding(.horizontal, compact ? 6 : 8)
                .frame(height: compact ? 18 : 22)
                .background(strong ? AnyShapeStyle(Palette.calendar) : AnyShapeStyle(.fill.quaternary), in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .fixedSize()
    }
}

/// The bottom line of the agenda: "Deleted “Title”" with Undo for 5 s, or a failure.
/// The line under the agenda after a delete or a failed write: one compact capsule floating at
/// the bottom of the list, "Undo" as red text, a hairline counting down the undo window.
struct AgendaLineView: View {
    let line: AgendaLine
    let module: CalendarModule
    var compact = false
    @State private var remaining: CGFloat = 1

    var body: some View {
        HStack(spacing: compact ? 6 : 8) {
            switch line {
            case .deleted(let title):
                Image(systemName: "trash.fill")
                    .font(.system(size: compact ? 9 : 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                Text("Deleted \u{201C}\(title)\u{201D}")
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: compact ? 6 : 10)
                Button { module.undoDelete() } label: {
                    Text("Undo")
                        .font(.system(size: compact ? 11 : 12, weight: .semibold))
                        .foregroundStyle(Palette.calendar)
                        .padding(.horizontal, 4)
                        .frame(minWidth: 24, minHeight: compact ? 18 : 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            case .failed(let message):
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: compact ? 9 : 10, weight: .semibold))
                    .foregroundStyle(Palette.warning)
                Text(message).foregroundStyle(.primary).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
            }
        }
        .font(.system(size: compact ? 11 : 12))
        .padding(.leading, compact ? 8 : 12)
        .padding(.trailing, compact ? 4 : 6)
        .frame(height: compact ? 22 : 30)
        .background(Color.white.opacity(0.10), in: Capsule())
        .overlay(alignment: .bottom) {
            if case .deleted = line {
                // The undo window running out, left to right.
                GeometryReader { geo in
                    Capsule()
                        .fill(Palette.calendar.opacity(0.7))
                        .frame(width: geo.size.width * remaining, height: 1.5)
                }
                .frame(height: 1.5)
                .padding(.horizontal, compact ? 10 : 14)
            }
        }
        .onAppear {
            remaining = 1
            withAnimation(.linear(duration: CalendarModule.undoLife)) { remaining = 0 }
        }
        .transition(.move(edge: .bottom).combined(with: .opacity))
        .accessibilityElement(children: .combine)
    }
}

struct AgendaEmpty: View {
    let isToday: Bool
    /// The one action of the empty state: the New sheet.
    var add: (() -> Void)?

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: "calendar")
                .font(.system(size: 22, weight: .medium))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(Palette.calendar)
            Text(isToday ? "Nothing today" : "Nothing on this day")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
            if let add {
                Button(action: add) {
                    Label("New", systemImage: "plus")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Palette.calendar)
                        .padding(.horizontal, 12)
                        .frame(height: 24)
                        .background(Palette.fill(Palette.calendar), in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct AgendaError: View {
    let reason: String
    let retry: () -> Void

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 20, weight: .medium))
                .foregroundStyle(Palette.warning)
            Text(reason).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
            Button("Try Again", action: retry)
                .buttonStyle(.plain)
                .font(.system(size: 12, weight: .semibold))
                .padding(.horizontal, 12)
                .frame(height: 24)
                .background(.fill.quaternary, in: Capsule())
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Real layout, redacted; nothing for the first 0.3 s (DESIGN.md, States).
struct LoadingAgenda: View {
    @State private var shown = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(0..<4, id: \.self) { _ in
                HStack(spacing: 8) {
                    Circle().frame(width: 6, height: 6).frame(width: 24)
                    Text("00:00").font(.system(size: 11)).frame(width: 52, alignment: .leading)
                    Text("Placeholder title").font(.system(size: 13))
                }
                .frame(height: 28)
            }
        }
        .redacted(reason: .placeholder)
        .opacity(shown ? 1 : 0)
        .task {
            try? await Task.sleep(for: .milliseconds(300))
            shown = true
        }
    }
}

/// One entity's access in place of its rows: Connect, Open Privacy Settings, or a plain line.
struct AccessNoticeRow: View {
    let entity: CalendarEntity
    let notice: AccessNotice
    let module: CalendarModule

    private var name: String { entity == .events ? "Calendar" : "Reminders" }

    private var line: String {
        switch notice {
        case .connect: "\(name) is not connected"
        case .openSettings: "\(name) access is off"
        case .restricted: "\(name) access is restricted"
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: entity == .events ? "calendar" : "checklist")
                .font(.system(size: 13, weight: .medium))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(.secondary)
                .frame(width: 24, height: 16)
            VStack(alignment: .leading, spacing: 6) {
                Text(line).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
                switch notice {
                case .connect:
                    capsule("Connect \(name)") { module.connect(entity) }
                case .openSettings:
                    capsule("Open Privacy Settings") { module.openPrivacySettings(entity) }
                case .restricted:
                    EmptyView()
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 4)
    }

    private func capsule(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .buttonStyle(.plain)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(Palette.calendar)
            .lineLimit(1)
            .padding(.horizontal, 10)
            .frame(height: 24)
            .background(Palette.fill(Palette.calendar), in: Capsule())
    }
}

// MARK: Month

struct MonthView: View {
    let module: CalendarModule
    var rowHeight: CGFloat = 30
    private static let letters = ["M", "T", "W", "T", "F", "S", "S"]

    var body: some View {
        let grid = module.month
        VStack(spacing: 2) {
            HStack(spacing: 0) {
                ForEach(Self.letters.indices, id: \.self) { i in
                    Text(Self.letters[i])
                        .font(.system(size: 10, weight: .medium, design: .rounded))
                        .foregroundStyle(.tertiary)
                        .frame(maxWidth: .infinity)
                }
            }
            .frame(height: 16)
            ForEach(grid.weeks.indices, id: \.self) { w in
                HStack(spacing: 0) {
                    ForEach(0..<7, id: \.self) { d in
                        if let day = grid.weeks[w][d] {
                            DayCell(day: day, weekend: d >= 5, selected: module.isSelected(day.date)) {
                                module.select(day.date)
                            }
                        } else {
                            Color.clear.frame(maxWidth: .infinity)
                        }
                    }
                }
                .frame(height: rowHeight)
            }
        }
    }
}

private struct DayCell: View {
    let day: MonthGrid.Day
    let weekend: Bool
    let selected: Bool
    let choose: () -> Void

    var body: some View {
        Button(action: choose) {
            ZStack {
                if day.isToday {
                    Circle().fill(Palette.calendar).frame(width: 24, height: 24)
                } else if selected {
                    Circle().strokeBorder(Palette.calendar, lineWidth: 1.5).frame(width: 24, height: 24)
                }
                Text("\(day.day)")
                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(day.isToday ? AnyShapeStyle(.white) : weekend ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
                if day.hasDot {
                    Circle()
                        .fill(day.isToday ? AnyShapeStyle(.white) : AnyShapeStyle(.secondary))
                        .frame(width: 4, height: 4)
                        .offset(y: 9)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(day.day)\(day.isToday ? ", today" : "")\(day.hasDot ? ", has items" : "")")
    }
}

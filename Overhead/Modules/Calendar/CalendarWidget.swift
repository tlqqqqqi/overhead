import SwiftUI

/// The Calendar glance on Home (260 wide, about 114 pt of content height): the next two events,
/// then up to three of today's open tasks with checkboxes, then "N more". A click on the
/// background opens the Calendar section (the shell does that); the checkboxes and the Connect
/// lines act in place. Access is never asked from here: Connect switches to the tab.
struct CalendarWidgetView: View {
    let module: CalendarModule

    static let rowHeight: CGFloat = 18
    static let taskRowHeight: CGFloat = 20

    var body: some View {
        Group {
            if module.access == nil {
                WidgetLoading()
            } else if let failure = module.failure {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Palette.warning)
                    Text(failure).foregroundStyle(.secondary).lineLimit(1)
                }
                .font(.system(size: 12))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                content
            }
        }
        .padding(.horizontal, 4)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    @ViewBuilder
    private var content: some View {
        let events = module.widgetEvents
        let tasks = module.widgetTasks
        let more = module.widgetMoreTasks
        let eventNotice = module.notice(.events)
        let taskNotice = module.notice(.reminders)
        if events.isEmpty && tasks.isEmpty && eventNotice == nil && taskNotice == nil {
            VStack(spacing: 6) {
                Image(systemName: "calendar")
                    .font(.system(size: 18, weight: .medium))
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(Palette.calendar)
                Text("Nothing today").font(.system(size: 12)).foregroundStyle(.secondary)
                if let line = module.agendaLine {
                    AgendaLineView(line: line, module: module, compact: true)
                } else {
                    WidgetAddTask(module: module)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            VStack(alignment: .leading, spacing: 0) {
                if let eventNotice {
                    WidgetNoticeLine(entity: .events, notice: eventNotice, module: module)
                } else {
                    ForEach(events) { WidgetEventRow(event: $0, module: module) }
                }
                if !(events.isEmpty && eventNotice == nil) { Spacer().frame(height: 4) }
                if let taskNotice {
                    WidgetNoticeLine(entity: .reminders, notice: taskNotice, module: module)
                } else {
                    ForEach(tasks) { WidgetTaskRow(item: $0, module: module) }
                    // "N more" and "+ Add a task" share one 16 pt line, so the full budget
                    // (two events, three tasks, the line) still fits the 114 pt body. The
                    // undo line takes its place while it lasts.
                    if let line = module.agendaLine {
                        AgendaLineView(line: line, module: module, compact: true)
                            .padding(.leading, 26)
                    } else {
                        moreLine(more)
                    }
                }
                if taskNotice != nil, let line = module.agendaLine {
                    AgendaLineView(line: line, module: module, compact: true)
                }
            }
        }
    }

    private func moreLine(_ more: Int) -> some View {
        HStack(spacing: 12) {
            if more > 0 {
                Text("\(more) more")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            WidgetAddTask(module: module)
            Spacer(minLength: 0)
        }
        .padding(.leading, 26)
        .frame(height: 16)
    }
}

private struct WidgetEventRow: View {
    let event: WidgetEvent
    let module: CalendarModule

    var body: some View {
        if module.deleteSpanAskedID == event.id {
            DeleteSpanQuestion(subject: AgendaMenuSubject(event), module: module, compact: true)
                .frame(height: CalendarWidgetView.rowHeight)
        } else {
            row
        }
    }

    private var row: some View {
        HStack(spacing: 8) {
            Circle().fill(event.color.markColor).frame(width: 6, height: 6).frame(width: 18)
            Text(event.title)
                .font(.system(size: 12, weight: .medium))
                .lineLimit(1)
                .truncationMode(.tail)
                .help(event.title)
            Spacer(minLength: 4)
            Text(event.timeText)
                .font(.system(size: 11, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .layoutPriority(1)
        }
        .frame(height: CalendarWidgetView.rowHeight)
        .contentShape(Rectangle())
        .agendaMenu(AgendaMenuSubject(event), module: module)
    }
}

private struct WidgetTaskRow: View {
    let item: AgendaItem
    let module: CalendarModule

    var body: some View {
        HStack(spacing: 8) {
            Button { module.toggle(item.sourceID) } label: {
                Image(systemName: item.done ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 13, weight: .regular))
                    .foregroundStyle(item.color.markColor)
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: 18, height: CalendarWidgetView.taskRowHeight)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!item.canTick || (module.writeInFlight && !item.done))
            .opacity(item.canTick ? 1 : 0.4)
            .accessibilityLabel(item.done ? "Mark \(item.title) not done" : "Mark \(item.title) done")
            Text(item.title)
                .font(.system(size: 12))
                .foregroundStyle(item.done ? .tertiary : .primary)
                .strikethrough(item.done)
                .lineLimit(1)
                .truncationMode(.tail)
                .help(item.title)
            Spacer(minLength: 4)
            if item.overdue {
                Text("Overdue")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Palette.critical)
            } else if item.timed, let time = item.time {
                Text(time.formatted(date: .omitted, time: .shortened))
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
        }
        .frame(height: CalendarWidgetView.taskRowHeight)
        .contentShape(Rectangle())
        .agendaMenu(AgendaMenuSubject(item, inWidget: true), module: module)
    }
}

/// "+ Add a task": the Calendar tab first, then the New sheet in Task mode. The hit area
/// reaches 24 pt beyond the 16 pt line.
private struct WidgetAddTask: View {
    let module: CalendarModule

    var body: some View {
        Button { module.addTaskFromWidget() } label: {
            Label("Add a task", systemImage: "plus")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Palette.calendar)
                .lineLimit(1)
                .contentShape(Rectangle().inset(by: -4))
        }
        .buttonStyle(.plain)
        .accessibilityHint("Opens the Calendar tab with a new task")
    }
}

/// One entity's access as a single line. Connect switches to the Calendar tab, where its
/// button asks; the other states only say what is wrong (the tab offers the fix).
private struct WidgetNoticeLine: View {
    let entity: CalendarEntity
    let notice: AccessNotice
    let module: CalendarModule

    private var name: String { entity == .events ? "Calendar" : "Reminders" }

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: entity == .events ? "calendar" : "checklist")
                .font(.system(size: 12, weight: .medium))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(.secondary)
                .frame(width: 18)
            switch notice {
            case .connect:
                Button("Connect \(name)") { module.openTab() }
                    .buttonStyle(.plain)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Palette.calendar)
                    .accessibilityHint("Opens the Calendar tab")
            case .openSettings:
                Text("\(name) access is off").font(.system(size: 12)).foregroundStyle(.secondary)
            case .restricted:
                Text("\(name) access is restricted").font(.system(size: 12)).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .lineLimit(1)
        .frame(height: 24)
    }
}

/// Real layout, redacted; nothing for the first 0.3 s (DESIGN.md, States).
private struct WidgetLoading: View {
    @State private var shown = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(0..<4, id: \.self) { _ in
                HStack(spacing: 8) {
                    Circle().frame(width: 6, height: 6).frame(width: 18)
                    Text("Placeholder title").font(.system(size: 12))
                    Spacer()
                    Text("00:00").font(.system(size: 11))
                }
                .frame(height: CalendarWidgetView.taskRowHeight)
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

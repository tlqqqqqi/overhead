import SwiftUI

/// The expanded Calendar section (the panel's largest body, 1040 x 380): the month left with a
/// Today button, the chosen day or the undated reminders right. DESIGN.md: black body, no cards,
/// system picker for the switch. `scrolls` is false in render tests only.
struct CalendarExpandedView: View {
    let module: CalendarModule
    var scrolls = true

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            CalendarHeaderView(header: module.header, isExpanded: true, toggleExpanded: { module.setExpanded(false) },
                               add: { module.beginNewItem() })
            HStack(alignment: .top, spacing: 24) {
                VStack(alignment: .leading, spacing: 12) {
                    MonthView(module: module, rowHeight: 36)
                    Button("Today") { module.goToToday() }
                        .buttonStyle(.plain)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(module.isSelectedToday && module.listMode == .day ? .secondary : .primary)
                        .padding(.horizontal, 12)
                        .frame(height: 24)
                        .background(.fill.quaternary, in: Capsule())
                        .accessibilityHint("Shows today")
                }
                .frame(width: 360)
                ExpandedList(module: module, scrolls: scrolls)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

private struct ExpandedList: View {
    let module: CalendarModule
    let scrolls: Bool

    private var title: String { module.listMode == .day ? module.dayTitle : "No date" }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            header
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            if let line = module.agendaLine { AgendaLineView(line: line, module: module) }
        }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title)
                .font(.system(size: 15, weight: .semibold))
                .lineLimit(1)
            Spacer(minLength: 8)
            SlidingSegments(items: [(CalendarListMode.day, "Day"), (.noDate, "No date")], selection: module.listMode,
                            equalWidths: true) { module.showList($0) }
                .frame(width: 160)
                .accessibilityLabel("List")
        }
    }

    @ViewBuilder
    private var content: some View {
        if module.access == nil {
            LoadingAgenda()
        } else if module.listMode == .day {
            dayList
        } else {
            noDateList
        }
    }

    private var notices: [(CalendarEntity, AccessNotice)] {
        [CalendarEntity.events, .reminders].compactMap { entity in module.notice(entity).map { (entity, $0) } }
    }

    @ViewBuilder
    private var dayList: some View {
        if let failure = module.failure {
            AgendaError(reason: failure) { module.retry() }
        } else {
            let items = module.agenda
            VStack(alignment: .leading, spacing: 8) {
                if items.isEmpty {
                    if notices.count < 2 { AgendaEmpty(isToday: module.isSelectedToday, add: { module.beginNewItem() }) }
                } else {
                    rows(items)
                }
                ForEach(notices, id: \.0) { entity, notice in
                    AccessNoticeRow(entity: entity, notice: notice, module: module)
                }
            }
        }
    }

    @ViewBuilder
    private var noDateList: some View {
        if let notice = module.notice(.reminders) {
            AccessNoticeRow(entity: .reminders, notice: notice, module: module)
        } else if module.undatedFailed {
            AgendaError(reason: "Could not read Reminders") { module.showList(.noDate) }
        } else if let items = module.undatedItems {
            if items.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "checklist")
                        .font(.system(size: 22, weight: .medium))
                        .symbolRenderingMode(.hierarchical)
                        .foregroundStyle(Palette.calendar)
                    Text("No tasks without a date")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                rows(items)
            }
        } else {
            LoadingAgenda()
        }
    }

    @ViewBuilder
    private func rows(_ items: [AgendaItem]) -> some View {
        let showsTimes = items.contains { $0.timeText != nil }
        let list = LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(items) { AgendaRowView(item: $0, module: module, showsTime: showsTimes) }
        }
        if scrolls {
            ScrollView(.vertical) { list }.scrollIndicators(.never)
        } else {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(items) { AgendaRowView(item: $0, module: module, showsTime: showsTimes) }
            }
        }
    }
}

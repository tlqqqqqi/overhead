import Foundation
import SwiftUI
import Testing
@testable import Overhead

/// The expanded view at the panel's largest body (1040 x 380: content 1008 x 324).
@MainActor
struct CalendarExpandedRenderTests {
    static let width = CalendarModule.expandedSize.width - 32
    static let height = CalendarModule.expandedSize.height - 56

    private func expanded(reminders: CalendarAccess = .full, taskList: [CalendarTask]? = nil) async -> CalendarModule {
        let source = await CalendarFixture.source(reminders: reminders, eventList: [
            CalendarFixture.event("a", "Company offsite", hour: 0, allDay: true),
            CalendarFixture.event("e1", "Standup", hour: 9, url: URL(string: "https://meet.google.com/abc-defg-hij")),
            CalendarFixture.event("e2", "Design review", hour: 14),
        ], taskList: taskList ?? [
            CalendarFixture.task("t1", "Send notes"),
            CalendarFixture.task("t2", "Old task", day: 3),
            CalendarFixture.task("u1", "Read a book", day: nil),
            CalendarFixture.task("u2", "Call a plumber", day: nil),
        ])
        let (module, _) = CalendarFixture.module(source)
        module.visibilityChanged(.full)
        await module.settle()
        module.setExpanded(true)
        return module
    }

    private func render(_ module: CalendarModule, _ name: String) throws {
        try CalendarRenderOutput.render(CalendarExpandedView(module: module, scrolls: false), width: Self.width,
                                        height: Self.height, name: "expanded-\(name)")
    }

    @Test func everyExpandedStateRendersAtTheLargestBody() async throws {
        let today = await expanded()
        try render(today, "1-today.png")

        let chosen = await expanded()
        chosen.select(CalendarFixture.date(8))
        try render(chosen, "2-chosen-empty-day.png")

        let noDate = await expanded()
        noDate.showList(.noDate)
        await noDate.settle()
        #expect(noDate.undatedItems?.count == 2)
        try render(noDate, "3-no-date.png")

        let none = await expanded(taskList: [CalendarFixture.task("t1", "Send notes")])
        none.showList(.noDate)
        await none.settle()
        try render(none, "4-no-date-empty.png")

        let denied = await expanded(reminders: .denied)
        denied.showList(.noDate)
        await denied.settle()
        try render(denied, "5-no-date-reminders-off.png")
    }
}

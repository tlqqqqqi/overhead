import AppKit
import SwiftUI
import Testing
import UniformTypeIdentifiers
@testable import Overhead

/// Renders each state of the Calendar tab at its real body size (580 x 290: the content area
/// is 548 x 234 after the 32 pt camera strip, 8 pt gap and 16 pt sides and bottom). Always
/// renders; writes PNGs only when `OVERHEAD_RENDER_DIR` is set (pass
/// `TEST_RUNNER_OVERHEAD_RENDER_DIR=<dir>` to xcodebuild).
@MainActor
struct CalendarModuleRenderTests {
    nonisolated static let folder = ProcessInfo.processInfo.environment["OVERHEAD_RENDER_DIR"]
    static let content = CGSize(width: CalendarModule.size.width - 32, height: CalendarModule.size.height - 56)

    private func loaded(events: CalendarAccess = .full, reminders: CalendarAccess = .full,
                        eventList: [CalendarEvent]? = nil, taskList: [CalendarTask]? = nil) async -> CalendarModule {
        let source = await CalendarFixture.source(events: events, reminders: reminders, eventList: eventList, taskList: taskList)
        let (module, _) = CalendarFixture.module(source)
        module.visibilityChanged(.full)
        await module.settle()
        return module
    }

    @Test func everyStateRendersAtTheBodySize() async throws {
        let busy = await loaded(eventList: [
            CalendarFixture.event("a", "Company offsite", hour: 0, allDay: true),
            CalendarFixture.event("e1", "Standup", hour: 9, url: URL(string: "https://meet.google.com/abc-defg-hij")),
            CalendarFixture.event("e2", "Design review with a long title that truncates", hour: 14),
            CalendarFixture.event("e3", "Dinner", day: 12, hour: 19),
        ], taskList: [
            CalendarFixture.task("t1", "Send notes"),
            CalendarFixture.task("t2", "Old task", day: 3),
            CalendarFixture.task("t4", "Call back", hour: 16),
            CalendarFixture.task("ro", "Shared list task", list: "list-ro"),
        ])
        busy.toggle("t1")
        await busy.settle()
        try render(busy, "1-agenda-and-month.png")

        let empty = await loaded(eventList: [], taskList: [])
        try render(empty, "2-empty-today.png")

        let chosen = await loaded()
        chosen.select(CalendarFixture.date(8))
        try render(chosen, "3-empty-chosen-day.png")

        try render(await loaded(events: .notDetermined, reminders: .denied), "4-connect-calendar-reminders-off.png")
        try render(await loaded(events: .full, reminders: .notDetermined), "5-events-connect-reminders.png")
        try render(await loaded(events: .notDetermined, reminders: .notDetermined), "6-both-not-connected.png")
        try render(await loaded(events: .restricted, reminders: .denied), "7-restricted-and-denied.png")

        let failing = FailingEventsSource(inner: await CalendarFixture.source())
        let broken = CalendarModule(source: failing, opener: FakeCalendarOpener(), wallClock: { CalendarFixture.now },
                                    calendar: CalendarFixture.calendar, notifications: NotificationCenter(),
                                    defaults: ReminderFixture.defaults(on: false))
        let shell = ContextRecorder()
        ReminderFixture.switchOff(shell.context.settings)
        broken.attach(shell.context)
        broken.visibilityChanged(.full)
        await broken.settle()
        #expect(broken.failure != nil)
        try render(broken, "8-error.png")

        let (loading, _) = CalendarFixture.module(await CalendarFixture.source())
        #expect(loading.access == nil)
        try render(loading, "9-loading.png")
    }

    private func render(_ module: CalendarModule, _ name: String) throws {
        let size = Self.content
        let view = CalendarTabView(module: module, scrolls: false)
            .frame(width: size.width, height: size.height)
            .padding(16)
            .background(Color.black)
            .environment(\.colorScheme, .dark)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        let image = try #require(renderer.cgImage)
        #expect(image.width == Int(CalendarModule.size.width) * 2)
        #expect(image.height == Int(size.height + 32) * 2)
        guard let folder = Self.folder else { return }
        let dir = URL(fileURLWithPath: folder, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("calendar-\(name)")
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
    }
}

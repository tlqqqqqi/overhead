import AppKit
import SwiftUI
import Testing
import UniformTypeIdentifiers
@testable import Overhead

/// Writes a rendered view as a PNG into `OVERHEAD_RENDER_DIR` when it is set
/// (`TEST_RUNNER_OVERHEAD_RENDER_DIR=<dir>` on xcodebuild).
@MainActor
enum CalendarRenderOutput {
    static func render(_ view: some View, width: CGFloat, height: CGFloat, name: String) throws {
        let framed = view
            .frame(width: width, height: height)
            .padding(16)
            .background(Color.black)
            .environment(\.colorScheme, .dark)
        let renderer = ImageRenderer(content: framed)
        renderer.scale = 2
        let image = try #require(renderer.cgImage)
        #expect(image.width == Int(width + 32) * 2)
        #expect(image.height == Int(height + 32) * 2)
        guard let folder = CalendarModuleRenderTests.folder else { return }
        let dir = URL(fileURLWithPath: folder, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(name)
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
    }
}

/// The Home widget in each state at its real size: 260 wide, Home's 170 pt body less the
/// camera strip, the 8 pt gap and the 16 pt bottom padding (114 pt).
@MainActor
struct CalendarWidgetRenderTests {
    static let height = HomeLayout.bodyHeight - 32 - 8 - 16

    private func glancing(events: CalendarAccess = .full, reminders: CalendarAccess = .full,
                          eventList: [CalendarEvent]? = nil, taskList: [CalendarTask]? = nil) async -> CalendarModule {
        let source = await CalendarFixture.source(events: events, reminders: reminders, eventList: eventList, taskList: taskList)
        let (module, _) = CalendarFixture.module(source)
        module.visibilityChanged(.glance)
        await module.settle()
        return module
    }

    private func render(_ module: CalendarModule, _ name: String) throws {
        try CalendarRenderOutput.render(CalendarWidgetView(module: module), width: CalendarModule.widgetWidth,
                                        height: Self.height, name: "widget-\(name)")
    }

    @Test func everyWidgetStateRendersAtItsSize() async throws {
        let full = await glancing(eventList: [
            CalendarFixture.event("e1", "Design review with a long title that truncates", hour: 11),
            CalendarFixture.event("e2", "Dinner", day: 7, hour: 19),
            CalendarFixture.event("e3", "Later", day: 8, hour: 9),
        ], taskList: [
            CalendarFixture.task("t1", "Send notes"),
            CalendarFixture.task("t2", "Old task", day: 3),
            CalendarFixture.task("t3", "Call back", hour: 16),
            CalendarFixture.task("t4", "Fourth"),
            CalendarFixture.task("t5", "Fifth"),
        ])
        full.toggle("t1")
        await full.settle()
        try render(full, "1-events-tasks-more.png")

        try render(await glancing(eventList: [], taskList: []), "2-nothing-today.png")
        try render(await glancing(eventList: [], taskList: [CalendarFixture.task("t1", "Only a task")]), "3-tasks-only.png")
        try render(await glancing(events: .notDetermined, reminders: .notDetermined), "4-connect-both.png")
        try render(await glancing(events: .full, reminders: .denied), "5-events-reminders-off.png")
        try render(await glancing(events: .restricted, reminders: .full), "6-restricted-tasks.png")

        let (loading, _) = CalendarFixture.module(await CalendarFixture.source())
        try render(loading, "7-loading.png")
    }
}

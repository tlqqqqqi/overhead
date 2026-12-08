import AppKit
import Foundation
import SwiftUI
import Testing
@testable import Overhead

/// The edit sheet, the span questions and the undo line at their real sizes; PNGs go to
/// `OVERHEAD_RENDER_DIR` when set.
@MainActor
struct EditItemRenderTests {
    /// Through a hosting view: ImageRenderer draws AppKit-backed controls as placeholders.
    private func hosted(_ view: some View, width: CGFloat, height: CGFloat, name: String) throws {
        let framed = view
            .frame(width: width, height: height)
            .padding(16)
            .background(Color.black)
            .environment(\.colorScheme, .dark)
        let host = NSHostingView(rootView: framed)
        host.appearance = NSAppearance(named: .darkAqua)
        host.frame = CGRect(x: 0, y: 0, width: width + 32, height: height + 32)
        host.layoutSubtreeIfNeeded()
        let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        #expect(rep.pixelsWide >= Int(width + 32))
        guard let folder = CalendarModuleRenderTests.folder else { return }
        let dir = URL(fileURLWithPath: folder, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let data = try #require(rep.representation(using: .png, properties: [:]))
        try data.write(to: dir.appendingPathComponent(name))
    }

    private func tab(_ module: CalendarModule, _ name: String) throws {
        let size = CalendarModuleRenderTests.content
        try hosted(CalendarSectionView(module: module), width: size.width, height: size.height, name: "edit-\(name)")
    }

    private func editing(_ title: String) async throws -> CalendarModule {
        let rig = await EditFixture.rig()
        #expect(rig.module.beginEdit(try EditFixture.subject(rig.module, title)))
        await rig.module.settle()
        return rig.module
    }

    @Test func theEditSheetRenders() async throws {
        try tab(try await editing("Standup"), "1-event.png")
        try tab(try await editing("Call back"), "2-task-timed.png")

        let repeating = try await editing("Weekly sync")
        repeating.newItemDraft?.title = "Weekly sync (moved)"
        #expect(repeating.addNewItem() == nil)
        #expect(repeating.saveSpanAsked)
        try tab(repeating, "3-repeating-save-asks.png")

        let rig = await EditFixture.rig()
        await rig.source.update { $0.failWrites = true }
        #expect(rig.module.beginEdit(try EditFixture.subject(rig.module, "Review")))
        await rig.module.settle()
        await rig.module.addNewItem()?.value
        try tab(rig.module, "4-save-failed.png")
    }

    @Test func theDeleteLineAndTheRowQuestionRender() async throws {
        let size = CalendarModuleRenderTests.content
        // A short day: the render does not scroll, so a long one would push the line off.
        let small = (events: [EditFixture.events[2], EditFixture.events[3], EditFixture.events[1]],
                     tasks: [EditFixture.tasks[0]])
        let rig = await EditFixture.rig(events: small.events, tasks: small.tasks)
        rig.module.delete(try EditFixture.subject(rig.module, "Weekly sync"))
        #expect(rig.module.deleteSpanAskedID != nil)
        try CalendarRenderOutput.render(CalendarTabView(module: rig.module, scrolls: false), width: size.width,
                                        height: size.height, name: "edit-5-row-asks-span.png")

        rig.module.cancelDelete()
        rig.module.delete(try EditFixture.subject(rig.module, "Lunch"))
        try CalendarRenderOutput.render(CalendarTabView(module: rig.module, scrolls: false), width: size.width,
                                        height: size.height, name: "edit-6-tab-undo-line.png")

        rig.module.setExpanded(true)
        let big = CalendarModule.expandedSize
        try CalendarRenderOutput.render(CalendarExpandedView(module: rig.module, scrolls: false), width: big.width - 32,
                                        height: big.height - 56, name: "edit-7-expanded-undo-line.png")

        let failing = await EditFixture.rig(events: small.events, tasks: small.tasks)
        await failing.source.update { $0.failWrites = true }
        failing.module.delete(try EditFixture.subject(failing.module, "Lunch"))
        failing.scheduler.fire()
        await failing.module.settle()
        #expect(failing.module.agendaLine != nil)
        try CalendarRenderOutput.render(CalendarTabView(module: failing.module, scrolls: false), width: size.width,
                                        height: size.height, name: "edit-8-tab-delete-failed.png")

        let widget = await EditFixture.rig(visibility: .glance)
        let task = try #require(widget.module.widgetTasks.first)
        widget.module.delete(AgendaMenuSubject(task, inWidget: true))
        try CalendarRenderOutput.render(CalendarWidgetView(module: widget.module), width: CalendarModule.widgetWidth,
                                        height: CalendarWidgetRenderTests.height, name: "edit-9-widget-undo-line.png")
        let event = try #require(widget.module.widgetEvents.first { $0.title == "Weekly sync" })
        widget.module.delete(AgendaMenuSubject(event))
        try CalendarRenderOutput.render(CalendarWidgetView(module: widget.module), width: CalendarModule.widgetWidth,
                                        height: CalendarWidgetRenderTests.height, name: "edit-10-widget-row-asks-span.png")
    }
}

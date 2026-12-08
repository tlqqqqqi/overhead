import AppKit
import Foundation
import SwiftUI
import UniformTypeIdentifiers
import Testing
@testable import Overhead

/// The New sheet in each state at the tab's content size (548 x 234); PNGs go to
/// `OVERHEAD_RENDER_DIR` when set.
@MainActor
struct NewItemRenderTests {
    private func composing(_ kind: NewItemKind = .event, source: FakeCalendarSource? = nil,
                           title: String = "") async -> CalendarModule {
        var chosen = source
        if chosen == nil { chosen = await NewItemFixture.source() }
        let (module, shell) = await NewItemFixture.module(chosen!)
        #expect(module.beginNewItem(kind))
        await module.settle()
        module.newItemDraft?.title = title
        _ = shell
        return module
    }

    private func render(_ module: CalendarModule, _ name: String) throws {
        let size = CalendarModuleRenderTests.content
        try hosted(CalendarSectionView(module: module), width: size.width, height: size.height, name: "sheet-\(name)")
    }

    /// ImageRenderer draws AppKit-backed controls (fields, date pickers, menus, the segmented
    /// switch) as placeholders, so the sheet is drawn through a hosting view instead.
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

    @Test func everySheetStateRendersAtTheBodySize() async throws {
        let empty = await composing()
        #expect(!empty.canAddNewItem)
        try render(empty, "1-event-empty.png")

        let event = await composing(title: "Design review")
        event.newItemDraft?.location = "https://meet.example.com/abc"
        event.chooseDay(.tomorrow)
        #expect(event.canAddNewItem)
        try render(event, "2-event-ready.png")

        let task = await composing(.task, title: "Pay rent")
        task.newItemDraft?.taskHasTime = true
        try render(task, "3-task-timed.png")

        let noDate = await composing(.task, title: "Someday")
        noDate.chooseDay(.noDate)
        try render(noDate, "4-task-no-date.png")

        let readOnly = await composing(source: await NewItemFixture.source(calendars: [NewItemFixture.calendars[2]]),
                                       title: "Lunch")
        #expect(readOnly.newItemBlocker == .noWritableCalendar)
        try render(readOnly, "5-no-writable-calendar.png")

        let noList = await composing(.task, source: await NewItemFixture.source(lists: [CalendarFixture.lists[1]]),
                                     title: "Pay rent")
        #expect(noList.newItemBlocker == .noWritableList)
        try render(noList, "6-no-writable-list.png")

        let failing = await NewItemFixture.source()
        let failed = await composing(source: failing, title: "Lunch")
        await failing.update { $0.failWrites = true }
        await failed.addNewItem()?.value
        #expect(failed.newItemError != nil)
        try render(failed, "7-save-failed.png")

        let expanded = await composing(title: "Lunch")
        expanded.setExpanded(true)
        let big = CalendarModule.expandedSize
        try hosted(CalendarSectionView(module: expanded), width: big.width - 32, height: big.height - 56,
                   name: "sheet-8-over-expanded.png")
    }

    @Test func theHeaderAndEmptyStateWithTheirButtonsRender() async throws {
        let (module, _) = await NewItemFixture.module(await CalendarFixture.source(eventList: [], taskList: []))
        let size = CalendarModuleRenderTests.content
        try CalendarRenderOutput.render(CalendarTabView(module: module, scrolls: false), width: size.width,
                                        height: size.height, name: "sheet-0-tab-empty-with-new.png")
        // A six-week month (August 2026) under the two-line header.
        let august = CalendarModule(source: await CalendarFixture.source(), opener: FakeCalendarOpener(),
                                    wallClock: { CalendarFixture.date(5, 10, month: 8) }, calendar: CalendarFixture.calendar,
                                    notifications: NotificationCenter(), defaults: ReminderFixture.defaults(on: false))
        let augustShell = FakeKeyboardShell()
        ReminderFixture.switchOff(augustShell.context.settings)
        august.attach(augustShell.context)
        august.visibilityChanged(.full)
        await august.settle()
        #expect(august.month.weeks.count == 6)
        try CalendarRenderOutput.render(CalendarTabView(module: august, scrolls: false), width: size.width,
                                        height: size.height, name: "sheet-0-tab-six-weeks.png")
    }
}

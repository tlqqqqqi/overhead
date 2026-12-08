import AppKit
import SwiftUI
import Testing
@testable import Overhead

/// Edit mode as drawn: the pill and Home, normal and under Reduce Motion, written as PNGs into
/// `OVERHEAD_RENDER_DIR` when set (`TEST_RUNNER_OVERHEAD_RENDER_DIR=<dir>`).
@MainActor
struct EditModeRenderTests {
    private static var keep: [AnyObject] = []

    private func controller(editing: Bool) -> PanelController {
        let air = ScreenSnapshot(
            frame: CGRect(x: 0, y: 0, width: 1470, height: 956), safeAreaTop: 32,
            auxiliaryTopLeft: CGRect(x: 0, y: 924, width: 645.5, height: 32),
            auxiliaryTopRight: CGRect(x: 824.5, y: 924, width: 645.5, height: 32)
        )
        let monitor = EditMonitorSpy()
        let scheduler = SchedulerSpy()
        var now: TimeInterval = 0
        let controller = PanelController(
            panelHeight: 500, screens: { [air] }, clock: { now }, mouseLocation: { CGPoint(x: 735, y: 940) },
            scheduler: scheduler, makePanel: { PanelSpy() }, editMonitor: monitor
        )
        Self.keep += [monitor, scheduler]
        controller.screensChanged()
        controller.setSections([
            ModuleSection(id: .home, title: "Home", symbol: "square.grid.2x2") { AnyView(EmptyView()) },
            ModuleSection(id: .music, title: "Music", symbol: "music.note") { AnyView(EmptyView()) },
            ModuleSection(id: .system, title: "System", symbol: "cpu") { AnyView(EmptyView()) },
            ModuleSection(id: .timer, title: "Timer", symbol: "timer") { AnyView(EmptyView()) },
        ])
        controller.setHomeWidgets(
            shown: [EditChoice(id: "a", title: "A", symbol: "circle"), EditChoice(id: "b", title: "B", symbol: "circle")],
            hidden: []
        )
        controller.pointerMoved(to: CGPoint(x: 735, y: 16))
        now = 0.12
        scheduler.fire(until: now)
        if editing { controller.beginEditing() }
        return controller
    }

    private func bitmap(_ view: some View, width: CGFloat, height: CGFloat, name: String) throws -> [UInt8] {
        let framed = view
            .frame(width: width, height: height)
            .padding(16)
            .background(Color.black)
            .environment(\.colorScheme, .dark)
        let host = NSHostingView(rootView: framed)
        host.appearance = NSAppearance(named: .darkAqua)
        host.frame = CGRect(x: 0, y: 0, width: width + 32, height: height + 32)
        host.layoutSubtreeIfNeeded()
        // Measured sizes (the pill's width, the edit footprint) feed back into the layout.
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        host.layoutSubtreeIfNeeded()
        let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        if let folder = ProcessInfo.processInfo.environment["OVERHEAD_RENDER_DIR"] {
            let dir = URL(fileURLWithPath: folder, isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try #require(rep.representation(using: .png, properties: [:])).write(to: dir.appendingPathComponent(name))
        }
        let data = try #require(rep.bitmapData)
        return Array(UnsafeBufferPointer(start: data, count: rep.bytesPerRow * rep.pixelsHigh))
    }

    private func widgets() -> [HomeSection.Item] {
        [("a", Color.orange), ("b", Color.green)].map { id, tint in
            HomeSection.Item(id: id, widget: ModuleWidget(id: id, title: id.uppercased(), width: 120) {
                AnyView(VStack(alignment: .leading) {
                    Text("CPU").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                    Text("23%").font(.system(size: 28, weight: .semibold, design: .rounded)).foregroundStyle(tint)
                }.frame(maxWidth: .infinity, alignment: .leading))
            }, section: nil)
        }
    }

    /// The whole panel in edit mode, as the user sees it: seven tabs (one with a notice badge),
    /// Home with widgets, Done beside the pill and the widgets' + list open.
    @Test func thePanelInEditMode() throws {
        let controller = controller(editing: false)
        let widgets = widgets()
        controller.setSections([
            ModuleSection(id: .home, title: "Home", symbol: "square.grid.2x2", size: CGSize(width: 560, height: HomeLayout.bodyHeight)) {
                AnyView(HomeSection(items: widgets, controller: controller))
            },
            ModuleSection(id: .system, title: "System", symbol: "cpu") { AnyView(EmptyView()) },
            ModuleSection(id: .vpn, title: "VPN", symbol: "lock.shield") { AnyView(EmptyView()) },
            ModuleSection(id: .calendar, title: "Calendar", symbol: "calendar") { AnyView(EmptyView()) },
            ModuleSection(id: .shelf, title: "Shelf", symbol: "tray", badge: 2) { AnyView(EmptyView()) },
            ModuleSection(id: .timer, title: "Timer", symbol: "timer") { AnyView(EmptyView()) },
            ModuleSection(id: .agents, title: "Agents", symbol: "sparkle") { AnyView(EmptyView()) },
        ])
        controller.setHomeWidgets(
            shown: [EditChoice(id: "a", title: "A", symbol: "circle"), EditChoice(id: "b", title: "B", symbol: "circle")],
            hidden: [EditChoice(id: "c", title: "Weather", symbol: "cloud.sun", fits: true),
                     EditChoice(id: "d", title: "Music", symbol: "music.note", fits: false)]
        )
        controller.beginEditing()
        let notch = try #require(controller.notchInPanel)
        let root = NotchRootView(controller: controller)
        _ = try bitmap(root, width: 1470, height: 300, name: "edit-panel-0-editing.png")
        controller.toggleChooser(.widgets)
        _ = try bitmap(root, width: 1470, height: 300, name: "edit-panel-1-widget-list.png")
        // Done sits wholly right of the pill's last tab.
        let done = try #require(controller.editFootprint[.done])
        let body = ShellLook.metrics(for: .open, notch: notch, openSize: controller.openSize).bodyFrame
        let pill = ShellLook.pillFrame(under: body, width: controller.pillWidth)
        #expect(done.minX >= pill.maxX + 4, "Done \(done) overlaps the pill \(pill)")
        // Home's + sits past the row of widgets (two 120 pt widgets and a divider), not on it.
        let plus = try #require(controller.editFootprint[.widgetPlus])
        let rowEnd = body.midX + (120 + HomeLayout.dividerWidth + 120) / 2
        #expect(plus.minX >= rowEnd, "+ \(plus) is on the row ending at \(rowEnd)")
    }

    /// In edit mode a hovered tab's (x) takes its notice badge's corner and the badge hides.
    @Test func theRemoveBadgeCoversTheNoticeBadge() throws {
        let controller = controller(editing: false)
        controller.setSections([
            ModuleSection(id: .home, title: "Home", symbol: "square.grid.2x2") { AnyView(EmptyView()) },
            ModuleSection(id: .shelf, title: "Shelf", symbol: "tray", badge: 2) { AnyView(EmptyView()) },
            ModuleSection(id: .agents, title: "Agents", symbol: "sparkle") { AnyView(EmptyView()) },
        ])
        let idle = try bitmap(SectionPill(controller: controller, hovered: .shelf).environment(\.editReduceMotion, true),
                              width: 200, height: 44, name: "edit-badge-0-idle.png")
        controller.beginEditing()
        let editing = try bitmap(SectionPill(controller: controller, hovered: .shelf).environment(\.editReduceMotion, true),
                                 width: 200, height: 44, name: "edit-badge-1-editing.png")
        #expect(idle != editing)
    }

    @Test func thePillShowsItsEditStateAndAStillOutlineUnderReduceMotion() throws {
        let idle = try bitmap(SectionPill(controller: controller(editing: false)), width: 320, height: 44, name: "edit-pill-0-idle.png")
        let editing = controller(editing: true)
        let moving = try bitmap(SectionPill(controller: editing, hovered: .music), width: 320, height: 44, name: "edit-pill-1-editing.png")
        let still = try bitmap(
            SectionPill(controller: editing, hovered: .music).environment(\.editReduceMotion, true),
            width: 320, height: 44, name: "edit-pill-2-reduce-motion.png"
        )
        let stillAgain = try bitmap(
            SectionPill(controller: editing, hovered: .music).environment(\.editReduceMotion, true),
            width: 320, height: 44, name: "edit-pill-2-reduce-motion.png"
        )
        #expect(moving != idle)
        #expect(still != idle)
        #expect(still == stillAgain)
    }

    /// A removed widget's place stays as a dashed empty slot while editing, and is gone
    /// once editing ends.
    @Test func anEmptySlotShowsWhileEditing() throws {
        let height = HomeLayout.bodyHeight - 32 - 8 - 12
        let width: CGFloat = 3 * 120 + 2 * HomeLayout.dividerWidth
        let slot = HomeSection.Slot(slot: HomeSlot(position: 1, widgetID: "x"), width: 120)
        let editing = controller(editing: true)
        let withSlot = try bitmap(
            HomeSection(items: widgets(), slots: [slot], controller: editing).environment(\.editReduceMotion, true),
            width: width, height: height, name: "edit-home-3-empty-slot.png"
        )
        let without = try bitmap(
            HomeSection(items: widgets(), controller: editing).environment(\.editReduceMotion, true),
            width: width, height: height, name: "edit-home-4-no-slot.png"
        )
        let idle = try bitmap(HomeSection(items: widgets(), slots: [slot], controller: controller(editing: false)),
                              width: width, height: height, name: "edit-home-5-slot-after-done.png")
        let idleWithout = try bitmap(HomeSection(items: widgets(), controller: controller(editing: false)),
                                     width: width, height: height, name: "edit-home-5-slot-after-done.png")
        #expect(withSlot != without)
        #expect(idle == idleWithout)
    }

    @Test func homeShowsItsEditStateAndAStillOutlineUnderReduceMotion() throws {
        let height = HomeLayout.bodyHeight - 32 - 8 - 12
        let idle = try bitmap(HomeSection(items: widgets(), controller: controller(editing: false)),
                              width: 300, height: height, name: "edit-home-0-idle.png")
        let editing = controller(editing: true)
        let moving = try bitmap(HomeSection(items: widgets(), controller: editing, hovered: "b"),
                                width: 300, height: height, name: "edit-home-1-editing.png")
        let still = try bitmap(
            HomeSection(items: widgets(), controller: editing, hovered: "b").environment(\.editReduceMotion, true),
            width: 300, height: height, name: "edit-home-2-reduce-motion.png"
        )
        let stillAgain = try bitmap(
            HomeSection(items: widgets(), controller: editing, hovered: "b").environment(\.editReduceMotion, true),
            width: 300, height: height, name: "edit-home-2-reduce-motion.png"
        )
        #expect(moving != idle)
        #expect(still != idle)
        #expect(still == stillAgain)
    }
}

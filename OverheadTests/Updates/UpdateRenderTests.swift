import AppKit
import SwiftUI
import Testing
@testable import Overhead

/// Settings' Updates section and the panel's button as drawn, written as PNGs into
/// `OVERHEAD_RENDER_DIR` when set.
@MainActor
struct UpdateRenderTests {
    private func draw(_ view: some View, size: CGSize, name: String) throws -> Data {
        let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height).environment(\.colorScheme, .dark))
        host.frame = CGRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        let png = try #require(rep.representation(using: .png, properties: [:]))
        if let folder = ProcessInfo.processInfo.environment["OVERHEAD_RENDER_DIR"] {
            let dir = URL(fileURLWithPath: folder, isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try png.write(to: dir.appendingPathComponent(name))
        }
        return png
    }

    private static var keep: [AnyObject] = []

    /// An open panel whose only section is `width` wide.
    private func openPanel(width: CGFloat) -> PanelController {
        let screen = ScreenSnapshot(
            frame: CGRect(x: 0, y: 0, width: 1470, height: 956), safeAreaTop: 32,
            auxiliaryTopLeft: CGRect(x: 0, y: 924, width: 645.5, height: 32),
            auxiliaryTopRight: CGRect(x: 824.5, y: 924, width: 645.5, height: 32)
        )
        let monitor = EditMonitorSpy(), scheduler = SchedulerSpy()
        var now: TimeInterval = 0
        let controller = PanelController(
            panelHeight: 500, screens: { [screen] }, clock: { now }, mouseLocation: { CGPoint(x: 735, y: 940) },
            scheduler: scheduler, makePanel: { PanelSpy() }, editMonitor: monitor
        )
        Self.keep += [monitor, scheduler]
        controller.screensChanged()
        controller.setSections([ModuleSection(id: .home, title: "Home", symbol: "square.grid.2x2",
                                              size: CGSize(width: width, height: 160)) { AnyView(EmptyView()) }])
        controller.pointerMoved(to: CGPoint(x: 735, y: 16))
        now = 0.12
        scheduler.fire(until: now)
        return controller
    }

    private func section(_ updater: Updater) -> some View {
        Form { UpdatesSection(updater: updater, version: "1.2.0 (5)") }.formStyle(.grouped).background(SettingsLook.page)
    }

    @Test func theSectionDrawsEachState() async throws {
        let bench = Bench()
        bench.latest = .success(Bench.json("1.3.0", notes: "Updates from the panel\\nQuieter over full-screen video"))
        let size = CGSize(width: 560, height: 260)
        let updater = bench.updater()
        let idle = try draw(section(updater), size: size, name: "updates-0-idle.png")
        await updater.check()
        let available = try draw(section(updater), size: size, name: "updates-1-available.png")
        bench.prepareError = .signature
        await updater.install()
        let failed = try draw(section(updater), size: size, name: "updates-2-failed.png")
        #expect(Set([idle, available, failed]).count == 3)
    }

    @Test(arguments: [360.0, 600.0])
    func theButtonSitsBesideTheGear(width: Double) async throws {
        let bench = Bench()
        let updater = bench.updater()
        let controller = openPanel(width: width)
        controller.updater = updater
        let size = CGSize(width: 1470, height: 260)
        let without = try draw(NotchRootView(controller: controller).background(.gray), size: size, name: "updates-panel-\(Int(width))-none.png")
        await updater.check()
        let with = try draw(NotchRootView(controller: controller).background(.gray), size: size, name: "updates-panel-\(Int(width))-update.png")
        #expect(without != with)
        bench.prepareError = .checksum
        await updater.install()
        _ = try draw(NotchRootView(controller: controller).background(.gray), size: size, name: "updates-panel-\(Int(width))-failed.png")
    }
}

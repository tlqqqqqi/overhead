import CoreGraphics
import Foundation
import SwiftUI
import Testing
@testable import Overhead

/// The shell path the pocket's Convert picker opens through. With a notch it is
/// the usual hold; with no notch screen the panel opens on the main screen's top and leaves
/// again once released and closed.
@MainActor
struct PocketShellPathTests {
    @MainActor
    private final class World {
        var screens: [ScreenSnapshot]
        var now: TimeInterval = 0
        var mouse = CGPoint(x: 10, y: 10)
        var panels: [PanelSpy] = []
        let scheduler = SchedulerSpy()
        lazy var controller = PanelController(
            panelHeight: 500,
            screens: { [unowned self] in self.screens },
            clock: { [unowned self] in self.now },
            mouseLocation: { [unowned self] in self.mouse },
            scheduler: scheduler,
            makePanel: { [unowned self] in
                let panel = PanelSpy()
                self.panels.append(panel)
                return panel
            }
        )

        init(screens: [ScreenSnapshot]) {
            self.screens = screens
        }

        func advance(to t: TimeInterval) {
            while now < t {
                now = min(t, now + 0.1)
                scheduler.fire(until: now)
            }
        }
    }

    private static let air = ScreenSnapshot(
        frame: CGRect(x: 0, y: 0, width: 1470, height: 956),
        safeAreaTop: 32,
        auxiliaryTopLeft: CGRect(x: 0, y: 924, width: 645.5, height: 32),
        auxiliaryTopRight: CGRect(x: 824.5, y: 924, width: 645.5, height: 32)
    )

    /// The main screen (menu bar) first, as `NSScreen.screens` lists it.
    private static let studio = ScreenSnapshot(
        frame: CGRect(x: 0, y: 0, width: 2560, height: 1440), safeAreaTop: 0, auxiliaryTopLeft: nil, auxiliaryTopRight: nil
    )
    private static let side = ScreenSnapshot(
        frame: CGRect(x: -1920, y: -200, width: 1920, height: 1080), safeAreaTop: 0, auxiliaryTopLeft: nil,
        auxiliaryTopRight: nil
    )

    private func withShelf(_ world: World) {
        world.controller.setSections([SectionID.music, .shelf].map {
            ModuleSection(id: $0, title: $0.rawValue, symbol: "circle") { AnyView(EmptyView()) }
        })
    }

    @Test func withANotchItIsTheUsualHold() throws {
        let world = World(screens: [Self.air])
        world.controller.screensChanged()
        withShelf(world)
        world.controller.holdOpenAnywhere(true, showing: .shelf)
        #expect(world.controller.shell.state == .open)
        #expect(world.controller.selection.selected == .shelf)
        let panel = try #require(world.panels.last)
        #expect(panel.frames == [CGRect(x: 0, y: 456, width: 1470, height: 500)])

        world.controller.holdOpenAnywhere(false)
        world.advance(to: 5)
        #expect(world.controller.shell.state != .open)
        #expect(panel.isVisible, "the notch panel stays")
    }

    @Test func withNoNotchItOpensOnTheMainScreensTopAndLeavesAfterTheRelease() throws {
        let world = World(screens: [Self.studio, Self.side])
        world.controller.screensChanged()
        #expect(world.panels.isEmpty)
        withShelf(world)

        world.controller.holdOpenAnywhere(true, showing: .shelf)
        let panel = try #require(world.panels.last)
        #expect(panel.isVisible)
        #expect(panel.frames.last == CGRect(x: 0, y: 940, width: 2560, height: 500))
        let notch = try #require(world.controller.notchInPanel)
        #expect(abs(notch.midX - 1280) < 0.001)
        #expect(notch.minY == 0)
        #expect(world.controller.shell.state == .open)
        #expect(world.controller.selection.selected == .shelf)

        // Held: the pointer elsewhere does not close it.
        world.controller.recheckPointer()
        world.advance(to: 5)
        #expect(world.controller.shell.state == .open)

        world.controller.holdOpenAnywhere(false)
        world.advance(to: 10)
        #expect(world.controller.shell.state != .open)
        #expect(!panel.isVisible)
        #expect(world.controller.notchInPanel == nil)
    }

    @Test func withNoNotchAndNoScreenItDoesNothing() {
        let world = World(screens: [])
        world.controller.holdOpenAnywhere(true, showing: .shelf)
        #expect(world.panels.isEmpty)
    }
}

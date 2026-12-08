import CoreGraphics
import Foundation
import SwiftUI
import Testing
@testable import Overhead

private func volume(_ value: Double, muted: Bool = false) -> LevelItem {
    LevelItem(kind: .volume, value: value, muted: muted)
}

private func brightness(_ value: Double) -> LevelItem {
    LevelItem(kind: .brightness, value: value, muted: false)
}

private let alert = PeekItem(key: "alert.cpu", text: "CPU 95%")

private func machine() -> ShellMachine {
    ShellMachine(peekDuration: 2.5, queueCapacity: 3)
}

/// Fires the machine's timer if it is due at `t`.
private func settle(_ shell: inout ShellMachine, at t: TimeInterval) {
    while let pending = shell.pendingTimer, pending.deadline <= t + 1e-9 {
        shell.timerFired(id: pending.id, at: pending.deadline)
    }
}

/// The volume and brightness strip as a shell state.
struct ShellLevelTests {
    @Test func showLevelRaisesTheStrip() {
        var shell = machine()
        shell.showLevel(volume(0.44), at: 0)
        #expect(shell.state == .level(volume(0.44)))
    }

    @Test func repeatedLevelsUpdateInPlaceAndHide1_5sAfterTheLast() {
        var shell = machine()
        shell.showLevel(volume(0.44), at: 0)
        shell.showLevel(volume(0.50), at: 1.0)
        shell.showLevel(brightness(0.81), at: 2.0)
        #expect(shell.state == .level(brightness(0.81)))
        settle(&shell, at: 3.4)
        #expect(shell.state == .level(brightness(0.81)))
        settle(&shell, at: 3.5)
        #expect(shell.state == .closed)
    }

    @Test func aPeekArrivingDuringTheStripWaitsAndShowsAfter() {
        var shell = machine()
        shell.showLevel(volume(0.44), at: 0)
        shell.requestPeek(alert, at: 0.5)
        #expect(shell.state == .level(volume(0.44)))
        settle(&shell, at: 1.5)
        #expect(shell.state == .peek(alert))
        settle(&shell, at: 4.0)
        #expect(shell.state == .closed)
    }

    @Test func theStripTakesOverAShowingPeekWhichResumesAfter() {
        var shell = machine()
        shell.requestPeek(alert, at: 0)
        shell.showLevel(volume(0.44), at: 1.0)
        #expect(shell.state == .level(volume(0.44)))
        // The peek's own timer no longer ends anything.
        settle(&shell, at: 2.4)
        #expect(shell.state == .level(volume(0.44)))
        settle(&shell, at: 2.5)
        #expect(shell.state == .peek(alert))
        settle(&shell, at: 5.0)
        #expect(shell.state == .closed)
    }

    @Test func openingThePanelDropsTheStrip() {
        var shell = machine()
        shell.showLevel(volume(0.44), at: 0)
        shell.apply(.open, at: 0.5)
        #expect(shell.state == .open)
        settle(&shell, at: 10)
        #expect(shell.state == .open)
    }

    @Test func aLevelWhileOpenIsNotShownLater() {
        var shell = machine()
        shell.apply(.open, at: 0)
        shell.showLevel(volume(0.44), at: 0.5)
        #expect(shell.state == .open)
        shell.apply(.close, at: 1)
        #expect(shell.state == .closed)
    }

    @Test func theStripIsWiderThanTheNotchOnBothSidesAtTheNotchHeight() {
        let notch = CGRect(x: 645.5, y: 0, width: 179, height: 32)
        let metrics = ShellLook.metrics(for: .level(volume(0.44)), notch: notch)
        #expect(metrics.bodyFrame.height == notch.height)
        #expect(metrics.bodyFrame.midX == notch.midX)
        #expect(metrics.bodyFrame.minX < notch.minX - ShellLook.shoulderWidth)
        #expect(metrics.bodyFrame.maxX > notch.maxX + ShellLook.shoulderWidth)
    }

    @Test func hoveringTheStripsNotchPartOpensThePanel() {
        let notch = CGRect(x: 645.5, y: 0, width: 179, height: 32)
        let regions = ShellLook.regions(at: CGPoint(x: 735, y: 16), state: .level(volume(0.44)), notch: notch, pillWidth: 140)
        #expect(regions == [.trigger])
    }
}

/// The module boundary: `ModuleContext.showLevel` reaches the shell through the host.
@MainActor
struct ShellLevelContextTests {
    @MainActor
    private final class LevelModule: NotchModule {
        let id = "level.fake"
        var context: ModuleContext?
        func attach(_ context: ModuleContext) { self.context = context }
    }

    @Test func aModulesShowLevelRaisesTheStripAndItsTimerHidesIt() throws {
        var now: TimeInterval = 0
        let scheduler = SchedulerSpy()
        let air = ScreenSnapshot(
            frame: CGRect(x: 0, y: 0, width: 1470, height: 956), safeAreaTop: 32,
            auxiliaryTopLeft: CGRect(x: 0, y: 924, width: 645.5, height: 32),
            auxiliaryTopRight: CGRect(x: 824.5, y: 924, width: 645.5, height: 32)
        )
        let controller = PanelController(
            panelHeight: 500, screens: { [air] }, clock: { now },
            mouseLocation: { CGPoint(x: 10, y: 10) }, scheduler: scheduler, makePanel: { PanelSpy() }
        )
        controller.screensChanged()
        let module = LevelModule()
        let host = ModuleHost([module], controller: controller, clock: { now })
        let context = try #require(module.context)

        context.showLevel(volume(0.13))
        #expect(controller.shell.state == .level(volume(0.13)))
        now = 1.5
        scheduler.fire(until: now)
        #expect(controller.shell.state == .closed)
        withExtendedLifetime(host) {}
    }
}

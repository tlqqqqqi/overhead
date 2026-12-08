import CoreGraphics
import Foundation
import SwiftUI
import Testing
@testable import Overhead

/// Records what the controller does to its window.
@MainActor
final class PanelSpy: NotchPanelHosting {
    private(set) var frames: [CGRect] = []
    private(set) var orderFrontCalls = 0
    private(set) var orderOutCalls = 0
    private(set) var isVisible = false

    /// Mirrors `canBecomeKey`: taking the keyboard only works while it is true.
    var allowsKey = false
    private(set) var isKey = false
    private(set) var takeKeyboardCalls = 0
    private(set) var giveKeyboardBackCalls = 0
    var onResignKey: (() -> Void)?

    func place(frame: CGRect) { frames.append(frame) }
    func orderFront() { orderFrontCalls += 1; isVisible = true }
    func orderOut() { orderOutCalls += 1; isVisible = false }

    func takeKeyboard() {
        takeKeyboardCalls += 1
        if allowsKey { isKey = true }   // AppKit abandons makeKey while canBecomeKey is false
    }

    func giveKeyboardBack() {
        giveKeyboardBackCalls += 1
        resign()
    }

    /// Another app or window takes key, as a click outside the panel does.
    func loseKeyElsewhere() { resign() }

    private func resign() {
        guard isKey else { return }
        isKey = false
        onResignKey?()   // didResignKeyNotification, delivered synchronously
    }
}

/// A scheduler the test fires by hand.
@MainActor
final class SchedulerSpy: ShellScheduling {
    final class Entry: ShellCancellable {
        let deadline: TimeInterval
        let action: () -> Void
        private(set) var isCancelled = false
        init(deadline: TimeInterval, action: @escaping () -> Void) {
            self.deadline = deadline
            self.action = action
        }
        func cancel() { isCancelled = true }
    }

    private(set) var entries: [Entry] = []
    var live: [Entry] { entries.filter { !$0.isCancelled } }

    func schedule(at deadline: TimeInterval, _ action: @escaping () -> Void) -> ShellCancellable {
        let entry = Entry(deadline: deadline, action: action)
        entries.append(entry)
        return entry
    }

    /// Fires every live entry due by `t`, as the run loop would.
    func fire(until t: TimeInterval) {
        for entry in entries where !entry.isCancelled && entry.deadline <= t + 1e-9 {
            entry.cancel()
            entry.action()
        }
    }
}

private let air = ScreenSnapshot(
    frame: CGRect(x: 0, y: 0, width: 1470, height: 956),
    safeAreaTop: 32,
    auxiliaryTopLeft: CGRect(x: 0, y: 924, width: 645.5, height: 32),
    auxiliaryTopRight: CGRect(x: 824.5, y: 924, width: 645.5, height: 32)
)

private let external = ScreenSnapshot(
    frame: CGRect(x: -2560, y: 0, width: 2560, height: 1440),
    safeAreaTop: 0, auxiliaryTopLeft: nil, auxiliaryTopRight: nil
)

@MainActor
private final class Fixture {
    var screens: [ScreenSnapshot] = [air]
    var now: TimeInterval = 0
    /// The pointer in global AppKit coordinates, as NSEvent.mouseLocation reports it.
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

    func useFourSections() {
        controller.setSections([SectionID.music, .agents, .system, .timer].map {
            ModuleSection(id: $0, title: $0.rawValue, symbol: "circle") { AnyView(EmptyView()) }
        })
    }

    var panel: PanelSpy? { panels.last }

    func advance(to t: TimeInterval) {
        now = t
        scheduler.fire(until: t)
    }
}

@MainActor
struct PanelControllerTests {
    @Test func showsOnePanelAcrossTheTopOfTheNotchScreen() throws {
        let f = Fixture()
        f.controller.screensChanged()
        let panel = try #require(f.panel)
        #expect(f.panels.count == 1)
        #expect(panel.frames == [CGRect(x: 0, y: 456, width: 1470, height: 500)])
        #expect(panel.isVisible)
        #expect(f.controller.notchInPanel == CGRect(x: 645.5, y: 0, width: 179, height: 32))
    }

    @Test func noNotchScreenMeansNoPanel() {
        let f = Fixture()
        f.screens = [external]
        f.controller.screensChanged()
        #expect(f.panels.isEmpty)
        #expect(f.controller.notchInPanel == nil)
    }

    @Test func aMovedScreenRepositionsTheSamePanel() throws {
        let f = Fixture()
        f.controller.screensChanged()
        var moved = air
        moved.frame.origin = CGPoint(x: 2560, y: -300)
        moved.auxiliaryTopLeft?.origin = CGPoint(x: 2560, y: 624)
        moved.auxiliaryTopRight?.origin = CGPoint(x: 3384.5, y: 624)
        f.screens = [external, moved]
        f.controller.screensChanged()
        let panel = try #require(f.panel)
        #expect(f.panels.count == 1)
        #expect(panel.frames.last == CGRect(x: 2560, y: 156, width: 1470, height: 500))
    }

    @Test func repeatedNotificationsChangeNothing() throws {
        let f = Fixture()
        f.controller.screensChanged()
        f.controller.screensChanged()
        f.controller.screensChanged()
        let panel = try #require(f.panel)
        #expect(panel.frames.count == 1)
        #expect(panel.orderFrontCalls == 1)
        #expect(panel.orderOutCalls == 0)
    }

    @Test func showRepositionHideShowReusesThePanel() throws {
        let f = Fixture()
        f.controller.screensChanged()
        f.screens = []                    // lid closed, no notch screen
        f.controller.screensChanged()
        let panel = try #require(f.panel)
        #expect(!panel.isVisible)
        #expect(f.controller.notchInPanel == nil)
        f.screens = [air]                 // lid opened
        f.controller.screensChanged()
        #expect(f.panels.count == 1)
        #expect(panel.isVisible)
        #expect(panel.orderFrontCalls == 2)
    }

    @Test func hoverOpensThroughTheScheduledTimer() {
        let f = Fixture()
        f.controller.screensChanged()
        f.controller.pointer(in: [.trigger])
        #expect(f.controller.shell.state == .closed)
        f.advance(to: 0.12)
        #expect(f.controller.shell.state == .open)
        f.controller.pointer(in: [])
        f.advance(to: 0.72)
        #expect(f.controller.shell.state == .closed)
    }

    @Test func hidingCancelsAPendingHoverOpen() {
        let f = Fixture()
        f.controller.screensChanged()
        f.controller.pointer(in: [.trigger])
        #expect(f.scheduler.live.count == 1)
        f.screens = []
        f.controller.screensChanged()
        #expect(f.scheduler.live.isEmpty)
        f.screens = [air]
        f.controller.screensChanged()
        f.advance(to: 1.0)
        #expect(f.controller.shell.state == .closed)
    }

    @Test func hidingCancelsPeeksAndClosesTheShell() {
        let f = Fixture()
        f.controller.screensChanged()
        f.controller.requestPeek(PeekItem(key: "alert.cpu", text: "CPU 95%"))
        f.controller.requestPeek(PeekItem(key: "agent.done", text: "Claude finished"))
        #expect(f.controller.shell.state == .peek(PeekItem(key: "alert.cpu", text: "CPU 95%")))
        f.screens = []
        f.controller.screensChanged()
        #expect(f.scheduler.live.isEmpty)
        #expect(f.controller.shell.state == .closed)
        f.screens = [air]
        f.controller.screensChanged()
        f.advance(to: 10)
        #expect(f.controller.shell.state == .closed)
    }

    @Test func peeksAreIgnoredWhileHidden() {
        let f = Fixture()
        f.screens = []
        f.controller.screensChanged()
        f.controller.requestPeek(PeekItem(key: "alert.cpu", text: "CPU 95%"))
        #expect(f.controller.shell.state == .closed)
        #expect(f.scheduler.live.isEmpty)
    }

    /// a peek about an agent opens onto the Agents tab.
    @Test func openingFromAPeekShowsItsSection() {
        let f = Fixture()
        f.useFourSections()
        f.controller.screensChanged()
        f.controller.requestPeek(PeekItem(key: "agents.finished", text: "Claude finished", section: .agents))
        f.controller.pointerMoved(to: CGPoint(x: 735, y: 16))
        f.advance(to: 0.12)
        #expect(f.controller.shell.state == .open)
        #expect(f.controller.selection.selected == .agents)
    }

    @Test func aPeekWithoutASectionOpensOnTheFirst() {
        let f = Fixture()
        f.useFourSections()
        f.controller.screensChanged()
        f.controller.requestPeek(PeekItem(key: "alert.cpu", text: "CPU 95%"))
        f.controller.pointerMoved(to: CGPoint(x: 735, y: 16))
        f.advance(to: 0.12)
        #expect(f.controller.selection.selected == .music)
    }

    @Test func aPeekEndsThroughTheScheduledTimer() {
        let f = Fixture()
        f.controller.screensChanged()
        f.controller.requestPeek(PeekItem(key: "alert.cpu", text: "CPU 95%"))
        f.advance(to: 3.0)
        #expect(f.controller.shell.state == .closed)
    }

    // MARK: Pointer in panel coordinates

    @Test func pointerMovesAreTurnedIntoRegions() {
        let f = Fixture()
        f.controller.screensChanged()
        f.controller.pointerMoved(to: CGPoint(x: 735, y: 16))   // the notch centre
        f.advance(to: 0.12)
        #expect(f.controller.shell.state == .open)
    }

    @Test func leavingTheShapeRechecksAndStartsTheCloseGrace() {
        let f = Fixture()
        f.controller.screensChanged()
        f.controller.pointerMoved(to: CGPoint(x: 735, y: 16))
        f.advance(to: 0.12)
        f.controller.pointerMoved(to: nil)
        f.advance(to: 0.72)
        #expect(f.controller.shell.state == .closed)
    }

    @Test func aStillPointerIsRecheckedWhenTheShapeChanges() {
        let f = Fixture()
        f.controller.screensChanged()
        // A peek appears under the still pointer, which sits on the menu bar left of the notch.
        // Global (600, 940) is panel point (600, 16): inside the peek body, outside the notch.
        f.mouse = CGPoint(x: 600, y: 940)
        f.controller.requestPeek(PeekItem(key: "alert.cpu", text: "CPU 95%"))
        f.controller.recheckPointer()
        f.advance(to: 0.12)
        #expect(f.controller.shell.state == .open)
    }

    @Test func aStillPointerOutsideTheNewShapeChangesNothing() {
        let f = Fixture()
        f.controller.screensChanged()
        f.mouse = CGPoint(x: 100, y: 500)
        f.controller.requestPeek(PeekItem(key: "alert.cpu", text: "CPU 95%"))
        f.controller.recheckPointer()
        f.advance(to: 0.5)
        #expect(f.controller.shell.state == .peek(PeekItem(key: "alert.cpu", text: "CPU 95%")))
    }

    // MARK: Section selection follows the shell

    @Test func aClosedShellStartsOnTheFirstSectionAfterTheCloseAnimation() {
        let f = Fixture()
        f.useFourSections()
        f.controller.screensChanged()
        f.controller.pointerMoved(to: CGPoint(x: 735, y: 16))
        f.advance(to: 0.12)
        f.controller.select(.timer)
        f.controller.pointerMoved(to: nil)
        f.advance(to: 0.42)                       // closed by the hover grace
        #expect(f.controller.shell.state == .closed)
        #expect(f.controller.selection.selected == .timer)   // still showing while it shrinks
        f.advance(to: 0.42 + PanelController.closeAnimationTime)
        #expect(f.controller.selection.selected == .music)
    }

    @Test func reopeningBeforeTheCloseAnimationEndsStartsOnTheFirstSection() {
        let f = Fixture()
        f.useFourSections()
        f.controller.screensChanged()
        f.controller.pointerMoved(to: CGPoint(x: 735, y: 16))
        f.advance(to: 0.12)
        f.controller.select(.system)
        f.controller.pointerMoved(to: nil)
        f.advance(to: 0.42)
        f.controller.pointerMoved(to: CGPoint(x: 735, y: 16))
        f.advance(to: 0.54)
        #expect(f.controller.shell.state == .open)
        #expect(f.controller.selection.selected == .music)
    }
}

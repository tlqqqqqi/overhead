import CoreGraphics
import Foundation
import SwiftUI
import Testing
@testable import Overhead

private let air = ScreenSnapshot(
    frame: CGRect(x: 0, y: 0, width: 1470, height: 956),
    safeAreaTop: 32,
    auxiliaryTopLeft: CGRect(x: 0, y: 924, width: 645.5, height: 32),
    auxiliaryTopRight: CGRect(x: 824.5, y: 924, width: 645.5, height: 32)
)

@MainActor
private final class Fixture {
    var screens: [ScreenSnapshot] = [air]
    var now: TimeInterval = 0
    var mouse = CGPoint(x: 10, y: 10)
    var panels: [PanelSpy] = []
    let scheduler = SchedulerSpy()
    var ends: [KeyboardSessionEnd] = []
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

    var panel: PanelSpy { panels.last! }

    /// Shown, opened by hovering the notch, on the Calendar section.
    init() {
        controller.setSections([SectionID.music, .calendar, .timer].map {
            ModuleSection(id: $0, title: $0.rawValue, symbol: "circle") { AnyView(EmptyView()) }
        })
        controller.screensChanged()
        controller.pointerMoved(to: CGPoint(x: 735, y: 16))
        advance(by: 0.12)
        controller.select(.calendar)
    }

    func advance(by dt: TimeInterval) {
        now += dt
        scheduler.fire(until: now)
    }

    func begin() -> KeyboardSession? {
        controller.beginKeyboardSession { [unowned self] in self.ends.append($0) }
    }

    /// The pointer leaves every shape and the close grace runs out.
    func pointerLeavesAndWaits() {
        controller.pointerMoved(to: nil)
        advance(by: 1.0)
    }
}

@MainActor
struct KeyboardSessionReentryTests {
    @Test func aReplacedSessionSwitchingTabsLeavesThePanelNotKey() {
        let f = Fixture()
        var firstEnds: [KeyboardSessionEnd] = []
        let first = f.controller.beginKeyboardSession { [unowned f] reason in
            firstEnds.append(reason)
            f.controller.select(.timer)
        }
        #expect(first != nil)
        let second = f.begin()
        #expect(firstEnds == [.replaced])
        #expect(f.ends == [.sectionChanged])
        #expect(second == nil || second?.isActive == false)
        #expect(f.panel.allowsKey == false)
        #expect(f.panel.isKey == false)
        f.pointerLeavesAndWaits()
        #expect(f.controller.shell.state == .closed)
    }

    @Test func noSessionStartsWhileThePanelIsBeingHidden() {
        let f = Fixture()
        var nestedTried = false
        var nested: KeyboardSession?
        let first = f.controller.beginKeyboardSession { [unowned f] reason in
            f.ends.append(reason)
            nestedTried = true
            nested = f.begin()
        }
        #expect(first != nil)
        f.screens = []
        f.controller.screensChanged()
        #expect(f.ends == [.panelHidden])
        #expect(nestedTried)
        #expect(nested == nil)
        #expect(f.panel.allowsKey == false)
        #expect(f.panel.isKey == false)
    }
}

@MainActor
struct KeyboardSessionTests {
    @Test func withoutASessionThePanelNeverMayBecomeKey() {
        let f = Fixture()
        f.controller.select(.timer)
        f.pointerLeavesAndWaits()
        #expect(f.panel.allowsKey == false)
        #expect(f.panel.takeKeyboardCalls == 0)
        #expect(f.panel.isKey == false)
    }

    @Test func aSessionMakesThePanelKeyAndHoldsItOpen() throws {
        let f = Fixture()
        let session = try #require(f.begin())
        #expect(session.isActive)
        #expect(f.panel.allowsKey)
        #expect(f.panel.isKey)
        f.pointerLeavesAndWaits()
        #expect(f.controller.shell.state == .open)
        #expect(f.ends.isEmpty)
    }

    @Test func theModuleEndingItGivesTheKeyboardBackAndReleasesTheHold() throws {
        let f = Fixture()
        let session = try #require(f.begin())
        f.controller.pointerMoved(to: nil)
        session.end()
        #expect(f.ends == [.ended])
        #expect(session.isActive == false)
        #expect(f.panel.giveKeyboardBackCalls == 1)
        #expect(f.panel.isKey == false)
        #expect(f.panel.allowsKey == false)
        f.advance(by: 1.0)
        #expect(f.controller.shell.state == .closed)
    }

    @Test func endingTwiceTellsTheModuleOnce() throws {
        let f = Fixture()
        let session = try #require(f.begin())
        session.end()
        session.end()
        #expect(f.ends == [.ended])
        #expect(f.panel.giveKeyboardBackCalls == 1)
    }

    @Test func anotherTabEndsIt() throws {
        let f = Fixture()
        let session = try #require(f.begin())
        f.controller.select(.calendar)          // the same tab again changes nothing
        #expect(f.ends.isEmpty)
        f.controller.select(.timer)
        #expect(f.ends == [.sectionChanged])
        #expect(session.isActive == false)
        #expect(f.panel.isKey == false)
        #expect(f.panel.allowsKey == false)
    }

    @Test func theSectionVanishingEndsIt() throws {
        let f = Fixture()
        _ = try #require(f.begin())
        f.controller.setSections([SectionID.music, .timer].map {
            ModuleSection(id: $0, title: $0.rawValue, symbol: "circle") { AnyView(EmptyView()) }
        })
        #expect(f.ends == [.sectionChanged])
        #expect(f.panel.allowsKey == false)
    }

    @Test func anotherAppTakingKeyEndsItWithoutResigningAgain() throws {
        let f = Fixture()
        let session = try #require(f.begin())
        f.panel.loseKeyElsewhere()
        #expect(f.ends == [.resignedKey])
        #expect(session.isActive == false)
        #expect(f.panel.giveKeyboardBackCalls == 0)
        #expect(f.panel.allowsKey == false)
        f.pointerLeavesAndWaits()
        #expect(f.controller.shell.state == .closed)
    }

    @Test func losingTheNotchScreenEndsIt() throws {
        let f = Fixture()
        let session = try #require(f.begin())
        f.screens = []
        f.controller.screensChanged()
        #expect(f.ends == [.panelHidden])
        #expect(session.isActive == false)
        #expect(f.panel.isKey == false)
        #expect(f.panel.allowsKey == false)
        #expect(f.panel.isVisible == false)
    }

    @Test func releasingTheDragHoldKeepsTheKeyboardHold() throws {
        let f = Fixture()
        _ = try #require(f.begin())
        f.controller.holdOpen(true)
        f.controller.holdOpen(false)
        f.pointerLeavesAndWaits()
        #expect(f.controller.shell.state == .open)
        #expect(f.ends.isEmpty)
    }

    @Test func endingTheSessionKeepsTheDragHold() throws {
        let f = Fixture()
        let session = try #require(f.begin())
        f.controller.holdOpen(true)
        session.end()
        f.pointerLeavesAndWaits()
        #expect(f.controller.shell.state == .open)
        f.controller.holdOpen(false)
        f.advance(by: 1.0)
        #expect(f.controller.shell.state == .closed)
    }

    @Test func aSecondRequestReplacesTheFirstAndKeepsTheKeyboard() throws {
        let f = Fixture()
        var firstEnds: [KeyboardSessionEnd] = []
        let first = try #require(f.controller.beginKeyboardSession { firstEnds.append($0) })
        let second = try #require(f.begin())
        #expect(firstEnds == [.replaced])
        #expect(first.isActive == false)
        #expect(second.isActive)
        #expect(f.panel.isKey)
        #expect(f.panel.allowsKey)
        #expect(f.panel.giveKeyboardBackCalls == 0)
        first.end()                              // a stale token does nothing
        #expect(second.isActive)
        #expect(f.ends.isEmpty)
        f.pointerLeavesAndWaits()
        #expect(f.controller.shell.state == .open)
    }

    @Test func aClosedPanelRefusesASession() {
        let f = Fixture()
        f.pointerLeavesAndWaits()
        #expect(f.controller.shell.state == .closed)
        #expect(f.begin() == nil)
        #expect(f.panel.allowsKey == false)
        #expect(f.panel.takeKeyboardCalls == 0)
    }
}

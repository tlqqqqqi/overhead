import AppKit
import CoreGraphics
import Testing
@testable import Overhead

/// A 13-inch Air at the default scaled resolution, as NSScreen reports it (synthetic copy).
private let air = ScreenSnapshot(
    frame: CGRect(x: 0, y: 0, width: 1470, height: 956),
    safeAreaTop: 32,
    auxiliaryTopLeft: CGRect(x: 0, y: 924, width: 645.5, height: 32),
    auxiliaryTopRight: CGRect(x: 824.5, y: 924, width: 645.5, height: 32)
)

private let plainDisplay = ScreenSnapshot(
    frame: CGRect(x: 1470, y: 0, width: 2560, height: 1440),
    safeAreaTop: 0,
    auxiliaryTopLeft: nil,
    auxiliaryTopRight: nil
)

struct NotchGeometryTests {
    @Test func theAirNotchIs179By32CentredAtTheTop() throws {
        let notch = try #require(NotchGeometry.notchRect(on: air))
        #expect(notch == CGRect(x: 645.5, y: 924, width: 179, height: 32))
        #expect(notch.midX == air.frame.midX)
        #expect(notch.maxY == air.frame.maxY)
    }

    @Test func fractionalEdgesAreKeptNotRounded() throws {
        let notch = try #require(NotchGeometry.notchRect(on: air))
        #expect(notch.minX == 645.5)
        #expect(notch.maxX == 824.5)
    }

    @Test func aNotchedScreenAtANonZeroGlobalOrigin() throws {
        // The built-in screen sits to the right of and below a main external display.
        let shifted = ScreenSnapshot(
            frame: CGRect(x: 2560, y: -300, width: 1470, height: 956),
            safeAreaTop: 32,
            auxiliaryTopLeft: CGRect(x: 2560, y: 624, width: 645.5, height: 32),
            auxiliaryTopRight: CGRect(x: 3384.5, y: 624, width: 645.5, height: 32)
        )
        let notch = try #require(NotchGeometry.notchRect(on: shifted))
        #expect(notch == CGRect(x: 3205.5, y: 624, width: 179, height: 32))
    }

    @Test func aScreenWithoutANotchHasNone() {
        #expect(NotchGeometry.notchRect(on: plainDisplay) == nil)
    }

    @Test func missingAuxiliaryAreasMeanNoNotch() {
        var screen = air
        screen.auxiliaryTopRight = nil
        #expect(NotchGeometry.notchRect(on: screen) == nil)
    }

    @Test(arguments: [
        // The areas overlap: no gap for a camera.
        (CGRect(x: 0, y: 924, width: 800, height: 32), CGRect(x: 700, y: 924, width: 770, height: 32)),
        // The left area does not start at the screen's left edge.
        (CGRect(x: 100, y: 924, width: 545.5, height: 32), CGRect(x: 824.5, y: 924, width: 645.5, height: 32)),
        // The right area does not end at the screen's right edge.
        (CGRect(x: 0, y: 924, width: 645.5, height: 32), CGRect(x: 824.5, y: 924, width: 500, height: 32)),
        // The areas are not at the top of the screen.
        (CGRect(x: 0, y: 0, width: 645.5, height: 32), CGRect(x: 824.5, y: 0, width: 645.5, height: 32)),
    ])
    func inconsistentAuxiliaryAreasMeanNoNotch(left: CGRect, right: CGRect) {
        var screen = air
        screen.auxiliaryTopLeft = left
        screen.auxiliaryTopRight = right
        #expect(NotchGeometry.notchRect(on: screen) == nil)
    }

    @Test func aZeroSafeAreaTopMeansNoNotchEvenWithAreas() {
        var screen = air
        screen.safeAreaTop = 0
        #expect(NotchGeometry.notchRect(on: screen) == nil)
    }

    @Test func theNotchScreenIsPickedFromSeveral() throws {
        let found = try #require(NotchGeometry.notchScreen(in: [plainDisplay, air]))
        #expect(found.screen == air)
        #expect(found.notch.width == 179)
    }

    @Test func noEligibleScreenGivesNil() {
        #expect(NotchGeometry.notchScreen(in: [plainDisplay]) == nil)
        #expect(NotchGeometry.notchScreen(in: []) == nil)
    }

    @Test func thePanelSpansTheScreenWidthFromTheTop() {
        let panel = NotchGeometry.panelFrame(on: air, height: 500)
        #expect(panel == CGRect(x: 0, y: 456, width: 1470, height: 500))
    }

    @Test func globalPointsConvertToPanelLocalTopLeftCoordinates() {
        let panel = CGRect(x: 2560, y: 124, width: 1470, height: 500)
        // The panel's top-left corner.
        #expect(NotchGeometry.local(CGPoint(x: 2560, y: 624), in: panel) == CGPoint(x: 0, y: 0))
        // Just inside its bottom-right corner.
        #expect(NotchGeometry.local(CGPoint(x: 4029.5, y: 124.5), in: panel) == CGPoint(x: 1469.5, y: 499.5))
    }

    @Test func theNotchConvertsToALocalRectAtTheTopCentre() throws {
        let notch = try #require(NotchGeometry.notchRect(on: air))
        let panel = NotchGeometry.panelFrame(on: air, height: 500)
        #expect(NotchGeometry.local(notch, in: panel) == CGRect(x: 645.5, y: 0, width: 179, height: 32))
    }

    /// The contract with the real NSScreen: every screen that reports a top inset with both
    /// auxiliary areas (a notched built-in display) yields a notch exactly as tall as the inset.
    @Test @MainActor func everyRealNotchedScreenYieldsANotch() {
        for screen in NSScreen.screens {
            let snapshot = ScreenSnapshot(screen)
            guard snapshot.safeAreaTop > 0,
                  snapshot.auxiliaryTopLeft != nil,
                  snapshot.auxiliaryTopRight != nil
            else { continue }
            let notch = NotchGeometry.notchRect(on: snapshot)
            #expect(notch?.height == snapshot.safeAreaTop, "\(screen.localizedName)")
            #expect(notch.map { $0.width > 0 } == true)
        }
    }
}

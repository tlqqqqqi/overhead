import CoreGraphics
import Testing
@testable import Overhead

/// Where a shake puts the pocket. The hold area lands under the pointer, the
/// window stays inside the visible frame of the pointer's screen, and no button or tile is ever
/// under the pointer (the drag is released right there).
struct PocketPlacementTests {
    /// A MacBook Air's visible frame: the menu bar taken off the top, no Dock.
    private static let main = CGRect(x: 0, y: 0, width: 1470, height: 924)
    /// An external display left of and below the main one.
    private static let leftBelow = CGRect(x: -1920, y: -1080, width: 1920, height: 1055)

    /// The pointer in the window's own coordinates (origin top-left, y down), as `PocketLayout`
    /// describes the parts.
    private func local(_ pointer: CGPoint, in frame: CGRect) -> CGPoint {
        CGPoint(x: pointer.x - frame.minX, y: frame.maxY - pointer.y)
    }

    private func check(_ pointer: CGPoint, on visible: CGRect, holdUnderPointer: Bool,
                       sourceLocation: SourceLocation = #_sourceLocation) {
        let placement = PocketLayout.place(pointer: pointer, visibleFrame: visible)
        let frame = placement.frame
        #expect(frame.size == PocketLayout.size, sourceLocation: sourceLocation)
        #expect(visible.contains(frame), "\(frame) outside \(visible)", sourceLocation: sourceLocation)
        let point = local(pointer, in: frame)
        let parts = PocketLayout.parts(placement.arrangement)
        for control in parts.controls {
            #expect(!control.contains(point), "\(point) on \(control) in \(placement.arrangement)",
                    sourceLocation: sourceLocation)
        }
        if holdUnderPointer {
            #expect(parts.holdArea.contains(point), "\(point) not in \(parts.holdArea) (\(placement.arrangement))",
                    sourceLocation: sourceLocation)
        }
    }

    @Test func inTheMiddleTheHoldAreaIsCentredUnderThePointer() {
        let pointer = CGPoint(x: 700, y: 500)
        let placement = PocketLayout.place(pointer: pointer, visibleFrame: Self.main)
        #expect(placement.arrangement == .standard)
        let hold = PocketLayout.parts(.standard).holdArea
        let point = local(pointer, in: placement.frame)
        #expect(abs(point.x - hold.midX) < 0.001)
        #expect(abs(point.y - hold.midY) < 0.001)
    }

    @Test(arguments: [
        (CGFloat(20), CGFloat(20)), (1450, 20), (20, 904), (1450, 904),
    ])
    func nearEachCornerTheHoldAreaIsStillUnderThePointer(x: CGFloat, y: CGFloat) {
        check(CGPoint(x: x, y: y), on: Self.main, holdUnderPointer: true)
    }

    @Test(arguments: [
        (CGFloat(0), CGFloat(0)), (1469.5, 0), (0, 923.5), (1469.5, 923.5),
        (15, 3), (1455, 3), (15, 921), (1455, 921),
    ])
    func rightInEachCornerNoButtonOrTileIsUnderThePointer(x: CGFloat, y: CGFloat) {
        check(CGPoint(x: x, y: y), on: Self.main, holdUnderPointer: false)
    }

    @Test func onADisplayWithANegativeOriginItStaysOnThatDisplay() {
        check(CGPoint(x: -960, y: -540), on: Self.leftBelow, holdUnderPointer: true)
        let placement = PocketLayout.place(pointer: CGPoint(x: -960, y: -540), visibleFrame: Self.leftBelow)
        #expect(placement.frame.minX < 0 && placement.frame.minY < 0)
    }

    @Test(arguments: [
        (CGFloat(-1900), CGFloat(-1060)), (-20, -1060), (-1900, -45), (-20, -45),
    ])
    func atTheCornersOfANegativeOriginDisplay(x: CGFloat, y: CGFloat) {
        check(CGPoint(x: x, y: y), on: Self.leftBelow, holdUnderPointer: true)
    }

    @Test func aClampAtTheBottomMovesTheHoldAreaBelowTheTiles() {
        let placement = PocketLayout.place(pointer: CGPoint(x: 700, y: 15), visibleFrame: Self.main)
        #expect(placement.arrangement == .holdBelow)
        #expect(placement.frame.minY == 0)
    }

    @Test func aClampAtTheTopMovesTheHoldAreaAboveTheButtons() {
        let placement = PocketLayout.place(pointer: CGPoint(x: 30, y: 910), visibleFrame: Self.main)
        #expect(placement.arrangement == .holdAbove)
        #expect(placement.frame.maxY == Self.main.maxY)
    }

    @Test func aPointerOutsideTheVisibleFrameStillGetsAFrameInsideIt() {
        // Over the menu bar: the visible frame ends below it.
        let placement = PocketLayout.place(pointer: CGPoint(x: 700, y: 950), visibleFrame: Self.main)
        #expect(Self.main.contains(placement.frame))
    }

    @Test func everyArrangementKeepsItsPartsInsideTheWindowAndApart() {
        let bounds = CGRect(origin: .zero, size: PocketLayout.size)
        for arrangement in PocketLayout.Arrangement.allCases {
            let parts = PocketLayout.parts(arrangement)
            for part in parts.controls + [parts.holdArea] {
                #expect(bounds.contains(part), "\(arrangement): \(part)")
            }
            for control in parts.controls {
                #expect(!control.intersects(parts.holdArea), "\(arrangement): \(control)")
            }
        }
    }
}

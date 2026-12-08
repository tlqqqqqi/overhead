import CoreGraphics
import Foundation
import Testing
@testable import Overhead

private let notch = CGRect(x: 645.5, y: 0, width: 179, height: 32)

struct ShellLookTests {
    // MARK: Shape metrics

    @Test func theIdleShapeIsExactlyTheHardwareNotch() {
        let m = ShellLook.metrics(for: .closed, notch: notch)
        #expect(m.bodyFrame == notch)
        #expect(m.bottomRadius == 11)
        #expect(m.earRadius == 0)
    }

    @Test func theOpenBodyIsCentredOnTheNotchAtTheTop() {
        let m = ShellLook.metrics(for: .open, notch: notch)
        #expect(m.bodyFrame.size == CGSize(width: 600, height: 200))
        #expect(m.bodyFrame.midX == notch.midX)
        #expect(m.bodyFrame.minY == 0)
        #expect(m.bottomRadius == 32)
        #expect(m.earRadius > 0)
    }

    @Test func aPeekIsWiderAndTallerThanTheNotch() {
        let m = ShellLook.metrics(for: .peek(PeekItem(key: "a", text: "b")), notch: notch)
        #expect(m.bodyFrame.width > notch.width)
        #expect(m.bodyFrame.width <= 360)
        #expect(m.bodyFrame.height == notch.height + 44)
        #expect(m.bodyFrame.midX == notch.midX)
    }

    @Test func thePillSitsEightPointsUnderTheOpenBody() {
        let body = ShellLook.metrics(for: .open, notch: notch).bodyFrame
        let pill = ShellLook.pillFrame(under: body, width: 140)
        #expect(pill.minY == body.maxY + 8)
        #expect(pill.height == 36)
        #expect(pill.midX == body.midX)
    }

    @Test func theLargestBodyPillAndOvershootFitThePanel() {
        for preset in MotionPreset.all {
            let extent = ShellLook.largestExtent(openSpring: preset.shapeOpen, notchHeight: notch.height)
            #expect(extent <= ShellLook.panelHeight, "\(preset.name): \(extent)")
        }
    }

    // MARK: Motion

    /// Like NotchNook, only opening and resizing bounce, and only slightly -
    /// the full 0.62 bounce felt wrong; closing and content never bounce.
    @Test func onlyOpeningAndResizingBounceAndOnlySlightly() {
        for preset in MotionPreset.all where preset != .bouncy {
            #expect(preset.shapeClose.overshoot == 0, "\(preset.name)")
            #expect(preset.content.overshoot == 0, "\(preset.name)")
            for spring in [preset.shapeOpen, preset.shapeChange] {
                #expect(spring.overshoot <= 0.03, "\(preset.name)")
            }
        }
        #expect(MotionPreset.lively.shapeOpen.overshoot > 0)
        #expect(MotionPreset.lively.shapeChange.overshoot > 0)
    }

    /// Bouncy: NotchNook's full bounce, opt-in in Settings. Closing and
    /// content still never bounce.
    @Test func bouncyBouncesFullyOnOpenOnly() {
        #expect(MotionPreset.bouncy.shapeOpen.overshoot > 0.05)
        #expect(MotionPreset.bouncy.shapeClose.overshoot == 0)
        #expect(MotionPreset.bouncy.content.overshoot == 0)
        #expect(MotionPreset.all.map(\.id) == ["lively", "calm", "snappy", "bouncy"])
        #expect(MotionPreset.preset(id: "bouncy") == .bouncy)
    }

    @Test func theDefaultPresetIsLively() {
        #expect(MotionPreset.default.name == "Lively")
    }

    // MARK: Hover regions

    @Test func closedTheNotchIsTheTrigger() {
        let point = CGPoint(x: notch.midX, y: 16)
        #expect(ShellLook.regions(at: point, state: .closed, notch: notch, pillWidth: 140) == [.trigger])
    }

    @Test func closedTheMenuBarBesideTheNotchIsNothing() {
        let point = CGPoint(x: notch.minX - 20, y: 16)
        #expect(ShellLook.regions(at: point, state: .closed, notch: notch, pillWidth: 140).isEmpty)
    }

    @Test func aPeekIsATrigger() {
        let state = ShellMachine.State.peek(PeekItem(key: "a", text: "b"))
        let body = ShellLook.metrics(for: state, notch: notch).bodyFrame
        let point = CGPoint(x: body.minX + 30, y: body.maxY - 4)
        #expect(ShellLook.regions(at: point, state: state, notch: notch, pillWidth: 140) == [.trigger])
    }

    @Test func openTheBodyAndPillKeepItOpenAndTheGapDoesNot() {
        let body = ShellLook.metrics(for: .open, notch: notch).bodyFrame
        let pill = ShellLook.pillFrame(under: body, width: 140)
        let inBody = CGPoint(x: body.minX + 40, y: body.midY)
        let inGap = CGPoint(x: body.midX, y: body.maxY + 4)
        let inPill = CGPoint(x: pill.midX, y: pill.midY)
        #expect(ShellLook.regions(at: inBody, state: .open, notch: notch, pillWidth: 140) == [.keepOpen])
        #expect(ShellLook.regions(at: inGap, state: .open, notch: notch, pillWidth: 140).isEmpty)
        #expect(ShellLook.regions(at: inPill, state: .open, notch: notch, pillWidth: 140) == [.keepOpen])
    }
}

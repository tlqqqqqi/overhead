import CoreGraphics
import Foundation
import Testing
@testable import Overhead

/// Edit mode's state machine: idle, armed on a press, editing after the long press,
/// dragging an item, back to editing after each drop, and idle again on every end path.
struct EditSessionTests {
    private let music = EditSession.Item.tab(.music)
    private let timer = EditSession.Item.tab(.timer)
    private let p = CGPoint(x: 50, y: 10)

    @Test func startsIdle() {
        let s = EditSession()
        #expect(s.state == .idle)
        #expect(!s.isEditing)
        #expect(s.longPressDeadline == nil)
    }

    @Test func aPressArmsAndAQuickReleaseIsAClick() {
        var s = EditSession()
        s.pressDown(on: music, index: 1, at: p, time: 10)
        #expect(s.state == .armed)
        #expect(s.longPressDeadline == 10 + EditSession.longPressDuration)
        do { let r = s.release(); #expect(r == .click(music)) }
        #expect(s.state == .idle)
    }

    @Test func holdingPastTheLongPressStartsEditingAndItsReleaseIsConsumed() {
        var s = EditSession()
        s.pressDown(on: music, index: 1, at: p, time: 10)
        do { let r = s.longPressElapsed(at: 10.3); #expect(!r) }
        #expect(s.state == .armed)
        do { let r = s.longPressElapsed(at: 10.5); #expect(r) }
        #expect(s.state == .editing)
        #expect(s.isEditing)
        do { let r = s.release(); #expect(r == .consumed) }
        #expect(s.state == .editing)
        // The next release is an ordinary click again.
        s.pressDown(on: timer, index: 2, at: p, time: 12)
        do { let r = s.release(); #expect(r == .click(timer)) }
    }

    @Test func movementPastTheThresholdBeforeTheLongPressCancelsArming() {
        var s = EditSession()
        s.pressDown(on: music, index: 1, at: p, time: 10)
        s.pointerMoved(to: CGPoint(x: p.x + EditSession.moveThreshold - 1, y: p.y))
        #expect(s.state == .armed)
        s.pointerMoved(to: CGPoint(x: p.x + EditSession.moveThreshold + 1, y: p.y))
        #expect(s.state == .idle)
        do { let r = s.longPressElapsed(at: 11); #expect(!r) }
        #expect(s.state == .idle)
        do { let r = s.release(); #expect(r == .none) }
    }

    @Test func aStaleLongPressAfterAReleaseDoesNothing() {
        var s = EditSession()
        s.pressDown(on: music, index: 1, at: p, time: 10)
        _ = s.release()
        do { let r = s.longPressElapsed(at: 11); #expect(!r) }
        #expect(s.state == .idle)
    }

    @Test func aDragWhileEditingMovesTheItemAndDropsBackToEditing() {
        var s = EditSession()
        s.begin()
        s.pressDown(on: music, index: 1, at: p, time: 20)
        #expect(s.state == .editing)
        s.pointerMoved(to: CGPoint(x: p.x + 20, y: p.y))
        #expect(s.state == .dragging(item: music, index: 1))
        s.dragMoved(to: 3)
        #expect(s.state == .dragging(item: music, index: 3))
        do { let r = s.release(); #expect(r == .dropped(music, from: 1, to: 3)) }
        #expect(s.state == .editing)
    }

    @Test func severalDropsInARow() {
        var s = EditSession()
        s.begin()
        for (from, to) in [(1, 2), (2, 1), (3, 1)] {
            s.pressDown(on: timer, index: from, at: p, time: 0)
            s.pointerMoved(to: CGPoint(x: p.x + 30, y: p.y))
            s.dragMoved(to: to)
            do { let r = s.release(); #expect(r == .dropped(timer, from: from, to: to)) }
            #expect(s.state == .editing)
        }
    }

    @Test func aPinnedItemNeverDrags() {
        var s = EditSession()
        s.begin()
        s.pressDown(on: .tab(.home), index: nil, at: p, time: 0)
        s.pointerMoved(to: CGPoint(x: p.x + 40, y: p.y))
        #expect(s.state == .editing)
        do { let r = s.release(); #expect(r == .none) }
    }

    @Test func aClickWhileEditingIsAClick() {
        var s = EditSession()
        s.begin()
        s.pressDown(on: music, index: 1, at: p, time: 0)
        do { let r = s.release(); #expect(r == .click(music)) }
        #expect(s.state == .editing)
    }

    @Test(arguments: [EditSession.EndReason.done, .escape, .outsideClick, .panelClosed, .appResigned, .screenGone])
    func everyEndPathReturnsToIdle(_ reason: EditSession.EndReason) {
        var editing = EditSession()
        editing.begin()
        editing.end(reason)
        #expect(editing.state == .idle)

        var dragging = EditSession()
        dragging.begin()
        dragging.pressDown(on: music, index: 1, at: p, time: 0)
        dragging.pointerMoved(to: CGPoint(x: 200, y: 10))
        dragging.end(reason)
        #expect(dragging.state == .idle)
        do { let r = dragging.release(); #expect(r == .none) }

        var armed = EditSession()
        armed.pressDown(on: music, index: 1, at: p, time: 0)
        armed.end(reason)
        #expect(armed.state == .idle)
        do { let r = armed.longPressElapsed(at: 5); #expect(!r) }
    }

    @Test func theDropIndexFollowsTheMidpoints() {
        let mids: [CGFloat] = [20, 60, 100, 140]
        #expect(EditSession.targetIndex(for: 0, midpoints: mids, first: 1) == 1)
        #expect(EditSession.targetIndex(for: 70, midpoints: mids, first: 1) == 1)
        #expect(EditSession.targetIndex(for: 101, midpoints: mids, first: 1) == 2)
        #expect(EditSession.targetIndex(for: 500, midpoints: mids, first: 1) == 3)
        #expect(EditSession.targetIndex(for: 10, midpoints: mids, first: 0) == 0)
    }

    @Test func movingAnItemKeepsTheOthersInOrder() {
        #expect(EditSession.moving(["a", "b", "c", "d"], from: 0, to: 2) == ["b", "c", "a", "d"])
        #expect(EditSession.moving(["a", "b", "c", "d"], from: 3, to: 1) == ["a", "d", "b", "c"])
        #expect(EditSession.moving(["a", "b"], from: 5, to: 0) == ["a", "b"])
    }

    @Test func theWobbleSwingsUnlessMotionIsReduced() {
        let a = EditWobble.angle(at: 0, phase: 0, reduceMotion: false)
        let b = EditWobble.angle(at: EditWobble.period / 4, phase: 0, reduceMotion: false)
        #expect(abs(b - a) > 1)
        #expect(abs(b) <= EditWobble.amplitude + 1e-9)
        #expect(EditWobble.angle(at: EditWobble.period / 4, phase: 0, reduceMotion: true) == 0)
        // Neighbours swing against each other.
        let other = EditWobble.angle(at: EditWobble.period / 4, phase: 1, reduceMotion: false)
        #expect(abs(other + b) < 1e-9)
    }
}

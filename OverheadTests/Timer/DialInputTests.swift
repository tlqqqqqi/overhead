import CoreGraphics
import Testing
@testable import Overhead

struct DialInputTests {
    private func input() -> DialInput { DialInput(dial: MinutesDial(pointsPerMinute: 10)) }

    @Test func aSwipeFollowsTheFingersAndCommitsSnappedOnEnd() {
        var input = input()
        #expect(input.handle(.began, value: 10) == .preview(minutes: 10, offset: 0))
        #expect(input.handle(.moved(-14), value: 10) == .preview(minutes: 11, offset: -14))
        #expect(input.handle(.moved(-12), value: 10) == .preview(minutes: 13, offset: -26))
        #expect(input.handle(.ended, value: 10) == .commit(13))
        #expect(input.handle(.moved(-50), value: 13) == .none)
    }

    @Test func aSwipeRightRemovesMinutesAndStaysInBounds() {
        var input = input()
        _ = input.handle(.began, value: 3)
        _ = input.handle(.moved(400), value: 3)
        #expect(input.handle(.ended, value: 3) == .commit(1))
    }

    @Test func aMouseWheelNotchMovesOneMinute() {
        var input = input()
        #expect(input.handle(.discrete(-1), value: 10) == .commit(11))
        #expect(input.handle(.discrete(2), value: 10) == .commit(8))
    }

    @Test func anEndWithoutABeginningDoesNothing() {
        var input = input()
        #expect(input.handle(.ended, value: 10) == .none)
    }

    // MARK: Real trackpad delivery

    @Test func aVerticalTwoFingerSwipeMovesTheRulerLikeAHorizontalOne() {
        // The common two-finger swipe is up/down: deltaX is 0, the movement is in deltaY.
        #expect(DialInput.rulerDelta(dx: 0, dy: -6) == -6)
        #expect(DialInput.rulerDelta(dx: -4, dy: 1) == -4)
        #expect(DialInput.rulerDelta(dx: 0, dy: 0) == 0)
    }

    @Test func smallPhaselessPreciseDeltasAddUpInsteadOfRoundingAway() {
        // Precise deltas without a phase arrive as fractions of a minute; each one alone rounds to 0.
        var input = input()
        var value = 10
        for _ in 0..<7 {
            if case .commit(let minutes) = input.handle(.discrete(-0.3), value: value) { value = minutes }
        }
        // 7 x 0.3 = 2.1 minutes: two whole minutes, the 0.1 kept for the next event.
        #expect(value == 12)
    }

    @Test func aWholeWheelNotchLeavesNoRemainder() {
        var input = input()
        #expect(input.handle(.discrete(-1), value: 10) == .commit(11))
        #expect(input.handle(.discrete(-0.4), value: 11) == .commit(11))
    }
}

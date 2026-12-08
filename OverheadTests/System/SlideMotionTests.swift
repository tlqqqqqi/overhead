import Foundation
import Testing
@testable import Overhead

/// the detail graphs vanished between samples. The slide ran as a SwiftUI
/// animation of the offset, and the graph was drawn only at its start. The offset now comes
/// from the time since the point arrived, read on each frame.
struct SlideMotionTests {
    @Test func aNewPointStartsOneSlotRightAndSlidesHomeLinearly() {
        #expect(SlideMotion.shift(elapsed: 0, interval: 2) == 1)
        #expect(SlideMotion.shift(elapsed: 0.5, interval: 2) == 0.75)
        #expect(SlideMotion.shift(elapsed: 2, interval: 2) == 0)
        #expect(SlideMotion.shift(elapsed: 5, interval: 2) == 0)
    }

    @Test func oddInputsStayInRange() {
        #expect(SlideMotion.shift(elapsed: -1, interval: 2) == 1)
        #expect(SlideMotion.shift(elapsed: 1, interval: 0) == 0)
    }
}

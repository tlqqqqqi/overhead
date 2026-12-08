import CoreGraphics
import Testing
@testable import Overhead

struct MinutesDialTests {
    private let dial = MinutesDial(pointsPerMinute: 10)

    @Test func draggingLeftAddsMinutesAndRightRemovesThem() {
        #expect(dial.minutes(from: 10, dragged: -30) == 13)
        #expect(dial.minutes(from: 10, dragged: 30) == 7)
    }

    @Test func snapsToTheNearestWholeMinute() {
        #expect(dial.minutes(from: 10, dragged: -14) == 11)
        #expect(dial.minutes(from: 10, dragged: -16) == 12)
    }

    @Test func staysInsideOneToOneHundredTwenty() {
        #expect(dial.minutes(from: 3, dragged: 500) == 1)
        #expect(dial.minutes(from: 118, dragged: -500) == 120)
    }

    @Test func tickOffsetCentresTheValue() {
        #expect(dial.offset(of: 25, value: 25) == 0)
        #expect(dial.offset(of: 27, value: 25) == 20)
        #expect(dial.offset(of: 27, value: 25, dragged: -20) == 0)
    }

    @Test func labelsEveryFiveMinutes() {
        #expect(MinutesDial.isLabeled(5))
        #expect(MinutesDial.isLabeled(120))
        #expect(!MinutesDial.isLabeled(7))
        #expect(MinutesDial.isLabeled(1) == false)
    }
}

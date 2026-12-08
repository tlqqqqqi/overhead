import Foundation
import Testing
@testable import Overhead

struct AlarmPatternTests {
    private let pattern = AlarmPattern(group: 3, spacing: 0.35, cycle: 2.5, limit: 120)

    @Test func ringsAGroupOfThreeAtTheStart() {
        #expect(pattern.beats(after: -1, upTo: 0) == 1)
        #expect(pattern.beats(after: 0, upTo: 0.34) == 0)
        #expect(pattern.beats(after: 0, upTo: 0.7) == 2)
    }

    @Test func pausesThenRepeats() {
        #expect(pattern.beats(after: 0.7, upTo: 2.49) == 0)
        #expect(pattern.beats(after: 2.49, upTo: 2.5) == 1)
        #expect(pattern.beats(after: -1, upTo: 5) == 7)
    }

    @Test func aLateTickPlaysOneBeatNotABurst() {
        #expect(pattern.playsBeat(after: 0.7, upTo: 30))
        #expect(!pattern.playsBeat(after: 0.71, upTo: 2.49))
    }

    @Test func goesQuietAtTheLimit() {
        #expect(pattern.beats(after: 119, upTo: 200) == pattern.beats(after: 119, upTo: 120))
        #expect(pattern.isOver(at: 120))
        #expect(!pattern.isOver(at: 119.9))
    }
}

import CoreGraphics
import Testing
@testable import Overhead

/// One reusable ring for every value with a fixed range.
struct RingValueTests {
    @Test func aValueMapsToItsShareOfTheRange() {
        #expect(RingValue(0.25, in: 0...1).fraction == 0.25)
        #expect(RingValue(60, in: 20...100).fraction == 0.5)
    }

    @Test func valuesOutsideTheRangeAreClampedSoTheRingNeverOverdraws() {
        #expect(RingValue(1.4, in: 0...1).fraction == 1)
        #expect(RingValue(-3, in: 0...1).fraction == 0)
        #expect(RingValue(10, in: 20...100).fraction == 0)
    }

    @Test func aDegenerateRangeOrNaNDrawsAnEmptyRing() {
        #expect(RingValue(5, in: 5...5).fraction == 0)
        #expect(RingValue(.nan, in: 0...1).fraction == 0)
    }

    @Test func temperaturesUseOneFixedScale() {
        #expect(RingValue(celsius: 20).fraction == 0)
        #expect(RingValue(celsius: 110).fraction == 1)
        #expect(RingValue(celsius: 60).fraction == RingValue(60, in: RingValue.temperatureRange).fraction)
    }

    @Test func theStrokeIsThreePointsOnSmallRingsAndGrowsWithLargeOnes() {
        #expect(RingStyle.lineWidth(diameter: 22) == 3)
        #expect(RingStyle.lineWidth(diameter: 40) == 3)
        #expect(RingStyle.lineWidth(diameter: 90) > 3)
        #expect(RingStyle.lineWidth(diameter: 90) <= 8)
    }
}

struct CoreRingTests {
    @Test func oneRingPerCoreEfficiencyFirstInTheirOwnShade() {
        let cores = [
            CoreUsage(kind: .performance, load: CoreLoad(user: 0.6, system: 0.2)),
            CoreUsage(kind: .efficiency, load: CoreLoad(user: 0.1, system: 0)),
            CoreUsage(kind: .performance, load: CoreLoad(user: 0.3, system: 0)),
        ]
        let rings = CoreRings.rings(cores)
        #expect(rings.map(\.kind) == [.efficiency, .performance, .performance])
        #expect(abs(rings[1].value.fraction - 0.8) < 0.000_1)
        #expect(rings[0].color == SystemHues.efficiencyCores)
        #expect(rings[1].color == SystemHues.performanceCores)
    }

    @Test func aBusyCoreKeepsItsShadeTheRingShowsTheLoad() {
        let rings = CoreRings.rings([CoreUsage(kind: .performance, load: CoreLoad(user: 0.95, system: 0))])
        #expect(rings[0].color == SystemHues.performanceCores)
        #expect(rings[0].value.fraction == 0.95)
    }
}

import CoreGraphics
import Testing
@testable import Overhead

/// The Battery history as iStat draws it: charge bars coloured by charging state, and a strip of
/// segments under them for the spans the Mac was charging.
struct ChargeGeometryTests {
    private let size = CGSize(width: 100, height: 50)

    @Test func aBucketCountsAsChargingWhenMostOfItsSamplesWere() {
        #expect(ChargeGeometry.isCharging(1))
        #expect(ChargeGeometry.isCharging(0.5))
        #expect(!ChargeGeometry.isCharging(0.4))
        #expect(!ChargeGeometry.isCharging(nil))
    }

    @Test func chargeBarsSplitByStateAndKeepTheirSlots() {
        let bars = ChargeGeometry.bars(
            charge: [0.5, 0.5, nil, 0.5], charging: [0, 1, 1, 1], capacity: 10, size: size, gap: 1
        )
        #expect(bars.discharging.map(\.minX) == [0])
        #expect(bars.charging.count == 2)
        #expect(abs(bars.charging[0].minX - 10) < 0.001)
        #expect(abs(bars.charging[1].minX - 30) < 0.001)
        #expect(abs(bars.charging[0].height - 25) < 0.001)
    }

    @Test func aChargingListShorterThanTheChargeAlignsAtTheNewestEnd() {
        let bars = ChargeGeometry.bars(charge: [0.5, 0.5], charging: [1], capacity: 10, size: size, gap: 1)
        #expect(bars.discharging.map(\.minX) == [0])
        #expect(abs((bars.charging.first?.minX ?? -1) - 10) < 0.001)
    }

    @Test func consecutiveChargingColumnsMakeOneSegment() {
        let strip = CGSize(width: 100, height: 6)
        let segments = ChargeGeometry.segments([nil, 1, 1, 0, 1, nil, 0, 0, 0, 0], capacity: 10, size: strip, gap: 1)
        #expect(segments.count == 2)
        #expect(abs(segments[0].minX - 10) < 0.001)
        #expect(abs(segments[0].width - 19) < 0.001)
        #expect(abs(segments[1].minX - 40) < 0.001)
        #expect(abs(segments[1].width - 9) < 0.001)
        #expect(segments.allSatisfy { $0.minY == 0 && $0.height == 6 })
    }

    @Test func onlyTheNewestCapacityColumnsCount() {
        let segments = ChargeGeometry.segments([1, 1, 0, 1], capacity: 2, size: CGSize(width: 100, height: 6), gap: 0)
        #expect(segments.count == 1)
        #expect(abs(segments[0].minX - 50) < 0.001)
    }

    @Test func aBoltOnlyFitsOnALongSegment() {
        #expect(ChargeGeometry.showsBolt(CGRect(x: 0, y: 0, width: 30, height: 8)))
        #expect(!ChargeGeometry.showsBolt(CGRect(x: 0, y: 0, width: 10, height: 8)))
    }
}

/// the charging strip sat mid-graph while the charging bars were at the right
/// end - the charging history is younger than the charge history and was laid out on its own.
struct ChargeStripAlignmentTests {
    @Test func theStripLinesUpWithTheChargingBars() throws {
        let size = CGSize(width: 240, height: 100)
        let charge = [Double?](repeating: 0.6, count: 120)
        let charging: [Double?] = [0, 0, 1, 1, 1]
        let bars = ChargeGeometry.bars(charge: charge, charging: charging, capacity: 120, size: size, gap: 0)
        let segments = ChargeGeometry.segments(charging, alignedTo: charge.count, capacity: 120, size: CGSize(width: 240, height: 8), gap: 0)
        let segment = try #require(segments.first)
        #expect(segments.count == 1)
        #expect(segment.minX == bars.charging.first?.minX)
        #expect(segment.maxX == bars.charging.last?.maxX)
    }
}

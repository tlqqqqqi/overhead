import CoreGraphics
import Foundation
import Testing
@testable import Overhead

struct MonotoneCurveTests {
    /// Every Bezier control point stays within its segment's endpoints: no overshoot, so a
    /// speed curve never dips below zero or above the peak it passes through.
    @Test func controlPointsNeverOvershootTheirSegment() {
        let points = [CGPoint(x: 0, y: 50), CGPoint(x: 10, y: 0), CGPoint(x: 20, y: 0), CGPoint(x: 30, y: 80),
                      CGPoint(x: 40, y: 79), CGPoint(x: 50, y: 100), CGPoint(x: 60, y: 10)]
        let segments = MonotoneCurve.segments(points)
        #expect(segments.count == points.count - 1)
        for (index, segment) in segments.enumerated() {
            let a = points[index], b = points[index + 1]
            #expect(segment.end == b)
            for control in [segment.control1, segment.control2] {
                #expect(control.y >= min(a.y, b.y) - 1e-9 && control.y <= max(a.y, b.y) + 1e-9)
                #expect(control.x >= a.x && control.x <= b.x)
            }
        }
    }

    @Test func aFlatRunStaysFlat() {
        let segments = MonotoneCurve.segments([CGPoint(x: 0, y: 5), CGPoint(x: 1, y: 5), CGPoint(x: 2, y: 5)])
        #expect(segments.allSatisfy { $0.control1.y == 5 && $0.control2.y == 5 })
        #expect(MonotoneCurve.segments([CGPoint(x: 0, y: 1)]).isEmpty)
    }
}

struct SpeedGraphGeometryTests {
    static let size = CGSize(width: 240, height: 100)

    static func history(_ values: [(TimeInterval, Double, Double)]) -> VPNSpeedHistory {
        var history = VPNSpeedHistory()
        for (time, down, up) in values { history.record(VPNSpeed(down: down, up: up), at: time) }
        return history
    }

    @Test func theScaleRoundsThePeakUpToARoundStep() {
        #expect(SpeedGraphGeometry.scaleMax(peak: 2_400_000) == 4_000_000)
        #expect(SpeedGraphGeometry.scaleMax(peak: 5_000_000) == 6_000_000)
        #expect(SpeedGraphGeometry.scaleMax(peak: 8_500_000) == 10_000_000)
        #expect(SpeedGraphGeometry.scaleMax(peak: 900) == 1_000)
        #expect(SpeedGraphGeometry.scaleMax(peak: 1_000) == 2_000)
        #expect(SpeedGraphGeometry.scaleMax(peak: 15_000) == 20_000)
        // Idle or empty: a small floor, never zero.
        #expect(SpeedGraphGeometry.scaleMax(peak: nil) == 1_000)
        #expect(SpeedGraphGeometry.scaleMax(peak: 0) == 1_000)
    }

    @Test func pointsSpanTheWindowWithNowAtTheRightEdge() throws {
        let history = Self.history([(380, 0, 0), (500, 1_000, 500)])
        let lines = SpeedGraphGeometry.lines(history, now: 500, size: Self.size, maxValue: 1_000, value: \.down)
        // 120 s apart: two one-point lines, at the left and right edges.
        #expect(lines.count == 2)
        #expect(lines.first?.first == CGPoint(x: 0, y: 100))
        #expect(lines.last?.last == CGPoint(x: 240, y: 0))
    }

    @Test func aGapSplitsTheLine() {
        let history = Self.history([(400, 1, 1), (401, 1, 1), (402, 1, 1), (410, 1, 1), (411, 1, 1)])
        let lines = SpeedGraphGeometry.lines(history, now: 411, size: Self.size, maxValue: 10, value: \.up)
        #expect(lines.map(\.count) == [3, 2])
    }

    @Test func fourGridlinesAndValuesClampedInside() {
        #expect(SpeedGraphGeometry.gridValues(maxValue: 2_000_000) == [500_000, 1_000_000, 1_500_000, 2_000_000])
        #expect(SpeedGraphGeometry.y(of: 500, maxValue: 1_000, height: 100) == 50)
        #expect(SpeedGraphGeometry.y(of: 5_000, maxValue: 1_000, height: 100) == 0)
    }
}

@MainActor
struct VPNGraphPresentationTests {
    @Test func theCardNamesPeakCurrentSessionAndAverages() async throws {
        let rig = VPNModuleRig()
        rig.module.visibilityChanged(.full)
        let since = VPNRenderStates.since
        for (step, bytes) in [(0, 0), (1, 1_000), (2, 4_000), (3, 6_000)] {
            _ = step
            await rig.set(VPNFixture.incy.id, VPNFixture.connected(since: since),
                          traffic: (1_200_000_000 + UInt64(bytes), 376_000_000 + UInt64(bytes / 10)))
            await rig.poll()
        }
        let card = VPNGraphCard.Model(rig.module)
        #expect(card.peak == "peak 3.0 KB/s")
        #expect(card.upload == "200 B/s")
        #expect(card.download == "2.0 KB/s")
        #expect(card.sent == "376 MB")
        #expect(card.received == "1.2 GB")
        #expect(card.averageUp == "200 B/s")
        #expect(card.averageDown == "2.0 KB/s")
        #expect(card.history.samples.count == 3)
    }

    @Test func sentAndReceivedAreTheMacsOverallTotalsVPNOnOrOff() async {
        let rig = VPNModuleRig()
        rig.module.visibilityChanged(.full)
        rig.traffic.set(en0: (1_000, 1_000), utun4: (1_000, 1_000))
        await rig.poll()
        rig.traffic.set(en0: (5_000_001_000, 250_001_000), utun4: (1_000, 1_000))
        await rig.sampleTraffic()
        let card = VPNGraphCard.Model(rig.module)
        #expect(card.sent == "250 MB")
        #expect(card.received == "5.0 GB")
    }

    @Test func offShowsTheMacsTrafficWithoutTheVPNFigures() async {
        let rig = await VPNRenderStates.off(.full)
        let card = VPNGraphCard.Model(rig.module)
        #expect(card.peak == nil)
        #expect(card.sent != nil)  // the Mac's totals show with the VPN off too
        #expect(card.tunnel == nil)
        #expect(card.status == "VPN off")
        #expect(card.subtitle == "VPN off")
    }
}

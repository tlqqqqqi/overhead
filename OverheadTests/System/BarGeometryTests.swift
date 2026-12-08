import CoreGraphics
import Testing
@testable import Overhead

/// History as bars: stacked components (CPU user under system) and mirrored pairs (upload up,
/// download down from a centre line). Geometry only; the views draw these rectangles.
struct StackedBarGeometryTests {
    private let size = CGSize(width: 100, height: 50)

    @Test func componentsStackFromTheBaselineFirstComponentLowest() {
        let bars = BarGeometry.stacked([[0.2, 0.4]], maxValue: 1, capacity: 10, size: size, gap: 1)
        #expect(bars.count == 1)
        let user = bars[0][0]
        let system = bars[0][1]
        #expect(user.maxY == 50)
        #expect(abs(user.height - 10) < 0.001)
        #expect(system.maxY == user.minY)
        #expect(abs(system.height - 20) < 0.001)
    }

    @Test func barsFillFromTheLeftOneSlotEachWithAGap() {
        let bars = BarGeometry.stacked([[0.5], [0.5]], maxValue: 1, capacity: 10, size: size, gap: 1)
        #expect(bars.count == 2)
        #expect(bars[0][0].minX == 0)
        #expect(abs(bars[0][0].width - 9) < 0.001)
        #expect(abs(bars[1][0].minX - 10) < 0.001)
    }

    @Test func aStackTallerThanTheScaleIsCutAtTheTop() {
        let bars = BarGeometry.stacked([[0.8, 0.6]], maxValue: 1, capacity: 10, size: size, gap: 1)
        #expect(bars[0][0].minY >= 0)
        #expect(bars[0][1].minY == 0)
        #expect(abs(bars[0][0].height + bars[0][1].height - 50) < 0.001)
    }

    @Test func aMissingBucketLeavesItsSlotEmpty() {
        let bars = BarGeometry.stacked([[0.5], nil, [0.5]], maxValue: 1, capacity: 3, size: CGSize(width: 30, height: 10), gap: 0)
        #expect(bars.count == 2)
        #expect(bars[0][0].minX == 0)
        #expect(bars[1][0].minX == 20)
    }

    @Test func moreValuesThanSlotsKeepTheNewest() {
        let columns: [[Double]?] = (0..<12).map { [Double($0) / 12] }
        let bars = BarGeometry.stacked(columns, maxValue: 1, capacity: 10, size: size, gap: 0)
        #expect(bars.count == 10)
        #expect(bars[0][0].minX == 0)
        #expect(abs(bars[9][0].height - 50 * 11 / 12) < 0.001)
    }
}

struct MirroredGeometryTests {
    private let size = CGSize(width: 40, height: 40)

    @Test func upGrowsAboveTheCentreLineAndDownBelowIt() {
        let graph = BarGeometry.mirrored(up: [10], down: [20], capacity: 4, size: size, gap: 0)
        #expect(graph.centre == 20)
        #expect(graph.up[0].maxY == 20)
        #expect(graph.down[0].minY == 20)
        #expect(abs(graph.up[0].height - 10) < 0.001)
        #expect(abs(graph.down[0].height - 20) < 0.001)
    }

    @Test func bothHalvesShareOnePeakSoTheyCompare() {
        let graph = BarGeometry.mirrored(up: [5, 1], down: [2, 10], capacity: 4, size: size, gap: 0)
        #expect(graph.scale == 10)
        #expect(graph.upPeak == 5)
        #expect(graph.downPeak == 10)
        #expect(abs(graph.up[0].height - 10) < 0.001)
    }

    @Test func silenceDrawsNoBarsAndNoNaN() {
        let graph = BarGeometry.mirrored(up: [0, 0], down: [0, nil], capacity: 4, size: size, gap: 0)
        #expect(graph.up.allSatisfy { $0.height == 0 && !$0.minY.isNaN })
        #expect(graph.down.count <= 2)
        #expect(graph.upPeak == 0)
    }

    @Test func barsFillFromTheLeftLikeTheOtherGraphs() {
        let graph = BarGeometry.mirrored(up: [1], down: [1], capacity: 4, size: size, gap: 0)
        #expect(graph.up[0].minX == 0)
        #expect(graph.down[0].maxX == 10)
    }
}

struct GraphDataTests {
    @Test func stackedColumnsPairComponentsByTimeFromTheNewestEnd() {
        let data = GraphData(
            series: [.cpuUser: [0.1, 0.2, 0.3], .cpuSystem: [0.05, nil]],
            counts: nil, capacity: 10, title: ""
        )
        #expect(data.stacked([.cpuUser, .cpuSystem]) == [[0.2, 0.05], nil])
    }

    @Test func theLiveWindowCarriesTheSnapshotsCountsSoItSlides() {
        var snapshot = StatsSnapshot()
        snapshot.history = [.cpu: [0.5]]
        snapshot.historyCounts = [.cpu: 7]
        let data = GraphData.live(snapshot)
        #expect(data.values(.cpu) == [0.5])
        #expect(data.count(.cpu) == 7)
        #expect(data.count(.gpu) == 0)
    }
}

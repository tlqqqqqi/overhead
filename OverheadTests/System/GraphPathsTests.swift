import CoreGraphics
import Testing
@testable import Overhead

struct GraphPathsTests {
    private let points = [CGPoint(x: 10, y: 5), CGPoint(x: 20, y: 15), CGPoint(x: 30, y: 2)]

    @Test func theLineRunsThroughEveryPointInOrder() {
        #expect(GraphPaths.lineVertices(points) == points)
    }

    @Test func theFillDropsToTheBaselineUnderTheFirstAndLastPoint() {
        let fill = GraphPaths.fillVertices(points, baseline: 40)
        #expect(fill == [CGPoint(x: 10, y: 40)] + points + [CGPoint(x: 30, y: 40)])
    }

    @Test func fewerThanTwoPointsDrawNothing() {
        #expect(GraphPaths.lineVertices([CGPoint(x: 1, y: 1)]).isEmpty)
        #expect(GraphPaths.fillVertices([CGPoint(x: 1, y: 1)], baseline: 10).isEmpty)
        #expect(GraphPaths.fillVertices([], baseline: 10).isEmpty)
    }

    @Test func theFillPathIsClosedAndSpansFromTheHighestPointToTheBaseline() {
        let path = GraphPaths.fill(points, baseline: 40)
        let box = path.boundingRect
        #expect(box.minY == 2)
        #expect(box.maxY == 40)
        #expect(box.minX == 10)
        #expect(box.maxX == 30)
        var closes = false
        path.forEach { if case .closeSubpath = $0 { closes = true } }
        #expect(closes)
    }
}

/// "after a while shadows under the charts disappear". The fill must survive a
/// long-running window (many times the capacity pushed through the ring) and must not fade out
/// when the line sits low, as an idle CPU's does.
struct LongRunningFillTests {
    private let capacity = 120
    private let size = CGSize(width: 76, height: 60)

    private func ring(_ pushes: Int, _ value: (Int) -> Double) -> RingBuffer {
        var ring = RingBuffer(capacity: capacity)
        for index in 0..<pushes { ring.append(value(index)) }
        return ring
    }

    @Test func aFullWindowAfterTenTimesItsCapacityStillFillsEdgeToEdgeDownToTheBaseline() {
        let ring = ring(capacity * 10) { 0.3 + 0.2 * sin(Double($0) / 7) }
        #expect(ring.values.count == capacity)
        #expect(ring.appended == capacity * 10)
        let points = GraphGeometry.points(ring.values, maxValue: 1, capacity: capacity, size: size)
        #expect(points.allSatisfy { $0.x.isFinite && $0.y.isFinite })
        let box = GraphPaths.fill(points, baseline: size.height).boundingRect
        #expect(abs(box.minX) < 0.001)
        #expect(abs(box.maxX - size.width) < 0.001)
        #expect(abs(box.maxY - size.height) < 0.001)
    }

    @Test func theGradientStartsAtTheLinesPeakAndEndsAtTheBaseline() {
        // An idle CPU: 4 to 8%, the line in the bottom tenth of the graph.
        let values = ring(capacity * 10) { 0.04 + 0.04 * Double($0 % 3) / 2 }.values
        let points = GraphGeometry.points(values, maxValue: 1, capacity: capacity, size: size)
        let gradient = GraphGeometry.fillGradient(points, height: size.height)
        let peak = points.map(\.y).min() ?? 0
        #expect(abs(gradient.start.y - peak / size.height) < 0.001)
        #expect(gradient.end.y == 1)
    }

    @Test func aFlatLineAtTheBaselineStillHasAGradientOfSomeHeight() {
        let points = GraphGeometry.points(Array(repeating: 0, count: capacity), maxValue: 1, capacity: capacity, size: size)
        let gradient = GraphGeometry.fillGradient(points, height: size.height)
        #expect(gradient.start.y < gradient.end.y)
        #expect(gradient.start.y.isFinite)
        #expect(GraphGeometry.fillGradient([], height: 0).start.y.isFinite)
    }

    /// the Temperature tile drew a spike out of the card and filled only part
    /// of its area - a NaN sample slipped past the clamp (min/max do not catch NaN).
    @Test func aNonFiniteSampleIsLeftOutOfTheGraph() {
        let points = GraphGeometry.points([40, .nan, 42, .infinity, 41], maxValue: 100, capacity: 5, size: CGSize(width: 40, height: 10))
        #expect(points.count == 3)
        #expect(points.allSatisfy { $0.x.isFinite && $0.y.isFinite && (0...10).contains($0.y) })
        #expect(points.map(\.x) == [0, 20, 40])
    }

    @Test func onlyPlausibleTemperaturesAreRecorded() {
        #expect(StatsSampler.isPlausibleCelsius(51))
        #expect(!StatsSampler.isPlausibleCelsius(.nan))
        #expect(!StatsSampler.isPlausibleCelsius(.infinity))
        #expect(!StatsSampler.isPlausibleCelsius(-5))
        #expect(!StatsSampler.isPlausibleCelsius(400))
    }
}

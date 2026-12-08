import CoreGraphics
import SwiftUI
import Testing
@testable import Overhead

/// Space in the System tab: the body the shell gives the section, the overview grid, the
/// tile's graph, the detail columns and the zoom anchor of the tile-to-detail transition.
struct SystemBodyTests {
    @Test func theContentAreaIsTheSectionLessTheShellsPaddingAndCameraStrip() {
        let content = SystemBody.content(section: CGSize(width: 640, height: 320))
        #expect(content == CGSize(width: 608, height: 268))
    }

    @Test func theModulesSectionUsesTheSizeTheLayoutIsPlannedFor() {
        #expect(SystemBody.section.width >= 360 && SystemBody.section.width <= 1040)
        #expect(SystemBody.section.height >= 140 && SystemBody.section.height <= 380)
    }
}

struct TileGridLayoutTests {
    private let size = CGSize(width: 608, height: 268)

    @Test func sevenTilesFillTwoRowsOfFourAndThreeWithNoEmptyCell() {
        let frames = TileGridLayout.frames(count: 7, in: size, spacing: 8)
        #expect(frames.count == 7)
        let top = frames.prefix(4)
        let bottom = frames.suffix(3)
        #expect(top.allSatisfy { $0.minY == 0 })
        #expect(bottom.allSatisfy { abs($0.maxY - 268) < 0.001 })
        // Each row spans the full width.
        #expect(top.first?.minX == 0 && abs((top.last?.maxX ?? 0) - 608) < 0.001)
        #expect(bottom.first?.minX == 0 && abs((bottom.last?.maxX ?? 0) - 608) < 0.001)
        // The three lower tiles are wider, so the row has no gap.
        #expect(abs(top.first!.width - 146) < 0.001)
        #expect(abs(bottom.first!.width - (608 - 16) / 3) < 0.001)
    }

    @Test func rowsShareTheHeightWithOneGap() {
        let frames = TileGridLayout.frames(count: 7, in: size, spacing: 8)
        #expect(abs(frames[0].height - 130) < 0.001)
        #expect(abs(frames[4].minY - 138) < 0.001)
    }

    @Test func sixTilesMakeTwoEvenRows() {
        let frames = TileGridLayout.frames(count: 6, in: size, spacing: 8)
        #expect(frames.prefix(3).allSatisfy { $0.minY == 0 })
        #expect(frames.suffix(3).allSatisfy { $0.minY > 0 })
    }

    @Test func noTileOverlapsAnotherOrLeavesTheBody() {
        for count in 1...8 {
            let frames = TileGridLayout.frames(count: count, in: size, spacing: 8)
            #expect(frames.count == count)
            for (i, a) in frames.enumerated() {
                #expect(a.minX >= -0.001 && a.maxX <= 608.001 && a.minY >= -0.001 && a.maxY <= 268.001)
                for b in frames[(i + 1)...] { #expect(!a.insetBy(dx: 0.01, dy: 0.01).intersects(b)) }
            }
        }
    }

    @Test func noTilesNoFrames() {
        #expect(TileGridLayout.frames(count: 0, in: size, spacing: 8).isEmpty)
    }
}

struct MetricTileLayoutTests {
    @Test func theGraphSpansTheTilesFullWidthAndRunsToItsBottom() {
        let layout = MetricTileLayout(size: CGSize(width: 146, height: 130))
        #expect(layout.graph.minX == 0)
        #expect(layout.graph.width == 146)
        #expect(layout.graph.maxY == 130)
    }

    @Test func theGraphTakesAtLeastHalfTheTile() {
        let layout = MetricTileLayout(size: CGSize(width: 146, height: 130))
        #expect(layout.graph.height >= 65)
    }

    @Test func theTextSitsAboveTheGraph() {
        let layout = MetricTileLayout(size: CGSize(width: 146, height: 130))
        #expect(layout.header.maxY <= layout.secondary.minY)
        #expect(layout.secondary.maxY <= layout.graph.minY)
        #expect(layout.header.minX == MetricTileLayout.padding)
        #expect(layout.header.width == 146 - 2 * MetricTileLayout.padding)
    }

    @Test func aShortTileKeepsItsTextAndShrinksTheGraph() {
        let layout = MetricTileLayout(size: CGSize(width: 146, height: 50))
        #expect(layout.header.height == MetricTileLayout.headerHeight)
        #expect(layout.graph.height >= 0)
    }
}

struct DetailLayoutTests {
    private let size = CGSize(width: 608, height: 268)

    @Test func theBodyIsEverythingUnderTheHeader() {
        let layout = DetailLayout(size: size)
        #expect(layout.header == CGRect(x: 0, y: 0, width: 608, height: DetailLayout.headerHeight))
        #expect(layout.body.minY == DetailLayout.headerHeight + DetailLayout.gap)
        #expect(layout.body.maxY == 268)
        #expect(layout.body.width == 608)
    }

    @Test func twoColumnsSplitTheBodyWidthWithOneGap() {
        let layout = DetailLayout(size: size)
        let (leading, trailing) = layout.columns(leadingShare: 0.5)
        #expect(leading.minX == 0)
        #expect(abs(trailing.maxX - 608) < 0.001)
        #expect(abs(trailing.minX - leading.maxX - DetailLayout.columnGap) < 0.001)
        #expect(leading.height == layout.body.height && trailing.height == layout.body.height)
    }
}

struct ZoomAnchorTests {
    @Test func theAnchorIsTheTilesCentreAsAShareOfTheBody() {
        let anchor = ZoomAnchor.point(of: CGRect(x: 0, y: 0, width: 100, height: 50), in: CGSize(width: 400, height: 200))
        #expect(abs(anchor.x - 0.125) < 0.0001)
        #expect(abs(anchor.y - 0.125) < 0.0001)
    }

    @Test func noFrameZoomsFromTheCentre() {
        #expect(ZoomAnchor.point(of: nil, in: CGSize(width: 400, height: 200)) == .center)
        #expect(ZoomAnchor.point(of: .zero, in: .zero) == .center)
    }
}

/// The overview and Home sparklines: history right-aligned in `capacity` slots,
/// so a new point enters at the right edge and the line grows leftwards.
struct SparklineGeometryTests {
    @Test func aPartlyFilledSparklineSitsAgainstTheRightEdge() {
        let points = GraphGeometry.points([0.1, 0.2, 0.3, 0.4], maxValue: 1, capacity: 120, size: CGSize(width: 119, height: 10))
        #expect(points.count == 4)
        #expect(abs(points[0].x - 116) < 0.001)
        #expect(abs((points.last?.x ?? 0) - 119) < 0.001)
        #expect(abs(points[1].x - points[0].x - 1) < 0.001)
    }

    @Test func aFullSparklineSpansTheWidthOneSlotPerSample() {
        let values = (0..<120).map { Double($0) / 120 }
        let points = GraphGeometry.points(values, maxValue: 1, capacity: 120, size: CGSize(width: 119, height: 10))
        #expect(points.first?.x == 0)
        #expect(abs((points.last?.x ?? 0) - 119) < 0.001)
    }

    /// Battery and Temperature start from the left like the other tiles. A
    /// series shorter than the window stretches across the full width.
    @Test func aStretchedShortSeriesSpansTheWidthFromTheLeft() {
        let points = GraphGeometry.points([40, 41, 42, 43], maxValue: 100, capacity: 120, size: CGSize(width: 119, height: 10), fillsWidth: true)
        #expect(points.count == 4)
        #expect(points.first?.x == 0)
        #expect(abs((points.last?.x ?? 0) - 119) < 0.001)
        #expect(abs(points[1].x - 119.0 / 3) < 0.001)
    }

    @Test func aStretchedFullSeriesIsUnchanged() {
        let values = (0..<130).map { Double($0) / 130 }
        let plain = GraphGeometry.points(Array(values.suffix(120)), maxValue: 1, capacity: 120, size: CGSize(width: 119, height: 10))
        let stretched = GraphGeometry.points(values, maxValue: 1, capacity: 120, size: CGSize(width: 119, height: 10), fillsWidth: true)
        #expect(plain == stretched)
    }

    @Test func onlyBatteryAndTemperatureStretch() {
        #expect(Sparkline.fillsWidth(.battery))
        #expect(Sparkline.fillsWidth(.temperature))
        #expect(!Sparkline.fillsWidth(.cpu))
    }
}

/// Detail-page bars fill their window from the left (rounds four and five).
struct HistoryWindowTests {
    @Test func barsFillFromTheLeftAndStretchOnceThereAreEnough() {
        let columns: [[Double]?] = (0..<60).map { _ in [0.5] }
        let bars = BarGeometry.stacked(columns, maxValue: 1, capacity: 120, size: CGSize(width: 120, height: 10), gap: 0)
        #expect(bars.first?[0].minX == 0)
        #expect(abs((bars.last?[0].maxX ?? 0) - 120) < 0.001)
        #expect(abs((bars.first?[0].width ?? 0) - 2) < 0.001)
    }

    @Test func aFewBarsStayNarrowInsteadOfBlowingUp() {
        let bars = BarGeometry.stacked([[0.5], [0.5]], maxValue: 1, capacity: 120, size: CGSize(width: 240, height: 10), gap: 0)
        #expect(bars[0][0].minX == 0)
        #expect(abs(bars[0][0].width - 240 / CGFloat(HistoryWindow.minimumBars)) < 0.001)
    }

    @Test func slotsAreWhatExistsBetweenTheMinimumAndTheCapacity() {
        #expect(HistoryWindow.slots(available: 5, capacity: 120, minimum: 24) == 24)
        #expect(HistoryWindow.slots(available: 50, capacity: 120, minimum: 24) == 50)
        #expect(HistoryWindow.slots(available: 500, capacity: 120, minimum: 24) == 120)
        #expect(HistoryWindow.slots(available: 5, capacity: 10, minimum: 24) == 10)
    }

    @Test func onlyAFullWindowSlides() {
        #expect(!HistoryWindow.slides(available: 60, capacity: 120))
        #expect(HistoryWindow.slides(available: 120, capacity: 120))
    }
}

/// A stored range shows what exists: the empty buckets before the first recording are dropped
/// and the caption names the span covered.
struct StoredRangeTests {
    @Test func leadingEmptyBucketsAreDroppedAcrossAllSeriesAlike() {
        let data = GraphData.stored([.networkIn: [nil, nil, 1, 2], .networkOut: [nil, 3, nil, 4]], range: .hour)
        #expect(data.values(.networkIn) == [nil, 1, 2])
        #expect(data.values(.networkOut) == [3, nil, 4])
        #expect(data.capacity == 3)
        #expect(data.counts == nil)
    }

    @Test func aPartRangeIsCaptionedWithItsSpan() {
        let columns: [Double?] = Array(repeating: nil, count: 354) + Array(repeating: 1, count: 6)
        let data = GraphData.stored([.cpu: columns], range: .hour)
        #expect(data.title == "Last 1 min")
    }

    @Test func aFullRangeKeepsItsCaption() {
        let data = GraphData.stored([.cpu: Array(repeating: 1, count: 360)], range: .hour)
        #expect(data.title == "Last hour")
        #expect(data.capacity == 360)
    }

    @Test func anEmptyRangeKeepsItsCaptionAndNoColumns() {
        let data = GraphData.stored([:], range: .day)
        #expect(data.title == "Last 24 hours")
    }
}

/// Short figures that fit a tile: "W 1.8M", not "W 1.8 M...".
struct CompactRateTests {
    @Test func ratesAbbreviateToOneLetter() {
        #expect(Format.compactRate(1_800_000) == "1.8M")
        #expect(Format.compactRate(65_000_000) == "65M")
        #expect(Format.compactRate(512_000) == "512K")
        #expect(Format.compactRate(2_400_000_000) == "2.4G")
        #expect(Format.compactRate(0) == "0")
        #expect(Format.compactRate(300) == "300B")
    }

    @Test func diskAndNetworkTileLinesUseTheShortForm() {
        var snapshot = StatsSnapshot()
        snapshot.disk = DiskStats(readPerSecond: 65_000_000, writePerSecond: 1_800_000, freeBytes: 1, totalBytes: 2)
        snapshot.network = NetworkStats(interfaces: [InterfaceRate(name: "en0", inPerSecond: 0, outPerSecond: 1_200_000)], primary: "en0")
        let byID = Dictionary(uniqueKeysWithValues: SystemTiles.tiles(snapshot).map { ($0.id, $0) })
        #expect(byID[.disk]?.secondary == "R 65M  W 1.8M")
        #expect(byID[.network]?.secondary == "Up 1.2M")
    }
}

/// Every tile has a visual: Battery and Temperature draw their own history.
struct TileVisualTests {
    @Test func everyTileHasAGraph() {
        var snapshot = StatsSnapshot()
        snapshot.battery = BatteryRaw(percent: 80, isCharging: false, onAC: false)
        snapshot.sensors = try? SensorStats(readings: [SensorReading(name: "PMU tdie1", celsius: 48)], fans: [])
        let tiles = SystemTiles.tiles(snapshot)
        #expect(tiles.allSatisfy { $0.series != nil })
        let byID = Dictionary(uniqueKeysWithValues: tiles.map { ($0.id, $0) })
        #expect(byID[.battery]?.series == .battery)
        #expect(byID[.sensors]?.series == .temperature)
        #expect(byID[.sensors]?.seriesMax == RingValue.temperatureRange.upperBound)
    }
}

/// The tile-to-detail zoom: DESIGN.md's springs, a slight bounce opening, none closing;
/// Reduce Motion cross-fades with no spring and no scale.
struct ZoomMotionTests {
    @Test func openingUsesTheShapeChangeSpringWithAtMostThreePercentOvershoot() {
        let spring = SystemMotion.zoomSpring(opening: true, reduceMotion: false)
        #expect(spring == MotionPreset.default.shapeChange)
        #expect((spring?.overshoot ?? 1) <= 0.03)
    }

    @Test func closingIsCriticallyDamped() {
        let spring = SystemMotion.zoomSpring(opening: false, reduceMotion: false)
        #expect(spring == MotionPreset.default.shapeClose)
        #expect(spring?.overshoot == 0)
    }

    @Test func reduceMotionHasNoSpringAndNoScale() {
        #expect(SystemMotion.zoomSpring(opening: true, reduceMotion: true) == nil)
        #expect(SystemMotion.zoomStartScale(reduceMotion: true) == 1)
        #expect(SystemMotion.zoomStartScale(reduceMotion: false) < 1)
    }
}

/// The average and peak of the range a detail shows, gaps left out.
struct HistorySummaryTests {
    @Test func averageAndPeakSkipGaps() {
        let summary = HistorySummary([0.2, nil, 0.4, 0.6])
        #expect(abs((summary?.average ?? 0) - 0.4) < 0.0001)
        #expect(summary?.peak == 0.6)
    }

    @Test func nothingRecordedHasNoSummary() {
        #expect(HistorySummary([nil, nil]) == nil)
        #expect(HistorySummary([]) == nil)
    }
}

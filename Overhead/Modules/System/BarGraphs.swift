import SwiftUI

// History as bars (reference-screenshots.md, System stats): stacked components for a share
// (CPU user under system) and mirrored pairs for rates (upload or read up, download or write
// down from a centre line). The geometry is plain so tests cover it; the views only fill the
// rectangles it returns, in the metric's hue.

/// Rectangles for every bar, filled from the left like the line graphs.
enum BarGeometry {
    /// One stack per column, first component on the baseline. A nil column (a gap in a stored
    /// range) leaves its slot empty; a stack taller than `maxValue` is cut at the top.
    static func stacked(_ columns: [[Double]?], maxValue: Double, capacity: Int, size: CGSize, gap: CGFloat) -> [[CGRect]] {
        let top = max(maxValue, .ulpOfOne)
        return slots(columns, capacity: capacity, size: size, gap: gap).map { slot, values in
            var bottom = size.height
            return values.map { value in
                let height = min(size.height * CGFloat(max(value, 0) / top), bottom)
                bottom -= height
                return CGRect(x: slot.minX, y: bottom, width: slot.width, height: height)
            }
        }
    }

    /// Two series from a centre line on one shared scale, so they compare.
    static func mirrored(up: [Double?], down: [Double?], capacity: Int, size: CGSize, gap: CGFloat) -> MirroredBars {
        let upPeak = up.compactMap { $0 }.max().map { max($0, 0) } ?? 0
        let downPeak = down.compactMap { $0 }.max().map { max($0, 0) } ?? 0
        let scale = max(upPeak, downPeak)
        let centre = size.height / 2
        func height(_ value: Double) -> CGFloat {
            scale > 0 ? centre * CGFloat(min(max(value, 0) / scale, 1)) : 0
        }
        let upBars = slots(up.map { $0.map { [$0] } }, capacity: capacity, size: size, gap: gap).map { slot, values in
            CGRect(x: slot.minX, y: centre - height(values[0]), width: slot.width, height: height(values[0]))
        }
        let downBars = slots(down.map { $0.map { [$0] } }, capacity: capacity, size: size, gap: gap).map { slot, values in
            CGRect(x: slot.minX, y: centre, width: slot.width, height: height(values[0]))
        }
        return MirroredBars(centre: centre, up: upBars, down: downBars, scale: scale, upPeak: upPeak, downPeak: downPeak)
    }

    /// The newest `capacity` columns from the left edge, each with its slot's horizontal extent
    /// (minus the gap); slots per HistoryWindow, so a partly filled window still spans the width.
    private static func slots(_ columns: [[Double]?], capacity: Int, size: CGSize, gap: CGFloat) -> [(CGRect, [Double])] {
        let capacity = max(capacity, 1)
        let shown = columns.suffix(capacity)
        let count = HistoryWindow.slots(available: shown.count, capacity: capacity, minimum: HistoryWindow.minimumBars)
        let slot = size.width / CGFloat(count)
        return shown.enumerated().compactMap { index, column in
            guard let column, !column.isEmpty else { return nil }
            let x = CGFloat(index) * slot
            return (CGRect(x: x, y: 0, width: max(slot - gap, 0.5), height: size.height), column)
        }
    }
}

struct MirroredBars: Equatable {
    var centre: CGFloat
    var up: [CGRect]
    var down: [CGRect]
    /// The shared top of both halves.
    var scale: Double
    var upPeak: Double
    var downPeak: Double
}

/// How far (in slots) the graph sits right of home, `elapsed` seconds after a point arrived:
/// one slot at once, none after the sample interval, linear in between.
enum SlideMotion {
    static func shift(elapsed: TimeInterval, interval: TimeInterval) -> CGFloat {
        guard interval > 0 else { return 0 }
        return CGFloat(min(max(1 - elapsed / interval, 0), 1))
    }
}

/// A graph whose content slides left by one slot over the sample interval when a point
/// arrives, instead of jumping. No count (a stored range) or Reduce Motion: no slide.
/// The offset is read from a frame clock, not animated: as a SwiftUI animation the graph was
/// drawn only at the slide's start and vanished until the next sample. The
/// clock runs only while a slide is under way.
struct SlidingGraph<Content: View>: View {
    let count: Int?
    let interval: TimeInterval
    /// Slots across the width: one per bar, or capacity - 1 between line points.
    let slots: CGFloat
    /// Draws the graph at a size, moved right by the given points (the slide).
    @ViewBuilder let content: (CGSize, CGFloat) -> Content
    /// When the last point arrived, while its slide runs.
    @State private var arrival: Date?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: arrival == nil)) { timeline in
            GeometryReader { geometry in
                let shift = arrival.map { SlideMotion.shift(elapsed: timeline.date.timeIntervalSince($0), interval: interval) } ?? 0
                content(geometry.size, shift * geometry.size.width / max(slots, 1))
            }
        }
        .clipped()
        .onChange(of: count) { old, new in
            guard !reduceMotion, let old, let new, new == old + 1 else {
                arrival = nil
                return
            }
            arrival = Date()
        }
        .task(id: arrival) {
            // The slide is over: stop the clock.
            guard arrival != nil else { return }
            try? await Task.sleep(for: .seconds(max(interval, 0)))
            if !Task.isCancelled { arrival = nil }
        }
    }
}

/// Bars per column, each component in its own colour, first component lowest.
struct StackedBarGraph: View {
    let columns: [[Double]?]
    let colors: [Color]
    var maxValue: Double = 1
    let capacity: Int
    var count: Int?
    let interval: TimeInterval

    var body: some View {
        let slides = HistoryWindow.slides(available: columns.count, capacity: capacity)
        SlidingGraph(count: slides ? count : nil, interval: interval, slots: CGFloat(capacity)) { size, dx in
            // One Canvas pass, the slide applied inside it: as moved Path views the bars were
            // drawn only at the start of each slide and vanished until the next sample.
            Canvas { context, size in
                let bars = BarGeometry.stacked(columns, maxValue: maxValue, capacity: capacity, size: size, gap: BarStyle.gap(size, capacity))
                context.translateBy(x: dx, y: 0)
                for component in colors.indices {
                    var path = Path()
                    path.addRects(bars.compactMap { component < $0.count ? $0[component] : nil })
                    context.fill(path, with: .color(colors[component]))
                }
            }
        }
        .accessibilityHidden(true)
    }
}

/// Up and down bars from a centre hairline.
struct MirroredBarGraph: View {
    let up: [Double?]
    let down: [Double?]
    let upColor: Color
    let downColor: Color
    let capacity: Int
    var count: Int?
    let interval: TimeInterval

    var body: some View {
        let slides = HistoryWindow.slides(available: max(up.count, down.count), capacity: capacity)
        SlidingGraph(count: slides ? count : nil, interval: interval, slots: CGFloat(capacity)) { size, dx in
            Canvas { context, size in
                let bars = BarGeometry.mirrored(up: up, down: down, capacity: capacity, size: size, gap: BarStyle.gap(size, capacity))
                context.translateBy(x: dx, y: 0)
                context.fill(Path { $0.addRects(bars.up) }, with: .color(upColor))
                context.fill(Path { $0.addRects(bars.down) }, with: .color(downColor))
            }
        }
        .overlay {
            GeometryReader { geometry in
                Rectangle()
                    .fill(.separator)
                    .frame(height: 1)
                    .offset(y: geometry.size.height / 2 - 0.5)
            }
        }
        .accessibilityHidden(true)
    }
}

enum BarStyle {
    /// A 1 pt gap while bars are at least 2 pt wide; thinner bars touch.
    static func gap(_ size: CGSize, _ capacity: Int) -> CGFloat {
        size.width / CGFloat(max(capacity, 1)) >= 2 ? 1 : 0
    }
}

/// The history a detail draws: the live two minutes from the snapshot, or a stored range.
struct GraphData: Equatable {
    var series: [HistorySeries: [Double?]]
    /// Points appended so far for the live window (the graphs slide); nil for a stored range.
    var counts: [HistorySeries: Int]?
    var capacity: Int
    /// "Last 2 minutes", "Last hour".
    var title: String

    static func live(_ snapshot: StatsSnapshot, capacity: Int = 120) -> GraphData {
        GraphData(
            // A NaN is a gap in the live window: an empty column.
            series: snapshot.history.mapValues { $0.map { $0.isFinite ? $0 : nil } },
            counts: snapshot.historyCounts,
            capacity: capacity,
            title: "Last 2 minutes"
        )
    }

    /// A stored range shows what exists: buckets before the first recording of any series are
    /// dropped, and a part range is captioned with the span it covers ("Last 12 min").
    static func stored(_ columns: [HistorySeries: [Double?]], range: HistoryRange) -> GraphData {
        let length = columns.values.map(\.count).max() ?? 0
        let firstRecorded = columns.values.compactMap { list in
            list.firstIndex { $0 != nil }.map { $0 + length - list.count }
        }.min()
        guard let firstRecorded, firstRecorded > 0 else {
            return GraphData(series: columns, counts: nil, capacity: max(length, range.bucketCount), title: range.caption)
        }
        let kept = length - firstRecorded
        let trimmed = columns.mapValues { Array($0.suffix(kept)) }
        let minutes = max(Int((Double(kept) * range.bucketSeconds / 60).rounded()), 1)
        return GraphData(series: trimmed, counts: nil, capacity: kept, title: "Last " + Format.span(minutes: minutes))
    }

    func values(_ series: HistorySeries) -> [Double?] { self.series[series] ?? [] }
    func count(_ series: HistorySeries) -> Int? { counts.map { $0[series] ?? 0 } }

    /// Columns for a stacked graph: one value per component, nil where any is missing.
    func stacked(_ components: [HistorySeries]) -> [[Double]?] {
        let lists = components.map(values)
        let length = lists.map(\.count).min() ?? 0
        return (0..<length).map { index in
            let column = lists.map { $0[$0.count - length + index] }
            return column.contains(where: { $0 == nil }) ? nil : column.compactMap { $0 }
        }
    }
}

/// A dot in a series' colour, its label, and its value right-aligned (iStat's legend row).
struct LegendItem: View {
    let color: Color
    let label: String
    let value: String

    var body: some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(label)
                .font(SystemLook.secondary)
                .foregroundStyle(.secondary)
            Spacer(minLength: 4)
            Text(value)
                .font(SystemLook.value)
                .modifier(AnimatedNumber(value: value))
        }
        .accessibilityElement(children: .combine)
    }
}

/// A card: stacked bars, then a legend with one item per component.
struct StackedHistoryCard: View {
    let data: GraphData
    let components: [(series: HistorySeries, label: String, color: Color, value: String)]
    let interval: TimeInterval
    var maxValue: Double = 1

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(data.title)
                .font(SystemLook.caption)
                .foregroundStyle(.secondary)
            StackedBarGraph(
                columns: data.stacked(components.map(\.series)),
                colors: components.map(\.color),
                maxValue: maxValue,
                capacity: data.capacity,
                count: components.first.flatMap { data.count($0.series) },
                interval: interval
            )
            .frame(maxHeight: .infinity)
            HStack(spacing: 12) {
                ForEach(components, id: \.series) { component in
                    LegendItem(color: component.color, label: component.label, value: component.value)
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.fill.quinary, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

/// A card: current values large above, mirrored bars, each half's peak small in the bottom
/// corners (up left, down right).
struct MirroredHistoryCard: View {
    struct Half {
        var series: HistorySeries
        var label: String
        var color: Color
        var current: Double
    }

    let data: GraphData
    let up: Half
    let down: Half
    let interval: TimeInterval

    var body: some View {
        let upValues = data.values(up.series)
        let downValues = data.values(down.series)
        let upPeak = upValues.compactMap { $0 }.max() ?? 0
        let downPeak = downValues.compactMap { $0 }.max() ?? 0
        VStack(spacing: 6) {
            HStack(alignment: .top) {
                headline(up)
                Spacer()
                headline(down)
            }
            MirroredBarGraph(
                up: upValues, down: downValues, upColor: up.color, downColor: down.color,
                capacity: data.capacity, count: data.count(up.series), interval: interval
            )
            .frame(maxHeight: .infinity)
            HStack {
                scale(up.label, upPeak)
                Spacer()
                scale(down.label, downPeak)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.fill.quinary, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func headline(_ half: Half) -> some View {
        let parts = Format.parts(half.current, suffix: "/s")
        return VStack(spacing: 1) {
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(parts.0)
                    .font(.system(size: 20, weight: .semibold, design: .rounded).monospacedDigit())
                    .modifier(AnimatedNumber(value: parts.0))
                Text(parts.1)
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 4) {
                Circle().fill(half.color).frame(width: 7, height: 7)
                Text(half.label)
                    .font(SystemLook.secondary)
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }

    /// "Upload 3.1 MB/s": the label gray, the figure primary, its unit smaller.
    private func scale(_ label: String, _ peak: Double) -> some View {
        let parts = Format.parts(peak, suffix: "/s")
        return HStack(alignment: .firstTextBaseline, spacing: 3) {
            Text(label).foregroundStyle(.tertiary)
            Text(parts.0).font(SystemLook.micro)
            Text(parts.1).font(.system(size: 9, design: .rounded)).foregroundStyle(.secondary)
        }
        .font(.system(size: 10))
        .lineLimit(1)
    }
}

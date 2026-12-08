import SwiftUI

// The Battery history as iStat Menus draws it: charge bars in one colour on
// battery and another while charging, and under them a thin strip of rounded segments for the
// spans the Mac was charging, a bolt on the longer ones. Geometry is plain so tests cover it.

enum ChargeGeometry {
    /// A stored bucket holds the share of charging samples: it counts as charging from half.
    static func isCharging(_ value: Double?) -> Bool { (value ?? 0) >= 0.5 }

    /// Charge bars split by state, each in its own slot. The charging list aligns with the charge
    /// at the newest end; a column without a charging reading counts as on battery.
    static func bars(charge: [Double?], charging: [Double?], capacity: Int, size: CGSize, gap: CGFloat) -> (discharging: [CGRect], charging: [CGRect]) {
        let states = aligned(charging, to: charge.count)
        let on = zip(charge, states).map { value, state in isCharging(state) ? value.map { [$0] } : nil }
        let off = zip(charge, states).map { value, state in isCharging(state) ? nil : value.map { [$0] } }
        let rects = { (columns: [[Double]?]) in
            BarGeometry.stacked(columns, maxValue: 1, capacity: capacity, size: size, gap: gap).compactMap(\.first)
        }
        return (rects(off), rects(on))
    }

    /// One rectangle per run of charging columns, full strip height, slots as the bars'. The
    /// charging list is first lined up with the charge list (`alignedTo` its length) at the
    /// newest end, as `bars` does; laid out alone it sat mid-graph.
    static func segments(_ charging: [Double?], alignedTo length: Int? = nil, capacity: Int, size: CGSize, gap: CGFloat) -> [CGRect] {
        let states = length.map { aligned(charging, to: $0) } ?? charging
        let shown = Array(states.suffix(max(capacity, 1)))
        let count = HistoryWindow.slots(available: shown.count, capacity: capacity, minimum: HistoryWindow.minimumBars)
        let slot = size.width / CGFloat(count)
        var segments: [CGRect] = []
        var start: Int?
        for index in 0...shown.count {
            let on = index < shown.count && isCharging(shown[index])
            if on, start == nil { start = index }
            if !on, let first = start {
                let width = max(CGFloat(index - first) * slot - gap, 0.5)
                segments.append(CGRect(x: CGFloat(first) * slot, y: 0, width: width, height: size.height))
                start = nil
            }
        }
        return segments
    }

    /// A bolt is centred on segments at least this many strip heights wide.
    static func showsBolt(_ segment: CGRect) -> Bool { segment.width >= max(segment.height * 3, 18) }

    private static func aligned(_ states: [Double?], to length: Int) -> [Double?] {
        if states.count >= length { return Array(states.suffix(length)) }
        return [Double?](repeating: nil, count: length - states.count) + states
    }
}

/// Charge bars coloured by state above the charging strip, both in one Canvas pass so they
/// slide together.
struct ChargeBarGraph: View {
    let charge: [Double?]
    let charging: [Double?]
    let capacity: Int
    var count: Int?
    let interval: TimeInterval

    static let stripHeight: CGFloat = 8
    static let stripGap: CGFloat = 4

    var body: some View {
        let slides = HistoryWindow.slides(available: charge.count, capacity: capacity)
        SlidingGraph(count: slides ? count : nil, interval: interval, slots: CGFloat(capacity)) { size, dx in
            Canvas { context, size in
                let gap = BarStyle.gap(size, capacity)
                let barsSize = CGSize(width: size.width, height: max(size.height - Self.stripHeight - Self.stripGap, 0))
                let bars = ChargeGeometry.bars(charge: charge, charging: charging, capacity: capacity, size: barsSize, gap: gap)
                let strip = CGSize(width: size.width, height: Self.stripHeight)
                let segments = ChargeGeometry.segments(charging, alignedTo: charge.count, capacity: capacity, size: strip, gap: gap)
                context.translateBy(x: dx, y: 0)
                context.fill(Path { $0.addRects(bars.discharging) }, with: .color(Palette.battery))
                context.fill(Path { $0.addRects(bars.charging) }, with: .color(SystemHues.charging))
                context.translateBy(x: 0, y: size.height - Self.stripHeight)
                var bolt = context.resolve(Image(systemName: "bolt.fill"))
                bolt.shading = .color(.white)
                for segment in segments {
                    let radius = min(segment.height, segment.width) / 2
                    context.fill(Path(roundedRect: segment, cornerRadius: radius, style: .continuous), with: .color(SystemHues.charging))
                    if ChargeGeometry.showsBolt(segment) {
                        let side = segment.height - 2
                        context.draw(bolt, in: CGRect(x: segment.midX - side / 2, y: segment.midY - side / 2, width: side, height: side))
                    }
                }
            }
        }
        .accessibilityHidden(true)
    }
}

/// The Battery detail's history card: caption, charge graph, legend.
struct ChargeHistoryCard: View {
    let data: GraphData
    let value: String
    let interval: TimeInterval

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(data.title)
                .font(SystemLook.caption)
                .foregroundStyle(.secondary)
            ChargeBarGraph(
                charge: data.values(.battery), charging: data.values(.charging),
                capacity: data.capacity, count: data.count(.battery), interval: interval
            )
            .frame(maxHeight: .infinity)
            HStack(spacing: 12) {
                LegendItem(color: Palette.battery, label: "Charge", value: value)
                LegendItem(color: SystemHues.charging, label: "Charging", value: "")
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.fill.quinary, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

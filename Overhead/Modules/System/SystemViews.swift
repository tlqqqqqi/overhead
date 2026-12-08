import SwiftUI

// The System tab and the Home widget (DESIGN.md: Metric, Group, List row, States, Feature hues,
// Motion). Black body, SF Pro for text, SF Pro Rounded tabular for numbers; each metric in its
// own hue, labels and units gray. Every change animates; Reduce Motion cross-fades instead.

enum SystemLook {
    /// The Home tile's figure: smaller, so the graph under it leads.
    static let compactDisplay = Font.system(size: 20, weight: .semibold, design: .rounded).monospacedDigit()
    static let display = Font.system(size: 28, weight: .semibold, design: .rounded).monospacedDigit()
    /// The overview tile's figure, on the caption's line.
    static let tileDisplay = Font.system(size: 24, weight: .semibold, design: .rounded).monospacedDigit()
    static let caption = Font.system(size: 11, weight: .semibold)
    static let body = Font.system(size: 13)
    static let secondary = Font.system(size: 12)
    static let micro = Font.system(size: 10, weight: .medium, design: .rounded).monospacedDigit()
    static let value = Font.system(size: 13, design: .rounded).monospacedDigit()
}

enum SystemMotion {
    /// Values, bars and list order: critically damped, never bouncing (DESIGN.md, Motion).
    static func value(_ reduceMotion: Bool) -> Animation {
        reduceMotion ? .easeInOut(duration: 0.2) : .spring(response: 0.4, dampingFraction: 1)
    }

    /// Content appearing, hiding or switching: the Lively content spring.
    static func content(_ reduceMotion: Bool) -> Animation {
        reduceMotion ? .easeInOut(duration: 0.2) : .spring(response: 0.25, dampingFraction: 1)
    }

    /// A tile growing into its detail is a resize: the shape-change spring, a slight bounce;
    /// shrinking back is a close: critically damped. Reduce Motion: no spring (cross-fade).
    static func zoomSpring(opening: Bool, reduceMotion: Bool) -> SpringSpec? {
        guard !reduceMotion else { return nil }
        return opening ? MotionPreset.default.shapeChange : MotionPreset.default.shapeClose
    }

    static func zoom(opening: Bool, reduceMotion: Bool) -> Animation {
        zoomSpring(opening: opening, reduceMotion: reduceMotion)?.animation ?? .easeInOut(duration: 0.2)
    }

    /// The detail's scale as it starts growing from its tile (DESIGN.md's content reveal).
    static func zoomStartScale(reduceMotion: Bool) -> CGFloat {
        reduceMotion ? 1 : 0.94
    }
}

/// A changing number: digits roll to the new value; Reduce Motion cross-fades.
struct AnimatedNumber: ViewModifier {
    let value: String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .contentTransition(reduceMotion ? .opacity : .numericText())
            .animation(SystemMotion.value(reduceMotion), value: value)
    }
}

/// Loading (DESIGN.md, States): nothing for the first 0.3 s, then the placeholder on the real
/// layout; the real values fade in.
struct DelayedPlaceholder: ViewModifier {
    let isLoading: Bool
    @State private var placeholderShown = false

    func body(content: Content) -> some View {
        content
            .redacted(reason: isLoading ? .placeholder : [])
            .opacity(isLoading && !placeholderShown ? 0 : 1)
            .animation(.easeOut(duration: 0.2), value: isLoading)
            .task(id: isLoading) {
                placeholderShown = false
                guard isLoading else { return }
                try? await Task.sleep(for: .milliseconds(300))
                placeholderShown = true
            }
    }
}

// MARK: - Home widget

/// Two narrow tiles, CPU and memory, each with its history in its hue, as in NotchNook's
/// main view. No controls: a click anywhere opens the System tab (the Home row handles it).
struct SystemHomeWidget: View {
    let module: SystemModule
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Two tiles side by side, as narrow as a 20 pt "100%" allows; the row's budget, not taste.
    static let width: CGFloat = 160

    var body: some View {
        let tiles = SystemTiles.tiles(module.snapshot).filter { $0.id == .cpu || $0.id == .memory }
        HStack(spacing: 8) {
            if tiles.isEmpty {
                Label("No figures", systemImage: "exclamationmark.triangle.fill")
                    .font(SystemLook.secondary)
                    .foregroundStyle(.secondary)
            }
            ForEach(tiles) { tile in
                HomeTile(tile: tile, snapshot: module.snapshot, interval: module.sampleInterval)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .transition(.opacity)
            }
        }
        .padding(.horizontal, 4)
        .animation(SystemMotion.content(reduceMotion), value: tiles.map(\.id))
        .modifier(StaleDimming(module: module))
    }
}

/// One Home tile (HomeTileLayout): the caption and the figure in the hue on top, then the
/// filled graph over the rest of the tile, full width, no axes or labels.
struct HomeTile: View {
    let tile: TileModel
    let snapshot: StatsSnapshot
    let interval: TimeInterval
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { geometry in
            let layout = HomeTileLayout(size: geometry.size)
            ZStack(alignment: .topLeading) {
                Text(tile.caption)
                    .font(SystemLook.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .frame(width: layout.caption.width, height: layout.caption.height, alignment: .leading)
                HStack(alignment: .firstTextBaseline, spacing: 2) {
                    Text(tile.value)
                        .font(SystemLook.compactDisplay)
                        .foregroundStyle(tile.valueColor)
                        .modifier(AnimatedNumber(value: tile.value))
                        .animation(SystemMotion.value(reduceMotion), value: tile.valueColor)
                    Text(tile.unit)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .frame(width: layout.figure.width, height: layout.figure.height, alignment: .leading)
                .offset(y: layout.figure.minY)
                if let series = tile.series {
                    Sparkline(
                        values: snapshot.history[series] ?? [],
                        count: snapshot.historyCounts[series] ?? 0,
                        maxValue: tile.seriesMax,
                        color: tile.hue,
                        interval: interval
                    )
                    .frame(width: layout.graph.width, height: layout.graph.height)
                    .offset(y: layout.graph.minY)
                }
            }
        }
        .modifier(DelayedPlaceholder(isLoading: tile.isLoading))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(tile.caption) \(tile.value) \(tile.unit)")
    }
}

// MARK: - System tab

/// The overview grid, or one tile's detail grown out of it (DESIGN.md, Motion): the tile's card
/// morphs into the body with `matchedGeometryEffect` while the detail fades and scales in from
/// the tile's centre; back reverses it. The detail is laid out at its final size from the first
/// frame (only its rendering scales), so nothing re-flows mid-transition. Reduce Motion: a
/// cross-fade, no morph, no scale.
struct SystemTab: View {
    let module: SystemModule
    @Namespace private var zoom
    /// The morphing card behind a detail: shown while it grows, faded once it has arrived.
    @State private var backdropOpacity: Double = 0
    /// Where the open detail grows from and shrinks back to.
    @State private var anchor: UnitPoint = .center
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let snapshot = module.snapshot
        let tiles = SystemTiles.tiles(snapshot)
        let shownDetail = module.detail.flatMap { detail in tiles.contains { $0.id == detail } ? detail : nil }
        GeometryReader { geometry in
            let frames = TileGridLayout.frames(count: tiles.count, in: geometry.size, spacing: SystemTab.spacing)
            ZStack(alignment: .topLeading) {
                if SystemTiles.isBroken(snapshot) {
                    SystemErrorView(retry: module.retry)
                } else if let detail = shownDetail {
                    RoundedRectangle(cornerRadius: SystemTab.cornerRadius, style: .continuous)
                        .fill(.fill.quinary)
                        .opacity(backdropOpacity)
                        .modifier(ZoomMatch(id: detail, namespace: zoom, enabled: !reduceMotion))
                        .transition(.opacity)
                    SystemDetailView(module: module, detail: detail) { close() }
                        .frame(width: geometry.size.width, height: geometry.size.height)
                        .transition(detailTransition)
                } else {
                    ForEach(Array(zip(tiles, frames)), id: \.0.id) { tile, frame in
                        MetricTile(
                            tile: tile, snapshot: snapshot, interval: module.sampleInterval,
                            namespace: zoom, zooms: !reduceMotion
                        ) {
                            open(tile.id, from: frame, in: geometry.size)
                        }
                        .frame(width: frame.width, height: frame.height)
                        .offset(x: frame.minX, y: frame.minY)
                        .transition(.opacity)
                    }
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
            .animation(SystemMotion.content(reduceMotion), value: tiles.map(\.id))
        }
        .modifier(StaleDimming(module: module))
    }

    static let spacing: CGFloat = 8
    static let cornerRadius: CGFloat = 16

    private var detailTransition: AnyTransition {
        reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: SystemMotion.zoomStartScale(reduceMotion: false), anchor: anchor))
    }

    private func open(_ detail: SystemDetail, from frame: CGRect, in size: CGSize) {
        anchor = ZoomAnchor.point(of: frame, in: size)
        backdropOpacity = 1
        withAnimation(SystemMotion.zoom(opening: true, reduceMotion: reduceMotion)) {
            module.detail = detail
        } completion: {
            withAnimation(.easeOut(duration: 0.2)) { backdropOpacity = 0 }
        }
    }

    private func close() {
        withAnimation(SystemMotion.zoom(opening: false, reduceMotion: reduceMotion)) {
            module.detail = nil
        }
    }
}

/// Links a card to its tile for the zoom; off under Reduce Motion.
private struct ZoomMatch: ViewModifier {
    let id: SystemDetail
    let namespace: Namespace.ID
    let enabled: Bool

    func body(content: Content) -> some View {
        if enabled {
            content.matchedGeometryEffect(id: id, in: namespace)
        } else {
            content
        }
    }
}

/// An overview tile as a pointer-only button (MetricTileLayout): caption and value on one
/// line, one secondary line, the graph edge to edge below. Hover lifts its surface; a click
/// opens its detail.
private struct MetricTile: View {
    let tile: TileModel
    let snapshot: StatsSnapshot
    let interval: TimeInterval
    let namespace: Namespace.ID
    let zooms: Bool
    let open: () -> Void
    @State private var hovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let card = RoundedRectangle(cornerRadius: SystemTab.cornerRadius, style: .continuous)
        Button(action: open) {
            GeometryReader { geometry in
                let layout = MetricTileLayout(size: geometry.size)
                ZStack(alignment: .topLeading) {
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text(tile.caption)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .layoutPriority(1)
                        Spacer(minLength: 2)
                        HStack(alignment: .firstTextBaseline, spacing: 1) {
                            Text(tile.value)
                                .font(SystemLook.tileDisplay)
                                .foregroundStyle(tile.valueColor)
                                .modifier(AnimatedNumber(value: tile.value))
                                .animation(SystemMotion.value(reduceMotion), value: tile.valueColor)
                            Text(tile.unit)
                                .font(.system(size: 12, weight: .semibold, design: .rounded))
                                .foregroundStyle(.secondary)
                        }
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                    }
                    .frame(width: layout.header.width, height: layout.header.height)
                    .offset(x: layout.header.minX, y: layout.header.minY)
                    Text(tile.secondary)
                        .font(SystemLook.secondary)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .modifier(AnimatedNumber(value: tile.secondary))
                        .frame(width: layout.secondary.width, height: layout.secondary.height, alignment: .leading)
                        .offset(x: layout.secondary.minX, y: layout.secondary.minY)
                    if let series = tile.series {
                        Sparkline(
                            values: snapshot.history[series] ?? [],
                            count: snapshot.historyCounts[series] ?? 0,
                            maxValue: tile.seriesMax,
                            color: tile.hue,
                            interval: interval,
                            // the System tab keeps its earlier fill.
                            gradientSpace: .area,
                            fillsWidth: Sparkline.fillsWidth(series)
                        )
                        .frame(width: layout.graph.width, height: layout.graph.height)
                        .offset(y: layout.graph.minY)
                    }
                }
            }
            .modifier(DelayedPlaceholder(isLoading: tile.isLoading))
            .background {
                card.fill(hovered ? AnyShapeStyle(.fill.quaternary) : AnyShapeStyle(.fill.quinary))
                    .modifier(ZoomMatch(id: tile.id, namespace: namespace, enabled: zooms))
            }
            .clipShape(card)
            .contentShape(card)
        }
        .buttonStyle(.plain)
        .focusable(false)
        .onHover { hovered = $0 }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(tile.caption) \(tile.value) \(tile.unit)")
        .accessibilityHint("Shows details")
        .accessibilityAddTraits(.isButton)
    }
}

/// The Home and overview graph: a dense 1.5 pt line over a gradient area
/// in the metric's hue (45% at the line's peak, clear at the baseline), one slot per sample of the
/// window, anchored to the right edge; when a point arrives the graph slides left by one slot
/// over the sample interval, linearly, instead of jumping. The window starts full from the
/// stored hour (StatsSampler.restoreHistory) and is fed while the panel is hidden
/// (SamplingPlan.graphInputs), so the line spans the width. Reduce Motion: no slide. Detail
/// pages draw bars instead (BarGraphs).
struct Sparkline: View {
    let values: [Double]
    /// Points appended so far; a change means a new point, even if the values repeat.
    let count: Int
    let maxValue: Double?
    let color: Color
    let interval: TimeInterval
    var capacity = 120
    /// What the fill's gradient spans: the graph's frame (Home), or the filled area's own
    /// bounds, the System tab's earlier look.
    var gradientSpace = GradientSpace.frame

    /// A partial window stretched across the full width from the left instead of hugging the
    /// right edge: for the slow series (battery, temperature at 30 s) whose stored hour does not
    /// fill the window. Stretched, the graph does not slide until the window is full.
    var fillsWidth = false

    enum GradientSpace { case frame, area }

    /// Battery and Temperature start from the left edge like the other tiles.
    static func fillsWidth(_ series: HistorySeries) -> Bool {
        series == .battery || series == .temperature
    }

    var body: some View {
        let slides = !fillsWidth || values.count >= capacity
        SlidingGraph(count: slides ? count : nil, interval: interval, slots: CGFloat(max(capacity - 1, 1))) { size, dx in
            let points = GraphGeometry.points(values, maxValue: maxValue, capacity: capacity, size: size, fillsWidth: fillsWidth)
            // Runs between gaps; one point alone is drawn as a dot.
            let segments = GraphGeometry.segments(values, maxValue: maxValue, capacity: capacity, size: size, fillsWidth: fillsWidth)
            if !points.isEmpty {
                ZStack {
                    // Strongest just under the line's peak, clear at the baseline.
                    let gradient = GraphGeometry.fillGradient(points, height: size.height)
                    let style = LinearGradient(colors: [color.opacity(0.45), color.opacity(0)], startPoint: gradient.start, endPoint: gradient.end)
                    switch gradientSpace {
                    case .frame:
                        // A frame-sized rectangle masked by the area: a gradient filling the
                        // path itself maps its unit points into the path's bounding box, not the
                        // frame, which pushed the colour below a low line (fill seemed to vanish).
                        Rectangle()
                            .fill(style)
                            .frame(width: size.width, height: size.height)
                            .mask { GraphPaths.fill(segments, baseline: size.height) }
                    case .area:
                        GraphPaths.fill(segments, baseline: size.height).fill(style)
                    }
                    GraphPaths.line(segments).stroke(color, style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
                }
                .offset(x: dx)
            }
        }
        .accessibilityHidden(true)
    }
}

/// Sparkline point placement: history right-aligned in `capacity` slots, so a partial history
/// hugs the right edge and grows leftwards.
enum GraphGeometry {
    /// `fillsWidth`: a series shorter than the window is stretched so its first sample sits at
    /// x = 0 and its last at the right edge.
    static func points(_ values: [Double], maxValue: Double?, capacity: Int, size: CGSize, fillsWidth: Bool = false) -> [CGPoint] {
        let values = fillsWidth ? Array(values.suffix(max(capacity, 1))) : values
        let top = max(maxValue ?? (values.max() ?? 1), 0.000_001)
        let stretch = fillsWidth && values.count < capacity
        let slots = CGFloat(max((stretch ? values.count : capacity) - 1, 1))
        let offset = stretch ? 0 : capacity - values.count
        // A non-finite sample (a NaN sensor read) is a gap: min/max do not clamp NaN, and one
        // drew a spike out of the card and broke the fill.
        return values.enumerated().compactMap { index, value -> CGPoint? in
            guard value.isFinite else { return nil }
            return CGPoint(
                x: size.width * CGFloat(index + offset) / slots,
                y: size.height * (1 - CGFloat(min(max(value / top, 0), 1)))
            )
        }
    }
}

extension GraphGeometry {
    /// The points split at every non-finite value (a gap: the app was closed), each
    /// run placed exactly as `points` places it.
    static func segments(_ values: [Double], maxValue: Double?, capacity: Int, size: CGSize, fillsWidth: Bool = false) -> [[CGPoint]] {
        let shown = fillsWidth ? Array(values.suffix(max(capacity, 1))) : values
        let all = points(shown.map { $0.isFinite ? $0 : 0 }, maxValue: maxValue ?? (shown.filter(\.isFinite).max() ?? 1),
                         capacity: capacity, size: size, fillsWidth: fillsWidth)
        var segments: [[CGPoint]] = []
        var current: [CGPoint] = []
        for (index, value) in shown.enumerated() {
            if value.isFinite {
                current.append(all[index])
            } else if !current.isEmpty {
                segments.append(current)
                current = []
            }
        }
        if !current.isEmpty { segments.append(current) }
        return segments
    }

    /// Where the fill's gradient runs, in unit points of the graph's frame: from the line's
    /// peak (45%) down to the baseline (clear). Anchored to the frame's top instead, a line in
    /// the lower part of the graph - an idle CPU - got almost no fill, so the shadow faded out
    /// once the launch load settled. A line at the baseline keeps at least
    /// `minimumSpan` points of gradient, so it never collapses.
    static let minimumSpan: CGFloat = 2

    static func fillGradient(_ points: [CGPoint], height: CGFloat) -> (start: UnitPoint, end: UnitPoint) {
        guard height > 0, let peak = points.map(\.y).min(), peak.isFinite else { return (.top, .bottom) }
        let start = min(max(peak / height, 0), max(1 - minimumSpan / height, 0))
        return (UnitPoint(x: 0.5, y: start), .bottom)
    }
}

/// Points to paths: the line through the points, and the closed area under it down to the
/// baseline. Built once per sample (the points change only then), so the fill adds one path
/// build and one gradient fill per sample, never per frame; the slide is an offset.
enum GraphPaths {
    static func lineVertices(_ points: [CGPoint]) -> [CGPoint] {
        points.count > 1 ? points : []
    }

    static func fillVertices(_ points: [CGPoint], baseline: CGFloat) -> [CGPoint] {
        guard points.count > 1, let first = points.first, let last = points.last else { return [] }
        return [CGPoint(x: first.x, y: baseline)] + points + [CGPoint(x: last.x, y: baseline)]
    }

    static func line(_ points: [CGPoint]) -> Path {
        Path { $0.addLines(lineVertices(points)) }
    }

    /// One subpath per run between gaps; a lone point is a zero-length line that the round cap
    /// draws as a dot.
    static func line(_ segments: [[CGPoint]]) -> Path {
        Path { path in
            for segment in segments {
                guard let first = segment.first else { continue }
                path.move(to: first)
                if segment.count == 1 { path.addLine(to: first) } else { path.addLines(segment) }
            }
        }
    }

    static func fill(_ segments: [[CGPoint]], baseline: CGFloat) -> Path {
        Path { path in
            for segment in segments {
                let vertices = fillVertices(segment, baseline: baseline)
                guard !vertices.isEmpty else { continue }
                path.addLines(vertices)
                path.closeSubpath()
            }
        }
    }

    static func fill(_ points: [CGPoint], baseline: CGFloat) -> Path {
        Path { path in
            let vertices = fillVertices(points, baseline: baseline)
            guard !vertices.isEmpty else { return }
            path.addLines(vertices)
            path.closeSubpath()
        }
    }
}

// MARK: - States

/// Error state (DESIGN.md): warning symbol, one-line reason, one retry action.
private struct SystemErrorView: View {
    let retry: () -> Void

    var body: some View {
        VStack(spacing: 8) {
            Label("System figures could not be read", systemImage: "exclamationmark.triangle.fill")
                .font(SystemLook.body)
                .foregroundStyle(.secondary)
                .symbolRenderingMode(.hierarchical)
            Button("Try Again", action: retry)
                .buttonStyle(.plain)
                .font(.system(size: 13, weight: .semibold))
                .padding(.horizontal, 12)
                .frame(height: 28)
                .background(.fill.quaternary, in: Capsule())
                .focusable(false)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Stale data (DESIGN.md): values dim and "updated N ago" appears when the sampler has not
/// delivered for three of its intervals.
private struct StaleDimming: ViewModifier {
    let module: SystemModule

    func body(content: Content) -> some View {
        TimelineView(.periodic(from: .now, by: 5)) { _ in
            let age = module.dataAge
            let stale = age.map { $0 > 3 * module.sampleInterval } ?? false
            content
                .opacity(stale ? 0.45 : 1)
                .overlay(alignment: .bottomTrailing) {
                    if stale, let age {
                        Text("updated \(Format.age(age)) ago")
                            .font(SystemLook.micro)
                            .foregroundStyle(.tertiary)
                    }
                }
                .animation(.easeInOut(duration: 0.3), value: stale)
        }
    }
}

extension Format {
    static func age(_ seconds: TimeInterval) -> String {
        seconds < 90 ? "\(Int(seconds)) s" : "\(Int(seconds / 60)) min"
    }
}

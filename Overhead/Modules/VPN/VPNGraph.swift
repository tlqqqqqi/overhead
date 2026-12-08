import SwiftUI

// The "Overall speed" card: smooth monotone curves over the
// last two minutes of the Mac's whole traffic, download a light grey line over a soft
// area, upload a dimmer grey line; while the VPN is up its tunnel's share on top in the VPN teal
// (download over a teal area, upload a fainter teal line). Dashed gridlines, a dotted line at
// the window's average download, peak and current figures on top, the Mac's Sent /
// Received and Avg over window below. Geometry is pure so tests cover it.

/// Monotone cubic interpolation (Fritsch-Carlson) as Bezier segments: the curve passes through
/// every point and never overshoots between two of them.
enum MonotoneCurve {
    struct Segment: Equatable {
        var control1: CGPoint
        var control2: CGPoint
        var end: CGPoint
    }

    static func segments(_ points: [CGPoint]) -> [Segment] {
        let n = points.count
        guard n > 1 else { return [] }
        var slopes: [CGFloat] = []
        for i in 0..<(n - 1) {
            let dx = points[i + 1].x - points[i].x
            slopes.append(dx > 0 ? (points[i + 1].y - points[i].y) / dx : 0)
        }
        var tangents = [CGFloat](repeating: 0, count: n)
        tangents[0] = slopes[0]
        tangents[n - 1] = slopes[n - 2]
        for i in 1..<(n - 1) {
            tangents[i] = slopes[i - 1] * slopes[i] <= 0 ? 0 : (slopes[i - 1] + slopes[i]) / 2
        }
        for i in 0..<(n - 1) {
            if slopes[i] == 0 {
                tangents[i] = 0
                tangents[i + 1] = 0
                continue
            }
            let a = tangents[i] / slopes[i]
            let b = tangents[i + 1] / slopes[i]
            let length = a * a + b * b
            if length > 9 {
                let t = 3 / length.squareRoot()
                tangents[i] = t * a * slopes[i]
                tangents[i + 1] = t * b * slopes[i]
            }
        }
        return (0..<(n - 1)).map { i in
            let a = points[i], b = points[i + 1]
            let third = (b.x - a.x) / 3
            return Segment(control1: CGPoint(x: a.x + third, y: a.y + tangents[i] * third),
                           control2: CGPoint(x: b.x - third, y: b.y - tangents[i + 1] * third),
                           end: b)
        }
    }

    static func path(_ points: [CGPoint]) -> Path {
        Path { path in
            guard let first = points.first else { return }
            path.move(to: first)
            for segment in segments(points) {
                path.addCurve(to: segment.end, control1: segment.control1, control2: segment.control2)
            }
        }
    }

    /// The curve closed down to the baseline: the area under it.
    static func area(_ points: [CGPoint], baseline: CGFloat) -> Path {
        var path = path(points)
        guard let first = points.first, let last = points.last else { return path }
        path.addLine(to: CGPoint(x: last.x, y: baseline))
        path.addLine(to: CGPoint(x: first.x, y: baseline))
        path.closeSubpath()
        return path
    }
}

enum SpeedGraphGeometry {
    /// The smallest scale: 1 KB/s, so an idle line lies on the floor instead of filling noise.
    static let floor: Double = 1_000
    /// A gap longer than this between two samples breaks the line.
    static let gap: TimeInterval = 2.5

    /// The peak rounded up to the next 1-2-4-6-8 step (strictly above it, so the peak never
    /// touches the top edge); each step splits into four round gridline values.
    static func scaleMax(peak: Double?) -> Double {
        guard let peak, peak > 0 else { return floor }
        var step = floor
        while true {
            for factor in [1.0, 2.0, 4.0, 6.0, 8.0] where step * factor > peak {
                return step * factor
            }
            step *= 10
        }
    }

    /// Four evenly spaced gridlines, the top one at the scale's maximum.
    static func gridValues(maxValue: Double) -> [Double] {
        (1...4).map { maxValue * Double($0) / 4 }
    }

    static func y(of value: Double, maxValue: Double, height: CGFloat) -> CGFloat {
        height - CGFloat(min(max(value / maxValue, 0), 1)) * height
    }

    /// The samples of the window as points, `now` at the right edge and two minutes ago at the
    /// left; one line per run without a gap.
    static func lines(_ history: VPNSpeedHistory, now: TimeInterval, size: CGSize, maxValue: Double,
                      value: KeyPath<VPNSpeedHistory.Sample, Double>) -> [[CGPoint]] {
        lines(history, now: now, size: size, maxValue: maxValue) { $0[keyPath: value] }
    }

    /// The tunnel's share: a sample without one (the VPN was off) breaks the line.
    static func lines(_ history: VPNSpeedHistory, now: TimeInterval, size: CGSize, maxValue: Double,
                      share: KeyPath<VPNSpeedHistory.Sample, Double?>) -> [[CGPoint]] {
        lines(history, now: now, size: size, maxValue: maxValue) { $0[keyPath: share] }
    }

    private static func lines(_ history: VPNSpeedHistory, now: TimeInterval, size: CGSize, maxValue: Double,
                              value: (VPNSpeedHistory.Sample) -> Double?) -> [[CGPoint]] {
        let window = VPNSpeedHistory.window
        var lines: [[CGPoint]] = []
        var previous: TimeInterval?
        for sample in history.samples where now - sample.time <= window {
            guard let value = value(sample) else {
                previous = nil
                continue
            }
            let point = CGPoint(x: size.width * CGFloat(1 - (now - sample.time) / window),
                                y: y(of: value, maxValue: maxValue, height: size.height))
            if let previous, sample.time - previous <= gap, !lines.isEmpty {
                lines[lines.count - 1].append(point)
            } else {
                lines.append([point])
            }
            previous = sample.time
        }
        return lines
    }
}

// MARK: Card

/// The card's figures, worked out once from the module.
struct VPNGraphCard: View {
    @MainActor
    struct Model {
        var history: VPNSpeedHistory
        var now: TimeInterval
        var peak: String?
        var upload: String?
        var download: String?
        var sent: String?
        var received: String?
        var averageUp: String?
        var averageDown: String?
        /// The tunnel's current download, while the VPN is on.
        var tunnel: String?
        /// The VPN's state beside the peak when it is not on; the graph still shows the Mac's
        /// traffic.
        var status: String?
        var dimmed: Bool

        init(_ module: VPNModule) {
            let p = VPNPresentation(module)
            history = module.history
            now = module.clockNow ?? history.samples.last?.time ?? 0
            history.prune(now: now)
            dimmed = p.staleLine != nil
            switch p.phase {
            case .on:
                status = nil
            case .connecting:
                status = "Connecting…"
            case .disconnecting:
                status = "Disconnecting…"
            case .dropped:
                status = "VPN dropped"
            default:
                status = "VPN off"
            }
            peak = history.peak.map { "peak " + VPNFormat.rate($0) }
            let latest = history.samples.last
            upload = latest.map { VPNFormat.rate($0.up) }
            download = latest.map { VPNFormat.rate($0.down) }
            averageUp = history.averageUp.map(VPNFormat.rate)
            averageDown = history.averageDown.map(VPNFormat.rate)
            if let totals = module.trafficTotals {
                sent = VPNFormat.bytes(totals.sent)
                received = VPNFormat.bytes(totals.received)
            }
            guard status == nil else { return }
            tunnel = latest?.tunnelDown.map(VPNFormat.rate)
        }

        /// "VPN off · peak 2.0 MB/s".
        var subtitle: String? {
            let parts = [status, peak].compactMap { $0 }
            return parts.isEmpty ? nil : parts.joined(separator: " · ")
        }
    }

    let model: Model

    static let downloadColor = Color.white.opacity(0.78)
    static let uploadColor = Color.white.opacity(0.42)

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            header
            SpeedGraph(history: model.history, now: model.now, dimmed: model.dimmed)
                .frame(maxHeight: .infinity)
            footer
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(.fill.quinary, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text("Overall speed")
                    .font(.system(size: 13, weight: .semibold))
                HStack(spacing: 6) {
                    // The tunnel's figure doubles as the teal's legend.
                    if let tunnel = model.tunnel {
                        Label(tunnel, systemImage: "lock.fill")
                            .labelStyle(TightLabel())
                            .foregroundStyle(model.dimmed ? AnyShapeStyle(.tertiary) : AnyShapeStyle(Palette.vpn))
                    }
                    // Beside the tunnel's figure the peak would not fit the card's width; the
                    // gridlines carry the scale.
                    if model.tunnel == nil, let subtitle = model.subtitle {
                        Text(subtitle).foregroundStyle(.tertiary)
                    }
                }
                .font(.system(size: 10, weight: .medium, design: .rounded).monospacedDigit())
                .lineLimit(1)
            }
            Spacer(minLength: 8)
            HStack(spacing: 12) {
                Current(symbol: "arrow.up", label: "Upload", value: model.upload, tint: Self.uploadColor, dimmed: model.dimmed)
                Current(symbol: "arrow.down", label: "Download", value: model.download, tint: Self.downloadColor,
                        dimmed: model.dimmed)
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 0) {
            Stat(caption: "SENT", value: model.sent ?? "\u{2013}")
            Rule()
            Stat(caption: "RECEIVED", value: model.received ?? "\u{2013}")
            Rule()
            Stat(caption: "AVG OVER WINDOW",
                 value: "\u{2191} \(model.averageUp ?? "\u{2013}")  \u{2193} \(model.averageDown ?? "\u{2013}")")
                .fixedSize(horizontal: true, vertical: false)
        }
        .frame(height: 30)
    }

    private struct TightLabel: LabelStyle {
        func makeBody(configuration: Configuration) -> some View {
            HStack(spacing: 3) {
                configuration.icon.font(.system(size: 8, weight: .bold))
                configuration.title
            }
        }
    }

    private struct Current: View {
        let symbol: String
        let label: String
        let value: String?
        let tint: Color
        let dimmed: Bool

        var body: some View {
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Image(systemName: symbol)
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(dimmed ? AnyShapeStyle(.tertiary) : AnyShapeStyle(tint))
                Text(label)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                Text(value ?? "\u{2013}")
                    .font(.system(size: 12, weight: .semibold, design: .rounded).monospacedDigit())
                    .foregroundStyle(dimmed ? AnyShapeStyle(.tertiary) : AnyShapeStyle(.primary))
                    .contentTransition(.numericText())
            }
            .lineLimit(1)
            .fixedSize()
        }
    }

    private struct Stat: View {
        let caption: String
        let value: String

        var body: some View {
            VStack(alignment: .leading, spacing: 2) {
                Text(caption)
                    .font(.system(size: 9, weight: .semibold))
                    .kerning(0.4)
                    .foregroundStyle(.tertiary)
                Text(value)
                    .font(.system(size: 12, weight: .medium, design: .rounded).monospacedDigit())
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, 10)
        }
    }

    private struct Rule: View {
        var body: some View {
            Rectangle()
                .fill(Color(nsColor: .separatorColor))
                .frame(width: 1, height: 22)
        }
    }
}

/// The curves, gridlines and average over the window.
struct SpeedGraph: View {
    let history: VPNSpeedHistory
    let now: TimeInterval
    var dimmed = false

    /// The right-hand gutter for the gridline values and the average's label.
    static let gutter: CGFloat = 46

    var body: some View {
        GeometryReader { geometry in
            let full = geometry.size
            let size = CGSize(width: max(full.width - Self.gutter, 1), height: full.height)
            let maxValue = SpeedGraphGeometry.scaleMax(peak: history.peak)
            let downs = SpeedGraphGeometry.lines(history, now: now, size: size, maxValue: maxValue, value: \.down)
            let ups = SpeedGraphGeometry.lines(history, now: now, size: size, maxValue: maxValue, value: \.up)
            let tunnelDowns = SpeedGraphGeometry.lines(history, now: now, size: size, maxValue: maxValue, share: \.tunnelDown)
            let tunnelUps = SpeedGraphGeometry.lines(history, now: now, size: size, maxValue: maxValue, share: \.tunnelUp)
            let averageY = history.averageDown.map { SpeedGraphGeometry.y(of: $0, maxValue: maxValue, height: size.height) }
            ZStack(alignment: .topLeading) {
                ForEach(Array(SpeedGraphGeometry.gridValues(maxValue: maxValue).enumerated()), id: \.offset) { _, value in
                    let y = SpeedGraphGeometry.y(of: value, maxValue: maxValue, height: size.height)
                    Path { $0.move(to: CGPoint(x: 0, y: y)); $0.addLine(to: CGPoint(x: size.width, y: y)) }
                        .stroke(Color.white.opacity(0.14), style: StrokeStyle(lineWidth: 1, dash: [3, 4]))
                    // A value whose label would sit on the average's gives way to it.
                    if averageY.map({ abs($0 - y) >= 11 }) ?? true {
                        GutterLabel(text: VPNFormat.rate(value), style: AnyShapeStyle(.tertiary))
                            .position(x: size.width + Self.gutter / 2 + 2, y: y)
                    }
                }
                Path { $0.move(to: CGPoint(x: 0, y: size.height)); $0.addLine(to: CGPoint(x: size.width, y: size.height)) }
                    .stroke(Color.white.opacity(0.2), lineWidth: 1)
                ForEach(Array(downs.enumerated()), id: \.offset) { _, line in
                    MonotoneCurve.area(line, baseline: size.height).fill(Color.white.opacity(0.1))
                    MonotoneCurve.path(line)
                        .stroke(VPNGraphCard.downloadColor, style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
                }
                ForEach(Array(ups.enumerated()), id: \.offset) { _, line in
                    MonotoneCurve.path(line)
                        .stroke(VPNGraphCard.uploadColor, style: StrokeStyle(lineWidth: 1.25, lineCap: .round, lineJoin: .round))
                }
                // The tunnel's share on top of the whole traffic.
                ForEach(Array(tunnelDowns.enumerated()), id: \.offset) { _, line in
                    MonotoneCurve.area(line, baseline: size.height).fill(Palette.vpn.opacity(0.22))
                    MonotoneCurve.path(line)
                        .stroke(Palette.vpn, style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
                }
                ForEach(Array(tunnelUps.enumerated()), id: \.offset) { _, line in
                    MonotoneCurve.path(line)
                        .stroke(Palette.vpn.opacity(0.55), style: StrokeStyle(lineWidth: 1.25, lineCap: .round, lineJoin: .round))
                }
                // A lone sample (the first second, or after a gap) shows as a dot.
                ForEach(Array((downs.filter { $0.count == 1 }.map { ($0[0], VPNGraphCard.downloadColor) }
                    + ups.filter { $0.count == 1 }.map { ($0[0], VPNGraphCard.uploadColor) }
                    + tunnelDowns.filter { $0.count == 1 }.map { ($0[0], Palette.vpn) }).enumerated()), id: \.offset) { _, dot in
                    Circle().fill(dot.1).frame(width: 4, height: 4).position(dot.0)
                }
                if let y = averageY {
                    Path { $0.move(to: CGPoint(x: 0, y: y)); $0.addLine(to: CGPoint(x: size.width, y: y)) }
                        .stroke(Color.white.opacity(0.5), style: StrokeStyle(lineWidth: 1, lineCap: .round, dash: [0.5, 3]))
                    GutterLabel(text: "avg", style: AnyShapeStyle(.secondary))
                        .position(x: size.width + Self.gutter / 2 + 2, y: y)
                }
            }
            .opacity(dimmed ? 0.45 : 1)
        }
        .accessibilityElement()
        .accessibilityLabel(history.hasTunnel ? "Speed over the last two minutes, the VPN's share on top"
                                              : "Speed over the last two minutes")
    }

    private struct GutterLabel: View {
        let text: String
        let style: AnyShapeStyle

        var body: some View {
            Text(text)
                .font(.system(size: 9, weight: .medium, design: .rounded).monospacedDigit())
                .foregroundStyle(style)
                .lineLimit(1)
                .fixedSize()
                .frame(width: SpeedGraph.gutter - 4, alignment: .trailing)
        }
    }
}

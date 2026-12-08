import SwiftUI

// Rings for every value with a fixed range (reference-screenshots.md, System stats): per CPU
// core, GPU, memory, battery charge and health, disk used, each temperature. One view,
// RingGauge; the share it draws is a plain RingValue so tests cover the mapping.

/// A value's share of its fixed range, clamped to 0...1; NaN or an empty range draws nothing.
struct RingValue: Equatable {
    /// Temperatures, in degrees Celsius: room temperature to the point macOS throttles hard.
    static let temperatureRange: ClosedRange<Double> = 20...100

    let fraction: Double

    init(_ value: Double, in range: ClosedRange<Double> = 0...1) {
        let span = range.upperBound - range.lowerBound
        guard span > 0, value.isFinite else {
            fraction = 0
            return
        }
        fraction = min(max((value - range.lowerBound) / span, 0), 1)
    }

    init(celsius: Double) {
        self.init(celsius, in: Self.temperatureRange)
    }
}

enum RingStyle {
    /// DESIGN.md's 3 pt ring stroke; a tiny row ring is thinner so its hole stays open, a
    /// large hero ring thicker so it does not read as a hairline.
    static func lineWidth(diameter: CGFloat) -> CGFloat {
        if diameter < 20 { return max(2, diameter * 0.18) }
        if diameter <= 40 { return 3 }
        return min(8, diameter * 0.07)
    }
}

/// One core's ring: its kind's shade, its load.
struct CoreRing: Equatable {
    var kind: CoreKind
    var value: RingValue
    var color: Color
}

enum CoreRings {
    /// Efficiency cores first, then performance, then any the device tree did not name.
    static func rings(_ cores: [CoreUsage]) -> [CoreRing] {
        let order: [CoreKind] = [.efficiency, .performance, .unknown]
        return order.flatMap { kind in
            cores.filter { $0.kind == kind }.map { core in
                CoreRing(kind: kind, value: RingValue(core.load.total), color: color(kind))
            }
        }
    }

    static func color(_ kind: CoreKind) -> Color {
        switch kind {
        case .efficiency: SystemHues.efficiencyCores
        case .performance: SystemHues.performanceCores
        case .unknown: Palette.cpu
        }
    }
}

/// The ring: a gray track, the arc in the hue from twelve o'clock with round caps, and
/// optional content in the hole. The arc eases to each new value.
struct RingGauge<Center: View>: View {
    let value: RingValue
    let color: Color
    let diameter: CGFloat
    @ViewBuilder var center: Center
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let width = RingStyle.lineWidth(diameter: diameter)
        ZStack {
            Circle()
                .stroke(.fill.quaternary, lineWidth: width)
            Circle()
                .trim(from: 0, to: value.fraction)
                .stroke(color, style: StrokeStyle(lineWidth: width, lineCap: .round))
                .rotationEffect(.degrees(-90))
            center
        }
        .padding(width / 2)
        .frame(width: diameter, height: diameter)
        .animation(SystemMotion.value(reduceMotion), value: value.fraction)
    }
}

extension RingGauge where Center == EmptyView {
    init(value: RingValue, color: Color, diameter: CGFloat) {
        self.init(value: value, color: color, diameter: diameter) { EmptyView() }
    }
}

/// A hero ring: the figure centred with its unit smaller, a short label under it, an optional
/// note under that (time left).
struct ValueRing: View {
    let value: RingValue
    let color: Color
    let figure: String
    let unit: String
    let label: String
    var note: String?
    var diameter: CGFloat = 64

    var body: some View {
        RingGauge(value: value, color: color, diameter: diameter) {
            VStack(spacing: 0) {
                HStack(alignment: .firstTextBaseline, spacing: 1) {
                    Text(figure)
                        .font(.system(size: diameter >= 80 ? 22 : 15, weight: .semibold, design: .rounded).monospacedDigit())
                        .modifier(AnimatedNumber(value: figure))
                    Text(unit)
                        .font(.system(size: diameter >= 80 ? 11 : 9, weight: .semibold, design: .rounded))
                        .foregroundStyle(.secondary)
                }
                Text(label)
                    .font(.system(size: diameter >= 80 ? 11 : 9, weight: .medium))
                    .foregroundStyle(.secondary)
                if let note {
                    Text(note)
                        .font(SystemLook.micro)
                        .foregroundStyle(.tertiary)
                        .modifier(AnimatedNumber(value: note))
                }
            }
            .lineLimit(1)
            .minimumScaleFactor(0.6)
            .padding(.horizontal, 4)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(label) \(figure)\(unit)")
    }
}

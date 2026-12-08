import SwiftUI

/// The volume and brightness strip inside the wide closed shape: left of the camera only the
/// symbol, right of it a short rounded bar and the number 0-100 (compact).
/// Green for volume, yellow for brightness; muted shows speaker.slash, a dim red bar and 0.
/// Fills the shape's frame, ears included; one row at the notch's height.
struct LevelStripView: View {
    let item: LevelItem
    let notchWidth: CGFloat

    static let barSize = CGSize(width: 44, height: 4)
    /// Inset from the body's outer edges, and the gap kept from the camera's edges.
    static let edgeInset: CGFloat = 7
    static let notchGap: CGFloat = 4
    static let numberWidth: CGFloat = 26

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static func symbol(for item: LevelItem) -> String {
        switch item.kind {
        case .volume: item.muted ? "speaker.slash.fill" : "speaker.wave.3.fill"
        case .brightness: "sun.max.fill"
        }
    }

    /// The symbol's variable value: the speaker's waves light with the level (the rest stay
    /// dim). Muted has no waves; sun.max.fill has no variable value (checked on macOS 27).
    static func symbolValue(for item: LevelItem) -> Double? {
        switch item.kind {
        case .volume: item.muted ? nil : min(max(item.value, 0), 1)
        case .brightness: nil
        }
    }

    static func label(for kind: LevelItem.Kind) -> String {
        switch kind {
        case .volume: "Volume"
        case .brightness: "Brightness"
        }
    }

    private var tint: Color {
        switch item.kind {
        case .volume: .green
        case .brightness: .yellow
        }
    }

    var body: some View {
        HStack(spacing: 0) {
            Image(systemName: Self.symbol(for: item), variableValue: Self.symbolValue(for: item))
                .font(.system(size: 13, weight: .semibold))
                .contentTransition(.symbolEffect(.replace))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, Self.edgeInset)

            Color.clear.frame(width: notchWidth + 2 * Self.notchGap)

            HStack(spacing: 5) {
                bar
                Text("\(item.percent)")
                    .font(.system(size: 13, weight: .semibold).monospacedDigit())
                    .contentTransition(.numericText(value: Double(item.percent)))
                    .lineLimit(1)
                    .frame(width: Self.numberWidth, alignment: .trailing)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.trailing, Self.edgeInset)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, ShellLook.earRadius)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(reduceMotion ? nil : .spring(response: 0.25, dampingFraction: 1), value: item)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(Self.label(for: item.kind)) \(item.muted ? "muted" : "\(item.percent) percent")")
    }

    private var bar: some View {
        ZStack(alignment: .leading) {
            Capsule().fill(item.muted ? Color.red.opacity(0.5) : Color.white.opacity(0.2))
            if !item.muted {
                Capsule()
                    .fill(tint)
                    .frame(width: Self.barSize.width * min(max(item.value, 0), 1))
            }
        }
        .frame(width: Self.barSize.width, height: Self.barSize.height)
    }
}

import SwiftUI

/// The Home widget and, `large`, the Timer tab: one arrangement, two scales.
/// Idle: the time, the ruler, then Start Timer, sound and stopwatch.
/// Running or paused: pause/resume and close on the left, the time and its mode on the right.
struct TimerPanelView: View {
    @Bindable var module: TimerModule
    var large = false
    @State private var preview: Int?

    private static let presets = [5, 10, 15, 25, 45]
    private let tint = Palette.timer

    private var timeSize: CGFloat { large ? 52 : 34 }
    /// The running and ringing views hold only two buttons and the time, so the time and its
    /// caption grow into the spare height. No DESIGN.md step is larger than `display` (28), so
    /// these are chosen to fill the body: 76 / 15 (`title` size) in the tab, 48 / 13 (`body`
    /// size) in the Home widget.
    private var activeTimeSize: CGFloat { large ? 76 : 48 }
    private var captionSize: CGFloat { large ? 15 : 13 }
    private var buttonSize: CGFloat { large ? 44 : 34 }

    var body: some View {
        Group {
            if module.isRinging {
                ringing
            } else if module.isActive {
                active
            } else {
                idle
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .animation(.spring(response: 0.25, dampingFraction: 1), value: module.isActive)
        .animation(.spring(response: 0.25, dampingFraction: 1), value: module.isRinging)
    }

    // MARK: States

    private var idle: some View {
        VStack(spacing: large ? 8 : 2) {
            HStack {
                Spacer(minLength: 0)
                bigTime(preview.map { TimeInterval($0 * 60) } ?? module.remaining)
            }
            MinutesDialView(
                value: module.timer.minutes,
                tint: tint,
                tickHeight: large ? 22 : 18,
                onPreview: { preview = $0 },
                onCommit: { module.setMinutes($0) }
            )
            HStack(spacing: 8) {
                CapsuleButton(title: "Start Timer", height: buttonSize, tint: tint) { module.start() }
                RoundButton(
                    symbol: module.soundOn ? "speaker.wave.2.fill" : "speaker.slash.fill",
                    label: module.soundOn ? "Sound on" : "Sound off",
                    size: buttonSize,
                    tint: module.soundOn ? tint : .secondary
                ) { module.soundOn.toggle() }
                RoundButton(symbol: "stopwatch.fill", label: "Stopwatch", size: buttonSize, tint: .secondary) {
                    module.startStopwatch()
                }
            }
            if large {
                HStack(spacing: 8) {
                    ForEach(Self.presets, id: \.self) { minutes in
                        PresetButton(minutes: minutes, selected: module.timer.minutes == minutes, tint: tint) {
                            module.setMinutes(minutes)
                        }
                    }
                    Spacer(minLength: 0)
                }
            }
        }
    }

    private var active: some View {
        HStack(alignment: .center, spacing: 8) {
            RoundButton(
                symbol: module.isRunning ? "pause.fill" : "play.fill",
                label: module.isRunning ? "Pause" : "Resume",
                size: buttonSize,
                tint: tint
            ) { module.toggle() }
            RoundButton(symbol: "xmark", label: "Close", size: buttonSize, tint: .secondary) { module.close() }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 0) {
                bigTime(text: module.displayedText, size: activeTimeSize)
                    .opacity(module.isRunning ? 1 : 0.55)
                Text(module.mode == .timer ? "Timer" : "Stopwatch")
                    .font(.system(size: captionSize, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxHeight: .infinity)
    }

    private var ringing: some View {
        HStack(alignment: .center, spacing: 8) {
            CapsuleButton(title: "Stop", symbol: "bell.slash.fill", height: buttonSize, tint: tint) { module.stopAlarm() }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 0) {
                bigTime(text: TimerModule.format(0), size: activeTimeSize)
                Text("Timer finished")
                    .font(.system(size: captionSize, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxHeight: .infinity)
    }

    private func bigTime(_ seconds: TimeInterval) -> some View { bigTime(text: TimerModule.format(seconds), size: timeSize) }

    private func bigTime(text: String, size: CGFloat) -> some View {
        Text(text)
            .font(.system(size: size, weight: .bold, design: .rounded).monospacedDigit())
            .foregroundStyle(tint)
            .contentTransition(.numericText(countsDown: module.mode == .timer))
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            // The line box hugs the digits, so the widget stays inside Home's height.
            .frame(height: size)
    }
}

private struct CapsuleButton: View {
    let title: String
    var symbol: String?
    let height: CGFloat
    let tint: Color
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let symbol { Image(systemName: symbol) }
                Text(title)
            }
            .font(.system(size: height > 40 ? 17 : 15, weight: .bold))
            .foregroundStyle(tint)
            .frame(maxWidth: .infinity)
            .frame(height: height)
            .background(Capsule().fill(hovered ? tint.opacity(0.32) : Palette.fill(tint)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .onHover { hovered = $0 }
    }
}

private struct RoundButton: View {
    let symbol: String
    let label: String
    let size: CGFloat
    let tint: Color
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .symbolRenderingMode(.hierarchical)
                .font(.system(size: size * 0.4, weight: .semibold))
                .foregroundStyle(tint)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: size, height: size)
                .background(Circle().fill(hovered ? tint.opacity(0.32) : Palette.fill(tint)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .onHover { hovered = $0 }
        .accessibilityLabel(label)
    }
}

private struct PresetButton: View {
    let minutes: Int
    let selected: Bool
    let tint: Color
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            Text("\(minutes) min")
                .font(.system(size: 12, weight: .semibold, design: .rounded).monospacedDigit())
                .foregroundStyle(selected ? tint : .secondary)
                .padding(.horizontal, 10)
                .frame(height: 26)
                .background(Capsule().fill(selected ? AnyShapeStyle(Palette.fill(tint))
                    : hovered ? AnyShapeStyle(.fill.quaternary) : AnyShapeStyle(.fill.quinary)))
        }
        .buttonStyle(.plain)
        .focusable(false)
        .onHover { hovered = $0 }
        .accessibilityLabel("\(minutes) minutes")
    }
}

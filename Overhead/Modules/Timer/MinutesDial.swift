import AppKit
import CoreGraphics
import SwiftUI

/// The dial maths: a horizontal ruler of minute ticks under a fixed centre mark. Moving the
/// ruler left (drag or two-finger swipe) brings larger minutes to the centre.
struct MinutesDial {
    var pointsPerMinute: CGFloat = 10

    /// The minutes under the centre after moving the ruler `dx` points from `start`.
    func minutes(from start: Int, dragged dx: CGFloat) -> Int {
        CountdownTimer.snap(Double(start) - Double(dx / pointsPerMinute))
    }

    /// Where `minute`'s tick sits from the centre, in points, while showing `value`.
    func offset(of minute: Int, value: Int, dragged dx: CGFloat = 0) -> CGFloat {
        CGFloat(minute - value) * pointsPerMinute + dx
    }

    static func isLabeled(_ minute: Int) -> Bool { minute % 5 == 0 }
}

/// Pointer input on the ruler, from a click-drag or a trackpad swipe, as one stream: the
/// ruler follows live and the length commits, snapped, when the gesture ends.
struct DialInput {
    enum Event: Equatable {
        case began
        /// Horizontal movement in points since the last event; positive is rightwards.
        case moved(CGFloat)
        case ended
        /// A mouse-wheel notch with no gesture phase, in lines: one line is one minute.
        case discrete(CGFloat)
    }

    enum Output: Equatable {
        case none
        case preview(minutes: Int, offset: CGFloat)
        case commit(Int)
    }

    var dial: MinutesDial
    private var dx: CGFloat?
    /// Phase-less movement, in lines, not yet worth a whole minute.
    private var pendingLines: CGFloat = 0

    /// One ruler movement from a scroll event's two axes: the larger one wins, so the usual
    /// up/down two-finger swipe moves the ruler as well as a sideways one. Up or left (negative,
    /// in the user's scrolling direction) brings larger minutes.
    static func rulerDelta(dx: CGFloat, dy: CGFloat) -> CGFloat {
        abs(dx) >= abs(dy) ? dx : dy
    }

    init(dial: MinutesDial = MinutesDial()) { self.dial = dial }

    mutating func handle(_ event: Event, value: Int) -> Output {
        switch event {
        case .began:
            dx = 0
            return .preview(minutes: value, offset: 0)
        case .moved(let delta):
            guard let current = dx else { return .none }
            dx = current + delta
            return .preview(minutes: dial.minutes(from: value, dragged: current + delta), offset: current + delta)
        case .ended:
            guard let total = dx else { return .none }
            dx = nil
            return .commit(dial.minutes(from: value, dragged: total))
        case .discrete(let lines):
            let total = pendingLines + lines
            let whole = total.rounded(.towardZero)
            pendingLines = total - whole
            return .commit(dial.minutes(from: value, dragged: whole * dial.pointsPerMinute))
        }
    }
}

/// An AppKit layer over the ruler that turns mouse drags and scroll-wheel events (a two-finger
/// trackpad swipe) into `DialInput` events. The panel never becomes key, so it accepts the
/// first mouse; scroll events go to the view under the pointer without key status.
struct DialEventCatcher: NSViewRepresentable {
    let onEvent: (DialInput.Event) -> Void

    func makeNSView(context: Context) -> CatcherView {
        let view = CatcherView()
        view.onEvent = onEvent
        return view
    }

    func updateNSView(_ view: CatcherView, context: Context) { view.onEvent = onEvent }

    final class CatcherView: NSView {
        var onEvent: (DialInput.Event) -> Void = { _ in }

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseDown(with event: NSEvent) { onEvent(.began) }
        override func mouseDragged(with event: NSEvent) { onEvent(.moved(event.deltaX)) }
        override func mouseUp(with event: NSEvent) { onEvent(.ended) }

        override func scrollWheel(with event: NSEvent) {
            // Momentum after the fingers lift is ignored: the length commits on lift.
            guard event.momentumPhase.isEmpty else { return }
            let dx = DialInput.rulerDelta(dx: event.scrollingDeltaX, dy: event.scrollingDeltaY)
            if event.phase.isEmpty {
                if dx != 0 { onEvent(.discrete(event.hasPreciseScrollingDeltas ? dx / 10 : dx)) }
                return
            }
            if event.phase.contains(.began) { onEvent(.began) }
            if event.phase.contains(.changed), dx != 0 { onEvent(.moved(dx)) }
            if event.phase.contains(.ended) || event.phase.contains(.cancelled) { onEvent(.ended) }
        }
    }
}

/// The ruler: minute numbers above evenly spaced ticks, a fixed white indicator with a small
/// tinted triangle, everything fading towards both edges.
struct MinutesDialView: View {
    let value: Int
    var dial = MinutesDial()
    var tint: Color = Palette.timer
    var tickHeight: CGFloat = 22
    var onPreview: (Int?) -> Void = { _ in }
    let onCommit: (Int) -> Void

    @State private var input = DialInput()
    @State private var offset: CGFloat = 0
    @State private var previewed: Int?

    private let labelHeight: CGFloat = 14

    var body: some View {
        GeometryReader { geo in
            let mid = geo.size.width / 2
            let centred = previewed ?? value
            ZStack(alignment: .topLeading) {
                ZStack(alignment: .topLeading) {
                    ForEach(Array(CountdownTimer.minuteRange), id: \.self) { minute in
                        let x = mid + dial.offset(of: minute, value: value, dragged: offset)
                        if x > -20, x < geo.size.width + 20 {
                            Capsule()
                                .fill(tint)
                                .frame(width: 2, height: tickHeight)
                                .position(x: x, y: labelHeight + 2 + tickHeight / 2)
                            if MinutesDial.isLabeled(minute) {
                                let near = abs(minute - centred) <= 2
                                Text("\(minute)")
                                    .font(.system(size: 12, weight: near ? .bold : .semibold, design: .rounded).monospacedDigit())
                                    .foregroundStyle(near ? Color.white : tint)
                                    .fixedSize()
                                    .position(x: x, y: labelHeight / 2)
                            }
                        }
                    }
                }
                .mask(LinearGradient(
                    stops: [.init(color: .clear, location: 0), .init(color: .black.opacity(0.35), location: 0.12),
                            .init(color: .black, location: 0.42), .init(color: .black, location: 0.58),
                            .init(color: .black.opacity(0.35), location: 0.88), .init(color: .clear, location: 1)],
                    startPoint: .leading, endPoint: .trailing
                ))
                Capsule()
                    .fill(Color.white)
                    .frame(width: 2.5, height: tickHeight + 8)
                    .position(x: mid, y: labelHeight + 2 + tickHeight / 2)
                Triangle()
                    .fill(tint)
                    .frame(width: 9, height: 6)
                    .position(x: mid, y: labelHeight + 2 + tickHeight + 9)
            }
            .overlay(DialEventCatcher { handle($0) })
        }
        .frame(height: labelHeight + tickHeight + 12)
        .accessibilityElement()
        .accessibilityLabel("Timer length")
        .accessibilityValue("\(value) minutes")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: onCommit(CountdownTimer.snap(Double(value + 1)))
            case .decrement: onCommit(CountdownTimer.snap(Double(value - 1)))
            @unknown default: break
            }
        }
    }

    private func handle(_ event: DialInput.Event) {
        switch input.handle(event, value: value) {
        case .none: break
        case .preview(let minutes, let dx):
            offset = dx
            previewed = minutes
            onPreview(minutes)
        case .commit(let minutes):
            offset = 0
            previewed = nil
            onPreview(nil)
            onCommit(minutes)
        }
    }
}

private struct Triangle: Shape {
    func path(in rect: CGRect) -> Path {
        Path { p in
            p.move(to: CGPoint(x: rect.midX, y: rect.minY))
            p.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
            p.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
            p.closeSubpath()
        }
    }
}

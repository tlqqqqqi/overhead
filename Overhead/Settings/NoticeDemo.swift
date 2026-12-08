import SwiftUI

/// What a notice looks like in the closed notch, for its demo in Notch & Notices: shoulder
/// content, a peek or the level strip, drawn with the shell's own views.
enum NoticeDemo {
    case shoulder(ShoulderContent)
    case peek(PeekItem)
    case level(LevelItem)

    /// A sample for each notice the modules declare today; an unknown notice shows as a peek
    /// with its module's symbol and hue, a live one in the shoulders.
    static func demo(for notice: Notice, moduleID: String) -> NoticeDemo {
        switch notice.id {
        case "timer.live":
            return .shoulder(ShoulderContent(lead: .ring(progress: 0.62), trail: .value("24:59"), tint: Palette.timer))
        case "timer.finished":
            return .peek(PeekItem(key: "demo", text: "Timer finished", symbol: "timer", tint: Palette.timer))
        case "agents.approval":
            return .peek(PeekItem(key: "demo", text: "Claude wants to run git push", symbol: "hand.raised.fill",
                                  tint: Palette.agentApproval))
        case "agents.started":
            return .peek(PeekItem(key: "demo", text: "Claude started in overhead", symbol: "play.circle.fill",
                                  tint: Palette.claude))
        case "agents.finished":
            return .peek(PeekItem(key: "demo", text: "Claude finished in overhead", symbol: "checkmark.circle.fill",
                                  tint: Palette.claude))
        case "focus.changed":
            return .peek(PeekItem(key: "demo", text: "Do Not Disturb on", symbol: "moon.fill", tint: .indigo))
        case "music.nowPlaying":
            return .shoulder(ShoulderContent(lead: .artwork(), trail: .waveform(), tint: Palette.music, compactShowsValue: false))
        case "music.trackChanged":
            return .peek(PeekItem(key: "demo", text: "Midnight City - M83", symbol: "music.note"))
        case "system.alert":
            return .shoulder(ShoulderContent(lead: .symbol("cpu"), trail: .value("92%"), tint: Palette.warning,
                                             alertDot: true, oneSided: true))
        case "system.alert.peek":
            return .peek(PeekItem(key: "demo", text: "CPU above 85% for 3 minutes", symbol: "exclamationmark.triangle.fill",
                                  tint: .orange))
        case "system.battery":
            return .peek(PeekItem(key: "demo", text: "Battery at 15%", symbol: "exclamationmark.triangle.fill", tint: .orange))
        case "vpn.dropped":
            return .shoulder(ShoulderContent(lead: .symbol("lock.open.fill"), trail: .value("VPN off"), tint: .red,
                                             oneSided: true))
        case "vpn.dropped.peek":
            return .peek(PeekItem(key: "demo", text: "VPN dropped - Happ", symbol: "lock.open.fill", tint: .red))
        case "calendar.meetingSoon":
            return .peek(PeekItem(key: "demo", text: "Design review in 10 min", symbol: "calendar", tint: Palette.calendar))
        case "calendar.meetingNow":
            return .peek(PeekItem(key: "demo", text: "Design review now", symbol: "calendar", tint: Palette.calendar))
        case "shelf.download":
            return .shoulder(ShoulderContent(lead: .ring(progress: 0.4), trail: .value("40%"), tint: Palette.download))
        case "shelf.conversion":
            return .shoulder(ShoulderContent(lead: .ring(progress: 0.7), trail: .value("70%"), tint: Palette.shelf))
        case "shelf.downloaded":
            return .peek(PeekItem(key: "demo", text: "Downloaded Sunset timelapse.mp4", symbol: ShelfSymbols.downloaded,
                                  tint: .green))
        case "shelf.downloadFailed":
            return .peek(PeekItem(key: "demo", text: "Download failed", symbol: ShelfSymbols.problem, tint: .orange))
        case "shelf.converted":
            return .peek(PeekItem(key: "demo", text: "Converted to PDF", symbol: ShelfSymbols.converted, tint: .green))
        case "shelf.conversionFailed":
            return .peek(PeekItem(key: "demo", text: "Conversion failed", symbol: ShelfSymbols.problem, tint: .orange))
        case "bluetooth.connected":
            return .peek(PeekItem(key: "demo", text: "AirPods connected", symbol: "airpods", tint: .white, ring: 0.8))
        case "bluetooth.low":
            return .peek(PeekItem(key: "demo", text: "AirPods: left bud low", symbol: "airpods", tint: .orange, ring: 0.08))
        case "level.volume":
            return .level(LevelItem(kind: .volume, value: 0.62))
        case "level.brightness":
            return .level(LevelItem(kind: .brightness, value: 0.48))
        default:
            let look = ModuleAppearance.of(moduleID)
            switch notice.kind {
            case .live:
                return .shoulder(ShoulderContent(lead: .symbol(look.symbol), trail: nil, tint: look.hue))
            case .peek:
                return .peek(PeekItem(key: "demo", text: notice.title, symbol: look.symbol, tint: look.hue))
            case .level:
                return .level(LevelItem(kind: .volume, value: 0.62))
            }
        }
    }
}

/// A mini notch that loops a notice in and out, drawn at full shell size with the shell's own
/// shape, shoulder, peek and level views, then scaled down. The shape grows before the content
/// shows and the content leaves before the shape shrinks, and the content is clipped to the
/// shape, so nothing shows outside the black. Dimmed and still when its switch is off;
/// still (shown) under Reduce Motion.
struct NoticeDemoView: View {
    /// Where the loop is: the shape open or closed, the content shown or not.
    struct Phase: Equatable, CustomStringConvertible {
        var shapeOpen: Bool
        var contentShown: Bool

        static let shown = Phase(shapeOpen: true, contentShown: true)
        static let hidden = Phase(shapeOpen: false, contentShown: false)

        var description: String { "shape \(shapeOpen ? "open" : "closed"), content \(contentShown ? "shown" : "hidden")" }
    }

    /// One move of the loop: animate to `phase` on `curve`, then hold for `hold` seconds before
    /// the next.
    struct Step: Equatable, CustomStringConvertible {
        enum Curve: Equatable { case shapeOpen, shapeClose, contentIn, contentOut }

        var phase: Phase
        var curve: Curve
        var hold: Double

        var description: String { "\(curve) to \(phase), hold \(hold)" }
    }

    /// The content's fade out, as quick as the shell's removal.
    static let contentOutDuration = 0.15

    /// The loop, from shown back to shown: the content fades out, then the shape closes; the
    /// shape grows and settles, then the content fades in and holds.
    static func loop(motion: MotionPreset) -> [Step] {
        [
            Step(phase: Phase(shapeOpen: true, contentShown: false), curve: .contentOut, hold: contentOutDuration + 0.05),
            Step(phase: .hidden, curve: .shapeClose, hold: 1.0),
            Step(phase: Phase(shapeOpen: true, contentShown: false), curve: .shapeOpen, hold: motion.shapeChange.response),
            Step(phase: .shown, curve: .contentIn, hold: 1.8),
        ]
    }

    let demo: NoticeDemo
    let isOn: Bool
    var animates = true
    var motion: MotionPreset = .default
    /// The phase drawn when not looping.
    var still: Phase = .shown

    /// About 1.5 times the first demos (0.42).
    static let scale: CGFloat = 0.63
    /// The shell area drawn: the widest shape (a peek) and its height.
    private static let canvas = CGSize(width: ShellLook.peekWidth + 2 * ShellLook.earRadius + 8,
                                       height: notchSize.height + ShellLook.peekExtraHeight)
    static let size = CGSize(width: canvas.width * scale, height: canvas.height * scale)
    /// The MacBook Air's notch.
    private static let notchSize = CGSize(width: 185, height: 32)
    /// The notch, centred in the canvas.
    static let notch = CGRect(x: (canvas.width - notchSize.width) / 2, y: 0,
                              width: notchSize.width, height: notchSize.height)

    /// The shape's metrics for a demo, open or closed down to the bare notch.
    static func metrics(for demo: NoticeDemo, open: Bool) -> ShapeMetrics {
        guard open else { return ShapeMetrics(bodyFrame: notch, bottomRadius: ShellLook.closedRadius, earRadius: 0) }
        switch demo {
        case .shoulder:
            return ShellLook.metrics(for: .closed, notch: notch, live: LiveLayout(shoulders: .single(.timer)))
        case .peek(let item):
            return ShellLook.metrics(for: .peek(item), notch: notch)
        case .level(let item):
            return ShellLook.metrics(for: .level(item), notch: notch)
        }
    }

    /// The black shape as drawn, in the unscaled canvas.
    static func shape(for demo: NoticeDemo, open: Bool) -> Path {
        let metrics = metrics(for: demo, open: open)
        return NotchShape(bottomRadius: metrics.bottomRadius, earRadius: metrics.earRadius)
            .path(in: metrics.bodyFrame.insetBy(dx: -metrics.earRadius, dy: 0))
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var phase = Phase.shown

    private var looping: Bool { animates && isOn && !reduceMotion }
    private var notch: CGRect { Self.notch }
    private var shown: Bool { looping ? phase.shapeOpen : still.shapeOpen }
    private var contentShown: Bool { looping ? phase.contentShown : still.contentShown }

    var body: some View {
        let metrics = Self.metrics(for: demo, open: shown)
        ZStack(alignment: .topLeading) {
            shape(metrics)
                .foregroundStyle(.black)
            ZStack(alignment: .topLeading) {
                if contentShown {
                    content
                        .transition(.opacity)
                }
            }
            .frame(width: Self.canvas.width, height: Self.canvas.height, alignment: .topLeading)
            // The same shape on the same animation, so even mid-spring nothing shows outside it.
            .mask(alignment: .topLeading) { shape(metrics) }
        }
        .frame(width: Self.canvas.width, height: Self.canvas.height, alignment: .topLeading)
        .scaleEffect(Self.scale, anchor: .topLeading)
        .frame(width: Self.size.width, height: Self.size.height, alignment: .topLeading)
        .opacity(isOn ? 1 : 0.35)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .task(id: looping) {
            guard looping else {
                phase = .shown
                return
            }
            // Shown holds first, then each step animates in and holds. Read each round, so a
            // new motion preset applies.
            var hold = Self.loop(motion: motion).last?.hold ?? 1
            while !Task.isCancelled {
                for step in Self.loop(motion: motion) {
                    try? await Task.sleep(for: .seconds(hold))
                    guard !Task.isCancelled else { return }
                    withAnimation(animation(step.curve)) { phase = step.phase }
                    hold = step.hold
                }
            }
        }
    }

    /// The black shape at its place in the canvas.
    private func shape(_ metrics: ShapeMetrics) -> some View {
        let body = metrics.bodyFrame
        return NotchShape(bottomRadius: metrics.bottomRadius, earRadius: metrics.earRadius)
            .frame(width: body.width + 2 * metrics.earRadius, height: body.height)
            .offset(x: body.minX - metrics.earRadius, y: body.minY)
    }

    private func animation(_ curve: Step.Curve) -> Animation {
        switch curve {
        case .shapeOpen: motion.shapeChange.animation
        case .shapeClose: motion.shapeClose.animation
        case .contentIn: motion.content.animation
        case .contentOut: .easeOut(duration: Self.contentOutDuration)
        }
    }

    private var shownMetrics: ShapeMetrics { Self.metrics(for: demo, open: true) }

    @ViewBuilder
    private var content: some View {
        switch demo {
        case .shoulder(let content):
            let left = CGRect(x: notch.minX - ShellLook.shoulderWidth, y: 0, width: ShellLook.shoulderWidth, height: notch.height)
            let right = CGRect(x: notch.maxX, y: 0, width: ShellLook.shoulderWidth, height: notch.height)
            if !content.oneSided {
                ShoulderItem(content: content, part: .lead, outerEdge: .leading)
                    .frame(width: left.width, height: left.height)
                    .offset(x: left.minX, y: left.minY)
            }
            ShoulderItem(content: content, part: content.oneSided ? .compact : .trail, outerEdge: .trailing)
                .frame(width: right.width, height: right.height)
                .offset(x: right.minX, y: right.minY)
        case .peek(let item):
            let body = shownMetrics.bodyFrame
            PeekContent(item: item)
                .padding(.top, notch.height)
                .padding(.horizontal, ShellLook.earRadius + 16)
                .frame(width: body.width + 2 * ShellLook.earRadius, height: body.height)
                .offset(x: body.minX - ShellLook.earRadius, y: body.minY)
        case .level(let item):
            let body = shownMetrics.bodyFrame
            LevelStripView(item: item, notchWidth: notch.width)
                .frame(width: body.width + 2 * ShellLook.earRadius, height: body.height)
                .offset(x: body.minX - ShellLook.earRadius, y: body.minY)
        }
    }
}

/// The motion preset's small looping preview: the black notch opening and closing on the
/// preset's springs, on the group's own plain surface (the black notch must show). Still
/// and open under Reduce Motion.
struct MotionPreview: View {
    let preset: MotionPreset

    static let height: CGFloat = 96
    private static let closed = CGSize(width: 90, height: 14)
    private static let open = CGSize(width: 300, height: 62)

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isOpen = false

    var body: some View {
        let size = isOpen || reduceMotion ? Self.open : Self.closed
        NotchShape(bottomRadius: isOpen || reduceMotion ? 16 : 7, earRadius: 6)
            .fill(.black)
            .frame(width: size.width + 12, height: size.height)
            .shadow(color: .black.opacity(0.35), radius: 8, y: 4)
            .frame(maxWidth: .infinity, minHeight: Self.height, maxHeight: Self.height, alignment: .top)
            .accessibilityElement()
            .accessibilityLabel("Preview of the \(preset.name) animation")
            .task(id: reduceMotion ? "still" : preset.id) {
                guard !reduceMotion else { return }
                isOpen = false
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(isOpen ? 1.4 : 0.9))
                    guard !Task.isCancelled else { return }
                    withAnimation(isOpen ? preset.shapeClose.animation : preset.shapeOpen.animation) { isOpen.toggle() }
                }
            }
    }
}

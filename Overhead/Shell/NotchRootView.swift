import SwiftUI

/// Renders the shell from `PanelController`: the black notch shape for closed, peek and open,
/// the glass pill under the open body, and placeholder content. Fills the whole clear panel;
/// only the drawn shapes take hover and clicks.
struct NotchRootView: View {
    let controller: PanelController
    /// The preset chosen in Settings; felt on the next open or change.
    var motion: MotionPreset { controller.motion }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The small menu open in the open body: the gear's or the bolt's.
    enum OpenMenu { case gear, keepAwake, keepAwakeTimes }
    @State var openMenu: OpenMenu?
    private var gearMenuOpen: Bool { openMenu == .gear }
    private var keepAwakeMenuOpen: Bool { openMenu == .keepAwake || openMenu == .keepAwakeTimes }

    /// The panel's own coordinate space (top-left origin), shared with the edit footprint.
    static let space = "panel"

    var body: some View {
        ZStack(alignment: .topLeading) {
            if let notch = controller.notchInPanel {
                shell(notch: notch)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .coordinateSpace(.named(Self.space))
        .onChange(of: controller.shell.state) {
            // The shape changed under a possibly still pointer.
            controller.recheckPointer()
            if controller.shell.state != .open { openMenu = nil }
        }
        .onChange(of: controller.live) {
            // A shoulder or the island appeared or left under a possibly still pointer.
            controller.recheckPointer()
        }
    }

    @ViewBuilder
    private func shell(notch: CGRect) -> some View {
        let state = controller.shell.state
        let live = controller.live
        let openSize = controller.openSize
        let metrics = ShellLook.metrics(for: state, notch: notch, live: live, openSize: openSize)
        let body = metrics.bodyFrame
        let shape = NotchShape(bottomRadius: metrics.bottomRadius, earRadius: metrics.earRadius)

        shape
            .fill(.black)
            .overlay { content(for: state, notch: notch).clipShape(shape) }
            .frame(width: body.width + 2 * metrics.earRadius, height: body.height)
            .contentShape(shape)
            .onContinuousHover(coordinateSpace: .named(Self.space)) { phase in
                hover(phase)
            }
            .offset(x: body.minX - metrics.earRadius, y: body.minY)
            .animation(shapeAnimation(for: state), value: state)
            .animation(changeAnimation, value: live)
            .animation(changeAnimation, value: openSize)

        if state == .closed {
            liveItems(notch: notch, live: live)
        }

        if state == .open {
            let pill = ShellLook.pillFrame(under: body, width: controller.pillWidth)
            SectionPill(controller: controller)
                .fixedSize()
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { controller.pillWidth = $0 }
                .frame(width: pill.width, height: pill.height)
                .onContinuousHover(coordinateSpace: .named(Self.space)) { phase in
                    hover(phase)
                }
                .offset(x: pill.minX, y: pill.minY)
                .animation(changeAnimation, value: openSize)
                .transition(.opacity.animation(contentAnimation))

            // Done sits outside the pill, 8 pt past its end, never over a tab (an
            // overlay's alignment guide was ignored and put it on the last tab).
            if controller.isEditing {
                doneButton
                    .frame(height: pill.height)
                    .offset(x: pill.maxX + Self.doneGap, y: pill.minY)
                    .animation(changeAnimation, value: openSize)
                    .transition(.opacity.animation(contentAnimation))
            }

            if controller.isEditing, let chooser = controller.editChooser {
                chooserView(chooser)
            }
        }
    }

    /// Air between the pill's end and Done.
    static let doneGap: CGFloat = 8

    /// Done ends edit mode; a floating control outside the body, so system glass (DESIGN.md).
    private var doneButton: some View {
        Button("Done") { controller.endEditing(.done) }
            .buttonStyle(.glass)
            .font(.system(size: 13, weight: .semibold))
            .fixedSize()
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.space)) } action: {
                controller.editFootprint[.done] = $0
            }
            .onContinuousHover(coordinateSpace: .named(Self.space)) { phase in hover(phase) }
    }

    /// A + list, under its + (above it when the panel has no room below).
    @ViewBuilder
    private func chooserView(_ chooser: EditChooser) -> some View {
        let anchorPart: EditPart = chooser == .tabs ? .tabPlus : .widgetPlus
        if let anchor = controller.editFootprint[anchorPart] {
            let choices: [EditChoice] = switch chooser {
            case .tabs: controller.hiddenSections.map { EditChoice(id: $0.id.rawValue, title: $0.title, symbol: $0.symbol) }
            case .widgets: controller.hiddenWidgets
            }
            let size = CGSize(width: EditChooserView.width, height: EditChooserView.height(for: chooser, choices: choices))
            let below = anchor.maxY + 6
            let y = below + size.height <= ShellLook.panelHeight ? below : anchor.minY - 6 - size.height
            let x = min(max(anchor.maxX - size.width, 4), anchor.maxX)
            EditChooserView(kind: chooser, choices: choices) { id in
                switch chooser {
                case .tabs: controller.restoreTab(SectionID(id))
                case .widgets: controller.restoreWidget(id)
                }
            }
            .onChange(of: CGRect(x: x, y: y, width: size.width, height: size.height), initial: true) { _, rect in
                controller.editFootprint[.chooser] = rect
            }
            .onDisappear { controller.editFootprint[.chooser] = nil }
            .onContinuousHover(coordinateSpace: .named(Self.space)) { phase in hover(phase) }
            .offset(x: x, y: y)
            .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .top)).animation(.easeOut(duration: 0.15)))
        }
    }

    /// Shoulder contents beside the camera and the island capsule, while closed.
    @ViewBuilder
    private func liveItems(notch: CGRect, live: LiveLayout) -> some View {
        if let frames = ShellLook.shoulderFrames(notch: notch, live: live) {
            let placed = ShoulderPlacement.parts(for: live.shoulders) { controller.shoulderContent[$0]?.oneSided == true }
            ForEach(placed, id: \.slot) { item in
                shoulder(item.kind, part: item.part, slot: item.slot, frame: item.slot == .left ? frames.left : frames.right)
            }
        }
        if let island = ShellLook.islandFrame(notch: notch, live: live), let kind = live.island {
            item(kind, part: .lead, slot: .island)
                .frame(width: island.width, height: island.height)
                .background(Capsule().fill(.black))
                .contentShape(Capsule())
                .onContinuousHover(coordinateSpace: .named(Self.space)) { phase in hover(phase) }
                .offset(x: island.minX, y: island.minY)
                .transition(.opacity.animation(changeAnimation))
        }
    }

    private func shoulder(_ kind: FeatureKind, part: ShoulderItem.Part, slot: LiveSlot, frame: CGRect) -> some View {
        item(kind, part: part, slot: slot)
            .frame(width: frame.width, height: frame.height)
            // Hit-testable only while its action shows; it then covers the shape's own hover.
            .onContinuousHover(coordinateSpace: .named(Self.space)) { phase in hover(phase) }
            .offset(x: frame.minX, y: frame.minY)
    }

    /// A slot's content, with its hover action when the pointer is on it.
    private func item(_ kind: FeatureKind, part: ShoulderItem.Part, slot: LiveSlot) -> ShoulderItem {
        let revealed = controller.hoverAction.flatMap { $0.slot == slot ? $0.action : nil }
        return ShoulderItem(
            content: controller.shoulderContent[kind],
            part: part,
            outerEdge: slot == .left ? .leading : .trailing,
            action: revealed,
            perform: { controller.performHoverAction() }
        )
    }

    @ViewBuilder
    private func content(for state: ShellMachine.State, notch: CGRect) -> some View {
        switch state {
        case .closed:
            EmptyView()
        case .level(let item):
            // Updates in place: one view for every level, so the bar and number animate.
            LevelStripView(item: item, notchWidth: notch.width)
                .id("level")
                .transition(contentTransition)
        case .peek(let item):
            PeekContent(item: item)
                .padding(.top, notch.height)
                .padding(.horizontal, ShellLook.earRadius + 16)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .transition(contentTransition)
        case .open:
            ZStack(alignment: .topLeading) {
                if let section = controller.selectedSection {
                    section.content()
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .id(section.id)
                        .transition(sectionTransition)
                }
            }
            .padding(.top, notch.height + 8)
            .padding(.bottom, 12)
            .padding(.horizontal, ShellLook.earRadius + 16)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .animation(contentAnimation, value: controller.selection.selected)
            .overlay(alignment: .topTrailing) { gear(notch: notch) }
            .transition(contentTransition)
        }
    }

    /// From the open body's edge to the gear.
    private static let gearInset: CGFloat = 12
    /// Between the gear, the bolt and the Update button.
    private static let gearSpacing: CGFloat = 6
    /// What "Update failed", the longest word on the button, needs beside the camera.
    private static let updateButtonRoom: CGFloat = 116

    /// The gear beside the camera, top right of the open body, and its menu (GearMenuItem).
    /// Hidden while editing, where Done takes its place.
    @ViewBuilder
    private func gear(notch: CGRect) -> some View {
        if !controller.isEditing {
            ZStack(alignment: .topTrailing) {
                if openMenu != nil {
                    // A click anywhere else in the body closes the menu.
                    Color.clear
                        .contentShape(Rectangle())
                        .onTapGesture { openMenu = nil }
                }
                let bolt = controller.selection.selected == .home ? controller.keepAwake : nil
                let side = (controller.openSize.width - notch.width) / 2
                let taken: CGFloat = bolt == nil ? 24 : 24 + Self.gearSpacing + 24
                if let updater = controller.updater {
                    let room = side - Self.gearInset - taken
                    // Beside the narrowest Home's gear and bolt there is no room at all: it goes
                    // to the camera's other side.
                    let isLeft = room < Self.gearSpacing + 24
                    UpdateButton(updater: updater, compact: (isLeft ? side - Self.gearInset : room) < Self.updateButtonRoom) { controller.openSettings?() }
                        .padding(.top, (notch.height - 24) / 2)
                        .padding(isLeft ? .leading : .trailing, ShellLook.earRadius + Self.gearInset + (isLeft ? 0 : taken + Self.gearSpacing))
                        .frame(maxWidth: .infinity, alignment: isLeft ? .leading : .trailing)
                }
                if let bolt {
                    VStack(alignment: .trailing, spacing: 4) {
                        KeepAwakeButton(keepAwake: bolt, isOpen: keepAwakeMenuOpen) {
                            openMenu = keepAwakeMenuOpen ? nil : .keepAwake
                        }
                        if keepAwakeMenuOpen {
                            KeepAwakeMenu(
                                keepAwake: bolt, hasRoomForTwo: controller.openSize.width >= 2 * KeepAwakeMenu.width + 100,
                                showsTimes: Binding { openMenu == .keepAwakeTimes } set: { openMenu = $0 ? .keepAwakeTimes : .keepAwake }
                            ) { openMenu = nil }
                                .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .topTrailing)).animation(.easeOut(duration: 0.15)))
                        }
                    }
                    .padding(.top, (notch.height - 24) / 2)
                    .padding(.trailing, ShellLook.earRadius + Self.gearInset + 24 + Self.gearSpacing)
                }
                VStack(alignment: .trailing, spacing: 4) {
                    Button {
                        openMenu = gearMenuOpen ? nil : .gear
                    } label: {
                        Image(systemName: "gearshape")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(gearMenuOpen ? .primary : .secondary)
                            .frame(width: 24, height: 24)
                            .background(Circle().fill(gearMenuOpen ? AnyShapeStyle(.fill.quaternary) : AnyShapeStyle(.clear)))
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Settings")
                    if gearMenuOpen {
                        VStack(alignment: .leading, spacing: 0) {
                            ForEach(GearMenuItem.allCases, id: \.self) { item in
                                if item == .quit { Divider().padding(.vertical, 4).padding(.horizontal, 6) }
                                ChooserRow(title: item.title, shortcut: item.shortcut) {
                                    openMenu = nil
                                    choose(item)
                                }
                            }
                        }
                        .menuPanel(width: 200)
                        .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .topTrailing)).animation(.easeOut(duration: 0.15)))
                    }
                }
                .padding(.top, (notch.height - 24) / 2)
                .padding(.trailing, ShellLook.earRadius + Self.gearInset)
            }
        }
    }

    private func choose(_ item: GearMenuItem) {
        switch item {
        case .editTabs: controller.beginEditing()
        case .settings: controller.openSettings?()
        case .quit: NSApplication.shared.terminate(nil)
        }
    }

    private func hover(_ phase: HoverPhase) {
        switch phase {
        case .active(let location): controller.pointerMoved(to: location)
        case .ended: controller.recheckPointer()
        }
    }

    // MARK: Motion (DESIGN.md, Motion)

    private func shapeAnimation(for state: ShellMachine.State) -> Animation {
        if reduceMotion { return .easeInOut(duration: 0.2) }
        switch state {
        case .open: return motion.shapeOpen.animation
        case .closed: return motion.shapeClose.animation
        case .peek, .level: return motion.shapeChange.animation
        }
    }

    private var changeAnimation: Animation {
        reduceMotion ? .easeInOut(duration: 0.2) : motion.shapeChange.animation
    }

    private var contentAnimation: Animation {
        reduceMotion ? .easeInOut(duration: 0.2) : motion.content.animation
    }

    /// The new section slides 24 pt in from the side of its pill position; the old one leaves
    /// the other way (DESIGN.md, Section switch).
    private var sectionTransition: AnyTransition {
        let sign: CGFloat = switch controller.selection.direction {
        case .forward: 1
        case .backward: -1
        case .none: 0
        }
        if reduceMotion || sign == 0 { return .opacity }
        return .asymmetric(
            insertion: .offset(x: 24 * sign).combined(with: .opacity),
            removal: .offset(x: -24 * sign).combined(with: .opacity)
        )
    }

    /// Content reveals just after the shape starts growing and leaves quickly before it shrinks.
    private var contentTransition: AnyTransition {
        if reduceMotion { return .opacity.animation(.easeInOut(duration: 0.2)) }
        let insertion = AnyTransition.opacity
            .combined(with: .scale(scale: 0.96, anchor: .top))
            .animation(motion.content.animation.delay(0.06))
        let removal = AnyTransition.opacity.animation(.easeOut(duration: 0.15))
        return .asymmetric(insertion: insertion, removal: removal)
    }
}

/// A peek's row: a logo or symbol, the text, an agent's trailing symbol, and an optional
/// battery ring at the right.
struct PeekContent: View {
    let item: PeekItem

    var body: some View {
        HStack(spacing: 8) {
            if let logo = item.logo {
                // A logo leads and the symbol (an agent's tick) trails, both larger.
                Image(logo.name)
                    .renderingMode(logo.template ? .template : .original)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .foregroundStyle(.primary)
                    .frame(width: 20, height: 20)
            }
            if item.logo == nil, let symbol = item.symbol {
                Image(systemName: symbol)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(item.tint)
            }
            Text(item.text)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            if item.logo != nil, let symbol = item.symbol {
                Image(systemName: symbol)
                    .font(.system(size: 19, weight: .semibold))
                    .foregroundStyle(item.tint)
            }
            if let ring = item.ring {
                Spacer(minLength: 8)
                BatteryRing(level: ring)
            }
        }
    }
}

/// A peek's battery ring with the percentage inside, like the macOS battery pill:
/// green, orange at 20% and below; within the notch height.
struct BatteryRing: View {
    let level: Double

    static let size: CGFloat = 24
    static let lineWidth: CGFloat = 2.5

    static func text(for level: Double) -> String {
        "\(Int((min(max(level, 0), 1) * 100).rounded()))"
    }

    var body: some View {
        ProgressRing(progress: level, tint: PeekItem.ringTint(for: level), size: Self.size, lineWidth: Self.lineWidth)
            .overlay {
                Text(Self.text(for: level))
                    .font(.system(size: 9, weight: .semibold, design: .rounded).monospacedDigit())
                    .foregroundStyle(.white)
                    .minimumScaleFactor(0.8)
                    .lineLimit(1)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Battery \(Self.text(for: level))%")
    }
}

/// One shoulder's content (DESIGN.md, Shoulder item): the lead (13 pt symbol or a 20 pt artwork
/// tile), the trail (12 pt tabular value, sound bars or a symbol), or the compact form.
struct ShoulderItem: View {
    enum Part { case lead, trail, compact }

    let content: ShoulderContent?
    let part: Part
    let outerEdge: HorizontalEdge
    /// The hover action shown in place of the content (DESIGN.md, Hover action).
    var action: ShoulderAction?
    var perform: () -> Void = {}

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            display.opacity(action == nil ? 1 : 0)
            if let action {
                Button(action: perform) {
                    Image(systemName: action.symbol)
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(.white)
                        .contentTransition(.symbolEffect(.replace))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(action.label)
                .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.8)))
            }
        }
        .animation(.easeInOut(duration: 0.3), value: action?.symbol)
        .allowsHitTesting(action != nil)
    }

    @ViewBuilder
    private var display: some View {
        if let content {
            HStack(spacing: 4) {
                switch part {
                case .lead:
                    lead(content)
                case .trail:
                    ZStack {
                        if let trail = content.trail {
                            self.trail(trail, tint: content.tint)
                                .id(trail.kind)
                                .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.6)))
                        }
                    }
                    // Bars to pause and back cross-fade on a soft spring.
                    .animation(reduceMotion ? .easeInOut(duration: 0.2) : .spring(response: 0.4, dampingFraction: 0.85), value: content.trail?.kind)
                case .compact:
                    lead(content)
                    if content.compactShowsValue, case .value(let value)? = content.trail {
                        valueText(value)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay(alignment: outerEdge == .leading ? .topLeading : .topTrailing) {
                if content.alertDot {
                    Circle().fill(.orange).frame(width: 6, height: 6).padding(5)
                }
            }
            .transition(.opacity)
        }
    }

    @ViewBuilder
    private func lead(_ content: ShoulderContent) -> some View {
        switch content.lead {
        case .symbol(let name):
            Image(systemName: name)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(content.tint)
        case .ring(let progress):
            HStack(spacing: 3) {
                ProgressRing(progress: progress, tint: content.tint)
                if let count = content.count {
                    CountBadge(count: count, tint: content.tint)
                        .transition(reduceMotion ? .opacity : .scale.combined(with: .opacity))
                }
            }
            .animation(reduceMotion ? .easeInOut(duration: 0.2) : .spring(response: 0.3, dampingFraction: 0.8), value: content.count)
        case .image(let name, let template):
            assetImage(name, template: template, tint: content.tint)
        case .artwork(let artwork):
            if let artwork {
                Image(nsImage: artwork.image)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fill)
                    .frame(width: 20, height: 20)
                    .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
            } else {
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(.white.opacity(0.14))
                    .frame(width: 20, height: 20)
                    .overlay {
                        Image(systemName: "music.note").font(.system(size: 10, weight: .bold)).foregroundStyle(.secondary)
                    }
            }
        }
    }

    @ViewBuilder
    private func trail(_ trail: ShoulderContent.Trail, tint: Color) -> some View {
        switch trail {
        case .value(let value):
            valueText(value)
        case .waveform(let levels):
            SoundBars(tint: tint, levels: levels)
        case .symbol(let name):
            Image(systemName: name)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
        case .image(let name, let template):
            assetImage(name, template: template, tint: .white)
        }
    }

    /// An asset image at the symbols' size: tinted when `template`, else in its own colours.
    private func assetImage(_ name: String, template: Bool, tint: Color) -> some View {
        Image(name)
            .renderingMode(template ? .template : .original)
            .resizable()
            .interpolation(.high)
            .scaledToFit()
            .foregroundStyle(tint)
            .frame(width: 15, height: 15)
    }

    private func valueText(_ value: String) -> some View {
        Text(value)
            .font(.system(size: 12, weight: .semibold, design: .rounded).monospacedDigit())
            .foregroundStyle(.white)
            .lineLimit(1)
    }
}

/// The shoulder's progress ring (DESIGN.md, Progress): 18 pt, 3 pt stroke, round caps. With no
/// known amount a short arc travels round the track (an honest indeterminate
/// indicator, not a full ring); under Reduce Motion the arc holds still.
struct ProgressRing: View {
    let progress: Double?
    var tint: Color = .white
    var size: CGFloat = 18
    var lineWidth: CGFloat = 3
    /// One turn of the indeterminate arc, and its length as a fraction of the ring.
    static let turn: TimeInterval = 1.2
    static let arc: Double = 0.28
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            Circle().stroke(tint.opacity(0.22), lineWidth: lineWidth)
            if let progress {
                Circle()
                    .trim(from: 0, to: min(max(progress, 0), 1))
                    .stroke(tint, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(.linear(duration: 0.3), value: progress)
            } else {
                TimelineView(.animation(paused: reduceMotion)) { context in
                    let turns = reduceMotion ? 0 : context.date.timeIntervalSinceReferenceDate / Self.turn
                    Circle()
                        .trim(from: 0, to: Self.arc)
                        .stroke(tint, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                        .rotationEffect(.degrees(-90 + turns.truncatingRemainder(dividingBy: 1) * 360))
                }
            }
        }
        .frame(width: size, height: size)
    }
}

/// Live sound bars for music: five rounded bars bouncing at their own rhythms. The motion is
/// generated (macOS gives no per-app audio levels without capture permission); it stops when
/// music pauses, because the trail then shows the pause symbol instead.
struct SoundBars: View {
    var tint: Color = .white
    /// Measured levels, when a module provides them; otherwise the motion is generated.
    var levels: SoundLevels?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Per bar: speed (Hz) and phase, so no two bars move together.
    private static let rhythm: [(speed: Double, phase: Double)] = [
        (1.9, 0.0), (2.7, 1.3), (2.2, 2.6), (3.1, 0.7), (2.4, 2.0),
    ]

    var body: some View {
        if let levels, !levels.bars.isEmpty {
            bars { index in levels.bars.indices.contains(index) ? min(max(levels.bars[index], 0), 1) : 0 }
                .animation(.linear(duration: 0.08), value: levels.bars)
        } else {
            TimelineView(.animation(minimumInterval: 1.0 / 30, paused: reduceMotion)) { context in
                let t = context.date.timeIntervalSinceReferenceDate
                bars { index in
                    let bar = Self.rhythm[index]
                    // Two mixed waves give an uneven, music-like bounce.
                    let wave = (sin(t * bar.speed * 2 * .pi + bar.phase)
                        + 0.5 * sin(t * bar.speed * 3.3 + bar.phase * 1.7)) / 1.5
                    return reduceMotion ? 0.5 : (wave + 1) / 2
                }
            }
        }
    }

    /// Five capsules between 25% and 100% of 14 pt.
    private func bars(_ level: @escaping (Int) -> Double) -> some View {
        HStack(alignment: .center, spacing: 2) {
            ForEach(Self.rhythm.indices, id: \.self) { index in
                Capsule()
                    .fill(tint)
                    .frame(width: 2.5, height: max(3, 14 * (0.25 + 0.75 * level(index))))
            }
        }
        .frame(height: 14)
    }
}


/// How many run at once, beside a ring: the section pill's badge capsule in the feature's tint.
struct CountBadge: View {
    let count: Int
    let tint: Color

    var body: some View {
        Text(count > 99 ? "99+" : "\(count)")
            .font(.system(size: 9, weight: .bold).monospacedDigit())
            .foregroundStyle(.white)
            .padding(.horizontal, 3.5)
            .frame(minWidth: 14, minHeight: 14)
            .background(Capsule().fill(tint))
            .contentTransition(.numericText())
            .accessibilityLabel("\(count) running")
    }
}

/// The gear menu: "Edit Tabs and Home..." (the only way in when Home is the single tab),
/// "Settings..." and, since the menu bar item went, "Quit Overhead".
enum GearMenuItem: CaseIterable {
    case editTabs, settings, quit

    var title: String {
        switch self {
        case .editTabs: "Edit Tabs and Home\u{2026}"
        case .settings: "Settings\u{2026}"
        case .quit: "Quit Overhead"
        }
    }

    /// The shortcut shown beside the title; Cmd-, and Cmd-Q are the app's own commands.
    var shortcut: String? {
        switch self {
        case .editTabs: nil
        case .settings: "\u{2318},"
        case .quit: "\u{2318}Q"
        }
    }
}

import SwiftUI

/// Short figures for the VPN views: decimal units, tabular-friendly.
enum VPNFormat {
    /// "1.2 GB", "376 MB", "0 B".
    static func bytes(_ count: Double) -> String {
        let units = ["B", "KB", "MB", "GB", "TB"]
        var value = max(count, 0)
        var unit = 0
        while value >= 1000, unit < units.count - 1 {
            value /= 1000
            unit += 1
        }
        if unit == 0 { return "\(Int(value)) B" }
        return value < 10 ? String(format: "%.1f %@", value, units[unit]) : "\(Int(value.rounded())) \(units[unit])"
    }

    static func bytes(_ count: UInt64) -> String { bytes(Double(count)) }

    /// "1.2 MB/s"; an en dash when there is no sample.
    static func rate(_ bytesPerSecond: Double?) -> String {
        bytesPerSecond.map { bytes($0) + "/s" } ?? "\u{2013}"
    }

    /// "Up 2 h 14 min", "Up 5 min", "Up 3 d 2 h", "Up <1 min".
    static func uptime(_ seconds: TimeInterval) -> String {
        let minutes = Int(max(seconds, 0) / 60)
        if minutes < 1 { return "Up <1 min" }
        if minutes < 60 { return "Up \(minutes) min" }
        let hours = minutes / 60
        if hours < 24 { return minutes % 60 == 0 ? "Up \(hours) h" : "Up \(hours) h \(minutes % 60) min" }
        return hours % 24 == 0 ? "Up \(hours / 24) d" : "Up \(hours / 24) d \(hours % 24) h"
    }

    /// "1.2 GB down, 376 MB up".
    static func session(down: UInt64, up: UInt64) -> String {
        "\(bytes(down)) down, \(bytes(up)) up"
    }

    /// "updated 12 s ago", "updated 3 min ago".
    static func age(_ seconds: TimeInterval) -> String {
        let whole = Int(max(seconds, 0))
        return whole < 60 ? "updated \(whole) s ago" : "updated \(whole / 60) min ago"
    }
}

/// What the tab and the widget show, worked out once from the module.
@MainActor
struct VPNPresentation {
    enum Phase: Equatable {
        case loading
        case noServices
        /// The list could not be read and there is nothing to show yet.
        case unavailable
        case on
        case connecting
        case disconnecting
        case off
        case dropped
    }

    var phase: Phase
    /// The client the hero names: the active one, the dropped one, else the On target.
    var name: String?
    var symbol: String
    var tint: Color
    var title: String
    var subtitle: String?
    var down: Double?
    var up: Double?
    var session: String?
    /// The button: "Turn On", "Turn Off", "Reconnect" or the pending label (disabled).
    var button: String?
    var buttonEnabled: Bool
    var error: String?
    var staleLine: String?
    /// The loading layout's stand-in content: drawn neutral, never as on.
    var isPlaceholder = false

    init(_ module: VPNModule) {
        let state = module.state
        let active = state.active
        let reading = state.activeReading
        down = state.speed?.down
        up = state.speed?.up
        error = module.errorText
        staleLine = module.staleAge.map(VPNFormat.age)
        if let bytesIn = reading?.bytesIn, let bytesOut = reading?.bytesOut {
            session = VPNFormat.session(down: bytesIn, up: bytesOut)
        }
        buttonEnabled = module.operation == nil
        if !state.loaded {
            phase = state.listFailed ? .unavailable : .loading
        } else if state.services.isEmpty {
            phase = state.listFailed ? .unavailable : .noServices
        } else if state.dropped != nil, active == nil {
            phase = .dropped
        } else if case .starting = module.operation {
            phase = .connecting
        } else if case .stopping = module.operation {
            phase = .disconnecting
        } else {
            switch reading?.status {
            case .connected: phase = .on
            case .connecting: phase = .connecting
            case .disconnecting: phase = .disconnecting
            default: phase = .off
            }
        }

        switch phase {
        case .loading, .noServices, .unavailable:
            name = nil
            symbol = "lock.shield"
            tint = .secondary
            title = phase == .noServices ? "No VPN configured" : phase == .unavailable ? "VPN status unavailable" : "VPN"
            button = nil
        case .on:
            name = active?.name
            symbol = "lock.shield.fill"
            tint = Palette.vpn
            title = active?.name ?? "VPN"
            subtitle = reading?.since.map { VPNFormat.uptime(module.wallClock().timeIntervalSince($0)) } ?? "Connected"
            button = "Turn Off"
        case .connecting:
            let service = active ?? Self.operationService(module) ?? module.target
            name = service?.name
            symbol = "lock.shield"
            tint = Palette.vpn
            title = service?.name ?? "VPN"
            subtitle = "Connecting…"
            button = module.pendingLabel ?? "Turn Off"
        case .disconnecting:
            name = active?.name ?? Self.operationService(module)?.name
            symbol = "lock.shield"
            tint = .secondary
            title = name ?? "VPN"
            subtitle = "Disconnecting…"
            button = module.pendingLabel ?? "Turn Off"
        case .off:
            name = module.target?.name
            symbol = "lock.shield"
            tint = .secondary
            title = "VPN off"
            subtitle = name
            button = "Turn On"
        case .dropped:
            name = state.dropped?.name
            symbol = "lock.open.fill"
            tint = Palette.critical
            title = "VPN dropped"
            subtitle = name
            button = "Reconnect"
        }
        if phase != .on { down = nil; up = nil }
    }

    private static func operationService(_ module: VPNModule) -> VPNService? {
        switch module.operation {
        case .starting(let service, _), .stopping(let service, _): service
        case nil: nil
        }
    }

    var isOn: Bool { phase == .on }
    var showsTraffic: Bool { phase == .on }
}

@MainActor
private func perform(_ presentation: VPNPresentation, _ module: VPNModule) {
    switch presentation.phase {
    case .on, .connecting: module.turnOff()
    case .dropped: module.reconnect()
    case .off: module.turnOn()
    default: break
    }
}

// MARK: Tab

/// The tab's space: the section is 900 x 320 (wider than the first 760, so
/// the Connections names fit); the shell leaves the content
/// area inside it (ears, 16 pt sides, the camera strip plus 8 pt on top, 12 pt at the bottom;
/// the same arithmetic as `SystemBody.content`).
@MainActor
enum VPNLayout {
    static func content(section: CGSize = VPNModule.sectionSize) -> CGSize {
        CGSize(width: section.width - 32, height: section.height - 32 - 8 - 12)
    }

    static let headerHeight: CGFloat = 32
    static let rowGap: CGFloat = 12
    static let columnGap: CGFloat = 16
    /// The graph column's share of the width; the Connections list gets the larger rest.
    static let leadingShare: CGFloat = 0.48
}

/// The VPN tab: a status line with the client menu and the power toggle on top, then two
/// columns - the "Overall speed" card and the "Connections" list.
struct VPNTab: View {
    let module: VPNModule
    var revealDelay: Duration = .milliseconds(300)
    /// Draws the client menu's label without the menu (ImageRenderer cannot draw a menu).
    var staticMenu = false
    /// Renders only: the connection row drawn as hovered.
    var hoveredRowID: String?

    var body: some View {
        let p = VPNPresentation(module)
        Group {
            switch p.phase {
            case .loading:
                VPNLoading(delay: revealDelay) {
                    VPNTabBody(p: VPNPresentation.placeholder(module), module: module, staticMenu: staticMenu, hoveredRowID: nil)
                }
            case .noServices:
                VPNEmptyLine(symbol: "lock.shield", text: "No VPN configured",
                             detail: "Add one in a VPN app or System Settings")
            case .unavailable:
                VPNEmptyLine(symbol: "exclamationmark.triangle.fill", text: "VPN status unavailable",
                             detail: "macOS did not list the VPN services", warning: true) {
                    module.refresh()
                }
            default:
                VPNTabBody(p: p, module: module, staticMenu: staticMenu, hoveredRowID: hoveredRowID)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

private struct VPNTabBody: View {
    let p: VPNPresentation
    let module: VPNModule
    let staticMenu: Bool
    let hoveredRowID: String?

    /// The client menu names the client and the toggle shows what is under way: the line
    /// beside the title does not repeat either.
    private var tabSubtitle: String? {
        if p.phase == .off { return "Not connected" }
        if p.subtitle == p.title { return nil }
        return p.subtitle
    }

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            let leading = ((size.width - VPNLayout.columnGap) * VPNLayout.leadingShare).rounded()
            VStack(alignment: .leading, spacing: VPNLayout.rowGap) {
                header.frame(height: VPNLayout.headerHeight)
                HStack(alignment: .top, spacing: VPNLayout.columnGap) {
                    VPNGraphCard(model: VPNGraphCard.Model(module))
                        .frame(width: leading)
                    VPNConnectionsList(module: module, hoveredRowID: hoveredRowID)
                }
                .frame(maxHeight: .infinity)
            }
        }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: p.symbol)
                .font(.system(size: 20, weight: .medium))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(p.tint)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 26)
            Text(p.title)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(p.phase == .dropped ? AnyShapeStyle(Palette.critical) : AnyShapeStyle(.primary))
                .lineLimit(1)
            if let subtitle = tabSubtitle {
                Text(subtitle)
                    .font(.system(size: 12).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            VPNStatusLine(error: p.error, stale: p.staleLine) { module.refresh() }
                .padding(.leading, 4)
            Spacer(minLength: 12)
            VPNClientMenu(module: module, staticLabel: staticMenu)
            if p.button != nil {
                VPNPowerToggle(look: VPNPowerToggle.Look(p), diameter: 30, enabled: p.buttonEnabled,
                               label: p.button ?? "") { perform(p, module) }
                    .padding(.horizontal, 4)
            }
        }
    }
}

/// The error or stale line under everything; empty when all is well.
private struct VPNStatusLine: View {
    let error: String?
    let stale: String?
    let retry: () -> Void

    var body: some View {
        if let error {
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Palette.warning)
                Text(error).foregroundStyle(.secondary).lineLimit(1)
            }
            .font(.system(size: 12))
        } else if let stale {
            HStack(spacing: 6) {
                Text(stale)
                    .font(.system(size: 10, weight: .medium, design: .rounded).monospacedDigit())
                    .foregroundStyle(.tertiary)
                Button("Retry", action: retry)
                    .buttonStyle(.plain)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .focusable(false)
            }
        }
    }
}

/// The client menu: every VPN service, the On target checked; picking one sets the target.
private struct VPNClientMenu: View {
    let module: VPNModule
    var staticLabel = false
    @State private var hovered = false

    var body: some View {
        let current = module.state.active ?? module.target
        if staticLabel {
            label(current).padding(.horizontal, 10).frame(height: 26).background(.fill.quinary, in: Capsule())
        } else {
            menu(current)
        }
    }

    private func label(_ current: VPNService?) -> some View {
        HStack(spacing: 4) {
            Text(current?.name ?? "Client").lineLimit(1)
            Image(systemName: "chevron.up.chevron.down").font(.system(size: 9, weight: .semibold))
        }
        .font(.system(size: 12, weight: .medium))
        .foregroundStyle(.secondary)
    }

    private func menu(_ current: VPNService?) -> some View {
        Menu {
            ForEach(module.state.choices) { service in
                Button {
                    module.choose(service)
                } label: {
                    if service.id == current?.id {
                        Label(service.name, systemImage: "checkmark")
                    } else {
                        Text(service.name)
                    }
                }
            }
        } label: {
            label(current)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .padding(.horizontal, 10)
        .frame(height: 26)
        .background(hovered ? AnyShapeStyle(.fill.quaternary) : AnyShapeStyle(.fill.quinary), in: Capsule())
        .onHover { hovered = $0 }
        .focusable(false)
        .help("The VPN that Turn On connects")
        .accessibilityLabel("VPN client, \(current?.name ?? "none")")
    }
}

// MARK: Widget

/// The VPN glance on Home (200 wide): shield, client and the On/Off button on top, the live
/// speed below; off, "VPN off" and an On button. A click on the background opens the tab
/// (the shell does that).
struct VPNWidget: View {
    let module: VPNModule
    var revealDelay: Duration = .milliseconds(300)

    var body: some View {
        let p = VPNPresentation(module)
        Group {
            switch p.phase {
            case .loading:
                VPNLoading(delay: revealDelay) { VPNWidgetBody(p: VPNPresentation.placeholder(module), module: module) }
            case .noServices:
                VPNEmptyLine(symbol: "lock.shield", text: "No VPN configured", compact: true)
            case .unavailable:
                VPNEmptyLine(symbol: "exclamationmark.triangle.fill", text: "VPN status unavailable", warning: true,
                             compact: true)
            default:
                VPNWidgetBody(p: p, module: module)
            }
        }
        .padding(.horizontal, 4)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

private struct VPNWidgetBody: View {
    let p: VPNPresentation
    let module: VPNModule

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: p.symbol)
                    .font(.system(size: 20, weight: .medium))
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(p.tint)
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: 24)
                VStack(alignment: .leading, spacing: 1) {
                    Text(p.title)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(p.phase == .dropped ? AnyShapeStyle(Palette.critical) : AnyShapeStyle(.primary))
                        .lineLimit(1)
                    if let subtitle = p.subtitle {
                        Text(subtitle)
                            .font(.system(size: 11).monospacedDigit())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 4)
                if p.button != nil {
                    VPNPowerToggle(look: VPNPowerToggle.Look(p), diameter: 26, enabled: p.buttonEnabled,
                                   label: p.button ?? "") { perform(p, module) }
                }
            }
            if let error = p.error {
                HStack(spacing: 4) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Palette.warning)
                    Text(error).foregroundStyle(.secondary).lineLimit(1)
                }
                .font(.system(size: 11))
            } else if p.showsTraffic {
                HStack(spacing: 12) {
                    VPNWidgetRate(symbol: "arrow.down", value: p.down, dimmed: p.staleLine != nil)
                    VPNWidgetRate(symbol: "arrow.up", value: p.up, dimmed: p.staleLine != nil)
                }
                .padding(.leading, 2)
            }
        }
        .frame(maxHeight: .infinity)
    }
}

private struct VPNWidgetRate: View {
    let symbol: String
    let value: Double?
    let dimmed: Bool

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 3) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(dimmed ? AnyShapeStyle(.tertiary) : AnyShapeStyle(Palette.vpn))
            Text(VPNFormat.rate(value))
                .font(.system(size: 15, weight: .semibold, design: .rounded).monospacedDigit())
                .foregroundStyle(dimmed ? AnyShapeStyle(.tertiary) : AnyShapeStyle(.primary))
                .contentTransition(.numericText())
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
    }
}

// MARK: Shared

/// The On/Off control: a power button that shows the state at a glance - filled teal with a
/// halo ring when connected, an outlined grey ring when off, a turning arc while connecting or
/// disconnecting, red with a reconnect arrow when the VPN dropped. Hover brightens and grows it
/// a little; a press shrinks it (DESIGN.md, Icon button). Pointer only; it never takes focus.
struct VPNPowerToggle: View {
    enum Look: Equatable {
        case on, off, busy, dropped

        @MainActor
        init(_ p: VPNPresentation) {
            if p.isPlaceholder {
                self = .off
                return
            }
            switch p.phase {
            case .connecting, .disconnecting: self = .busy
            case .dropped: self = .dropped
            case .on: self = .on
            default: self = .off
            }
        }
    }

    let look: Look
    let diameter: CGFloat
    let enabled: Bool
    /// What a press does ("Turn Off", "Reconnect"): help and accessibility.
    let label: String
    var forcedHover = false
    var forcedPress = false
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            face
        }
        .buttonStyle(PowerPressStyle(forced: forcedPress))
        .disabled(!enabled)
        .focusable(false)
        .onHover { hovered = $0 }
        .help(label)
        .accessibilityLabel(label)
        .accessibilityValue(Self.stateName(look))
    }

    static func stateName(_ look: Look) -> String {
        switch look {
        case .on: "On"
        case .off: "Off"
        case .busy: "Changing"
        case .dropped: "Dropped"
        }
    }

    private var isHovered: Bool { (hovered || forcedHover) && enabled }

    private var face: some View {
        ZStack {
            switch look {
            case .on:
                Circle().stroke(Palette.vpn.opacity(0.3), lineWidth: 2.5).padding(-4)
                Circle().fill(Palette.vpn)
            case .dropped:
                Circle().stroke(Palette.critical.opacity(0.3), lineWidth: 2.5).padding(-4)
                Circle().fill(Palette.critical)
            case .off:
                Circle().fill(isHovered ? AnyShapeStyle(.fill.tertiary) : AnyShapeStyle(.fill.quinary))
                Circle().strokeBorder(Color.white.opacity(isHovered ? 0.55 : 0.32), lineWidth: 1.5)
            case .busy:
                Circle().fill(Palette.fill(Palette.vpn))
                ProgressRing(progress: nil, tint: Palette.vpn, size: diameter, lineWidth: 2)
            }
            Image(systemName: look == .dropped ? "arrow.clockwise" : "power")
                .font(.system(size: (diameter * 0.46).rounded(), weight: .bold))
                .foregroundStyle(symbolStyle)
        }
        .frame(width: diameter, height: diameter)
        .brightness(isHovered && (look == .on || look == .dropped) ? 0.1 : 0)
        .scaleEffect(isHovered ? 1.06 : 1)
        .animation(.spring(response: 0.25, dampingFraction: 1), value: isHovered)
        .contentShape(Circle())
    }

    private var symbolStyle: AnyShapeStyle {
        switch look {
        case .on, .dropped: AnyShapeStyle(Color.black.opacity(0.85))
        case .off: isHovered ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary)
        case .busy: AnyShapeStyle(Palette.vpn)
        }
    }

    /// Pressed: scale 0.94 and a little darker; `forced` draws it pressed for the renders.
    private struct PowerPressStyle: ButtonStyle {
        let forced: Bool

        func makeBody(configuration: Configuration) -> some View {
            let pressed = configuration.isPressed || forced
            configuration.label
                .scaleEffect(pressed ? 0.94 : 1)
                .brightness(pressed ? -0.1 : 0)
                .animation(.spring(response: 0.2, dampingFraction: 1), value: configuration.isPressed)
        }
    }
}

/// An empty or unavailable state: one line and at most one action.
private struct VPNEmptyLine: View {
    let symbol: String
    let text: String
    var detail: String? = nil
    var warning = false
    var compact = false
    var retry: (() -> Void)? = nil

    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: symbol)
                .font(.system(size: compact ? 18 : 22, weight: .medium))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(warning ? AnyShapeStyle(Palette.warning) : AnyShapeStyle(.secondary))
            Text(text).font(.system(size: compact ? 12 : 13)).foregroundStyle(.secondary)
            if let detail {
                Text(detail).font(.system(size: 11)).foregroundStyle(.tertiary)
            }
            if let retry {
                Button("Try Again", action: retry)
                    .buttonStyle(.plain)
                    .font(.system(size: 12, weight: .semibold))
                    .padding(.horizontal, 12)
                    .frame(height: 24)
                    .background(.fill.quaternary, in: Capsule())
                    .focusable(false)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// The real layout, redacted; nothing for the first `delay` (DESIGN.md, States).
private struct VPNLoading<Content: View>: View {
    let delay: Duration
    @ViewBuilder let content: () -> Content
    @State private var shown = false

    var body: some View {
        content()
            .redacted(reason: .placeholder)
            .allowsHitTesting(false)
            .opacity(shown || delay == .zero ? 1 : 0)
            .task {
                try? await Task.sleep(for: delay)
                shown = true
            }
    }
}

extension VPNPresentation {
    /// Plausible content for the loading layout.
    static func placeholder(_ module: VPNModule) -> VPNPresentation {
        var p = VPNPresentation(module)
        p.phase = .on
        p.symbol = "lock.shield.fill"
        p.tint = .secondary
        p.title = "Client name"
        p.subtitle = "Up 0 h 00 min"
        p.down = 0
        p.up = 0
        p.session = "0.0 GB down, 000 MB up"
        p.button = "Turn Off"
        p.buttonEnabled = false
        p.error = nil
        p.staleLine = nil
        p.isPlaceholder = true
        return p
    }
}

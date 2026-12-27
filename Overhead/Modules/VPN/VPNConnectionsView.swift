import AppKit
import SwiftUI

/// The tab's right column: one row per app with established TCP connections, busiest first,
/// every app listed and scrolling inside the column when they do not fit (as the CPU detail's
/// Top processes); Drop on row hover, "Drop all" in the header with an inline confirm.
struct VPNConnectionsList: View {
    let module: VPNModule
    /// Renders only: the row drawn as hovered (ImageRenderer has no pointer).
    var hoveredRowID: String?

    static let rowHeight: CGFloat = 28
    /// Fixed columns, so the name gets the rest: the count fits "999", a speed "↓ 999 KB/s".
    static let countWidth: CGFloat = 24
    static let rateWidth: CGFloat = 66
    static let columnGap: CGFloat = 6
    /// The two speed columns; the Drop pill and a protected row's reason take their place.
    static let trailingWidth: CGFloat = rateWidth * 2 + columnGap
    static let headerHeight: CGFloat = 24
    /// Lines the header up with the graph card's title.
    static let topInset: CGFloat = 6

    /// Every app the list holds, none cut off.
    var listedRows: [ConnectionRow] { module.connections.rows ?? [] }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            header.frame(height: Self.headerHeight)
                .padding(.top, Self.topInset)
            content
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    // MARK: Header

    @ViewBuilder private var header: some View {
        let rows = module.connections.rows ?? []
        HStack(spacing: 8) {
            if module.dropAllConfirm {
                Text("Drop all \(module.dropAllCount) \(module.dropAllCount == 1 ? "app" : "apps")?")
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)
                Spacer(minLength: 4)
                VPNSmallButton(title: "Cancel", emphasis: .quiet) { module.cancelDropAll() }
                VPNSmallButton(title: "Drop", emphasis: .strong) { module.confirmDropAll() }
            } else {
                Text("Connections")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                if !rows.isEmpty {
                    Text("\(rows.count) \(rows.count == 1 ? "app" : "apps")")
                        .font(.system(size: 10, weight: .medium, design: .rounded).monospacedDigit())
                        .foregroundStyle(.tertiary)
                }
                Spacer(minLength: 4)
                if module.dropAvailable, module.dropAllCount > 0 || (module.dropAllBlocked && !rows.isEmpty) {
                    VPNSmallButton(title: "Drop all", emphasis: .quiet) { module.askDropAll() }
                        .disabled(module.dropAllBlocked)
                        .opacity(module.dropAllBlocked ? 0.4 : 1)
                        .help(module.dropAllBlocked
                            ? "Off: Overhead cannot tell which app runs your VPN. Drop apps one by one"
                            : "Cut every listed app's connections; VPN clients, tunnels, system processes, unidentified apps and Overhead are kept")
                }
            }
        }
        .padding(.horizontal, 8)
    }

    // MARK: Rows

    @ViewBuilder private var content: some View {
        if module.connections.rows != nil {
            let rows = listedRows
            if rows.isEmpty {
                Text("No app has an open TCP connection")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .padding(8)
            } else {
                ScrollingRows {
                    ForEach(rows) { row in
                        VPNConnectionRow(row: row, module: module, forcedHover: hoveredRowID == row.id)
                    }
                }
                .opacity(module.connections.failed ? 0.5 : 1)
            }
        } else if module.connections.failed {
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Palette.warning)
                Text("Connections unavailable").foregroundStyle(.secondary)
            }
            .font(.system(size: 12))
            .padding(8)
        } else {
            VStack(spacing: 0) {
                ForEach(0..<5, id: \.self) { index in
                    VPNConnectionRow(row: ConnectionRow(id: "placeholder-\(index)", name: "Application name", pids: [],
                                                        bundlePath: nil, connections: 10, down: 100_000, up: 10_000),
                                     module: module, forcedHover: false)
                }
            }
            .redacted(reason: .placeholder)
            .allowsHitTesting(false)
        }
    }
}

/// One app: icon, name, connection count, down and up speed. On hover a Drop pill takes the
/// two speed columns' place (the count stays); a protected row shows why instead.
private struct VPNConnectionRow: View {
    let row: ConnectionRow
    let module: VPNModule
    let forcedHover: Bool
    @State private var hovered = false

    private var isHovered: Bool { hovered || forcedHover }

    var body: some View {
        let failure = module.dropFailure(for: row)
        HStack(spacing: VPNConnectionsList.columnGap) {
            HStack(spacing: 8) {
                ProcessIconView(icon: row.icon)
                Text(row.name)
                    .font(.system(size: 13))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(row.name)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .layoutPriority(1)
            if let failure, !isHovered {
                // Takes the count's and speeds' place until the pointer comes back to try again.
                Label(failure, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Palette.warning)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(width: VPNConnectionsList.countWidth + VPNConnectionsList.columnGap + VPNConnectionsList.trailingWidth,
                           alignment: .trailing)
            } else {
                Text("\(row.connections)")
                    .font(.system(size: 10, weight: .medium, design: .rounded).monospacedDigit())
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .frame(width: VPNConnectionsList.countWidth, alignment: .trailing)
                    .help("\(row.connections) TCP connections")
                trailing
                    .frame(width: VPNConnectionsList.trailingWidth, alignment: .trailing)
            }
        }
        .padding(.horizontal, 8)
        .frame(height: VPNConnectionsList.rowHeight)
        .background(isHovered ? AnyShapeStyle(.fill.quaternary) : AnyShapeStyle(.clear),
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder private var trailing: some View {
        if isHovered, module.canDrop(row) {
            VPNSmallButton(title: "Drop", symbol: "xmark.circle.fill", emphasis: .quiet) { module.drop(row) }
                .fixedSize()
                .help(row.isUnidentified
                    ? "It may belong to a VPN app, so Drop all skips it. Cut \(row.name)'s connections anyway"
                    : "Cut \(row.name)'s connections; it stays open and may reconnect")
                .accessibilityLabel("Drop \(row.name)'s connections")
        } else if isHovered, let reason = row.protection {
            Text(reason.caption)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .fixedSize()
                .help("\(reason.caption): never dropped")
        } else {
            HStack(spacing: VPNConnectionsList.columnGap) {
                Rate(symbol: "arrow.down", value: row.down, tint: VPNGraphCard.downloadColor)
                Rate(symbol: "arrow.up", value: row.up, tint: Palette.vpn)
            }
        }
    }

    private struct Rate: View {
        let symbol: String
        let value: Double?
        let tint: Color

        var body: some View {
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Image(systemName: symbol)
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(value.map { $0 > 0 } == true ? AnyShapeStyle(tint) : AnyShapeStyle(.quaternary))
                Text(VPNConnectionsFormat.rate(value))
                    .font(.system(size: 12, design: .rounded).monospacedDigit())
                    .foregroundStyle(value.map { $0 > 0 } == true ? AnyShapeStyle(.primary) : AnyShapeStyle(.tertiary))
                    .lineLimit(1)
            }
            .frame(width: VPNConnectionsList.rateWidth, alignment: .trailing)
        }
    }
}

enum VPNConnectionsFormat {
    /// A row's speed: "2.4 MB/s"; "0" when idle, an en dash before a second sample.
    static func rate(_ value: Double?) -> String {
        guard let value else { return "\u{2013}" }
        return value < 1 ? "0" : VPNFormat.rate(value)
    }
}

/// A small capsule button for the list: quiet (surface) or strong (label on a brighter fill).
struct VPNSmallButton: View {
    enum Emphasis { case quiet, strong }

    let title: String
    var symbol: String?
    let emphasis: Emphasis
    let action: () -> Void
    @State private var hovered = false

    init(title: String, symbol: String? = nil, emphasis: Emphasis, action: @escaping () -> Void) {
        self.title = title
        self.symbol = symbol
        self.emphasis = emphasis
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if let symbol { Image(systemName: symbol).font(.system(size: 11, weight: .semibold)) }
                Text(title)
            }
                .font(.system(size: 11, weight: .semibold))
                .lineLimit(1)
                .foregroundStyle(emphasis == .strong ? AnyShapeStyle(Color.black) : AnyShapeStyle(.primary))
                .padding(.horizontal, 10)
                .frame(height: 22)
                .background(Capsule().fill(fill))
                .contentShape(Capsule())
        }
        .buttonStyle(VPNPressStyle())
        .focusable(false)
        .onHover { hovered = $0 }
    }

    private var fill: AnyShapeStyle {
        switch emphasis {
        case .strong: AnyShapeStyle(Color.white.opacity(hovered ? 1 : 0.88))
        case .quiet: hovered ? AnyShapeStyle(.fill.secondary) : AnyShapeStyle(.fill.tertiary)
        }
    }
}

/// Pressed: scale 0.94 on the content spring (DESIGN.md, Icon button).
struct VPNPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.94 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 1), value: configuration.isPressed)
    }
}

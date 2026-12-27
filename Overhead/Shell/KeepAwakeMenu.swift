import SwiftUI

/// The bolt beside the gear on Home: outlined while off, lit while on, orange when the Mac is
/// not held as asked.
struct KeepAwakeButton: View {
    let keepAwake: KeepAwake
    let isOpen: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: keepAwake.choice == .off ? "bolt" : "bolt.fill")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(tint)
                .frame(width: 24, height: 24)
                .background(Circle().fill(isOpen ? AnyShapeStyle(.fill.quaternary) : AnyShapeStyle(.clear)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(keepAwake.status)
        .accessibilityLabel("Keep awake")
        .accessibilityValue(keepAwake.status)
    }

    private var tint: AnyShapeStyle {
        if keepAwake.isWarning { return AnyShapeStyle(.orange) }
        if keepAwake.choice != .off { return AnyShapeStyle(Palette.keepAwake) }
        return isOpen ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary)
    }
}

/// The bolt's menu. Manual opens the times in a second panel to its left, or in its place where
/// the body has no room for two.
struct KeepAwakeMenu: View {
    let keepAwake: KeepAwake
    let hasRoomForTwo: Bool
    @Binding var showsTimes: Bool
    let close: () -> Void
    /// The row whose (i) is under the pointer.
    @State var hint: Hint?

    enum Hint: Equatable {
        case auto, screenOff

        /// What the row does, given whether the Mac is held awake now.
        func text(holds: Bool) -> String {
            switch self {
            case .auto: "Your Mac stays awake while agents work, also with the lid closed. When they finish, it sleeps as usual."
            case .screenOff where holds: "Only the screen goes dark; everything keeps running. Press any key to turn it back on."
            case .screenOff: "The screen goes dark now, and the Mac may sleep as usual. Press any key to turn it back on."
            }
        }
    }

    static let width: CGFloat = 210
    private static let gap: CGFloat = 6

    /// The menu never moves: the times and the explanations lie over its side, outside its layout, and only fade.
    var body: some View {
        if hasRoomForTwo {
            main.overlay(alignment: .topLeading) {
                if let hint {
                    explanation(hint).offset(x: -(Self.width + Self.gap)).transition(.opacity.animation(.easeOut(duration: 0.1)))
                } else if showsTimes {
                    times.offset(x: -(Self.width + Self.gap)).transition(.opacity.animation(.easeOut(duration: 0.15)))
                }
            }
        } else if showsTimes {
            times
        } else {
            main
        }
    }

    private var main: some View {
        VStack(spacing: 0) {
            row(.off)
            row(.auto).overlay(alignment: .trailing) { mark(.auto) }
            ChooserRow(symbol: keepAwake.choice.isManual ? "checkmark" : "", title: "Manual", shortcut: "\u{203A}") {
                showsTimes.toggle()
            }
            Divider().padding(.vertical, 4).padding(.horizontal, 6)
            ChooserRow(symbol: "", title: "Turn Screen Off Now") {
                close()
                keepAwake.turnScreenOff()
            }
            .overlay(alignment: .trailing) { mark(.screenOff) }
        }
        .menuPanel(width: Self.width)
    }

    private var times: some View {
        VStack(spacing: 0) {
            ForEach(KeepAwake.Choice.manual, id: \.self) { row($0) }
        }
        .menuPanel(width: Self.width)
    }

    /// The (i) at a row's end. A click on it still picks the row.
    private func mark(_ which: Hint) -> some View {
        Image(systemName: "info.circle")
            .font(.system(size: 12))
            .foregroundStyle(hint == which ? .primary : .secondary)
            .frame(width: 30, height: EditChooserView.rowHeight)
            .contentShape(Rectangle())
            .onHover { inside in
                if inside { hint = which } else if hint == which { hint = nil }
            }
            .onTapGesture {
                close()
                switch which {
                case .auto: keepAwake.choose(.auto)
                case .screenOff: keepAwake.turnScreenOff()
                }
            }
            // Where there is no room beside the menu.
            .help(hasRoomForTwo ? "" : text(which))
            .accessibilityLabel(text(which))
    }

    private func text(_ which: Hint) -> String { which.text(holds: keepAwake.verdict.holds) }

    private func explanation(_ which: Hint) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(text(which))
            if which == .auto, keepAwake.choice != .off {
                Text("Now: \(keepAwake.status)").foregroundStyle(.secondary)
            }
        }
        .font(.system(size: 12))
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 7)
        .padding(.vertical, 5)
        .menuPanel(width: Self.width)
        .allowsHitTesting(false)
    }

    private func row(_ choice: KeepAwake.Choice) -> some View {
        ChooserRow(symbol: keepAwake.choice == choice ? "checkmark" : "", title: choice.title) {
            keepAwake.choose(choice)
            close()
        }
        .accessibilityAddTraits(keepAwake.choice == choice ? .isSelected : [])
    }
}

extension View {
    /// The small dark panel the menus in the open body share.
    func menuPanel(width: CGFloat) -> some View {
        padding(5)
            .frame(width: width)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color(white: 0.16)))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.white.opacity(0.15), lineWidth: 0.5))
    }
}

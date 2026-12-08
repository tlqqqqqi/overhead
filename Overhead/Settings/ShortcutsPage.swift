import AppKit
import SwiftUI

/// Shortcuts: the panel toggle, then one row per tab in the pill, each with a recorder
/// field showing its key caps. A combination macOS or another app holds is reported under its
/// row. Recording pauses every global shortcut so the keys reach the field.
struct ShortcutsPage: View {
    let shortcuts: GlobalShortcuts?
    /// The action whose field is recording, at most one.
    @State private var recording: ShortcutAction?
    @State private var needsModifier = false
    @State private var monitor: Any?

    var body: some View {
        SettingsPageForm(title: "Shortcuts") {
            if let shortcuts {
                Section("Panel") {
                    row(.toggle, in: shortcuts)
                }
                Section {
                    ForEach(shortcuts.actions.filter { $0 != .toggle }, id: \.self) { row($0, in: shortcuts) }
                } header: {
                    Text("Tabs")
                } footer: {
                    Text("Each opens the panel straight on its tab. Hidden tabs have none. Shortcuts work in every app and need no permission.")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            } else {
                Text("Shortcuts are not available.").foregroundStyle(.secondary)
            }
        }
        .onDisappear { stopRecording() }
    }

    private func row(_ action: ShortcutAction, in shortcuts: GlobalShortcuts) -> some View {
        let look = Self.look(of: action)
        let message = Self.message(for: shortcuts.status(for: action))
        return HStack(alignment: .center, spacing: 10) {
            SymbolTile(symbol: look.symbol, hue: look.hue)
            VStack(alignment: .leading, spacing: 2) {
                Text(look.title)
                if recording == action {
                    Text(needsModifier ? "Add Command, Option or Control." : "Type the shortcut. Esc cancels, Delete clears.")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                } else if let message {
                    Text(message)
                        .font(.system(size: 11))
                        .foregroundStyle(.orange)
                }
            }
            Spacer(minLength: 8)
            ShortcutField(
                combo: shortcuts.combo(for: action),
                isRecording: recording == action,
                record: { startRecording(action, in: shortcuts) },
                clear: { shortcuts.set(nil, for: action) }
            )
        }
        .accessibilityElement(children: .contain)
    }

    // MARK: Recording

    private func startRecording(_ action: ShortcutAction, in shortcuts: GlobalShortcuts) {
        if recording == action {
            stopRecording()
            return
        }
        stopRecording()
        recording = action
        needsModifier = false
        shortcuts.suspend()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let outcome = ShortcutRecording.outcome(
                keyCode: event.keyCode, flags: event.modifierFlags, characters: event.charactersIgnoringModifiers
            )
            MainActor.assumeIsolated {
                switch outcome {
                case .cancel:
                    stopRecording()
                case .clear:
                    shortcuts.set(nil, for: action)
                    stopRecording()
                case .set(let combo):
                    shortcuts.set(combo, for: action)
                    stopRecording()
                case .needsModifier:
                    needsModifier = true
                }
            }
            return nil
        }
    }

    private func stopRecording() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        guard recording != nil else { return }
        recording = nil
        needsModifier = false
        shortcuts?.resume()
    }

    // MARK: Text

    struct Look: Equatable {
        var title: String
        var symbol: String
        var hue: Color
    }

    static func look(of action: ShortcutAction) -> Look {
        switch action {
        case .toggle:
            return Look(title: "Open or close the panel", symbol: "rectangle.topthird.inset.filled", hue: SettingsLook.violet)
        case .tab(let id) where id == .home:
            return Look(title: "Home", symbol: "square.grid.2x2.fill", hue: .indigo)
        case .tab(let id):
            let appearance = ModuleAppearance.of(id.rawValue)
            return Look(title: appearance.name, symbol: appearance.symbol, hue: appearance.hue)
        }
    }

    /// The line under a row whose shortcut does not work; nil when it works or none is set.
    static func message(for status: ShortcutStatus) -> String? {
        switch status {
        case .off, .active:
            nil
        case .usedByMacOS:
            "macOS uses this shortcut. Pick another, or turn it off in System Settings > Keyboard > Keyboard Shortcuts."
        case .takenByAnotherApp:
            "Another app has this shortcut. Pick another."
        case .duplicate(let owner):
            "\u{201C}\(look(of: owner).title)\u{201D} already uses this shortcut."
        }
    }
}

/// The recorder field: key caps (or "Record Shortcut"), and a clear button when one is set.
struct ShortcutField: View {
    let combo: KeyCombo?
    let isRecording: Bool
    let record: () -> Void
    let clear: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            Button(action: record) {
                HStack(spacing: 3) {
                    if isRecording {
                        Text("Recording\u{2026}").foregroundStyle(SettingsLook.violet)
                    } else if let combo {
                        ForEach(Array(combo.caps.enumerated()), id: \.offset) { KeyCap(text: $0.element) }
                    } else {
                        Text("Record Shortcut").foregroundStyle(.secondary)
                    }
                }
                .font(.system(size: 12))
                .frame(minWidth: 120, minHeight: 24)
                .padding(.horizontal, 6)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Color.white.opacity(isRecording ? 0.12 : 0.06))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(isRecording ? SettingsLook.violet : Color.white.opacity(0.12))
                )
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(combo.map { "Shortcut \($0.caps.joined(separator: " "))" } ?? "No shortcut")
            .accessibilityHint("Records a new shortcut")
            Button(action: clear) {
                Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .opacity(combo == nil || isRecording ? 0 : 1)
            .disabled(combo == nil || isRecording)
            .accessibilityLabel("Clear shortcut")
        }
    }
}

/// One key as a small raised cap.
struct KeyCap: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 11, weight: .medium))
            .padding(.horizontal, 5)
            .frame(minWidth: 20, minHeight: 18)
            .background(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(Color.white.opacity(0.14))
                    .shadow(color: .black.opacity(0.4), radius: 0, y: 1)
            )
    }
}

import AppKit
import Carbon.HIToolbox
import Observation

/// A key and its modifiers, as a global shortcut. `key` is the key cap's label as it was
/// recorded ("Space", "K", "F5"), so Settings can show it without asking the keyboard layout.
struct KeyCombo: Hashable, Sendable {
    struct Modifiers: OptionSet, Hashable, Sendable {
        let rawValue: UInt8
        static let command = Modifiers(rawValue: 1 << 0)
        static let option = Modifiers(rawValue: 1 << 1)
        static let control = Modifiers(rawValue: 1 << 2)
        static let shift = Modifiers(rawValue: 1 << 3)
    }

    /// The virtual key code (`kVK_*`), layout-independent.
    var keyCode: UInt16
    var modifiers: Modifiers
    var key: String

    static let optionSpace = KeyCombo(keyCode: UInt16(kVK_Space), modifiers: .option, key: "Space")

    /// The key caps, modifiers in the order macOS menus show them.
    var caps: [String] {
        var caps: [String] = []
        if modifiers.contains(.control) { caps.append("\u{2303}") }
        if modifiers.contains(.option) { caps.append("\u{2325}") }
        if modifiers.contains(.shift) { caps.append("\u{21E7}") }
        if modifiers.contains(.command) { caps.append("\u{2318}") }
        return caps + [key]
    }

    /// The modifier mask `RegisterEventHotKey` takes.
    var carbonModifiers: UInt32 {
        var mask = 0
        if modifiers.contains(.command) { mask |= cmdKey }
        if modifiers.contains(.option) { mask |= optionKey }
        if modifiers.contains(.control) { mask |= controlKey }
        if modifiers.contains(.shift) { mask |= shiftKey }
        return UInt32(mask)
    }

    /// "keyCode:modifiers:key", as the settings document keeps it.
    var stored: String { "\(keyCode):\(modifiers.rawValue):\(key)" }

    init(keyCode: UInt16, modifiers: Modifiers, key: String) {
        self.keyCode = keyCode
        self.modifiers = modifiers
        self.key = key
    }

    init?(stored: String) {
        let parts = stored.split(separator: ":", maxSplits: 2, omittingEmptySubsequences: false)
        guard parts.count == 3, let code = UInt16(parts[0]), let mods = UInt8(parts[1]), !parts[2].isEmpty
        else { return nil }
        self.init(keyCode: code, modifiers: Modifiers(rawValue: mods), key: String(parts[2]))
    }
}

/// What a global shortcut does: toggle the panel, or open it on a tab.
enum ShortcutAction: Hashable, Sendable {
    case toggle
    case tab(SectionID)
}

/// Where a shortcut stands, as Settings reports it.
enum ShortcutStatus: Equatable {
    /// None set.
    case off
    /// Registered: it works everywhere.
    case active
    /// macOS has it (System Settings > Keyboard > Keyboard Shortcuts); not registered.
    case usedByMacOS
    /// The registration failed: another app holds it.
    case takenByAnotherApp
    /// An earlier action has the same combination; that one gets it.
    case duplicate(of: ShortcutAction)
}

/// Registers system-wide hot keys; Carbon in the app, a spy in tests.
@MainActor
protocol HotkeyRegistering: AnyObject {
    /// Called with the id of a pressed hot key.
    var onPress: ((UInt32) -> Void)? { get set }
    /// False when the system refuses it.
    func register(_ combo: KeyCombo, id: UInt32) -> Bool
    func unregister(id: UInt32)
}

/// Whether macOS's own shortcuts (Spotlight, input sources, screenshots) use a combination.
protocol SystemShortcutChecking {
    func isTaken(_ combo: KeyCombo) -> Bool
}

/// The global shortcuts: one toggles the notch panel, one per shown tab opens the panel
/// on it. Combinations live in the settings document; registering them needs no permission
/// (Carbon hot keys). A tab hidden from the pill keeps its
/// combination but is not registered while hidden.
@MainActor
@Observable
final class GlobalShortcuts {
    /// The panel toggle's combination until the user sets or clears it.
    static let defaultToggle = KeyCombo.optionSpace

    static func key(for action: ShortcutAction) -> String {
        switch action {
        case .toggle: "shortcuts.toggle"
        case .tab(let id): "shortcuts.tab.\(id.rawValue)"
        }
    }

    /// The toggle, then the pill's shown tabs in order.
    private(set) var actions: [ShortcutAction] = [.toggle]
    private(set) var statuses: [ShortcutAction: ShortcutStatus] = [:]
    private(set) var isSuspended = false

    @ObservationIgnored private let store: SettingsStore
    @ObservationIgnored private let registrar: HotkeyRegistering
    @ObservationIgnored private let system: SystemShortcutChecking
    @ObservationIgnored private let tabs: () -> [SectionID]
    @ObservationIgnored private let perform: (ShortcutAction) -> Void
    @ObservationIgnored private var registered: [UInt32: ShortcutAction] = [:]
    /// What was registered last, so an unchanged refresh touches nothing.
    @ObservationIgnored private var applied: [ShortcutAction: KeyCombo]?
    @ObservationIgnored private var observation: SettingsObservation?

    init(
        store: SettingsStore,
        registrar: HotkeyRegistering,
        system: SystemShortcutChecking,
        tabs: @escaping () -> [SectionID],
        perform: @escaping (ShortcutAction) -> Void
    ) {
        self.store = store
        self.registrar = registrar
        self.system = system
        self.tabs = tabs
        self.perform = perform
        registrar.onPress = { [weak self] id in
            guard let self, let action = self.registered[id] else { return }
            self.perform(action)
        }
        observation = store.observe { [weak self] _ in self?.refresh() }
    }

    /// The combination set for `action`; nil when none. Reads the store, so views follow it.
    func combo(for action: ShortcutAction) -> KeyCombo? {
        switch store.value(Self.key(for: action)) {
        case .string(let stored): KeyCombo(stored: stored)
        case nil where action == .toggle: Self.defaultToggle
        default: nil
        }
    }

    func status(for action: ShortcutAction) -> ShortcutStatus {
        statuses[action] ?? .off
    }

    /// Sets a combination, or clears it with nil. A cleared toggle stays cleared: the default
    /// applies only while nothing was ever set.
    func set(_ combo: KeyCombo?, for action: ShortcutAction) {
        store.set(Self.key(for: action), .string(combo?.stored ?? ""))
        refresh()
    }

    /// While Settings records a combination: nothing fires, so the keys reach the recorder.
    func suspend() {
        isSuspended = true
        refresh()
    }

    func resume() {
        isSuspended = false
        refresh()
    }

    /// Registers what the settings and the shown tabs call for now. Call when tabs change.
    func refresh() {
        let shownTabs = tabs()
        let wanted = [ShortcutAction.toggle] + shownTabs.map(ShortcutAction.tab)
        if actions != wanted { actions = wanted }
        var desired: [ShortcutAction: KeyCombo] = [:]
        if !isSuspended {
            for action in wanted { desired[action] = combo(for: action) }
        }
        guard desired != applied else { return }
        applied = desired

        for id in registered.keys { registrar.unregister(id: id) }
        registered = [:]
        var statuses: [ShortcutAction: ShortcutStatus] = [:]
        var owners: [KeyCombo: ShortcutAction] = [:]
        var nextID: UInt32 = 1
        for action in wanted {
            guard let combo = combo(for: action) else {
                statuses[action] = .off
                continue
            }
            if let owner = owners[combo] {
                statuses[action] = .duplicate(of: owner)
                continue
            }
            owners[combo] = action
            if isSuspended {
                statuses[action] = self.statuses[action] ?? .active
            } else if system.isTaken(combo) {
                statuses[action] = .usedByMacOS
            } else if registrar.register(combo, id: nextID) {
                registered[nextID] = action
                statuses[action] = .active
                nextID += 1
            } else {
                statuses[action] = .takenByAnotherApp
            }
        }
        if self.statuses != statuses { self.statuses = statuses }
    }
}

/// What a key press does while Settings records a shortcut.
enum ShortcutRecording {
    enum Outcome: Equatable {
        case cancel
        case clear
        case set(KeyCombo)
        /// A plain or Shift-only key: it would steal typing everywhere.
        case needsModifier
    }

    private static let functionKeys: [Int: String] = [
        kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6",
        kVK_F7: "F7", kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12",
        kVK_F13: "F13", kVK_F14: "F14", kVK_F15: "F15", kVK_F16: "F16", kVK_F17: "F17",
        kVK_F18: "F18", kVK_F19: "F19", kVK_F20: "F20",
    ]

    private static let namedKeys: [Int: String] = [
        kVK_Space: "Space", kVK_Return: "Return", kVK_Tab: "Tab", kVK_Delete: "Delete",
        kVK_ForwardDelete: "Fwd Delete", kVK_Escape: "Esc", kVK_LeftArrow: "\u{2190}",
        kVK_RightArrow: "\u{2192}", kVK_UpArrow: "\u{2191}", kVK_DownArrow: "\u{2193}",
        kVK_Home: "Home", kVK_End: "End", kVK_PageUp: "Page Up", kVK_PageDown: "Page Down",
    ]

    static func outcome(keyCode: UInt16, flags: NSEvent.ModifierFlags, characters: String?) -> Outcome {
        var modifiers: KeyCombo.Modifiers = []
        if flags.contains(.command) { modifiers.insert(.command) }
        if flags.contains(.option) { modifiers.insert(.option) }
        if flags.contains(.control) { modifiers.insert(.control) }
        if flags.contains(.shift) { modifiers.insert(.shift) }
        let code = Int(keyCode)
        if modifiers.isEmpty, code == kVK_Escape { return .cancel }
        if modifiers.isEmpty, code == kVK_Delete || code == kVK_ForwardDelete { return .clear }
        if let name = functionKeys[code] {
            return .set(KeyCombo(keyCode: keyCode, modifiers: modifiers, key: name))
        }
        guard !modifiers.isDisjoint(with: [.command, .option, .control]) else { return .needsModifier }
        let label = namedKeys[code]
            ?? characters?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard let label, !label.isEmpty else { return .needsModifier }
        return .set(KeyCombo(keyCode: keyCode, modifiers: modifiers, key: label))
    }
}

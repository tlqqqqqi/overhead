import AppKit
import ApplicationServices
import CoreGraphics

/// The media keys Overhead handles (IOKit hidsystem/ev_keymap.h, NX_KEYTYPE_*).
enum MediaKey: Hashable {
    case soundUp, soundDown, mute, brightnessUp, brightnessDown
}

/// One press or release of a media key; auto-repeats arrive as further presses with
/// `isRepeat` set.
struct MediaKeyEvent: Equatable {
    var key: MediaKey
    var isDown: Bool
    var isRepeat = false

    /// NX_SUBTYPE_AUX_CONTROL_BUTTONS (IOLLEvent.h).
    static let auxControlSubtype = 8

    /// Decodes an NX_SYSDEFINED event's subtype and data1: the key code in the high 16 bits,
    /// the key state in bits 8-15 (0x0A down, 0x0B up), bit 0 the repeat flag.
    init(key: MediaKey, isDown: Bool, isRepeat: Bool = false) {
        self.key = key
        self.isDown = isDown
        self.isRepeat = isRepeat
    }

    init?(subtype: Int, data1: Int) {
        guard subtype == Self.auxControlSubtype else { return nil }
        let code = (data1 & 0xFFFF_0000) >> 16
        isRepeat = data1 & 1 != 0
        switch (data1 & 0xFF00) >> 8 {
        case 0x0A: isDown = true
        case 0x0B: isDown = false
        default: return nil
        }
        switch code {
        case 0: key = .soundUp          // NX_KEYTYPE_SOUND_UP
        case 1: key = .soundDown        // NX_KEYTYPE_SOUND_DOWN
        case 2: key = .brightnessUp     // NX_KEYTYPE_BRIGHTNESS_UP
        case 3: key = .brightnessDown   // NX_KEYTYPE_BRIGHTNESS_DOWN
        case 7: key = .mute             // NX_KEYTYPE_MUTE
        default: return nil
        }
    }
}

struct KeyModifiers: Equatable {
    var option: Bool
    var shift: Bool
}

/// What Overhead can do right now; a key whose action it cannot apply goes to macOS untouched.
struct KeyCapabilities: Equatable {
    /// Accessibility: without it the tap cannot take keys.
    var trusted: Bool
    /// The default output's volume can be set.
    var volume: Bool
    /// The default output's mute can be set.
    var mute: Bool
    /// DisplayServices can set the built-in display's brightness.
    var brightness: Bool
}

/// A change a key asks for. Steps are signed fractions of the full range.
enum LevelAction: Equatable {
    case volume(Double)
    case toggleMute
    case brightness(Double)
}

enum KeyDecision: Equatable {
    /// macOS gets the key (and shows its own overlay or opens settings).
    case pass
    /// Taken without an action: the release of a key whose press was taken.
    case swallow
    /// Taken, and the change applied by Overhead.
    case apply(LevelAction)
}

/// Decides per key event: a press is taken and applied when its
/// action can be applied, in 1/16 steps or 1/64 with Option+Shift; Option alone passes (it
/// opens Sound or Displays settings). The decision made on a physical press owns the whole
/// gesture: its repeats and its release follow it whatever the modifiers or capabilities do
/// meanwhile, so macOS never sees half a key. Mute toggles once per physical press.
struct KeyRouter {
    static let step = 1.0 / 16
    static let fineStep = 1.0 / 64

    private enum Owner: Equatable {
        case passed
        case taken(LevelAction)
    }

    private var gestures: [MediaKey: Owner] = [:]

    mutating func route(_ event: MediaKeyEvent, _ modifiers: KeyModifiers, _ capabilities: KeyCapabilities) -> KeyDecision {
        guard event.isDown else {
            guard case .taken = gestures.removeValue(forKey: event.key) else { return .pass }
            return .swallow
        }
        if event.isRepeat {
            guard case .taken(let action) = gestures[event.key] else { return .pass }
            return action == .toggleMute ? .swallow : .apply(action)
        }
        guard let action = action(for: event.key, modifiers, capabilities) else {
            gestures[event.key] = .passed
            return .pass
        }
        gestures[event.key] = .taken(action)
        return .apply(action)
    }

    /// Forgets every gesture: after the tap stops, every release goes to macOS.
    mutating func reset() {
        gestures = [:]
    }

    private func action(for key: MediaKey, _ modifiers: KeyModifiers, _ capabilities: KeyCapabilities) -> LevelAction? {
        guard capabilities.trusted, !(modifiers.option && !modifiers.shift) else { return nil }
        let step = modifiers.option && modifiers.shift ? Self.fineStep : Self.step
        switch key {
        case .soundUp: return capabilities.volume ? .volume(step) : nil
        case .soundDown: return capabilities.volume ? .volume(-step) : nil
        case .mute: return capabilities.mute ? .toggleMute : nil
        case .brightnessUp: return capabilities.brightness ? .brightness(step) : nil
        case .brightnessDown: return capabilities.brightness ? .brightness(-step) : nil
        }
    }
}

/// Why the system turned the tap off.
enum KeyTapStopReason: Equatable, Sendable {
    /// The callback was too slow (kCGEventTapDisabledByTimeout).
    case timeout
    /// Secure input or the user (kCGEventTapDisabledByUserInput).
    case userInput

    var label: String {
        switch self {
        case .timeout: "timeout"
        case .userInput: "user input"
        }
    }
}

/// What the tap callback does with an event type.
enum EventTapResponse: Equatable {
    /// The system turned the tap off: it latches off and is never re-enabled here
    /// (the frozen clicks).
    case disabled(KeyTapStopReason)
    /// NX_SYSDEFINED (14): a media key, maybe.
    case decode
    case ignore

    static let systemDefinedType: UInt32 = 14

    init(for type: CGEventType) {
        switch type {
        case .tapDisabledByTimeout: self = .disabled(.timeout)
        case .tapDisabledByUserInput: self = .disabled(.userInput)
        default: self = type.rawValue == Self.systemDefinedType ? .decode : .ignore
        }
    }
}

/// Sees media keys and may take them. The decision is made off the main thread against the
/// capability snapshot; a taken key's action arrives on the main actor afterwards.
@MainActor
protocol KeyWatcher: AnyObject {
    /// False when the tap could not be created (no Accessibility).
    @discardableResult
    /// `onStopped` reports a tap the system disabled; the watcher has stopped by then and stays
    /// off until started again.
    func start(
        _ capabilities: KeyCapabilities,
        onAction: @escaping @MainActor @Sendable (LevelAction, MediaKey) -> Void,
        onStopped: @escaping @MainActor @Sendable (KeyTapStopReason) -> Void
    ) -> Bool
    /// Stops the tap; when the system had disabled it, `onStopped` reports that here, once,
    /// whichever stop comes first.
    func stop()
    var isRunning: Bool { get }
    /// The main actor has handled `key`'s action: its next repeat may hand on another.
    func finished(_ key: MediaKey)
    /// Replaces the snapshot the tap decides with.
    func update(_ capabilities: KeyCapabilities)
}

/// Accessibility trust, which lets an active tap see and take the keys.
@MainActor
protocol KeyAccess {
    /// Asks with the system prompt when `prompt`; the answer arrives later, so the result is
    /// today's state.
    func isTrusted(prompt: Bool) -> Bool
}

struct AccessibilityKeyAccess: KeyAccess {
    func isTrusted(prompt: Bool) -> Bool {
        // The key's value is "AXTrustedCheckOptionPrompt" (HIServices AXUIElement.h); the global
        // is not concurrency-safe in Swift 6, so it is spelled out.
        AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": prompt] as CFDictionary)
    }
}

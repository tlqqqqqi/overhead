import Carbon.HIToolbox
import Foundation

/// Global hot keys through the Carbon Event Manager: `RegisterEventHotKey` on the application
/// event target. It needs no Accessibility or Input Monitoring permission; the system delivers
/// only the registered combinations, never other keystrokes. Combinations are registered
/// exclusive, so one another app already holds exclusively fails instead of firing twice.
@MainActor
final class CarbonHotkeyRegistrar: HotkeyRegistering {
    var onPress: ((UInt32) -> Void)?

    /// 'OvHd': marks Overhead's hot keys in the shared event stream.
    nonisolated private static let signature: OSType = 0x4F76_4864
    private var refs: [UInt32: EventHotKeyRef] = [:]
    private var handler: EventHandlerRef?

    func register(_ combo: KeyCombo, id: UInt32) -> Bool {
        installHandlerIfNeeded()
        guard handler != nil else { return false }
        unregister(id: id)
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(
            UInt32(combo.keyCode), combo.carbonModifiers, EventHotKeyID(signature: Self.signature, id: id),
            GetApplicationEventTarget(), OptionBits(kEventHotKeyExclusive), &ref
        )
        guard status == noErr, let ref else { return false }
        refs[id] = ref
        return true
    }

    func unregister(id: UInt32) {
        guard let ref = refs.removeValue(forKey: id) else { return }
        UnregisterEventHotKey(ref)
    }

    private func installHandlerIfNeeded() {
        guard handler == nil else { return }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        // The registrar lives as long as the process (ShellRuntime owns it and is never torn
        // down), so an unretained pointer holds and the handler is never removed.
        let context = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            guard let event, let context else { return OSStatus(eventNotHandledErr) }
            var id = EventHotKeyID()
            let status = GetEventParameter(
                event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                MemoryLayout<EventHotKeyID>.size, nil, &id
            )
            guard status == noErr, id.signature == CarbonHotkeyRegistrar.signature else {
                return OSStatus(eventNotHandledErr)
            }
            let registrar = Unmanaged<CarbonHotkeyRegistrar>.fromOpaque(context).takeUnretainedValue()
            let hotKey = id.id
            // The application's event loop delivers it on the main thread; anything else hops there.
            if Thread.isMainThread {
                MainActor.assumeIsolated { registrar.onPress?(hotKey) }
            } else {
                DispatchQueue.main.async { MainActor.assumeIsolated { registrar.onPress?(hotKey) } }
            }
            return noErr
        }, 1, &spec, context, &handler)
    }
}

/// macOS's own enabled shortcuts from the Keyboard Shortcuts settings (`CopySymbolicHotKeys`).
/// Registering one of these succeeds but never fires, so Settings reports it instead.
struct SymbolicHotKeys: SystemShortcutChecking {
    func isTaken(_ combo: KeyCombo) -> Bool {
        var unmanaged: Unmanaged<CFArray>?
        guard CopySymbolicHotKeys(&unmanaged) == noErr,
              let entries = unmanaged?.takeRetainedValue() as? [[String: Any]]
        else { return false }
        // Compare only the four modifiers a combo can hold; the stored masks may carry more bits.
        let relevant = UInt32(cmdKey | optionKey | controlKey | shiftKey)
        return entries.contains { entry in
            guard (entry["kHISymbolicHotKeyEnabled"] as? Bool) == true,
                  let code = (entry["kHISymbolicHotKeyCode"] as? NSNumber)?.uint32Value,
                  let mods = (entry["kHISymbolicHotKeyModifiers"] as? NSNumber)?.uint32Value
            else { return false }
            return code == UInt32(combo.keyCode) && mods & relevant == combo.carbonModifiers
        }
    }
}

/// Registers nothing with the system: hosted test runs, where the app must not take keys.
@MainActor
final class InertHotkeyRegistrar: HotkeyRegistering {
    var onPress: ((UInt32) -> Void)?
    func register(_ combo: KeyCombo, id: UInt32) -> Bool { true }
    func unregister(id: UInt32) {}
}

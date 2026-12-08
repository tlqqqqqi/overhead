import Foundation

/// Why a keyboard session ended; the module keeps or drops its draft by it.
enum KeyboardSessionEnd: Equatable, Sendable {
    /// The module called `end()` (Add, Cancel, Esc).
    case ended
    /// Another tab was selected, or the session's section left the pill.
    case sectionChanged
    /// The panel lost key by itself: a click outside it, another app or window took the keyboard.
    case resignedKey
    /// The panel went away (the notch screen was unplugged or the lid closed).
    case panelHidden
    /// A newer session took over the keyboard; the panel stays key for it.
    case replaced
}

/// The panel's hold on the keyboard for one edit (quick add). Start one with
/// `ModuleContext.beginKeyboardSession(onEnd:)`; while it is active the panel is key and stays
/// open wherever the pointer goes. `onEnd` runs exactly once, whatever ends it.
@MainActor
final class KeyboardSession {
    /// The section shown when the session began; selecting another one ends it.
    let section: SectionID?
    private(set) var isActive = true
    private let onEnd: (KeyboardSessionEnd) -> Void
    private let endRequested: (KeyboardSession) -> Void

    init(
        section: SectionID?,
        onEnd: @escaping (KeyboardSessionEnd) -> Void,
        endRequested: @escaping (KeyboardSession) -> Void
    ) {
        self.section = section
        self.onEnd = onEnd
        self.endRequested = endRequested
    }

    /// Give the keyboard back to the app that had it. Harmless once the session has ended.
    func end() {
        guard isActive else { return }
        endRequested(self)
    }

    /// Called by the shell once the keyboard is released.
    func finish(_ reason: KeyboardSessionEnd) {
        guard isActive else { return }
        isActive = false
        onEnd(reason)
    }
}

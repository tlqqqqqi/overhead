import AppKit
import SwiftUI

/// The Settings window as the presenter sees it; `SettingsWindowHost` in the app, a spy in tests.
@MainActor
protocol SettingsWindowShowing: AnyObject {
    /// Brings the window up: out of the Dock if minimized, to the front, key.
    func show()
}

/// Asks for the app to become active; `NSApplication` in the app, a spy in tests.
@MainActor
protocol AppActivating: AnyObject {
    func activate()
}

/// Overhead stays an accessory app (no Dock icon); presenting Settings asks for activation so
/// the window takes the keyboard. Activation is cooperative and may be refused; the window is
/// still ordered to the front.
final class AppActivation: AppActivating {
    func activate() { NSApplication.shared.activate() }
}

/// The one owner of the Settings window. The panel gear's
/// "Settings...", Cmd-, and an explicit reopen all come here. A cold or login
/// launch never calls it, so the window never opens on its own. The window is built on first
/// use and kept: later calls bring the same window to the front, minimized or behind other apps.
@MainActor
final class SettingsPresenter {
    private let activation: AppActivating
    private let makeWindow: () -> SettingsWindowShowing
    private var window: SettingsWindowShowing?

    init(activation: AppActivating, makeWindow: @escaping () -> SettingsWindowShowing) {
        self.activation = activation
        self.makeWindow = makeWindow
    }

    var hasWindow: Bool { window != nil }

    func present() {
        let window = self.window ?? makeWindow()
        self.window = window
        activation.activate()
        window.show()
    }

    /// The panel gear's "Settings..." opens the window through here.
    func connect(_ controller: PanelController) {
        controller.openSettings = { [weak self] in self?.present() }
    }
}

/// The Settings window: dark, full-size content under a transparent title bar so the black
/// sidebar reaches the top. Cmd-W closes it (an accessory app's main menu is not shown, so the
/// window answers it itself).
final class SettingsWindow: NSWindow {
    enum KeyAction: Equatable {
        case close
        case none
    }

    static func action(for characters: String, modifiers: NSEvent.ModifierFlags) -> KeyAction {
        let flags = modifiers.intersection(.deviceIndependentFlagsMask).subtracting([.capsLock, .numericPad, .function])
        return flags == .command && characters.lowercased() == "w" ? .close : .none
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        switch Self.action(for: event.charactersIgnoringModifiers ?? "", modifiers: event.modifierFlags) {
        case .close:
            performClose(nil)
            return true
        case .none:
            return super.performKeyEquivalent(with: event)
        }
    }
}

/// Hosts `SettingsView` in a `SettingsWindow`, built once and kept when closed.
@MainActor
final class SettingsWindowHost: SettingsWindowShowing {
    static let size = CGSize(width: 820, height: 600)

    let window: SettingsWindow

    init(model: SettingsModel) {
        window = SettingsWindow(
            contentRect: CGRect(origin: .zero, size: Self.size),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "Settings"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        window.minSize = CGSize(width: 700, height: 460)
        let controller = NSHostingController(rootView: SettingsView(model: model))
        controller.sizingOptions = []
        window.contentViewController = controller
        window.setContentSize(Self.size)
        window.center()
        window.setFrameAutosaveName("OverheadSettings")
    }

    func show() {
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        // A refused activation still puts the window in front of other apps.
        window.orderFrontRegardless()
    }
}

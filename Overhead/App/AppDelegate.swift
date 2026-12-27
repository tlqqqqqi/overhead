import AppKit

/// App life-cycle events SwiftUI leaves to AppKit. Launching Overhead again (Finder,
/// Spotlight, a double click) while it runs sends a reopen event: that opens Settings. Launch
/// itself, at login or by hand, opens nothing.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let presenter: () -> SettingsPresenter

    /// The adaptor builds it with no arguments: the app's own presenter.
    override convenience init() {
        self.init(presenter: { SettingsRuntime.shared.presenter })
    }

    init(presenter: @escaping () -> SettingsPresenter) {
        self.presenter = presenter
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // A cold or login launch never opens Settings.
        ShellRuntime.shared.updater?.launched()
    }

    func applicationWillTerminate(_ notification: Notification) {
        ShellRuntime.shared.updater?.willQuit()
        ShellRuntime.shared.keepAwake?.stop()
    }

    /// Settings comes up (or to the front, also when minimized); false tells AppKit not to run
    /// its own reopen handling on top.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        presenter().present()
        return false
    }
}

import SwiftUI

/// The binary's entry: the app, or the lid watchdog that Overhead starts from its own binary.
@main
enum Entry {
    @MainActor static func main() {
        if CommandLine.arguments.dropFirst().first == WatchdogProcess.argument {
            WatchdogProcess.serve()
        } else {
            OverheadApp.main()
        }
    }
}

/// Overhead runs as an agent app: no Dock icon, no main window, no menu bar item.
/// Settings opens from the
/// panel's gear, Cmd-, and launching Overhead again; Quit Overhead is in the gear menu and on
/// Settings > General.
struct OverheadApp: App {
    @NSApplicationDelegateAdaptor private var appDelegate: AppDelegate
    private let settings = SettingsRuntime.shared

    var body: some Scene {
        // An App needs a scene. The Settings scene is a singleton window shown only when asked
        // for, never at launch; its own Settings command is replaced by ours below, so it is
        // never asked for and Settings stays the presenter's window.
        Settings { EmptyView() }
            .commands {
                CommandGroup(replacing: .appSettings) {
                    Button("Settings\u{2026}") { settings.presenter.present() }
                        .keyboardShortcut(",")
                }
            }
    }
}

/// The Settings window's owners for the whole process: launch at login, the window's model
/// and the presenter, wired to the panel's gear.
@MainActor
final class SettingsRuntime {
    static let shared = SettingsRuntime()

    let launchAtLogin = LaunchAtLogin()
    let model: SettingsModel
    let presenter: SettingsPresenter

    private init() {
        let shell = ShellRuntime.shared
        let model = SettingsModel(
            store: shell.settings, catalogue: shell.placeholders.host, launchAtLogin: launchAtLogin,
            shortcuts: shell.shortcuts, updater: shell.updater
        )
        self.model = model
        presenter = SettingsPresenter(activation: AppActivation()) { SettingsWindowHost(model: model) }
        presenter.connect(shell.controller)
    }
}

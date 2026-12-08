import Foundation
import Testing
@testable import Overhead

/// No menu bar icon in the finished app. The temporary menu
/// bar item was the only Quit; Quit Overhead now lives in the panel's gear menu and on
/// Settings > General.
struct QuitAndMenuBarTests {
    @Test func theGearMenuOffersSettingsAndQuit() {
        let items = GearMenuItem.allCases
        #expect(items.map(\.title) == ["Edit Tabs and Home\u{2026}", "Settings\u{2026}", "Quit Overhead"])
        #expect(GearMenuItem.settings.shortcut == "\u{2318},")
        #expect(GearMenuItem.quit.shortcut == "\u{2318}Q")
    }

    /// The app declares no menu bar item.
    @Test func theAppHasNoMenuBarExtra() throws {
        let source = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Overhead/App/OverheadApp.swift")
        let text = try String(contentsOf: source, encoding: .utf8)
        #expect(!text.contains("MenuBarExtra("))
        #expect(text.contains("CommandGroup(replacing: .appSettings)"))
    }
}

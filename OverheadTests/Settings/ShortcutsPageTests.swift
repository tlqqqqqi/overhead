import AppKit
import SwiftUI
import Testing
@testable import Overhead

@MainActor
struct ShortcutsPageTests {
    @Test func tabsAreNamedAsInTheSidebar() {
        #expect(ShortcutsPage.look(of: .tab(.vpn)).title == "Connection")
        #expect(ShortcutsPage.look(of: .tab(.home)).title == "Home")
        #expect(ShortcutsPage.look(of: .toggle).title == "Open or close the panel")
    }

    @Test func onlyShortcutsThatDoNotWorkGetALine() {
        #expect(ShortcutsPage.message(for: .active) == nil)
        #expect(ShortcutsPage.message(for: .off) == nil)
        #expect(ShortcutsPage.message(for: .usedByMacOS)?.contains("macOS uses") == true)
        #expect(ShortcutsPage.message(for: .takenByAnotherApp)?.contains("Another app") == true)
        #expect(ShortcutsPage.message(for: .duplicate(of: .toggle))?.contains("Open or close the panel") == true)
    }

    @Test func thePageRendersWithAConflict() {
        let store = SettingsStore(backend: InMemorySettingsBackend())
        let registrar = HotkeyRegistrarSpy()
        registrar.taken = [.optionSpace]
        let shortcuts = GlobalShortcuts(store: store, registrar: registrar, system: SystemShortcutsFake(),
                                        tabs: { [.home, .music] }, perform: { _ in })
        shortcuts.refresh()
        let host = NSHostingView(rootView: ShortcutsPage(shortcuts: shortcuts).frame(width: 560, height: 420))
        host.frame = CGRect(x: 0, y: 0, width: 560, height: 420)
        host.layoutSubtreeIfNeeded()
        #expect(host.fittingSize.width > 0)
        #expect(shortcuts.status(for: .toggle) == .takenByAnotherApp)
    }

    @Test func theSidebarHasAShortcutsPage() {
        let model = SettingsModel(store: SettingsStore(backend: InMemorySettingsBackend()),
                                  catalogue: FakeSettingsCatalogue.standard(),
                                  launchAtLogin: LaunchAtLogin(service: FakeLoginItemService(status: .notRegistered)))
        model.page = .shortcuts
        #expect(model.page == .shortcuts)
        #expect(model.shortcuts == nil)
    }
}

import CoreGraphics
import SwiftUI
import Testing
@testable import Overhead

@MainActor
private final class TabModule: NotchModule {
    let id: String
    let section: ModuleSection?
    var settingsContent: AnyView? { AnyView(Text("page")) }

    init(_ id: String, tab: SectionID) {
        self.id = id
        section = ModuleSection(id: tab, title: id.uppercased(), symbol: "circle") { AnyView(EmptyView()) }
    }
}

/// The module host as Settings reads it: the real modules only, named and coloured for
/// Settings, with their notices, pages and in-use state.
@MainActor
struct SettingsCatalogueTests {
    private static var keep: [AnyObject] = []

    @Test func theHostListsRealModulesForSettingsWithoutThePlaceholders() {
        let settings = SettingsStore(backend: InMemorySettingsBackend())
        let controller = PanelController(
            panelHeight: 500, screens: { [] }, clock: { 0 }, mouseLocation: { .zero },
            scheduler: SchedulerSpy(), makePanel: { PanelSpy() }
        )
        let placeholders = Placeholders(controller: controller, clock: { 0 }, modules: [TabModule("vpn", tab: .vpn)],
                                        settings: settings)
        Self.keep += [controller, placeholders]
        let host = placeholders.host

        #expect(host.settingsModules.map(\.id) == ["vpn"])
        let vpn = host.settingsModules[0]
        #expect(vpn.name == "Connection")
        #expect(vpn.tab == .vpn)
        #expect(vpn.notices.map(\.id) == ["vpn.other"])
        #expect(vpn.content != nil)

        #expect(host.isInUse(moduleID: "vpn"))
        settings.setTab(.vpn, hidden: true)
        settings.setNotice("vpn.other", on: false)
        #expect(!host.isInUse(moduleID: "vpn"))
        #expect(!host.isInUse(moduleID: "nothing"))
    }
}

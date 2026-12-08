import SwiftUI

/// The Settings window's look: dark, a black sidebar like the notch body,
/// native controls tinted with the icon's violet.
enum SettingsLook {
    /// The icon's violet; a starting value, tuned on the real build.
    static let violet = Color(red: 0x8A / 255, green: 0x5C / 255, blue: 0xF6 / 255)
    /// The detail pages' background.
    static let page = Color(white: 0.11)
    static let sidebar = Color.black
}

/// The Settings window: a sidebar of pages (General, Home & Tabs, Notch & Notices, Shortcuts, Permissions,
/// then one row per module) and the selected page.
struct SettingsView: View {
    @Bindable var model: SettingsModel

    var body: some View {
        NavigationSplitView {
            SettingsSidebar(model: model)
                .navigationSplitViewColumnWidth(min: 200, ideal: 232, max: 280)
        } detail: {
            page
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(SettingsLook.page)
        }
        .tint(SettingsLook.violet)
        .accentColor(SettingsLook.violet)
        .preferredColorScheme(.dark)
        .frame(minWidth: 700, minHeight: 460)
    }

    @ViewBuilder
    private var page: some View {
        switch model.page {
        case .general: GeneralPage(model: model)
        case .homeTabs: HomeTabsPage(model: model)
        case .notices: NoticesPage(model: model)
        case .permissions: PermissionsPage(model: model.permissions)
        case .shortcuts: ShortcutsPage(shortcuts: model.shortcuts)
        case .module(let id):
            if let module = model.modules.first(where: { $0.id == id }) {
                ModulePage(model: model, module: module)
            } else {
                GeneralPage(model: model)
            }
        }
    }
}

/// The black sidebar: SF Symbols on rounded squares, modules in their hue, "Not in use" beside
/// a module that is.
struct SettingsSidebar: View {
    @Bindable var model: SettingsModel

    var body: some View {
        List(selection: $model.page) {
            SidebarRow(title: "General", symbol: "gearshape.fill", hue: Color(white: 0.39)).tag(SettingsPage.general)
            SidebarRow(title: "Home & Tabs", symbol: "square.grid.2x2.fill", hue: .indigo).tag(SettingsPage.homeTabs)
            SidebarRow(title: "Notch & Notices", symbol: "rectangle.topthird.inset.filled", hue: Color(white: 0.23))
                .tag(SettingsPage.notices)
            SidebarRow(title: "Shortcuts", symbol: "keyboard.fill", hue: Color(white: 0.33)).tag(SettingsPage.shortcuts)
            SidebarRow(title: "Permissions", symbol: "lock.fill", hue: Color(white: 0.28)).tag(SettingsPage.permissions)
            Section("Modules") {
                ForEach(model.modules) { module in
                    SidebarRow(title: module.name, symbol: module.symbol, hue: module.hue,
                               note: model.isInUse(module.id) ? nil : "Not in use")
                        .tag(SettingsPage.module(module.id))
                }
            }
        }
        .listStyle(.sidebar)
        .scrollContentBackground(.hidden)
        .background(SettingsLook.sidebar)
    }
}

private struct SidebarRow: View {
    let title: String
    let symbol: String
    let hue: Color
    var note: String?

    var body: some View {
        HStack(spacing: 9) {
            SymbolTile(symbol: symbol, hue: hue)
            Text(title)
                .lineLimit(1)
            if let note {
                Spacer(minLength: 4)
                Text(note)
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// A white SF Symbol on a rounded square in a hue, as in System Settings.
struct SymbolTile: View {
    let symbol: String
    let hue: Color
    var size: CGFloat = 22

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.55, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(RoundedRectangle(cornerRadius: size * 0.27, style: .continuous).fill(hue))
            .accessibilityHidden(true)
    }
}

/// A page: its title, then a grouped form.
struct SettingsPageForm<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title)
                .font(.system(size: 20, weight: .bold))
                .padding(.horizontal, 28)
                .padding(.top, 18)
                .accessibilityAddTraits(.isHeader)
            Form { content }
                .formStyle(.grouped)
                .scrollContentBackground(.hidden)
        }
    }
}

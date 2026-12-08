import SwiftUI

/// A module as the Settings window shows it: its name and look in the sidebar, its tab, its
/// notices and its own page of small values.
struct SettingsModule: Identifiable {
    var id: String
    var name: String
    var symbol: String
    var hue: Color
    /// Its tab in the pill; nil when it has none.
    var tab: SectionID?
    /// What it can show in the closed notch, each with a switch (a catch-all when it declares
    /// none).
    var notices: [Notice]
    /// `NotchModule.settingsContent`.
    var content: AnyView?
}

/// Where Settings reads the modules from; the module host in the app, a fake in tests.
@MainActor
protocol SettingsCatalogue: AnyObject {
    /// Every real module, in the registry's order.
    var settingsModules: [SettingsModule] { get }
    /// Its tab shows, a widget is on Home or a notice is on (`ModuleHost.isInUse`).
    func isInUse(moduleID: String) -> Bool
}

/// How a module looks in Settings: name, SF Symbol and hue (DESIGN.md, Feature hues). The VPN
/// module is called "Connection" here.
struct ModuleAppearance: Equatable {
    var name: String
    var symbol: String
    var hue: Color

    static func of(_ moduleID: String) -> ModuleAppearance {
        switch moduleID {
        case "music": ModuleAppearance(name: "Music", symbol: "music.note", hue: Palette.music)
        case "system": ModuleAppearance(name: "System", symbol: "cpu", hue: Palette.cpu)
        case "timer": ModuleAppearance(name: "Timer", symbol: "timer", hue: Palette.timer)
        case "weather": ModuleAppearance(name: "Weather", symbol: "cloud.sun.fill", hue: WeatherModule.hue)
        case "calendar": ModuleAppearance(name: "Calendar", symbol: "calendar", hue: Palette.calendar)
        case "agents": ModuleAppearance(name: "Agents", symbol: "sparkles", hue: Palette.claude)
        case "shelf": ModuleAppearance(name: "Shelf", symbol: "tray", hue: Palette.download)
        case "vpn": ModuleAppearance(name: "Connection", symbol: "network", hue: Palette.vpn)
        case "bluetooth": ModuleAppearance(name: "Bluetooth", symbol: "headphones", hue: .blue)
        case "focus": ModuleAppearance(name: "Focus", symbol: "moon.fill", hue: .indigo)
        case "level": ModuleAppearance(name: "Volume and Brightness", symbol: "speaker.wave.2.fill", hue: .yellow)
        default: ModuleAppearance(name: moduleID.prefix(1).uppercased() + moduleID.dropFirst(), symbol: "square.dashed", hue: .gray)
        }
    }
}

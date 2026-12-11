import SwiftUI

/// The volume and brightness page in Settings: the switch that lets Overhead take the keys. Off
/// by default: taking keys needs Accessibility, which the switch asks for when turned on.
struct LevelSettingsView: View {
    let takeover: KeyTakeover
    let setOn: (Bool) -> Void

    var body: some View {
        Section("Keys") {
            Toggle(isOn: Binding(get: { takeover.isOn }, set: setOn)) {
                RowLabel("Replace the macOS volume and brightness pop-ups", detail: Self.detail(takeover))
            }
        }
    }

    static func detail(_ takeover: KeyTakeover) -> String {
        if takeover.stopReason != nil {
            return "macOS turned this off. The keys work as usual; turn it on to try again."
        }
        guard takeover.isOn else {
            return "macOS shows its own pop-ups, and the notch shows volume only. Needs Accessibility."
        }
        return takeover.needsAccessibility
            ? "Turn on Overhead in System Settings > Privacy & Security > Accessibility."
            : "The keys show volume and brightness in the notch only."
    }
}

import SwiftUI

/// Bluetooth's page in Settings. Hiding the macOS "Connected" pill is shown for reference: no
/// supported way works on macOS 26, so it cannot be turned on here;
/// a value carried over as on can still be turned off.
struct BluetoothSettingsView: View {
    let settings: SettingsStore?

    var body: some View {
        let isOn = settings?.bool(BluetoothModule.hidesPillKey) ?? false
        Section("Bluetooth") {
            Toggle(isOn: Binding(get: { isOn }, set: { settings?.set(BluetoothModule.hidesPillKey, .bool($0)) })) {
                RowLabel("Hide the macOS Connected pill", detail: "Not possible on macOS 26; shown for reference.")
            }
            .toggleStyle(.switch)
            .disabled(!isOn)
        }
    }
}

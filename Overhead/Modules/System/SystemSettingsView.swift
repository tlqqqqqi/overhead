import SwiftUI

/// System's page in Settings: how long the CPU must stay high before the notch warns.
struct SystemSettingsView: View {
    let module: SystemModule

    var body: some View {
        Section("Alerts") {
            Picker(selection: Binding(get: { module.cpuAlertMinutes }, set: { module.cpuAlertMinutes = $0 })) {
                ForEach(SystemModule.cpuAlertChoices, id: \.self) { Text("\($0) minutes").tag($0) }
            } label: {
                RowLabel("CPU alert after", detail: "Sustained load above 85% before the notch warns you.")
            }
            .pickerStyle(.menu)
        }
    }
}

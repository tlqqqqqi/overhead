import SwiftUI

/// Timer's page in Settings: whether the alarm rings when a countdown ends (its only control).
struct TimerSettingsView: View {
    let module: TimerModule

    var body: some View {
        Section("Sound") {
            Toggle(isOn: Binding(get: { module.soundOn }, set: { module.soundOn = $0 })) {
                RowLabel("Ring when a timer finishes", detail: "Off, the finish shows only as a peek.")
            }
            .toggleStyle(.switch)
        }
    }
}

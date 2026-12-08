import SwiftUI

/// Calendar's page in Settings: how long before a meeting the first peek comes. The reminders'
/// on and off are the meeting notices in Notch & Notices.
struct CalendarSettingsView: View {
    let module: CalendarModule

    var body: some View {
        Section("Reminders") {
            Picker(selection: Binding(get: { module.reminderMinutes }, set: { module.reminderMinutes = $0 })) {
                ForEach(CalendarModule.reminderChoices, id: \.self) { Text("\($0) minutes").tag($0) }
            } label: {
                RowLabel("Remind me before meetings", detail: "The first meeting peek; a second one comes at the start.")
            }
            .pickerStyle(.menu)
        }
    }
}

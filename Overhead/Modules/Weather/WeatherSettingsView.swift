import SwiftUI

/// Weather's page in Settings: a city that overrides the Mac's location (and stands in when
/// location access is off), and where the weather comes from now.
struct WeatherSettingsView: View {
    let module: WeatherModule
    @State private var draft: String = ""

    static let locationPane = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocationServices")!

    var body: some View {
        Section("Place") {
            TextField(text: $draft, prompt: Text("Use my location")) {
                RowLabel("City", detail: "Leave empty to use the Mac's location.")
            }
            .onSubmit { module.setCity(draft) }
            .onAppear { draft = module.city }
            .onChange(of: module.city) { _, city in if city != draft { draft = city } }
            HStack {
                Text(module.sourceLine).foregroundStyle(.secondary)
                Spacer()
                if draft.trimmingCharacters(in: .whitespaces) != module.city {
                    Button("Use") { module.setCity(draft) }
                }
                if module.locationDenied && module.city.isEmpty {
                    Button("Open Location Services") { NSWorkspace.shared.open(Self.locationPane) }
                }
            }
        }
    }
}

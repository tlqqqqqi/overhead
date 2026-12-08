import SwiftUI

/// Focus's page in Settings: nothing to set; why the macOS Focus pill still shows.
struct FocusSettingsView: View {
    var body: some View {
        Section("Focus") {
            RowLabel("The macOS Focus pill", detail: "It cannot be hidden on macOS 26, so Overhead's own Focus peek is off by default.")
        }
    }
}

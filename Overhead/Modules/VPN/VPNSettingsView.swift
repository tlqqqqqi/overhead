import SwiftUI

/// The Connection page in Settings: the service On connects, shown here and chosen only in the
/// Connection tab's client menu, so there is one control for it.
struct VPNSettingsView: View {
    let module: VPNModule

    var body: some View {
        Section("Connection") {
            LabeledContent {
                Text(module.target?.name ?? "None yet").foregroundStyle(.secondary)
            } label: {
                RowLabel("VPN service", detail: "The one On connects. Choose it from the client menu in the Connection tab.")
            }
        }
    }
}

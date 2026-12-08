import SwiftUI

/// Music's page in Settings: whether the notch takes the album's colour.
struct MusicSettingsView: View {
    let module: MusicModule

    var body: some View {
        Section("Notch") {
            Toggle(isOn: Binding(get: { module.usesArtworkTint }, set: { module.usesArtworkTint = $0 })) {
                RowLabel("Artwork colour in the notch", detail: "Tints the sound bars with the album colour.")
            }
            .toggleStyle(.switch)
        }
    }
}

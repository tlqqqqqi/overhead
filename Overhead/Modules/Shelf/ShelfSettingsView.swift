import AppKit
import SwiftUI

/// The Shelf's page in Settings: how many downloads run at once, Shake-to-Pocket, and the
/// folder downloads and conversion results are saved in (Downloads unless a folder is chosen here). Both apply to
/// the next job; running ones go on as they started.
struct ShelfSettingsView: View {
    let module: ShelfModule

    var body: some View {
        Section("Downloads") {
            Picker(selection: Binding(get: { module.parallelDownloads }, set: { module.parallelDownloads = $0 })) {
                ForEach(ShelfModule.parallelChoices, id: \.self) { Text("\($0)").tag($0) }
            } label: {
                RowLabel("Parallel downloads", detail: "More wait in line; lowering it stops nothing already running.")
            }
            .pickerStyle(.menu)
        }
        Section("Pocket") {
            Toggle(isOn: Binding(get: { module.pocketOn }, set: { module.pocketOn = $0 })) {
                RowLabel("Shake files to open Pocket",
                         detail: "Shake a file drag sideways to park files under the pointer. Off, an open Pocket stays until closed.")
            }
            .toggleStyle(.switch)
        }
        Section("Saving") {
            HStack {
                RowLabel("Save downloads and results in", detail: detail)
                Spacer()
                if module.saveFolderPath != nil {
                    Button("Downloads") { module.saveFolderPath = nil }
                }
                Button("Choose\u{2026}") { choose() }
            }
        }
    }

    /// The folder in use, and why when a chosen one is missing.
    private var detail: String {
        let shown = (module.saveFolder.path as NSString).abbreviatingWithTildeInPath
        guard let chosen = module.saveFolderPath, module.saveFolder.path != chosen else { return shown }
        return "\(shown) - the chosen folder is missing"
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose"
        panel.message = "Choose where downloads and conversion results are saved"
        panel.directoryURL = module.saveFolder
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            MainActor.assumeIsolated { module.saveFolderPath = url.path }
        }
    }
}

import AppKit
import SwiftUI

/// Agents' page in Settings: where Codex is, for its usage reading. Found in the usual places
/// unless a file is chosen here.
struct AgentsSettingsView: View {
    let module: AgentsModule

    var body: some View {
        Section("Codex") {
            HStack {
                RowLabel("Codex location", detail: module.codexPath ?? "Found automatically")
                Spacer()
                if module.codexPath != nil {
                    Button("Automatic") { module.codexPath = nil }
                }
                Button("Choose\u{2026}") { choose() }
            }
        }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.treatsFilePackagesAsDirectories = true
        panel.message = "Choose the codex executable"
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            MainActor.assumeIsolated { module.codexPath = url.path }
        }
    }
}

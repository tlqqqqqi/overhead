import AppKit
import SwiftUI

/// The Shelf's page in Settings: how many downloads run at once, Shake-to-Pocket, where
/// yt-dlp and ffmpeg come from, and the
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
        Section("Tools") {
            ShelfToolRows(tools: module.tools)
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

/// yt-dlp, ffmpeg and ffprobe: where each comes from and its version, read off the main
/// thread each time the page shows and after an install; a Download row when any is missing.
private struct ShelfToolRows: View {
    let tools: ToolSetup
    @State private var statuses: [ToolStatus]?

    var body: some View {
        Group {
            if let statuses {
                ForEach(statuses, id: \.name) { status in
                    RowLabel(status.name, detail: status.detail)
                }
                if statuses.contains(where: { $0.source == .missing }) || tools.isShown {
                    downloadRow
                }
            } else {
                RowLabel("yt-dlp, ffmpeg and ffprobe", detail: "Checking\u{2026}")
            }
        }
        // Read again when an install ends (the offer hides).
        .task(id: tools.isShown) {
            statuses = await Task.detached(priority: .utility) { ToolInventory.load() }.value
        }
    }

    @ViewBuilder private var downloadRow: some View {
        HStack {
            switch tools.phase {
            case let .downloading(fraction):
                RowLabel(tools.progressText, detail: ShelfModule.percent(fraction))
                Spacer()
                ProgressView(value: fraction)
                    .frame(width: 120)
            case let .failed(message):
                RowLabel("The download failed", detail: message)
                Spacer()
                Button("Try again") { tools.accept() }
            default:
                RowLabel("Download the missing tools", detail: "Free builds, checked before they are installed in Overhead's own folder.")
                Spacer()
                Button("Download") {
                    if tools.phase == .hidden { tools.offer(.download) }
                    tools.accept()
                }
            }
        }
    }
}

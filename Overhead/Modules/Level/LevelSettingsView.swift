import SwiftUI

/// The volume and brightness page in Settings: whether Overhead takes the keys, read-only. The
/// switch is a safety switch set by hand until the rebuilt key tap passes review (issue #13),
/// so Settings shows it and offers no control.
struct LevelSettingsView: View {
    let takesKeys: Bool
    /// The system disabled the tap this run.
    let stopped: Bool

    var body: some View {
        Section("Keys") {
            LabeledContent {
                Text(status).foregroundStyle(.secondary)
            } label: {
                RowLabel("Volume and brightness keys", detail: detail)
            }
        }
    }

    private var status: String {
        if !takesKeys { return "Left to macOS" }
        return stopped ? "Stopped by macOS" : "Taken by Overhead"
    }

    private var detail: String {
        if !takesKeys {
            return "macOS shows its own overlay; Overhead's strip follows volume changes from anywhere."
        }
        return stopped
            ? "macOS turned the key tap off. It stays off until it is turned on again by hand."
            : "Overhead applies the keys itself, so macOS shows no overlay."
    }
}

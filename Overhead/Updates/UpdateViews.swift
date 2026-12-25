import SwiftUI

/// The panel's quiet reminder beside the gear, on every tab: shown from the moment a newer
/// release is found until it is installed. One click starts the update; a failed one opens
/// Settings, which says why.
struct UpdateButton: View {
    let updater: Updater
    /// Too little room beside the camera for a word: a symbol, or the bare percentage.
    var compact = false
    var openSettings: () -> Void

    /// The word on the button; nil hides it.
    static func title(for phase: Updater.Phase, offered: Bool) -> String? {
        switch phase {
        case .downloading(let fraction): "\(Int(fraction * 100))%"
        case .waiting: "Ready"
        case .restarting: "Restarting"
        case .failed: offered ? "Update failed" : nil
        case .idle, .checking, .upToDate, .needsMacOS, .available: offered ? "Update" : nil
        }
    }

    private var isFailed: Bool { if case .failed = updater.phase { true } else { false } }

    private var hint: String {
        switch updater.phase {
        case .waiting(let reason), .failed(let reason): reason
        default: updater.release.map { "Update to Overhead \($0.version.text)" } ?? ""
        }
    }

    var body: some View {
        if let title = Self.title(for: updater.phase, offered: updater.release != nil) {
            Button {
                if isFailed { openSettings() } else { Task { await updater.install() } }
            } label: {
                Group {
                    if compact, !updater.isInstalling {
                        Image(systemName: isFailed ? "exclamationmark" : "arrow.down").frame(width: 22)
                    } else {
                        Text(title).monospacedDigit().padding(.horizontal, compact ? 5 : 10)
                    }
                }
                .font(.system(size: 12, weight: .semibold))
                .lineLimit(1)
                .fixedSize()
                .foregroundStyle(updater.isInstalling || isFailed ? AnyShapeStyle(.secondary) : AnyShapeStyle(.white))
                .frame(height: 22)
                .background(Capsule().fill(updater.isInstalling || isFailed ? AnyShapeStyle(.fill.quaternary) : AnyShapeStyle(Color.accentColor)))
                .frame(minWidth: 24, minHeight: 24)
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .disabled(updater.isInstalling)
            .help(hint)
            .accessibilityLabel(title)
            .accessibilityHint(hint)
        }
    }
}

/// Settings > General > Updates: the version, one button that checks or updates, what's new and
/// the daily check's switch.
struct UpdatesSection: View {
    @Bindable var updater: Updater
    /// The version with its build number.
    let version: String

    var body: some View {
        Section("Updates") {
            HStack(spacing: 10) {
                RowLabel("Version \(version)", detail: status)
                Spacer()
                action
            }
            if let release = updater.release, !release.notes.isEmpty {
                RowLabel("New in \(release.version.text)", detail: release.notes)
                    .textSelection(.enabled)
            }
            Toggle(isOn: $updater.checksDaily) {
                RowLabel("Check for updates every day",
                         detail: "Reads the newest version number from GitHub. Nothing is installed without your click.")
            }
            .toggleStyle(.switch)
        }
    }

    private var status: String? {
        switch updater.phase {
        case .idle: nil
        case .checking: "Checking\u{2026}"
        case .upToDate: "Overhead is up to date."
        case .needsMacOS(let version): "A newer version needs macOS \(version) or later."
        case .available:
            updater.canInstall ? "Overhead \(updater.release?.version.text ?? "") is available."
                : "A newer version is available, but this copy cannot replace itself. Download it once by hand."
        case .downloading: "Downloading\u{2026}"
        case .waiting(let reason): reason
        case .restarting: "Restarting\u{2026}"
        case .failed(let reason): reason
        }
    }

    @ViewBuilder
    private var action: some View {
        switch updater.phase {
        case .checking, .restarting:
            ProgressView().controlSize(.small)
        case .downloading(let fraction):
            ProgressView(value: fraction).frame(width: 120)
        case .waiting:
            EmptyView()
        case .failed:
            Button("Release Page") { updater.openReleasePage() }
            Button("Try Again") { Task { if updater.release == nil { await updater.check() } else { await updater.install() } } }
        case .available:
            Button(updater.canInstall ? "Update to \(updater.release?.version.text ?? "")" : "Release Page") {
                Task { await updater.install() }
            }
            .buttonStyle(.borderedProminent)
        case .idle, .upToDate, .needsMacOS:
            Button("Check for Updates") { Task { await updater.check() } }
        }
    }
}

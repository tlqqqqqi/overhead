import AppKit
import SwiftUI

/// Agents' page in Settings: Connect / Disconnect per harness, and where Codex is, for its
/// usage reading (found in the usual places unless a file is chosen here).
struct AgentsSettingsView: View {
    let module: AgentsModule
    @State private var harnesses: HarnessConnectorStore

    init(module: AgentsModule, harnesses: HarnessConnectorStore? = nil) {
        self.module = module
        _harnesses = State(initialValue: harnesses ?? HarnessConnectorStore())
    }

    var body: some View {
        Section {
            ForEach(harnesses.rows) { row in
                HarnessRowView(row: row, disconnect: { harnesses.disconnect(row.id) }) {
                    if row.isConnected, !row.isOutdated { harnesses.disconnect(row.id) } else { harnesses.requestConnect(row.id) }
                }
            }
        } header: {
            Text("Agents")
        } footer: {
            Text("Connect adds Overhead's hooks to the agent's own settings, after a preview. A backup is kept, and Disconnect takes out only what Overhead added.")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
        }
        .onAppear { harnesses.refresh() }
        .sheet(item: $harnesses.preview) { plan in
            HarnessPreviewSheet(plan: plan, confirm: { harnesses.confirmPreview() }, cancel: { harnesses.cancelPreview() })
        }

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

/// Mark, name, status and the lines under it, then the button.
struct HarnessRowView: View {
    let row: HarnessRow
    let disconnect: () -> Void
    let action: () -> Void

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            HarnessMark(id: row.id, dimmed: !row.isFound && !row.isConnected && !row.isOutdated)
            VStack(alignment: .leading, spacing: 1) {
                Text(row.name)
                Text(row.status)
                    .font(.system(size: 11))
                    .foregroundStyle(row.isOutdated ? AnyShapeStyle(.orange) : row.isConnected ? AnyShapeStyle(.green) : AnyShapeStyle(.secondary))
                if row.notTested {
                    Text("Not tested").font(.system(size: 11)).foregroundStyle(.secondary)
                }
                if let hint = row.hint {
                    Text(hint).font(.system(size: 11)).foregroundStyle(.secondary)
                }
                if let message = row.message {
                    Text(message).font(.system(size: 11)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer()
            if row.isOutdated { Button("Disconnect", action: disconnect) }
            Button(row.actionTitle, action: action)
                .disabled(!row.canAct)
        }
        .accessibilityElement(children: .combine)
    }
}

/// The agent's logo when its kind is known to this build; a neutral symbol otherwise.
struct HarnessMark: View {
    let id: String
    var dimmed = false

    var body: some View {
        if let kind = AgentKind(rawValue: id) {
            AgentLogoView(agent: kind, size: 18, dimmed: dimmed)
        } else {
            Image(systemName: "terminal")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .frame(width: 18, height: 18)
                .opacity(dimmed ? 0.4 : 1)
                .accessibilityHidden(true)
        }
    }
}

/// What Connect will write, file by file, before anything is written.
struct HarnessPreviewSheet: View {
    let plan: HarnessPlan
    let confirm: () -> Void
    let cancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Connect \(plan.name)").font(.headline)
            Text("Overhead will write these files. Each changed file is backed up first.")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(plan.visibleChanges) { change in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(Self.tilde(change.path.path))
                                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                                .textSelection(.enabled)
                            Text(change.summary).font(.system(size: 11)).foregroundStyle(.secondary)
                            let diff = change.diff
                            if !diff.isEmpty {
                                VStack(alignment: .leading, spacing: 0) {
                                    ForEach(Array(diff.enumerated()), id: \.offset) { _, line in
                                        Self.line(line)
                                    }
                                }
                                .padding(8)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(RoundedRectangle(cornerRadius: 6).fill(.quaternary.opacity(0.5)))
                            }
                        }
                    }
                    ForEach(plan.userEdited, id: \.self) { note in
                        Text(note).font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel, action: cancel).keyboardShortcut(.cancelAction)
                Button("Connect", action: confirm).keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 620, height: 520)
    }

    private static func line(_ line: HarnessDiffLine) -> some View {
        let (sign, color): (String, Color) = switch line.kind {
        case .added: ("+ ", .green)
        case .removed: ("- ", .red)
        case .same: ("  ", .secondary)
        case .gap: ("", .secondary)
        }
        return Text(sign + line.text)
            .font(.system(size: 11, design: .monospaced))
            .foregroundStyle(color)
            .lineLimit(1)
            .truncationMode(.tail)
            .textSelection(.enabled)
    }

    private static func tilde(_ path: String) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
    }
}

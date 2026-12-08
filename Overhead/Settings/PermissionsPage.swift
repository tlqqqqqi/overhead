import AppKit
import SwiftUI

/// Permissions: every permission the code asks for, grouped, each with its status, what it is
/// for, how to fix it and an Open button to its System Settings pane. Checks are passive and run
/// when the page appears and when Overhead becomes active again (back from System Settings).
struct PermissionsPage: View {
    let model: PermissionsModel
    /// Off in render tests, which fill the rows themselves.
    var refreshesOnAppear = true

    var body: some View {
        SettingsPageForm(title: "Permissions") {
            ForEach(PermissionInfo.Group.allCases, id: \.self) { group in
                Section(group.rawValue) {
                    ForEach(model.rows.filter { $0.info.group == group }) { row in
                        PermissionRowView(row: row,
                                          open: { model.open(row.id) },
                                          retry: { Task { await model.retry(row.id) } })
                    }
                }
            }
            Section {
                Text("Opening this page never asks for access. \u{201C}Last seen\u{201D} comes from the last time a feature needed it; \u{201C}Unknown\u{201D} means no feature has needed it yet.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
        }
        .task {
            guard refreshesOnAppear else { return }
            await model.refresh()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            guard refreshesOnAppear else { return }
            Task { await model.refresh() }
        }
    }
}

/// One permission: title, purpose and fix on the left; status, then Retry or Open on the right.
struct PermissionRowView: View {
    let row: PermissionsModel.Row
    let open: () -> Void
    let retry: () -> Void

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(row.info.title)
                Text(row.info.purpose)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                if showsFix {
                    Text(row.info.fix)
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                }
            }
            Spacer(minLength: 8)
            TimelineView(.periodic(from: .now, by: 60)) { context in
                PermissionStatusLabel(state: row.state, now: context.date)
            }
            if row.state?.canRetry == true {
                Button("Retry", action: retry)
            }
            if row.info.pane != nil {
                Button("Open\u{2026}", action: open)
                    .help("Opens System Settings at \(row.info.title)")
            }
        }
        .accessibilityElement(children: .contain)
    }

    /// How to fix it shows whenever the permission is not plainly allowed.
    private var showsFix: Bool {
        switch row.state {
        case .granted?, .off?, nil: false
        case .lastSeen(let allowed, _)?: !allowed
        default: true
        }
    }
}

/// A coloured dot and the state's words; "Checking" before the first answer.
struct PermissionStatusLabel: View {
    let state: PermissionState?
    let now: Date

    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 8, height: 8).accessibilityHidden(true)
            Text(state?.label(now: now) ?? "Checking\u{2026}")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .fixedSize()
        }
    }

    private var color: Color {
        switch state?.tone {
        case .good?: Color(red: 0x30 / 255, green: 0xD1 / 255, blue: 0x58 / 255)
        case .bad?: Color(red: 0xFF / 255, green: 0x45 / 255, blue: 0x3A / 255)
        case .attention?: Color(red: 0xFF / 255, green: 0x9F / 255, blue: 0x0A / 255)
        case .neutral?, nil: Color(white: 0.45)
        }
    }
}

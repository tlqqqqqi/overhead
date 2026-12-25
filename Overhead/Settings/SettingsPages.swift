import AppKit
import SwiftUI

// MARK: General

/// General: the icon-backdrop header (General only), launch at login, the motion preset with
/// its preview, About and Quit.
struct GeneralPage: View {
    @Bindable var model: SettingsModel

    var body: some View {
        VStack(spacing: 0) {
            GeneralHeader()
            Form {
                Section("Startup") { LaunchAtLoginRow(launchAtLogin: model.launchAtLogin) }
                Section("Motion") {
                    HStack {
                        RowLabel("Animation style", detail: "How the notch springs open and resizes.")
                        Spacer()
                        Picker("Animation style", selection: Binding(
                            get: { model.motion.id },
                            set: { id in MotionPreset.preset(id: id).map { model.motion = $0 } }
                        )) {
                            ForEach(MotionPreset.all, id: \.id) { Text($0.name).tag($0.id) }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .fixedSize()
                    }
                    MotionPreview(preset: model.motion)
                }
                if let updater = model.updater { UpdatesSection(updater: updater, version: GeneralHeader.version) }
                Section("Overhead") {
                    if model.updater == nil { LabeledContent("Version", value: GeneralHeader.version) }
                    HStack {
                        RowLabel("Quit Overhead", detail: "The notch goes back to normal until you open Overhead again.")
                        Spacer()
                        Button("Quit") { NSApplication.shared.terminate(nil) }
                    }
                }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
        }
    }
}

/// The icon's violet and orange glow behind the app icon and name, fading into the page.
private struct GeneralHeader: View {
    static var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "1.0"
        let build = info?["CFBundleVersion"] as? String
        return build.map { "\(short) (\($0))" } ?? short
    }

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            Image("SettingsBackdrop")
                .resizable()
                .aspectRatio(contentMode: .fill)
                .frame(maxWidth: .infinity, maxHeight: 132)
                .clipped()
                .overlay {
                    LinearGradient(stops: [.init(color: SettingsLook.page.opacity(0), location: 0.35),
                                           .init(color: SettingsLook.page, location: 1)],
                                   startPoint: .top, endPoint: .bottom)
                }
                .accessibilityHidden(true)
            HStack(alignment: .bottom, spacing: 14) {
                Image(nsImage: NSApplication.shared.applicationIconImage ?? NSImage())
                    .resizable()
                    .frame(width: 64, height: 64)
                    .shadow(color: .black.opacity(0.5), radius: 7, y: 6)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Overhead").font(.system(size: 22, weight: .bold))
                    Text("Version \(Self.version) \u{00B7} Your notch, made useful")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 28)
            .padding(.bottom, 14)
        }
        .frame(height: 132)
    }
}

/// Launch at login (moved from the menu bar item), with the approval and error states.
private struct LaunchAtLoginRow: View {
    let launchAtLogin: LaunchAtLogin

    var body: some View {
        Toggle(isOn: Binding(get: { launchAtLogin.isOn }, set: { launchAtLogin.setEnabled($0) })) {
            RowLabel("Open at login", detail: detail)
        }
        .toggleStyle(.switch)
        .disabled(launchAtLogin.state == .unavailable)
        .onAppear { launchAtLogin.refresh() }
        if launchAtLogin.state == .needsApproval {
            HStack {
                RowLabel("Waiting for your OK", detail: "Allow Overhead in System Settings, Login Items.")
                Spacer()
                Button("Open Login Items\u{2026}") { launchAtLogin.openLoginItemsSettings() }
            }
        }
        if let error = launchAtLogin.lastError {
            Text("Could not change it: \(error.localizedDescription)")
                .font(.callout)
                .foregroundStyle(.red)
        }
    }

    private var detail: String {
        launchAtLogin.state == .unavailable
            ? "Unavailable for this copy of the app. Move Overhead to Applications."
            : "Overhead starts quietly with your Mac. Launch it again from Spotlight to reach Settings."
    }
}

/// A row's title with an optional line of detail under it.
struct RowLabel: View {
    let title: String
    let detail: String?

    init(_ title: String, detail: String? = nil) {
        self.title = title
        self.detail = detail
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title)
            if let detail {
                Text(detail).font(.system(size: 11)).foregroundStyle(.secondary)
            }
        }
    }
}

/// A small gray capsule tag ("Peeks", a widget's module).
struct TagLabel: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.system(size: 10))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(Capsule().fill(.white.opacity(0.08)))
    }
}

/// The drag handle a reorderable row shows.
private struct Handle: View {
    var hidden = false
    var body: some View {
        Image(systemName: "line.3.horizontal")
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.tertiary)
            .opacity(hidden ? 0 : 1)
            .accessibilityHidden(true)
    }
}

/// Move Earlier / Move Later, for VoiceOver (actions) and the keyboard or pointer (context menu).
private struct MoveActions: ViewModifier {
    let canEarlier: Bool
    let canLater: Bool
    let earlier: () -> Void
    let later: () -> Void

    func body(content: Content) -> some View {
        content
            .accessibilityActions {
                if canEarlier { Button("Move Earlier", action: earlier) }
                if canLater { Button("Move Later", action: later) }
            }
            .contextMenu {
                Button("Move Earlier", action: earlier).disabled(!canEarlier)
                Button("Move Later", action: later).disabled(!canLater)
            }
    }
}

// MARK: Home & Tabs

/// Home & Tabs: the pill's tabs and Home's widgets, each reorderable with a checkbox.
struct HomeTabsPage: View {
    let model: SettingsModel

    var body: some View {
        SettingsPageForm(title: "Home & Tabs") {
            Section {
                ForEach(model.tabs.rows) { row in
                    HStack(spacing: 8) {
                        Handle(hidden: row.isPinned)
                        Toggle(isOn: Binding(get: { row.isShown }, set: { model.tabs.setShown(row.id, $0) })) {
                            Label(row.title, systemImage: row.symbol)
                                .foregroundStyle(row.isShown ? .primary : .secondary)
                        }
                        .toggleStyle(.checkbox)
                        .disabled(row.isPinned)
                        Spacer()
                        if row.isPinned { Text("Always first").font(.system(size: 11)).foregroundStyle(.secondary) }
                    }
                    .moveDisabled(row.isPinned)
                    .modifier(MoveActions(
                        canEarlier: model.tabs.canMoveEarlier(row.id), canLater: model.tabs.canMoveLater(row.id),
                        earlier: { model.tabs.moveEarlier(row.id) }, later: { model.tabs.moveLater(row.id) }
                    ))
                }
                .onMove { model.tabs.move(fromOffsets: $0, toOffset: $1) }
            } header: {
                Text("Tabs in the pill, in order")
            } footer: {
                Text("Tip: long-press the pill in the open notch to rearrange tabs right there.")
                    .font(.system(size: 11)).foregroundStyle(.tertiary)
            }
            Section {
                ForEach(model.home.rows) { row in
                    HStack(spacing: 8) {
                        Handle(hidden: !row.isShown)
                        Toggle(isOn: Binding(get: { row.isShown }, set: { model.home.setShown(row.id, $0) })) {
                            Text(row.title).foregroundStyle(row.isShown ? .primary : .secondary)
                        }
                        .toggleStyle(.checkbox)
                        Spacer()
                        if row.noRoom { Text("No room").font(.system(size: 11)).foregroundStyle(.secondary) }
                        TagLabel(row.owner)
                    }
                    .moveDisabled(!row.isShown)
                    .modifier(MoveActions(
                        canEarlier: model.home.canMoveEarlier(row.id), canLater: model.home.canMoveLater(row.id),
                        earlier: { model.home.moveEarlier(row.id) }, later: { model.home.moveLater(row.id) }
                    ))
                }
                .onMove { model.home.move(fromOffsets: $0, toOffset: $1) }
            } header: {
                Text("Home widgets, left to right")
            } footer: {
                Text("Widgets that do not fit the panel's width wait at the end.")
                    .font(.system(size: 11)).foregroundStyle(.tertiary)
            }
        }
    }
}

// MARK: Notch & Notices

/// Notch & Notices: who gets the shoulders first, then every module's notices with a switch
/// and a small looping demo.
struct NoticesPage: View {
    @Bindable var model: SettingsModel

    var body: some View {
        ScrollViewReader { proxy in
            SettingsPageForm(title: "Notch & Notices") {
                Section {
                    ForEach(model.priorities.rows, id: \.self) { kind in
                        HStack(spacing: 8) {
                            Handle()
                            Text(PriorityEditor.title(kind))
                            Spacer()
                            if PriorityEditor.peeks(kind) { TagLabel("Peeks") }
                        }
                        .modifier(MoveActions(
                            canEarlier: model.priorities.canMoveEarlier(kind), canLater: model.priorities.canMoveLater(kind),
                            earlier: { model.priorities.moveEarlier(kind) }, later: { model.priorities.moveLater(kind) }
                        ))
                    }
                    .onMove { model.priorities.move(fromOffsets: $0, toOffset: $1) }
                    HStack {
                        Spacer()
                        Button("Reset to Default") { model.priorities.reset() }
                            .disabled(model.priorities.isDefault)
                    }
                } header: {
                    Text("Who gets the shoulders first")
                }
                Section {
                    HStack {
                        RowLabel("Over a full-screen video", detail: "Live activity hides. Hover the notch to open the panel.")
                        Spacer()
                        Picker("Over a full-screen video", selection: $model.videoNotices) {
                            ForEach(VideoNotices.allCases, id: \.self) { Text($0.title).tag($0) }
                        }
                        .labelsHidden()
                        .fixedSize()
                    }
                }
                ForEach(model.notices.groups) { group in
                    Section {
                        ForEach(group.notices) { notice in
                            NoticeRow(model: model, notice: notice, module: group.module)
                        }
                    } header: {
                        Text(group.module.name)
                    }
                    .id(group.id)
                }
            }
            .onChange(of: model.noticeTarget, initial: true) { _, target in
                guard let target else { return }
                // After the page lays out.
                Task { @MainActor in
                    withAnimation { proxy.scrollTo(target, anchor: .top) }
                    model.noticeTarget = nil
                }
            }
        }
    }
}

private struct NoticeRow: View {
    let model: SettingsModel
    let notice: Notice
    let module: SettingsModule

    var body: some View {
        let isOn = model.notices.isOn(notice)
        HStack(spacing: 10) {
            RowLabel(model.notices.title(of: notice, in: module), detail: Self.detail(notice.id))
            Spacer(minLength: 8)
            NoticeDemoView(demo: NoticeDemo.demo(for: notice, moduleID: module.id), isOn: isOn, motion: model.motion)
            Toggle(model.notices.title(of: notice, in: module),
                   isOn: Binding(get: { isOn }, set: { model.notices.set(notice, on: $0) }))
                .toggleStyle(.switch)
                .labelsHidden()
        }
    }

    static func detail(_ id: String) -> String? {
        switch id {
        case "agents.approval": "Off: Claude Code and Codex ask in their own window."
        case "focus.changed": "Off by default."
        default: nil
        }
    }
}

// MARK: Modules

/// A module's page: whether it is in use, its own small values, and a link to its notices.
struct ModulePage: View {
    let model: SettingsModel
    let module: SettingsModule

    var body: some View {
        let inUse = model.isInUse(module.id)
        SettingsPageForm(title: module.name) {
            Section {
                HStack {
                    SymbolTile(symbol: module.symbol, hue: module.hue, size: 28)
                    RowLabel(inUse ? "In use" : "Not in use", detail: inUse
                             ? "Its tab, a Home widget or one of its notices is on."
                             : "No tab, no Home widget and every notice is off. It does no work in the background.")
                    Spacer()
                    HStack(spacing: 6) {
                        Circle().fill(inUse ? Color.green : Color.secondary.opacity(0.5)).frame(width: 8, height: 8)
                        Text(inUse ? "Active" : "Idle").font(.system(size: 12)).foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            if let content = module.content {
                content
            } else {
                Section {
                    Text("Nothing to set here yet.")
                        .foregroundStyle(.secondary)
                }
            }
            Section {
                Button("Manage \(module.name) notices\u{2026}") { model.manageNotices(of: module.id) }
                    .buttonStyle(.plain)
                    .foregroundStyle(SettingsLook.violet)
                    .disabled(module.notices.isEmpty)
            }
        }
    }
}

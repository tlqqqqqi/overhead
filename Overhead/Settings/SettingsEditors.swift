import Observation
import SwiftUI

/// The pages of the Settings window, in the sidebar's order.
enum SettingsPage: Hashable {
    case general
    case homeTabs
    case notices
    case permissions
    case shortcuts
    case module(String)
}

/// The Settings window's state: which page shows, where Notch & Notices scrolls to, and the
/// editors. Every value lives in `SettingsStore`; the editors only read and write it.
@MainActor
@Observable
final class SettingsModel {
    let store: SettingsStore
    let launchAtLogin: LaunchAtLogin
    let permissions: PermissionsModel
    @ObservationIgnored let catalogue: SettingsCatalogue
    let tabs: TabsEditor
    let home: HomeEditor
    let notices: NoticesEditor
    let priorities: PriorityEditor
    /// The global shortcuts; nil where the shell has none (tests).
    @ObservationIgnored let shortcuts: GlobalShortcuts?
    /// Nil where there is no updater (tests).
    let updater: Updater?

    var page: SettingsPage = .general
    /// A module whose notices Notch & Notices scrolls to ("Manage Timer notices..."), once.
    var noticeTarget: String?

    init(store: SettingsStore, catalogue: SettingsCatalogue, launchAtLogin: LaunchAtLogin,
         permissions: PermissionsModel? = nil, shortcuts: GlobalShortcuts? = nil, updater: Updater? = nil) {
        self.store = store
        self.catalogue = catalogue
        self.launchAtLogin = launchAtLogin
        self.shortcuts = shortcuts
        self.updater = updater
        self.permissions = permissions ?? .live()
        tabs = TabsEditor(store: store, catalogue: catalogue)
        home = HomeEditor(store: store, catalogue: catalogue)
        notices = NoticesEditor(store: store, catalogue: catalogue)
        priorities = PriorityEditor(store: store)
    }

    var modules: [SettingsModule] { catalogue.settingsModules }

    /// Reads the store, so a view calling it follows switches, tabs and widgets.
    func isInUse(_ moduleID: String) -> Bool {
        _ = store.document
        return catalogue.isInUse(moduleID: moduleID)
    }

    /// What may still peek over a full-screen video.
    var videoNotices: VideoNotices {
        get { store.videoNotices }
        set { store.setVideoNotices(newValue) }
    }

    var motion: MotionPreset {
        get { store.motion }
        set { store.setMotion(newValue) }
    }

    func manageNotices(of moduleID: String) {
        noticeTarget = moduleID
        page = .notices
    }
}

/// The steps a reorderable list shares: a drag (`onMove`) and Move Earlier / Move Later for the
/// keyboard and VoiceOver.
@MainActor
private func moved<ID: Equatable>(_ ids: [ID], fromOffsets: IndexSet, toOffset: Int) -> [ID] {
    var ids = ids
    ids.move(fromOffsets: fromOffsets, toOffset: toOffset)
    return ids
}

/// The pill's tabs in Settings: Home pinned first, then every module tab in order with a
/// checkbox. A hidden tab keeps its place in the list.
@MainActor
@Observable
final class TabsEditor {
    struct Row: Identifiable, Equatable {
        var id: SectionID
        var title: String
        var symbol: String
        var isShown: Bool
        var isPinned: Bool
    }

    private let store: SettingsStore
    @ObservationIgnored private let catalogue: SettingsCatalogue

    init(store: SettingsStore, catalogue: SettingsCatalogue) {
        self.store = store
        self.catalogue = catalogue
    }

    var rows: [Row] {
        let modules = catalogue.settingsModules.filter { $0.tab != nil }
        let known = modules.compactMap(\.tab?.rawValue)
        let ordered = SettingsStore.order(store.document.tabOrder, known: known)
        let hidden = Set(store.document.hiddenTabs)
        let home = Row(id: .home, title: "Home", symbol: "square.grid.2x2", isShown: true, isPinned: true)
        return [home] + ordered.compactMap { raw in
            guard let module = modules.first(where: { $0.tab?.rawValue == raw }) else { return nil }
            return Row(id: SectionID(raw), title: module.name, symbol: module.symbol,
                       isShown: !hidden.contains(raw), isPinned: false)
        }
    }

    func setShown(_ id: SectionID, _ shown: Bool) {
        guard id != .home else { return }
        store.setTab(id, hidden: !shown)
    }

    /// A drag in the list; Home neither moves nor gives up first place.
    func move(fromOffsets: IndexSet, toOffset: Int) {
        let source = fromOffsets.filteredIndexSet { $0 != 0 }
        guard !source.isEmpty else { return }
        let ids = moved(rows.map(\.id), fromOffsets: source, toOffset: max(toOffset, 1))
        store.setTabOrder(ids.filter { $0 != .home })
    }

    func canMoveEarlier(_ id: SectionID) -> Bool {
        guard let index = rows.firstIndex(where: { $0.id == id }) else { return false }
        return index > 1
    }

    func canMoveLater(_ id: SectionID) -> Bool {
        let rows = rows
        guard let index = rows.firstIndex(where: { $0.id == id }), index > 0 else { return false }
        return index < rows.count - 1
    }

    func moveEarlier(_ id: SectionID) {
        guard canMoveEarlier(id), let index = rows.firstIndex(where: { $0.id == id }) else { return }
        move(fromOffsets: IndexSet(integer: index), toOffset: index - 1)
    }

    func moveLater(_ id: SectionID) {
        guard canMoveLater(id), let index = rows.firstIndex(where: { $0.id == id }) else { return }
        move(fromOffsets: IndexSet(integer: index), toOffset: index + 2)
    }
}

/// Home's widgets in Settings: the shown ones left to right, then the hidden ones. Only shown
/// widgets reorder; ticking one brings it back at the end.
@MainActor
@Observable
final class HomeEditor {
    struct Row: Identifiable, Equatable {
        var id: String
        var title: String
        /// The owning module's name.
        var owner: String
        var isShown: Bool
        /// Shown but past Home's width, so it waits at the end of the panel's row.
        var noRoom = false
    }

    private let store: SettingsStore
    @ObservationIgnored private let catalogue: SettingsCatalogue

    init(store: SettingsStore, catalogue: SettingsCatalogue) {
        self.store = store
        self.catalogue = catalogue
    }

    var rows: [Row] {
        let home = store.home()
        let info = store.homeCatalogue
        func row(_ id: String, shown: Bool) -> Row? {
            guard let widget = info.first(where: { $0.id == id }) else { return nil }
            return Row(id: id, title: widget.title, owner: ModuleAppearance.of(widget.owner).name, isShown: shown)
        }
        // The panel's own rule on the widths known; a widget without one is never tagged.
        let offers = home.shown.compactMap { id in info.first { $0.id == id }?.width.map { (id: id, width: $0) } }
        let fits = Set(HomeLayout.place(offers: offers, order: home.shown, maxWidth: HomeLayout.maxWidth).ids)
        let noRoom = Set(offers.map(\.id)).subtracting(fits)
        let shown = home.shown.compactMap { id in
            row(id, shown: true).map { row in
                var row = row
                row.noRoom = noRoom.contains(id)
                return row
            }
        }
        return shown + home.hidden.compactMap { row($0, shown: false) }
    }

    private var shownCount: Int { rows.filter(\.isShown).count }

    func setShown(_ id: String, _ shown: Bool) {
        store.setWidget(id, hidden: !shown)
    }

    /// A drag among the shown widgets; a hidden row stays below them.
    func move(fromOffsets: IndexSet, toOffset: Int) {
        let shown = rows.filter(\.isShown).map(\.id)
        let source = fromOffsets.filteredIndexSet { $0 < shown.count }
        guard !source.isEmpty else { return }
        store.setHomeOrder(moved(shown, fromOffsets: source, toOffset: min(toOffset, shown.count)))
    }

    func canMoveEarlier(_ id: String) -> Bool {
        guard let index = rows.firstIndex(where: { $0.id == id && $0.isShown }) else { return false }
        return index > 0
    }

    func canMoveLater(_ id: String) -> Bool {
        guard let index = rows.firstIndex(where: { $0.id == id && $0.isShown }) else { return false }
        return index < shownCount - 1
    }

    func moveEarlier(_ id: String) {
        guard canMoveEarlier(id), let index = rows.firstIndex(where: { $0.id == id }) else { return }
        move(fromOffsets: IndexSet(integer: index), toOffset: index - 1)
    }

    func moveLater(_ id: String) {
        guard canMoveLater(id), let index = rows.firstIndex(where: { $0.id == id }) else { return }
        move(fromOffsets: IndexSet(integer: index), toOffset: index + 2)
    }
}

/// Notch & Notices: each module's notices with their switches.
@MainActor
@Observable
final class NoticesEditor {
    struct Group: Identifiable {
        var module: SettingsModule
        var notices: [Notice]
        var id: String { module.id }
    }

    private let store: SettingsStore
    @ObservationIgnored private let catalogue: SettingsCatalogue

    init(store: SettingsStore, catalogue: SettingsCatalogue) {
        self.store = store
        self.catalogue = catalogue
    }

    var groups: [Group] {
        catalogue.settingsModules.filter { !$0.notices.isEmpty }.map { Group(module: $0, notices: $0.notices) }
    }

    func isOn(_ notice: Notice) -> Bool { store.isOn(notice) }

    func set(_ notice: Notice, on: Bool) { store.setNotice(notice.id, on: on) }

    /// A catch-all notice is named after its module until the module declares its own.
    func title(of notice: Notice, in module: SettingsModule) -> String {
        notice.id == Notice.catchAll(for: module.id).id ? "\(module.name) notices" : notice.title
    }
}

/// Who gets the shoulders first: the live features' ranking, reorderable, with a reset.
@MainActor
@Observable
final class PriorityEditor {
    private let store: SettingsStore

    init(store: SettingsStore) { self.store = store }

    var rows: [FeatureKind] { store.priorityOrder }

    var isDefault: Bool { rows == FeatureKind.defaultOrder }

    func move(fromOffsets: IndexSet, toOffset: Int) {
        store.setPriorityOrder(moved(rows, fromOffsets: fromOffsets, toOffset: toOffset))
    }

    func canMoveEarlier(_ kind: FeatureKind) -> Bool { (rows.firstIndex(of: kind) ?? 0) > 0 }
    func canMoveLater(_ kind: FeatureKind) -> Bool { (rows.firstIndex(of: kind) ?? rows.count) < rows.count - 1 }

    func moveEarlier(_ kind: FeatureKind) {
        guard canMoveEarlier(kind), let index = rows.firstIndex(of: kind) else { return }
        move(fromOffsets: IndexSet(integer: index), toOffset: index - 1)
    }

    func moveLater(_ kind: FeatureKind) {
        guard canMoveLater(kind), let index = rows.firstIndex(of: kind) else { return }
        move(fromOffsets: IndexSet(integer: index), toOffset: index + 2)
    }

    func reset() { store.resetPriorityOrder() }

    static func title(_ kind: FeatureKind) -> String {
        switch kind {
        case .agentApproval: "Agent needs approval"
        case .meetingSoon: "Meeting soon"
        case .systemAlert: "CPU or memory alert"
        case .timer: "Timer"
        case .nowPlaying: "Now playing"
        case .agentWorking: "Agent working"
        case .agentFinished: "Agent finished"
        case .download: "Downloads"
        case .conversion: "Conversions"
        }
    }

    /// Urgent kinds announce themselves with a peek when they appear (tiers stay fixed).
    static func peeks(_ kind: FeatureKind) -> Bool { kind.isUrgent }
}

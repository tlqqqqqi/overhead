import Foundation
import Observation

/// Where the settings document is kept: UserDefaults in the app, memory in tests.
protocol SettingsBackend: AnyObject {
    func data(forKey key: String) -> Data?
    func object(forKey key: String) -> Any?
    func set(_ value: Any?, forKey key: String)
}

extension UserDefaults: SettingsBackend {}

/// A backend that forgets everything at the end of the process (tests, hosted test runs).
final class InMemorySettingsBackend: SettingsBackend {
    private var values: [String: Any] = [:]
    func data(forKey key: String) -> Data? { values[key] as? Data }
    func object(forKey key: String) -> Any? { values[key] }
    func set(_ value: Any?, forKey key: String) { values[key] = value }
}

/// A Home widget Settings can list: who owns it, and whether it shows while untouched.
struct HomeWidgetInfo: Equatable {
    var id: String
    /// The module id.
    var owner: String
    var title: String
    var defaultIncluded: Bool
    /// The widget's natural width (`ModuleWidget.width`), for Settings' "No room" tag; nil when
    /// not known.
    var width: CGFloat? = nil
}

/// What shows, in order, and what is hidden, in its list's order.
struct ShownAndHidden<ID: Equatable>: Equatable {
    var shown: [ID]
    var hidden: [ID]
}

/// Ends an observation of the store.
@MainActor
final class SettingsObservation {
    private var onCancel: (() -> Void)?
    init(_ onCancel: @escaping () -> Void) { self.onCancel = onCancel }
    func cancel() {
        onCancel?()
        onCancel = nil
    }
}

/// Settings, kept as one versioned document (`SettingsDocument`). Built once at launch before
/// any module attaches, handed to modules through `ModuleContext.settings` and to the shell.
/// Imperative readers subscribe with `observe`; SwiftUI views read it through Observation.
///
/// A document this version cannot read, or one written by a newer version, is copied to
/// `backupKey` before anything writes.
@MainActor
@Observable
final class SettingsStore {
    static let key = "app.settings.v1"
    static let backupKey = "app.settings.v1.backup"

    private(set) var document: SettingsDocument
    /// Every Home widget the modules offer; set by the host. Home's order and hidden list are
    /// read against it.
    var homeCatalogue: [HomeWidgetInfo] = []

    @ObservationIgnored private let backend: SettingsBackend
    @ObservationIgnored private var observers: [UInt64: (SettingsStore) -> Void] = [:]
    @ObservationIgnored private var nextObserver: UInt64 = 0

    init(backend: SettingsBackend) {
        self.backend = backend
        guard let data = backend.data(forKey: Self.key) else {
            document = SettingsDocument()
            return
        }
        if let decoded = try? JSONDecoder().decode(SettingsDocument.self, from: data) {
            document = decoded
            if decoded.version > SettingsDocument.currentVersion {
                backend.set(data, forKey: Self.backupKey)
            }
        } else {
            backend.set(data, forKey: Self.backupKey)
            document = SettingsDocument()
        }
    }

    /// Calls `handler` after each change that altered the document, until cancelled.
    func observe(_ handler: @escaping (SettingsStore) -> Void) -> SettingsObservation {
        nextObserver += 1
        let id = nextObserver
        observers[id] = handler
        return SettingsObservation { [weak self] in self?.observers[id] = nil }
    }

    private func update(_ change: (inout SettingsDocument) -> Void) {
        var new = document
        change(&new)
        guard new != document else { return }
        // A newer version's document keeps its version number: it stays readable there.
        new.version = max(new.version, SettingsDocument.currentVersion)
        document = new
        if let data = try? JSONEncoder().encode(new) {
            backend.set(data, forKey: Self.key)
        }
        for handler in observers.values { handler(self) }
    }

    // MARK: Tabs

    /// The pill's tabs: Home first, always shown; then the configured order, with tabs it does
    /// not name appended in the modules' order.
    func tabs(available: [SectionID]) -> ShownAndHidden<SectionID> {
        let modules = available.filter { $0 != .home }
        let ordered = Self.order(document.tabOrder, known: modules.map(\.rawValue))
        let hidden = Set(document.hiddenTabs)
        let ids = ordered.map(SectionID.init)
        return ShownAndHidden(
            shown: [.home] + ids.filter { !hidden.contains($0.rawValue) },
            hidden: ids.filter { hidden.contains($0.rawValue) }
        )
    }

    /// A new order of tabs; Home and ids it leaves out keep their place.
    func setTabOrder(_ order: [SectionID]) {
        let ids = order.map(\.rawValue).filter { $0 != SectionID.home.rawValue }
        update { $0.tabOrder = Self.merge(ids, into: $0.tabOrder) }
    }

    func setTab(_ id: SectionID, hidden: Bool) {
        guard id != .home else { return }
        update { document in
            document.hiddenTabs.removeAll { $0 == id.rawValue }
            if hidden { document.hiddenTabs.append(id.rawValue) }
        }
    }

    func isTabHidden(_ id: SectionID) -> Bool {
        id != .home && document.hiddenTabs.contains(id.rawValue)
    }

    // MARK: Home

    /// Home's widgets as configured (before fitting the panel's width): the configured order,
    /// then untouched widgets whose default includes them. Hidden lists the rest in catalogue
    /// order.
    func home() -> ShownAndHidden<String> {
        let known = Set(homeCatalogue.map(\.id))
        let hidden = Set(document.hiddenWidgets)
        let configured = document.homeOrder.filter { known.contains($0) && !hidden.contains($0) }
        let joining = homeCatalogue.filter {
            $0.defaultIncluded && !document.homeOrder.contains($0.id) && !hidden.contains($0.id)
        }.map(\.id)
        let shown = configured + joining
        return ShownAndHidden(shown: shown, hidden: homeCatalogue.map(\.id).filter { !shown.contains($0) })
    }

    /// A new order of Home's shown widgets; hidden and unknown ids keep their place.
    func setHomeOrder(_ order: [String]) {
        let current = home().shown
        update { document in
            if document.homeOrder.isEmpty { document.homeOrder = current }
            document.homeOrder = Self.merge(order.uniqued(), into: document.homeOrder)
        }
    }

    /// Hides a widget, or brings it back where it was (at the end if it never showed).
    func setWidget(_ id: String, hidden: Bool) {
        let current = home().shown
        update { document in
            if document.homeOrder.isEmpty { document.homeOrder = current }
            document.hiddenWidgets.removeAll { $0 == id }
            if hidden {
                document.hiddenWidgets.append(id)
            } else if !document.homeOrder.contains(id) {
                document.homeOrder.append(id)
            }
        }
    }

    /// Edit mode's (x) on a Home widget: hides it, and every configured widget not in `keeping`
    /// (Home's widgets as shown, the removed one left out). Those had no room; hiding them pins
    /// Home to what shows, so the freed width never pulls one in.
    func hideWidget(_ id: String, keeping onHome: [String]) {
        let current = home().shown
        let keep = Set(onHome)
        update { document in
            if document.homeOrder.isEmpty { document.homeOrder = current }
            for other in current where other == id || !keep.contains(other) {
                if !document.hiddenWidgets.contains(other) { document.hiddenWidgets.append(other) }
            }
        }
    }

    /// Brings a widget onto Home at `index` among `shown` (Home's widgets as shown now, in
    /// order): just before the widget now at that index, or right after the last one.
    func insertWidget(_ id: String, at index: Int, among shown: [String]) {
        let current = home().shown
        let others = shown.filter { $0 != id }
        let onHome = Set(others)
        update { document in
            if document.homeOrder.isEmpty { document.homeOrder = current }
            document.hiddenWidgets.removeAll { $0 == id }
            document.homeOrder.removeAll { $0 == id }
            let at: Int
            if index < others.count, let before = document.homeOrder.firstIndex(of: others[max(index, 0)]) {
                at = before
            } else {
                at = document.homeOrder.lastIndex { onHome.contains($0) }.map { $0 + 1 } ?? 0
            }
            document.homeOrder.insert(id, at: at)
        }
    }

    /// Brings a widget onto Home from the panel's + list. It keeps its old place when every
    /// configured widget ahead of it is on Home (`shown`); otherwise it moves to just after the
    /// last of `shown`, ahead of any widget with no room, so it shows.
    func showWidget(_ id: String, after shown: [String]) {
        let current = home().shown
        let known = Set(homeCatalogue.map(\.id))
        let onHome = Set(shown)
        update { document in
            if document.homeOrder.isEmpty { document.homeOrder = current }
            document.hiddenWidgets.removeAll { $0 == id }
            let hidden = Set(document.hiddenWidgets)
            if let index = document.homeOrder.firstIndex(of: id) {
                let ahead = document.homeOrder[..<index].filter { known.contains($0) && !hidden.contains($0) }
                guard ahead.contains(where: { !onHome.contains($0) }) else { return }
                document.homeOrder.remove(at: index)
            }
            let anchor = document.homeOrder.lastIndex { onHome.contains($0) }
            document.homeOrder.insert(id, at: anchor.map { $0 + 1 } ?? 0)
        }
    }

    // MARK: Notices

    func isOn(_ notice: Notice) -> Bool {
        document.noticeOverrides[notice.id] ?? notice.defaultOn
    }

    /// An explicit switch; it holds even where it matches the default.
    func setNotice(_ id: String, on: Bool) {
        update { $0.noticeOverrides[id] = on }
    }

    // MARK: Priorities

    /// The live features' ranking: the configured order, then kinds it does not name in their
    /// default order.
    var priorityOrder: [FeatureKind] {
        let named = document.priorityOrder.compactMap(FeatureKind.init(wireID:))
        return named + FeatureKind.defaultOrder.filter { !named.contains($0) }
    }

    func setPriorityOrder(_ order: [FeatureKind]) {
        update { $0.priorityOrder = Self.merge(order.map(\.wireID).uniqued(), into: $0.priorityOrder) }
    }

    func resetPriorityOrder() {
        update { $0.priorityOrder = [] }
    }

    // MARK: Motion

    var motion: MotionPreset {
        document.motion.flatMap(MotionPreset.preset(id:)) ?? .default
    }

    func setMotion(_ preset: MotionPreset) {
        update { $0.motion = preset.id }
    }

    // MARK: Full-screen video

    private static let videoNoticesKey = "shell.videoNotices"

    /// What may still peek over a full-screen video.
    var videoNotices: VideoNotices {
        string(Self.videoNoticesKey).flatMap(VideoNotices.init) ?? .urgent
    }

    func setVideoNotices(_ choice: VideoNotices) {
        set(Self.videoNoticesKey, .string(choice.rawValue))
    }

    // MARK: Module values

    func value(_ key: String) -> SettingValue? { document.values[key] }

    func bool(_ key: String) -> Bool? {
        if case .bool(let value) = document.values[key] { value } else { nil }
    }

    func string(_ key: String) -> String? {
        if case .string(let value) = document.values[key] { value } else { nil }
    }

    func int(_ key: String) -> Int? {
        if case .int(let value) = document.values[key] { value } else { nil }
    }

    /// Sets a value; nil removes it, so the module's default applies again.
    func set(_ key: String, _ value: SettingValue?) {
        update { $0.values[key] = value }
    }

    /// Moves a legacy UserDefaults Bool into the document once; a stored `false` survives. A
    /// missing legacy key leaves the value unset.
    func migrateBool(legacyKey: String, to key: String) {
        migrate(legacyKey: legacyKey, to: key) { ($0 as? Bool).map(SettingValue.bool) }
    }

    /// Moves a legacy UserDefaults String into the document once.
    func migrateString(legacyKey: String, to key: String) {
        migrate(legacyKey: legacyKey, to: key) { ($0 as? String).map(SettingValue.string) }
    }

    /// Moves a legacy UserDefaults Bool that switched what are now notices into their
    /// overrides, once; a stored `false` survives. A missing legacy key leaves them untouched.
    func migrateBoolToNotices(legacyKey: String, notices: [String]) {
        guard !document.migratedKeys.contains(legacyKey) else { return }
        let value = backend.object(forKey: legacyKey) as? Bool
        update { document in
            document.migratedKeys.append(legacyKey)
            guard let value else { return }
            for id in notices where document.noticeOverrides[id] == nil { document.noticeOverrides[id] = value }
        }
    }

    private func migrate(legacyKey: String, to key: String, _ convert: (Any) -> SettingValue?) {
        guard !document.migratedKeys.contains(legacyKey) else { return }
        let value = backend.object(forKey: legacyKey).flatMap(convert)
        update { document in
            document.migratedKeys.append(legacyKey)
            if let value, document.values[key] == nil { document.values[key] = value }
        }
    }

    // MARK: Order helpers

    /// The known ids in the stored order (unknown and repeated ones skipped), then the known
    /// ids it does not name, in their own order.
    static func order(_ stored: [String], known: [String]) -> [String] {
        let named = stored.uniqued().filter(known.contains)
        return named + known.filter { !named.contains($0) }
    }

    /// Puts `new` into `old`: the places of ids `new` names are filled with `new`'s order,
    /// other ids (hidden or unknown) stay where they were, and the rest of `new` goes last.
    static func merge(_ new: [String], into old: [String]) -> [String] {
        let names = Set(new)
        var queue = new[...]
        var result: [String] = []
        for id in old.uniqued() {
            if names.contains(id) {
                if let next = queue.popFirst() { result.append(next) }
            } else {
                result.append(id)
            }
        }
        result.append(contentsOf: queue)
        return result
    }
}

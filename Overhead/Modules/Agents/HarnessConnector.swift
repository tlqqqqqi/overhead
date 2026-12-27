import Foundation

/// Where a connector reads and writes. Tests pass a temporary home; the app passes the real one.
struct HarnessEnvironment {
    var home: URL
    /// A file shipped in the app by its full name ("overhead-bridge.sh"), or nil if absent.
    var resource: (String) -> URL?
    /// Folders searched for a harness's app bundle.
    var applicationDirs: [URL]
    var now: () -> Date = Date.init
    /// Test hook: runs after each file is written, before it is verified; a throw rolls back.
    var afterWrite: ((URL) throws -> Void)?

    static var live: HarnessEnvironment {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return HarnessEnvironment(
            home: home,
            resource: { name in
                let url = URL(fileURLWithPath: name)
                return Bundle.main.url(forResource: url.deletingPathExtension().lastPathComponent, withExtension: url.pathExtension)
            },
            applicationDirs: [URL(fileURLWithPath: "/Applications"), home.appendingPathComponent("Applications")]
        )
    }

    /// `~/Library/Application Support/Overhead`.
    var support: URL { home.appendingPathComponent("Library/Application Support/Overhead") }

    func url(_ relative: String) -> URL { home.appendingPathComponent(relative).standardizedFileURL }
}

/// One file a hook config gets Overhead's entries in.
struct HarnessHooksTarget {
    enum Style {
        /// `container[event]` is an array; Overhead appends one entry to it.
        case list
        /// `container[name]` is Overhead's own object (Antigravity's named hook group).
        case named
    }

    /// Relative to home.
    let path: String
    /// The file's content when it does not exist yet or is empty.
    let skeleton: HarnessJSONValue
    /// Keys from the root down to the object the entries go in; empty for the root.
    let container: [String]
    let style: Style
    let entries: [(key: String, value: HarnessJSONValue)]

    /// The bridge commands this target writes: how Overhead's entries are recognised.
    var markers: Set<String> {
        Set(entries.flatMap { $0.value.allStrings }.filter { $0.contains(HarnessCatalog.bridgeMarker) })
    }
}

/// A file copied out of the app.
struct HarnessCopyTarget {
    let resource: String
    /// Relative to home.
    let path: String
    let mode: Int
    /// Plugins are Overhead's file in the harness's folder: removed on Disconnect, and never
    /// written over when someone else's file is there. The bridge scripts in Overhead's own
    /// folder are shared by every harness: always refreshed, never removed.
    let isPlugin: Bool
    /// SHA-256 of the plugins earlier releases shipped: Overhead's own, also without a record.
    var formerHashes: Set<String> = []
}

enum HarnessTarget {
    case hooks(HarnessHooksTarget)
    case copy(HarnessCopyTarget)
}

/// A line of a preview.
struct HarnessDiffLine: Equatable {
    enum Kind: Equatable { case same, added, removed, gap }
    let kind: Kind
    let text: String
}

/// One file a plan writes, with its content before and after.
struct HarnessFileChange: Identifiable {
    enum Kind { case config, copy, record }

    let path: URL
    let kind: Kind
    let before: Data?
    /// nil removes the file.
    let after: Data?
    let newMode: Int

    var id: String { path.path }
    var beforeText: String? { before.map { String(decoding: $0, as: UTF8.self) } }
    var afterText: String? { after.map { String(decoding: $0, as: UTF8.self) } }

    /// One line for the preview's file header.
    var summary: String {
        switch (kind, before, after) {
        case (.copy, nil, _): "Copies \(path.lastPathComponent) from Overhead"
        case (.copy, _, nil): "Removes \(path.lastPathComponent)"
        case (.copy, _, _): "Updates \(path.lastPathComponent) from Overhead"
        case (_, nil, _): "Creates the file"
        case (_, _, nil): "Removes the file (Overhead created it)"
        default: "Changes the file; a backup is kept"
        }
    }

    /// A line diff of a config, long unchanged runs folded; empty for copies.
    var diff: [HarnessDiffLine] {
        guard kind == .config else { return [] }
        return HarnessDiff.lines(from: beforeText ?? "", to: afterText ?? "")
    }
}

enum HarnessDiff {
    static func lines(from old: String, to new: String, context: Int = 2) -> [HarnessDiffLine] {
        let a = old.isEmpty ? [] : old.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        let b = new.isEmpty ? [] : new.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var removed = Set<Int>(), inserted = Set<Int>()
        for change in b.difference(from: a) {
            switch change {
            case let .remove(offset, _, _): removed.insert(offset)
            case let .insert(offset, _, _): inserted.insert(offset)
            }
        }
        var all: [HarnessDiffLine] = []
        var i = 0, j = 0
        while i < a.count || j < b.count {
            if i < a.count, removed.contains(i) || j >= b.count {
                all.append(.init(kind: .removed, text: a[i])); i += 1
            } else if j < b.count, inserted.contains(j) || i >= a.count {
                all.append(.init(kind: .added, text: b[j])); j += 1
            } else {
                all.append(.init(kind: .same, text: b[j])); i += 1; j += 1
            }
        }
        // Fold unchanged runs, keeping `context` lines beside each change.
        var out: [HarnessDiffLine] = []
        var index = 0
        while index < all.count {
            guard all[index].kind == .same else { out.append(all[index]); index += 1; continue }
            var end = index
            while end < all.count, all[end].kind == .same { end += 1 }
            let run = Array(all[index..<end])
            let head = index == 0 ? 0 : context
            let tail = end == all.count ? 0 : context
            if run.count > head + tail + 1 {
                out += run.prefix(head)
                out.append(.init(kind: .gap, text: "\u{2026} \(run.count - head - tail) unchanged lines"))
                out += run.suffix(tail)
            } else {
                out += run
            }
            index = end
        }
        return out
    }
}

/// What Connect or Disconnect would do. Commit it with `HarnessConnector.commit(_:)`.
struct HarnessPlan: Identifiable {
    enum Action { case connect, disconnect }

    let id = UUID()
    let harness: String
    let name: String
    let action: Action
    /// The files written, in order; the record of what Overhead added comes last.
    let changes: [HarnessFileChange]
    /// Things to know that need no change (Devin runs Claude Code's hooks).
    let notes: [String]
    /// Overhead's entries someone changed: left in place, listed here.
    let userEdited: [String]
    fileprivate let record: HarnessRecord?

    /// The harness files the preview shows (the record is Overhead's own bookkeeping).
    var visibleChanges: [HarnessFileChange] { changes.filter { $0.kind != .record } }
}

struct HarnessResult {
    let changed: [URL]
    let userEdited: [String]
    let notes: [String]
}

/// What Connect added, per file, so Disconnect removes exactly that. Kept in
/// `~/Library/Application Support/Overhead/connectors/<id>.json`.
struct HarnessRecord: Codable, Equatable {
    struct Added: Codable, Equatable {
        var key: String
        /// The entry as JSON text.
        var entry: String
    }

    struct FileEntry: Codable, Equatable {
        var writes = 0
        var afterHash = ""
        var existed = false
        var backup: String?
        var added: [Added] = []
        var createdKeys: [String] = []
        var createdContainer = false
    }

    var files: [String: FileEntry] = [:]
}

/// Connects one harness to Overhead: plans the change, writes it as a transaction, undoes it.
struct HarnessConnector: Identifiable {
    let id: String
    let name: String
    let notTested: Bool
    let hint: String?
    /// Relative to home: any of these folders existing means the harness is installed.
    let foundPaths: [String]
    let appNames: [String]
    let targets: [HarnessTarget]
    /// When another harness's hooks serve this one (Devin runs Claude Code's), Connect writes
    /// nothing: the note says so and the state follows that harness.
    struct Cover {
        var note: String
        var isConnected: Bool
    }

    let coveredBy: ((HarnessEnvironment) -> Cover?)?
    let environment: HarnessEnvironment

    // MARK: State

    var isFound: Bool {
        let fm = FileManager.default
        return foundPaths.contains { fm.fileExists(atPath: environment.url($0).path) }
            || appNames.contains { app in environment.applicationDirs.contains { fm.fileExists(atPath: $0.appendingPathComponent(app).path) } }
    }

    /// Every file it copies ships in this build of the app.
    var isAvailable: Bool {
        targets.allSatisfy { if case let .copy(copy) = $0 { environment.resource(copy.resource) != nil } else { true } }
    }

    var isConnected: Bool {
        if let cover = coveredBy?(environment) { return cover.isConnected }
        let record = loadRecord()
        for target in targets {
            switch target {
            case let .hooks(hooks):
                guard let root = try? readJSON(hooks).root else { return false }
                guard let container = root.value(at: hooks.container) else { return false }
                for entry in hooks.entries where !Self.present(entry, in: container, style: hooks.style, home: environment.home.path) { return false }
            case let .copy(copy) where copy.isPlugin:
                guard let data = try? HarnessFileState.read(environment.url(copy.path)).data,
                      let source = environment.resource(copy.resource).flatMap({ FileManager.default.contents(atPath: $0.path) })
                else { return false }
                let hash = HarnessHash.of(data)
                guard hash == HarnessHash.of(source) || hash == record?.files[copy.path]?.afterHash || copy.formerHashes.contains(hash) else { return false }
            case .copy: continue
            }
        }
        return true
    }

    /// Connected by another version of Overhead, and Connect would bring this one's files and hooks.
    /// A hook the user took out or changed is no sign of another version.
    var isOutdated: Bool {
        guard coveredBy?(environment) == nil else { return false }
        let record = loadRecord()
        var hasHooks = false, misses = false, isFresh = true
        for target in targets {
            switch target {
            case let .hooks(hooks):
                guard let container = (try? readJSON(hooks).root)?.value(at: hooks.container) else { return false }
                if !hooks.markers.isDisjoint(with: container.homeAsVariable(environment.home.path).allStrings) { hasHooks = true }
                let written = Set(record?.files[hooks.path]?.added.map(\.key) ?? [])
                if hooks.style == .list, hooks.entries.contains(where: {
                    !written.contains($0.key) && !Self.present($0, in: container, style: .list, home: environment.home.path)
                }) { misses = true }
            case let .copy(copy):
                guard let source = environment.resource(copy.resource).flatMap({ FileManager.default.contents(atPath: $0.path) }) else { return false }
                if (try? HarnessFileState.read(environment.url(copy.path)).data) != source { isFresh = false }
            }
        }
        guard isConnected ? !isFresh : hasHooks && misses else { return false }
        return (try? plan())?.visibleChanges.isEmpty == false
    }

    // MARK: Plans

    func plan() throws -> HarnessPlan {
        if let cover = coveredBy?(environment) {
            return HarnessPlan(harness: id, name: name, action: .connect, changes: [], notes: [cover.note], userEdited: [], record: nil)
        }
        var record = loadRecord() ?? HarnessRecord()
        var changes: [HarnessFileChange] = []
        var userEdited: [String] = []
        for target in targets {
            switch target {
            case let .hooks(hooks):
                let (url, before, parsed) = try readJSON(hooks)
                var root = parsed
                var entry = record.files[hooks.path] ?? HarnessRecord.FileEntry()
                var container: HarnessJSONValue
                if let existing = root.value(at: hooks.container) {
                    guard existing.objectKeys != nil else { throw HarnessConnectError.unparseable(url.path) }
                    container = existing
                } else {
                    container = .object([])
                    if entry.writes == 0 { entry.createdContainer = true }
                }
                var added: [HarnessRecord.Added] = []
                for (key, value) in hooks.entries {
                    switch hooks.style {
                    case .list:
                        var list: [HarnessJSONValue] = []
                        if let existing = container[key] {
                            guard case let .array(items) = existing else { throw HarnessConnectError.unparseable(url.path) }
                            list = items
                        } else if !entry.createdKeys.contains(key) {
                            entry.createdKeys.append(key)
                        }
                        guard !Self.present((key, value), in: container, style: .list, home: environment.home.path) else { continue }
                        list.append(value)
                        container[key] = .array(list)
                    case .named:
                        if let existing = container[key] {
                            if existing != value {
                                userEdited.append("\(Self.display(url)): a hook group named \"\(key)\" is already there and differs from Overhead's; left as it is.")
                            }
                            continue
                        }
                        if !entry.createdKeys.contains(key) { entry.createdKeys.append(key) }
                        container[key] = value
                    }
                    added.append(.init(key: key, entry: HarnessJSON.print(value, indent: "")))
                }
                guard !added.isEmpty else { continue }
                root = root.setting(container, at: hooks.container)
                let indent = before.map { HarnessJSON.indentUnit(of: String(decoding: $0, as: UTF8.self)) } ?? "  "
                let after = Data(HarnessJSON.print(root, indent: indent).utf8)
                if entry.writes == 0 { entry.existed = before != nil }
                entry.writes += 1
                entry.afterHash = HarnessHash.of(after)
                entry.added += added
                record.files[hooks.path] = entry
                changes.append(HarnessFileChange(path: url, kind: .config, before: before, after: after, newMode: 0o644))
            case let .copy(copy):
                guard let source = environment.resource(copy.resource),
                      let data = FileManager.default.contents(atPath: source.path)
                else { throw HarnessConnectError.resourceMissing(copy.resource) }
                let url = environment.url(copy.path)
                let before = try HarnessFileState.read(url).data
                guard before != data else { continue }
                if copy.isPlugin {
                    var entry = record.files[copy.path] ?? HarnessRecord.FileEntry()
                    let isFormer = copy.formerHashes.contains(HarnessHash.of(before))
                    if let before, !isFormer, HarnessHash.of(before) != entry.afterHash {
                        userEdited.append("\(Self.display(url)) is already there and is not Overhead's; left as it is.")
                        continue
                    }
                    if entry.writes == 0 { entry.existed = before != nil && !isFormer }
                    entry.writes += 1
                    entry.afterHash = HarnessHash.of(data)
                    record.files[copy.path] = entry
                }
                changes.append(HarnessFileChange(path: url, kind: .copy, before: before, after: data, newMode: copy.mode))
            }
        }
        return try finish(.connect, changes: changes, userEdited: userEdited, notes: [], record: record)
    }

    func planDisconnect() throws -> HarnessPlan {
        let record = loadRecord()
        var changes: [HarnessFileChange] = []
        var userEdited: [String] = []
        var notes: [String] = []
        if let cover = coveredBy?(environment), cover.isConnected {
            notes.append(cover.note + " Disconnect Claude Code to stop them.")
        }
        for target in targets {
            switch target {
            case let .hooks(hooks):
                let url = environment.url(hooks.path)
                guard let before = try HarnessFileState.read(url).data else { continue }
                let entry = record?.files[hooks.path]
                // Unchanged since Overhead's only write: put the old file back exactly.
                if let entry, entry.writes == 1, HarnessHash.of(before) == entry.afterHash {
                    if !entry.existed {
                        changes.append(HarnessFileChange(path: url, kind: .config, before: before, after: nil, newMode: 0o644))
                        continue
                    }
                    // A backup that already ran Overhead's hooks would bring them back: merge instead.
                    if let backup = entry.backup, let old = try? HarnessFileState.read(URL(fileURLWithPath: backup)).data,
                       let oldRoot = try? HarnessJSON.parse(old), hooks.markers.isDisjoint(with: oldRoot.homeAsVariable(environment.home.path).allStrings) {
                        changes.append(HarnessFileChange(path: url, kind: .config, before: before, after: old, newMode: 0o644))
                        continue
                    }
                }
                var root = try readJSON(hooks).root
                guard var container = root.value(at: hooks.container), container.objectKeys != nil else { continue }
                var candidates: [String: [HarnessJSONValue]] = [:]
                for (key, value) in hooks.entries { candidates[key, default: []].append(value) }
                for added in entry?.added ?? [] {
                    if let value = try? HarnessJSON.parse(Data(added.entry.utf8)) { candidates[added.key, default: []].append(value) }
                }
                let markers = hooks.markers
                var removed = 0
                for key in container.objectKeys ?? [] {
                    guard let value = container[key] else { continue }
                    switch hooks.style {
                    case .list:
                        guard case let .array(items) = value else { continue }
                        let kept = items.filter { written in
                            let item = written.homeAsVariable(environment.home.path)
                            if candidates[key]?.contains(item) == true { removed += 1; return false }
                            if Self.calls(markers, item, home: environment.home.path) {
                                userEdited.append("\(Self.display(url)): Overhead's \(key) entry was changed; left in place.")
                            }
                            return true
                        }
                        if kept.count == items.count { continue }
                        let createdHere = entry.map { $0.createdKeys.contains(key) } ?? true
                        container[key] = kept.isEmpty && createdHere ? nil : .array(kept)
                    case .named:
                        if candidates[key]?.contains(value) == true {
                            removed += 1
                            container[key] = nil
                        } else if !markers.isDisjoint(with: value.allStrings) {
                            userEdited.append("\(Self.display(url)): the hook group \"\(key)\" was changed; left in place.")
                        }
                    }
                }
                guard removed > 0 else { continue }
                if container.objectKeys?.isEmpty == true, !hooks.container.isEmpty, entry?.createdContainer ?? true {
                    root = root.setting(nil, at: hooks.container)
                } else {
                    root = root.setting(container, at: hooks.container)
                }
                let leftover = root == .object([]) || root == hooks.skeleton
                    || (!hooks.container.isEmpty && root == hooks.skeleton.setting(nil, at: hooks.container))
                if entry?.existed == false, leftover {
                    changes.append(HarnessFileChange(path: url, kind: .config, before: before, after: nil, newMode: 0o644))
                } else {
                    let indent = HarnessJSON.indentUnit(of: String(decoding: before, as: UTF8.self))
                    changes.append(HarnessFileChange(path: url, kind: .config, before: before,
                                                     after: Data(HarnessJSON.print(root, indent: indent).utf8), newMode: 0o644))
                }
            case let .copy(copy) where copy.isPlugin:
                let url = environment.url(copy.path)
                guard let before = try HarnessFileState.read(url).data else { continue }
                let entry = record?.files[copy.path]
                let source = environment.resource(copy.resource).flatMap { FileManager.default.contents(atPath: $0.path) }
                let hash = HarnessHash.of(before)
                guard hash == entry?.afterHash || copy.formerHashes.contains(hash) || (source != nil && hash == HarnessHash.of(source)) else {
                    userEdited.append("\(Self.display(url)) was changed after Connect; left in place.")
                    continue
                }
                var after: Data?
                if entry?.existed == true, let backup = entry?.backup {
                    after = try? HarnessFileState.read(URL(fileURLWithPath: backup)).data
                }
                changes.append(HarnessFileChange(path: url, kind: .copy, before: before, after: after, newMode: copy.mode))
            case .copy: continue
            }
        }
        return try finish(.disconnect, changes: changes, userEdited: userEdited, notes: notes, record: nil)
    }

    // MARK: Commit

    @discardableResult
    func connect() throws -> HarnessResult { try commit(plan()) }

    @discardableResult
    func disconnect() throws -> HarnessResult { try commit(planDisconnect()) }

    /// Writes a plan as one transaction; refuses if any file changed since the plan was made.
    @discardableResult
    func commit(_ plan: HarnessPlan) throws -> HarnessResult {
        let allowed = allowedPaths
        for change in plan.changes where !allowed.contains(change.path.standardizedFileURL.path) {
            throw HarnessConnectError.notAllowed(change.path.path)
        }
        let folder = environment.support.appendingPathComponent("backups/\(id)")
        let date = environment.now()
        var taken = Set<URL>()
        var backups: [URL: URL] = [:]
        for change in plan.changes where change.before != nil && change.kind != .record {
            let url = HarnessFileWriter.backupURL(for: change.path, in: folder, at: date, taken: taken)
            taken.insert(url)
            backups[change.path] = url
        }
        var writes: [HarnessFileWriter.Write] = plan.changes.filter { $0.kind != .record }.map {
            .init(path: $0.path, expectedBefore: $0.before, after: $0.after, newMode: $0.newMode, backup: backups[$0.path])
        }
        if let change = plan.changes.first(where: { $0.kind == .record }) {
            var after = change.after
            if var record = plan.record {
                // The backup of each file's first write is what Disconnect restores.
                for (relative, var entry) in record.files where entry.backup == nil && entry.writes == 1 {
                    if let backup = backups[environment.url(relative)] { entry.backup = backup.path }
                    record.files[relative] = entry
                }
                after = try Self.encode(record)
            }
            let backup = change.before == nil ? nil
                : HarnessFileWriter.backupURL(for: change.path, in: folder, at: date, taken: taken)
            writes.append(.init(path: change.path, expectedBefore: change.before, after: after, newMode: 0o644, backup: backup))
        }
        try HarnessFileWriter(afterWrite: environment.afterWrite).commit(writes)
        return HarnessResult(changed: plan.visibleChanges.map(\.path), userEdited: plan.userEdited, notes: plan.notes)
    }

    // MARK: Helpers

    private var recordURL: URL { environment.support.appendingPathComponent("connectors/\(id).json").standardizedFileURL }

    /// The only paths this connector may write: its targets and its record.
    var allowedPaths: Set<String> {
        var paths: Set<String> = [recordURL.path]
        for target in targets {
            switch target {
            case let .hooks(hooks): paths.insert(environment.url(hooks.path).path)
            case let .copy(copy): paths.insert(environment.url(copy.path).path)
            }
        }
        return paths
    }

    private func loadRecord() -> HarnessRecord? {
        guard let data = try? HarnessFileState.read(recordURL).data else { return nil }
        return try? JSONDecoder().decode(HarnessRecord.self, from: data)
    }

    private static func encode(_ record: HarnessRecord) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(record)
    }

    private func finish(_ action: HarnessPlan.Action, changes: [HarnessFileChange], userEdited: [String],
                        notes: [String], record: HarnessRecord?) throws -> HarnessPlan {
        var all = changes
        let hasConfigChange = changes.contains { $0.kind == .config || ($0.kind == .copy && isPluginPath($0.path)) }
        if hasConfigChange {
            let before = try HarnessFileState.read(recordURL).data
            let after = try record.map(Self.encode)
            if before != nil || after != nil {
                all.append(HarnessFileChange(path: recordURL, kind: .record, before: before, after: after, newMode: 0o644))
            }
        }
        return HarnessPlan(harness: id, name: name, action: action, changes: all, notes: notes, userEdited: userEdited, record: record)
    }

    func isPluginPath(_ url: URL) -> Bool {
        targets.contains { if case let .copy(copy) = $0 { copy.isPlugin && environment.url(copy.path) == url } else { false } }
    }

    /// The file, its bytes, and its JSON (the skeleton when absent or blank); refuses anything
    /// that is not a plain JSON object.
    private func readJSON(_ hooks: HarnessHooksTarget) throws -> (url: URL, before: Data?, root: HarnessJSONValue) {
        let url = environment.url(hooks.path)
        let before = try HarnessFileState.read(url).data
        guard let before, !String(decoding: before, as: UTF8.self).allSatisfy(\.isWhitespace) else {
            return (url, before, hooks.skeleton)
        }
        guard let root = try? HarnessJSON.parse(before), root.objectKeys != nil else {
            throw HarnessConnectError.unparseable(url.path)
        }
        return (url, before, root)
    }

    /// Install.sh's rule: an entry counts as there when its list already runs the same command.
    static func present(_ entry: (key: String, value: HarnessJSONValue), in container: HarnessJSONValue,
                        style: HarnessHooksTarget.Style, home: String) -> Bool {
        guard let existing = container[entry.key] else { return false }
        switch style {
        case .named:
            // A group of the same name that is not Overhead's own is the user's.
            return existing == entry.value
        case .list:
            guard case let .array(items) = existing else { return false }
            // Also one the user changed: a second hook beside it would show every request twice.
            let commands = commands(of: entry.value)
            return items.contains { calls(commands, $0, home: home) }
        }
    }

    private static func commands(of value: HarnessJSONValue) -> [String] {
        value.allStrings.filter { $0.contains(HarnessCatalog.bridgeMarker) }
    }

    /// One of the commands, alone or with something added after it. The home folder spelled out
    /// (an older installer) is the same command as with `$HOME`.
    private static func calls(_ commands: some Sequence<String>, _ value: HarnessJSONValue, home: String) -> Bool {
        let written = value.homeAsVariable(home).allStrings
        return commands.contains { command in written.contains { $0 == command || $0.hasPrefix(command + " ") } }
    }

    private static func display(_ url: URL) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return url.path.hasPrefix(home + "/") ? "~" + url.path.dropFirst(home.count) : url.path
    }
}

extension HarnessJSONValue {
    /// The bridge's quoted path with the home folder spelled out (an older installer) written
    /// `$HOME`, as Overhead writes it; every other string as it is.
    func homeAsVariable(_ home: String) -> HarnessJSONValue {
        switch self {
        case let .object(members): .object(members.map { .init(key: $0.key, value: $0.value.homeAsVariable(home)) })
        case let .array(items): .array(items.map { $0.homeAsVariable(home) })
        case let .string(text):
            .string(text.replacingOccurrences(of: "\"\(home)/\(HarnessCatalog.bin)/", with: "\"$HOME/\(HarnessCatalog.bin)/"))
        default: self
        }
    }

    func value(at path: [String]) -> HarnessJSONValue? {
        var current: HarnessJSONValue? = self
        for key in path { current = current?[key] }
        return current
    }

    /// A copy with the value at `path` replaced (nil removes it); missing objects on the way
    /// are created at the end of their parent.
    func setting(_ value: HarnessJSONValue?, at path: [String]) -> HarnessJSONValue {
        guard let first = path.first else { return value ?? .object([]) }
        var copy = self
        if path.count == 1 {
            copy[first] = value
        } else {
            let child = self[first] ?? .object([])
            copy[first] = child.setting(value, at: Array(path.dropFirst()))
        }
        return copy
    }
}

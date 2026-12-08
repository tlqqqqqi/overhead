import Darwin
import Foundation

/// One thing parked on the shelf: a copy of a file or folder in its own folder under the
/// shelf root (`<root>/<id>/<name>`), or a link to a folder elsewhere (a downloaded
/// playlist's folder in Downloads), which the shelf never copies or deletes.
struct ShelfItem: Codable, Equatable, Identifiable, Sendable {
    enum Source: String, Codable, Sendable {
        /// Dropped on the notch or the Shelf tab.
        case dropped
        /// Downloaded from a link by the video downloader.
        case downloaded
        /// Pasted or dragged in as text or a picture and written by the shelf.
        case pasted
    }

    var id: UUID
    var name: String
    /// Bytes, a folder's contents summed.
    var size: Int64
    var added: Date
    var source: Source
    /// A linked item's own path; nil for a copy on the shelf.
    var linkedPath: String? = nil

    var isLinked: Bool { linkedPath != nil }
}

/// The shelf's files and their index. Dropped files are copied in,
/// so the originals are never touched; an item leaves after `keepFor`, after a Mac restart
/// (judged by the boot time, so an app relaunch keeps it), when its file disappears, or when
/// the user removes it. No size cap.
///
/// Plain and synchronous, used from one place at a time (the module, on the main actor).
/// A large copy can run off the main actor with `stage(_:in:)`, then `commit(_:)` on it.
final class ShelfStore {
    /// A copy made by `stage`, waiting for `commit` to name it and record it.
    struct Staged: Sendable {
        var id: UUID
        var name: String
        var size: Int64
    }

    static let indexName = "index.json"
    static let historyName = "history.json"
    static let historyLimit = 30
    private static let stagingName = ".staging"
    /// Files the shelf wrote for the Pocket (pasted text and pictures). The Pocket keeps
    /// nothing across launches, so whatever is here at launch is left over.
    private static let looseName = ".loose"

    let root: URL
    let keepFor: TimeInterval
    /// Newest first.
    private(set) var items: [ShelfItem] = []
    /// Recent downloads, newest first; they leave by the items' rules (age, restart).
    private(set) var history: [DownloadRecord] = []
    private let now: () -> Date
    private let bootTime: () -> Date

    init(
        root: URL,
        keepFor: TimeInterval = 24 * 3600,
        now: @escaping () -> Date = Date.init,
        bootTime: @escaping () -> Date = ShelfStore.systemBootTime
    ) {
        self.root = root
        self.keepFor = keepFor
        self.now = now
        self.bootTime = bootTime
        let files = FileManager.default
        try? files.createDirectory(at: root, withIntermediateDirectories: true)
        // Copies interrupted by a quit never get committed.
        try? files.removeItem(at: root.appendingPathComponent(Self.stagingName, isDirectory: true))
        try? files.removeItem(at: root.appendingPathComponent(Self.looseName, isDirectory: true))
        items = Self.load(from: root.appendingPathComponent(Self.indexName))
        history = Self.loadHistory(from: root.appendingPathComponent(Self.historyName))
    }

    var totalSize: Int64 { items.reduce(0) { $0 + $1.size } }

    func fileURL(of item: ShelfItem) -> URL {
        if let path = item.linkedPath { return URL(fileURLWithPath: path) }
        return folder(of: item.id).appendingPathComponent(item.name)
    }

    /// Puts a folder on the shelf as a link to where it is, not a copy; the same folder linked
    /// again moves to the front as one item.
    @discardableResult
    func addLink(_ url: URL, source: ShelfItem.Source = .downloaded) throws -> ShelfItem {
        guard FileManager.default.fileExists(atPath: url.path) else { throw CocoaError(.fileNoSuchFile) }
        let path = url.standardizedFileURL.path
        items.removeAll { $0.linkedPath == path }
        let item = ShelfItem(
            id: UUID(), name: url.lastPathComponent, size: Self.size(of: url), added: now(), source: source, linkedPath: path
        )
        items.insert(item, at: 0)
        save()
        return item
    }

    /// Copies a file or folder onto the shelf.
    @discardableResult
    func add(_ url: URL, source: ShelfItem.Source = .dropped) throws -> ShelfItem {
        try commit(Self.stage(url, in: root), source: source)
    }

    /// Writes `data` onto the shelf as a new file named `name` (a free name, as `commit`
    /// gives); the shelf owns it like a dropped copy, so it goes on removal and expiry.
    @discardableResult
    func add(data: Data, named name: String, source: ShelfItem.Source = .pasted) throws -> ShelfItem {
        let id = UUID()
        let folder = root
            .appendingPathComponent(Self.stagingName, isDirectory: true)
            .appendingPathComponent(id.uuidString, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try data.write(to: folder.appendingPathComponent(name), options: .atomic)
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
        return try commit(Staged(id: id, name: name, size: Int64(data.count)), source: source)
    }

    /// Writes `data` as a file that is not on the shelf (one the Pocket holds), in its own
    /// folder under the shelf root, named `name` or the next free name outside `taken`.
    func writeLoose(_ data: Data, named name: String, taken: Set<String> = []) throws -> URL {
        let folder = root
            .appendingPathComponent(Self.looseName, isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let file = folder.appendingPathComponent(Self.freeName(name, taken: taken))
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try data.write(to: file, options: .atomic)
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
        return file.standardizedFileURL
    }

    /// Deletes a file `writeLoose` made, with its folder; anything else is left alone.
    func removeLoose(_ url: URL) {
        let loose = root.appendingPathComponent(Self.looseName, isDirectory: true).standardizedFileURL.path + "/"
        let folder = url.standardizedFileURL.deletingLastPathComponent()
        guard folder.path.hasPrefix(loose), folder.path.count > loose.count,
              !folder.path.dropFirst(loose.count).contains("/")
        else { return }
        try? FileManager.default.removeItem(at: folder)
    }

    /// Copies `url` into the shelf's scratch space. Safe to call off the main actor; touches
    /// nothing the store reads until `commit`.
    static func stage(_ url: URL, in root: URL) throws -> Staged {
        let files = FileManager.default
        let id = UUID()
        let folder = root
            .appendingPathComponent(stagingName, isDirectory: true)
            .appendingPathComponent(id.uuidString, isDirectory: true)
        let name = url.lastPathComponent
        do {
            try files.createDirectory(at: folder, withIntermediateDirectories: true)
            let copy = folder.appendingPathComponent(name)
            try files.copyItem(at: url, to: copy)
            return Staged(id: id, name: name, size: size(of: copy))
        } catch {
            try? files.removeItem(at: folder)
            throw error
        }
    }

    /// Moves a staged copy onto the shelf, renaming it if its name is taken ("photo 2.jpg"),
    /// so two items dragged out into one folder never collide.
    @discardableResult
    func commit(_ staged: Staged, source: ShelfItem.Source = .dropped) throws -> ShelfItem {
        let files = FileManager.default
        let staging = root
            .appendingPathComponent(Self.stagingName, isDirectory: true)
            .appendingPathComponent(staged.id.uuidString, isDirectory: true)
        let name = Self.freeName(staged.name, taken: Set(items.map(\.name)))
        if name != staged.name {
            try files.moveItem(
                at: staging.appendingPathComponent(staged.name),
                to: staging.appendingPathComponent(name)
            )
        }
        try files.moveItem(at: staging, to: folder(of: staged.id))
        let item = ShelfItem(id: staged.id, name: name, size: staged.size, added: now(), source: source)
        items.insert(item, at: 0)
        save()
        return item
    }

    /// Notes a download that ended.
    func record(title: String, site: String, result: DownloadRecord.Result) {
        history.insert(DownloadRecord(id: UUID(), title: title, site: site, result: result, date: now()), at: 0)
        if history.count > Self.historyLimit { history.removeLast(history.count - Self.historyLimit) }
        saveHistory()
    }

    func remove(_ id: UUID) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        let item = items.remove(at: index)
        if !item.isLinked { try? FileManager.default.removeItem(at: folder(of: id)) }
        save()
    }

    func clear() {
        for item in items where !item.isLinked { try? FileManager.default.removeItem(at: folder(of: item.id)) }
        items = []
        save()
    }

    /// Drops expired items (by age or by a restart since they were added), items whose file
    /// is gone, and folders no item owns. A linked item only leaves the list: its folder stays.
    /// Returns the ids that left.
    @discardableResult
    func prune() -> [UUID] {
        let files = FileManager.default
        let cutoff = now().addingTimeInterval(-keepFor)
        let booted = bootTime()
        let leaving = items.filter { item in
            item.added <= cutoff || item.added < booted || !files.fileExists(atPath: fileURL(of: item).path)
        }
        for item in leaving where !item.isLinked { try? files.removeItem(at: folder(of: item.id)) }
        let ids = Set(leaving.map(\.id))
        items.removeAll { ids.contains($0.id) }

        let owned = Set(items.map(\.id.uuidString))
        let entries = (try? files.contentsOfDirectory(atPath: root.path)) ?? []
        let kept: Set<String> = [Self.indexName, Self.historyName]
        for entry in entries where !kept.contains(entry) && !entry.hasPrefix(".") && !owned.contains(entry) {
            try? files.removeItem(at: root.appendingPathComponent(entry))
        }
        if !leaving.isEmpty { save() }

        let before = history.count
        history.removeAll { $0.date <= cutoff || $0.date < booted }
        if history.count != before { saveHistory() }
        return leaving.map(\.id)
    }

    // MARK: - Private

    private func folder(of id: UUID) -> URL {
        root.appendingPathComponent(id.uuidString, isDirectory: true)
    }

    private func save() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(items) else { return }
        try? data.write(to: root.appendingPathComponent(Self.indexName), options: .atomic)
    }

    private func saveHistory() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(history) else { return }
        try? data.write(to: root.appendingPathComponent(Self.historyName), options: .atomic)
    }

    private static func loadHistory(from url: URL) -> [DownloadRecord] {
        guard let data = try? Data(contentsOf: url),
              let records = try? JSONDecoder().decode([DownloadRecord].self, from: data)
        else { return [] }
        return records.sorted { $0.date > $1.date }
    }

    private static func load(from url: URL) -> [ShelfItem] {
        guard let data = try? Data(contentsOf: url),
              let items = try? JSONDecoder().decode([ShelfItem].self, from: data)
        else { return [] }
        return items.sorted { $0.added > $1.added }
    }

    /// "photo.jpg" -> "photo 2.jpg", "archive" -> "archive 2".
    static func freeName(_ name: String, taken: Set<String>) -> String {
        guard taken.contains(name) else { return name }
        let ext = (name as NSString).pathExtension
        let base = ext.isEmpty ? name : (name as NSString).deletingPathExtension
        var number = 2
        while true {
            let candidate = ext.isEmpty ? "\(base) \(number)" : "\(base) \(number).\(ext)"
            if !taken.contains(candidate) { return candidate }
            number += 1
        }
    }

    /// Logical size in bytes; a folder's regular files summed.
    static func size(of url: URL) -> Int64 {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey]
        let values = try? url.resourceValues(forKeys: keys)
        if values?.isRegularFile == true { return Int64(values?.fileSize ?? 0) }
        guard let walker = FileManager.default.enumerator(at: url, includingPropertiesForKeys: Array(keys)) else {
            return 0
        }
        var total: Int64 = 0
        for case let file as URL in walker {
            guard let values = try? file.resourceValues(forKeys: keys), values.isRegularFile == true else { continue }
            total += Int64(values.fileSize ?? 0)
        }
        return total
    }

    /// When the Mac last started (`kern.boottime`); distant past if it cannot be read, so
    /// nothing is dropped by mistake.
    static func systemBootTime() -> Date {
        var boot = timeval()
        var size = MemoryLayout<timeval>.stride
        guard sysctlbyname("kern.boottime", &boot, &size, nil, 0) == 0 else { return .distantPast }
        return Date(timeIntervalSince1970: TimeInterval(boot.tv_sec) + TimeInterval(boot.tv_usec) / 1_000_000)
    }
}

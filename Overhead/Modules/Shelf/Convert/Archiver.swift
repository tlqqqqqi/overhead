import Darwin
import Foundation

/// One entry of a zip, for the hover peek.
struct ZipEntry: Equatable, Sendable {
    var name: String
    /// Uncompressed bytes.
    var size: Int64
    var isFolder: Bool { name.hasSuffix("/") }
}

/// The unzip bounds: expanded bytes, entries, time.
struct UnzipLimits: Equatable, Sendable {
    static let gigabyte: Int64 = 1_000_000_000

    var maxBytes: Int64
    var maxEntries: Int
    var maxTime: TimeInterval

    /// 2 GB or free space less 1 GB, whichever is less; 10,000 entries; 2 minutes.
    static func standard(freeBytes: Int64) -> UnzipLimits {
        UnzipLimits(maxBytes: max(0, min(2 * gigabyte, freeBytes - gigabyte)), maxEntries: 10_000, maxTime: 120)
    }
}

/// Zips files, unzips a zip safely, lists a zip.
protocol Archiving: Sendable {
    /// One item: the archive holds it with its own name. Several: they sit at the top.
    func zip(_ items: [URL], to output: URL) async throws
    /// Extracts into a new folder inside `staging` and returns the one item to publish: the
    /// zip's single top-level item, or a folder named after the zip holding everything.
    /// Throws (leaving any partial extraction inside `staging`) when the zip is unsafe.
    func unzip(_ zip: URL, into staging: URL, limits: UnzipLimits) async throws -> URL
    func list(_ zip: URL) async throws -> [ZipEntry]
    func isValidZip(_ url: URL) async -> Bool
}

/// The system's `ditto`. Unzip: ditto restores
/// symlinks, silently overwrites names that differ only in case, and has no size or count
/// limit, so the entry names and declared totals are checked first (from the central
/// directory, `ZipDirectory`), staging is watched while ditto runs, and every extracted item
/// is checked with lstat afterwards.
struct DittoArchiver: Archiving {
    var runner: any ProcessRunning = SystemProcessRunner()
    var ditto = URL(fileURLWithPath: "/usr/bin/ditto")
    /// How often staging is measured while ditto runs.
    var watchInterval: Duration = .milliseconds(200)

    static let outside = "The zip has entries that point outside its folder"
    static let special = "The zip holds links or special files"
    static let failed = "The zip could not be extracted"
    static let tooSlow = "The zip took too long to extract"

    // MARK: Zip

    func zip(_ items: [URL], to output: URL) async throws {
        guard !items.isEmpty else { throw ConversionError("Nothing to zip") }
        let source: URL
        var arguments = ["-c", "-k"]
        var gathered: URL?
        defer { gathered.map { try? FileManager.default.removeItem(at: $0) } }
        if items.count == 1 {
            source = items[0]
            arguments.append("--keepParent")
        } else {
            // ditto takes one source: copies (clones on the same volume) gathered in one
            // folder, whose contents become the archive's top level.
            let folder = output.deletingLastPathComponent().appendingPathComponent(".zip-\(UUID().uuidString)", isDirectory: true)
            gathered = folder
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            var taken = Set<String>()
            for item in items {
                let name = item.lastPathComponent
                guard taken.insert(Self.key(name)).inserted else { throw ConversionError("Two selected items are named \(name)") }
                do {
                    try FileManager.default.copyItem(at: item, to: folder.appendingPathComponent(name))
                } catch {
                    throw ConversionError("Couldn't read \(name)")
                }
            }
            source = folder
        }
        let ended = try await ConvertProcess.run(runner, ditto, arguments + [source.path, output.path])
        try Task.checkCancellation()
        guard ended.status == 0 else { throw ConversionError("Couldn't zip \(items.count == 1 ? items[0].lastPathComponent : "the files")") }
    }

    // MARK: List

    func list(_ zip: URL) async throws -> [ZipEntry] { try Self.entries(zip) }

    func isValidZip(_ url: URL) async -> Bool {
        guard let entries = try? Self.entries(url) else { return false }
        return !entries.isEmpty
    }

    // MARK: Unzip

    func unzip(_ zip: URL, into staging: URL, limits: UnzipLimits) async throws -> URL {
        // 0. A private snapshot (a clone on the same volume): the checks and ditto both read
        // it, so the archive cannot change between them.
        let snapshot = staging.appendingPathComponent(".unzip-source-\(UUID().uuidString).zip")
        do {
            try FileManager.default.copyItem(at: zip.resolvingSymlinksInPath(), to: snapshot)
        } catch {
            throw ConversionError("Couldn't read \(zip.lastPathComponent)")
        }
        defer { try? FileManager.default.removeItem(at: snapshot) }

        // 1. Names: inside the folder, none colliding as APFS compares them.
        let entries = try Self.entries(snapshot, name: zip.lastPathComponent)
        guard entries.count <= limits.maxEntries else { throw ConversionError("The zip has more than \(limits.maxEntries) items") }
        try Self.checkNames(entries.map(\.name))

        // 2. Declared totals against the bounds.
        // Sizes come from the archive: each must fit the budget left, and the sum is checked.
        var declared: Int64 = 0
        for entry in entries {
            let size = max(entry.size, 0)
            guard size <= limits.maxBytes - declared else { throw Self.tooBig(limits) }
            let (sum, overflow) = declared.addingReportingOverflow(size)
            guard !overflow, sum <= limits.maxBytes else { throw Self.tooBig(limits) }
            declared = sum
        }

        // 3. ditto into a fresh folder, watched: size, count and time.
        let extract = staging.appendingPathComponent(".unzip-\(UUID().uuidString)", isDirectory: true)
        let stop = StopReason()
        let started = Date()
        let process = Task { try await ConvertProcess.run(runner, ditto, ["-x", "-k", snapshot.path, extract.path]) }
        let interval = watchInterval
        let watcher = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: interval)
                if Date().timeIntervalSince(started) > limits.maxTime {
                    stop.set(Self.tooSlow)
                } else {
                    let (bytes, entries) = Self.measure(extract)
                    if bytes > limits.maxBytes { stop.set(Self.tooBig(limits).reason) }
                    if entries > limits.maxEntries { stop.set("The zip has more than \(limits.maxEntries) items") }
                }
                if stop.reason != nil {
                    process.cancel()
                    return
                }
            }
        }
        let ended: ConvertProcess.Ended
        do {
            ended = try await withTaskCancellationHandler { try await process.value } onCancel: { process.cancel() }
        } catch {
            watcher.cancel()
            throw error
        }
        watcher.cancel()
        try Task.checkCancellation()
        if let reason = stop.reason { throw ConversionError(reason) }
        guard ended.status == 0 else { throw ConversionError(Self.failed) }

        // 4. Every item: a regular file or a folder, inside staging, within the bounds.
        try Self.checkExtracted(extract, limits: limits)

        // 5. The single top-level item, or everything in a folder named after the zip.
        let top = (try? FileManager.default.contentsOfDirectory(at: extract, includingPropertiesForKeys: nil)) ?? []
        guard !top.isEmpty else { throw ConversionError("The zip is empty") }
        if top.count == 1 { return top[0] }
        let named = staging.appendingPathComponent(zip.deletingPathExtension().lastPathComponent, isDirectory: true)
        try FileManager.default.moveItem(at: extract, to: named)
        return named
    }

    private static func entries(_ zip: URL, name: String? = nil) throws -> [ZipEntry] {
        do { return try ZipDirectory.entries(of: zip) } catch {
            throw ConversionError("\(name ?? zip.lastPathComponent) is not a zip that can be read")
        }
    }

    /// Rejects absolute names, `..`, and two names (or folder paths) that are one on APFS:
    /// equal after Unicode decomposition and case folding.
    static func checkNames(_ names: [String]) throws {
        var seen: [String: String] = [:]
        var files = Set<String>()
        for name in names {
            let parts = name.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
            if name.hasPrefix("/") || name.hasPrefix("\\") || parts.contains("..") || name.isEmpty {
                throw ConversionError(outside)
            }
            let path = parts.filter { !$0.isEmpty && $0 != "." }
            guard !path.isEmpty else { throw ConversionError(outside) }
            let whole = path.joined(separator: "/")
            if !name.hasSuffix("/"), !files.insert(whole).inserted {
                throw ConversionError("Two entries in the zip have the same name: \(path.last!)")
            }
            for depth in 1...path.count {
                let prefix = path.prefix(depth).joined(separator: "/")
                let folded = key(prefix)
                if let earlier = seen[folded], earlier != prefix {
                    throw ConversionError("Two entries in the zip have the same name: \(path[depth - 1])")
                }
                seen[folded] = prefix
            }
        }
    }

    static func key(_ name: String) -> String {
        name.decomposedStringWithCanonicalMapping.folding(options: [.caseInsensitive], locale: nil)
    }

    static func tooBig(_ limits: UnzipLimits) -> ConversionError {
        guard limits.maxBytes > 0 else { return ConversionError("Not enough free space to unzip") }
        return ConversionError("The zip would expand past \(ByteCountFormatter.string(fromByteCount: limits.maxBytes, countStyle: .file))")
    }

    /// Bytes and items under `folder`, links not followed.
    private static func measure(_ folder: URL) -> (Int64, Int) {
        var bytes: Int64 = 0
        var count = 0
        let walker = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.fileSizeKey], options: [])
        while let item = walker?.nextObject() as? URL {
            count += 1
            bytes += Int64((try? item.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
        }
        return (bytes, count)
    }

    /// lstat on every item: regular files and folders only, each inside `folder`.
    private static func checkExtracted(_ folder: URL, limits: UnzipLimits) throws {
        let root = folder.standardizedFileURL.path + "/"
        var bytes: Int64 = 0
        var count = 0
        let walker = FileManager.default.enumerator(atPath: folder.path)
        while let relative = walker?.nextObject() as? String {
            let path = folder.appendingPathComponent(relative).standardizedFileURL.path
            guard path.hasPrefix(root) else { throw ConversionError(outside) }
            var info = stat()
            guard lstat(path, &info) == 0 else { throw ConversionError(failed) }
            switch info.st_mode & S_IFMT {
            case S_IFREG: bytes += Int64(info.st_size)
            case S_IFDIR: break
            default: throw ConversionError(special)
            }
            count += 1
            guard count <= limits.maxEntries else { throw ConversionError("The zip has more than \(limits.maxEntries) items") }
            guard bytes <= limits.maxBytes else { throw tooBig(limits) }
        }
    }

    private final class StopReason: @unchecked Sendable {
        private let lock = NSLock()
        private var _reason: String?
        var reason: String? { lock.withLock { _reason } }
        func set(_ reason: String) { lock.withLock { if _reason == nil { _reason = reason } } }
    }
}

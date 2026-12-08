import Darwin
import Foundation

/// Why a conversion failed, in one line for its card.
struct ConversionError: Error, Equatable {
    let reason: String
    init(_ reason: String) { self.reason = reason }
}

/// A job's private staging folder: `<destination>/.overhead-convert-<job id>/`, hidden, on the
/// destination's own volume, so publishing is a rename, never a cross-volume copy that could
/// leave half a file under the final name. (Application Support shares the volume only when
/// the destination is on the home volume, so it would need a second path for external drives.)
///
/// Because staging lives wherever the destination is, each folder is also recorded in a
/// ledger (`<ledger>/<job id>.staging`, holding the folder's path) before it is made, and
/// removed with it; `cleanLeftovers` removes what a quit or crash left behind.
enum ConversionStaging {
    static let prefix = ".overhead-convert-"
    private static let entryExtension = "staging"

    /// Records, then makes, the job's staging folder in `destination`.
    static func make(for id: UUID, in destination: URL, ledger: URL) throws -> URL {
        let files = FileManager.default
        let staging = destination.appendingPathComponent(prefix + id.uuidString, isDirectory: true)
        do {
            try files.createDirectory(at: ledger, withIntermediateDirectories: true)
            try Data(staging.path.utf8).write(to: entry(for: id, in: ledger), options: .atomic)
            try files.createDirectory(at: staging, withIntermediateDirectories: false)
            return staging
        } catch {
            try? files.removeItem(at: entry(for: id, in: ledger))
            throw ConversionError("Couldn't write to \(destination.lastPathComponent)")
        }
    }

    /// Removes the staging folder with whatever is left in it, and its ledger entry.
    static func discard(_ staging: URL, id: UUID, ledger: URL) {
        try? FileManager.default.removeItem(at: staging)
        try? FileManager.default.removeItem(at: entry(for: id, in: ledger))
    }

    /// At launch: removes every staging folder the ledger still lists. A listed path that is
    /// not a staging folder is never touched.
    static func cleanLeftovers(ledger: URL) {
        let files = FileManager.default
        let entries = (try? files.contentsOfDirectory(at: ledger, includingPropertiesForKeys: nil)) ?? []
        for entry in entries where entry.pathExtension == entryExtension {
            // Only the folder named for this entry's own job id ("<id>.staging").
            let id = entry.deletingPathExtension().lastPathComponent
            if UUID(uuidString: id) != nil, let path = try? String(contentsOf: entry, encoding: .utf8) {
                let staging = URL(fileURLWithPath: path, isDirectory: true)
                if staging.lastPathComponent == prefix + id { try? files.removeItem(at: staging) }
            }
            try? files.removeItem(at: entry)
        }
    }

    private static func entry(for id: UUID, in ledger: URL) -> URL {
        ledger.appendingPathComponent(id.uuidString).appendingPathExtension(entryExtension)
    }
}

/// Moves a staged result (a file or a folder) to its final name without ever replacing
/// anything: "photo (JPG).jpg", then "photo (JPG) 2.jpg", " 3", ...; with no suffix,
/// "Report.zip", "Report 2.zip". Each name is taken atomically by the file system
/// (a rename that fails if the name exists; where the volume lacks that, an exclusive create
/// reserves the name first), so two jobs racing for one name each get their own.
enum ConversionPublisher {
    static let maxAttempts = 10_000

    static func name(base: String, suffix: String, ext: String, number: Int) -> String {
        let named = suffix.isEmpty ? base : "\(base) (\(suffix))"
        let stem = number <= 1 ? named : "\(named) \(number)"
        return ext.isEmpty ? stem : "\(stem).\(ext)"
    }

    /// `file` must be on the same volume as `folder` (it is, from staging).
    static func publish(_ file: URL, into folder: URL, base: String, suffix: String, ext: String) throws -> URL {
        for number in 1...maxAttempts {
            let target = folder.appendingPathComponent(name(base: base, suffix: suffix, ext: ext, number: number))
            if renamex_np(file.path, target.path, UInt32(RENAME_EXCL)) == 0 { return target }
            switch errno {
            case EEXIST:
                continue
            case ENOTSUP, EINVAL:
                if try reserveAndMove(file, to: target) { return target }
            default:
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        }
        throw ConversionError("No free name in \(folder.lastPathComponent)")
    }

    /// For volumes without an exclusive rename: reserves the name with an exclusive create,
    /// then renames over the reservation, which only this job made. False when the name is
    /// taken.
    /// A folder reserves its name with an exclusive mkdir; renaming over an empty folder is
    /// allowed.
    private static func reserveAndMove(_ file: URL, to target: URL) throws -> Bool {
        let isFolder = (try? file.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
        if isFolder {
            if mkdir(target.path, 0o755) != 0 {
                if errno == EEXIST { return false }
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        } else {
            let fd = open(target.path, O_CREAT | O_EXCL | O_WRONLY, 0o644)
            if fd < 0 {
                if errno == EEXIST { return false }
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            close(fd)
        }
        guard rename(file.path, target.path) == 0 else {
            let code = errno
            if isFolder { rmdir(target.path) } else { unlink(target.path) }
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
        return true
    }
}

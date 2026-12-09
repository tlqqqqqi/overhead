import CryptoKit
import Darwin
import Foundation

/// Why a connect or disconnect stopped. Every refusal leaves the files as they were.
enum HarnessConnectError: Error, Equatable, LocalizedError {
    case notAllowed(String)
    case symlink(String)
    case notRegularFile(String)
    case unparseable(String)
    case changedSincePlan(String)
    case resourceMissing(String)
    case writeFailed(String)

    var errorDescription: String? {
        switch self {
        case let .notAllowed(path): "\(path) is not a file Overhead may change."
        case let .symlink(path): "\(path) is a symbolic link; Overhead leaves it alone."
        case let .notRegularFile(path): "\(path) is not a regular file; Overhead leaves it alone."
        case let .unparseable(path): "\(path) could not be read as plain JSON; it was left as it was."
        case let .changedSincePlan(path): "\(path) changed since the preview; nothing was written. Try again."
        case let .resourceMissing(name): "This copy of Overhead does not include \(name)."
        case let .writeFailed(path): "Writing \(path) failed; every file was put back as it was."
        }
    }
}

/// What lies at a path, read without following a symbolic link.
enum HarnessFileState: Equatable {
    case absent
    case file(Data)

    var data: Data? {
        if case let .file(data) = self { return data }
        return nil
    }

    static func read(_ url: URL) throws -> HarnessFileState {
        var info = stat()
        guard lstat(url.path, &info) == 0 else {
            if errno == ENOENT { return .absent }
            throw HarnessConnectError.notRegularFile(url.path)
        }
        switch info.st_mode & S_IFMT {
        case S_IFLNK: throw HarnessConnectError.symlink(url.path)
        case S_IFREG: break
        default: throw HarnessConnectError.notRegularFile(url.path)
        }
        guard let data = FileManager.default.contents(atPath: url.path) else {
            throw HarnessConnectError.notRegularFile(url.path)
        }
        return .file(data)
    }
}

enum HarnessHash {
    static func of(_ data: Data?) -> String {
        guard let data else { return "absent" }
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

/// Writes a set of files as one transaction: each through a temp file in its own folder,
/// with the old file's owner and mode, renamed into place, read back and compared. Any failure
/// puts every file already written back from its backup (or removes it if it was new).
struct HarnessFileWriter {
    struct Write {
        let path: URL
        /// The content the plan saw; re-checked just before the rename.
        let expectedBefore: Data?
        /// nil removes the file.
        let after: Data?
        /// Mode for a file that does not exist yet.
        let newMode: Int
        /// Where the old content is kept (required when there is old content).
        let backup: URL?
    }

    let afterWrite: ((URL) throws -> Void)?

    func commit(_ writes: [Write]) throws {
        // Every precondition first, so a refusal touches nothing.
        for write in writes {
            let state = try HarnessFileState.read(write.path)
            guard HarnessHash.of(state.data) == HarnessHash.of(write.expectedBefore) else {
                throw HarnessConnectError.changedSincePlan(write.path.path)
            }
        }
        var applied: [(path: URL, backup: URL?, attributes: [FileAttributeKey: Any]?)] = []
        do {
            for write in writes {
                let attributes = write.expectedBefore == nil ? nil : try FileManager.default.attributesOfItem(atPath: write.path.path)
                var backup: URL?
                if let before = write.expectedBefore {
                    guard let target = write.backup else { throw HarnessConnectError.writeFailed(write.path.path) }
                    try makeBackup(at: target, content: before, attributes: attributes)
                    backup = target
                }
                // The hash once more, right before the file is replaced. Only after it matches
                // does a rollback own this path.
                guard HarnessHash.of(try HarnessFileState.read(write.path).data) == HarnessHash.of(write.expectedBefore) else {
                    throw HarnessConnectError.changedSincePlan(write.path.path)
                }
                applied.append((write.path, backup, attributes))
                if let after = write.after {
                    try place(after, at: write.path, attributes: attributes, newMode: write.newMode)
                    try afterWrite?(write.path)
                    guard try HarnessFileState.read(write.path).data == after else {
                        throw HarnessConnectError.writeFailed(write.path.path)
                    }
                } else if write.expectedBefore != nil {
                    try FileManager.default.removeItem(at: write.path)
                    try afterWrite?(write.path)
                }
            }
        } catch {
            rollBack(applied)
            if let error = error as? HarnessConnectError, case .changedSincePlan = error { throw error }
            throw HarnessConnectError.writeFailed((applied.last?.path ?? writes.first?.path)?.path ?? "")
        }
    }

    private func rollBack(_ applied: [(path: URL, backup: URL?, attributes: [FileAttributeKey: Any]?)]) {
        for item in applied.reversed() {
            if let backup = item.backup, let data = FileManager.default.contents(atPath: backup.path) {
                try? place(data, at: item.path, attributes: item.attributes, newMode: 0o644)
            } else {
                try? FileManager.default.removeItem(at: item.path)
            }
        }
    }

    private func makeBackup(at url: URL, content: Data, attributes: [FileAttributeKey: Any]?) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try content.write(to: url, options: .withoutOverwriting)
        if let mode = attributes?[.posixPermissions] {
            try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: url.path)
        }
    }

    /// A free name `<file>.<yyyyMMdd-HHmmss>[-n]` in `folder`, skipping names already `taken`.
    static func backupURL(for path: URL, in folder: URL, at date: Date, taken: Set<URL>) -> URL {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let stamp = formatter.string(from: date)
        var url = folder.appendingPathComponent("\(path.lastPathComponent).\(stamp)")
        var n = 2
        while FileManager.default.fileExists(atPath: url.path) || taken.contains(url) {
            url = folder.appendingPathComponent("\(path.lastPathComponent).\(stamp)-\(n)")
            n += 1
        }
        return url
    }

    /// Temp file beside the target, owner and mode set, then an atomic rename.
    private func place(_ data: Data, at path: URL, attributes: [FileAttributeKey: Any]?, newMode: Int) throws {
        let folder = path.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let temp = folder.appendingPathComponent(".\(path.lastPathComponent).overhead-tmp-\(UUID().uuidString)")
        do {
            try data.write(to: temp, options: .withoutOverwriting)
            var keep: [FileAttributeKey: Any] = [.posixPermissions: attributes?[.posixPermissions] ?? NSNumber(value: newMode)]
            if let owner = attributes?[.ownerAccountID] { keep[.ownerAccountID] = owner }
            if let group = attributes?[.groupOwnerAccountID] { keep[.groupOwnerAccountID] = group }
            try FileManager.default.setAttributes(keep, ofItemAtPath: temp.path)
            guard rename(temp.path, path.path) == 0 else { throw HarnessConnectError.writeFailed(path.path) }
        } catch {
            try? FileManager.default.removeItem(at: temp)
            throw error
        }
    }
}

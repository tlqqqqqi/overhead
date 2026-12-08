import Foundation
import os

/// Reads the Focus store and reports changes to it; a fake in tests.
@MainActor
protocol FocusWatching: AnyObject {
    /// Both files, or nil when they cannot be read (no Full Disk Access).
    func read() -> (assertions: Data, configurations: Data)?
    func start(_ onChange: @escaping @MainActor () -> Void)
    func stop()
}

/// Watches ~/Library/DoNotDisturb/DB with a DispatchSource on the folder. The files are
/// replaced atomically, so the folder's write events carry the changes; if the folder itself is
/// renamed or deleted, it is opened again. Changes are debounced.
@MainActor
final class FocusWatcher: FocusWatching {
    static let log = Logger(subsystem: "Overhead", category: "Focus")

    private let folder: URL
    private let debounce: TimeInterval
    private var source: (any DispatchSourceFileSystemObject)?
    private var onChange: (@MainActor () -> Void)?
    private var pending: DispatchWorkItem?
    private var loggedUnreadable = false
    /// Told whether the store could be read (Settings, Permissions, Full Disk Access Last seen).
    private let onAccess: @MainActor (Bool) -> Void

    init(
        folder: URL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/DoNotDisturb/DB", isDirectory: true),
        debounce: TimeInterval = 0.3,
        onAccess: @escaping @MainActor (Bool) -> Void = { PermissionLog.shared.record(.fullDiskAccess, allowed: $0) }
    ) {
        self.folder = folder
        self.debounce = debounce
        self.onAccess = onAccess
    }

    func read() -> (assertions: Data, configurations: Data)? {
        do {
            let assertions = try Data(contentsOf: folder.appendingPathComponent(FocusStore.assertionsFile))
            let configurations = try Data(contentsOf: folder.appendingPathComponent(FocusStore.configurationsFile))
            onAccess(true)
            return (assertions, configurations)
        } catch {
            if Self.isBlocked(error) { onAccess(false) }
            logUnreadable()
            return nil
        }
    }

    /// A read macOS refused (no Full Disk Access), as opposed to a missing file.
    nonisolated static func isBlocked(_ error: Error) -> Bool {
        let error = error as NSError
        if error.domain == NSCocoaErrorDomain, error.code == NSFileReadNoPermissionError { return true }
        if let posix = error.userInfo[NSUnderlyingErrorKey] as? NSError, posix.domain == NSPOSIXErrorDomain {
            return posix.code == Int(EPERM) || posix.code == Int(EACCES)
        }
        return false
    }

    func start(_ onChange: @escaping @MainActor () -> Void) {
        self.onChange = onChange
        open()
    }

    func stop() {
        onChange = nil
        pending?.cancel()
        source?.cancel()
        source = nil
    }

    private func open() {
        source?.cancel()
        source = nil
        let fd = Darwin.open(folder.path, O_EVTONLY)
        guard fd >= 0 else {
            logUnreadable()
            return
        }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd, eventMask: [.write, .rename, .delete, .extend, .attrib], queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                let events = self.source?.data ?? []
                if !events.isDisjoint(with: [.rename, .delete]) { self.open() }
                self.schedule()
            }
        }
        source.setCancelHandler { close(fd) }
        self.source = source
        source.activate()
    }

    private func schedule() {
        pending?.cancel()
        let item = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.onChange?() }
        }
        pending = item
        DispatchQueue.main.asyncAfter(deadline: .now() + debounce, execute: item)
    }

    private func logUnreadable() {
        guard !loggedUnreadable else { return }
        loggedUnreadable = true
        Self.log.notice("Focus store unreadable; Focus peeks are off (Full Disk Access needed)")
    }
}

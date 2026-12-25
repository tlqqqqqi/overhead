import Foundation

/// Starts the helper that swaps the app after it quits (overhead-update.sh) and keeps the notes
/// the two copies leave each other in `state`: `started` by the new copy, `failed` by the helper.
struct UpdateSwap {
    /// How long the helper waits for the old copy to quit and for the new one to start, in seconds.
    static let patience = 30

    var app: URL
    var state: URL
    var requirement: String

    static var defaultState: URL {
        URL.applicationSupportDirectory.appendingPathComponent("Overhead/Updates", isDirectory: true)
    }

    /// The helper's text, read whole: its file moves away with the old copy.
    static func script(_ bundle: Bundle = .main) -> String? {
        bundle.url(forResource: "overhead-update", withExtension: "sh").flatMap { try? String(contentsOf: $0, encoding: .utf8) }
    }

    /// What follows `sh -c <script>`; the first is the script's `$0`.
    static func arguments(pid: Int32, app: URL, staging: URL, state: URL, version: String, requirement: String,
                          patience: Int = UpdateSwap.patience) -> [String] {
        ["overhead-update", "\(pid)", app.path, staging.path, state.path, version, requirement, "\(patience)"]
    }

    /// Starts the helper, which waits for this process to quit. It runs in a session of its own,
    /// so it outlives the app.
    func start(_ update: PreparedUpdate) throws {
        do { try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true) } catch { throw UpdateError.place }
        guard let script = Self.script() else { throw UpdateError.place }
        let arguments = ["/bin/sh", "-c", script] + Self.arguments(
            pid: getpid(), app: app, staging: update.staging, state: state,
            version: update.version.text, requirement: requirement
        )
        var attributes: posix_spawnattr_t?
        var files: posix_spawn_file_actions_t?
        posix_spawnattr_init(&attributes)
        posix_spawn_file_actions_init(&files)
        defer {
            posix_spawnattr_destroy(&attributes)
            posix_spawn_file_actions_destroy(&files)
        }
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT))
        for descriptor in 0...2 as ClosedRange<Int32> {
            posix_spawn_file_actions_addopen(&files, descriptor, "/dev/null", O_RDWR, 0)
        }
        var pointers = arguments.map { strdup($0) } + [nil]
        defer { pointers.forEach { free($0) } }
        var pid: pid_t = 0
        guard posix_spawn(&pid, "/bin/sh", &files, &attributes, &pointers, environ) == 0 else { throw UpdateError.place }
    }

    /// Tells a waiting helper that this copy runs. Without an update ever made there is no
    /// `state` folder, and nothing is written.
    func reportStarted(_ version: String) {
        try? Data(version.utf8).write(to: state.appendingPathComponent("started"), options: .atomic)
    }

    /// The version whose swap was undone, once.
    func takeFailedVersion() -> String? {
        let file = state.appendingPathComponent("failed")
        guard let text = try? String(contentsOf: file, encoding: .utf8) else { return nil }
        try? FileManager.default.removeItem(at: file)
        return AppVersion(text)?.text
    }
}

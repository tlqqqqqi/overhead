import AppKit
import Darwin
import Foundation

/// The upstream stream has no parent watch: when the app dies it lives on until its next write
/// fails with SIGPIPE (at the next now-playing event), which can be hours when nothing plays.
/// The app records the stream's pid; the next start ends a recorded stream that still runs our
/// script, and a clean stop forgets it.
struct StaleStreamReaper: Sendable {
    let pidFile: URL
    let script: URL
    var arguments: @Sendable (pid_t) -> [String]? = ProcessArguments.of
    var kill: @Sendable (pid_t) -> Void = { _ = Darwin.kill($0, SIGTERM) }

    static func standard(script: URL) -> StaleStreamReaper {
        StaleStreamReaper(
            pidFile: AdapterInstaller.applicationSupport().appending(path: "MediaRemoteAdapter/stream.pid"),
            script: script
        )
    }

    func reapStale() {
        defer { clear() }
        guard let text = try? String(contentsOf: pidFile, encoding: .utf8),
              let pid = pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)), pid > 1,
              let arguments = arguments(pid),
              arguments.contains(script.path), arguments.contains("stream")
        else { return }
        kill(pid)
    }

    func record(_ pid: pid_t) {
        try? FileManager.default.createDirectory(at: pidFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? String(pid).write(to: pidFile, atomically: true, encoding: .utf8)
    }

    func clear() {
        try? FileManager.default.removeItem(at: pidFile)
    }
}

/// A process's argument vector through `sysctl(KERN_PROCARGS2)`: argc, the executable path,
/// padding, then argc NUL-terminated strings. Nil when the process is gone or not ours to read.
enum ProcessArguments {
    static func of(_ pid: pid_t) -> [String]? {
        guard pid > 0 else { return nil }
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return nil }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0 else { return nil }
        let argc = buffer.withUnsafeBytes { Int($0.loadUnaligned(as: Int32.self)) }
        var index = MemoryLayout<Int32>.size
        // Skip the executable path and its NUL padding.
        while index < size, buffer[index] != 0 { index += 1 }
        while index < size, buffer[index] == 0 { index += 1 }
        var arguments: [String] = []
        while arguments.count < argc, index < size {
            let start = index
            while index < size, buffer[index] != 0 { index += 1 }
            arguments.append(String(decoding: buffer[start..<index], as: UTF8.self))
            index += 1
        }
        return arguments
    }
}

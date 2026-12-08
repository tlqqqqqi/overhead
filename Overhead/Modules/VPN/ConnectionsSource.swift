import Darwin
import Foundation

/// Reads the Mac's TCP sockets per process. The module calls it every 2 s while the VPN tab
/// shows; a fake stands in for tests.
protocol ConnectionsSource: Sendable {
    func read() async -> ConnectionsReadResult
}

/// Runs `/usr/bin/nettop` once per read off the main actor, with a deadline (the System
/// module's `ToolRunner`), then reads each listed pid's uid and executable path through libproc.
struct LiveConnectionsSource: ConnectionsSource {
    static let tool = "/usr/bin/nettop"
    static let arguments = ["-L", "1", "-m", "tcp", "-n", "-x", "-J", "bytes_in,bytes_out,state"]
    /// Seconds nettop may take; the sampling interval is 2 s.
    static let deadline: TimeInterval = 1.5

    func read() async -> ConnectionsReadResult {
        await Task.detached(priority: .utility) { Self.readNow() }.value
    }

    static func readNow() -> ConnectionsReadResult {
        guard let data = try? ToolRunner.run(tool, arguments: arguments, deadline: deadline) else { return .failed }
        let processes = ConnectionsParser.parse(String(decoding: data, as: UTF8.self))
        guard !processes.isEmpty else { return .failed }
        var identities: [Int32: ProcessIdentity] = [:]
        for process in processes where process.sockets.contains(where: \.isEstablished) {
            identities[process.pid] = ProcessInspector.identity(of: process.pid)
        }
        return .sample(processes, identities)
    }
}

enum ProcessInspector {
    /// The process's uid and start time (`PROC_PIDTBSDINFO`, `struct proc_bsdinfo` in
    /// sys/proc_info.h), executable path and working folder (`ProcessLookup`); nil fields when
    /// the process is gone or not ours to read.
    static func identity(of pid: Int32) -> ProcessIdentity {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.stride)
        let read = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size && info.pbi_pid == UInt32(bitPattern: pid)
        return ProcessIdentity(
            uid: read ? info.pbi_uid : nil,
            path: ProcessLookup.path(of: pid),
            cwd: ProcessLookup.workingDirectory(of: pid),
            start: read ? ProcessStart(seconds: info.pbi_start_tvsec, microseconds: info.pbi_start_tvusec) : nil
        )
    }

    /// The uid and start time (`PROC_PIDTBSDINFO`); nil when gone or not ours to read.
    static func bsdInfo(of pid: Int32) -> (uid: uid_t, start: ProcessStart)? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.stride)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size, info.pbi_pid == UInt32(bitPattern: pid) else {
            return nil
        }
        return (info.pbi_uid, ProcessStart(seconds: info.pbi_start_tvsec, microseconds: info.pbi_start_tvusec))
    }

    /// The read just before a cut: uid, then the executable path, then the start time again,
    /// last. No working folder. When the two reads disagree (the process changed in between)
    /// the start is nil, so the cut is refused.
    static func finalIdentity(of pid: Int32,
                              bsd: (Int32) -> (uid: uid_t, start: ProcessStart)? = bsdInfo(of:),
                              path: (Int32) -> String? = ProcessLookup.path(of:)) -> ProcessIdentity {
        guard let first = bsd(pid) else { return ProcessIdentity(uid: nil, path: nil) }
        let executable = path(pid)
        guard let last = bsd(pid), last.uid == first.uid, last.start == first.start else {
            return ProcessIdentity(uid: first.uid, path: executable, start: nil)
        }
        return ProcessIdentity(uid: last.uid, path: executable, start: last.start)
    }
}

import Darwin
import Foundation

/// Drops every internet socket of one process. The app keeps running
/// and reconnects on its own; no firewall or pf rule is involved, ever.
protocol SocketCutter: Sendable {
    /// False when the system call is missing: the Drop buttons hide.
    var isAvailable: Bool { get }
    /// True when the kernel accepted the cut.
    func cut(pid: Int32) -> Bool
}

/// `pid_shutdown_sockets(pid, 2)` (`DISCONNECT_ALL`), resolved through `dlsym` from
/// libsystem_kernel: a private call with no header, so a macOS without it just hides the
/// buttons. Level 2 defuncts the process's TCP and UDP
/// sockets; Unix-domain sockets keep working.
struct LiveSocketCutter: SocketCutter {
    private typealias Shutdown = @convention(c) (pid_t, Int32) -> Int32
    static let disconnectAll: Int32 = 2

    private static let shutdown: Shutdown? = {
        guard let image = dlopen("/usr/lib/system/libsystem_kernel.dylib", RTLD_LAZY | RTLD_NOLOAD),
              let symbol = dlsym(image, "pid_shutdown_sockets") else { return nil }
        return unsafeBitCast(symbol, to: Shutdown.self)
    }()

    var isAvailable: Bool { Self.shutdown != nil }

    /// Never launchd, the kernel or Overhead itself.
    static func allows(pid: Int32, ownPID: Int32) -> Bool {
        pid > 1 && pid != ownPID
    }

    /// Nothing is cut while Overhead runs as root.
    static func callerMayCut(uid: uid_t) -> Bool { uid != 0 }

    func cut(pid: Int32) -> Bool {
        guard Self.callerMayCut(uid: getuid()), Self.allows(pid: pid, ownPID: getpid()),
              let shutdown = Self.shutdown else { return false }
        return shutdown(pid, Self.disconnectAll) == 0
    }
}

/// Which pids Drop and Drop all cut.
enum DropPlan {
    /// What Drop all cuts: `targets` less the apps Overhead cannot identify.
    static func allTargets(_ rows: [ConnectionRow], ownPID: Int32) -> [ProcessInstance] {
        targets(rows.filter { !$0.isUnidentified }, ownPID: ownPID)
    }

    /// Every listed app's sampled process instances except protected rows (`ProtectionRules`),
    /// pids 0 and 1, and processes whose path or start time could not be read (they have no
    /// instance).
    static func targets(_ rows: [ConnectionRow], ownPID: Int32) -> [ProcessInstance] {
        rows.filter { !$0.isProtected }
            .flatMap(\.instances)
            .filter { LiveSocketCutter.allows(pid: $0.pid, ownPID: ownPID) }
    }

    /// Read just before a cut: the pid still names the process that was sampled (same start
    /// time and executable), it is still ours and not root's, and the protection rules - with
    /// the providers listed now - still allow it. A pid that exited, or was reused by another
    /// process, fails. The pid-only system call leaves a microsecond race after this check;
    /// nothing closes it. For Drop all (`inAll`) it must also still be identified.
    static func stillSame(_ instance: ProcessInstance, now: ProcessIdentity, ownUID: uid_t, rules: ProtectionRules,
                          inAll: Bool = false) -> Bool {
        guard LiveSocketCutter.callerMayCut(uid: ownUID),
              LiveSocketCutter.allows(pid: instance.pid, ownPID: rules.ownPID),
              rules.reason(pid: instance.pid, uid: ownUID, path: instance.path) == nil,
              let uid = now.uid, uid == ownUID, uid != 0,
              let start = now.start, start == instance.start,
              let path = now.path, path == instance.path,
              rules.reason(pid: instance.pid, uid: uid, path: path) == nil,
              !inAll || !rules.isUnidentified(path: path) else { return false }
        return true
    }

    /// The apps Drop all names in its confirm ("Drop all 12 apps?").
    static func apps(_ rows: [ConnectionRow], ownPID: Int32) -> Int {
        rows.filter { !allTargets([$0], ownPID: ownPID).isEmpty }.count
    }
}

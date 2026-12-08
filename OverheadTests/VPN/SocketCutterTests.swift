import Darwin
import Foundation
import Testing
@testable import Overhead

/// A cutter that only records: module tests never cut a real socket.
final class FakeSocketCutter: SocketCutter, @unchecked Sendable {
    let isAvailable: Bool
    /// Pids whose cut fails.
    var failing: Set<Int32> = []
    private(set) var cuts: [Int32] = []

    init(available: Bool = true) {
        isAvailable = available
    }

    func cut(pid: Int32) -> Bool {
        cuts.append(pid)
        return !failing.contains(pid)
    }
}

struct DropPlanTests {
    static let rules = ProtectionRules(ownPID: 900, ownBundlePath: "/Applications/Overhead.app", bundleID: { _ in nil })

    static func instance(_ pid: Int32) -> ProcessInstance {
        ProcessInstance(pid: pid, start: NettopFixture.started(pid), path: "/opt/homebrew/bin/tool\(pid)")
    }

    static func row(_ name: String, pids: [Int32], tunnel: Bool = false, own: Bool = false) -> ConnectionRow {
        ConnectionRow(id: name, name: name, pids: pids, bundlePath: nil, connections: 1,
                      protection: tunnel ? .tunnel : own ? .own : nil, instances: pids.map(instance))
    }

    @Test func dropAllSkipsTunnelsOverheadAndLowPids() {
        let rows = [
            Self.row("Browsy", pids: [501, 502]),
            Self.row("PacketTunnelProvider", pids: [700], tunnel: true),
            Self.row("Overhead", pids: [900], own: true),
            Self.row("mailer", pids: [800]),
            Self.row("odd", pids: [0, 1]),
        ]
        #expect(DropPlan.targets(rows, ownPID: 900).map(\.pid) == [501, 502, 800])
        #expect(DropPlan.apps(rows, ownPID: 900) == 2)
    }

    @Test func ourOwnPidIsSkippedEvenInAnUnmarkedRow() {
        #expect(DropPlan.targets([Self.row("x", pids: [42, 900])], ownPID: 900).map(\.pid) == [42])
    }

    @Test func aPidWithoutAVerifiedInstanceIsNeverATarget() {
        var row = Self.row("mailer", pids: [800])
        row.instances = []
        #expect(DropPlan.targets([row], ownPID: 900).isEmpty)
        #expect(DropPlan.apps([row], ownPID: 900) == 0)
    }

    @Test func aCutNeedsTheSameProcessStillThere() {
        let sampled = Self.instance(4242)
        let same = ProcessIdentity(uid: 501, path: sampled.path, start: sampled.start)
        #expect(DropPlan.stillSame(sampled, now: same, ownUID: 501, rules: Self.rules))

        var reused = same
        reused.start = NettopFixture.started(4242, generation: 1)
        var gone = same
        gone.start = nil
        var otherUser = same
        otherUser.uid = 0
        var unreadable = same
        unreadable.path = nil
        var otherBinary = same
        otherBinary.path = "/opt/homebrew/bin/other"
        var appex = same
        appex.path = "/Applications/Tunnel.app/Contents/PlugIns/T.appex/Contents/MacOS/T"
        for now in [reused, gone, otherUser, unreadable, otherBinary, appex, ProcessIdentity(uid: nil, path: nil)] {
            #expect(!DropPlan.stillSame(sampled, now: now, ownUID: 501, rules: Self.rules))
        }
        var appexSample = sampled
        appexSample.path = appex.path!
        #expect(!DropPlan.stillSame(appexSample, now: appex, ownUID: 501, rules: Self.rules))
        let own = ProcessInstance(pid: 900, start: sampled.start, path: sampled.path)
        #expect(!DropPlan.stillSame(own, now: same, ownUID: 501, rules: Self.rules))
    }

    @Test func theLiveCutterRefusesUnsafePidsBeforeCalling() {
        #expect(!LiveSocketCutter.allows(pid: 0, ownPID: 900))
        #expect(!LiveSocketCutter.allows(pid: 1, ownPID: 900))
        #expect(!LiveSocketCutter.allows(pid: -5, ownPID: 900))
        #expect(!LiveSocketCutter.allows(pid: 900, ownPID: 900))
        #expect(LiveSocketCutter.allows(pid: 4242, ownPID: 900))
    }

    @Test func theSymbolResolvesOnThisMacOS() {
        // Resolving only; nothing is called.
        #expect(LiveSocketCutter().isAvailable)
    }
}

/// Env-gated (TEST_RUNNER_OVERHEAD_CUT_SMOKE=1): cuts the sockets of a throwaway `nc` child this
/// test spawns over loopback, never any other process.
struct LiveSocketCutterSmokeTests {
    static let enabled = ProcessInfo.processInfo.environment["OVERHEAD_CUT_SMOKE"] == "1"

    @Test(.enabled(if: enabled)) func cuttingAThrowawayChildEndsItsLoopbackConnection() async throws {
        let listener = try LoopbackListener()
        defer { listener.close() }
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/usr/bin/nc")
        child.arguments = ["127.0.0.1", "\(listener.port)"]
        let input = Pipe()
        child.standardInput = input
        child.standardOutput = FileHandle.nullDevice
        child.standardError = FileHandle.nullDevice
        try child.run()
        defer { if child.isRunning { child.terminate() } }
        let peer = try listener.accept()
        defer { Darwin.close(peer) }

        // Before: the child's bytes reach us.
        input.fileHandleForWriting.write(Data("ping\n".utf8))
        #expect(LoopbackListener.read(peer, timeout: 2) > 0)

        let pid = child.processIdentifier
        try #require(pid > 1 && pid != getpid())
        #expect(LiveSocketCutter().cut(pid: pid))

        // After: the child's socket is dead; what it writes no longer arrives, and the child
        // either exits or sits on a defunct socket.
        input.fileHandleForWriting.write(Data("after\n".utf8))
        let after = LoopbackListener.read(peer, timeout: 2)
        #expect(after <= 0)
        guard case .sample(let processes, _) = await LiveConnectionsSource().read() else { return }
        let established = processes.first { $0.pid == pid }?.sockets.filter(\.isEstablished) ?? []
        #expect(established.isEmpty)
    }
}

/// A loopback listener for the smoke test.
final class LoopbackListener {
    let fd: Int32
    let port: UInt16

    init() throws {
        struct SocketError: Error {}
        fd = socket(AF_INET, SOCK_STREAM, 0)
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let size = socklen_t(MemoryLayout<sockaddr_in>.size)
        let fd = fd
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, size) }
        }
        guard bound == 0, Darwin.listen(fd, 1) == 0 else { throw SocketError() }
        var actual = sockaddr_in()
        var length = size
        _ = withUnsafeMutablePointer(to: &actual) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &length) }
        }
        port = UInt16(bigEndian: actual.sin_port)
    }

    func accept() throws -> Int32 {
        struct AcceptError: Error {}
        let peer = Darwin.accept(fd, nil, nil)
        guard peer >= 0 else { throw AcceptError() }
        return peer
    }

    func close() { Darwin.close(fd) }

    /// Bytes read within `timeout` seconds: >0 data, 0 closed, -1 error, -2 nothing came.
    static func read(_ fd: Int32, timeout: TimeInterval) -> Int {
        var poller = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        guard poll(&poller, 1, Int32(timeout * 1_000)) > 0 else { return -2 }
        var buffer = [UInt8](repeating: 0, count: 256)
        return Darwin.read(fd, &buffer, buffer.count)
    }
}

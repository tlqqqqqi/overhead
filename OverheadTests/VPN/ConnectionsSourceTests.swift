import Darwin
import Foundation
import Testing
@testable import Overhead

/// A loopback TCP pair inside the test process: a listener, a client and the accepted socket.
/// Only this process's own sockets; closed on `close()`.
final class LoopbackPair {
    let listener: Int32
    let client: Int32
    let accepted: Int32
    let port: UInt16

    init() throws {
        let listener = socket(AF_INET, SOCK_STREAM, 0)
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        address.sin_port = 0
        let size = socklen_t(MemoryLayout<sockaddr_in>.size)
        try Self.check(withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(listener, $0, size) }
        })
        try Self.check(Darwin.listen(listener, 1))
        var bound = sockaddr_in()
        var length = size
        try Self.check(withUnsafeMutablePointer(to: &bound) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(listener, $0, &length) }
        })
        let client = socket(AF_INET, SOCK_STREAM, 0)
        var target = bound
        target.sin_addr.s_addr = inet_addr("127.0.0.1")
        try Self.check(withUnsafePointer(to: &target) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(client, $0, size) }
        })
        let accepted = Darwin.accept(listener, nil, nil)
        try Self.check(accepted)
        self.listener = listener
        self.client = client
        self.accepted = accepted
        port = UInt16(bigEndian: bound.sin_port)
    }

    func close() {
        Darwin.close(client)
        Darwin.close(accepted)
        Darwin.close(listener)
    }

    private static func check(_ result: Int32) throws {
        struct SocketError: Error { let code: Int32 }
        if result < 0 { throw SocketError(code: errno) }
    }
}

/// The real contract: nettop's output parses, and this test process's own loopback connection
/// shows under its pid with its uid and path. Read-only: nothing is cut or changed.
struct LiveConnectionsSourceTests {
    @Test func nettopListsThisProcesssOwnLoopbackConnection() async throws {
        let pair = try LoopbackPair()
        defer { pair.close() }
        let me = getpid()
        guard case .sample(let processes, let identities) = await LiveConnectionsSource().read() else {
            Issue.record("nettop read failed")
            return
        }
        let mine = try #require(processes.first { $0.pid == me })
        let ours = mine.sockets.filter { $0.isEstablished && $0.endpoint.contains(":\(pair.port)") }
        #expect(ours.count == 2)
        let identity = try #require(identities[me])
        #expect(identity.uid == getuid())
        #expect(identity.path?.hasPrefix("/") == true)

        var state = ConnectionsState(ownUID: getuid(), rules: ProtectionRules(ownPID: 0, ownBundlePath: nil, bundleID: { _ in nil }))
        state.apply(.sample(processes, identities), at: 0)
        #expect(state.rows?.contains { $0.pids.contains(me) && $0.connections >= 2 } == true)
    }

    @Test func identityOfAMissingProcessIsEmpty() {
        #expect(ProcessInspector.identity(of: 99_999_999) == ProcessIdentity(uid: nil, path: nil))
        #expect(ProcessInspector.identity(of: getpid()).uid == getuid())
        // The working folder names a command-line agent's row.
        #expect(ProcessInspector.identity(of: getpid()).cwd != nil)
    }

    @Test func theStartTimeIdentifiesThisProcessInstance() throws {
        let first = try #require(ProcessInspector.identity(of: getpid()).start)
        #expect(ProcessInspector.identity(of: getpid()).start == first)
        // It is when this process started: in the past, after 2020.
        #expect(first.seconds > 1_577_836_800)
        #expect(Double(first.seconds) <= Date().timeIntervalSince1970)
        #expect(first.microseconds < 1_000_000)
        // A child started now is another instance.
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/bin/sleep")
        child.arguments = ["5"]
        try child.run()
        defer { child.terminate() }
        let childStart = try #require(ProcessInspector.identity(of: child.processIdentifier).start)
        #expect(childStart != first)
        #expect(ProcessInspector.identity(of: 99_999_999).start == nil)
    }
}

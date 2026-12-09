import Darwin
import Foundation
import Testing
@testable import Overhead

/// A plugin (omp, OpenCode) keeps its permission connection open while it waits. When the user
/// answers in the harness first, the plugin sends a cancel line on a new connection and the
/// notch drops the question.
@MainActor
struct AgentServerCancelTests {
    private static let id = String(repeating: "ab", count: 16)

    private static let ompPermission = #"{"v":1,"mode":"permission","agent":"omp","id":"\#(id)","pid":\#(getpid()),"event":{"hook_event_name":"PermissionRequest","session_id":"s1","cwd":"/tmp/p","tool_name":"bash","tool_input":{"command":"rm -rf build"}}}"#

    private static func cancel(agent: String, id: String = id) -> String {
        #"{"v":1,"mode":"cancel","agent":"\#(agent)","id":"\#(id)","pid":\#(getpid()),"event":{}}"#
    }

    /// Opens a raw connection and writes one line without closing it.
    private func open(_ path: String, _ line: String) throws -> Int32 {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        try #require(fd >= 0)
        var address = try #require(UnixSocket.address(path))
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        try #require(connected == 0)
        let text = line + "\n"
        _ = text.withCString { write(fd, $0, strlen($0)) }
        return fd
    }

    private func start(_ dir: AgentTempDir) throws -> (AgentSocketServer, AgentServerSpy) {
        let spy = AgentServerSpy()
        let server = AgentSocketServer(path: dir.path("a.sock"), peerAllowed: { $0 == getuid() })
        try server.start { spy.handle($0) }
        return (server, spy)
    }

    @Test func aCancelFromTheSameAgentDropsThePendingQuestion() async throws {
        let dir = try AgentTempDir()
        let (server, spy) = try start(dir)
        defer { server.stop() }
        let held = try open(dir.path("a.sock"), Self.ompPermission)
        defer { close(held) }
        await spy.wait(10) { spy.messages.count == 1 }
        try #require(spy.messages.first?.mode == .permission)
        close(try open(dir.path("a.sock"), Self.cancel(agent: "omp")))
        await spy.wait(10) { spy.closed == [Self.id] }
        #expect(spy.closed == [Self.id])
    }

    @Test func aCancelFromAnotherAgentOrForAnUnknownIdChangesNothing() async throws {
        let dir = try AgentTempDir()
        let (server, spy) = try start(dir)
        defer { server.stop() }
        let held = try open(dir.path("a.sock"), Self.ompPermission)
        defer { close(held) }
        await spy.wait(10) { spy.messages.count == 1 }
        close(try open(dir.path("a.sock"), Self.cancel(agent: "opencode")))
        close(try open(dir.path("a.sock"), Self.cancel(agent: "omp", id: String(repeating: "cd", count: 16))))
        try await Task.sleep(for: .milliseconds(500))
        #expect(spy.closed.isEmpty)
        #expect(spy.messages.count == 1)
    }

    /// A plugin never half-closes: when it lets a request go (its timeout, the harness unloading
    /// it), the connection simply ends, and the notch drops the question.
    @Test func aPluginThatClosesItsRequestDropsTheQuestion() async throws {
        let dir = try AgentTempDir()
        let (server, spy) = try start(dir)
        defer { server.stop() }
        let held = try open(dir.path("a.sock"), Self.ompPermission)
        await spy.wait(10) { spy.messages.count == 1 }
        close(held)
        await spy.wait(10) { spy.closed == [Self.id] }
        #expect(spy.closed == [Self.id])
    }

    /// The bridge half-closes after its line and keeps waiting for the answer.
    @Test func theBridgesHalfCloseKeepsTheQuestion() async throws {
        let dir = try AgentTempDir()
        let (server, spy) = try start(dir)
        defer { server.stop() }
        let claude = Self.ompPermission.replacingOccurrences(of: #""agent":"omp""#, with: #""agent":"claude""#)
        let held = try open(dir.path("a.sock"), claude)
        defer { close(held) }
        await spy.wait(10) { spy.messages.count == 1 }
        shutdown(held, SHUT_WR)
        try await Task.sleep(for: .milliseconds(500))
        #expect(spy.closed.isEmpty)
    }
}

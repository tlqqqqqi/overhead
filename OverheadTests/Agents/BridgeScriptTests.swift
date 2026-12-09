import Darwin
import Foundation
import Testing
@testable import Overhead

/// A one-shot raw socket peer: takes the bridge's single line, then answers with `reply(line)`.
/// It stands in for the app, so these tests do not depend on the app's decoder.
final class FakeAgentSocket: @unchecked Sendable {
    private let lock = NSLock()
    private var received: String?
    private let fd: Int32

    init(path: String, reply: @escaping @Sendable (String) -> String?) throws {
        let (fd, _) = try #require(UnixSocket.listen(path: path))
        self.fd = fd
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) & ~O_NONBLOCK)
        Thread { [self] in
            let client = accept(fd, nil, nil)
            guard client >= 0 else { return }
            var bytes: [UInt8] = []
            var byte: UInt8 = 0
            while read(client, &byte, 1) == 1, byte != 10 { bytes.append(byte) }
            let line = String(decoding: bytes, as: UTF8.self)
            lock.withLock { received = line }
            if let answer = reply(line) {
                _ = answer.withCString { write(client, $0, strlen($0)) }
            }
            close(client)
        }.start()
    }

    var line: String? { lock.withLock { received } }
    var envelope: [String: Any]? {
        guard let line, let data = line.data(using: .utf8) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }
    func stop() { close(fd) }

    static func id(in line: String) -> String {
        guard let data = line.data(using: .utf8),
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let id = object["id"] as? String else { return "" }
        return id
    }
}

struct BridgeScriptTests {
    private func environment(_ dir: AgentTempDir, timeout: Int = 60, extra: [String: String] = [:]) -> [String: String] {
        ["OVERHEAD_AGENTS_SOCKET": dir.path("a.sock"), "OVERHEAD_BRIDGE_TIMEOUT": "\(timeout)", "HOME": dir.url.path]
            .merging(extra) { _, new in new }
    }

    private func run(_ kind: String, answer: String, extra: [String: String] = [:]) async throws -> (AgentScriptRun, [String: Any]?) {
        let dir = try AgentTempDir()
        let socket = try FakeAgentSocket(path: dir.path("a.sock")) { "\(FakeAgentSocket.id(in: $0)) \(answer)\n" }
        defer { socket.stop() }
        let result = try await runAgentScript("overhead-bridge", ["permission", kind], stdin: agentPermissionEvent, environment: environment(dir, extra: extra))
        return (result, socket.envelope)
    }

    static let printers: [(kind: String, allow: String, deny: String)] = [
        ("claude", agentAllowOutput, agentDenyOutput),
        ("codex", agentAllowOutput, agentDenyOutput),
        ("devin", #"{"decision":"approve"}"# + "\n", #"{"decision":"block","reason":"Denied from Overhead"}"# + "\n"),
        ("copilot", #"{"behavior":"allow"}"# + "\n", #"{"behavior":"deny","message":"Denied from Overhead"}"# + "\n"),
        ("antigravity", #"{"decision":"auto_approve"}"# + "\n", #"{"decision":"deny","reason":"Denied from Overhead"}"# + "\n"),
    ]

    @Test(arguments: printers.map(\.kind))
    func eachKindPrintsItsOwnAllowAndDeny(kind: String) async throws {
        let printer = try #require(Self.printers.first { $0.kind == kind })
        let (allow, envelope) = try await run(kind, answer: "allow")
        #expect(allow.status == 0)
        #expect(allow.output == printer.allow)
        #expect(envelope?["agent"] as? String == kind)
        #expect(envelope?["mode"] as? String == "permission")
        let (deny, _) = try await run(kind, answer: "deny")
        #expect(deny.status == 0)
        #expect(deny.output == printer.deny)
    }

    @Test(arguments: ["devin", "copilot", "antigravity"])
    func wrongIdMalformedAndSilenceMeanNoDecision(kind: String) async throws {
        for reply in ["0123456789abcdef0123456789abcdef allow\n", "allow\n", "{\"decision\":\"approve\"}\n", ""] {
            let dir = try AgentTempDir()
            let socket = try FakeAgentSocket(path: dir.path("a.sock")) { _ in reply }
            let result = try await runAgentScript("overhead-bridge", ["permission", kind], stdin: agentPermissionEvent, environment: environment(dir, timeout: 2))
            socket.stop()
            #expect(result.status == 0)
            #expect(result.output.isEmpty, "reply \(reply)")
        }
    }

    @Test func noSocketMeansNoDecisionForTheNewKinds() async throws {
        for kind in ["devin", "copilot", "antigravity"] {
            let dir = try AgentTempDir()
            let result = try await runAgentScript("overhead-bridge", ["permission", kind], stdin: agentPermissionEvent, environment: environment(dir))
            #expect(result.status == 0)
            #expect(result.output.isEmpty)
        }
    }

    @Test func claudeUnderDevinBecomesDevinWithItsProjectAsCwd() async throws {
        let (result, envelope) = try await run("claude", answer: "allow", extra: ["DEVIN_PROJECT_DIR": "/tmp/devin \"proj\""])
        #expect(result.output == #"{"decision":"approve"}"# + "\n")
        #expect(envelope?["agent"] as? String == "devin")
        #expect(envelope?["cwd"] as? String == "/tmp/devin \"proj\"")
    }

    @Test func withoutDevinTheCwdIsTheWorkingDirectory() async throws {
        let (result, envelope) = try await run("claude", answer: "allow", extra: ["PWD": "/tmp"])
        #expect(result.output == agentAllowOutput)
        #expect(envelope?["agent"] as? String == "claude")
        let cwd = try #require(envelope?["cwd"] as? String)
        #expect(!cwd.isEmpty)
        #expect(envelope?["event"] is [String: Any])
    }

    /// Antigravity requires a decision from a PreToolUse hook: "allow" hands the call on to its
    /// own policy (never an approval), with or without Overhead running.
    @Test func antigravityPreToolUseEventsHandTheCallOnToItsPolicy() async throws {
        let pre = #"{"hookEventName": "PreToolUse","toolCall":{"id":"t1","name":"run_command","args":{}},"conversationId":"c1"}"#
        let start = #"{"hookEventName":"SessionStart","conversationId":"c1"}"#
        for socketUp in [false, true] {
            let dir = try AgentTempDir()
            let socket = socketUp ? try FakeAgentSocket(path: dir.path("a.sock")) { _ in "" } : nil
            defer { socket?.stop() }
            let preRun = try await runAgentScript("overhead-bridge", ["event", "antigravity"], stdin: pre, environment: environment(dir))
            #expect(preRun.status == 0)
            #expect(preRun.output == #"{"decision":"allow"}"# + "\n")
            let startRun = try await runAgentScript("overhead-bridge", ["event", "antigravity"], stdin: start, environment: environment(dir))
            #expect(startRun.output.isEmpty)
            let claudeRun = try await runAgentScript("overhead-bridge", ["event", "claude"], stdin: pre, environment: environment(dir))
            #expect(claudeRun.output.isEmpty)
        }
    }

    @Test func anUnknownKindSendsNothing() async throws {
        let dir = try AgentTempDir()
        let socket = try FakeAgentSocket(path: dir.path("a.sock")) { "\(FakeAgentSocket.id(in: $0)) allow\n" }
        let result = try await runAgentScript("overhead-bridge", ["permission", "gemini"], stdin: agentPermissionEvent, environment: environment(dir))
        socket.stop()
        #expect(result.status == 0)
        #expect(result.output.isEmpty)
        #expect(socket.line == nil)
    }
}

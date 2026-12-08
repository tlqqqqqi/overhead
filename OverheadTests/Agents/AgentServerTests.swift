import Darwin
import Foundation
import Testing
@testable import Overhead

/// Runs a shipped script with `/bin/sh` and the given stdin, off the main actor.
struct AgentScriptRun {
    var output: String
    var status: Int32
}

func runAgentScript(
    _ name: String,
    _ arguments: [String],
    stdin: String,
    environment: [String: String]
) async throws -> AgentScriptRun {
    let script = try #require(Bundle.main.path(forResource: name, ofType: "sh"), "\(name).sh is not in the app bundle")
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/sh")
    process.arguments = [script] + arguments
    process.environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin"].merging(environment) { _, new in new }
    let input = Pipe(), output = Pipe()
    process.standardInput = input
    process.standardOutput = output
    process.standardError = FileHandle.nullDevice
    try Task.checkCancellation()
    // Waits for the exit itself: an AsyncStream wait ended early on cancellation, and reading
    // the status of a still-running process raises and kills the test process. A cancelled
    // run stops the script and throws instead.
    try await withTaskCancellationHandler {
        try await withCheckedThrowingContinuation { (exited: CheckedContinuation<Void, Error>) in
            process.terminationHandler = { _ in exited.resume() }
            do {
                try process.run()
            } catch {
                exited.resume(throwing: error)
                return
            }
            // A script that exits before reading stdin must not take the test process down.
            let writer = input.fileHandleForWriting
            _ = fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1)
            try? writer.write(contentsOf: Data(stdin.utf8))
            try? writer.close()
        }
    } onCancel: {
        if process.isRunning { process.terminate() }
    }
    try Task.checkCancellation()
    let data = output.fileHandleForReading.readDataToEndOfFile()
    return AgentScriptRun(output: String(decoding: data, as: UTF8.self), status: process.terminationStatus)
}

/// A temporary directory removed when the test ends. Short, since socket paths are limited.
final class AgentTempDir {
    let url: URL
    init() throws {
        url = URL(fileURLWithPath: "/tmp").appendingPathComponent("ovh-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }
    deinit { try? FileManager.default.removeItem(at: url) }
    func path(_ name: String) -> String { url.appendingPathComponent(name).path }
}

@MainActor
final class AgentServerSpy {
    var messages: [HookMessage] = []
    var closed: [String] = []

    func handle(_ event: AgentServerEvent) {
        switch event {
        case .message(let message): messages.append(message)
        case .closed(let id): closed.append(id)
        }
    }

    /// Waits on the main actor (letting deliveries through) until `condition` holds. Generous:
    /// under the full suite, starting the bridge's processes alone has taken over 5 seconds.
    /// Wide on purpose (#28): under the full suite's load a script start can lag well past 30 s.
    func wait(_ seconds: Double = 120, until condition: () -> Bool) async {
        let deadline = Date().addingTimeInterval(seconds)
        while !condition(), Date() < deadline {
            try? await Task.sleep(for: .milliseconds(10))
        }
    }
}

let agentPermissionEvent = #"""
{"session_id":"abc","transcript_path":"/tmp/t.jsonl","cwd":"/tmp/project","hook_event_name":"PermissionRequest","tool_name":"Bash","tool_input":{"command":"npm test","description":"Run tests"}}
"""#

let agentAllowOutput = #"{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"allow"}}}"# + "\n"
let agentDenyOutput = #"{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"deny","message":"Denied from Overhead"}}}"# + "\n"

@MainActor
struct AgentServerTests {
    /// The bridge's deadline outlasts a slow start under the full suite, so a request is still
    /// waiting when the test answers it.
    private func environment(_ dir: AgentTempDir, timeout: Int = 60) -> [String: String] {
        ["OVERHEAD_AGENTS_SOCKET": dir.path("a.sock"), "OVERHEAD_BRIDGE_TIMEOUT": "\(timeout)", "HOME": dir.url.path]
    }

    private func start(_ dir: AgentTempDir, peerAllowed: @escaping @Sendable (uid_t) -> Bool = { $0 == getuid() }) throws -> (AgentSocketServer, AgentServerSpy) {
        let spy = AgentServerSpy()
        let server = AgentSocketServer(path: dir.path("a.sock"), peerAllowed: peerAllowed)
        try server.start { spy.handle($0) }
        return (server, spy)
    }

    @Test func theSocketIsPrivateToTheUser() throws {
        let dir = try AgentTempDir()
        let (server, _) = try start(dir)
        defer { server.stop() }
        var info = stat()
        #expect(stat(dir.path("a.sock"), &info) == 0)
        #expect(info.st_mode & 0o777 == 0o600)
    }

    @Test func aRequestRoundTripsToAllow() async throws {
        let dir = try AgentTempDir()
        let (server, spy) = try start(dir)
        defer { server.stop() }
        let env = environment(dir)
        async let run = runAgentScript("overhead-bridge", ["permission", "claude"], stdin: agentPermissionEvent, environment: env)
        await spy.wait { !spy.messages.isEmpty }
        let message = try #require(spy.messages.first)
        #expect(message.mode == .permission)
        #expect(message.agent == .claude)
        #expect(message.event == "PermissionRequest")
        #expect(message.sessionId == "abc")
        #expect(message.toolSummary == "npm test")
        #expect(message.pid > 1)
        server.answer(message.requestId, .allow)
        let result = try await run
        #expect(result.status == 0)
        #expect(result.output == agentAllowOutput)
    }

    /// A second Overhead took the socket over; the first one quitting must not remove it.
    @Test func stoppingAServerWhoseSocketWasTakenOverLeavesTheNewOneServing() async throws {
        let dir = try AgentTempDir()
        let (first, _) = try start(dir)
        let (second, spy) = try start(dir)
        defer { second.stop() }
        first.stop()
        var info = stat()
        #expect(stat(dir.path("a.sock"), &info) == 0)
        let env = environment(dir)
        async let run = runAgentScript("overhead-bridge", ["permission", "claude"], stdin: agentPermissionEvent, environment: env)
        await spy.wait { !spy.messages.isEmpty }
        let message = try #require(spy.messages.first)
        second.answer(message.requestId, .allow)
        let result = try await run
        #expect(result.output == agentAllowOutput)
    }

    @Test func aDenyReachesTheAgentWithAReason() async throws {
        let dir = try AgentTempDir()
        let (server, spy) = try start(dir)
        defer { server.stop() }
        let env = environment(dir)
        async let run = runAgentScript("overhead-bridge", ["permission", "codex"], stdin: agentPermissionEvent, environment: env)
        await spy.wait { !spy.messages.isEmpty }
        let message = try #require(spy.messages.first)
        #expect(message.agent == .codex)
        server.answer(message.requestId, .deny)
        let result = try await run
        #expect(result.output == agentDenyOutput)
    }

    @Test func noListenerMeansNoDecision() async throws {
        let dir = try AgentTempDir()
        let result = try await runAgentScript("overhead-bridge", ["permission", "claude"], stdin: agentPermissionEvent, environment: environment(dir))
        #expect(result.status == 0)
        #expect(result.output.isEmpty)
    }

    @Test func aStaleSocketFileMeansNoDecision() async throws {
        let dir = try AgentTempDir()
        let (server, _) = try start(dir)
        server.stop()
        // A crashed app leaves the file behind; stop() removes it, so recreate one unbound.
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        defer { close(fd) }
        _ = UnixSocket.bind(fd, path: dir.path("a.sock"))
        let result = try await runAgentScript("overhead-bridge", ["permission", "claude"], stdin: agentPermissionEvent, environment: environment(dir))
        #expect(result.status == 0)
        #expect(result.output.isEmpty)
    }

    @Test func aWrongPeerGetsNoDecisionAndIsNeverSeen() async throws {
        let dir = try AgentTempDir()
        let (server, spy) = try start(dir) { _ in false }
        defer { server.stop() }
        let result = try await runAgentScript("overhead-bridge", ["permission", "claude"], stdin: agentPermissionEvent, environment: environment(dir))
        #expect(result.status == 0)
        #expect(result.output.isEmpty)
        #expect(spy.messages.isEmpty)
    }

    @Test func aMalformedMessageGetsNoDecision() async throws {
        let dir = try AgentTempDir()
        let (server, spy) = try start(dir)
        defer { server.stop() }
        let result = try await runAgentScript("overhead-bridge", ["permission", "claude"], stdin: "{not json", environment: environment(dir))
        #expect(result.status == 0)
        #expect(result.output.isEmpty)
        #expect(spy.messages.isEmpty)
    }

    @Test func aMalformedOrMismatchedReplyIsNoDecision() async throws {
        for reply in ["0123456789abcdef0123456789abcdef allow\n", "allow\n", "{\"behavior\":\"allow\"}\n"] {
            let dir = try AgentTempDir()
            let (fd, _) = try #require(UnixSocket.listen(path: dir.path("a.sock")))
            _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) & ~O_NONBLOCK)
            let responder = Thread {
                let client = accept(fd, nil, nil)
                var byte: UInt8 = 0
                while read(client, &byte, 1) == 1, byte != 10 {}
                _ = reply.withCString { write(client, $0, strlen($0)) }
                close(client)
            }
            responder.start()
            let result = try await runAgentScript("overhead-bridge", ["permission", "claude"], stdin: agentPermissionEvent, environment: environment(dir))
            close(fd)
            #expect(result.status == 0)
            #expect(result.output.isEmpty, "reply \(reply)")
        }
    }

    @Test func theBridgeGivesUpAtItsDeadline() async throws {
        let dir = try AgentTempDir()
        let (server, spy) = try start(dir)
        defer { server.stop() }
        let started = Date()
        let result = try await runAgentScript("overhead-bridge", ["permission", "claude"], stdin: agentPermissionEvent, environment: environment(dir, timeout: 1))
        #expect(result.output.isEmpty)
        // Well short of the 60-second default: the bridge used its own 1-second deadline.
        #expect(Date().timeIntervalSince(started) < 30)
        let id = try #require(spy.messages.first?.requestId)
        await spy.wait { spy.closed == [id] }
        #expect(spy.closed == [id])
    }

    @Test func twoRequestsAtOnceAreAnsweredSeparately() async throws {
        let dir = try AgentTempDir()
        let (server, spy) = try start(dir)
        defer { server.stop() }
        let env = environment(dir)
        async let first = runAgentScript("overhead-bridge", ["permission", "claude"], stdin: agentPermissionEvent, environment: env)
        async let second = runAgentScript("overhead-bridge", ["permission", "claude"], stdin: agentPermissionEvent, environment: env)
        await spy.wait { spy.messages.count == 2 }
        // A soft expectation here let a slow run index past the end and crash the test process.
        try #require(spy.messages.count == 2)
        let ids = spy.messages.map(\.requestId)
        #expect(Set(ids).count == 2)
        server.answer(ids[0], .allow)
        server.answer(ids[1], .deny)
        let outputs = Set([try await first.output, try await second.output])
        #expect(outputs == [agentAllowOutput, agentDenyOutput])
    }

    @Test func aDismissedRequestEndsWithNoDecision() async throws {
        let dir = try AgentTempDir()
        let (server, spy) = try start(dir)
        defer { server.stop() }
        let env = environment(dir)
        async let run = runAgentScript("overhead-bridge", ["permission", "claude"], stdin: agentPermissionEvent, environment: env)
        await spy.wait { !spy.messages.isEmpty }
        server.dismiss(try #require(spy.messages.first?.requestId))
        #expect(try await run.output.isEmpty)
    }

    @Test func aCancelledRunStopsTheScriptAndThrows() async throws {
        let dir = try AgentTempDir()
        let (server, spy) = try start(dir)
        defer { server.stop() }
        let env = environment(dir)
        let run = Task { try await runAgentScript("overhead-bridge", ["permission", "claude"], stdin: agentPermissionEvent, environment: env) }
        await spy.wait { !spy.messages.isEmpty }
        try #require(!spy.messages.isEmpty)
        run.cancel()
        // A failed expectation cancels an `async let` run the same way; that read a running
        // process's status and crashed the test process.
        await #expect(throws: CancellationError.self) { try await run.value }
    }

    @Test func anEventIsDeliveredAndTheBridgeExitsAtOnce() async throws {
        let dir = try AgentTempDir()
        let (server, spy) = try start(dir)
        defer { server.stop() }
        let event = #"{"session_id":"abc","cwd":"/tmp/p","hook_event_name":"PreToolUse","tool_name":"Edit","tool_use_id":"t1","tool_input":{"file_path":"/tmp/p/App.swift"}}"#
        let started = Date()
        let result = try await runAgentScript("overhead-bridge", ["event", "claude"], stdin: event, environment: environment(dir))
        #expect(result.output.isEmpty)
        // Well short of the 60-second permission deadline: an event never waits for a reply.
        #expect(Date().timeIntervalSince(started) < 30)
        await spy.wait { !spy.messages.isEmpty }
        let message = try #require(spy.messages.first)
        #expect(message.mode == .event)
        #expect(message.toolSummary == "App.swift")
        #expect(message.toolUseId == "t1")
    }

    @Test func aPrettyPrintedEventStillArrives() async throws {
        let dir = try AgentTempDir()
        let (server, spy) = try start(dir)
        defer { server.stop() }
        let event = "{\n  \"session_id\": \"abc\",\n  \"cwd\": \"/tmp/p\",\n  \"hook_event_name\": \"Stop\"\n}\n"
        _ = try await runAgentScript("overhead-bridge", ["event", "claude"], stdin: event, environment: environment(dir))
        await spy.wait { !spy.messages.isEmpty }
        #expect(spy.messages.first?.event == "Stop")
    }

    @Test func anUnknownModeOrAgentSendsNothing() async throws {
        let dir = try AgentTempDir()
        let (server, spy) = try start(dir)
        defer { server.stop() }
        for args in [["allow", "claude"], ["permission", "cursor"], []] {
            let result = try await runAgentScript("overhead-bridge", args, stdin: agentPermissionEvent, environment: environment(dir))
            #expect(result.output.isEmpty)
            #expect(result.status == 0)
        }
        try? await Task.sleep(for: .milliseconds(200))
        #expect(spy.messages.isEmpty)
    }
}

struct AgentHookMessageDecodeTests {
    private func line(_ text: String) -> Data { Data(text.utf8) }
    private let id = "0123456789abcdef0123456789abcdef"

    @Test func aWellFormedLineDecodes() {
        let message = HookMessage.decode(line(#"{"v":1,"mode":"event","agent":"codex","id":"\#(id)","pid":42,"event":{"session_id":"s","cwd":"/a/b","hook_event_name":"UserPromptSubmit","prompt":"Do it"}}"#))
        #expect(message?.agent == .codex)
        #expect(message?.prompt == "Do it")
        #expect(message?.cwd == "/a/b")
    }

    @Test func outOfShapeLinesAreRejected() {
        let event = #"{"session_id":"s","hook_event_name":"PermissionRequest","tool_name":"Bash"}"#
        let bad = [
            #"{"v":2,"mode":"event","agent":"claude","id":"\#(id)","pid":42,"event":\#(event)}"#,
            #"{"v":1,"mode":"other","agent":"claude","id":"\#(id)","pid":42,"event":\#(event)}"#,
            #"{"v":1,"mode":"event","agent":"cursor","id":"\#(id)","pid":42,"event":\#(event)}"#,
            #"{"v":1,"mode":"event","agent":"claude","id":"short","pid":42,"event":\#(event)}"#,
            #"{"v":1,"mode":"event","agent":"claude","id":"\#(id)","pid":1,"event":\#(event)}"#,
            #"{"v":1,"mode":"event","agent":"claude","id":"\#(id)","pid":42,"event":{"hook_event_name":"Stop"}}"#,
            #"{"v":1,"mode":"permission","agent":"claude","id":"\#(id)","pid":42,"event":{"session_id":"s","hook_event_name":"Stop"}}"#,
            "[]", "",
        ]
        for text in bad { #expect(HookMessage.decode(line(text)) == nil, "\(text)") }
    }

    @Test func aBashRequestKeepsItsWholeCommandAndDescription() throws {
        let long = String(repeating: "a", count: 400)
        let event = #"{"session_id":"s","hook_event_name":"PermissionRequest","tool_name":"Bash","tool_input":{"command":"cd /x &&\n  echo \#(long)","description":"Print a long line"}}"#
        let message = try #require(HookMessage.decode(line(#"{"v":1,"mode":"permission","agent":"claude","id":"\#(id)","pid":42,"event":\#(event)}"#)))
        #expect(message.toolDetail == "cd /x &&\n  echo \(long)")
        #expect(message.toolDescription == "Print a long line")
        #expect(message.toolSummary?.hasSuffix("...") == true)
    }

    @Test func otherToolsDetailTheirFullPathAndHaveNoDescription() throws {
        #expect(HookMessage.detail(tool: "Write", input: ["file_path": "/x/y/Main.swift"]) == "/x/y/Main.swift")
        #expect(HookMessage.detail(tool: "Mystery", input: nil) == nil)
        #expect(HookMessage.description(tool: "Task", input: ["description": "Explore"]) == nil)
        #expect(HookMessage.description(tool: "Bash", input: ["command": "ls", "description": "  "]) == nil)
    }

    @Test func summariesNameWhatTheToolTouches() {
        #expect(HookMessage.summary(tool: "Bash", input: ["command": "git status\n  --short"]) == "git status   --short")
        #expect(HookMessage.summary(tool: "Write", input: ["file_path": "/x/y/Main.swift"]) == "Main.swift")
        #expect(HookMessage.summary(tool: "WebFetch", input: ["url": "https://example.com"]) == "https://example.com")
        #expect(HookMessage.summary(tool: "Mystery", input: ["n": 1]) == "Mystery")
        #expect(HookMessage.summary(tool: "Mystery", input: nil) == "Mystery")
    }
}

import Foundation
import Testing
@testable import Overhead

/// The real `Process` boundary, with `/bin/sh` standing in for the adapter: no other app, no
/// network.
@MainActor
struct FoundationLineProcessTests {
    private final class Record {
        var lines: [String] = []
        var exit: ProcessExit?
        var linesAtExit: Int?
        var errorOutput = ""
    }

    private func run(_ script: String, terminateAfterLaunch: Bool = false) async throws -> Record {
        let record = Record()
        let process = FoundationLineProcess()
        try process.launch(
            executable: URL(filePath: "/bin/sh"),
            arguments: ["-c", script],
            onLine: { record.lines.append($0) },
            onExit: {
                record.exit = $0
                record.linesAtExit = record.lines.count
                record.errorOutput = process.errorOutput
            }
        )
        if terminateAfterLaunch { process.terminate() }
        for _ in 0..<200 where record.exit == nil {
            try await Task.sleep(for: .milliseconds(25))
        }
        // Lines read just before the exit land on the main queue right after it.
        try await Task.sleep(for: .milliseconds(50))
        return record
    }

    @Test func linesArriveInOrderAndTheExitStatusIsReported() async throws {
        let record = try await run(#"printf 'one\ntw'; sleep 0.1; printf 'o\n\nthree\n'; echo oops >&2; exit 3"#)
        #expect(record.lines == ["one", "two", "three"])
        #expect(record.exit == .exited(3))
    }

    @Test func terminateEndsItWithASignal() async throws {
        let record = try await run("sleep 10", terminateAfterLaunch: true)
        #expect(record.exit == .signalled(15))
    }

    @Test func everyLineArrivesBeforeTheExit() async throws {
        let record = try await run(#"i=0; while [ $i -lt 2000 ]; do echo "line $i"; i=$((i+1)); done; exit 0"#)
        #expect(record.linesAtExit == 2000)
        #expect(record.lines.last == "line 1999")
    }

    /// The descriptors this test process holds open.
    private static func openDescriptors() throws -> Int {
        try FileManager.default.contentsOfDirectory(atPath: "/dev/fd").count
    }

    /// Runs `count` short children the way `AdapterSource.runOnce` does: the exit handler keeps
    /// the process, to read its error output. Answers how many of them are still alive.
    private func runLikeTheAdapter(count: Int, endsWithParent: Bool) async throws -> Int {
        final class Weak { weak var process: FoundationLineProcess? }
        var alive: [Weak] = []
        var exits = 0
        for _ in 0..<count {
            let process = FoundationLineProcess(endsWithParent: endsWithParent)
            let ref = Weak()
            ref.process = process
            alive.append(ref)
            try process.launch(
                executable: URL(filePath: "/bin/sh"),
                arguments: ["-c", "echo line; echo err >&2"],
                onLine: { _ in },
                onExit: { [process] _ in
                    _ = process.errorOutput
                    exits += 1
                }
            )
        }
        for _ in 0..<400 where exits < count {
            try await Task.sleep(for: .milliseconds(25))
        }
        try await Task.sleep(for: .milliseconds(200))
        #expect(exits == count)
        return alive.filter { $0.process != nil }.count
    }

    @Test(arguments: [false, true])
    func aFinishedRunIsFreedAndClosesItsPipes(endsWithParent: Bool) async throws {
        // Warm up Foundation's own descriptors before counting.
        _ = try await runLikeTheAdapter(count: 1, endsWithParent: endsWithParent)
        let before = try Self.openDescriptors()
        let alive = try await runLikeTheAdapter(count: 20, endsWithParent: endsWithParent)
        #expect(alive == 0)
        // Twenty leaked runs held sixty pipe ends; the slack covers other tests running
        // children at the same time.
        #expect(try Self.openDescriptors() - before < 30)
    }

    /// Review: a launch that fails keeps nothing alive either.
    @Test func aFailedLaunchIsFreed() throws {
        final class Weak { weak var process: FoundationLineProcess? }
        let ref = Weak()
        do {
            let process = FoundationLineProcess()
            ref.process = process
            #expect(throws: (any Error).self) {
                try process.launch(
                    executable: URL(filePath: "/nonexistent/adapter"),
                    arguments: [],
                    onLine: { _ in },
                    onExit: { [process] _ in _ = process.errorOutput }
                )
            }
        }
        #expect(ref.process == nil)
    }

    @Test func theTailOfTheErrorOutputIsKept() async throws {
        let record = try await run(#"echo first >&2; echo 'Failed to load framework' >&2; exit 1"#)
        #expect(record.exit == .exited(1))
        #expect(record.errorOutput.contains("Failed to load framework"))
    }
}

import Darwin
import Foundation
import Testing
@testable import Overhead

/// A perl stream left behind by an app that died is ended at the next start.
struct StaleStreamReaperTests {
    private let script = URL(filePath: "/Applications/Overhead.app/Contents/Resources/mediaremote-adapter.pl")

    private final class Kills: @unchecked Sendable { var pids: [pid_t] = [] }

    private func make(arguments: @escaping @Sendable (pid_t) -> [String]?) -> (StaleStreamReaper, Kills, URL) {
        let kills = Kills()
        let file = temporaryDirectory().appending(path: "stream.pid")
        let reaper = StaleStreamReaper(
            pidFile: file, script: script, arguments: arguments, kill: { kills.pids.append($0) }
        )
        return (reaper, kills, file)
    }

    @Test func aRecordedStreamThatStillRunsIsEnded() {
        let (reaper, kills, file) = make { pid in
            pid == 4242 ? ["/usr/bin/perl", script.path, "/x/MediaRemoteAdapter.framework", "stream", "--micros"] : nil
        }
        reaper.record(4242)
        reaper.reapStale()
        #expect(kills.pids == [4242])
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    @Test func aReusedPidOfAnotherProgramIsLeftAlone() {
        let (reaper, kills, _) = make { _ in ["/usr/bin/perl", "/somewhere/else.pl", "stream"] }
        reaper.record(4242)
        reaper.reapStale()
        #expect(kills.pids.isEmpty)
    }

    @Test func aGonePidOrNoFileDoesNothing() {
        let (reaper, kills, _) = make { _ in nil }
        reaper.reapStale()
        reaper.record(4242)
        reaper.reapStale()
        #expect(kills.pids.isEmpty)
    }

    @Test func aCleanStopForgetsThePid() {
        let (reaper, kills, file) = make { _ in ["/usr/bin/perl", script.path, "stream"] }
        reaper.record(4242)
        reaper.clear()
        #expect(!FileManager.default.fileExists(atPath: file.path))
        reaper.reapStale()
        #expect(kills.pids.isEmpty)
    }

    /// The real sysctl reader, on this test process itself.
    @Test func theArgumentsOfARunningProcessCanBeRead() throws {
        let arguments = try #require(ProcessArguments.of(getpid()))
        #expect(arguments.first == CommandLine.arguments.first)
        #expect(ProcessArguments.of(-1) == nil)
    }
}

@MainActor
struct AdapterSourceReaperTests {
    @Test func startEndsAStaleStreamAndRecordsTheNewOne() {
        final class Kills: @unchecked Sendable { var pids: [pid_t] = [] }
        let kills = Kills()
        let script = URL(filePath: "/tmp/overhead-test/adapter.pl")
        let file = temporaryDirectory().appending(path: "stream.pid")
        let reaper = StaleStreamReaper(
            pidFile: file, script: script,
            arguments: { _ in ["/usr/bin/perl", script.path, "fw", "stream"] },
            kill: { kills.pids.append($0) }
        )
        reaper.record(111)
        let process = FakeLineProcess()
        process.pid = 222
        let source = AdapterSource(
            script: script, framework: URL(filePath: "/tmp/overhead-test/Adapter.framework"),
            fileExists: { _ in true }, makeProcess: { process }, scheduler: SchedulerSpy(), clock: { 0 },
            reaper: reaper
        )
        source.start { _ in }
        #expect(kills.pids == [111])
        #expect((try? String(contentsOf: file, encoding: .utf8)) == "222")
        source.stop()
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }
}

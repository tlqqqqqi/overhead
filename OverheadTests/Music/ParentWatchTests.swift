import Darwin
import Foundation
import Testing
@testable import Overhead

/// A helper started through `ParentWatch` ends with the process that started it, however that
/// process ends. `/bin/sleep` stands in for the adapter.
@MainActor
struct ParentWatchTests {
    private func isAlive(_ pid: pid_t) -> Bool { kill(pid, 0) == 0 || errno == EPERM }

    private func waitUntilGone(_ pid: pid_t, seconds: Double = 2) async throws -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if !isAlive(pid) { return true }
            try await Task.sleep(for: .milliseconds(50))
        }
        return !isAlive(pid)
    }

    /// A stand-in for Overhead: a perl parent that keeps the write end of the helper's stdin,
    /// prints the helper's pid and waits. It is then killed with SIGKILL.
    @Test func theHelperEndsWhenItsParentIsKilled() async throws {
        let wrapped = ParentWatch.arguments(executable: URL(filePath: "/bin/sleep"), arguments: ["60"])
        let quoted = wrapped.map { "'" + $0.replacingOccurrences(of: "'", with: "'\\''") + "'" }.joined(separator: " ")
        let parentCode = #"""
        pipe(my $r, my $w) or die; my $c = fork(); die unless defined $c;
        if ($c == 0) { close $w; open(STDIN, '<&', $r) or die; close $r; exec('/bin/sh', '-c', 'exec /usr/bin/perl ' . $ENV{WRAPPED}) or die; }
        close $r; $| = 1; print "$c\n"; sleep 60;
        """#
        let parent = Process()
        parent.executableURL = URL(filePath: "/usr/bin/perl")
        parent.arguments = ["-e", parentCode]
        parent.environment = ["WRAPPED": quoted]
        let output = Pipe()
        parent.standardOutput = output
        try parent.run()
        let line = String(decoding: output.fileHandleForReading.availableData, as: UTF8.self)
        let helper = try #require(pid_t(line.trimmingCharacters(in: .whitespacesAndNewlines)))
        try await Task.sleep(for: .milliseconds(300))
        #expect(isAlive(helper))

        kill(parent.processIdentifier, SIGKILL)
        parent.waitUntilExit()
        #expect(try await waitUntilGone(helper))
        kill(helper, SIGKILL)
    }

    /// A normal stop ends the helper and its watcher.
    @Test func stoppingTheProcessEndsTheHelperAndItsWatcher() async throws {
        let process = FoundationLineProcess(endsWithParent: true)
        var exit: ProcessExit?
        try process.launch(
            executable: URL(filePath: "/bin/sleep"), arguments: ["60"],
            onLine: { _ in }, onExit: { exit = $0 }
        )
        let helper = try #require(process.processIdentifier)
        try await Task.sleep(for: .milliseconds(300))
        let watcher = try #require(Self.children(of: helper).first)
        process.terminate()
        #expect(try await waitUntilGone(helper))
        #expect(try await waitUntilGone(watcher))
        for _ in 0..<40 where exit == nil { try await Task.sleep(for: .milliseconds(50)) }
        #expect(exit == .signalled(SIGTERM))
    }

    /// Lines still pass through the watch.
    @Test func outputStillArrives() async throws {
        let process = FoundationLineProcess(endsWithParent: true)
        var lines: [String] = []
        var exit: ProcessExit?
        try process.launch(
            executable: URL(filePath: "/bin/echo"), arguments: ["hello"],
            onLine: { lines.append($0) }, onExit: { exit = $0 }
        )
        for _ in 0..<60 where exit == nil { try await Task.sleep(for: .milliseconds(50)) }
        #expect(lines == ["hello"])
        #expect(exit == .exited(0))
    }

    private static func children(of pid: pid_t) -> [pid_t] {
        let pgrep = Process()
        pgrep.executableURL = URL(filePath: "/usr/bin/pgrep")
        pgrep.arguments = ["-P", String(pid)]
        let out = Pipe()
        pgrep.standardOutput = out
        try? pgrep.run()
        pgrep.waitUntilExit()
        return String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            .split(separator: "\n").compactMap { pid_t($0) }
    }
}

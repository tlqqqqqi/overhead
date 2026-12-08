import Darwin
import Foundation
import Testing
@testable import Overhead

/// A helper tool like nettop runs on the sampler's actor: a stalled one must not freeze it.
struct ToolRunnerTests {
    private func script(_ body: String) throws -> (URL, URL) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("overhead-tool-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("tool.sh")
        try Data("#!/bin/sh\n\(body)\n".utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return (url, directory)
    }

    @Test func aHungToolIsKilledAndReportedUnavailableWithinItsDeadline() throws {
        let (url, directory) = try script("echo $$ > \"$(dirname \"$0\")/pid\"\nexec sleep 30")
        defer { try? FileManager.default.removeItem(at: directory) }
        let started = Date()
        // Room for the shell to start and write its pid under full-suite load; the tool sleeps
        // 30 s, so returning well before that still proves the deadline killed it.
        #expect(throws: ReaderUnavailable.self) {
            try ToolRunner.run(url.path, arguments: [], deadline: 3)
        }
        #expect(Date().timeIntervalSince(started) < 10)
        let pid = Int32(String(decoding: try Data(contentsOf: directory.appendingPathComponent("pid")), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
        #expect(pid > 0)
        // Gone: kill(pid, 0) fails once the process is reaped.
        #expect(kill(pid, 0) == -1)
    }

    @Test func aToolThatFloodsItsPipeIsReadWhole() throws {
        let (url, directory) = try script("yes a | head -c 300000")
        defer { try? FileManager.default.removeItem(at: directory) }
        let data = try ToolRunner.run(url.path, arguments: [], deadline: 5)
        #expect(data.count == 300_000)
    }

    @Test func aFailingToolIsUnavailable() throws {
        let (url, directory) = try script("exit 3")
        defer { try? FileManager.default.removeItem(at: directory) }
        #expect(throws: ReaderUnavailable.self) {
            try ToolRunner.run(url.path, arguments: [], deadline: 5)
        }
    }

    /// Output that lands a second after a normal exit (a slow reader, a child finishing up)
    /// is still collected instead of being lost to a short wait.
    @Test func outputThatArrivesShortlyAfterExitIsKept() throws {
        let (url, directory) = try script("(sleep 1; echo late) &\necho early")
        defer { try? FileManager.default.removeItem(at: directory) }
        let data = try ToolRunner.run(url.path, arguments: [], deadline: 5)
        #expect(String(decoding: data, as: UTF8.self) == "early\nlate\n")
    }
}

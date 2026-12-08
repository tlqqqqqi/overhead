import Foundation
import Testing
@testable import Overhead

/// A status line input as Claude Code documents it (code.claude.com/docs/en/statusline), with
/// made-up values.
let agentStatusLineSample = #"""
{"hook_event_name":"Status","session_id":"x","cwd":"/tmp/p","model":{"id":"m","display_name":"Model"},
 "workspace":{"current_dir":"/tmp/p","project_dir":"/tmp/p"},
 "rate_limits":{"five_hour":{"used_percentage":23.5,"resets_at":2000000000},
                "seven_day":{"used_percentage":41,"resets_at":2000500000}}}
"""#

/// An `account/rateLimits/read` response as the Codex app-server protocol defines it, made-up values.
let agentCodexSample = #"""
{"id":2,"result":{"ordinaryUsageAllowed":true,"rateLimits":{"limitId":"codex","primary":{"usedPercent":12,"windowDurationMins":300,"resetsAt":2000000000},"secondary":{"usedPercent":64,"windowDurationMins":10080,"resetsAt":2000500000},"credits":null,"planType":"plus"},"rateLimitsByLimitId":null}}
"""#

struct AgentUsageParsingTests {
    private let read = Date(timeIntervalSince1970: 1_999_999_000)

    @Test func claudeStatusLineWindowsAreRead() throws {
        let usage = try #require(ClaudeStatusLine.parse(Data(agentStatusLineSample.utf8), updatedAt: read))
        #expect(usage.agent == .claude)
        #expect(usage.windows == [
            UsageWindow(label: "5 hours", usedPercent: 23.5, resetsAt: Date(timeIntervalSince1970: 2_000_000_000)),
            UsageWindow(label: "7 days", usedPercent: 41, resetsAt: Date(timeIntervalSince1970: 2_000_500_000)),
        ])
        #expect(usage.updatedAt == read)
    }

    @Test func aStatusLineWithoutRateLimitsIsUnavailable() {
        let noLimits = #"{"session_id":"x","model":{"id":"m"}}"#
        #expect(ClaudeStatusLine.parse(Data(noLimits.utf8), updatedAt: read) == nil)
        #expect(ClaudeStatusLine.parse(Data("not json".utf8), updatedAt: read) == nil)
        let oneWindow = #"{"rate_limits":{"seven_day":{"used_percentage":5,"resets_at":2000500000}}}"#
        #expect(ClaudeStatusLine.parse(Data(oneWindow.utf8), updatedAt: read)?.windows.map(\.label) == ["7 days"])
    }

    @Test func codexRateLimitsAreRead() throws {
        let usage = try #require(CodexRateLimits.parse(Data(agentCodexSample.utf8), updatedAt: read))
        #expect(usage.agent == .codex)
        #expect(usage.windows == [
            UsageWindow(label: "5 hours", usedPercent: 12, resetsAt: Date(timeIntervalSince1970: 2_000_000_000)),
            UsageWindow(label: "7 days", usedPercent: 64, resetsAt: Date(timeIntervalSince1970: 2_000_500_000)),
        ])
    }

    @Test func codexWithoutWindowsOrWithAnErrorIsUnavailable() {
        let empty = #"{"id":2,"result":{"rateLimits":{"primary":null,"secondary":null}}}"#
        let error = #"{"id":2,"error":{"code":-32600,"message":"not logged in"}}"#
        #expect(CodexRateLimits.parse(Data(empty.utf8), updatedAt: read) == nil)
        #expect(CodexRateLimits.parse(Data(error.utf8), updatedAt: read) == nil)
    }

    @Test func windowLabelsFollowTheirLength() {
        #expect(CodexRateLimits.label(minutes: 300) == "5 hours")
        #expect(CodexRateLimits.label(minutes: 60) == "1 hour")
        #expect(CodexRateLimits.label(minutes: 10080) == "7 days")
        #expect(CodexRateLimits.label(minutes: 1440) == "1 day")
        #expect(CodexRateLimits.label(minutes: 45) == "45 min")
        #expect(CodexRateLimits.label(minutes: nil) == "Window")
    }
}

struct AgentUsageStoreTests {
    private let t0 = Date(timeIntervalSince1970: 1_999_000_000)

    private func usage(_ agent: AgentKind, used: [Double], at date: Date, resets: Date? = nil) -> AgentUsage {
        AgentUsage(agent: agent, windows: used.enumerated().map {
            UsageWindow(label: "w\($0.offset)", usedPercent: $0.element, resetsAt: resets ?? date.addingTimeInterval(3600))
        }, updatedAt: date)
    }

    @Test func nothingReadIsUnavailable() {
        let store = UsageStore()
        #expect(store.state(.claude, now: t0) == .unavailable)
    }

    @Test func aFreshReadingIsCurrentAndGoesStaleAfterTenMinutes() {
        var store = UsageStore()
        let reading = usage(.claude, used: [20], at: t0)
        store.record(.claude, reading)
        #expect(store.state(.claude, now: t0.addingTimeInterval(UsageStore.staleAfter - 1)) == .current(reading))
        #expect(store.state(.claude, now: t0.addingTimeInterval(UsageStore.staleAfter + 1)) == .stale(reading))
    }

    @Test func aFailedReadKeepsTheLastReading() {
        var store = UsageStore()
        let reading = usage(.codex, used: [20], at: t0)
        store.record(.codex, reading)
        store.record(.codex, nil)
        #expect(store.state(.codex, now: t0) == .current(reading))
    }

    @Test func aWindowPastItsResetIsNotShown() {
        var store = UsageStore()
        store.record(.claude, usage(.claude, used: [90], at: t0, resets: t0.addingTimeInterval(60)))
        #expect(store.state(.claude, now: t0.addingTimeInterval(61)) == .unavailable)
    }

    @Test func theLowestLeftWindowAcrossAgentsWins() throws {
        var store = UsageStore()
        store.record(.claude, usage(.claude, used: [30, 70], at: t0))
        store.record(.codex, usage(.codex, used: [50], at: t0))
        let lowest = try #require(store.lowest(now: t0))
        #expect(lowest.agent == .claude)
        #expect(lowest.window.leftPercent == 30)
        #expect(!lowest.isStale)
    }

    @Test func theLowestIsNilWithNoReadings() {
        #expect(UsageStore().lowest(now: t0) == nil)
    }
}

struct AgentStatusLineWrapperTests {
    @Test func theOriginalOutputAndStatusPassThroughUnchangedAndTheInputIsDropped() async throws {
        let dir = try AgentTempDir()
        let original = #"printf 'orig:'; cat; printf '\n%s' "$1"; exit 3"#
        let result = try await runAgentScript(
            "overhead-statusline", [original], stdin: agentStatusLineSample,
            environment: ["OVERHEAD_USAGE_DIR": dir.url.path, "HOME": dir.url.path, "TMPDIR": dir.url.path]
        )
        #expect(result.output == "orig:" + agentStatusLineSample + "\n")
        #expect(result.status == 3)
        let dropped = try Data(contentsOf: dir.url.appendingPathComponent(ClaudeStatusLine.dropFileName))
        #expect(String(decoding: dropped, as: UTF8.self) == agentStatusLineSample)
        let attributes = try FileManager.default.attributesOfItem(atPath: dir.path(ClaudeStatusLine.dropFileName))
        #expect((attributes[.posixPermissions] as? Int) == 0o600)
    }

    @Test func withoutAnOriginalCommandItPrintsNothing() async throws {
        let dir = try AgentTempDir()
        let result = try await runAgentScript(
            "overhead-statusline", [], stdin: agentStatusLineSample,
            environment: ["OVERHEAD_USAGE_DIR": dir.url.path, "HOME": dir.url.path, "TMPDIR": dir.url.path]
        )
        #expect(result.output.isEmpty)
        #expect(result.status == 0)
        #expect(FileManager.default.fileExists(atPath: dir.path(ClaudeStatusLine.dropFileName)))
    }

    @Test func aMissingDropFolderStillShowsTheOriginalLine() async throws {
        let dir = try AgentTempDir()
        let result = try await runAgentScript(
            "overhead-statusline", ["printf ok"], stdin: agentStatusLineSample,
            environment: ["OVERHEAD_USAGE_DIR": dir.path("missing/deeper"), "HOME": dir.url.path, "TMPDIR": dir.url.path]
        )
        #expect(result.output == "ok")
        #expect(result.status == 0)
    }

    @Test func theDropFileIsReadBack() async throws {
        let dir = try AgentTempDir()
        _ = try await runAgentScript(
            "overhead-statusline", [], stdin: agentStatusLineSample,
            environment: ["OVERHEAD_USAGE_DIR": dir.url.path, "HOME": dir.url.path, "TMPDIR": dir.url.path]
        )
        let usage = ClaudeStatusLine.read(directory: dir.url)
        #expect(usage?.windows.count == 2)
    }
}

struct AgentCodexReaderTests {
    /// A stand-in `codex` that speaks just enough of the app-server protocol.
    private func fakeCodex(in dir: AgentTempDir, answer: String) throws -> String {
        let path = dir.path("codex")
        let script = """
        #!/bin/sh
        [ "$1" = app-server ] || exit 1
        while IFS= read -r line; do
            case $line in
                *'"method":"initialize"'*) printf '%s\\n' '{"id":1,"result":{"userAgent":"fake/1.0"}}' ;;
                *'"method":"account/rateLimits/read"'*) printf '%s\\n' '\(answer)' ;;
            esac
        done
        """
        try script.write(toFile: path, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: path)
        return path
    }

    @Test func theReaderAsksTheAppServerAndParsesItsAnswer() async throws {
        let dir = try AgentTempDir()
        let codex = try fakeCodex(in: dir, answer: agentCodexSample.trimmingCharacters(in: .whitespacesAndNewlines))
        // Generous: under the full suite, starting a process alone has taken over 5 seconds.
        let usage = await CodexAppServerReader(executable: codex, timeout: 30).read()
        #expect(usage?.windows.map(\.usedPercent) == [12, 64])
    }

    @Test func aSilentAppServerTimesOutAsUnavailable() async throws {
        let dir = try AgentTempDir()
        let codex = try fakeCodex(in: dir, answer: "")
        let started = Date()
        let usage = await CodexAppServerReader(executable: codex, timeout: 1).read()
        #expect(usage == nil)
        // The fake never answers or exits: returning at all means the 1-second deadline held.
        #expect(Date().timeIntervalSince(started) < 30)
    }

    @Test func aMissingCodexIsUnavailable() async throws {
        let dir = try AgentTempDir()
        #expect(await CodexAppServerReader(executable: dir.path("nope"), timeout: 1).read() == nil)
    }
}

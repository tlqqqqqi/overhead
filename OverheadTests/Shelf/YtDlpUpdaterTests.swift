import Foundation
import Testing
@testable import Overhead

/// Overhead's own yt-dlp is updated with `yt-dlp -U` at most once a day; Homebrew's
/// copy is never touched.
@MainActor
struct YtDlpUpdaterTests {
    private let ownCopy = URL(fileURLWithPath: "/support/Overhead/bin/yt-dlp")
    private let runner = FakeRunner()
    private let clock = Clock()
    private let delays = Delays()

    final class Clock {
        var now = Date(timeIntervalSince1970: 1_800_000_000)
        var stamp: Date?
    }

    @MainActor
    final class Delays {
        var pending: [(TimeInterval, @MainActor () -> Void)] = []
        func fire() {
            let due = pending
            pending = []
            for (_, work) in due { work() }
        }
    }

    private func updater(ownCopyExists: Bool = true) -> YtDlpUpdater {
        let clock = clock, delays = delays
        return YtDlpUpdater(
            ownCopy: ownCopy, runner: runner,
            isExecutable: { [ownCopy] in ownCopyExists && $0 == ownCopy.path },
            now: { clock.now },
            lastUpdate: { clock.stamp }, setLastUpdate: { clock.stamp = $0 },
            after: { delay, work in delays.pending.append((delay, work)) },
            log: { _ in }
        )
    }

    @Test func theOwnCopyIsUpdatedWithDashU() {
        let updater = updater()
        updater.updateIfDue()
        #expect(runner.runs.count == 1)
        #expect(runner.runs.first?.executable == ownCopy)
        #expect(runner.runs.first?.arguments == ["-U"])
        #expect(clock.stamp == clock.now)
        #expect(updater.isUpdating)
    }

    @Test func atMostOnceADay() async {
        let updater = updater()
        updater.updateIfDue()
        runner.runs[0].exit(0)
        await drainMain()
        #expect(!updater.isUpdating)
        clock.now += 23 * 3600
        updater.updateIfDue()
        #expect(runner.runs.count == 1)
        clock.now += 3600
        updater.updateIfDue()
        #expect(runner.runs.count == 2)
    }

    @Test func noOwnCopyMeansNoUpdate() {
        // Only Homebrew's yt-dlp: it is Homebrew's to update.
        let updater = updater(ownCopyExists: false)
        updater.updateIfDue()
        #expect(runner.runs.isEmpty)
        #expect(clock.stamp == nil)
    }

    @Test func oneUpdateAtATime() {
        let updater = updater()
        updater.updateIfDue()
        clock.now += 2 * 86400
        updater.updateIfDue()
        #expect(runner.runs.count == 1)
    }

    @Test func aHungUpdateIsStoppedAtItsTimeLimit() {
        let updater = updater()
        updater.updateIfDue()
        #expect(delays.pending.first?.0 == YtDlpUpdater.timeout)
        delays.fire()
        #expect(runner.terminated == 1)
        #expect(!updater.isUpdating)
    }

    @Test func aFailedUpdateIsQuietAndWaitsForTomorrow() async {
        let updater = updater()
        updater.updateIfDue()
        runner.runs[0].stderr("ERROR: Unable to write to /support/Overhead/bin/yt-dlp")
        runner.runs[0].exit(1)
        await drainMain()
        #expect(!updater.isUpdating)
        updater.updateIfDue()
        #expect(runner.runs.count == 1)
    }

    @Test func aRunThatCannotStartIsQuiet() {
        runner.failToLaunch = true
        let updater = updater()
        updater.updateIfDue()
        #expect(!updater.isUpdating)
    }

    @Test func aClockSetBackDoesNotBlockUpdatesForever() {
        clock.stamp = clock.now + 10 * 86400
        updater().updateIfDue()
        #expect(runner.runs.count == 1)
    }

    @Test(arguments: [
        "ERROR: [youtube] abc: Unable to extract uploader id; please report this issue on https://github.com/yt-dlp/yt-dlp/issues",
        "WARNING: [youtube] abc: nsig extraction failed: Some formats may be missing",
        "ERROR: [youtube] abc: Sign in to confirm you\u{2019}re not a bot. Use --cookies-from-browser",
        "ERROR: unable to download video data: HTTP Error 403: Forbidden",
        "ERROR: [youtube] abc: Signature extraction failed: Some formats may be missing",
    ])
    func extractorBreaksAreRecognised(_ text: String) {
        #expect(YtDlpUpdater.looksLikeExtractorBreak(text))
    }

    @Test(arguments: [
        "ERROR: [youtube] abc: Video unavailable",
        "ERROR: [Instagram] abc: Requested content is not available, rate-limit reached or login required",
        "ERROR: unable to download video data: HTTP Error 404: Not Found",
        "ERROR: [generic] Unsupported URL: https://example.com/",
        "",
    ])
    func otherFailuresAreNot(_ text: String) {
        #expect(!YtDlpUpdater.looksLikeExtractorBreak(text))
    }
}

/// Where each tool comes from and its version, for Settings.
struct ToolInventoryTests {
    private let app = "/support/Overhead/bin", brew = "/opt/homebrew/bin"

    private func source(_ name: String, _ present: Set<String>) -> ToolSource {
        ToolInventory.source(of: name, in: [app, brew, "/usr/local/bin"], appBin: app) { present.contains($0) }.source
    }

    @Test func theSourceIsTheFolderTheAppWouldUse() {
        #expect(source("yt-dlp", ["\(app)/yt-dlp", "\(brew)/yt-dlp"]) == .overhead)
        #expect(source("yt-dlp", ["\(brew)/yt-dlp"]) == .homebrew)
        #expect(source("ffmpeg", ["/usr/local/bin/ffmpeg"]) == .homebrew)
        #expect(source("ffprobe", []) == .missing)
    }

    @Test func versionsFromEachToolsOwnOutput() {
        #expect(ToolInventory.version(of: "yt-dlp", output: "2026.12.06\n") == "2026.12.06")
        #expect(ToolInventory.version(
            of: "ffmpeg", output: "ffmpeg version 9.1 Copyright (c) 2000-2026 the FFmpeg developers\nbuilt with Apple clang\n"
        ) == "9.1")
        #expect(ToolInventory.version(of: "ffprobe", output: "ffprobe version 8.0.1-tessus  https://evermeet.cx/ffmpeg/\n")
            == "8.0.1-tessus")
        #expect(ToolInventory.version(of: "ffmpeg", output: "something odd\n") == "something odd")
        #expect(ToolInventory.version(of: "yt-dlp", output: "") == nil)
    }

    @Test func eachRowSaysWhereAndWhichVersion() {
        #expect(ToolStatus(name: "yt-dlp", source: .overhead, version: "2026.12.06").detail == "Overhead's copy \u{00B7} 2026.12.06")
        #expect(ToolStatus(name: "ffmpeg", source: .homebrew, version: "9.1").detail == "Homebrew \u{00B7} 9.1")
        #expect(ToolStatus(name: "ffmpeg", source: .homebrew, version: nil).detail == "Homebrew")
        #expect(ToolStatus(name: "ffprobe", source: .missing, version: nil).detail == "Not installed")
    }

    @Test func loadingAsksEachFoundToolForItsVersion() {
        let present: Set = ["\(app)/yt-dlp", "\(brew)/ffmpeg"]
        var asked: [[String]] = []
        let statuses = ToolInventory.load(in: [app, brew], appBin: app, isExecutable: { present.contains($0) }) { tool, arguments in
            asked.append([tool.path] + arguments)
            return tool.lastPathComponent == "yt-dlp" ? "2026.12.06\n" : "ffmpeg version 9.1 Copyright\n"
        }
        #expect(statuses == [
            ToolStatus(name: "yt-dlp", source: .overhead, version: "2026.12.06"),
            ToolStatus(name: "ffmpeg", source: .homebrew, version: "9.1"),
            ToolStatus(name: "ffprobe", source: .missing, version: nil),
        ])
        #expect(asked == [["\(app)/yt-dlp", "--version"], ["\(brew)/ffmpeg", "-version"]])
    }

    /// The real run reads a real program's first line.
    @Test func theRealRunReadsOutput() {
        #expect(ToolInventory.output(of: URL(fileURLWithPath: "/bin/echo"), ["hello"]) == "hello\n")
    }
}

/// Downloads trigger the update; an extractor break after the day's update waits for tomorrow.
@MainActor
struct ShelfModuleUpdateTests {
    @Test func aStartingDownloadAndAnExtractorBreakAskForAnUpdate() async throws {
        let temp = try TempDir()
        let downloaders = FakeDownloaders()
        let links = FakeLinks()
        let runner = FakeRunner()
        let clock = YtDlpUpdaterTests.Clock()
        let own = URL(fileURLWithPath: "/support/Overhead/bin/yt-dlp")
        let updater = YtDlpUpdater(
            ownCopy: own, runner: runner, isExecutable: { $0 == own.path }, now: { clock.now },
            lastUpdate: { clock.stamp }, setLastUpdate: { clock.stamp = $0 }, after: { _, _ in }, log: { _ in }
        )
        let storeClock = StoreClock()
        let store = ShelfStore(
            root: temp.url.appendingPathComponent("Shelf"), now: { storeClock.now }, bootTime: { storeClock.bootTime }
        )
        let module = ShelfModule(
            store: store, drags: FakeDragWatcher(), sharing: FakeSharing(), previewer: FakePreviewer(),
            makeDownloader: downloaders.make, makeProber: FakeProbers().make,
            makePlaylistProber: FakePlaylistProbers().make,
            downloadsFolder: temp.url, links: links, ytDlpUpdater: updater
        )
        module.attach(ContextRecorder().context)
        links.text = "https://example.com/v"
        module.pasteAndStart()
        #expect(runner.runs.count == 1)
        runner.runs[0].exit(0)
        await drainMain()
        clock.now += 2 * 86400
        try #require(downloaders.made.count == 1)
        downloaders.made[0].send(.failed(YtDlpOutput.failure(
            from: ["ERROR: [youtube] abc: Unable to extract nsig function code"], browser: nil
        )))
        #expect(runner.runs.count == 2)
    }

    @Test func anOrdinaryFailureDoesNotUpdate() {
        #expect(!YtDlpUpdater.looksLikeExtractorBreak(
            YtDlpOutput.failure(from: ["ERROR: [youtube] abc: Video unavailable"], browser: nil).detail
        ))
    }
}

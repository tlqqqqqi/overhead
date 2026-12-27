import Foundation
import Testing
@testable import Overhead

/// Synthetic flat-run answers in the shape yt-dlp 2026.11.23 prints for
/// `--flat-playlist -J` (pinned against real runs; no real playlist data here).
enum PlaylistFixtures {
    static let full = #"""
    {"_type": "playlist", "id": "PLtest01", "title": "Evening talks: part 1/2", "playlist_count": 6,
     "uploader": "Someone", "webpage_url": "https://www.youtube.com/playlist?list=PLtest01",
     "thumbnails": [
       {"url": "https://i.ytimg.com/pl/small.jpg", "height": 94, "width": 168, "id": "0"},
       {"url": "https://i.ytimg.com/pl/large.jpg", "height": 404, "width": 720, "id": "2"},
       {"url": "https://i.ytimg.com/pl/medium.jpg", "height": 188, "width": 336, "id": "1"}
     ],
     "entries": [
       {"_type": "url", "ie_key": "Youtube", "id": "vid-aaaa001", "url": "https://www.youtube.com/watch?v=vid-aaaa001",
        "title": "First talk", "duration": 610.0, "availability": null},
       {"_type": "url", "ie_key": "Youtube", "id": "vid-priv002", "url": "https://www.youtube.com/watch?v=vid-priv002",
        "title": "[Private video]", "duration": null, "availability": null},
       null,
       {"_type": "url", "ie_key": "Youtube", "id": "vid-bbbb003", "url": "https://www.youtube.com/watch?v=vid-bbbb003",
        "title": "Second talk", "duration": 1200, "availability": "public"},
       {"_type": "url", "ie_key": "Youtube", "id": "vid-aaaa001", "url": "https://www.youtube.com/watch?v=vid-aaaa001",
        "title": "First talk", "duration": 610.0, "availability": null},
       {"_type": "url", "ie_key": "Youtube", "id": "vid-dele004", "url": "https://www.youtube.com/watch?v=vid-dele004",
        "title": "[Deleted video]", "duration": null, "availability": null},
       {"_type": "url", "ie_key": "Youtube", "id": "vid-cccc005", "url": "https://www.youtube.com/watch?v=vid-cccc005",
        "duration": 30}
     ]}
    """#

    static let noThumbnail = #"""
    {"_type": "playlist", "id": "PLtest02", "title": "Short list", "playlist_count": 1,
     "entries": [{"_type": "url", "ie_key": "Youtube", "id": "vid-dddd006", "title": "Only one", "duration": 5}]}
    """#

    static let allUnavailable = #"""
    {"_type": "playlist", "id": "PLtest03", "title": "Gone", "playlist_count": 2, "thumbnails": [],
     "entries": [{"_type": "url", "id": "vid-x1", "title": "[Private video]", "duration": null},
                 {"_type": "url", "id": "vid-x2", "title": "[Deleted video]", "duration": null}]}
    """#

    /// One line as the runner delivers it (`-J` prints the object on one line).
    static func line(_ json: String) -> String {
        json.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: " ")
    }
}

struct PlaylistInfoTests {
    @Test func theFlatRunGivesTitleCoverEntriesInOrderAndTheUnavailableCount() throws {
        let info = try #require(PlaylistInfo.parse(PlaylistFixtures.line(PlaylistFixtures.full)))
        #expect(info.id == "PLtest01")
        #expect(info.title == "Evening talks: part 1/2")
        #expect(info.thumbnail == URL(string: "https://i.ytimg.com/pl/large.jpg"))
        #expect(info.entries == [
            PlaylistEntry(id: "vid-aaaa001", title: "First talk"),
            PlaylistEntry(id: "vid-bbbb003", title: "Second talk"),
            PlaylistEntry(id: "vid-cccc005", title: nil),
        ])
        // A private, a deleted and a null entry; the repeated id is simply not added twice.
        #expect(info.unavailable == 3)
    }

    @Test func aPlaylistWithoutThumbnailsHasNoCover() throws {
        let info = try #require(PlaylistInfo.parse(PlaylistFixtures.noThumbnail))
        #expect(info.thumbnail == nil)
        #expect(info.entries == [PlaylistEntry(id: "vid-dddd006", title: "Only one")])
        #expect(info.unavailable == 0)
    }

    @Test func anythingButAPlaylistObjectIsNotRead() {
        #expect(PlaylistInfo.parse("") == nil)
        #expect(PlaylistInfo.parse("WARNING: something") == nil)
        #expect(PlaylistInfo.parse(#"{"_type": "video", "id": "abc", "title": "One video"}"#) == nil)
        #expect(PlaylistInfo.parse(#"[1, 2]"#) == nil)
    }

    @Test func anUntitledPrivateEntryIsNotQueued() throws {
        let info = try #require(PlaylistInfo.parse(#"{"_type":"playlist","id":"P","entries":[{"id":"a","availability":"private"},{"id":"b"}]}"#))
        #expect(info.entries.map(\.id) == ["b"])
        #expect(info.unavailable == 1)
    }
}

struct PlaylistCommandTests {
    @Test func theFlatRunPrintsOneJSONObjectWithTheLinkLast() throws {
        let link = try #require(URL(string: "https://www.youtube.com/watch?v=abc&list=PLtest01"))
        let deno = URL(fileURLWithPath: "/opt/homebrew/bin/deno")
        let arguments = try YtDlpCommand.playlistArguments(link: link, jsRuntime: deno, cookiesFrom: "brave")
        #expect(arguments.contains("--flat-playlist"))
        #expect(arguments.contains("-J"))
        #expect(!arguments.contains("--no-playlist"))
        #expect(arguments.firstIndex(of: "--color").map { arguments[$0 + 1] } == "never")
        #expect(arguments.firstIndex(of: "--js-runtimes").map { arguments[$0 + 1] } == "deno:/opt/homebrew/bin/deno")
        #expect(arguments.firstIndex(of: "--cookies-from-browser").map { arguments[$0 + 1] } == "brave")
        #expect(arguments.suffix(2) == ["--", "https://www.youtube.com/watch?v=abc&list=PLtest01"])
        #expect(arguments.filter { $0 == "--" }.count == 1)
    }

    @Test func onlyWebLinksAreAccepted() {
        #expect(throws: DownloadError.notAWebLink) {
            try YtDlpCommand.playlistArguments(link: URL(fileURLWithPath: "/etc/passwd"))
        }
    }
}

@MainActor
struct YtDlpPlaylistProberTests {
    private let runner = FakeRunner()
    private let link = URL(string: "https://www.youtube.com/playlist?list=PLtest01")!
    private let tools = DownloadTools(
        ytDlp: URL(fileURLWithPath: "/opt/homebrew/bin/yt-dlp"), ffmpeg: URL(fileURLWithPath: "/opt/homebrew/bin/ffmpeg")
    )

    final class Answers {
        var results: [PlaylistProbeResult] = []
    }

    private func makeProber(timers: ((TimeInterval, @escaping @MainActor () -> Void) -> Void)? = nil) -> YtDlpPlaylistProber {
        YtDlpPlaylistProber(
            runner: runner, locate: { [tools] in .success(tools) }, cookieBrowser: { nil },
            after: timers ?? { _, _ in }
        )
    }

    @Test func theAnswerIsReadWhenTheRunEnds() async throws {
        let answers = Answers()
        let prober = makeProber()
        prober.probe(link) { answers.results.append($0) }
        let run = try #require(runner.runs.first)
        #expect(run.arguments.contains("--flat-playlist"))
        run.stdout(PlaylistFixtures.line(PlaylistFixtures.full))
        await drainMain()
        #expect(answers.results.isEmpty)
        run.exit(0)
        await drainMain()
        let info = try #require(PlaylistInfo.parse(PlaylistFixtures.line(PlaylistFixtures.full)))
        #expect(answers.results == [.ready(info)])
    }

    @Test func aListWithNothingToDownloadIsEmpty() async throws {
        let answers = Answers()
        let prober = makeProber()
        prober.probe(link) { answers.results.append($0) }
        let run = try #require(runner.runs.first)
        run.stdout(PlaylistFixtures.line(PlaylistFixtures.allUnavailable))
        run.exit(0)
        await drainMain()
        #expect(answers.results == [.empty])
    }

    @Test func aFailedRunSaysWhy() async throws {
        let answers = Answers()
        let prober = makeProber()
        prober.probe(link) { answers.results.append($0) }
        let run = try #require(runner.runs.first)
        run.stderr("ERROR: [youtube:tab] PLtest01: The playlist does not exist.")
        run.exit(1)
        await drainMain()
        #expect(answers.results.count == 1)
        guard case let .failed(failure)? = answers.results.first else {
            Issue.record("expected a failure, got \(answers.results)")
            return
        }
        #expect(failure.reason == "The playlist does not exist")
    }

    @Test func aSuccessfulRunWithoutAPlaylistObjectFails() async throws {
        let answers = Answers()
        let prober = makeProber()
        prober.probe(link) { answers.results.append($0) }
        try #require(runner.runs.first).exit(0)
        await drainMain()
        #expect(answers.results == [.failed(DownloadFailure(PlaylistProbeResult.unreadable))])
    }

    /// A large playlist may take long; past the limit a partial answer is not used.
    @Test func aSlowRunIsStoppedAtItsLimitAndFailsOnce() async throws {
        let answers = Answers()
        var timers: [(TimeInterval, @MainActor () -> Void)] = []
        let prober = makeProber { delay, work in timers.append((delay, work)) }
        prober.probe(link) { answers.results.append($0) }
        let timer = try #require(timers.first)
        #expect(timer.0 == 90)
        #expect(YtDlpPlaylistProber.timeout == 90)
        let run = try #require(runner.runs.first)
        run.stdout(PlaylistFixtures.line(PlaylistFixtures.full))
        await drainMain()
        timer.1()
        #expect(runner.terminated == 1)
        #expect(answers.results == [.failed(DownloadFailure(PlaylistProbeResult.tooSlow))])
        run.exit(0)
        await drainMain()
        timer.1()
        #expect(answers.results.count == 1)
        #expect(runner.terminated == 1)
    }

    @Test func cancelStopsTheRunAndNeverAnswers() async throws {
        let answers = Answers()
        let prober = makeProber()
        prober.probe(link) { answers.results.append($0) }
        prober.cancel()
        #expect(runner.terminated == 1)
        try #require(runner.runs.first).exit(15)
        await drainMain()
        #expect(answers.results.isEmpty)
    }

    @Test func missingToolsFailAtOnce() {
        let answers = Answers()
        let prober = YtDlpPlaylistProber(
            runner: runner, locate: { .failure(.missingTools("Install yt-dlp: brew install yt-dlp")) },
            cookieBrowser: { nil }, after: { _, _ in }
        )
        prober.probe(link) { answers.results.append($0) }
        #expect(answers.results == [.failed(DownloadFailure("Install yt-dlp: brew install yt-dlp"))])
        #expect(runner.runs.isEmpty)
    }
}

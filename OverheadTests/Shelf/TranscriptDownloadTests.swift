import Foundation
import Testing
@testable import Overhead

struct TranscriptArgumentTests {
    private let link = URL(string: "https://www.youtube.com/watch?v=abc123")!
    private let folder = URL(fileURLWithPath: "/tmp/transcript-work")

    private func value(after flag: String, in arguments: [String]) -> String? {
        arguments.firstIndex(of: flag).map { arguments[$0 + 1] }
    }

    @Test func theMetadataRunDownloadsNothing() throws {
        let args = try YtDlpCommand.transcriptInfoArguments(link: link)
        #expect(args.contains("--skip-download"))
        #expect(args.contains("--no-playlist"))
        #expect(value(after: "--print", in: args)?.hasPrefix(TranscriptSource.tag) == true)
        #expect(args.suffix(2) == ["--", link.absoluteString])
    }

    @Test func anAutomaticTrackIsFetchedAloneWithoutTheVideo() throws {
        let args = try YtDlpCommand.transcriptArguments(
            link: link, folder: folder, track: SubtitleTrack(code: "en-orig", automatic: true)
        )
        #expect(args.contains("--skip-download"))
        #expect(args.contains("--write-auto-subs"))
        #expect(!args.contains("--write-subs"))
        #expect(!args.contains("--embed-subs"))
        #expect(!args.contains("-f"))
        #expect(!args.contains("-x"))
        #expect(value(after: "--sub-langs", in: args) == "en-orig")
        #expect(value(after: "--sub-format", in: args) == "json3/vtt/srt/best")
        #expect(value(after: "-P", in: args) == folder.path)
        #expect(args.suffix(2) == ["--", link.absoluteString])
    }

    @Test func anUploadedTrackIsFetchedWithWriteSubs() throws {
        let args = try YtDlpCommand.transcriptArguments(
            link: link, folder: folder, track: SubtitleTrack(code: "de", automatic: false),
            jsRuntime: URL(fileURLWithPath: "/opt/homebrew/bin/deno"), cookiesFrom: "safari"
        )
        #expect(args.contains("--write-subs"))
        #expect(!args.contains("--write-auto-subs"))
        #expect(value(after: "--sub-langs", in: args) == "de")
        #expect(value(after: "--cookies-from-browser", in: args) == "safari")
        #expect(value(after: "--js-runtimes", in: args) == "deno:/opt/homebrew/bin/deno")
    }

    @Test func aFileLinkIsRefused() {
        #expect(throws: DownloadError.notAWebLink) {
            try YtDlpCommand.transcriptInfoArguments(link: URL(fileURLWithPath: "/etc/passwd"))
        }
    }
}

@MainActor
struct TranscriptDownloadTests {
    private let runner = FakeRunner()
    private let log = EventLog()
    private let folder: URL
    private let link = URL(string: "https://www.youtube.com/watch?v=abc123")!
    private let transcript = DownloadOptions(kind: .transcript)

    init() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("transcript-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    private func downloader() -> YtDlpDownloader {
        YtDlpDownloader(
            runner: runner, folder: folder,
            locate: { .success(DownloadTools(
                ytDlp: URL(fileURLWithPath: "/opt/homebrew/bin/yt-dlp"),
                ffmpeg: URL(fileURLWithPath: "/opt/homebrew/bin/ffmpeg")
            )) },
            cookieBrowser: { nil }, log: { _ in }
        )
    }

    private func value(after flag: String, in arguments: [String]) -> String? {
        arguments.firstIndex(of: flag).map { arguments[$0 + 1] }
    }

    /// Plays the metadata run, then writes `file` where the subtitle run was told to save.
    private func play(subtitleFile name: String, contents: String, info: String = TranscriptFixtures.infoLine()) async throws {
        let first = try #require(runner.runs.first)
        first.stdout(info)
        first.exit(0)
        await drainMain()
        let second = try #require(runner.runs.last)
        #expect(runner.runs.count == 2)
        let work = try #require(value(after: "-P", in: second.arguments))
        try Data(contents.utf8).write(to: URL(fileURLWithPath: work).appendingPathComponent(name))
        second.exit(0)
        await waitForEnd()
    }

    /// Saving runs off the main actor: waits until the job reported how it ended.
    private func waitForEnd() async {
        for _ in 0..<300 {
            await drainMain()
            if log.events.contains(where: { event in
                switch event {
                case .finished, .failed, .cancelled: true
                default: false
                }
            }) { return }
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    /// Review 2: the job stays running and cancellable while the transcript is saved, and it
    /// removes its work folder when cancelled there.
    @Test func cancellingWhileSavingReportsCancelledAndCleansUp() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let transcriber = YtDlpTranscriber(
            runner: runner, folder: folder,
            locate: { .success(DownloadTools(
                ytDlp: URL(fileURLWithPath: "/opt/homebrew/bin/yt-dlp"),
                ffmpeg: URL(fileURLWithPath: "/opt/homebrew/bin/ffmpeg")
            )) },
            cookieBrowser: { nil }, log: { _ in },
            save: { _ in
                try await Task.sleep(for: .seconds(30))
                return URL(fileURLWithPath: "/nonexistent.md")
            }
        )
        transcriber.start(link, options: transcript, probe: VideoProbe()) { log.record($0) }
        let first = try #require(runner.runs.first)
        first.stdout(TranscriptFixtures.infoLine())
        first.exit(0)
        await drainMain()
        let second = try #require(runner.runs.last)
        let work = try #require(value(after: "-P", in: second.arguments))
        second.exit(0)
        await drainMain()
        #expect(transcriber.isRunning)
        #expect(log.events.count == 1)
        transcriber.cancel()
        await waitForEnd()
        #expect(log.events.last == .cancelled)
        #expect(!transcriber.isRunning)
        #expect(!FileManager.default.fileExists(atPath: work))
    }

    @Test func aTranscriptIsSavedAsMarkdownInTheFolder() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let downloader = downloader()
        downloader.start(link, options: transcript, probe: VideoProbe()) { log.record($0) }
        #expect(downloader.isRunning)
        try await play(subtitleFile: "transcript.en-orig.json3", contents: TranscriptFixtures.automaticJSON3)

        let saved = folder.appendingPathComponent("Rockets - a talk - part 1.md")
        #expect(log.events == [
            .info(VideoInfo(id: "abc123", title: "Rockets: a talk / part 1", thumbnail: URL(string: "https://i.ytimg.com/vi/abc123/hq.jpg"))),
            .finished(saved),
        ])
        let text = try String(contentsOf: saved, encoding: .utf8)
        #expect(text.hasPrefix("# Rockets: a talk / part 1\n"))
        #expect(text.contains("- Subtitles: auto-generated\n"))
        #expect(text.contains("[00:00:02] to the show\n"))
        #expect(!downloader.isRunning)
        // The work folder yt-dlp wrote into is gone.
        let last = try #require(runner.runs.last)
        let work = try #require(value(after: "-P", in: last.arguments))
        #expect(!FileManager.default.fileExists(atPath: work))
    }

    /// A transcript took as long as a video. When the card's probe already
    /// chose the track, one yt-dlp run prints the details and writes the subtitles: no second
    /// YouTube lookup.
    @Test func aProbedTrackIsFetchedInOneRunWithItsDetails() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let downloader = downloader()
        let probe = VideoProbe(subtitleTrack: SubtitleTrack(code: "en-orig", automatic: true))
        downloader.start(link, options: transcript, probe: probe) { log.record($0) }
        let only = try #require(runner.runs.first)
        #expect(runner.runs.count == 1)
        #expect(only.arguments.contains("--skip-download"))
        #expect(only.arguments.contains("--no-simulate"))
        #expect(only.arguments.contains("--write-auto-subs"))
        #expect(value(after: "--sub-langs", in: only.arguments) == "en-orig")
        #expect(value(after: "--print", in: only.arguments)?.hasPrefix(TranscriptSource.tag) == true)
        only.stdout(TranscriptFixtures.infoLine())
        await drainMain()
        #expect(log.events.first == .info(VideoInfo(
            id: "abc123", title: "Rockets: a talk / part 1", thumbnail: URL(string: "https://i.ytimg.com/vi/abc123/hq.jpg"))))
        let work = try #require(value(after: "-P", in: only.arguments))
        try Data(TranscriptFixtures.automaticJSON3.utf8).write(
            to: URL(fileURLWithPath: work).appendingPathComponent("transcript.en-orig.json3"))
        only.exit(0)
        await waitForEnd()
        #expect(runner.runs.count == 1)
        let saved = folder.appendingPathComponent("Rockets - a talk - part 1.md")
        #expect(log.events.last == .finished(saved))
        #expect(try String(contentsOf: saved, encoding: .utf8).contains("[00:00:02] to the show\n"))
        #expect(!FileManager.default.fileExists(atPath: work))
    }

    @Test func anExistingFileIsNeverOverwritten() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let taken = folder.appendingPathComponent("Rockets - a talk - part 1.md")
        try Data("mine".utf8).write(to: taken)
        let downloader = downloader()
        downloader.start(link, options: transcript, probe: VideoProbe()) { log.record($0) }
        try await play(subtitleFile: "transcript.en-orig.vtt", contents: TranscriptFixtures.automaticVTT)
        #expect(log.events.last == .finished(folder.appendingPathComponent("Rockets - a talk - part 1 2.md")))
        #expect(try String(contentsOf: taken, encoding: .utf8) == "mine")
    }

    @Test func aVideoWithoutSubtitlesFailsClearlyWithNoFile() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let downloader = downloader()
        downloader.start(link, options: transcript, probe: VideoProbe()) { log.record($0) }
        let first = try #require(runner.runs.first)
        first.stdout(TranscriptFixtures.infoLine(automatic: "{}"))
        first.exit(0)
        await drainMain()
        #expect(runner.runs.count == 1)
        #expect(log.reasons == [TranscriptSource.noSubtitles])
        #expect(TranscriptSource.noSubtitles == "This video has no subtitles")
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
        #expect(!downloader.isRunning)
    }

    @Test func anEmptySubtitleFileIsNoSubtitles() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let downloader = downloader()
        downloader.start(link, options: transcript, probe: VideoProbe()) { log.record($0) }
        try await play(subtitleFile: "transcript.en-orig.vtt", contents: TranscriptFixtures.emptyVTT)
        #expect(log.reasons == [TranscriptSource.noSubtitles])
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
    }

    @Test func aFailedMetadataRunReportsYtDlpsReason() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let downloader = downloader()
        downloader.start(link, options: transcript, probe: VideoProbe()) { log.record($0) }
        let first = try #require(runner.runs.first)
        first.stderr("ERROR: [youtube] abc123: Video unavailable")
        first.exit(1)
        await drainMain()
        #expect(log.reasons == ["Video unavailable"])
        #expect(runner.runs.count == 1)
    }

    @Test func cancellingStopsTheRunAndReportsCancelled() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let downloader = downloader()
        downloader.start(link, options: transcript, probe: VideoProbe()) { log.record($0) }
        let first = try #require(runner.runs.first)
        first.stdout(TranscriptFixtures.infoLine())
        first.exit(0)
        await drainMain()
        downloader.cancel()
        #expect(runner.terminated == 1)
        try #require(runner.runs.last).exit(1)
        await drainMain()
        #expect(log.events.last == .cancelled)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
    }
}

struct TranscriptKindTests {
    @Test func theKindSwitchOffersVideoAudioAndTranscript() {
        #expect(DownloadOptions.Kind.allCases == [.video, .audio, .transcript])
        #expect(DownloadOptions.Kind.allCases.map(\.title) == ["Video", "Audio", "Transcript"])
    }

    @Test func aTranscriptIsRememberedAsTheLastKind() throws {
        let suite = "overhead-tests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        DownloadOptionsStore(defaults: defaults).options = DownloadOptions(kind: .transcript)
        #expect(DownloadOptionsStore(defaults: defaults).options.kind == .transcript)
    }

    @MainActor @Test func theCardSaysWhatATranscriptDoes() {
        #expect(DownloadCardView.startLabel(.transcript, playlist: false) == "Save the transcript")
        #expect(DownloadCardView.startLabel(.transcript, playlist: true) == "Save the playlist's transcripts")
        #expect(DownloadCardView.startLabel(.audio, playlist: false) == "Download the audio")
        #expect(DownloadCardView.savedLine(kind: .transcript, inPlaylist: false) == "Saved \u{00B7} In Downloads and on the shelf")
        #expect(DownloadCardView.savedLine(kind: .video, inPlaylist: true) == "In the playlist's folder in Downloads")
    }

    /// The video run's own arguments never stand in for a transcript.
    @Test func aTranscriptAsksTheVideoRunForNoFormat() {
        #expect(DownloadOptions(kind: .transcript).ytDlpArguments().isEmpty)
    }
}

/// A live run against a real short video, only when `OVERHEAD_LIVE_TRANSCRIPT_URL` names one
/// (and yt-dlp can read it without browser cookies; none are read here).
@MainActor
struct TranscriptLiveTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["OVERHEAD_LIVE_TRANSCRIPT_URL"] != nil))
    func aRealVideosTranscriptIsSaved() async throws {
        let link = try #require(ProcessInfo.processInfo.environment["OVERHEAD_LIVE_TRANSCRIPT_URL"].flatMap(URL.init(string:)))
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("transcript-live-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let downloader = YtDlpDownloader(folder: folder, cookieBrowser: { nil })
        let ended: DownloadEvent = await withCheckedContinuation { continuation in
            downloader.start(link, options: DownloadOptions(kind: .transcript), probe: VideoProbe()) { event in
                switch event {
                case .finished, .failed, .cancelled: continuation.resume(returning: event)
                default: break
                }
            }
        }
        guard case let .finished(file) = ended else {
            Issue.record("expected a saved transcript, got \(ended)")
            return
        }
        let text = try String(contentsOf: file, encoding: .utf8)
        #expect(text.hasPrefix("# "))
        #expect(text.contains("\n[00:00:"))
    }
}

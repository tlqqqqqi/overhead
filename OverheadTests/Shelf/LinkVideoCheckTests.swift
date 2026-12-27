import Foundation
import Testing
@testable import Overhead

/// Synthetic `yt-dlp -J` answers in the shapes yt-dlp 2026.11.23's twitter extractor gives (no
/// real post data). A post without a video ends in "No video could be found in this tweet"
/// and exit 1, so it never reaches the parser.
enum TweetFixtures {
    static let video = #"{"id": "1000000000000000001", "title": "Someone - A clip", "formats": [{"format_id": "hls-audio", "vcodec": "none", "acodec": "mp4a.40.2"}, {"format_id": "http-832", "vcodec": "avc1.64001F", "acodec": null, "height": 720}]}"#
    /// An animated GIF: its mp4 variants name no codec at all.
    static let gif = #"{"id": "1000000000000000002", "formats": [{"format_id": "http", "url": "https://video.twimg.com/tweet_video/x.mp4", "ext": "mp4"}]}"#
    static let several = #"{"_type": "playlist", "id": "1000000000000000003", "entries": [{"id": "1000000000000000003-1", "formats": [{"vcodec": "avc1.4D401E"}]}, {"id": "1000000000000000003-2", "formats": [{"vcodec": "avc1.4D401E"}]}]}"#
    static let audioOnly = #"{"id": "1000000000000000004", "formats": [{"format_id": "hls-audio", "vcodec": "none", "acodec": "mp4a.40.2"}]}"#
    static let noFormats = #"{"id": "1000000000000000005", "formats": []}"#
}

/// Waits for an answer that comes after work off the main actor.
@MainActor
func waitFor(_ condition: () -> Bool) async {
    for _ in 0..<400 where !condition() {
        await drainMain()
        try? await Task.sleep(nanoseconds: 1_000_000)
    }
}

/// Holds an answer being read until the test opens it.
final class ParseGate: @unchecked Sendable {
    private let lock = NSLock()
    private var waiting: CheckedContinuation<Void, Never>?
    private var isOpen = false
    private var didPass = false

    var passed: Bool { lock.withLock { didPass } }

    func wait() async {
        await withCheckedContinuation { continuation in
            let resume = lock.withLock { () -> Bool in
                if isOpen { didPass = true; return true }
                waiting = continuation
                return false
            }
            if resume { continuation.resume() }
        }
    }

    func open() {
        let continuation = lock.withLock { () -> CheckedContinuation<Void, Never>? in
            isOpen = true
            if waiting != nil { didPass = true }
            defer { waiting = nil }
            return waiting
        }
        continuation?.resume()
    }
}

struct LinkVideoCheckTests {
    @Test(arguments: [
        "https://x.com/someone/status/1000000000000000001",
        "https://twitter.com/someone/status/1000000000000000001?s=20",
        "https://mobile.twitter.com/someone/status/1",
        "https://x.com/i/web/status/1",
    ])
    func anXPostIsCheckedFirst(_ text: String) throws {
        #expect(LinkVideoCheck.needsCheck(try #require(URL(string: text))))
    }

    /// Only the post's number leaves the Mac: no account name, no query from the clipboard.
    @Test(arguments: [
        ("https://x.com/someone/status/123?s=20&t=abc", "https://x.com/i/status/123"),
        ("https://www.x.com/someone/status/123", "https://x.com/i/status/123"),
        ("https://twitter.com/someone/status/45", "https://x.com/i/status/45"),
        ("https://www.twitter.com/someone/status/45#x", "https://x.com/i/status/45"),
        ("https://mobile.twitter.com/someone/status/45", "https://x.com/i/status/45"),
        ("https://mobile.x.com/someone/status/45", "https://x.com/i/status/45"),
        ("https://x.com/i/web/status/67", "https://x.com/i/status/67"),
        ("https://x.com/someone/status/89/video/1", "https://x.com/i/status/89"),
    ])
    func theCheckedLinkIsThePostsPlainLink(_ text: String, _ checked: String) throws {
        #expect(LinkVideoCheck.probeLink(try #require(URL(string: text))) == URL(string: checked))
    }

    @Test(arguments: [
        "https://foo.x.com/user/status/123",
        "https://x.com/user/status/draft?token=example",
        "https://x.com/user/status/",
        "https://x.com/user/status/12a",
        "https://x.com/user",
        "http://x.com/user/status/123",
        "https://x.com.example.com/user/status/123",
    ])
    func otherXLinksAreNeverChecked(_ text: String) throws {
        #expect(LinkVideoCheck.probeLink(try #require(URL(string: text))) == nil)
    }

    @Test(arguments: [
        "https://youtu.be/Xy12AbCd-34",
        "https://vk.com/video-1_2",
        "https://x.com/someone",
    ])
    func otherLinksAreNot(_ text: String) throws {
        #expect(!LinkVideoCheck.needsCheck(try #require(URL(string: text))))
    }

    @Test func aPostWithAVideoOrGIFHasOne() {
        #expect(LinkVideoCheck.hasVideo(TweetFixtures.video))
        #expect(LinkVideoCheck.hasVideo(TweetFixtures.gif))
        #expect(LinkVideoCheck.hasVideo(TweetFixtures.several))
    }

    @Test func anythingElseHasNone() {
        #expect(!LinkVideoCheck.hasVideo(TweetFixtures.audioOnly))
        #expect(!LinkVideoCheck.hasVideo(TweetFixtures.noFormats))
        #expect(!LinkVideoCheck.hasVideo(""))
        #expect(!LinkVideoCheck.hasVideo("WARNING: something"))
        #expect(!LinkVideoCheck.hasVideo(#"{"_type": "playlist", "entries": []}"#))
    }

    /// Quiet: no browser cookies (reading them may ask for the Keychain), nothing downloaded.
    @Test func theCheckReadsOnlyTheJSONWithoutCookies() throws {
        let link = try #require(URL(string: "https://x.com/someone/status/1"))
        let arguments = try LinkVideoCheck.arguments(link: link, jsRuntime: nil)
        #expect(arguments.contains("-J"))
        // A user yt-dlp config can never add cookies to this run.
        #expect(arguments.first == "--ignore-config")
        #expect(arguments.contains("--no-playlist") == false)
        #expect(!arguments.contains("--cookies-from-browser"))
        #expect(arguments.suffix(2) == ["--", "https://x.com/someone/status/1"])
        #expect(throws: DownloadError.notAWebLink) {
            try LinkVideoCheck.arguments(link: URL(fileURLWithPath: "/etc/passwd"), jsRuntime: nil)
        }
    }

    @Test func aWebStatusLinkNamesItsPost() throws {
        #expect(VideoLink.videoID(of: try #require(URL(string: "https://x.com/i/web/status/67"))) == "67")
        #expect(!VideoLink.isSupported(try #require(URL(string: "https://x.com/i/web/status"))))
    }
}

@MainActor
struct YtDlpLinkVideoCheckerTests {
    private let runner = FakeRunner()
    private let link = URL(string: "https://x.com/someone/status/1")!
    private let tools = DownloadTools(
        ytDlp: URL(fileURLWithPath: "/opt/homebrew/bin/yt-dlp"), ffmpeg: URL(fileURLWithPath: "/opt/homebrew/bin/ffmpeg")
    )

    final class Answers {
        var results: [Bool] = []
    }

    private func makeChecker(timers: ((TimeInterval, @escaping @MainActor () -> Void) -> Void)? = nil) -> YtDlpLinkVideoChecker {
        YtDlpLinkVideoChecker(runner: runner, locate: { [tools] in .success(tools) }, after: timers ?? { _, _ in })
    }

    @Test func aVideoIsFoundWhenTheRunEnds() async throws {
        let answers = Answers()
        let checker = makeChecker()
        checker.check(link) { answers.results.append($0) }
        let run = try #require(runner.runs.first)
        #expect(run.arguments.contains("-J"))
        run.stdout(TweetFixtures.video)
        run.exit(0)
        await waitFor { !answers.results.isEmpty }
        #expect(answers.results == [true])
    }

    @Test func aPostWithoutAVideoFindsNone() async throws {
        let answers = Answers()
        let checker = makeChecker()
        checker.check(link) { answers.results.append($0) }
        let run = try #require(runner.runs.first)
        run.stderr("ERROR: [twitter] 1: No video could be found in this tweet")
        run.exit(1)
        await waitFor { !answers.results.isEmpty }
        #expect(answers.results == [false])
    }

    @Test func aSlowRunIsStoppedAndFindsNone() async throws {
        let answers = Answers()
        var timers: [(TimeInterval, @MainActor () -> Void)] = []
        let checker = makeChecker { delay, work in timers.append((delay, work)) }
        checker.check(link) { answers.results.append($0) }
        let timer = try #require(timers.first)
        #expect(timer.0 == YtDlpLinkVideoChecker.timeout)
        timer.1()
        #expect(runner.terminated == 1)
        try #require(runner.runs.first).exit(0)
        await drainMain()
        #expect(answers.results == [false])
    }

    @Test func missingToolsFindNone() {
        let answers = Answers()
        let checker = YtDlpLinkVideoChecker(
            runner: runner, locate: { .failure(.missingTools("Install yt-dlp")) }, after: { _, _ in }
        )
        checker.check(link) { answers.results.append($0) }
        #expect(answers.results == [false])
        #expect(runner.runs.isEmpty)
    }

    @Test func cancelWhileTheAnswerIsReadNeverAnswers() async throws {
        let answers = Answers()
        let gate = ParseGate()
        let checker = YtDlpLinkVideoChecker(
            runner: runner, locate: { [tools] in .success(tools) }, after: { _, _ in },
            parse: { text in
                await gate.wait()
                return LinkVideoCheck.hasVideo(text)
            }
        )
        checker.check(link) { answers.results.append($0) }
        let run = try #require(runner.runs.first)
        run.stdout(TweetFixtures.video)
        run.exit(0)
        await drainMain()
        checker.cancel()
        gate.open()
        await waitFor { gate.passed }
        for _ in 0..<5 { await drainMain() }
        #expect(answers.results.isEmpty)
    }

    @Test func cancelNeverAnswers() async throws {
        let answers = Answers()
        let checker = makeChecker()
        checker.check(link) { answers.results.append($0) }
        checker.cancel()
        #expect(runner.terminated == 1)
        try #require(runner.runs.first).exit(15)
        await drainMain()
        #expect(answers.results.isEmpty)
    }
}

/// A copied X post raises the card only once the quiet check found a video in it.
@MainActor
struct ShelfModuleXCheckTests {
    private let temp: TempDir
    private let downloader = FakeDownloaders()
    private let links = FakeLinks()
    private let checkers = FakeLinkCheckers()
    private let shell = ContextRecorder()
    private let module: ShelfModule
    private let post = "https://x.com/someone/status/1000000000000000001"

    init() throws {
        temp = try TempDir()
        let clock = StoreClock()
        module = ShelfModule(
            store: ShelfStore(root: temp.url.appendingPathComponent("Shelf"), now: { clock.now }, bootTime: { clock.bootTime }),
            drags: FakeDragWatcher(), sharing: FakeSharing(), previewer: FakePreviewer(),
            makeDownloader: downloader.make, makeProber: FakeProbers().make, links: links,
            makeLinkChecker: checkers.make
        )
        module.attach(shell.context)
    }

    private func open() async {
        module.visibilityChanged(.full)
        await module.settle()
    }

    @Test func aPostWithAVideoRaisesTheCard() async throws {
        links.peekResult = .text(post)
        links.changeCount = 4
        await open()
        #expect(module.linkOffer == nil)
        let checker = try #require(checkers.made.first)
        #expect(checker.link == URL(string: "https://x.com/i/status/1000000000000000001"))
        checker.finish(true)
        #expect(module.linkOffer == LinkOffer(changeCount: 4, link: URL(string: post), host: "x.com"))
    }

    @Test func aPostWithoutAVideoOrAFailedCheckRaisesNothing() async throws {
        links.peekResult = .text(post)
        await open()
        let changes = shell.changes
        try #require(checkers.made.first).finish(false)
        #expect(module.linkOffer == nil)
        #expect(module.problem == nil)
        #expect(shell.changes == changes)
    }

    @Test func anAnswerAfterTheClipboardChangedIsIgnored() async throws {
        links.peekResult = .text(post)
        links.changeCount = 4
        await open()
        links.changeCount = 5
        try #require(checkers.made.first).finish(true)
        #expect(module.linkOffer == nil)
    }

    @Test func aNewClipboardStopsTheOldCheck() async throws {
        links.peekResult = .text(post)
        links.changeCount = 4
        await open()
        module.visibilityChanged(.hidden)
        links.changeCount = 5
        links.peekResult = .text("https://youtu.be/Xy12AbCd-34")
        await open()
        let old = try #require(checkers.made.first)
        #expect(old.cancelled)
        old.finish(true)
        #expect(module.linkOffer?.link == URL(string: "https://youtu.be/Xy12AbCd-34"))
    }

    @Test func anXLinkThatCannotBeCheckedSafelyIsNotOffered() async {
        links.peekResult = .text("https://foo.x.com/user/status/draft?token=example")
        await open()
        #expect(checkers.made.isEmpty)
        #expect(module.linkOffer == nil)
    }

    /// Two clipboard reads finishing out of order: the older one changes nothing.
    @Test func anOlderReadFinishingLastIsIgnored() async throws {
        links.holdsPeeks = true
        links.changeCount = 4
        module.visibilityChanged(.full)
        module.visibilityChanged(.hidden)
        links.changeCount = 5
        module.visibilityChanged(.full)
        await waitFor { links.heldPeekCount == 2 }
        links.releasePeek(1, .text(post))
        await waitFor { !checkers.made.isEmpty }
        let current = try #require(checkers.made.first)
        links.releasePeek(0, .text("https://youtu.be/Xy12AbCd-34"))
        for _ in 0..<10 { await drainMain() }
        #expect(!current.cancelled)
        #expect(checkers.made.count == 1)
        #expect(module.linkOffer == nil)
        current.finish(true)
        #expect(module.linkOffer?.changeCount == 5)
    }

    @Test func otherLinksAreNotChecked() async {
        links.peekResult = .text("https://youtu.be/Xy12AbCd-34")
        await open()
        #expect(checkers.made.isEmpty)
        #expect(module.linkOffer != nil)
    }

    @Test func aPastedPostKeepsTodaysPath() {
        links.text = post
        module.pasteLink()
        #expect(checkers.made.isEmpty)
        #expect(module.downloads.cards.first?.isChoosing == true)
    }

    @Test func aDroppedPostKeepsTodaysPath() async throws {
        await module.drop([try #require(URL(string: post))])
        #expect(checkers.made.isEmpty)
        #expect(module.downloads.cards.first?.isChoosing == true)
    }
}

import Foundation
import Testing
@testable import Overhead

/// Stands in for `Process`: records what would run and lets the test play the output.
final class FakeRunner: ProcessRunning, @unchecked Sendable {
    struct Run {
        var executable: URL
        var arguments: [String]
        var environment: [String: String]
        var stdout: @Sendable (String) -> Void
        var stderr: @Sendable (String) -> Void
        var exit: @Sendable (Int32) -> Void
    }

    private(set) var runs: [Run] = []
    private(set) var terminated = 0
    var failToLaunch = false

    func run(
        _ executable: URL,
        arguments: [String],
        environment: [String: String],
        stdout: @escaping @Sendable (String) -> Void,
        stderr: @escaping @Sendable (String) -> Void,
        exit: @escaping @Sendable (Int32) -> Void
    ) throws -> any RunningProcess {
        if failToLaunch { throw CocoaError(.fileNoSuchFile) }
        runs.append(Run(
            executable: executable, arguments: arguments, environment: environment,
            stdout: stdout, stderr: stderr, exit: exit
        ))
        return Handle(owner: self)
    }

    private struct Handle: RunningProcess {
        let owner: FakeRunner
        func terminate() { owner.terminated += 1 }
    }
}

@MainActor
final class EventLog {
    var events: [DownloadEvent] = []
    func record(_ event: DownloadEvent) { events.append(event) }

    /// The short reasons of the failures reported, in order.
    var reasons: [String] {
        events.compactMap { if case let .failed(failure) = $0 { failure.reason } else { nil } }
    }
}

@MainActor
final class LogLines {
    var lines: [String] = []
}

/// Lets queued main-queue deliveries run.
@MainActor
func drainMain() async {
    for _ in 0..<5 {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
    }
}

struct YtDlpOutputTests {
    /// Lines as yt-dlp 2026.11.23 printed them for a local test file.
    @Test func aRealProgressLineGivesTheBytes() {
        #expect(YtDlpOutput.parse("OVH-PROGRESS 1024 66357 NA") == .bytes(done: 1024, total: 66357))
        #expect(YtDlpOutput.parse("OVH-PROGRESS 66357 66357 NA") == .bytes(done: 66357, total: 66357))
    }

    @Test func theEstimateStandsInForAnUnknownTotal() {
        #expect(YtDlpOutput.parse("OVH-PROGRESS 50 NA 200") == .bytes(done: 50, total: 200, estimated: true))
        #expect(YtDlpOutput.parse("OVH-PROGRESS 50 None 200.0") == .bytes(done: 50, total: 200, estimated: true))
    }

    @Test func fragmentFieldsAreRead() {
        #expect(YtDlpOutput.parse("OVH-PROGRESS 50 NA NA 3 12")
            == .bytes(done: 50, total: nil, fragments: Fragments(index: 3, count: 12)))
        #expect(YtDlpOutput.parse("OVH-PROGRESS 50 100 NA NA NA") == .bytes(done: 50, total: 100))
    }

    @Test func anUnknownSizeHasNoTotal() {
        #expect(YtDlpOutput.parse("OVH-PROGRESS 50 NA NA") == .bytes(done: 50, total: nil))
        #expect(YtDlpOutput.parse("OVH-PROGRESS 50 0 NA") == .bytes(done: 50, total: nil))
    }

    @Test func theFileLineGivesThePath() {
        #expect(YtDlpOutput.parse("OVH-FILE /tmp/Some clip [x1].mp4") == .file(URL(fileURLWithPath: "/tmp/Some clip [x1].mp4")))
    }

    @Test func otherLinesAreIgnored() {
        #expect(YtDlpOutput.parse("[youtube] abc: Downloading webpage") == nil)
        #expect(YtDlpOutput.parse("") == nil)
        #expect(YtDlpOutput.parse("OVH-PROGRESS garbage") == nil)
        #expect(YtDlpOutput.parse("OVH-FILE ") == nil)
    }

    @Test func theErrorLineBecomesOneShortSentence() {
        #expect(YtDlpOutput.errorMessage(from: [
            "WARNING: something minor",
            "ERROR: [generic] Unsupported URL: https://example.com/page",
        ]) == "Unsupported URL: https://example.com/page")
        #expect(YtDlpOutput.errorMessage(from: ["ERROR: Video unavailable"]) == "Video unavailable")
        // As yt-dlp 2026.11.23 printed it for a missing local file.
        #expect(YtDlpOutput.errorMessage(from: [
            "ERROR: [generic] missing: Unable to download webpage: HTTP Error 404: File not found (caused by <HTTPError 404: File not found>)",
        ]) == "Unable to download webpage: HTTP Error 404: File not found")
        #expect(YtDlpOutput.errorMessage(from: ["Traceback", "boom"]) == "The download failed")
        let long = "ERROR: " + String(repeating: "x", count: 300)
        #expect((YtDlpOutput.errorMessage(from: [long]).count) <= 120)
    }

    /// As yt-dlp 2026.11.23 printed it for a public YouTube video through a VPN;
    /// the video id is replaced.
    @Test func youTubesBotCheckSaysWhatToTry() {
        let message = YtDlpOutput.errorMessage(from: [
            "WARNING: [youtube] No title found in player responses; falling back to title from initial data. Other metadata may also be missing",
            "ERROR: [youtube] aBcDeFgHiJk: Sign in to confirm you\u{2019}re not a bot. This helps protect our community. Use --cookies-from-browser or --cookies for the authentication. See  https://github.com/yt-dlp/yt-dlp/wiki/FAQ#how-do-i-pass-cookies-to-yt-dlp  for how to manually pass cookies.",
        ])
        #expect(message == "YouTube asks to sign in (bot check); a VPN often causes this")
    }

    /// Instagram and TikTok failures, as yt-dlp 2026.11.23 words them (its source), each said
    /// as what to do; ids replaced.
    @Test(arguments: [
        ("ERROR: [Instagram] abc: Unable to extract data; please report this issue on  https://github.com/yt-dlp/yt-dlp/issues?q= , filling out the appropriate issue template. Confirm you are on the latest version using  yt-dlp -U",
         YtDlpOutput.extractorFailure),
        ("ERROR: [instagram:user] someone: Unable to extract data; please report this issue on  https://github.com/yt-dlp/yt-dlp/issues?q= , filling out the appropriate issue template.",
         YtDlpOutput.extractorFailure),
        ("ERROR: [Instagram] abc: This content is only available for registered users who follow this account. Use --cookies, --cookies-from-browser, --username and --password to provide account credentials.",
         YtDlpOutput.privateFailure),
        ("ERROR: [TikTok] 123: You do not have permission to view this post. Log into an account that has access. Use --cookies-from-browser or --cookies for the authentication.",
         YtDlpOutput.privateFailure),
        ("ERROR: [Instagram] abc: The webpage request was redirected to the login page. You have exceeded the rate-limit for accessing posts anonymously. Use --cookies-from-browser or --cookies for the authentication.",
         YtDlpOutput.loginFailure),
        ("ERROR: [TikTok] 123: TikTok is requiring login for access to this content. Use --cookies-from-browser or --cookies for the authentication.",
         YtDlpOutput.loginFailure),
        // Live, through a VPN: one TikTok post read, two said this.
        ("ERROR: [TikTok] 123: Your IP address is blocked from accessing this post",
         YtDlpOutput.blockedFailure),
        ("ERROR: [Instagram] abc: Restricted Video: You must be 18 years old or over to see this video. Use --cookies-from-browser or --cookies for the authentication.",
         YtDlpOutput.loginFailure),
    ])
    func instagramAndTikTokFailuresSayWhatToDo(_ line: String, _ message: String) {
        #expect(YtDlpOutput.errorMessage(from: ["WARNING: something", line]) == message)
    }

    /// A reel (id replaced): yt-dlp's advice ends in "please report this issue",
    /// but the post wants a signed-in visitor, so sign-in wins over "update yt-dlp".
    static let emptyMediaResponse = [
        "WARNING: [Instagram] abc: No CSRF token set by Instagram API",
        "ERROR: [Instagram] abc: Instagram sent an empty media response. Check if this post is accessible in your browser without being logged-in. If it is not, then use --cookies-from-browser or --cookies for the authentication. See  https://github.com/yt-dlp/yt-dlp/wiki/FAQ#how-do-i-pass-cookies-to-yt-dlp  for how to manually pass cookies. Otherwise, if the post is accessible in browser without being logged-in, please report this issue on  https://github.com/yt-dlp/yt-dlp/issues?q= , filling out the appropriate issue template.",
    ]

    @Test func anEmptyInstagramResponseAsksToSignInNotToUpdate() {
        #expect(YtDlpOutput.errorMessage(from: Self.emptyMediaResponse) == YtDlpOutput.loginFailure)
    }

    @Test func aSignInFailureNamesTheSiteAndTheBrowserInUse() {
        let failure = YtDlpOutput.failure(from: Self.emptyMediaResponse, browser: "brave")
        #expect(failure.reason == "Instagram wants you signed in: sign in to Instagram in Brave, then retry")
        #expect(failure.detail.contains("empty media response"))
        let tiktok = YtDlpOutput.failure(from: [
            "ERROR: [TikTok] 123: TikTok is requiring login for access to this content. Use --cookies-from-browser or --cookies for the authentication.",
        ], browser: "safari")
        #expect(tiktok.reason == "TikTok wants you signed in: sign in to TikTok in Safari, then retry")
    }

    @Test func aSignInFailureWithNoBrowserCookiesSaysSo() {
        let failure = YtDlpOutput.failure(from: Self.emptyMediaResponse, browser: nil)
        #expect(failure.reason == "Instagram wants you signed in, but Overhead reads no browser's cookies, so your sign-in can't be used")
    }

    @Test func aRealBugReportRequestStillSaysUpdate() {
        let failure = YtDlpOutput.failure(from: [
            "ERROR: [Instagram] abc: Unable to extract data; please report this issue on  https://github.com/yt-dlp/yt-dlp/issues?q= , filling out the appropriate issue template.",
        ], browser: "brave")
        #expect(failure.reason == YtDlpOutput.extractorFailure)
    }

    /// The video id before the colon and the advice after the first sentence are dropped.
    @Test func onlyTheFirstSentenceOfTheReasonIsKept() {
        #expect(YtDlpOutput.errorMessage(from: [
            "ERROR: [vimeo] 123456: The web client only works when logged-in. Use --cookies, --cookies-from-browser, --username and --password to provide account credentials.",
        ]) == "The web client only works when logged-in")
        #expect(YtDlpOutput.errorMessage(from: ["ERROR: [youtube] aBcDeFgHiJk: Video unavailable"]) == "Video unavailable")
    }
}

struct DownloadProgressTests {
    /// "the 'of x' number changes every time at the beginning" - the first
    /// fragments' estimate swings. No size shows until 5 fragments (or 3%) are in; then it
    /// holds within the tolerance.
    @Test func aFragmentEstimateShowsNoSizeUntilItSettles() {
        var progress = DownloadProgress()
        progress.expect(parts: 1, size: nil)
        let count = 1000
        _ = progress.update(done: 2e6, total: 1.59e9, fragments: Fragments(index: 1, count: count), estimated: true)
        #expect(progress.size == nil)
        _ = progress.update(done: 6e6, total: 1.76e9, fragments: Fragments(index: 4, count: count), estimated: true)
        #expect(progress.size == nil)
        _ = progress.update(done: 50e6, total: 1.70e9, fragments: Fragments(index: 30, count: count), estimated: true)
        let settled = progress.size
        #expect(settled == Int64(1.70e9))
        _ = progress.update(done: 60e6, total: 1.75e9, fragments: Fragments(index: 36, count: count), estimated: true)
        #expect(progress.size == settled)
    }

    @Test func aKnownSizeShowsAtOnce() {
        var progress = DownloadProgress()
        progress.expect(parts: 2, size: 1000)
        _ = progress.update(done: 10, total: 800)
        #expect(progress.size == 1000)
    }

    /// An HLS download (format 301, 381 fragments, no size given):
    /// the first line's estimate equals the bytes so far (1024 of 1024), which read as 100%
    /// and, never going back, held the card at 99% for the whole download.
    @Test func anEstimateNoLargerThanTheBytesIsIgnoredAndFragmentsGiveTheFraction() {
        var progress = DownloadProgress()
        progress.expect(parts: 1, size: nil)
        let lines: [(Double, Double, Int)] = [
            (1024, 1024, 0), (3072, 390_144, 0), (261_120, 49_548_288, 0),
            (40_000_000, 120_000_000, 57), (90_000_000, 120_000_000, 190),
        ]
        var shown: [Double] = []
        for (done, estimate, index) in lines {
            if let value = progress.update(done: done, total: estimate, fragments: Fragments(index: index, count: 381), estimated: true) {
                shown.append(value)
            }
        }
        #expect(shown.allSatisfy { $0 < 0.6 })
        #expect(abs((shown.last ?? 0) - 190.0 / 381) < 0.02)
        #expect(progress.size.map { $0 > 1024 } ?? true)
    }

    @Test func oneFileRisesWithItsBytesAndStopsShortOfDone() {
        var progress = DownloadProgress()
        #expect(progress.update(done: 25, total: 100) == 0.25)
        #expect(progress.update(done: 100, total: 100) == DownloadProgress.ceiling)
    }

    /// With YouTube's video then audio the bar sat full during the audio part.
    /// Knowing the whole size up front (yt-dlp's `filesize_approx` for the merged format), the
    /// audio continues from where the video ended instead.
    @Test func aSecondPartContinuesInsteadOfStartingOver() {
        var progress = DownloadProgress()
        progress.expect(parts: 2, size: 1000)
        #expect(progress.update(done: 450, total: 900) == 0.45)
        #expect(progress.update(done: 900, total: 900) == 0.9)
        #expect(progress.update(done: 0, total: 100) == 0.9)
        #expect(progress.update(done: 50, total: 100) == 0.95)
        #expect(progress.update(done: 100, total: 100) == DownloadProgress.ceiling)
        #expect(progress.size == 1000)
    }

    /// Without a total size, each known part takes an equal share: the video part ends at half,
    /// never at the ceiling.
    @Test func knownPartsWithoutATotalShareTheBarEqually() {
        var progress = DownloadProgress()
        progress.expect(parts: 2, size: nil)
        #expect(progress.update(done: 900, total: 900) == 0.5)
        #expect(progress.update(done: 50, total: 100) == 0.75)
    }

    /// Fragmented downloads (HLS, DASH) may give no byte total; the fragment count stands in.
    @Test func fragmentsStandInForAMissingTotal() {
        var progress = DownloadProgress()
        #expect(progress.update(done: 1000, total: nil, fragments: Fragments(index: 5, count: 20)) == 0.25)
        #expect(progress.update(done: 4000, total: nil, fragments: Fragments(index: 20, count: 20)) == DownloadProgress.ceiling)
    }

    /// A realistic YouTube download as the parser sees it: the info line (format "137+140",
    /// about 50 MB in all), the video part in many steps, then the audio part. The fraction
    /// starts near 0, only rises, is never nil once bytes are known and reaches the ceiling at
    /// the end; the finished file then completes it.
    @Test func aRealisticTwoPartDownloadRisesFromZeroToTheEnd() throws {
        let video = 45_000_000.0
        let audio = 5_000_000.0
        var lines = ["OVH-INFO Xy12AbCd-34\thttps://i.ytimg.com/vi/Xy12AbCd-34/hq.jpg\t137+140\t50000000\tA talk"]
        lines += stride(from: 0.0, through: video, by: 1_024_000).map { "OVH-PROGRESS \(Int($0)) \(Int(video)) NA NA NA" }
        lines.append("OVH-PROGRESS \(Int(video)) \(Int(video)) NA NA NA")
        lines += stride(from: 0.0, through: audio, by: 256_000).map { "OVH-PROGRESS \(Int($0)) NA \(audio) NA NA" }
        lines.append("OVH-PROGRESS \(Int(audio)) NA \(audio) NA NA")

        var progress = DownloadProgress()
        var fractions: [Double?] = []
        for line in lines {
            switch YtDlpOutput.parse(line) {
            case let .info(info): progress.expect(parts: info.parts, size: info.size.map(Double.init))
            case let .bytes(done, total, fragments, estimated):
                fractions.append(progress.update(done: done, total: total, fragments: fragments, estimated: estimated))
            default: Issue.record("unparsed: \(line)")
            }
        }
        let values = fractions.compactMap { $0 }
        #expect(values.count == fractions.count, "never nil once bytes are known")
        #expect(values.first == 0)
        #expect(zip(values, values.dropFirst()).allSatisfy { $0 <= $1 }, "only rises")
        #expect(values.last == DownloadProgress.ceiling)
        // Mid-way through the audio part the bar is past the video's share, not stuck at the end.
        let videoEnd = try #require(values.firstIndex { $0 >= 0.9 })
        #expect(values[videoEnd] < 0.91)
        #expect(values.count - videoEnd > 10)
    }

    @Test func aSecondPartBeforeTheFirstReachedItsEndNeverGoesBack() {
        var progress = DownloadProgress()
        _ = progress.update(done: 800, total: 900)
        let values = [(0.0, 100.0), (50, 100), (100, 100)].map { progress.update(done: $0.0, total: $0.1)! }
        #expect(values == [0.9, 0.95, DownloadProgress.ceiling])
    }

    @Test func anUnknownSizeIsIndeterminateUntilAValueIsShown() {
        var progress = DownloadProgress()
        #expect(progress.update(done: 10, total: nil) == nil)
        #expect(progress.update(done: 50, total: 100) == 0.5)
        #expect(progress.update(done: 60, total: nil) == 0.5)
    }

    /// "it shows of 632 MB, then 624 MB". Drifting DASH estimates keep the
    /// first total; the fraction is taken against it and never goes back.
    @Test func aDriftingEstimateKeepsTheFirstTotal() {
        var progress = DownloadProgress()
        var fractions: [Double?] = []
        for (done, estimate) in [(100e6, 617.6e6), (200e6, 629.4e6), (300e6, 632e6), (400e6, 624e6)] {
            fractions.append(progress.update(done: done, total: estimate, estimated: true))
            #expect(progress.size == 617_600_000)
        }
        #expect(fractions.last == 400e6 / 617.6e6)
        let values = fractions.compactMap { $0 }
        #expect(zip(values, values.dropFirst()).allSatisfy { $0 <= $1 })
    }

    @Test func theInfoLineSizeWinsOverEstimates() {
        var progress = DownloadProgress()
        progress.expect(parts: 2, size: 600e6)
        _ = progress.update(done: 100e6, total: 640e6, estimated: true)
        #expect(progress.size == 600_000_000)
    }

    @Test func anEstimateOffByMoreThanATenthReplacesTheTotalButTheBarNeverGoesBack() {
        var progress = DownloadProgress()
        #expect(progress.update(done: 50e6, total: 100e6, estimated: true) == 0.5)
        #expect(progress.update(done: 60e6, total: 200e6, estimated: true) == 0.5)
        #expect(progress.size == 200_000_000)
    }

    @Test func anExactTotalReplacesTheEstimate() {
        var progress = DownloadProgress()
        _ = progress.update(done: 10e6, total: 100e6, estimated: true)
        _ = progress.update(done: 20e6, total: 104e6)
        #expect(progress.size == 104_000_000)
    }

    @Test func theParserMarksAnEstimatedTotal() {
        #expect(YtDlpOutput.parse("OVH-PROGRESS 50 NA 200 3 12") == .bytes(done: 50, total: 200, fragments: Fragments(index: 3, count: 12), estimated: true))
        #expect(YtDlpOutput.parse("OVH-PROGRESS 50 100 200") == .bytes(done: 50, total: 100))
    }

    /// A 4K DASH video: "99% of 467 MB" with 180 MB on disk. yt-dlp's
    /// fragment downloader reports cumulative bytes, but a retried fragment steps them back a
    /// little; that was taken for the audio part starting, adding the whole video estimate.
    @Test func aRetriedFragmentIsNotANewPart() throws {
        var progress = DownloadProgress()
        progress.expect(parts: 2, size: 467.3e6)
        var last: Double?
        for index in 1...56 {
            let done = Double(index) * 3.2e6
            last = progress.update(done: done, total: done / Double(index) * 150, fragments: Fragments(index: index, count: 150), estimated: true)
        }
        // Fragment 57 is retried: its partial bytes are taken back.
        let retried = progress.update(done: 179.0e6, total: 460e6, fragments: Fragments(index: 56, count: 150), estimated: true)
        let value = try #require(retried)
        #expect(value == last)
        #expect(value < 0.4)
        #expect(progress.size == 467_300_000)
    }

    /// The audio part of a fragmented download restarts its fragment count: that is the new part.
    @Test func aFragmentedSecondPartStartsWhenTheFragmentCountRestarts() throws {
        var progress = DownloadProgress()
        progress.expect(parts: 2, size: 500e6)
        _ = progress.update(done: 450e6, total: 450e6, fragments: Fragments(index: 90, count: 90), estimated: true)
        let made = progress.update(done: 5e6, total: 50e6, fragments: Fragments(index: 1, count: 10), estimated: true)
        let audio = try #require(made)
        #expect(abs(audio - 455e6 / 500e6) < 0.001)
    }

    @Test func moreBytesThanTheTotalStayBelowTheCeiling() {
        var progress = DownloadProgress()
        #expect(progress.update(done: 300, total: 200) == DownloadProgress.ceiling)
    }
}

struct YtDlpCommandTests {
    private let folder = URL(fileURLWithPath: "/tmp/Downloads")
    private let ffmpeg = URL(fileURLWithPath: "/opt/homebrew/bin/ffmpeg")

    @Test func theLinkIsOneArgumentAfterTheEndOfOptions() throws {
        let link = try #require(URL(string: "https://example.com/watch?v=abc&list=x%20y"))
        let arguments = try YtDlpCommand.arguments(link: link, folder: folder, ffmpeg: ffmpeg)
        #expect(arguments.suffix(2) == ["--", "https://example.com/watch?v=abc&list=x%20y"])
        #expect(arguments.filter { $0 == "--" }.count == 1)
    }

    @Test func theOptionsAskForMachineReadableOutputIntoTheFolder() throws {
        let arguments = try YtDlpCommand.arguments(
            link: #require(URL(string: "https://example.com/v")), folder: folder, ffmpeg: ffmpeg
        )
        func value(after flag: String) -> String? {
            arguments.firstIndex(of: flag).map { arguments[$0 + 1] }
        }
        #expect(value(after: "-P") == "/tmp/Downloads")
        #expect(value(after: "--ffmpeg-location") == "/opt/homebrew/bin/ffmpeg")
        #expect(value(after: "--progress-template")?.hasPrefix("download:OVH-PROGRESS ") == true)
        #expect(value(after: "--print") == "after_move:OVH-FILE %(filepath)s")
        #expect(value(after: "-S") == "lang,quality,res,fps,hdr:12,vcodec,acodec:aac")
        #expect(!arguments.contains("-t"))
        #expect(value(after: "--color") == "never")
        #expect(arguments.contains("--newline"))
        #expect(arguments.contains("--no-playlist"))
        #expect(arguments.contains("before_dl:OVH-INFO %(id)s\t%(thumbnail)s\t%(format_id)s\t%(filesize,filesize_approx)s\t%(title)s"))
    }

    /// A GUI app's PATH has no Homebrew folder, so yt-dlp could not find deno and YouTube
    /// extraction degraded; the runtime is named explicitly.
    @Test func aFoundJavaScriptRuntimeIsNamedForYtDlp() throws {
        let link = try #require(URL(string: "https://example.com/v"))
        let deno = URL(fileURLWithPath: "/opt/homebrew/bin/deno")
        let with = try YtDlpCommand.arguments(link: link, folder: folder, ffmpeg: ffmpeg, jsRuntime: deno)
        #expect(with.firstIndex(of: "--js-runtimes").map { with[$0 + 1] } == "deno:/opt/homebrew/bin/deno")
        #expect(with.suffix(2) == ["--", "https://example.com/v"])
        let without = try YtDlpCommand.arguments(link: link, folder: folder, ffmpeg: ffmpeg)
        #expect(!without.contains("--js-runtimes"))
    }

    @Test func theToolFoldersComeFirstOnThePath() {
        let tools = DownloadTools(
            ytDlp: URL(fileURLWithPath: "/opt/homebrew/bin/yt-dlp"),
            ffmpeg: URL(fileURLWithPath: "/opt/homebrew/bin/ffmpeg"),
            deno: URL(fileURLWithPath: "/usr/local/bin/deno")
        )
        let env = YtDlpCommand.environment(base: ["PATH": "/usr/bin:/bin", "HOME": "/Users/someone"], tools: tools)
        let appBin = ToolLocator.appBinFolder
        #expect(env["PATH"] == "/opt/homebrew/bin:/usr/local/bin:\(appBin):/usr/bin:/bin")
        #expect(env["HOME"] == "/Users/someone")
        let bare = YtDlpCommand.environment(base: [:], tools: tools)
        #expect(bare["PATH"] == "/opt/homebrew/bin:/usr/local/bin:\(appBin):/usr/bin:/bin:/usr/sbin:/sbin")
    }

    @Test(arguments: ["file:///etc/passwd", "ftp://example.com/v", "javascript:alert(1)", "https://", "-o/tmp/x"])
    func onlyWebLinksAreAccepted(_ text: String) {
        let link = URL(string: text) ?? URL(fileURLWithPath: text)
        #expect(throws: DownloadError.notAWebLink) {
            try YtDlpCommand.arguments(link: link, folder: folder, ffmpeg: ffmpeg)
        }
    }
}

struct ToolLocatorTests {
    @Test func bothToolsFoundInTheFirstFolderThatHasThem() throws {
        let present: Set<String> = ["/usr/local/bin/yt-dlp", "/opt/homebrew/bin/yt-dlp", "/opt/homebrew/bin/ffmpeg"]
        let tools = try ToolLocator.locate(in: ["/opt/homebrew/bin", "/usr/local/bin"]) { present.contains($0) }.get()
        #expect(tools.ytDlp.path == "/opt/homebrew/bin/yt-dlp")
        #expect(tools.ffmpeg.path == "/opt/homebrew/bin/ffmpeg")
        #expect(tools.deno == nil)
    }

    @Test func denoIsFoundWhenPresentAndOptionalWhenNot() throws {
        let present: Set<String> = ["/opt/homebrew/bin/yt-dlp", "/opt/homebrew/bin/ffmpeg", "/opt/homebrew/bin/deno"]
        let tools = try ToolLocator.locate(in: ["/opt/homebrew/bin"]) { present.contains($0) }.get()
        #expect(tools.deno?.path == "/opt/homebrew/bin/deno")
    }

    @Test func missingToolsSayWhatToInstall() {
        #expect(ToolLocator.locate(in: ["/opt/homebrew/bin"]) { _ in false }
            == .failure(.missingTools("Install yt-dlp and ffmpeg: brew install yt-dlp ffmpeg")))
        #expect(ToolLocator.locate(in: ["/opt/homebrew/bin"]) { $0.hasSuffix("ffmpeg") }
            == .failure(.missingTools("Install yt-dlp: brew install yt-dlp")))
        #expect(ToolLocator.locate(in: ["/opt/homebrew/bin"]) { $0.hasSuffix("yt-dlp") }
            == .failure(.missingTools("Install ffmpeg: brew install ffmpeg")))
    }

    @Test func theAppsOwnBinFolderIsInApplicationSupport() {
        #expect(ToolLocator.appBinFolder(home: "/Users/someone")
            == "/Users/someone/Library/Application Support/Overhead/bin")
    }

    @Test func theAppsOwnBinFolderIsSearchedBeforeHomebrew() throws {
        let appBin = ToolLocator.appBinFolder
        #expect(ToolLocator.searchPaths == [appBin, "/opt/homebrew/bin", "/usr/local/bin"])
        let present: Set<String> = [
            "\(appBin)/yt-dlp", "\(appBin)/ffmpeg", "/opt/homebrew/bin/yt-dlp", "/opt/homebrew/bin/ffmpeg",
        ]
        let tools = try ToolLocator.locate { present.contains($0) }.get()
        #expect(tools.ytDlp.path == "\(appBin)/yt-dlp")
        #expect(tools.ffmpeg.path == "\(appBin)/ffmpeg")
    }

    @Test func ffmpegAndFfprobeComeFromTheAppsOwnFolderFirst() {
        let appBin = ToolLocator.appBinFolder
        let found = FFmpegLocator.locate { $0.hasPrefix(appBin) || $0.hasPrefix("/opt/homebrew/bin/") }
        #expect(found?.ffmpeg.path == "\(appBin)/ffmpeg")
        #expect(found?.ffprobe.path == "\(appBin)/ffprobe")
    }

    @Test func theAppsOwnBinFolderIsOnThePathEvenForHomebrewTools() {
        let tools = DownloadTools(
            ytDlp: URL(fileURLWithPath: "/opt/homebrew/bin/yt-dlp"),
            ffmpeg: URL(fileURLWithPath: "/opt/homebrew/bin/ffmpeg")
        )
        let env = YtDlpCommand.environment(base: ["PATH": "/usr/bin:/bin"], tools: tools)
        #expect(env["PATH"] == "/opt/homebrew/bin:\(ToolLocator.appBinFolder):/usr/bin:/bin")
    }
}

@MainActor
struct YtDlpDownloaderTests {
    private let runner = FakeRunner()
    private let log = EventLog()
    /// A video's job folder is made here; the files the runs report stay outside it.
    private let temp = try! TempDir()
    private var folder: URL { temp.url }
    private let link = URL(string: "https://example.com/v")!

    private func downloader(tools: Result<DownloadTools, DownloadError> = .success(DownloadTools(
        ytDlp: URL(fileURLWithPath: "/opt/homebrew/bin/yt-dlp"),
        ffmpeg: URL(fileURLWithPath: "/opt/homebrew/bin/ffmpeg")
    ))) -> YtDlpDownloader {
        YtDlpDownloader(runner: runner, folder: folder, locate: { tools }, cookieBrowser: { nil })
    }

    @Test func aDownloadReportsProgressThenTheFile() async throws {
        let downloader = downloader()
        downloader.start(link) { log.record($0) }
        let run = try #require(runner.runs.first)
        #expect(run.executable.path == "/opt/homebrew/bin/yt-dlp")
        #expect(run.arguments.last == "https://example.com/v")

        run.stdout("[generic] Extracting URL")
        run.stdout("OVH-PROGRESS 10 100 NA")
        run.stdout("OVH-PROGRESS 100 100 NA")
        run.stdout("OVH-FILE /tmp/Downloads/clip [1].mp4")
        run.exit(0)
        await drainMain()

        #expect(log.events == [
            .progress(0.1, size: 100), .progress(DownloadProgress.ceiling, size: 100),
            .finished(URL(fileURLWithPath: "/tmp/Downloads/clip [1].mp4")),
        ])
        #expect(!downloader.isRunning)
    }

    @Test func theInfoLineIsReportedBeforeProgress() async throws {
        let downloader = downloader()
        downloader.start(link) { log.record($0) }
        let run = try #require(runner.runs.first)
        run.stdout("OVH-INFO abc\thttps://example.com/t.jpg\t18\tNA\tA clip")
        run.stdout("OVH-PROGRESS 10 100 NA")
        await drainMain()
        #expect(log.events == [
            .info(VideoInfo(id: "abc", title: "A clip", thumbnail: URL(string: "https://example.com/t.jpg"))),
            .progress(0.1, size: 100),
        ])
    }

    @Test func aCookieDatabaseMacOSBlocksAsksForFullDiskAccessForThatBrowser() async throws {
        let downloader = YtDlpDownloader(
            runner: runner, folder: folder,
            locate: { .success(DownloadTools(
                ytDlp: URL(fileURLWithPath: "/opt/homebrew/bin/yt-dlp"),
                ffmpeg: URL(fileURLWithPath: "/opt/homebrew/bin/ffmpeg")
            )) },
            cookieBrowser: { "brave" }, log: { _ in }
        )
        downloader.start(link) { log.record($0) }
        let run = try #require(runner.runs.first)
        run.stderr("ERROR: could not find brave cookies database in \"/Users/someone/Library\"")
        run.exit(1)
        await drainMain()
        #expect(log.reasons == ["Overhead needs Full Disk Access to read Brave cookies"])
        if case let .failed(failure) = log.events.first {
            #expect(failure.fix == .fullDiskAccess)
            #expect(failure.detail.contains("could not find brave cookies database"))
        } else {
            Issue.record("expected a failure")
        }
    }

    @Test func theProcessGetsTheRuntimeAndAPathWithTheToolFolder() throws {
        let downloader = downloader(tools: .success(DownloadTools(
            ytDlp: URL(fileURLWithPath: "/opt/homebrew/bin/yt-dlp"),
            ffmpeg: URL(fileURLWithPath: "/opt/homebrew/bin/ffmpeg"),
            deno: URL(fileURLWithPath: "/opt/homebrew/bin/deno")
        )))
        downloader.start(link) { log.record($0) }
        let run = try #require(runner.runs.first)
        #expect(run.arguments.contains("deno:/opt/homebrew/bin/deno"))
        #expect(run.environment["PATH"]?.hasPrefix("/opt/homebrew/bin:") == true)
    }

    @Test func aFailureKeepsYtDlpsFullErrorTextInTheLog() async throws {
        let lines = LogLines()
        let downloader = YtDlpDownloader(
            runner: runner, folder: folder,
            locate: { .success(DownloadTools(
                ytDlp: URL(fileURLWithPath: "/opt/homebrew/bin/yt-dlp"),
                ffmpeg: URL(fileURLWithPath: "/opt/homebrew/bin/ffmpeg")
            )) },
            log: { lines.lines.append($0) }
        )
        downloader.start(link) { log.record($0) }
        let run = try #require(runner.runs.first)
        let full = "ERROR: [youtube] aBcDeFgHiJk: Sign in to confirm you\u{2019}re not a bot. This helps protect our community."
        run.stderr("WARNING: [youtube] No supported JavaScript runtime could be found.")
        run.stderr(full)
        run.exit(1)
        await drainMain()
        #expect(log.events.count == 1)
        #expect(log.reasons == ["YouTube asks to sign in (bot check); a VPN often causes this"])
        let entry = try #require(lines.lines.last)
        #expect(entry.contains(full))
        #expect(entry.contains("No supported JavaScript runtime"))
        #expect(entry.contains("exit 1"))
    }

    @Test func missingToolsFailAtOnceWithTheInstallLine() {
        let downloader = downloader(tools: .failure(.missingTools("Install yt-dlp: brew install yt-dlp")))
        downloader.start(link) { log.record($0) }
        #expect(runner.runs.isEmpty)
        #expect(log.events.count == 1)
        #expect(log.reasons == ["Install yt-dlp: brew install yt-dlp"])
        #expect(downloader.missingTools == "Install yt-dlp: brew install yt-dlp")
    }

    @Test func aNonWebLinkFailsWithoutRunningAnything() {
        let downloader = downloader()
        downloader.start(URL(fileURLWithPath: "/etc/hosts")) { log.record($0) }
        #expect(runner.runs.isEmpty)
        #expect(log.events.count == 1)
        #expect(log.reasons == ["That is not a web link"])
    }

    @Test func aFailedDownloadGivesYtDlpsReason() async throws {
        let downloader = downloader()
        downloader.start(link) { log.record($0) }
        let run = try #require(runner.runs.first)
        run.stderr("ERROR: [generic] Unsupported URL: https://example.com/v")
        run.exit(1)
        await drainMain()
        #expect(log.events.count == 1)
        #expect(log.reasons == ["Unsupported URL: https://example.com/v"])
    }

    @Test func aCleanExitWithoutAFileIsAFailure() async throws {
        let downloader = downloader()
        downloader.start(link) { log.record($0) }
        try #require(runner.runs.first).exit(0)
        await drainMain()
        #expect(log.events.count == 1)
        #expect(log.reasons == ["yt-dlp finished without a file"])
    }

    @Test func aProcessThatCannotLaunchFails() {
        runner.failToLaunch = true
        let downloader = downloader()
        downloader.start(link) { log.record($0) }
        #expect(log.events.count == 1)
        #expect(log.reasons == ["Could not start yt-dlp"])
    }

    @Test func subtitleFilesNeverDriveTheBar() async throws {
        let downloader = downloader()
        downloader.start(link) { log.record($0) }
        let run = try #require(runner.runs.first)
        run.stdout("OVH-INFO abc\tNA\t137+140\t1000\tA clip")
        run.stdout("OVH-PROGRESS 50 100 NA NA NA /tmp/Downloads/A clip [abc].en-orig.vtt")
        run.stdout("OVH-PROGRESS 100 100 NA NA NA /tmp/Downloads/A clip [abc].en-orig.vtt")
        run.stdout("OVH-PROGRESS 400 800 NA NA NA /tmp/Downloads/A clip [abc].f137.mp4.part")
        run.stdout("OVH-PROGRESS 800 800 NA NA NA /tmp/Downloads/A clip [abc].f137.mp4")
        run.stdout("OVH-PROGRESS 100 200 NA NA NA /tmp/Downloads/A clip [abc].f140.m4a")
        await drainMain()
        let progress = log.events.compactMap { if case let .progress(value, size, _) = $0 { (value, size) } else { nil } }
        #expect(progress.map(\.0) == [0.4, 0.8, 0.9])
        #expect(progress.allSatisfy { $0.1 == 1000 })
    }

    @Test func postProcessingIsAnIndeterminateFinishWithTheSizeKept() async throws {
        let downloader = downloader()
        downloader.start(link) { log.record($0) }
        let run = try #require(runner.runs.first)
        run.stdout("OVH-PROGRESS 100 100 NA NA NA /tmp/Downloads/clip.mp4")
        run.stdout("OVH-FINISHING Merger")
        run.stdout("OVH-FINISHING EmbedSubtitle")
        await drainMain()
        #expect(log.events == [.progress(DownloadProgress.ceiling, size: 100), .progress(nil, size: 100)])
    }

    /// An mp3 track: the bytes, ExtractAudio, the moved file, a clean exit - finished, never
    /// left at the ceiling.
    @Test func anAudioTrackEndsFinishedAfterItsExtraction() async throws {
        let downloader = downloader()
        downloader.start(link) { log.record($0) }
        let run = try #require(runner.runs.first)
        run.stdout("OVH-INFO a1\tNA\t251\t4000\tSong")
        run.stdout("OVH-PROGRESS 4000 4000 NA NA NA /tmp/Downloads/Song [a1].webm")
        run.stdout("OVH-FINISHING ExtractAudio")
        run.stdout("OVH-FINISHING MoveFiles")
        run.stdout("OVH-FILE /tmp/Downloads/Song [a1].mp3")
        run.exit(0)
        await drainMain()
        #expect(log.events.last == .finished(URL(fileURLWithPath: "/tmp/Downloads/Song [a1].mp3")))
    }

    /// One link yielding several files in one run (a carousel, a post with several videos):
    /// each new item's info line starts its bar from zero with its own size; the bar never
    /// stays at the ceiling from the item before ("99% of 19,6 MB").
    @Test func aSecondItemInOneRunStartsItsBarAgain() async throws {
        let downloader = downloader()
        downloader.start(link) { log.record($0) }
        let run = try #require(runner.runs.first)
        run.stdout("OVH-INFO a1\tNA\t251\t4000\tFirst")
        run.stdout("OVH-PROGRESS 4000 4000 NA NA NA /tmp/Downloads/First [a1].webm")
        run.stdout("OVH-FILE /tmp/Downloads/First [a1].mp3")
        run.stdout("OVH-INFO b2\tNA\t251\t2000\tSecond")
        run.stdout("OVH-PROGRESS 500 2000 NA NA NA /tmp/Downloads/Second [b2].webm")
        await drainMain()
        #expect(log.events.last == .progress(0.25, size: 2000))
    }

    @Test func theCheckedTrackIsTheOnlySubtitleAskedInOneRun() async throws {
        let downloader = downloader()
        let probe = VideoProbe(subtitleTrack: SubtitleTrack(code: "en-orig", automatic: true))
        downloader.start(link, options: DownloadOptions(kind: .video, subtitles: true), probe: probe) { log.record($0) }
        #expect(runner.runs.count == 1)
        let main = try #require(runner.runs.first).arguments
        #expect(main.firstIndex(of: "--sub-langs").map { main[$0 + 1] } == "en-orig")
        #expect(!main.contains("--skip-download"))
    }

    @Test func noTrackFoundDownloadsWithoutSubtitlesAndSaysSoInTheLog() throws {
        let lines = LogLines()
        let downloader = YtDlpDownloader(
            runner: runner, folder: folder,
            locate: { .success(DownloadTools(ytDlp: URL(fileURLWithPath: "/y"), ffmpeg: URL(fileURLWithPath: "/f"))) },
            cookieBrowser: { nil }, log: { lines.lines.append($0) }
        )
        downloader.start(link, options: DownloadOptions(kind: .video, subtitles: true), probe: VideoProbe()) { log.record($0) }
        #expect(runner.runs.count == 1)
        #expect(!runner.runs[0].arguments.contains("--sub-langs"))
        #expect(lines.lines.contains { $0.contains("without subtitles") })
    }

    @Test func theCheckedHeightIsDownloaded() throws {
        let downloader = downloader()
        let probe = VideoProbe(formats: VideoFormats(heights: [HeightChoice(height: 2160, codec: .vp9)]))
        downloader.start(link, options: DownloadOptions(quality: .height(2160)), probe: probe) { log.record($0) }
        let args = try #require(runner.runs.first).arguments
        #expect(args.firstIndex(of: "--merge-output-format").map { args[$0 + 1] } == "mkv")
    }

    @Test func cancelStopsTheProcessAndEndsQuietly() async throws {
        let downloader = downloader()
        downloader.start(link) { log.record($0) }
        let run = try #require(runner.runs.first)
        run.stdout("OVH-PROGRESS 10 100 NA")
        await drainMain()

        downloader.cancel()
        #expect(runner.terminated == 1)
        run.stderr("ERROR: Interrupted by user")
        run.exit(15)
        await drainMain()

        #expect(log.events == [.progress(0.1, size: 100), .cancelled])
    }

    @Test func aSecondStartWhileRunningIsRefused() throws {
        let downloader = downloader()
        downloader.start(link) { log.record($0) }
        downloader.start(link) { log.record($0) }
        #expect(runner.runs.count == 1)
    }
}

/// The metadata run started with a choosing card: subtitle track and formats in one line.
@MainActor
struct YtDlpProberTests {
    private let runner = FakeRunner()
    private let link = URL(string: "https://example.com/v")!
    private let tools = DownloadTools(ytDlp: URL(fileURLWithPath: "/opt/homebrew/bin/yt-dlp"), ffmpeg: URL(fileURLWithPath: "/opt/homebrew/bin/ffmpeg"))

    final class Answers {
        var probes: [VideoProbe] = []
    }

    @Test func oneLineGivesTheTrackAndTheHeights() async throws {
        let answers = Answers()
        let prober = YtDlpProber(runner: runner, locate: { [tools] in .success(tools) }, cookieBrowser: { nil }, after: { _, _ in })
        prober.probe(link) { answers.probes.append($0) }
        let run = try #require(runner.runs.first)
        #expect(run.arguments.contains("--skip-download"))
        run.stdout(#"OVH-SUBS {"language": "en", "automatic_captions": {"en-orig": [{"name": "English (Original)"}]}, "formats": [{"vcodec": "avc1.64", "height": 1080}]}"#)
        run.exit(0)
        await drainMain()
        #expect(answers.probes == [VideoProbe(
            subtitleTrack: SubtitleTrack(code: "en-orig", automatic: true),
            formats: VideoFormats(heights: [HeightChoice(height: 1080, codec: .avc1)])
        )])
    }

    @Test func aFailedRunAnswersNothingFound() async throws {
        let answers = Answers()
        let prober = YtDlpProber(runner: runner, locate: { [tools] in .success(tools) }, cookieBrowser: { nil }, after: { _, _ in })
        prober.probe(link) { answers.probes.append($0) }
        try #require(runner.runs.first).exit(1)
        await drainMain()
        #expect(answers.probes == [VideoProbe()])
    }

    /// the language check waited over a minute on a slow YouTube answer.
    @Test func aSlowRunIsStoppedAtItsLimitAndAnswersOnce() async throws {
        let answers = Answers()
        var timers: [(TimeInterval, @MainActor () -> Void)] = []
        let prober = YtDlpProber(
            runner: runner, locate: { [tools] in .success(tools) }, cookieBrowser: { nil },
            after: { delay, work in timers.append((delay, work)) }
        )
        prober.probe(link) { answers.probes.append($0) }
        let timer = try #require(timers.first)
        #expect(timer.0 == YtDlpProber.timeout)
        timer.1()
        #expect(runner.terminated == 1)
        #expect(answers.probes == [VideoProbe()])
        try #require(runner.runs.first).exit(15)
        await drainMain()
        timer.1()
        #expect(answers.probes == [VideoProbe()])
        #expect(runner.terminated == 1)
    }

    @Test func cancelStopsTheRunAndNeverAnswers() async throws {
        let answers = Answers()
        let prober = YtDlpProber(runner: runner, locate: { [tools] in .success(tools) }, cookieBrowser: { nil }, after: { _, _ in })
        prober.probe(link) { answers.probes.append($0) }
        prober.cancel()
        #expect(runner.terminated == 1)
        try #require(runner.runs.first).exit(15)
        await drainMain()
        #expect(answers.probes.isEmpty)
    }

    @Test func missingToolsAnswerNothingFoundAtOnce() {
        let answers = Answers()
        let prober = YtDlpProber(runner: runner, locate: { .failure(.missingTools("x")) }, cookieBrowser: { nil }, after: { _, _ in })
        prober.probe(link) { answers.probes.append($0) }
        #expect(answers.probes == [VideoProbe()])
        #expect(runner.runs.isEmpty)
    }
}

/// The real `Process` boundary, with a shell script standing in for yt-dlp (no network, no
/// real yt-dlp).
@MainActor
struct SystemProcessRunnerTests {
    @Test func theRealRunnerPassesTheLinkAsOneArgumentAndReadsEveryLine() async throws {
        let temp = try TempDir()
        let bin = temp.url.appendingPathComponent("bin", isDirectory: true)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let argsFile = temp.url.appendingPathComponent("args.txt")
        let output = temp.url.appendingPathComponent("clip.mp4")
        try script(at: bin.appendingPathComponent("yt-dlp"), """
        #!/bin/sh
        for a in "$@"; do printf '%s\\n' "$a" >> '\(argsFile.path)'; done
        echo 'OVH-PROGRESS 1 4 NA'
        echo 'some noise' 1>&2
        echo 'OVH-PROGRESS 4 4 NA'
        : > '\(output.path)'
        echo 'OVH-FILE \(output.path)'
        exit 0
        """)
        try script(at: bin.appendingPathComponent("ffmpeg"), "#!/bin/sh\nexit 0\n")

        let downloader = YtDlpDownloader(
            runner: SystemProcessRunner(),
            folder: temp.url,
            locate: { ToolLocator.locate(in: [bin.path]) { FileManager.default.isExecutableFile(atPath: $0) } }
        )
        let log = EventLog()
        let link = try #require(URL(string: "https://example.com/watch?v=a b'c&x=$(touch /tmp/no)"))
        let finished = AsyncStream<Void>.makeStream()
        downloader.start(link) { event in
            log.record(event)
            if case .finished = event { finished.continuation.finish() }
            if case .failed = event { finished.continuation.finish() }
        }
        for await _ in finished.stream {}

        #expect(log.events == [.progress(0.25, size: 4), .progress(DownloadProgress.ceiling, size: 4), .finished(output)])
        let received = try String(contentsOf: argsFile, encoding: .utf8).split(separator: "\n").map(String.init)
        #expect(received.suffix(2) == ["--", link.absoluteString])
    }

    @Test func aFailingToolReportsItsErrorLine() async throws {
        let temp = try TempDir()
        let bin = temp.url.appendingPathComponent("bin", isDirectory: true)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        try script(at: bin.appendingPathComponent("yt-dlp"), "#!/bin/sh\necho 'ERROR: Video unavailable' 1>&2\nexit 1\n")
        try script(at: bin.appendingPathComponent("ffmpeg"), "#!/bin/sh\nexit 0\n")
        let downloader = YtDlpDownloader(
            runner: SystemProcessRunner(),
            folder: temp.url,
            locate: { ToolLocator.locate(in: [bin.path]) { FileManager.default.isExecutableFile(atPath: $0) } }
        )
        let log = EventLog()
        let done = AsyncStream<Void>.makeStream()
        downloader.start(URL(string: "https://example.com/v")!) { event in
            log.record(event)
            done.continuation.finish()
        }
        for await _ in done.stream {}
        #expect(log.events.count == 1)
        #expect(log.reasons == ["Video unavailable"])
    }

    /// Starts `body` under the real runner, stops it after its first line, and answers how many
    /// seconds the exit took (nil past `limit`).
    /// The limit is wide on purpose (#28): under the full suite's load a process start and the
    /// runner's 3 s kill timer can lag by tens of seconds. The children sleep far longer than the
    /// limit, so a run that waited for them, or was never killed, still fails.
    private func secondsToExitAfterStop(_ body: String, limit: Double = 60) async throws -> Double? {
        let temp = try TempDir()
        let tool = temp.url.appendingPathComponent("tool")
        try script(at: tool, "#!/bin/sh\n" + body)
        let exited = AsyncStream<Void>.makeStream()
        let ready = AsyncStream<Void>.makeStream()
        let process = try SystemProcessRunner().run(
            tool, arguments: [], environment: [:],
            stdout: { _ in ready.continuation.finish() }, stderr: { _ in },
            exit: { _ in exited.continuation.finish() }
        )
        for await _ in ready.stream {}
        let start = Date()
        process.terminate()
        let timer = Task {
            try? await Task.sleep(for: .seconds(limit))
            exited.continuation.finish()
        }
        for await _ in exited.stream {}
        timer.cancel()
        let took = Date().timeIntervalSince(start)
        return took < limit ? took : nil
    }

    /// A run that ends on its own keeps reading until its pipes close, even past the short
    /// drain a stopped run gets (a busy Mac can delay the last line).
    @Test func aToolThatEndsOnItsOwnDeliversALateLastLineBeforeExit() async throws {
        let temp = try TempDir()
        let tool = temp.url.appendingPathComponent("tool")
        try script(at: tool, "#!/bin/sh\n(sleep 2; echo 'OVH-FILE /tmp/x.mp4') &\nexit 0\n")
        let lines = Lines()
        let exited = AsyncStream<Void>.makeStream()
        _ = try SystemProcessRunner().run(
            tool, arguments: [], environment: [:],
            stdout: { lines.add($0) }, stderr: { _ in },
            exit: { _ in lines.add("exit"); exited.continuation.finish() }
        )
        for await _ in exited.stream {}
        #expect(lines.all == ["OVH-FILE /tmp/x.mp4", "exit"])
    }

    private final class Lines: @unchecked Sendable {
        private let lock = NSLock()
        private var lines: [String] = []
        func add(_ line: String) { lock.withLock { lines.append(line) } }
        var all: [String] { lock.withLock { lines } }
    }

    /// yt-dlp's ffmpeg child (live streams, m3u8) holds our pipes open after yt-dlp itself ends.
    @Test func aStoppedToolWhoseChildHoldsTheOutputStillExits() async throws {
        let took = try await secondsToExitAfterStop("trap '' TERM\nsleep 300 &\necho ready\nwait\n")
        #expect(took != nil)
    }

    /// A tool that ignores the interrupt is killed after the grace period.
    @Test func aToolThatIgnoresTheInterruptIsKilled() async throws {
        let took = try await secondsToExitAfterStop("trap '' INT TERM\nsleep 300 &\necho ready\nwhile :; do sleep 1; done\n")
        #expect(took != nil)
    }

    private func script(at url: URL, _ text: String) throws {
        try Data(text.utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
    }
}

/// The real yt-dlp, run only when it is installed, against a server on this Mac's loopback
/// address serving a few bytes the test writes: no internet, no real video.
@MainActor
struct RealYtDlpTests {
    @Test(.enabled(if: FileManager.default.isExecutableFile(atPath: "/opt/homebrew/bin/yt-dlp")), arguments: [
        DownloadOptions(),
        DownloadOptions(kind: .video, quality: .height(1080), subtitles: true),
        DownloadOptions(kind: .video, quality: .height(720)),
        DownloadOptions(kind: .audio, audioFormat: .m4a),
        DownloadOptions(kind: .audio, audioFormat: .mp3),
    ])
    func theRealToolAcceptsEveryChoice(_ choice: DownloadOptions) async throws {
        try await acceptsEveryOption(choice)
    }

    /// The exact-height selections (MP4 by H.264 or AV1, MKV for VP9) parse in the real tool.
    @Test(.enabled(if: FileManager.default.isExecutableFile(atPath: "/opt/homebrew/bin/yt-dlp")), arguments: [2160, 1440, 1080])
    func theRealToolAcceptsEveryHeight(_ height: Int) async throws {
        let formats = VideoFormats(heights: [
            HeightChoice(height: 2160, codec: .vp9), HeightChoice(height: 1440, codec: .av01), HeightChoice(height: 1080, codec: .avc1),
        ])
        try await acceptsEveryOption(DownloadOptions(quality: .height(height)), formats: formats)
    }

    private func acceptsEveryOption(_ choice: DownloadOptions, formats: VideoFormats? = nil) async throws {
        let temp = try TempDir()
        let tools = try ToolLocator.locate().get()
        let arguments = try YtDlpCommand.arguments(
            link: #require(URL(string: "http://127.0.0.1:9/none")), folder: temp.url, ffmpeg: tools.ffmpeg,
            jsRuntime: tools.deno, options: choice, formats: formats
        )
        // `--simulate` after our options, then a closed loopback port: option parsing is all
        // that runs. An unknown option exits with code 2 and "error: no such option".
        let options = Array(arguments.prefix { $0 != "--" }) + ["--simulate", "--socket-timeout", "1", "--version"]
        let process = Process()
        process.executableURL = tools.ytDlp
        process.arguments = options
        let err = Pipe()
        process.standardError = err
        process.standardOutput = Pipe()
        try process.run()
        process.waitUntilExit()
        let stderr = String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        #expect(process.terminationStatus == 0, "\(stderr)")
        #expect(!stderr.contains("no such option"))
    }
}

import Foundation
import Testing
@testable import Overhead

struct DownloadOptionsArgumentTests {
    private let folder = URL(fileURLWithPath: "/tmp/Downloads")
    private let ffmpeg = URL(fileURLWithPath: "/opt/homebrew/bin/ffmpeg")
    private let link = URL(string: "https://example.com/v")!

    private func arguments(_ options: DownloadOptions) throws -> [String] {
        try YtDlpCommand.arguments(link: link, folder: folder, ffmpeg: ffmpeg, options: options)
    }

    private func value(after flag: String, in arguments: [String]) -> String? {
        arguments.firstIndex(of: flag).map { arguments[$0 + 1] }
    }

    /// Without the video's formats (the check failed or timed out) a height caps the sort.
    /// Auto without them asks for the best AV1 or H.264 (`HighestAutoTests`).
    @Test(arguments: [
        (DownloadOptions.Quality.auto, "lang,quality,res,fps,hdr:12,vcodec,acodec:aac"),
        (.height(1080), "vcodec:h264,lang,quality,res:1080,fps,hdr:12,acodec:aac"),
        (.height(720), "vcodec:h264,lang,quality,res:720,fps,hdr:12,acodec:aac"),
    ])
    func aVideoIsAnMp4SortedByTheChosenQuality(_ quality: DownloadOptions.Quality, _ sort: String) throws {
        let args = try arguments(DownloadOptions(kind: .video, quality: quality, subtitles: false))
        #expect(value(after: "-S", in: args) == sort)
        #expect(value(after: "--merge-output-format", in: args) == "mp4")
        #expect(value(after: "--remux-video", in: args) == "mp4")
        #expect(!args.contains("-t"))
        #expect(!args.contains("-x"))
        #expect(!args.contains("--embed-subs"))
        #expect(args.suffix(2) == ["--", "https://example.com/v"])
    }

    @Test func anAutomaticOriginalTrackIsTheOnlyOneAsked() throws {
        let args = try YtDlpCommand.arguments(
            link: link, folder: folder, ffmpeg: ffmpeg,
            options: DownloadOptions(kind: .video, quality: .auto, subtitles: true),
            subtitleTrack: SubtitleTrack(code: "en-orig", automatic: true)
        )
        #expect(args.contains("--write-auto-subs"))
        #expect(!args.contains("--write-subs"))
        #expect(value(after: "--sub-langs", in: args) == "en-orig")
        #expect(args.contains("--embed-subs"))
    }

    /// yt-dlp 2026.11.23 keeps the subtitle file beside the video when `--write-subs` is asked
    /// with `--embed-subs`; `--embed-subs` alone fetches the uploaded track and deletes the file.
    @Test func aManualTrackIsEmbeddedWithoutKeepingItsFile() throws {
        let args = try YtDlpCommand.arguments(
            link: link, folder: folder, ffmpeg: ffmpeg,
            options: DownloadOptions(kind: .video, subtitles: true),
            subtitleTrack: SubtitleTrack(code: "de", automatic: false)
        )
        #expect(args.contains("--embed-subs"))
        #expect(!args.contains("--write-subs"))
        #expect(!args.contains("--write-auto-subs"))
        #expect(value(after: "--sub-langs", in: args) == "de")
    }

    @Test func subtitlesWithoutAFoundTrackAskForNone() throws {
        let args = try arguments(DownloadOptions(kind: .video, quality: .auto, subtitles: true))
        #expect(!args.contains("--write-auto-subs"))
        #expect(!args.contains("--write-subs"))
        #expect(!args.contains("--sub-langs"))
        #expect(!args.contains("--embed-subs"))
    }

    @Test func anAudioDownloadIgnoresTheSubtitleChoice() throws {
        let args = try arguments(DownloadOptions(kind: .audio, subtitles: true, audioFormat: .m4a))
        #expect(!args.contains("--embed-subs"))
        #expect(!args.contains("--write-auto-subs"))
        #expect(!args.contains("-S"))
        #expect(!args.contains("--merge-output-format"))
    }

    @Test func m4aAudio() throws {
        let args = try arguments(DownloadOptions(kind: .audio, audioFormat: .m4a))
        #expect(value(after: "-f", in: args) == "ba[ext=m4a]/ba/b")
        #expect(args.contains("-x"))
        #expect(value(after: "--audio-format", in: args) == "m4a")
        #expect(!args.contains("-t"))
    }

    @Test func mp3Audio() throws {
        let args = try arguments(DownloadOptions(kind: .audio, audioFormat: .mp3))
        #expect(value(after: "-f", in: args) == "ba[acodec^=mp3]/ba/b")
        #expect(args.contains("-x"))
        #expect(value(after: "--audio-format", in: args) == "mp3")
    }

    @Test func theFirstDefaultIsBestVideoWithoutSubtitlesAndM4a() {
        #expect(DownloadOptions() == DownloadOptions(kind: .video, quality: .auto, subtitles: false, audioFormat: .m4a))
    }

    @Test func anAudioOnlyDownloadIsOnePart() {
        var progress = DownloadProgress()
        progress.expect(parts: 1, size: nil)
        #expect(progress.update(done: 50, total: 100) == 0.5)
        #expect(YtDlpOutput.parse("OVH-INFO abc\tNA\t140\tNA\tA song") ==
            .info(VideoInfo(id: "abc", title: "A song", thumbnail: nil, parts: 1, size: nil)))
    }
}

struct DownloadOptionsStoreTests {
    @Test func theLastOptionsAreRememberedInUserDefaults() throws {
        let suite = "overhead-tests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let chosen = DownloadOptions(kind: .audio, quality: .height(720), subtitles: true, audioFormat: .mp3)
        DownloadOptionsStore(defaults: defaults).options = chosen
        #expect(DownloadOptionsStore(defaults: defaults).options == chosen)
    }

    @Test func nothingSavedGivesTheFirstDefault() {
        #expect(DownloadOptionsStore().options == DownloadOptions())
    }
}

struct DownloadBoardChoosingTests {
    private let link = URL(string: "https://www.youtube.com/watch?v=Xy12AbCd-34")!
    private let other = URL(string: "https://vimeo.com/123")!
    private let audio = DownloadOptions(kind: .audio, audioFormat: .mp3)

    @Test func aChoosingCardIsNotRunningAndKeepsItsOptions() throws {
        var board = DownloadBoard()
        let idMade = board.choose(link, options: audio, now: 0)
        let id = try #require(idMade)
        let card = try #require(board.cards.first)
        #expect(card.id == id)
        #expect(card.phase == .choosing)
        #expect(card.options == audio)
        #expect(card.site == "YouTube")
        #expect(board.running == nil)
    }

    @Test func aChoosingCardDoesNotBlockAnotherDownload() {
        var board = DownloadBoard()
        board.choose(link, options: audio, now: 0)
        #expect(board.start(other, now: 1) != nil)
        #expect(board.cards.count == 2)
    }

    @Test func theSameLinkIsNotChosenTwice() throws {
        var board = DownloadBoard()
        let firstMade = board.choose(link, options: audio, now: 0)
        let first = try #require(firstMade)
        #expect(board.choose(link, options: DownloadOptions(), now: 1) == first)
        #expect(board.cards.count == 1)
        #expect(board.cards.first?.options == audio)
    }

    @Test func startingAChoosingCardRunsItWithItsOptions() throws {
        var board = DownloadBoard()
        let idMade = board.choose(link, options: DownloadOptions(), now: 0)
        let id = try #require(idMade)
        board.setOptions(id, audio)
        let startedMade = board.begin(id)
        let started = try #require(startedMade)
        #expect(started.link == link)
        #expect(started.options == audio)
        #expect(board.running?.id == id)
    }

    @Test func aChoosingCardStartsBesideARunningOne() throws {
        var board = DownloadBoard()
        board.start(other, now: 0)
        let idMade = board.choose(link, options: audio, now: 1)
        let id = try #require(idMade)
        #expect(board.begin(id)?.isRunning == true)
        #expect(board.runningCards.count == 2)
    }

    @Test func retryKeepsTheCardsOptions() throws {
        var board = DownloadBoard()
        let idMade = board.choose(link, options: audio, now: 0)
        let id = try #require(idMade)
        board.begin(id)
        board.apply(.failed(DownloadFailure("No")), now: 1)
        #expect(board.retry(id, now: 2)?.link == link)
        #expect(board.cards.first?.options == audio)
    }

    @Test func aChoosingCardCanBeDismissed() throws {
        var board = DownloadBoard()
        let idMade = board.choose(link, options: audio, now: 0)
        let id = try #require(idMade)
        board.dismiss(id)
        #expect(board.cards.isEmpty)
    }

    @Test func trimmingDropsEndedCardsBeforeChoosingOnes() throws {
        var board = DownloadBoard()
        board.choose(URL(string: "https://vimeo.com/c")!, options: audio, now: 0)
        for name in ["v1", "v2", "v3", "v4"] {
            board.start(URL(string: "https://vimeo.com/\(name)")!, now: 1)
            board.apply(.failed(DownloadFailure("No")), now: 1)
        }
        board.start(URL(string: "https://vimeo.com/r")!, now: 2)
        board.choose(URL(string: "https://vimeo.com/n")!, options: audio, now: 3)
        // Seven cards: the oldest failed one goes, never the running or a choosing one.
        #expect(board.cards.map(\.link.lastPathComponent) == ["n", "r", "v4", "v3", "v2", "c"])
    }
}

/// yt-dlp's `--print "%(.{language,subtitles,automatic_captions})j"` before the download.
struct SubtitleTrackTests {
    private func probe(language: String?, manual: [String] = [], automatic: [String: String] = [:]) -> String {
        var object: [String: Any] = [:]
        if let language { object["language"] = language }
        if !manual.isEmpty { object["subtitles"] = Dictionary(uniqueKeysWithValues: manual.map { ($0, [["ext": "vtt"]]) }) }
        if !automatic.isEmpty {
            object["automatic_captions"] = automatic.mapValues { [["ext": "vtt", "name": $0]] }
        }
        let data = try! JSONSerialization.data(withJSONObject: object)
        return "OVH-SUBS " + String(decoding: data, as: UTF8.self)
    }

    /// a common case: many translated tracks are tagged -orig too; only the video's language counts.
    @Test func amongManyOrigTracksTheVideosLanguageIsChosen() {
        let line = probe(language: "en", automatic: [
            "en": "English", "en-orig": "English (Original)", "uk-orig": "Ukrainian",
            "te-orig": "Telugu", "ru-orig": "Russian", "es": "Spanish",
        ])
        #expect(SubtitleTrack.choose(fromProbe: line) == SubtitleTrack(code: "en-orig", automatic: true))
    }

    @Test func aManualTrackInTheVideosLanguageWins() {
        let line = probe(language: "de", manual: ["de", "en"], automatic: ["de-orig": "German (Original)"])
        #expect(SubtitleTrack.choose(fromProbe: line) == SubtitleTrack(code: "de", automatic: false))
    }

    @Test func aRegionalLanguageMatchesItsBaseOrigTrack() {
        let line = probe(language: "en-US", automatic: ["en-orig": "English (Original)", "fr-orig": "French"])
        #expect(SubtitleTrack.choose(fromProbe: line) == SubtitleTrack(code: "en-orig", automatic: true))
    }

    @Test func withoutALanguageTheOneOriginalNamedTrackIsChosen() {
        let line = probe(language: nil, automatic: ["ja-orig": "Japanese (Original)", "en": "English"])
        #expect(SubtitleTrack.choose(fromProbe: line) == SubtitleTrack(code: "ja-orig", automatic: true))
    }

    @Test func noLanguageAndManyCandidatesMeansNoSubtitles() {
        let line = probe(language: nil, automatic: ["uk-orig": "Ukrainian", "te-orig": "Telugu"])
        #expect(SubtitleTrack.choose(fromProbe: line) == nil)
    }

    @Test func aLanguageWithoutAnyTrackMeansNoSubtitles() {
        #expect(SubtitleTrack.choose(fromProbe: probe(language: "en")) == nil)
        #expect(SubtitleTrack.choose(fromProbe: "OVH-SUBS {}") == nil)
        #expect(SubtitleTrack.choose(fromProbe: "OVH-SUBS not json") == nil)
        #expect(SubtitleTrack.choose(fromProbe: "[youtube] Extracting URL") == nil)
    }

    @Test func theProbeAsksOnlyForTheLanguagesWithoutDownloading() throws {
        let args = try YtDlpCommand.probeArguments(
            link: URL(string: "https://example.com/v")!, jsRuntime: nil, cookiesFrom: "chrome"
        )
        #expect(args.contains("--skip-download"))
        #expect(args.contains("--no-playlist"))
        #expect(args.contains("OVH-SUBS %(.{language,subtitles,automatic_captions,formats})j"))
        #expect(args.contains("chrome"))
        #expect(args.suffix(2) == ["--", "https://example.com/v"])
    }
}

/// The video's own heights from the metadata run's formats, YouTube's quality menu.
struct VideoFormatsTests {
    private func line(_ formats: [[String: Any]]) -> String {
        let data = try! JSONSerialization.data(withJSONObject: ["language": "en", "formats": formats])
        return SubtitleTrack.probeTag + String(decoding: data, as: UTF8.self)
    }

    private let mixed: [[String: Any]] = [
        ["format_id": "sb0", "vcodec": "none", "acodec": "none", "height": 90],
        ["format_id": "140", "vcodec": "none", "acodec": "mp4a.40.2"],
        ["format_id": "160", "vcodec": "avc1.4d400c", "height": 144],
        ["format_id": "394", "vcodec": "av01.0.00M.08", "height": 144],
        ["format_id": "133", "vcodec": "avc1.4d4015", "height": 240],
        ["format_id": "134", "vcodec": "avc1.4d401e", "height": 360],
        ["format_id": "18", "vcodec": "avc1.42001E", "acodec": "mp4a.40.2", "height": 360],
        ["format_id": "135", "vcodec": "avc1.4d401f", "height": 480],
        ["format_id": "136", "vcodec": "avc1.4d401f", "height": 720],
        ["format_id": "137", "vcodec": "avc1.640028", "height": 1080],
        ["format_id": "248", "vcodec": "vp9", "height": 1080],
        ["format_id": "400", "vcodec": "av01.0.12M.08", "height": 1440],
        ["format_id": "271", "vcodec": "vp9", "height": 1440],
        ["format_id": "313", "vcodec": "vp09.00.51.08", "height": 2160],
        ["format_id": "x", "vcodec": "avc1"],
        ["format_id": "y", "height": 480],
    ]

    @Test func everyHeightHighestFirstWithItsContainer() throws {
        let formats = try #require(VideoFormats.parse(fromProbe: line(mixed)))
        #expect(formats.heights == [
            HeightChoice(height: 2160, codec: .vp9),
            HeightChoice(height: 1440, codec: .av01),
            HeightChoice(height: 1080, codec: .avc1),
            HeightChoice(height: 720, codec: .avc1),
            HeightChoice(height: 480, codec: .avc1),
            HeightChoice(height: 360, codec: .avc1),
            HeightChoice(height: 240, codec: .avc1),
            // AV1 before H.264 at the same height (M3 and later decode it in hardware).
            HeightChoice(height: 144, codec: .av01),
        ])
        #expect(formats.choices == [.auto] + [2160, 1440, 1080, 720, 480, 360, 240, 144].map { .height($0) })
        #expect(formats.heights.first?.isMKV == true)
        #expect(formats.heights[1].isMKV == false)
    }

    @Test func aSmallVideoOffersOnlyItsHeight() throws {
        let formats = try #require(VideoFormats.parse(fromProbe: line([["vcodec": "avc1.42001E", "height": 360]])))
        #expect(formats.choices == [.auto, .height(360)])
    }

    @Test func missingFormatsGiveNothing() {
        #expect(VideoFormats.parse(fromProbe: SubtitleTrack.probeTag + #"{"language": "en"}"#) == nil)
        #expect(VideoFormats.parse(fromProbe: "OVH-SUBS not json") == nil)
        #expect(VideoFormats.parse(fromProbe: line([["vcodec": "none"]])) == nil)
    }

    @Test func withoutFormatsThePickerFallsBack() {
        #expect(VideoFormats.fallbackChoices == [.auto, .height(1080), .height(720)])
    }

    @Test func labelsLikeYouTube() {
        #expect(DownloadOptions.Quality.auto.title == "Auto")
        #expect(DownloadOptions.Quality.height(2160).title == "2160p")
        #expect(DownloadOptions.Quality.height(2160).badge == "4K")
        #expect(DownloadOptions.Quality.height(4320).badge == "8K")
        #expect(DownloadOptions.Quality.height(1440).badge == "HD")
        #expect(DownloadOptions.Quality.height(1080).badge == "HD")
        #expect(DownloadOptions.Quality.height(720).badge == nil)
        #expect(DownloadOptions.Quality.auto.badge == nil)
    }
}

struct QualityArgumentTests {
    private let formats = VideoFormats(heights: [
        HeightChoice(height: 2160, codec: .vp9),
        HeightChoice(height: 1440, codec: .av01),
        HeightChoice(height: 1080, codec: .avc1),
    ])

    private func value(after flag: String, in arguments: [String]) -> String? {
        arguments.firstIndex(of: flag).map { arguments[$0 + 1] }
    }

    @Test func anH264HeightIsExactlyThatHeightInAnMp4() {
        let args = DownloadOptions(quality: .height(1080)).ytDlpArguments(formats: formats)
        #expect(value(after: "-f", in: args) == "bv*[height=1080][vcodec^=avc1]+ba/b[height=1080]/bv*+ba/b")
        #expect(value(after: "-S", in: args) == "acodec:aac")
        #expect(value(after: "--merge-output-format", in: args) == "mp4")
        #expect(value(after: "--remux-video", in: args) == "mp4")
    }

    @Test func anAV1HeightIsAnMp4Too() {
        let args = DownloadOptions(quality: .height(1440)).ytDlpArguments(formats: formats)
        #expect(value(after: "-f", in: args) == "bv*[height=1440][vcodec^=av01]+ba/b[height=1440]/bv*+ba/b")
        #expect(value(after: "--merge-output-format", in: args) == "mp4")
    }

    @Test func aVP9OnlyHeightIsAnMkv() {
        let args = DownloadOptions(quality: .height(2160)).ytDlpArguments(formats: formats)
        #expect(value(after: "-f", in: args) == "bv*[height=2160]+ba/b[height=2160]/bv*+ba/b")
        #expect(value(after: "--merge-output-format", in: args) == "mkv")
        #expect(!args.contains("--remux-video"))
    }

    /// Auto is the highest height; here only VP9 has it, so it is downloaded for conversion.
    @Test func autoIsTheHighestHeight() {
        let args = DownloadOptions(quality: .auto).ytDlpArguments(formats: formats)
        #expect(value(after: "-f", in: args) == "bv*[height=2160]+ba/b[height=2160]/bv*+ba/b")
        #expect(value(after: "--merge-output-format", in: args) == "mkv")
    }

    @Test func subtitlesComeWithAnyHeight() {
        let args = DownloadOptions(quality: .height(2160), subtitles: true)
            .ytDlpArguments(subtitleTrack: SubtitleTrack(code: "en", automatic: false), formats: formats)
        #expect(value(after: "--sub-langs", in: args) == "en")
        #expect(args.contains("--embed-subs"))
    }
}

struct QualityMemoryTests {
    @Test func theOldBestIsReadAsAutoAndOldHeightsKeepTheirHeight() throws {
        for (stored, quality) in [("best", DownloadOptions.Quality.auto), ("p1080", .height(1080)), ("p720", .height(720)), ("auto", .auto), ("2160p", .height(2160))] {
            let json = #"{"kind":"video","quality":"\#(stored)","subtitles":false,"audioFormat":"m4a"}"#
            let options = try JSONDecoder().decode(DownloadOptions.self, from: Data(json.utf8))
            #expect(options.quality == quality)
        }
    }

    @Test func aHeightRoundTrips() throws {
        let options = DownloadOptions(quality: .height(1440))
        let back = try JSONDecoder().decode(DownloadOptions.self, from: JSONEncoder().encode(options))
        #expect(back == options)
    }

    @Test func aRememberedHeightTheVideoLacksBecomesAuto() {
        var options = DownloadOptions(quality: .height(2160))
        options.fit(to: [.auto, .height(1080)])
        #expect(options.quality == .auto)
        options = DownloadOptions(quality: .height(1080))
        options.fit(to: [.auto, .height(1080)])
        #expect(options.quality == .height(1080))
    }
}

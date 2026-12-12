import AVFoundation
import Foundation
import Testing
@testable import Overhead

/// yt-dlp `-J` formats, as the metadata run's line carries them.
private func probeLine(_ formats: [[String: Any]]) -> String {
    let data = try! JSONSerialization.data(withJSONObject: ["language": "en", "formats": formats])
    return SubtitleTrack.probeTag + String(decoding: data, as: UTF8.self)
}

private func value(after flag: String, in arguments: [String]) -> String? {
    arguments.firstIndex(of: flag).map { arguments[$0 + 1] }
}

/// Instagram reel ExampleReel as yt-dlp 2026.11.23 lists it: DASH VP9 video at
/// four heights, one AAC audio, and three ready-made progressive MP4s (H.264 720x1280 with
/// audio in fact) whose codec and size yt-dlp leaves unknown.
nonisolated(unsafe) let instagramReelFormats: [[String: Any]] = [
    ["format_id": "1", "ext": "mp4", "protocol": "https", "vcodec": NSNull(), "acodec": NSNull(), "width": NSNull(), "height": NSNull()],
    ["format_id": "2", "ext": "mp4", "protocol": "https", "vcodec": NSNull(), "acodec": NSNull(), "width": NSNull(), "height": NSNull()],
    ["format_id": "3", "ext": "mp4", "protocol": "https", "vcodec": NSNull(), "acodec": NSNull(), "width": NSNull(), "height": NSNull()],
    ["format_id": "dash-a", "ext": "m4a", "protocol": "https", "vcodec": "none", "acodec": "mp4a.40.2"],
    ["format_id": "dash-640", "ext": "mp4", "protocol": "https", "vcodec": "vp09.00.30.08", "acodec": "none", "width": 360, "height": 640],
    ["format_id": "dash-960", "ext": "mp4", "protocol": "https", "vcodec": "vp09.00.31.08", "acodec": "none", "width": 540, "height": 960],
    ["format_id": "dash-1280", "ext": "mp4", "protocol": "https", "vcodec": "vp09.00.31.08", "acodec": "none", "width": 720, "height": 1280],
    ["format_id": "dash-1920", "ext": "mp4", "protocol": "https", "vcodec": "vp09.00.40.08", "acodec": "none", "width": 1080, "height": 1920],
]

/// A YouTube video with 4K in AV1 and VP9, H.264 up to 1080p.
nonisolated(unsafe) let youTube4KFormats: [[String: Any]] = [
    ["format_id": "140", "ext": "m4a", "vcodec": "none", "acodec": "mp4a.40.2"],
    ["format_id": "251", "ext": "webm", "vcodec": "none", "acodec": "opus"],
    ["format_id": "18", "ext": "mp4", "vcodec": "avc1.42001E", "acodec": "mp4a.40.2", "height": 360],
    ["format_id": "137", "ext": "mp4", "vcodec": "avc1.640028", "acodec": "none", "height": 1080],
    ["format_id": "248", "ext": "webm", "vcodec": "vp9", "acodec": "none", "height": 1080],
    ["format_id": "401", "ext": "mp4", "vcodec": "av01.0.12M.08", "acodec": "none", "height": 2160],
    ["format_id": "313", "ext": "webm", "vcodec": "vp9", "acodec": "none", "height": 2160],
]

/// The same video without AV1: 4K only in VP9.
nonisolated(unsafe) let youTubeVP94KFormats: [[String: Any]] = youTube4KFormats.filter { ($0["format_id"] as? String) != "401" }

struct InstagramReelMenuTests {
    private let formats = VideoFormats.parse(fromProbe: probeLine(instagramReelFormats))

    @Test func theReelOffersItsVP9HeightsAndTheReadyMadeMP4() throws {
        let formats = try #require(formats)
        #expect(formats.heights == [1920, 1280, 960, 640].map { HeightChoice(height: $0, codec: .vp9) })
        #expect(formats.hasReadyMP4)
        #expect(formats.choices == [.auto, .height(1920), .height(1280), .height(960), .height(640), .readyMP4])
    }

    @Test func everyEntryIsAnMP4AndNoneSaysMKV() throws {
        let formats = try #require(formats)
        let labels = formats.choices.map { DownloadOptionsRow.label($0, formats: formats) }
        #expect(labels == ["Auto", "1920p HD \u{00B7} MP4", "1280p HD \u{00B7} MP4", "960p \u{00B7} MP4", "640p \u{00B7} MP4", "MP4"])
        #expect(!labels.contains { $0.contains("MKV") || $0.contains("IINA") })
    }

    @Test func autoTakesTheReadyMadeMP4() throws {
        let formats = try #require(formats)
        #expect(formats.autoQuality == .readyMP4)
        #expect(formats.readyMP4IDs == ["1", "2", "3"])
        let args = DownloadOptions(quality: .auto).ytDlpArguments(formats: formats)
        #expect(value(after: "-f", in: args) == "3/2/1")
        #expect(value(after: "--merge-output-format", in: args) == "mp4")
        #expect(value(after: "--remux-video", in: args) == "mp4")
    }

    @Test func theMP4EntryAsksForExactlyTheProbedFiles() throws {
        // Beside them a known-height H.264 progressive file the entry must not pick.
        let formats = try #require(VideoFormats.parse(fromProbe: probeLine(instagramReelFormats + [
            ["format_id": "hd", "ext": "mp4", "vcodec": "avc1.64001F", "acodec": "mp4a.40.2", "height": 1280],
            ["format_id": "x/y", "ext": "mp4", "vcodec": NSNull(), "acodec": NSNull()],
        ])))
        #expect(formats.readyMP4IDs == ["1", "2", "3"])
        let args = DownloadOptions(quality: .readyMP4).ytDlpArguments(formats: formats)
        #expect(value(after: "-f", in: args) == "3/2/1")
        #expect(value(after: "--merge-output-format", in: args) == "mp4")
    }

    @Test func otherCodecsAreNamedAndMadeMP4AfterTheDownload() throws {
        let formats = try #require(VideoFormats.parse(fromProbe: probeLine([
            ["format_id": "h", "ext": "mp4", "vcodec": "hvc1.1.6.L120.90", "acodec": "none", "height": 2160],
            ["format_id": "m", "ext": "mkv", "vcodec": "mp4v.20.3", "acodec": "none", "height": 480],
            ["format_id": "v", "ext": "webm", "vcodec": "vp9", "acodec": "none", "height": 480],
        ])))
        #expect(formats.heights == [HeightChoice(height: 2160, codec: .hevc), HeightChoice(height: 480, codec: .vp9)])
        #expect(VideoCodec(ytDlp: "mp4v.20.3") == .other)
        for height in [2160, 480] {
            let args = DownloadOptions(quality: .height(height)).ytDlpArguments(formats: formats)
            #expect(value(after: "--merge-output-format", in: args) == "mkv")
            #expect(args.contains("before_dl:\(MP4Conversion.codecTag)%(vcodec)s"))
        }
    }

    @Test func aVP9HeightDownloadsVideoAndAudioForTheConversion() throws {
        let formats = try #require(formats)
        let args = DownloadOptions(quality: .height(1920)).ytDlpArguments(formats: formats)
        #expect(value(after: "-f", in: args) == "bv*[height=1920]+ba/b[height=1920]/bv*+ba/b")
        #expect(value(after: "-S", in: args) == "acodec:aac")
        #expect(value(after: "--merge-output-format", in: args) == "mkv")
        #expect(!args.contains("--remux-video"))
        // The downloaded codec is printed, so the downloader knows to convert.
        #expect(args.contains("before_dl:\(MP4Conversion.codecTag)%(vcodec)s"))
    }

    @Test func aReadyMadeMP4WithItsSizeGivenJoinsThatHeight() throws {
        let formats = try #require(VideoFormats.parse(fromProbe: probeLine([
            ["format_id": "1", "ext": "mp4", "protocol": "https", "vcodec": NSNull(), "acodec": NSNull(), "width": 720, "height": 1280],
            ["format_id": "dash-1920", "ext": "mp4", "vcodec": "vp09.00.40.08", "acodec": "none", "height": 1920],
            ["format_id": "dash-1280", "ext": "mp4", "vcodec": "vp09.00.31.08", "acodec": "none", "height": 1280],
        ])))
        #expect(formats.heights == [HeightChoice(height: 1920, codec: .vp9), HeightChoice(height: 1280, codec: .unnamedMP4)])
        #expect(!formats.hasReadyMP4)
        #expect(formats.readyMP4IDs.isEmpty)
        let args = DownloadOptions(quality: .height(1280)).ytDlpArguments(formats: formats)
        #expect(value(after: "-f", in: args) == "b[height=1280][ext=mp4]/bv*[height=1280]+ba/b[height=1280]/bv*+ba/b")
        #expect(value(after: "--merge-output-format", in: args) == "mp4")
    }

    @Test func aFormatWithoutCodecOrMP4ExtensionIsStillSkipped() {
        #expect(VideoFormats.parse(fromProbe: probeLine([["format_id": "y", "height": 480]])) == nil)
        #expect(VideoFormats.parse(fromProbe: probeLine([["format_id": "h", "ext": "mp4", "protocol": "m3u8_native"]])) == nil)
    }

    @Test func theMP4ChoiceIsRemembered() throws {
        let options = DownloadOptions(quality: .readyMP4)
        let back = try JSONDecoder().decode(DownloadOptions.self, from: JSONEncoder().encode(options))
        #expect(back.quality == .readyMP4)
        #expect(DownloadOptions.Quality.readyMP4.title == "MP4")
        #expect(DownloadOptions.Quality.readyMP4.badge == nil)
    }
}

/// Auto is the highest height the video really has, always ending as an MP4 QuickTime plays:
/// AV1 before H.264 before VP9 converted.
struct HighestAutoTests {
    @Test func youTubeAutoTakesAV1At2160() throws {
        let formats = try #require(VideoFormats.parse(fromProbe: probeLine(youTube4KFormats)))
        #expect(formats.heights == [
            HeightChoice(height: 2160, codec: .av01), HeightChoice(height: 1080, codec: .avc1), HeightChoice(height: 360, codec: .avc1),
        ])
        #expect(formats.autoQuality == .height(2160))
        let args = DownloadOptions(quality: .auto).ytDlpArguments(formats: formats)
        #expect(value(after: "-f", in: args) == "bv*[height=2160][vcodec^=av01]+ba/b[height=2160]/bv*+ba/b")
        #expect(value(after: "--merge-output-format", in: args) == "mp4")
    }

    @Test func vp9Only4KIsDownloadedForConversion() throws {
        let formats = try #require(VideoFormats.parse(fromProbe: probeLine(youTubeVP94KFormats)))
        #expect(formats.heights.first == HeightChoice(height: 2160, codec: .vp9))
        #expect(formats.autoQuality == .height(2160))
        let args = DownloadOptions(quality: .auto).ytDlpArguments(formats: formats)
        #expect(value(after: "-f", in: args) == "bv*[height=2160]+ba/b[height=2160]/bv*+ba/b")
        #expect(value(after: "--merge-output-format", in: args) == "mkv")
    }

    @Test func h264HeightsAreAsBefore() throws {
        let formats = try #require(VideoFormats.parse(fromProbe: probeLine(youTube4KFormats)))
        let args = DownloadOptions(quality: .height(1080)).ytDlpArguments(formats: formats)
        #expect(value(after: "-f", in: args) == "bv*[height=1080][vcodec^=avc1]+ba/b[height=1080]/bv*+ba/b")
        #expect(value(after: "-S", in: args) == "acodec:aac")
        #expect(value(after: "--merge-output-format", in: args) == "mp4")
        #expect(value(after: "--remux-video", in: args) == "mp4")
    }

    @Test func withoutTheProbeAutoAsksForTheBestAV1OrH264() {
        let args = DownloadOptions(quality: .auto).ytDlpArguments()
        #expect(value(after: "-f", in: args)
            == "bv*[vcodec~='^(av01|avc1)']+ba/b[vcodec~='^(av01|avc1)']/b[ext=mp4][vcodec^=?avc1]/bv*+ba/b")
        #expect(value(after: "-S", in: args) == "lang,quality,res,fps,hdr:12,vcodec,acodec:aac")
        #expect(value(after: "--merge-output-format", in: args) == "mp4")
        #expect(args.contains("before_dl:\(MP4Conversion.codecTag)%(vcodec)s"))
    }

    @Test func audioPrintsNoVideoCodec() {
        let args = DownloadOptions(kind: .audio).ytDlpArguments()
        #expect(!args.contains { $0.contains(MP4Conversion.codecTag) })
    }
}

struct MP4ConversionCommandTests {
    private let input = URL(fileURLWithPath: "/tmp/Downloads/A reel [x].mkv")
    private let output = URL(fileURLWithPath: "/tmp/Downloads/.overhead-mp4-1.mp4")

    /// ffprobe 8's JSON for a yt-dlp merged MKV: the streams carry no bit rate, the format does.
    static let probeJSON = """
    {
        "streams": [
            {"index": 0, "codec_name": "vp9", "codec_type": "video", "width": 1080, "height": 1920, "avg_frame_rate": "30/1"},
            {"index": 1, "codec_name": "aac", "codec_type": "audio", "avg_frame_rate": "0/0", "bit_rate": "128000"}
        ],
        "format": {"duration": "12.500000", "bit_rate": "2128000"}
    }
    """

    static func probe(video: String, audio: String? = "aac") -> String {
        let audioStream = audio.map { #", {"codec_name": "\#($0)", "codec_type": "audio"}"# } ?? ""
        return #"{"streams": [{"codec_name": "\#(video)", "codec_type": "video", "width": 1280, "height": 720, "avg_frame_rate": "30/1"}\#(audioStream)], "format": {"duration": "10.0", "bit_rate": "3000000"}}"#
    }

    @Test func theProbeIsRead() throws {
        let source = try #require(MediaSource.parse(ffprobeJSON: Self.probeJSON))
        #expect(source == MediaSource(
            duration: 12.5, bitRate: 2_128_000, videoCodec: "vp9", width: 1080, height: 1920, frameRate: 30,
            audioCodec: "aac", audioBitRate: 128_000
        ))
        #expect(MediaSource.parse(ffprobeJSON: "not json") == nil)
    }

    @Test func h264InHardwareAtTheSourcesSizeRateAndANearBitRate() throws {
        let source = try #require(MediaSource.parse(ffprobeJSON: Self.probeJSON))
        let args = MP4Conversion.arguments(input: input, output: output, source: source)
        #expect(value(after: "-i", in: args) == input.path)
        #expect(value(after: "-c:v", in: args) == "h264_videotoolbox")
        #expect(value(after: "-pix_fmt", in: args) == "yuv420p")
        #expect(value(after: "-fps_mode", in: args) == "passthrough")
        // 2.0 Mbit/s of video in the source, a quarter more for H.264.
        #expect(value(after: "-b:v", in: args) == "2500000")
        // The size and frame rate are kept: no scaling, no forced rate.
        #expect(!args.contains("-vf") && !args.contains("-s") && !args.contains("-r"))
        #expect(value(after: "-c:a", in: args) == "copy")
        #expect(value(after: "-progress", in: args) == "pipe:1")
        #expect(args.last == output.path)
        #expect(args.contains("-n"))
    }

    @Test func otherAudioIsEncodedAsAAC() {
        let source = MediaSource(duration: 10, bitRate: nil, videoCodec: "vp9", width: 3840, height: 2160, frameRate: 30,
                                 audioCodec: "opus", audioBitRate: nil)
        let args = MP4Conversion.arguments(input: input, output: output, source: source)
        #expect(value(after: "-c:a", in: args) == "aac")
        #expect(value(after: "-b:a", in: args) == "192k")
        // No bit rate known: about 0.1 bit per pixel and frame (25 Mbit/s for 4K at 30).
        #expect(value(after: "-b:v", in: args) == "24883200")
    }

    /// Set by the codec and container really downloaded.
    @Test(arguments: [
        ("h264", "aac", "mp4", MP4Plan.asIs),
        ("av1", "aac", "mp4", .asIs),
        ("h264", "aac", "mkv", .remux),
        ("h264", "opus", "mp4", .remux),
        ("hevc", "aac", "mkv", .remux),
        ("hevc", "aac", "mp4", .remux),
        ("vp9", "aac", "mp4", .transcode),
        ("vp9", "opus", "mkv", .transcode),
        ("vp8", "vorbis", "webm", .transcode),
        ("mpeg4", "aac", "mkv", .transcode),
    ])
    func thePlanFollowsTheFile(_ video: String, _ audio: String, _ container: String, _ plan: MP4Plan) throws {
        let source = try #require(MediaSource.parse(ffprobeJSON: Self.probe(video: video, audio: audio)))
        #expect(MP4Conversion.plan(source, container: container) == plan)
    }

    @Test func aRemuxCopiesTheVideoAndTagsHEVCForQuickTime() throws {
        let hevc = try #require(MediaSource.parse(ffprobeJSON: Self.probe(video: "hevc", audio: "opus")))
        let args = MP4Conversion.arguments(input: input, output: output, source: hevc, plan: .remux)
        #expect(value(after: "-c:v", in: args) == "copy")
        #expect(value(after: "-tag:v", in: args) == "hvc1")
        #expect(value(after: "-c:a", in: args) == "aac")
        let h264 = try #require(MediaSource.parse(ffprobeJSON: Self.probe(video: "h264")))
        #expect(!MP4Conversion.arguments(input: input, output: output, source: h264, plan: .remux).contains("-tag:v"))
    }

    @Test func onlyANamedH264OrAV1MP4IsPublishedWithoutALook() {
        #expect(MP4Conversion.isReady(codec: "avc1.640028", container: "mp4"))
        #expect(MP4Conversion.isReady(codec: "av01.0.12M.08", container: "mp4"))
        #expect(!MP4Conversion.isReady(codec: "avc1.640028", container: "mkv"))
        #expect(!MP4Conversion.isReady(codec: "vp09.00.40.08", container: "mp4"))
        #expect(!MP4Conversion.isReady(codec: "hvc1.1.6.L120.90", container: "mp4"))
        #expect(!MP4Conversion.isReady(codec: "NA", container: "mp4"))
        #expect(!MP4Conversion.isReady(codec: nil, container: "mp4"))
    }
}

/// `MP4Converter` on real files in a job folder, with ffprobe and ffmpeg played by the test.
@MainActor
struct MP4ConverterFileTests {
    private let runner = FakeRunner()
    private let temp: TempDir
    private let job: URL
    private let tools = FFmpegTools(ffmpeg: URL(fileURLWithPath: "/opt/homebrew/bin/ffmpeg"), ffprobe: URL(fileURLWithPath: "/opt/homebrew/bin/ffprobe"))

    init() throws {
        temp = try TempDir()
        job = temp.url.appendingPathComponent(MP4Conversion.jobPrefix + "t", isDirectory: true)
        try FileManager.default.createDirectory(at: job, withIntermediateDirectories: true)
    }

    private var converter: MP4Converter { MP4Converter(runner: runner, locate: { [tools] in tools }) }

    private func waitForRuns(_ count: Int) async throws {
        for _ in 0..<400 where runner.runs.count < count { try await Task.sleep(for: .milliseconds(5)) }
        try #require(runner.runs.count >= count)
    }

    private func answerProbe(_ json: String, status: Int32 = 0) async throws {
        try await waitForRuns(1)
        json.split(separator: "\n").forEach { runner.runs[0].stdout(String($0)) }
        runner.runs[0].exit(status)
    }

    private func finishFFmpeg() async throws {
        try await waitForRuns(2)
        let ffmpeg = runner.runs[1]
        try Data("h264".utf8).write(to: URL(fileURLWithPath: try #require(ffmpeg.arguments.last)))
        ffmpeg.exit(0)
    }

    /// A VP9 file named ".mp4" was removed, its MP4 moved to the vacated
    /// name, then removed again.
    @Test func aVP9MP4InputGivesAnMP4ThatStillExists() async throws {
        let input = job.appendingPathComponent("clip [x].mp4")
        try Data("vp9".utf8).write(to: input)
        let converter = converter
        let destination = temp.url
        let task = Task { try await converter.makeMP4(input, job: job, into: destination) { _ in } }
        try await answerProbe(MP4ConversionCommandTests.probe(video: "vp9"))
        try await finishFFmpeg()
        let result = try await task.value
        #expect(result == temp.url.appendingPathComponent("clip [x].mp4"))
        #expect(try String(contentsOf: result, encoding: .utf8) == "h264")
    }

    @Test func anExistingFileOfTheSameNameIsNeverTouched() async throws {
        let mine = temp.url.appendingPathComponent("clip [x].mp4")
        try Data("mine".utf8).write(to: mine)
        let input = job.appendingPathComponent("clip [x].mkv")
        try Data("vp9".utf8).write(to: input)
        let converter = converter
        let destination = temp.url
        let task = Task { try await converter.makeMP4(input, job: job, into: destination) { _ in } }
        try await answerProbe(MP4ConversionCommandTests.probe(video: "vp9"))
        try await finishFFmpeg()
        let result = try await task.value
        #expect(result.lastPathComponent == "clip [x] 2.mp4")
        #expect(try String(contentsOf: mine, encoding: .utf8) == "mine")
    }

    @Test func aFailedProbeTouchesNothingOutsideTheJobFolder() async throws {
        let mine = temp.url.appendingPathComponent("clip [x].mkv")
        try Data("mine".utf8).write(to: mine)
        let input = job.appendingPathComponent("clip [x].mkv")
        try Data("vp9".utf8).write(to: input)
        let converter = converter
        let destination = temp.url
        let task = Task { try await converter.makeMP4(input, job: job, into: destination) { _ in } }
        try await answerProbe("", status: 1)
        await #expect(throws: ConversionError.self) { try await task.value }
        #expect(try String(contentsOf: mine, encoding: .utf8) == "mine")
        #expect(FileManager.default.fileExists(atPath: input.path))
    }

    @Test func anUnnamedCodecMP4ThatIsH264IsPublishedWithoutFFmpeg() async throws {
        let input = job.appendingPathComponent("reel [x].mp4")
        try Data("h264".utf8).write(to: input)
        let converter = converter
        let destination = temp.url
        let task = Task { try await converter.makeMP4(input, job: job, into: destination) { _ in } }
        try await answerProbe(MP4ConversionCommandTests.probe(video: "h264"))
        let result = try await task.value
        #expect(result == temp.url.appendingPathComponent("reel [x].mp4"))
        #expect(runner.runs.count == 1)
    }
}

/// The downloader's second phase: a video is downloaded into its own hidden job folder and
/// only its MP4 reaches the destination, through the Shelf's runner (yt-dlp, then ffprobe,
/// then ffmpeg).
@MainActor
struct YtDlpDownloaderConversionTests {
    private let runner = FakeRunner()
    private let log = EventLog()
    private let link = URL(string: "https://www.instagram.com/reel/x/")!
    private let temp: TempDir
    private let tools = FFmpegTools(ffmpeg: URL(fileURLWithPath: "/opt/homebrew/bin/ffmpeg"), ffprobe: URL(fileURLWithPath: "/opt/homebrew/bin/ffprobe"))

    init() throws { temp = try TempDir() }

    private func downloader(missing: Bool = false) -> YtDlpDownloader {
        let found = missing ? nil : tools
        return YtDlpDownloader(
            runner: runner, folder: temp.url,
            locate: { .success(DownloadTools(ytDlp: URL(fileURLWithPath: "/opt/homebrew/bin/yt-dlp"), ffmpeg: URL(fileURLWithPath: "/opt/homebrew/bin/ffmpeg"))) },
            cookieBrowser: { nil },
            converter: MP4Converter(runner: runner, locate: { found })
        )
    }

    private func waitForRuns(_ count: Int) async throws {
        for _ in 0..<200 where runner.runs.count < count { await drainMain(); try await Task.sleep(for: .milliseconds(5)) }
        try #require(runner.runs.count >= count)
    }

    private var ended: Bool {
        log.events.contains { if case .finished = $0 { true } else if case .failed = $0 { true } else { $0 == .cancelled } }
    }

    private func waitForEnd() async throws {
        for _ in 0..<200 where !ended {
            await drainMain()
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    /// The job folder yt-dlp was told to write into.
    private var jobFolder: URL? {
        runner.runs.first.flatMap { run in value(after: "-P", in: run.arguments) }.map { URL(fileURLWithPath: $0, isDirectory: true) }
    }

    /// Plays yt-dlp's run of a download that left `name` in its job folder, up to its exit.
    private func download(_ downloader: YtDlpDownloader, name: String = "A reel [x].mkv", codec: String = "vp09.00.40.08",
                          exit: Bool = true) throws -> URL {
        downloader.start(link, options: DownloadOptions(quality: .height(1920)),
                         probe: VideoProbe(formats: VideoFormats(heights: [HeightChoice(height: 1920, codec: .vp9)]))) { log.record($0) }
        let job = try #require(jobFolder)
        let file = job.appendingPathComponent(name)
        try Data("video".utf8).write(to: file)
        let run = try #require(runner.runs.first)
        run.stdout("\(MP4Conversion.codecTag)\(codec)")
        run.stdout("OVH-PROGRESS 100 100 NA")
        run.stdout("OVH-FILE \(file.path)")
        if exit { run.exit(0) }
        return file
    }

    private var folderContents: [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: temp.url.path).sorted()) ?? []
    }

    @Test func aVideoIsDownloadedIntoAHiddenJobFolderInTheDestination() throws {
        let downloader = downloader()
        downloader.start(link) { log.record($0) }
        let job = try #require(jobFolder)
        #expect(job.deletingLastPathComponent().standardizedFileURL == temp.url.standardizedFileURL)
        #expect(job.lastPathComponent.hasPrefix(MP4Conversion.jobPrefix))
        #expect(FileManager.default.fileExists(atPath: job.path))
    }

    @Test func anAudioTrackGoesStraightIntoTheDestination() throws {
        let downloader = downloader()
        downloader.start(link, options: DownloadOptions(kind: .audio), probe: VideoProbe()) { log.record($0) }
        #expect(jobFolder?.standardizedFileURL == temp.url.standardizedFileURL)
    }

    @Test func aVP9DownloadIsConvertedAndOnlyTheMP4IsPublished() async throws {
        let downloader = downloader()
        _ = try download(downloader)
        try await waitForRuns(2)
        let probe = runner.runs[1]
        #expect(probe.executable == tools.ffprobe)
        #expect(downloader.isRunning)
        // Nothing VP9 is ever visible in the destination.
        #expect(folderContents.allSatisfy { $0.hasPrefix(MP4Conversion.jobPrefix) })
        MP4ConversionCommandTests.probeJSON.split(separator: "\n").forEach { probe.stdout(String($0)) }
        probe.exit(0)

        try await waitForRuns(3)
        let ffmpeg = runner.runs[2]
        #expect(ffmpeg.executable == tools.ffmpeg)
        #expect(value(after: "-c:v", in: ffmpeg.arguments) == "h264_videotoolbox")
        ffmpeg.stdout("out_time_us=6250000")
        ffmpeg.stdout("progress=continue")
        await drainMain()
        // ffmpeg writes its output; the test stands in for it.
        try Data("h264".utf8).write(to: URL(fileURLWithPath: try #require(ffmpeg.arguments.last)))
        ffmpeg.exit(0)
        try await waitForEnd()

        let mp4 = temp.url.appendingPathComponent("A reel [x].mp4")
        #expect(log.events.contains(.progress(nil, size: nil, converting: true)))
        #expect(log.events.contains(.progress(0.5, size: nil, converting: true)))
        #expect(log.events.last == .finished(mp4))
        #expect(folderContents == ["A reel [x].mp4"])
        #expect(!downloader.isRunning)
    }

    @Test func anH264MP4IsPublishedAtOnceWithoutTheConverter() async throws {
        let downloader = downloader()
        _ = try download(downloader, name: "clip [x].mp4", codec: "avc1.640028")
        await drainMain()
        #expect(log.events.last == .finished(temp.url.appendingPathComponent("clip [x].mp4")))
        #expect(folderContents == ["clip [x].mp4"])
        #expect(runner.runs.count == 1)
    }

    /// Audit: an X post with several videos is a playlist to yt-dlp even with --no-playlist
    /// (measured in yt-dlp 2026.11.23); only the last file was kept and the job folder with the
    /// others was removed. Every file is saved; the card shows the last.
    @Test func everyVideoOfAPostWithSeveralIsSaved() async throws {
        let downloader = downloader()
        downloader.start(link) { log.record($0) }
        let job = try #require(jobFolder)
        let first = job.appendingPathComponent("post #1 [a].mp4")
        let second = job.appendingPathComponent("post #2 [b].mp4")
        try Data("one".utf8).write(to: first)
        try Data("two".utf8).write(to: second)
        let run = try #require(runner.runs.first)
        run.stdout("\(MP4Conversion.codecTag)avc1.640028")
        run.stdout("OVH-FILE \(first.path)")
        run.stdout("\(MP4Conversion.codecTag)avc1.640028")
        run.stdout("OVH-FILE \(second.path)")
        run.exit(0)
        await drainMain()
        #expect(folderContents == ["post #1 [a].mp4", "post #2 [b].mp4"])
        #expect(log.events.last == .finished(temp.url.appendingPathComponent("post #2 [b].mp4")))
    }

    /// A run that left an H.264 MP4 and then a VP9 MKV (two videos of one post).
    private func downloadTwo(_ downloader: YtDlpDownloader) throws {
        downloader.start(link) { log.record($0) }
        let job = try #require(jobFolder)
        let first = job.appendingPathComponent("post #1 [a].mp4")
        let second = job.appendingPathComponent("post #2 [b].mkv")
        try Data("one".utf8).write(to: first)
        try Data("two".utf8).write(to: second)
        let run = try #require(runner.runs.first)
        run.stdout("\(MP4Conversion.codecTag)avc1.640028")
        run.stdout("OVH-FILE \(first.path)")
        run.stdout("\(MP4Conversion.codecTag)vp09.00.40.08")
        run.stdout("OVH-FILE \(second.path)")
        run.exit(0)
    }

    /// Review: every video of a post goes through the MP4 rules, and none reaches the
    /// destination before all are ready.
    @Test func severalVideosAreEachMadeMP4AndPublishedTogether() async throws {
        let downloader = downloader()
        try downloadTwo(downloader)
        try await waitForRuns(2)
        #expect(folderContents.allSatisfy { $0.hasPrefix(MP4Conversion.jobPrefix) })
        MP4ConversionCommandTests.probeJSON.split(separator: "\n").forEach { runner.runs[1].stdout(String($0)) }
        runner.runs[1].exit(0)
        try await waitForRuns(3)
        let ffmpeg = runner.runs[2]
        try Data("h264".utf8).write(to: URL(fileURLWithPath: try #require(ffmpeg.arguments.last)))
        #expect(folderContents.allSatisfy { $0.hasPrefix(MP4Conversion.jobPrefix) })
        ffmpeg.exit(0)
        try await waitForEnd()
        #expect(folderContents == ["post #1 [a].mp4", "post #2 [b].mp4"])
        #expect(log.events.last == .finished(temp.url.appendingPathComponent("post #2 [b].mp4")))
    }

    /// Review: two videos to convert share one bar; the second does not stall at the first's
    /// end.
    @Test func twoConversionsShareOneBar() async throws {
        let downloader = downloader()
        downloader.start(link) { log.record($0) }
        let job = try #require(jobFolder)
        let run = try #require(runner.runs.first)
        for name in ["post #1 [a].mkv", "post #2 [b].mkv"] {
            let file = job.appendingPathComponent(name)
            try Data(name.utf8).write(to: file)
            run.stdout("\(MP4Conversion.codecTag)vp09.00.40.08")
            run.stdout("OVH-FILE \(file.path)")
        }
        run.exit(0)
        for index in 0..<2 {
            try await waitForRuns(2 + index * 2)
            MP4ConversionCommandTests.probeJSON.split(separator: "\n").forEach { runner.runs[1 + index * 2].stdout(String($0)) }
            runner.runs[1 + index * 2].exit(0)
            try await waitForRuns(3 + index * 2)
            let ffmpeg = runner.runs[2 + index * 2]
            ffmpeg.stdout("out_time_us=6250000")
            ffmpeg.stdout("progress=continue")
            await drainMain()
            try Data("h264".utf8).write(to: URL(fileURLWithPath: try #require(ffmpeg.arguments.last)))
            ffmpeg.exit(0)
        }
        try await waitForEnd()
        #expect(log.events.contains(.progress(0.25, size: nil, converting: true)))
        #expect(log.events.contains(.progress(0.75, size: nil, converting: true)))
        #expect(folderContents == ["post #1 [a].mp4", "post #2 [b].mp4"])
    }

    /// Review: a cancel during the conversion of a later video leaves nothing, the earlier
    /// ready video included.
    @Test func cancellingSeveralVideosKeepsNone() async throws {
        let downloader = downloader()
        try downloadTwo(downloader)
        try await waitForRuns(2)
        MP4ConversionCommandTests.probeJSON.split(separator: "\n").forEach { runner.runs[1].stdout(String($0)) }
        runner.runs[1].exit(0)
        try await waitForRuns(3)
        downloader.cancel()
        await drainMain()
        runner.runs[2].exit(255)
        try await waitForEnd()
        #expect(log.events.last == .cancelled)
        #expect(folderContents.isEmpty)
    }

    @Test func aRepeatDownloadNeverReplacesTheEarlierFile() async throws {
        try Data("mine".utf8).write(to: temp.url.appendingPathComponent("clip [x].mp4"))
        let downloader = downloader()
        _ = try download(downloader, name: "clip [x].mp4", codec: "avc1.640028")
        await drainMain()
        #expect(log.events.last == .finished(temp.url.appendingPathComponent("clip [x] 2.mp4")))
        #expect(try String(contentsOf: temp.url.appendingPathComponent("clip [x].mp4"), encoding: .utf8) == "mine")
    }

    @Test func anH264MKVIsRemuxedNotReportedAsMKV() async throws {
        let downloader = downloader()
        _ = try download(downloader, name: "clip [x].mkv", codec: "avc1.640028")
        try await waitForRuns(2)
        MP4ConversionCommandTests.probe(video: "h264", audio: "opus").split(separator: "\n").forEach { runner.runs[1].stdout(String($0)) }
        runner.runs[1].exit(0)
        try await waitForRuns(3)
        #expect(value(after: "-c:v", in: runner.runs[2].arguments) == "copy")
        try Data("h264".utf8).write(to: URL(fileURLWithPath: try #require(runner.runs[2].arguments.last)))
        runner.runs[2].exit(0)
        try await waitForEnd()
        #expect(log.events.last == .finished(temp.url.appendingPathComponent("clip [x].mp4")))
    }

    @Test func aFailedConversionKeepsNothingAndSaysSo() async throws {
        let downloader = downloader()
        _ = try download(downloader)
        try await waitForRuns(2)
        MP4ConversionCommandTests.probeJSON.split(separator: "\n").forEach { runner.runs[1].stdout(String($0)) }
        runner.runs[1].exit(0)
        try await waitForRuns(3)
        let ffmpeg = runner.runs[2]
        try Data("half".utf8).write(to: URL(fileURLWithPath: try #require(ffmpeg.arguments.last)))
        ffmpeg.stderr("Error while opening encoder for output stream #0:0")
        ffmpeg.exit(1)
        try await waitForEnd()

        let failure = try #require(log.events.compactMap { if case let .failed(f) = $0 { f } else { nil } }.first)
        #expect(failure.reason == MP4Conversion.failureReason)
        #expect(failure.detail.contains("opening encoder"))
        #expect(folderContents.isEmpty)
        #expect(!downloader.isRunning)
    }

    @Test func aFailedProbeKeepsTheUsersOwnFileOfTheSameName() async throws {
        let mine = temp.url.appendingPathComponent("A reel [x].mkv")
        try Data("mine".utf8).write(to: mine)
        let downloader = downloader()
        _ = try download(downloader)
        try await waitForRuns(2)
        runner.runs[1].stderr("Invalid data found when processing input")
        runner.runs[1].exit(1)
        try await waitForEnd()
        #expect(log.reasons == [MP4Conversion.failureReason])
        #expect(folderContents == ["A reel [x].mkv"])
        #expect(try String(contentsOf: mine, encoding: .utf8) == "mine")
    }

    @Test func withoutFFprobeTheDownloadFailsAndKeepsNothing() async throws {
        let downloader = downloader(missing: true)
        _ = try download(downloader)
        try await waitForEnd()
        #expect(log.reasons == [MP4Conversion.missingTools])
        #expect(folderContents.isEmpty)
        #expect(runner.runs.count == 1)
    }

    @Test func aYtDlpFailureRemovesTheJobFolder() async throws {
        let downloader = downloader()
        downloader.start(link) { log.record($0) }
        runner.runs[0].stderr("ERROR: Video unavailable")
        runner.runs[0].exit(1)
        await drainMain()
        #expect(folderContents.isEmpty)
    }

    @Test func cancellingBetweenDownloadAndConversionKeepsNothing() async throws {
        let downloader = downloader()
        _ = try download(downloader, exit: false)
        await drainMain()
        downloader.cancel()
        runner.runs[0].exit(0)
        try await waitForEnd()
        #expect(log.events.last == .cancelled)
        #expect(folderContents.isEmpty)
        #expect(runner.runs.count == 1)
    }

    @Test func cancellingTheConversionStopsFFmpegAndKeepsNothing() async throws {
        let downloader = downloader()
        _ = try download(downloader)
        try await waitForRuns(2)
        MP4ConversionCommandTests.probeJSON.split(separator: "\n").forEach { runner.runs[1].stdout(String($0)) }
        runner.runs[1].exit(0)
        try await waitForRuns(3)
        let ffmpeg = runner.runs[2]
        try Data("half".utf8).write(to: URL(fileURLWithPath: try #require(ffmpeg.arguments.last)))
        downloader.cancel()
        await drainMain()
        #expect(runner.terminated == 1)
        ffmpeg.exit(255)
        try await waitForEnd()
        #expect(log.events.last == .cancelled)
        #expect(folderContents.isEmpty)
    }

    /// A cancel racing the end: the card always matches the disk - finished with its MP4 in
    /// the destination, or cancelled with nothing there.
    @Test func aLateCancelNeverHidesAPublishedMP4() async throws {
        let downloader = downloader()
        _ = try download(downloader)
        try await waitForRuns(2)
        MP4ConversionCommandTests.probeJSON.split(separator: "\n").forEach { runner.runs[1].stdout(String($0)) }
        runner.runs[1].exit(0)
        try await waitForRuns(3)
        let ffmpeg = runner.runs[2]
        try Data("h264".utf8).write(to: URL(fileURLWithPath: try #require(ffmpeg.arguments.last)))
        ffmpeg.exit(0)
        try await Task.sleep(for: .milliseconds(20))
        downloader.cancel()
        try await waitForEnd()
        switch log.events.last {
        case let .finished(url)?:
            #expect(FileManager.default.fileExists(atPath: url.path))
            #expect(folderContents == [url.lastPathComponent])
        case .cancelled?:
            #expect(folderContents.isEmpty)
        default:
            Issue.record("ended with \(String(describing: log.events.last))")
        }
    }
}

/// The real ffmpeg on a generated clip: VP9 in, an MP4 AVFoundation plays out; and AV1 in MP4
/// plays as is. Runs only with `OVERHEAD_LIVE_FFMPEG` set (pass
/// `TEST_RUNNER_OVERHEAD_LIVE_FFMPEG=1` to xcodebuild) and Homebrew's ffmpeg installed.
@MainActor
struct LiveMP4ConversionTests {
    nonisolated static let enabled = ProcessInfo.processInfo.environment["OVERHEAD_LIVE_FFMPEG"] != nil
        && FFmpegLocator.locate() != nil

    private func generate(_ arguments: [String], to url: URL) throws {
        let tools = try #require(FFmpegLocator.locate())
        let process = Process()
        process.executableURL = tools.ffmpeg
        process.arguments = ["-nostdin", "-hide_banner", "-loglevel", "error"] + arguments + [url.path]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        try #require(process.terminationStatus == 0)
    }

    private func playable(_ url: URL) async throws -> (playable: Bool, decodable: Bool) {
        let asset = AVURLAsset(url: url)
        let playable = try await asset.load(.isPlayable)
        let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
        return (playable, try await track.load(.isDecodable))
    }

    @Test(.enabled(if: enabled)) func aVP9ClipBecomesAnMP4QuickTimePlays() async throws {
        let temp = try TempDir()
        let input = temp.url.appendingPathComponent("clip [v].mkv")
        let destination = temp.url.appendingPathComponent("out", isDirectory: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        try generate(["-f", "lavfi", "-i", "testsrc=size=640x360:rate=30:duration=2", "-f", "lavfi", "-i", "sine=duration=2",
                      "-c:v", "libvpx-vp9", "-b:v", "400k", "-deadline", "realtime", "-c:a", "libopus"], to: input)
        let output = try await MP4Converter().makeMP4(input, job: temp.url, into: destination) { _ in }
        #expect(output.lastPathComponent == "clip [v].mp4")
        #expect(output.deletingLastPathComponent().standardizedFileURL == destination.standardizedFileURL)
        let result = try await playable(output)
        #expect(result.playable && result.decodable)
        let size = try #require(try await AVURLAsset(url: output).loadTracks(withMediaType: .video).first?.load(.naturalSize))
        #expect(size == CGSize(width: 640, height: 360))
    }

    @Test(.enabled(if: enabled)) func anAV1MP4PlaysAsIs() async throws {
        let temp = try TempDir()
        let output = temp.url.appendingPathComponent("av1.mp4")
        try generate(["-f", "lavfi", "-i", "testsrc=size=640x360:rate=30:duration=2", "-c:v", "libsvtav1", "-preset", "12"], to: output)
        let result = try await playable(output)
        #expect(result.playable && result.decodable)
    }
}

/// The card's second phase after the bytes: "Converting to MP4", with a fraction when ffmpeg
/// reports one.
struct ConvertingCardTests {
    @Test func theLineSaysConvertingToMP4() {
        #expect(DownloadCardView.runningLine(site: "Instagram", progress: nil, size: nil, converting: true)
            == "Instagram \u{00B7} Converting to MP4")
        #expect(DownloadCardView.runningLine(site: "Instagram", progress: 0.424, size: 9_000_000, converting: true)
            == "Instagram \u{00B7} Converting to MP4, 42%")
    }

    @Test func theBoardMarksTheCardConvertingUntilItEnds() throws {
        var board = DownloadBoard()
        let id = board.start(URL(string: "https://www.instagram.com/reel/x/")!, now: 0)
        board.apply(.progress(0.99, size: 100), to: id, now: 1)
        #expect(board.cards.first?.converting == false)
        board.apply(.progress(0.3, size: nil, converting: true), to: id, now: 2)
        let card = try #require(board.cards.first)
        #expect(card.converting)
        #expect(card.phase == .running(0.3, size: nil))
        board.apply(.failed(DownloadFailure("No")), to: id, now: 3)
        #expect(board.cards.first?.converting == false)
    }
}

/// At launch, job folders a crash left in the download destination are removed - only those,
/// never through a link, never one a running download owns.
@MainActor
struct DownloadJobLeftoverTests {
    private let temp: TempDir
    private let downloads: URL

    init() throws {
        temp = try TempDir()
        downloads = temp.url.appendingPathComponent("Downloads", isDirectory: true)
        try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
    }

    private func folder(_ name: String, in parent: URL? = nil) throws -> URL {
        let url = (parent ?? downloads).appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try Data("part".utf8).write(to: url.appendingPathComponent("clip.mkv.part"))
        return url
    }

    private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

    @Test func aLeftoverJobFolderIsRemoved() throws {
        let leftover = try folder(MP4Conversion.jobPrefix + UUID().uuidString)
        DownloadJobFolders.cleanLeftovers(in: downloads)
        #expect(!exists(leftover))
    }

    @Test func anythingElseIsKept() throws {
        let kept = [
            try folder(".overhead-download-abc"),
            try folder(MP4Conversion.jobPrefix + UUID().uuidString.lowercased()),
            try folder(MP4Conversion.jobPrefix + UUID().uuidString + "x"),
            try folder("Holiday " + MP4Conversion.jobPrefix + UUID().uuidString),
            try folder(ConversionStaging.prefix + UUID().uuidString),
        ]
        let file = downloads.appendingPathComponent(MP4Conversion.jobPrefix + UUID().uuidString)
        try Data("mine".utf8).write(to: file)
        // A job folder inside a subfolder is out of scope.
        let nested = try folder(MP4Conversion.jobPrefix + UUID().uuidString, in: try folder("Playlist"))
        DownloadJobFolders.cleanLeftovers(in: downloads)
        #expect(kept.allSatisfy(exists))
        #expect(exists(file))
        #expect(exists(nested))
    }

    @Test func aLinkWithAJobFoldersNameIsNotFollowedOrRemoved() throws {
        let target = try folder("Elsewhere", in: temp.url)
        let link = downloads.appendingPathComponent(MP4Conversion.jobPrefix + UUID().uuidString)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        DownloadJobFolders.cleanLeftovers(in: downloads)
        #expect((try? FileManager.default.destinationOfSymbolicLink(atPath: link.path)) != nil)
        #expect(exists(target.appendingPathComponent("clip.mkv.part")))
    }

    @Test func aRunningDownloadsFolderIsKept() throws {
        let runner = FakeRunner()
        let downloader = YtDlpDownloader(
            runner: runner, folder: downloads,
            locate: { .success(DownloadTools(ytDlp: URL(fileURLWithPath: "/opt/homebrew/bin/yt-dlp"), ffmpeg: URL(fileURLWithPath: "/opt/homebrew/bin/ffmpeg"))) },
            cookieBrowser: { nil }
        )
        downloader.start(URL(string: "https://example.com/v")!) { _ in }
        let arguments = try #require(runner.runs.first).arguments
        let job = URL(fileURLWithPath: try #require(arguments.firstIndex(of: "-P").map { arguments[$0 + 1] }), isDirectory: true)
        let leftover = try folder(MP4Conversion.jobPrefix + UUID().uuidString)
        DownloadJobFolders.cleanLeftovers(in: downloads)
        #expect(exists(job))
        #expect(!exists(leftover))
        downloader.cancel()
        runner.runs[0].exit(1)
    }

    @Test func theShelfCleansItsDownloadsFolderWhenItStarts() throws {
        let leftover = try folder(MP4Conversion.jobPrefix + UUID().uuidString)
        let module = ShelfModule(
            store: ShelfStore(root: temp.url.appendingPathComponent("Shelf")),
            drags: FakeDragWatcher(), sharing: FakeSharing(), previewer: FakePreviewer(),
            makeDownloader: FakeDownloaders().make, makeProber: FakeProbers().make, makePlaylistProber: FakePlaylistProbers().make,
            downloadsFolder: downloads, links: FakeLinks(), opener: FakeOpener(), options: DownloadOptionsStore()
        )
        module.attach(ContextRecorder().context)
        #expect(!exists(leftover))
    }
}

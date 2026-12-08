import Foundation
import Testing
@testable import Overhead

/// A process runner that answers each executable with scripted lines and an exit status, and
/// records what ran and what was stopped.
final class ScriptedProcessRunner: ProcessRunning, @unchecked Sendable {
    struct Reply {
        var stdout: [String] = []
        var stderr: [String] = []
        var status: Int32 = 0
        /// Never exits on its own; only `terminate` ends it (status 255).
        var hangs = false
    }

    private let lock = NSLock()
    private var _runs: [(executable: String, arguments: [String])] = []
    private var _terminated = 0
    /// Answers by executable name ("ffmpeg"); the last matching reply wins.
    var replies: [String: Reply] = [:]
    var answer: ((String, [String]) -> Reply?)?

    var runs: [(executable: String, arguments: [String])] { lock.withLock { _runs } }
    var terminated: Int { lock.withLock { _terminated } }

    final class Running: RunningProcess, @unchecked Sendable {
        let stop: @Sendable () -> Void
        init(stop: @escaping @Sendable () -> Void) { self.stop = stop }
        func terminate() { stop() }
    }

    func run(
        _ executable: URL, arguments: [String], environment: [String: String],
        stdout: @escaping @Sendable (String) -> Void, stderr: @escaping @Sendable (String) -> Void,
        exit: @escaping @Sendable (Int32) -> Void
    ) throws -> any RunningProcess {
        let name = executable.lastPathComponent
        lock.withLock { _runs.append((name, arguments)) }
        let reply = answer?(name, arguments) ?? replies[name] ?? Reply()
        let ended = OnceFlag()
        let running = Running { [weak self] in
            self?.lock.withLock { self?._terminated += 1 }
            if ended.take() { exit(255) }
        }
        DispatchQueue.global().async {
            reply.stdout.forEach(stdout)
            reply.stderr.forEach(stderr)
            if !reply.hangs, ended.take() { exit(reply.status) }
        }
        return running
    }
}

final class OnceFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    func take() -> Bool { lock.withLock { defer { done = true }; return !done } }
}

final class FractionLog: @unchecked Sendable {
    private let lock = NSLock()
    private var _values: [Double?] = []
    var values: [Double?] { lock.withLock { _values } }
    func add(_ value: Double?) { lock.withLock { _values.append(value) } }
}

struct MediaCommandTests {
    private let input = URL(fileURLWithPath: "/tmp/in/clip.mov")
    private let output = URL(fileURLWithPath: "/tmp/out/clip.mp4")

    @Test func mp4IsH264AndAACAtItsOwnResolution() {
        let args = FFmpegCommand.arguments(input: input, output: output, target: .mp4)
        #expect(args.prefix(4) == ["-nostdin", "-hide_banner", "-i", input.path])
        #expect(args.contains("libx264") && args.contains("aac"))
        #expect(!args.contains { $0.hasPrefix("scale") || $0 == "-s" || $0 == "-vf" })
        #expect(Array(args.suffix(5)) == ["-progress", "pipe:1", "-nostats", "-n", output.path])
    }

    @Test func compressIsH264AtAHigherCRFThanMP4() throws {
        func crf(_ target: MediaTarget) throws -> Int {
            let args = FFmpegCommand.arguments(input: input, output: output, target: target)
            let index = try #require(args.firstIndex(of: "-crf"))
            return try #require(Int(args[index + 1]))
        }
        #expect(try crf(.compressedVideo) > crf(.mp4))
        #expect(FFmpegCommand.arguments(input: input, output: output, target: .compressedVideo).contains("libx264"))
    }

    @Test func audioTargetsDropTheVideo() {
        let mp3 = FFmpegCommand.arguments(input: input, output: output, target: .mp3)
        #expect(mp3.contains("-vn") && mp3.contains("libmp3lame"))
        let m4a = FFmpegCommand.arguments(input: input, output: output, target: .m4a)
        #expect(m4a.contains("-vn") && m4a.contains("aac"))
    }

    @Test func progressIsTheOutputTimeOverTheDuration() {
        #expect(FFmpegCommand.fraction(fromProgressLine: "out_time_us=5000000", duration: 10) == 0.5)
        #expect(FFmpegCommand.fraction(fromProgressLine: "out_time_us=50000000", duration: 10) == 1)
        #expect(FFmpegCommand.fraction(fromProgressLine: "out_time_us=N/A", duration: 10) == nil)
        #expect(FFmpegCommand.fraction(fromProgressLine: "frame=12", duration: 10) == nil)
        #expect(FFmpegCommand.fraction(fromProgressLine: "out_time_us=5000000", duration: nil) == nil)
    }

    @Test func ffmpegIsFoundOnItsOwnAndItsAbsenceSaysHowToInstall() {
        let found = FFmpegLocator.locate(in: ["/opt/homebrew/bin"], isExecutable: { $0.hasPrefix("/opt/homebrew/bin/ff") })
        #expect(found?.ffmpeg.path == "/opt/homebrew/bin/ffmpeg")
        #expect(found?.ffprobe.path == "/opt/homebrew/bin/ffprobe")
        #expect(FFmpegLocator.locate(in: ["/opt/homebrew/bin"], isExecutable: { _ in false }) == nil)
        #expect(ConvertBackend.ffmpeg.missingNote == "Install ffmpeg to convert video and audio: brew install ffmpeg")
    }

    @Test func withoutFFmpegMediaActionsAreHiddenAndTheNoteSaysWhy() {
        let video = URL(fileURLWithPath: "/tmp/a/clip.mov")
        let without = ConvertCatalogue(actions: ConvertAction.media, isAvailable: { $0 != .ffmpeg })
        #expect(!without.actions(for: [video]).contains { $0.backend == .ffmpeg })
        #expect(without.missingNotes(for: [video]) == [ConvertBackend.ffmpeg.missingNote!])
        let with = ConvertCatalogue(actions: ConvertAction.media)
        #expect(with.actions(for: [video]) == [.videoToMP4, .videoToMP3, .videoToM4A, .compressMOV])
        #expect(with.missingNotes(for: [video]).isEmpty)
    }

    @Test func compressVideoKeepsTheContainerAndIsOfferedOnlyWhereItCanBeKept() throws {
        let catalogue = ConvertCatalogue(actions: ConvertAction.all)
        func compress(_ name: String) -> ConvertAction? { catalogue.compressAction(for: [URL(fileURLWithPath: "/tmp/a/\(name)")]) }
        #expect(compress("clip.mp4")?.outputExtension == "mp4")
        #expect(compress("clip.m4v")?.outputExtension == "mp4")
        #expect(compress("clip.mov")?.outputExtension == "mov")
        #expect(compress("clip.mov")?.operation == .media(.compressedVideo))
        for other in ["clip.webm", "clip.avi"] {
            #expect(compress(other) == nil, "\(other)")
            #expect(catalogue.actions(for: [URL(fileURLWithPath: "/tmp/a/\(other)")]).contains(.videoToMP4), "\(other)")
        }
    }

    @Test func anMP4IsNotOfferedAsMP4AndAudioConvertsBothWays() {
        let catalogue = ConvertCatalogue(actions: ConvertAction.media)
        #expect(!catalogue.actions(for: [URL(fileURLWithPath: "/tmp/a/clip.mp4")]).contains(.videoToMP4))
        #expect(catalogue.actions(for: [URL(fileURLWithPath: "/tmp/a/song.mp3")]) == [.mp3ToM4A])
        #expect(catalogue.actions(for: [URL(fileURLWithPath: "/tmp/a/song.m4a")]) == [.m4aToMP3])
    }
}

struct FFmpegConverterTests {
    private let tools = FFmpegTools(ffmpeg: URL(fileURLWithPath: "/x/ffmpeg"), ffprobe: URL(fileURLWithPath: "/x/ffprobe"))
    private let input = URL(fileURLWithPath: "/tmp/in/clip.mov")
    private let output = URL(fileURLWithPath: "/tmp/out/clip.mp4")

    @Test func progressIsReportedAgainstTheProbedDuration() async throws {
        let runner = ScriptedProcessRunner()
        runner.replies["ffprobe"] = .init(stdout: ["8.000000"])
        runner.replies["ffmpeg"] = .init(stdout: ["frame=1", "out_time_us=2000000", "out_time_us=4000000", "progress=end"])
        let converter = FFmpegConverter(runner: runner, locate: { tools })
        let log = FractionLog()
        try await converter.convert(input, to: output, target: .mp4) { log.add($0) }
        #expect(log.values.compactMap { $0 } == [0.25, 0.5])
        #expect(runner.runs.map(\.executable) == ["ffprobe", "ffmpeg"])
        #expect(runner.runs.first?.arguments.last == input.path)
    }

    @Test func withoutADurationTheRingIsIndeterminate() async throws {
        let runner = ScriptedProcessRunner()
        runner.replies["ffprobe"] = .init(stdout: ["N/A"])
        runner.replies["ffmpeg"] = .init(stdout: ["out_time_us=2000000"])
        let log = FractionLog()
        try await FFmpegConverter(runner: runner, locate: { tools }).convert(input, to: output, target: .mp4) { log.add($0) }
        #expect(log.values.allSatisfy { $0 == nil })
    }

    @Test func aFailedRunReportsFFmpegsLastLine() async throws {
        let runner = ScriptedProcessRunner()
        runner.replies["ffprobe"] = .init(stdout: ["1.0"])
        runner.replies["ffmpeg"] = .init(stderr: ["noise", "clip.mov: Invalid data found when processing input"], status: 1)
        await #expect(throws: ConversionError("ffmpeg couldn't convert clip.mov: Invalid data found when processing input")) {
            try await FFmpegConverter(runner: runner, locate: { tools }).convert(input, to: output, target: .mp4) { _ in }
        }
    }

    @Test func missingFFmpegFailsWithTheInstallLine() async throws {
        await #expect(throws: ConversionError(ConvertBackend.ffmpeg.missingNote!)) {
            try await FFmpegConverter(runner: ScriptedProcessRunner(), locate: { nil }).convert(input, to: output, target: .mp4) { _ in }
        }
    }

    @Test func cancellingStopsFFmpeg() async throws {
        let runner = ScriptedProcessRunner()
        runner.replies["ffprobe"] = .init(stdout: ["1.0"])
        runner.replies["ffmpeg"] = .init(hangs: true)
        let converter = FFmpegConverter(runner: runner, locate: { tools })
        let task = Task { try await converter.convert(input, to: output, target: .mp4) { _ in } }
        for _ in 0..<200 where runner.runs.count < 2 { try await Task.sleep(for: .milliseconds(10)) }
        task.cancel()
        await #expect(throws: (any Error).self) { try await task.value }
        #expect(runner.terminated == 1)
    }
}

/// Real ffmpeg on synthetic clips; skipped where Homebrew's ffmpeg is not installed.
@Suite(.enabled(if: FFmpegLocator.locate() != nil))
struct FFmpegSmokeTests {
    private let temp: TempDir
    private let tools = FFmpegLocator.locate()!
    private let converter = FFmpegConverter()

    init() throws { temp = try TempDir() }

    /// A 2 s 320x240 test pattern with a 440 Hz tone.
    private func clip(_ name: String = "clip.mov") throws -> URL {
        let url = temp.url.appendingPathComponent(name)
        let process = Process()
        process.executableURL = tools.ffmpeg
        process.arguments = [
            "-v", "error", "-f", "lavfi", "-i", "testsrc=duration=2:size=320x240:rate=25",
            "-f", "lavfi", "-i", "sine=frequency=440:duration=2", "-shortest", "-c:v", "mjpeg", "-q:v", "2", "-c:a", "pcm_s16le", url.path,
        ]
        try process.run()
        process.waitUntilExit()
        try #require(process.terminationStatus == 0)
        return url
    }

    private func streams(_ url: URL) throws -> String {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = tools.ffprobe
        process.arguments = ["-v", "error", "-show_entries", "stream=codec_name,width,height", "-of", "csv=p=0", url.path]
        process.standardOutput = pipe
        try process.run()
        process.waitUntilExit()
        return String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    }

    @Test func aVideoBecomesAPlayableMP4AtItsOwnSize() async throws {
        let output = temp.url.appendingPathComponent("out.mp4")
        let log = FractionLog()
        try await converter.convert(try clip(), to: output, target: .mp4) { log.add($0) }
        let found = try streams(output)
        #expect(found.contains("h264,320,240") && found.contains("aac"))
        #expect(await converter.isValid(output, target: .mp4))
        #expect(log.values.compactMap { $0 }.last ?? 0 > 0.9)
    }

    @Test func compressingAVideoMakesItSmaller() async throws {
        let input = try clip()
        let output = temp.url.appendingPathComponent("out.mp4")
        try await converter.convert(input, to: output, target: .compressedVideo) { _ in }
        #expect(try streams(output).contains("h264,320,240"))
        #expect(ConversionRunner.size(of: output) < ConversionRunner.size(of: input))
    }

    @Test func compressingAMOVKeepsItAQuickTimeMovieWithH264AndAAC() async throws {
        let input = try clip()
        let output = temp.url.appendingPathComponent("out.mov")
        try await converter.convert(input, to: output, target: .compressedVideo) { _ in }
        let found = try streams(output)
        #expect(found.contains("h264,320,240") && found.contains("aac"))
        #expect(await converter.isValid(output, target: .compressedVideo))
        let process = Process()
        let pipe = Pipe()
        process.executableURL = tools.ffprobe
        process.arguments = ["-v", "error", "-show_entries", "format=format_name", "-of", "csv=p=0", output.path]
        process.standardOutput = pipe
        try process.run()
        process.waitUntilExit()
        let format = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        #expect(format.contains("mov"))
        // ffprobe names the whole mov family "mov,mp4,m4a,..."; the brand tells QuickTime apart.
        let head = try Data(contentsOf: output).prefix(12)
        #expect(String(decoding: head.suffix(4), as: UTF8.self) == "qt  ")
    }

    @Test func videoAndAudioBecomeMP3AndM4A() async throws {
        let mp3 = temp.url.appendingPathComponent("out.mp3")
        let m4a = temp.url.appendingPathComponent("back.m4a")
        try await converter.convert(try clip(), to: mp3, target: .mp3) { _ in }
        #expect(try streams(mp3).trimmingCharacters(in: .whitespacesAndNewlines) == "mp3")
        try await converter.convert(mp3, to: m4a, target: .m4a) { _ in }
        #expect(try streams(m4a).trimmingCharacters(in: .whitespacesAndNewlines) == "aac")
        #expect(await converter.isValid(m4a, target: .m4a))
        #expect(await !converter.isValid(m4a, target: .mp3))
    }
}

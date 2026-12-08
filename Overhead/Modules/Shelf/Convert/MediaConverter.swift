import Foundation

/// What ffmpeg makes.
enum MediaTarget: Hashable, Sendable {
    /// H.264 video, AAC audio.
    case mp4
    case mp3
    case m4a
    /// H.264/AAC at the video's own resolution, at a higher CRF than `.mp4`.
    case compressedVideo
}

/// Converts video and audio, and checks a result is playable.
protocol MediaConverting: Sendable {
    /// `progress` gets a fraction when the duration is known, nil otherwise.
    func convert(
        _ input: URL, to output: URL, target: MediaTarget, progress: @escaping @Sendable (Double?) async -> Void
    ) async throws
    func isValid(_ output: URL, target: MediaTarget) async -> Bool
}

struct FFmpegTools: Equatable, Sendable {
    var ffmpeg: URL
    var ffprobe: URL
}

/// Finds ffmpeg and ffprobe on their own (not through yt-dlp), Overhead's own copies before
/// Homebrew's: a GUI app's PATH has neither folder, so they are searched directly.
enum FFmpegLocator {
    static func locate(
        in folders: [String] = ToolLocator.searchPaths,
        isExecutable: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }
    ) -> FFmpegTools? {
        for folder in folders {
            let ffmpeg = "\(folder)/ffmpeg", ffprobe = "\(folder)/ffprobe"
            if isExecutable(ffmpeg), isExecutable(ffprobe) {
                return FFmpegTools(ffmpeg: URL(fileURLWithPath: ffmpeg), ffprobe: URL(fileURLWithPath: ffprobe))
            }
        }
        return nil
    }
}

/// ffmpeg's and ffprobe's argument lists: always arrays, never a shell string.
enum FFmpegCommand {
    static let mp4CRF = 20
    static let compressCRF = 28

    static func arguments(input: URL, output: URL, target: MediaTarget) -> [String] {
        let codecs: [String] = switch target {
        case .mp4:
            video(crf: mp4CRF) + ["-c:a", "aac", "-b:a", "192k", "-movflags", "+faststart"]
        case .compressedVideo:
            video(crf: compressCRF) + ["-c:a", "aac", "-b:a", "128k", "-movflags", "+faststart"]
        case .mp3:
            ["-vn", "-map", "0:a:0", "-c:a", "libmp3lame", "-q:a", "2"]
        case .m4a:
            ["-vn", "-map", "0:a:0", "-c:a", "aac", "-b:a", "192k", "-movflags", "+faststart"]
        }
        // `-n`: never overwrite; staging names are fresh anyway.
        return ["-nostdin", "-hide_banner", "-i", input.path] + codecs + ["-progress", "pipe:1", "-nostats", "-n", output.path]
    }

    /// The first video stream and the first audio stream if there is one, at the same size.
    private static func video(crf: Int) -> [String] {
        ["-map", "0:v:0", "-map", "0:a:0?", "-c:v", "libx264", "-preset", "medium", "-crf", String(crf), "-pix_fmt", "yuv420p"]
    }

    static func durationArguments(_ input: URL) -> [String] {
        ["-v", "error", "-show_entries", "format=duration", "-of", "default=noprint_wrappers=1:nokey=1", input.path]
    }

    static func streamArguments(_ input: URL) -> [String] {
        ["-v", "error", "-show_entries", "stream=codec_name", "-of", "csv=p=0", input.path]
    }

    /// From `-progress` output: `out_time_us=` over the duration, at most 1.
    static func fraction(fromProgressLine line: String, duration: Double?) -> Double? {
        guard let duration, duration > 0, line.hasPrefix("out_time_us="),
              let micros = Double(line.dropFirst("out_time_us=".count))
        else { return nil }
        return min(max(micros / 1_000_000 / duration, 0), 1)
    }
}

/// Media through ffmpeg: the duration from ffprobe, then ffmpeg with `-progress`
/// on stdout for a measurable fraction. Cancelling the task stops ffmpeg.
struct FFmpegConverter: MediaConverting {
    var runner: any ProcessRunning = SystemProcessRunner()
    var locate: @Sendable () -> FFmpegTools? = { FFmpegLocator.locate() }

    func convert(
        _ input: URL, to output: URL, target: MediaTarget, progress: @escaping @Sendable (Double?) async -> Void
    ) async throws {
        guard let tools = locate() else { throw ConversionError(ConvertBackend.ffmpeg.missingNote ?? "ffmpeg is missing") }
        let probe = try await ConvertProcess.run(runner, tools.ffprobe, FFmpegCommand.durationArguments(input))
        let duration = probe.status == 0 ? probe.stdout.lazy.compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }.first : nil
        await progress(nil)
        let fractions = AsyncStream<Double>.makeStream()
        let reporter = Task {
            var shown = -1.0
            for await fraction in fractions.stream where fraction - shown >= 0.01 {
                shown = fraction
                await progress(fraction)
            }
        }
        let ended: ConvertProcess.Ended
        do {
            ended = try await ConvertProcess.run(runner, tools.ffmpeg, FFmpegCommand.arguments(input: input, output: output, target: target)) { line in
                if let fraction = FFmpegCommand.fraction(fromProgressLine: line, duration: duration) { fractions.continuation.yield(fraction) }
            }
        } catch {
            fractions.continuation.finish()
            throw error
        }
        fractions.continuation.finish()
        await reporter.value
        try Task.checkCancellation()
        guard ended.status == 0 else {
            let last = ended.stderr.last { !$0.trimmingCharacters(in: .whitespaces).isEmpty } ?? "exit \(ended.status)"
            let reason = last.hasPrefix(input.path + ": ") ? String(last.dropFirst(input.path.count + 2))
                : last.hasPrefix(input.lastPathComponent + ": ") ? String(last.dropFirst(input.lastPathComponent.count + 2)) : last
            throw ConversionError("ffmpeg couldn't convert \(input.lastPathComponent): \(reason)")
        }
    }

    /// Playable: ffprobe reads the streams the target must have.
    func isValid(_ output: URL, target: MediaTarget) async -> Bool {
        guard let tools = locate(),
              let ended = try? await ConvertProcess.run(runner, tools.ffprobe, FFmpegCommand.streamArguments(output)),
              ended.status == 0
        else { return false }
        let codecs = Set(ended.stdout.map { $0.trimmingCharacters(in: CharacterSet(charactersIn: ", ")) })
        return switch target {
        case .mp4, .compressedVideo: codecs.contains("h264")
        case .mp3: codecs == ["mp3"]
        case .m4a: codecs == ["aac"]
        }
    }
}

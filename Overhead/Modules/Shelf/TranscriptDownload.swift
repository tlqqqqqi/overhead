import Foundation

/// The transcript's metadata run, read: the header fields and the track to fetch.
struct TranscriptSource: Equatable, Sendable {
    static let tag = "OVH-TRANSCRIPT "
    static let noSubtitles = "This video has no subtitles"

    var id: String
    var header: TranscriptHeader
    var thumbnail: URL?
    /// The original-language track (`SubtitleTrack.choose`); nil when the video has none.
    var track: SubtitleTrack?

    static func parse(_ line: String) -> TranscriptSource? {
        guard line.hasPrefix(tag),
              let object = try? JSONSerialization.jsonObject(with: Data(line.dropFirst(tag.count).utf8)),
              let info = object as? [String: Any],
              let id = text(info["id"])
        else { return nil }
        var track = SubtitleTrack.choose(from: info)
        // A site that names no language but has one uploaded track: that track.
        if track == nil, text(info["language"]) == nil,
           let manual = info["subtitles"] as? [String: Any], manual.count == 1, let code = manual.keys.first {
            track = SubtitleTrack(code: code, automatic: false)
        }
        var language = track?.code ?? text(info["language"]) ?? ""
        if language.hasSuffix("-orig") { language.removeLast("-orig".count) }
        let header = TranscriptHeader(
            title: text(info["title"]).map(TranscriptMarkdown.cleanTitle) ?? id,
            channel: text(info["channel"]) ?? text(info["uploader"]),
            link: text(info["webpage_url"]) ?? "",
            language: language,
            automatic: track?.automatic ?? false
        )
        let thumbnail = text(info["thumbnail"]).flatMap(URL.init(string:)).flatMap { VideoLink.isWebLink($0) ? $0 : nil }
        return TranscriptSource(id: id, header: header, thumbnail: thumbnail, track: track)
    }

    private static func text(_ value: Any?) -> String? {
        (value as? String).flatMap { $0.isEmpty ? nil : $0 }
    }
}

/// A Transcript card's download: a metadata run picks the original-language track, a
/// subtitle run fetches it alone (no video) into a work folder, and the Markdown transcript is
/// saved into `folder` as "<title>.md", never over an existing file ("<title> 2.md").
@MainActor
final class YtDlpTranscriber {
    private let runner: any ProcessRunning
    private let folder: URL
    private let locate: () -> Result<DownloadTools, DownloadError>
    private let cookieBrowser: () -> String?
    private let log: (String) -> Void
    private let workRoot: URL

    private var process: (any RunningProcess)?
    private var job = 0
    private var isCancelled = false
    private var errors: [String] = []
    private var source: TranscriptSource?
    /// Set during a one-run transcript: the details line is reported as soon as it arrives.
    private var oneRunInfo: (@MainActor (DownloadEvent) -> Void)?
    private var work: URL?
    /// The browser the runs read cookies from, named in a Full Disk Access failure.
    private var browser: String?
    private let save: TranscriptSaver.Save
    /// Reading the subtitles and writing the transcript, after the yt-dlp runs.
    private var saving: Task<URL, any Error>?

    init(
        runner: any ProcessRunning,
        folder: URL,
        locate: @escaping () -> Result<DownloadTools, DownloadError>,
        cookieBrowser: @escaping () -> String?,
        log: @escaping (String) -> Void,
        workRoot: URL = FileManager.default.temporaryDirectory,
        save: @escaping TranscriptSaver.Save = TranscriptSaver.save
    ) {
        self.save = save
        self.runner = runner
        self.folder = folder
        self.locate = locate
        self.cookieBrowser = cookieBrowser
        self.log = log
        self.workRoot = workRoot
    }

    var isRunning: Bool { process != nil || saving != nil }

    func start(_ link: URL, options _: DownloadOptions, probe: VideoProbe, onEvent: @escaping @MainActor (DownloadEvent) -> Void) {
        guard !isRunning else { return }
        oneRunInfo = nil
        if let track = probe.subtitleTrack {
            startOneRun(link, track: track, onEvent: onEvent)
            return
        }
        let tools: DownloadTools
        let browser = cookieBrowser()
        let arguments: [String]
        do {
            tools = try locate().get()
            arguments = try YtDlpCommand.transcriptInfoArguments(link: link, jsRuntime: tools.deno, cookiesFrom: browser)
        } catch {
            onEvent(.failed(DownloadFailure(error.message)))
            return
        }
        job += 1
        self.browser = browser
        isCancelled = false
        errors = []
        source = nil
        launch(tools: tools, arguments: arguments, onEvent: onEvent) { [weak self] in
            self?.read(link: link, tools: tools, browser: browser, onEvent: onEvent)
        }
    }

    /// The card's probe already chose the track: one yt-dlp run prints the details (shown as
    /// soon as they arrive) and writes the subtitles, so YouTube is looked up once, not twice.
    private func startOneRun(_ link: URL, track: SubtitleTrack, onEvent: @escaping @MainActor (DownloadEvent) -> Void) {
        let browser = cookieBrowser()
        let work = workRoot.appendingPathComponent("Overhead-transcript-\(UUID().uuidString)", isDirectory: true)
        let tools: DownloadTools
        let arguments: [String]
        do {
            tools = try locate().get()
            arguments = try YtDlpCommand.transcriptOneRunArguments(
                link: link, folder: work, track: track, jsRuntime: tools.deno, cookiesFrom: browser
            )
            try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        } catch let error as DownloadError {
            onEvent(.failed(DownloadFailure(error.message)))
            return
        } catch {
            log("Transcript: could not prepare the work folder: \(error)")
            onEvent(.failed(DownloadFailure("Could not save the transcript")))
            return
        }
        job += 1
        self.browser = browser
        isCancelled = false
        errors = []
        source = nil
        self.work = work
        oneRunInfo = onEvent
        launch(tools: tools, arguments: arguments, onEvent: onEvent) { [weak self] in
            guard let self else { return }
            self.oneRunInfo = nil
            guard var source = self.source else {
                self.removeWork()
                self.log("Transcript: yt-dlp printed no metadata:\n" + self.errors.joined(separator: "\n"))
                onEvent(.failed(DownloadFailure("Could not read the video's details")))
                return
            }
            source.track = track
            self.save(source: source, onEvent: onEvent)
        }
    }

    func cancel() {
        if let saving {
            isCancelled = true
            saving.cancel()
            return
        }
        guard let process else { return }
        isCancelled = true
        process.terminate()
    }

    /// The metadata run ended well: the track is fetched, or there is none.
    private func read(link: URL, tools: DownloadTools, browser: String?, onEvent: @escaping @MainActor (DownloadEvent) -> Void) {
        guard let source else {
            log("Transcript: yt-dlp printed no metadata:\n" + errors.joined(separator: "\n"))
            onEvent(.failed(DownloadFailure("Could not read the video's details")))
            return
        }
        onEvent(.info(VideoInfo(id: source.id, title: source.header.title, thumbnail: source.thumbnail)))
        guard let track = source.track else {
            onEvent(.failed(DownloadFailure(TranscriptSource.noSubtitles)))
            return
        }
        let work = workRoot.appendingPathComponent("Overhead-transcript-\(UUID().uuidString)", isDirectory: true)
        let arguments: [String]
        do {
            try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
            arguments = try YtDlpCommand.transcriptArguments(
                link: link, folder: work, track: track, jsRuntime: tools.deno, cookiesFrom: browser
            )
        } catch {
            log("Transcript: could not prepare the work folder: \(error)")
            onEvent(.failed(DownloadFailure("Could not save the transcript")))
            return
        }
        self.work = work
        errors = []
        launch(tools: tools, arguments: arguments, onEvent: onEvent) { [weak self] in
            self?.save(source: source, onEvent: onEvent)
        }
    }

    /// The subtitle run ended well: its file becomes the transcript off the main actor. The
    /// job stays running, and cancellable, until the save ended; it removes the work folder.
    private func save(source: TranscriptSource, onEvent: @escaping @MainActor (DownloadEvent) -> Void) {
        guard let work else { return }
        let current = job
        let task = Task.detached(priority: .userInitiated) { [save, folder] in
            try await save(TranscriptSaver.Job(work: work, source: source, folder: folder))
        }
        saving = task
        Task { @MainActor [weak self] in
            let result = await task.result
            self?.saved(result, job: current, onEvent: onEvent)
        }
    }

    private func saved(_ result: Result<URL, any Error>, job: Int, onEvent: @MainActor (DownloadEvent) -> Void) {
        guard job == self.job, saving != nil else { return }
        saving = nil
        removeWork()
        if isCancelled {
            // A cancel that came as the file was written still wins: no file is left.
            if case let .success(file) = result { try? FileManager.default.removeItem(at: file) }
            onEvent(.cancelled)
            return
        }
        switch result {
        case let .success(file):
            onEvent(.finished(file))
        case let .failure(error as TranscriptSaver.Failure):
            log("Transcript: \(error.logText)\n" + errors.joined(separator: "\n"))
            onEvent(.failed(DownloadFailure(error.reason)))
        case let .failure(error):
            log("Transcript: could not save: \(error)")
            onEvent(.failed(DownloadFailure(error is CancellationError ? "Cancelled" : "Could not save the transcript")))
        }
    }

    private func removeWork() {
        if let work { try? FileManager.default.removeItem(at: work) }
        work = nil
    }

    /// Runs yt-dlp for the current job; `next` follows a run that exited 0.
    private func launch(
        tools: DownloadTools, arguments: [String],
        onEvent: @escaping @MainActor (DownloadEvent) -> Void,
        next: @escaping @MainActor () -> Void
    ) {
        let current = job
        let main: @Sendable (@escaping @MainActor () -> Void) -> Void = { work in
            DispatchQueue.main.async { MainActor.assumeIsolated { work() } }
        }
        do {
            process = try runner.run(
                tools.ytDlp,
                arguments: arguments,
                environment: YtDlpCommand.environment(base: ProcessInfo.processInfo.environment, tools: tools),
                stdout: { [weak self] line in
                    main {
                        guard let self, current == self.job, let source = TranscriptSource.parse(line) else { return }
                        let first = self.source == nil
                        self.source = source
                        if first, let report = self.oneRunInfo {
                            report(.info(VideoInfo(id: source.id, title: source.header.title, thumbnail: source.thumbnail)))
                        }
                    }
                },
                stderr: { [weak self] line in
                    main {
                        guard let self, current == self.job else { return }
                        self.errors.append(line)
                        if self.errors.count > 50 { self.errors.removeFirst() }
                    }
                },
                exit: { [weak self] status in
                    main { self?.exited(status, job: current, onEvent: onEvent, next: next) }
                }
            )
        } catch {
            process = nil
            removeWork()
            log("Could not start yt-dlp: \(error)")
            onEvent(.failed(DownloadFailure("Could not start yt-dlp")))
        }
    }

    private func exited(
        _ status: Int32, job: Int,
        onEvent: @MainActor (DownloadEvent) -> Void,
        next: @MainActor () -> Void
    ) {
        guard job == self.job, process != nil else { return }
        process = nil
        if isCancelled {
            removeWork()
            onEvent(.cancelled)
        } else if status != 0 {
            removeWork()
            log("Transcript failed (yt-dlp exit \(status)):\n" + errors.joined(separator: "\n"))
            onEvent(.failed(YtDlpOutput.failure(from: errors, browser: browser)))
        } else {
            next()
        }
    }
}

/// Turns the subtitle run's work folder into the Markdown file, off the main actor; checks for
/// cancellation between steps.
enum TranscriptSaver {
    struct Job: Sendable {
        var work: URL
        var source: TranscriptSource
        var folder: URL
    }

    typealias Save = @Sendable (Job) async throws -> URL

    struct Failure: Error, Equatable {
        /// The card's line.
        var reason: String
        var logText: String
    }

    @Sendable static func save(_ job: Job) async throws -> URL {
        let files = FileManager.default
        guard let file = (try? files.contentsOfDirectory(at: job.work, includingPropertiesForKeys: nil))?
            .first(where: { YtDlpOutput.subtitleExtensions.contains($0.pathExtension.lowercased()) })
        else { throw Failure(reason: TranscriptSource.noSubtitles, logText: "yt-dlp wrote no subtitle file") }
        try Task.checkCancellation()
        let cues: [TranscriptCue]
        do {
            cues = try TranscriptMarkdown.cues(fileAt: file, automatic: job.source.header.automatic)
        } catch {
            throw Failure(reason: "Could not read this video's subtitles", logText: "could not read \(file.lastPathComponent): \(error)")
        }
        guard !cues.isEmpty else {
            throw Failure(reason: TranscriptSource.noSubtitles, logText: "\(file.lastPathComponent) holds no cues")
        }
        try Task.checkCancellation()
        let text = TranscriptMarkdown.render(header: job.source.header, cues: cues)
        try Task.checkCancellation()
        do {
            return try write(text, name: TranscriptMarkdown.fileName(title: job.source.header.title), into: job.folder)
        } catch {
            throw Failure(reason: "Could not save the transcript", logText: "could not write into \(job.folder.path): \(error)")
        }
    }

    /// Writes into `folder` under the first free name; never replaces a file.
    static func write(_ text: String, name: String, into folder: URL) throws -> URL {
        let data = Data(text.utf8)
        var taken = Set((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])
        while true {
            let target = folder.appendingPathComponent(ShelfStore.freeName(name, taken: taken))
            do {
                try data.write(to: target, options: .withoutOverwriting)
                return target
            } catch CocoaError.fileWriteFileExists {
                taken.insert(target.lastPathComponent)
            }
        }
    }
}

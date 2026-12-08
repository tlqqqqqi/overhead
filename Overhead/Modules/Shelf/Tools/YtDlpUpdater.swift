import Foundation
import os

/// Keeps Overhead's own yt-dlp (Application Support/Overhead/bin/yt-dlp) current with
/// `yt-dlp -U`: at most once a day, when a download starts or after a failure that looks like
/// a site changed under yt-dlp. Homebrew's or any other copy is never run with `-U` (Homebrew
/// updates its own).
///
/// The update runs beside the download, never before it: yt-dlp downloads the new build to a
/// side file, checks it against the release's SHA2-256SUMS and renames it over the old one, so
/// a run already started keeps the file it opened and the next run gets the new one. It is
/// stopped after `timeout`; a failure is logged and waits for the next day, never failing a
/// download.
@MainActor
final class YtDlpUpdater {
    static let interval: TimeInterval = 24 * 3600
    static let timeout: TimeInterval = 300
    static let lastUpdateKey = "shelf.ytDlpUpdatedAt"

    /// yt-dlp's own words when a site changed under it; kept narrow so an ordinary failure
    /// (a private or removed video, a 404) never triggers an update. Checked against yt-dlp's
    /// error texts: `RegexNotFoundError` ("Unable to extract ..."), YouTube's signature and
    /// n-parameter errors, the bot check newer player clients often avoid, and the 403 an
    /// outdated YouTube extractor gets for its stream URLs.
    static let extractorBreakMarkers = [
        "unable to extract",
        "nsig extraction failed",
        "signature extraction failed",
        "sign in to confirm",
        "http error 403",
    ]

    private let ownCopy: URL
    private let runner: any ProcessRunning
    private let isExecutable: (String) -> Bool
    private let now: () -> Date
    private let lastUpdate: () -> Date?
    private let setLastUpdate: (Date) -> Void
    private let after: (TimeInterval, @escaping @MainActor () -> Void) -> Void
    private let log: (String) -> Void
    private var process: (any RunningProcess)?
    private var run = 0
    private var errors: [String] = []

    init(
        ownCopy: URL = URL(fileURLWithPath: ToolLocator.appBinFolder).appendingPathComponent("yt-dlp"),
        runner: any ProcessRunning = SystemProcessRunner(),
        isExecutable: @escaping (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) },
        now: @escaping () -> Date = Date.init,
        lastUpdate: @escaping () -> Date? = {
            let seconds = UserDefaults.standard.double(forKey: YtDlpUpdater.lastUpdateKey)
            return seconds > 0 ? Date(timeIntervalSince1970: seconds) : nil
        },
        setLastUpdate: @escaping (Date) -> Void = {
            UserDefaults.standard.set($0.timeIntervalSince1970, forKey: YtDlpUpdater.lastUpdateKey)
        },
        after: @escaping (TimeInterval, @escaping @MainActor () -> Void) -> Void = { delay, work in
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { MainActor.assumeIsolated { work() } }
        },
        log: @escaping (String) -> Void = { YtDlpUpdater.logger.info("\($0, privacy: .public)") }
    ) {
        self.ownCopy = ownCopy
        self.runner = runner
        self.isExecutable = isExecutable
        self.now = now
        self.lastUpdate = lastUpdate
        self.setLastUpdate = setLastUpdate
        self.after = after
        self.log = log
    }

    private nonisolated static let logger = Logger(subsystem: "Overhead", category: "Shelf")

    var isUpdating: Bool { process != nil }

    static func looksLikeExtractorBreak(_ text: String) -> Bool {
        let lower = text.lowercased()
        return extractorBreakMarkers.contains { lower.contains($0) }
    }

    /// Starts `yt-dlp -U` on Overhead's own copy when it exists and the last attempt is a day
    /// old (or in the future: a clock set back). The attempt is stamped as it starts, so a
    /// failing update is tried again only the next day.
    func updateIfDue() {
        guard process == nil, isExecutable(ownCopy.path) else { return }
        let current = now()
        if let last = lastUpdate(), last <= current, current.timeIntervalSince(last) < Self.interval { return }
        setLastUpdate(current)
        run += 1
        let job = run
        errors = []
        let main: @Sendable (@escaping @MainActor () -> Void) -> Void = { work in
            DispatchQueue.main.async { MainActor.assumeIsolated { work() } }
        }
        do {
            process = try runner.run(
                ownCopy, arguments: ["-U"],
                environment: ProcessInfo.processInfo.environment,
                stdout: { _ in },
                stderr: { [weak self] line in main { self?.errors.append(line) } },
                exit: { [weak self] status in main { self?.ended(status, job: job) } }
            )
        } catch {
            log("yt-dlp update could not start: \(error)")
            return
        }
        after(Self.timeout) { [weak self] in
            guard let self, self.run == job, let process = self.process else { return }
            self.process = nil
            process.terminate()
            self.log("yt-dlp update stopped after \(Int(Self.timeout)) s")
        }
    }

    private func ended(_ status: Int32, job: Int) {
        guard job == run, process != nil else { return }
        process = nil
        if status != 0 {
            log("yt-dlp update failed (exit \(status)):\n" + errors.suffix(10).joined(separator: "\n"))
        }
    }
}

// MARK: - Where each tool comes from

enum ToolSource: Equatable, Sendable {
    case overhead
    case homebrew
    case missing

    var title: String {
        switch self {
        case .overhead: "Overhead's copy"
        case .homebrew: "Homebrew"
        case .missing: "Not installed"
        }
    }
}

/// One row of Settings' tools list.
struct ToolStatus: Equatable, Sendable {
    var name: String
    var source: ToolSource
    var version: String?

    /// "Overhead's copy · 2026.12.06", "Homebrew · 9.1", "Not installed".
    var detail: String {
        guard source != .missing, let version else { return source.title }
        return "\(source.title) \u{00B7} \(version)"
    }
}

/// yt-dlp, ffmpeg and ffprobe as the app would find them, with their versions. Runs the tools:
/// call it off the main thread.
enum ToolInventory {
    static let names = ["yt-dlp", "ffmpeg", "ffprobe"]

    /// The first folder holding the tool, as `ToolLocator` searches; Overhead's own bin folder
    /// is "Overhead's copy", any other "Homebrew".
    static func source(
        of name: String,
        in folders: [String] = ToolLocator.searchPaths,
        appBin: String = ToolLocator.appBinFolder,
        isExecutable: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }
    ) -> (source: ToolSource, url: URL?) {
        guard let folder = folders.first(where: { isExecutable("\($0)/\(name)") }) else { return (.missing, nil) }
        return (folder == appBin ? .overhead : .homebrew, URL(fileURLWithPath: "\(folder)/\(name)"))
    }

    /// yt-dlp's `--version` line as it is; ffmpeg's and ffprobe's `-version` first line, from
    /// "ffmpeg version 9.1 Copyright ..." the word after "version" (the whole line when it
    /// reads otherwise).
    static func version(of name: String, output: String) -> String? {
        guard let line = output.split(whereSeparator: \.isNewline).first.map({ $0.trimmingCharacters(in: .whitespaces) }),
              !line.isEmpty
        else { return nil }
        let words = line.split(separator: " ")
        if name != "yt-dlp", let at = words.firstIndex(of: "version"), words.index(after: at) < words.endIndex {
            return String(words[words.index(after: at)])
        }
        return line
    }

    static func load(
        in folders: [String] = ToolLocator.searchPaths,
        appBin: String = ToolLocator.appBinFolder,
        isExecutable: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) },
        run: (URL, [String]) -> String? = { output(of: $0, $1) }
    ) -> [ToolStatus] {
        names.map { name in
            let found = source(of: name, in: folders, appBin: appBin, isExecutable: isExecutable)
            let version = found.url
                .flatMap { run($0, [name == "yt-dlp" ? "--version" : "-version"]) }
                .flatMap { version(of: name, output: $0) }
            return ToolStatus(name: name, source: found.source, version: version)
        }
    }

    /// The program's standard output, or nil when it fails or takes over 15 s.
    static func output(of tool: URL, _ arguments: [String]) -> String? {
        let process = Process()
        process.executableURL = tool
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let pipe = Pipe()
        process.standardOutput = pipe
        do { try process.run() } catch { return nil }
        let watchdog = DispatchWorkItem { [process] in if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 15, execute: watchdog)
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        watchdog.cancel()
        guard process.terminationReason == .exit, process.terminationStatus == 0 else { return nil }
        return String(decoding: data, as: UTF8.self)
    }
}

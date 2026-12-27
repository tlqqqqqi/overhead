import Foundation

/// One video of a playlist, as the flat run lists it.
struct PlaylistEntry: Equatable, Sendable {
    var id: String
    /// nil when the flat run gave none.
    var title: String?

    /// The link this entry downloads by itself (with `--no-playlist`, as any video).
    var link: URL { VideoLink.watchLink(videoID: id) }
}

/// What the flat run says about a YouTube playlist: its title, cover and the videos that can
/// be downloaded, in playlist order.
struct PlaylistInfo: Equatable, Sendable {
    var id: String
    var title: String
    /// The largest of the playlist's thumbnails; a web image, never saved.
    var thumbnail: URL?
    /// Each video once, private and deleted ones left out.
    var entries: [PlaylistEntry]
    /// Private, deleted and missing entries.
    var unavailable: Int

    /// The folder in Downloads its videos go to: the title made safe for a folder name (no
    /// `/` or `:`, no leading dot, at most 120 UTF-8 bytes), then the playlist's id, so two
    /// playlists with one title never share a folder and the same playlist reuses its own.
    var folderName: String {
        var name = title.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        name = String(name.drop { $0 == "." || $0.isWhitespace })
        var cut = ""
        for character in name {
            guard cut.utf8.count + String(character).utf8.count <= 120 else { break }
            cut.append(character)
        }
        cut = cut.trimmingCharacters(in: .whitespaces)
        return cut.isEmpty ? "[\(id)]" : "\(cut) [\(id)]"
    }

    /// The titles YouTube's flat list gives a video that can no longer be watched.
    static let unavailableTitles: Set<String> = ["[Private video]", "[Deleted video]"]

    /// Reads `yt-dlp --flat-playlist -J`'s object (checked against yt-dlp 2026.11.23): nil for
    /// anything but a playlist.
    static func parse(_ text: String) -> PlaylistInfo? {
        guard let object = try? JSONSerialization.jsonObject(with: Data(text.utf8)),
              let playlist = object as? [String: Any],
              playlist["_type"] as? String == "playlist",
              let id = (playlist["id"] as? String).flatMap({ $0.isEmpty ? nil : $0 })
        else { return nil }
        var entries: [PlaylistEntry] = []
        var seen: Set<String> = []
        var unavailable = 0
        for raw in playlist["entries"] as? [Any] ?? [] {
            guard let entry = raw as? [String: Any],
                  let videoID = (entry["id"] as? String).flatMap({ $0.isEmpty ? nil : $0 })
            else {
                unavailable += 1
                continue
            }
            let title = (entry["title"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            if title.map(unavailableTitles.contains) == true || entry["availability"] as? String == "private" {
                unavailable += 1
                continue
            }
            guard seen.insert(videoID).inserted else { continue }
            entries.append(PlaylistEntry(id: videoID, title: title))
        }
        let title = (playlist["title"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? id
        return PlaylistInfo(id: id, title: title, thumbnail: largestThumbnail(playlist), entries: entries, unavailable: unavailable)
    }

    private static func largestThumbnail(_ playlist: [String: Any]) -> URL? {
        let thumbnails = (playlist["thumbnails"] as? [[String: Any]] ?? []).compactMap { thumbnail -> (URL, Int)? in
            guard let url = (thumbnail["url"] as? String).flatMap(URL.init(string:)), VideoLink.isWebLink(url) else {
                return nil
            }
            let width = (thumbnail["width"] as? NSNumber)?.intValue ?? 0
            let height = (thumbnail["height"] as? NSNumber)?.intValue ?? 0
            return (url, width * height)
        }
        // Equal areas (none given) keep the last, which yt-dlp lists as the preferred one.
        var best: (URL, Int)?
        for thumbnail in thumbnails where thumbnail.1 >= (best?.1 ?? 0) { best = thumbnail }
        return best?.0
    }
}

/// The flat run's answer.
enum PlaylistProbeResult: Equatable, Sendable {
    case ready(PlaylistInfo)
    /// No video left to download (all private or deleted, or none at all).
    case empty
    case failed(DownloadFailure)

    static let unreadable = "Could not read the playlist"
    static let tooSlow = "The playlist took too long to read"
}

/// A playlist card's flat run. A fake in tests.
@MainActor
protocol PlaylistProbing: AnyObject {
    /// `done` is called once on the main actor; never after `cancel`.
    func probe(_ link: URL, done: @escaping @MainActor (PlaylistProbeResult) -> Void)
    func cancel()
}

/// Runs yt-dlp's flat playlist run, at most `timeout`: a long playlist takes a while, and a
/// run stopped at the limit is a failure (a partial list is not used).
@MainActor
final class YtDlpPlaylistProber: PlaylistProbing {
    static let timeout: TimeInterval = 90

    private let runner: any ProcessRunning
    private let locate: () -> Result<DownloadTools, DownloadError>
    private let cookieBrowser: () -> String?
    private let after: (TimeInterval, @escaping @MainActor () -> Void) -> Void
    private var process: (any RunningProcess)?
    private var done: (@MainActor (PlaylistProbeResult) -> Void)?
    private var output: [String] = []
    private var errors: [String] = []
    private var browser: String?

    init(
        runner: any ProcessRunning = SystemProcessRunner(),
        locate: @escaping () -> Result<DownloadTools, DownloadError> = { ToolLocator.locate() },
        cookieBrowser: @escaping () -> String? = { CookieBrowser.system() },
        after: @escaping (TimeInterval, @escaping @MainActor () -> Void) -> Void = { delay, work in
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { MainActor.assumeIsolated { work() } }
        }
    ) {
        self.runner = runner
        self.locate = locate
        self.cookieBrowser = cookieBrowser
        self.after = after
    }

    func probe(_ link: URL, done: @escaping @MainActor (PlaylistProbeResult) -> Void) {
        guard self.done == nil, process == nil else { return }
        let tools: DownloadTools
        let arguments: [String]
        do {
            tools = try locate().get()
            browser = cookieBrowser()
            arguments = try YtDlpCommand.playlistArguments(link: link, jsRuntime: tools.deno, cookiesFrom: browser)
        } catch {
            done(.failed(DownloadFailure(error.message)))
            return
        }
        self.done = done
        output = []
        errors = []
        let main: @Sendable (@escaping @MainActor () -> Void) -> Void = { work in
            DispatchQueue.main.async { MainActor.assumeIsolated { work() } }
        }
        do {
            process = try runner.run(
                tools.ytDlp, arguments: arguments,
                environment: YtDlpCommand.environment(base: ProcessInfo.processInfo.environment, tools: tools),
                stdout: { [weak self] line in main { self?.output.append(line) } },
                stderr: { [weak self] line in
                    main {
                        guard let self else { return }
                        self.errors.append(line)
                        if self.errors.count > 50 { self.errors.removeFirst() }
                    }
                },
                exit: { [weak self] status in main { self?.exited(status) } }
            )
        } catch {
            process = nil
            finish(.failed(DownloadFailure("Could not start yt-dlp")))
            return
        }
        after(Self.timeout) { [weak self] in
            guard let self, self.done != nil else { return }
            self.process?.terminate()
            self.finish(.failed(DownloadFailure(PlaylistProbeResult.tooSlow)))
        }
    }

    func cancel() {
        done = nil
        process?.terminate()
        process = nil
    }

    private func exited(_ status: Int32) {
        guard done != nil else { return }
        guard status == 0 else {
            finish(.failed(YtDlpOutput.failure(from: errors, browser: browser)))
            return
        }
        guard let info = PlaylistInfo.parse(output.joined(separator: "\n")) else {
            finish(.failed(DownloadFailure(PlaylistProbeResult.unreadable)))
            return
        }
        finish(info.entries.isEmpty ? .empty : .ready(info))
    }

    private func finish(_ result: PlaylistProbeResult) {
        process = nil
        let done = self.done
        self.done = nil
        done?(result)
    }
}

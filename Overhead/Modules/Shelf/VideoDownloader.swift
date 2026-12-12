import Foundation
import os

/// What a download reports, in order: the video's info (when yt-dlp gets that far), progress
/// (nil while the size is unknown; the size is the total bytes of every part so far; then,
/// for a VP9 video, `converting` to MP4), then exactly one of finished, failed or cancelled.
enum DownloadEvent: Equatable, Sendable {
    case info(VideoInfo)
    case progress(Double?, size: Int64? = nil, converting: Bool = false)
    case finished(URL)
    /// One more file of a download that saves several (a multi-item Pinterest pin):
    /// it joins the shelf while the card runs on; the last file comes as `finished`.
    case saved(URL)
    case failed(DownloadFailure)
    case cancelled
}

enum DownloadError: Error, Equatable {
    case notAWebLink
    /// The one line saying what to install.
    case missingTools(String)

    var message: String {
        switch self {
        case .notAWebLink: "That is not a web link"
        case let .missingTools(line): line
        }
    }
}

/// Downloads one video from a web link at a time. A fake in tests.
@MainActor
protocol VideoDownloading: AnyObject {
    var isRunning: Bool { get }
    /// The install line when yt-dlp or ffmpeg is missing, else nil.
    var missingTools: String? { get }
    /// Refused while a download runs. `probe` is the metadata run's answer (the subtitle track
    /// and the heights). `onEvent` is called on the main actor.
    func start(_ link: URL, options: DownloadOptions, probe: VideoProbe, onEvent: @escaping @MainActor (DownloadEvent) -> Void)
    func cancel()
}

extension VideoDownloading {
    /// With the first-time options: the best mp4.
    func start(_ link: URL, onEvent: @escaping @MainActor (DownloadEvent) -> Void) {
        start(link, options: DownloadOptions(), probe: VideoProbe(), onEvent: onEvent)
    }
}

/// The metadata run a choosing card starts: its subtitle track and heights. A fake in tests.
@MainActor
protocol VideoProbing: AnyObject {
    /// `done` is called once on the main actor, with an empty answer when the run failed or
    /// timed out; never after `cancel`.
    func probe(_ link: URL, done: @escaping @MainActor (VideoProbe) -> Void)
    func cancel()
}

struct DownloadTools: Equatable, Sendable {
    var ytDlp: URL
    var ffmpeg: URL
    /// The JavaScript runtime yt-dlp needs for YouTube (Homebrew's yt-dlp depends on deno).
    /// Optional: other sites work without it.
    var deno: URL? = nil
}

/// Finds yt-dlp and ffmpeg: Overhead's own copies first (the installer's or the Shelf's tool
/// download put them in Application Support/Overhead/bin), then Homebrew's. A GUI app's PATH
/// includes neither, so the folders are searched directly. Never bundled in the app (their
/// ready-made builds are GPL).
enum ToolLocator {
    /// `<home>/Library/Application Support/Overhead/bin`. The app is not sandboxed, so
    /// `NSHomeDirectory()` is the real home.
    static func appBinFolder(home: String) -> String {
        (home as NSString).appendingPathComponent("Library/Application Support/Overhead/bin")
    }

    static let appBinFolder = appBinFolder(home: NSHomeDirectory())
    static let searchPaths = [appBinFolder, "/opt/homebrew/bin", "/usr/local/bin"]

    static func locate(
        in folders: [String] = searchPaths,
        isExecutable: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }
    ) -> Result<DownloadTools, DownloadError> {
        func find(_ name: String) -> URL? {
            folders.lazy.map { "\($0)/\(name)" }.first(where: isExecutable).map(URL.init(fileURLWithPath:))
        }
        let ytDlp = find("yt-dlp")
        let ffmpeg = find("ffmpeg")
        if let ytDlp, let ffmpeg { return .success(DownloadTools(ytDlp: ytDlp, ffmpeg: ffmpeg, deno: find("deno"))) }
        let missing = [ytDlp == nil ? "yt-dlp" : nil, ffmpeg == nil ? "ffmpeg" : nil].compactMap { $0 }
        return .failure(.missingTools(
            "Install \(missing.joined(separator: " and ")): brew install \(missing.joined(separator: " "))"
        ))
    }
}

/// yt-dlp's argument list. Always an array for `Process`, never a shell string; the link is
/// one argument after `--`, so it can never be read as an option.
enum YtDlpCommand {
    static func arguments(
        link: URL, folder: URL, ffmpeg: URL, jsRuntime: URL? = nil, cookiesFrom browser: String? = nil,
        options: DownloadOptions = DownloadOptions(), subtitleTrack: SubtitleTrack? = nil, formats: VideoFormats? = nil
    ) throws(DownloadError) -> [String] {
        try access(link: link, jsRuntime: jsRuntime, cookiesFrom: browser) + [
            "--newline",
            "--progress",
            "--progress-template",
            // The file name comes last (it may hold spaces): subtitle files are told apart by it.
            "download:OVH-PROGRESS %(progress.downloaded_bytes)s %(progress.total_bytes)s %(progress.total_bytes_estimate)s %(progress.fragment_index)s %(progress.fragment_count)s %(progress.filename)s",
            // Each postprocessor (merge, embed subtitles, remux, move): the finishing phase.
            "--progress-template", "postprocess:OVH-FINISHING %(progress.postprocessor)s",
            // After every postprocessor, audio extraction included: the final file.
            "--print", "after_move:OVH-FILE %(filepath)s",
            // Title and thumbnail for the card, once the page is read and before the bytes.
            "--print", "before_dl:OVH-INFO %(id)s\t%(thumbnail)s\t%(format_id)s\t%(filesize,filesize_approx)s\t%(title)s",
            "--no-simulate",
            "--no-playlist",
            "--color", "never",
        ] + options.ytDlpArguments(subtitleTrack: subtitleTrack, formats: formats) + [
            "--ffmpeg-location", ffmpeg.path,
            "-P", folder.path,
            "-o", "%(title).150B [%(id)s].%(ext)s",
            "--",
            link.absoluteString,
        ]
    }

    /// The quick metadata run a choosing card starts: the video's language, subtitle tracks and
    /// formats as one JSON line (`VideoProbe.parse`), nothing downloaded.
    static func probeArguments(
        link: URL, jsRuntime: URL? = nil, cookiesFrom browser: String? = nil
    ) throws(DownloadError) -> [String] {
        try access(link: link, jsRuntime: jsRuntime, cookiesFrom: browser) + [
            "--skip-download",
            "--no-playlist",
            "--color", "never",
            "--print", SubtitleTrack.probeTag + "%(.{language,subtitles,automatic_captions,formats})j",
            "--",
            link.absoluteString,
        ]
    }

    /// A transcript's metadata run: title, channel, link, language and subtitle tracks as one
    /// JSON line (`TranscriptSource.parse`), nothing downloaded.
    static func transcriptInfoArguments(
        link: URL, jsRuntime: URL? = nil, cookiesFrom browser: String? = nil
    ) throws(DownloadError) -> [String] {
        try access(link: link, jsRuntime: jsRuntime, cookiesFrom: browser) + [
            "--skip-download",
            "--no-playlist",
            "--color", "never",
            "--print", TranscriptSource.tag
                + "%(.{id,title,channel,uploader,webpage_url,thumbnail,language,subtitles,automatic_captions})j",
            "--",
            link.absoluteString,
        ]
    }

    /// A transcript's subtitle run: the one track, without the video, into `folder` (a work
    /// folder the transcript is read from). json3 and VTT are what `TranscriptMarkdown` reads.
    static func transcriptArguments(
        link: URL, folder: URL, track: SubtitleTrack, jsRuntime: URL? = nil, cookiesFrom browser: String? = nil
    ) throws(DownloadError) -> [String] {
        try access(link: link, jsRuntime: jsRuntime, cookiesFrom: browser) + [
            "--skip-download",
            "--no-playlist",
            "--color", "never",
            track.automatic ? "--write-auto-subs" : "--write-subs",
            "--sub-langs", track.code,
            "--sub-format", "json3/vtt/srt/best",
            "-P", folder.path,
            "-o", "transcript.%(ext)s",
            "--",
            link.absoluteString,
        ]
    }

    /// A transcript in one run, when the card's probe already chose the track
    /// (a transcript took as long as a video): the subtitle run also prints the details line
    /// (`TranscriptSource.parse`). `--print` alone would simulate and write no subtitles, so
    /// `--no-simulate` with `--skip-download` keeps the video out and the track in.
    static func transcriptOneRunArguments(
        link: URL, folder: URL, track: SubtitleTrack, jsRuntime: URL? = nil, cookiesFrom browser: String? = nil
    ) throws(DownloadError) -> [String] {
        var arguments = try transcriptArguments(
            link: link, folder: folder, track: track, jsRuntime: jsRuntime, cookiesFrom: browser
        )
        let end = arguments.lastIndex(of: "--") ?? arguments.endIndex
        arguments.insert(contentsOf: [
            "--no-simulate",
            "--print", TranscriptSource.tag
                + "%(.{id,title,channel,uploader,webpage_url,thumbnail,language,subtitles,automatic_captions})j",
        ], at: end)
        return arguments
    }

    /// The playlist's flat run: its title, cover and entries as one JSON object
    /// (`PlaylistInfo.parse`), no video read. Works for a playlist page and a watch link with
    /// `list=` alike, so `--no-playlist` must not be passed here.
    static func playlistArguments(
        link: URL, jsRuntime: URL? = nil, cookiesFrom browser: String? = nil
    ) throws(DownloadError) -> [String] {
        try access(link: link, jsRuntime: jsRuntime, cookiesFrom: browser) + [
            "--flat-playlist",
            "-J",
            "--color", "never",
            "--",
            link.absoluteString,
        ]
    }

    /// Checks the link; the JavaScript runtime and cookie options every run shares.
    private static func access(link: URL, jsRuntime: URL?, cookiesFrom browser: String?) throws(DownloadError) -> [String] {
        guard let scheme = link.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = link.host(), !host.isEmpty
        else { throw .notAWebLink }
        // Without this a GUI app's yt-dlp finds no runtime on PATH and YouTube extraction fails.
        let runtime = jsRuntime.map { ["--js-runtimes", "deno:\($0.path)"] } ?? []
        let cookies = browser.map { ["--cookies-from-browser", $0] } ?? []
        return runtime + cookies
    }

    /// The app's environment with the tools' folders first on PATH, then Overhead's own bin
    /// folder: an app started from the Dock or Finder has only the system folders there, so
    /// helpers yt-dlp looks up by name (ffprobe, a JavaScript runtime) would not be found.
    static func environment(base: [String: String], tools: DownloadTools) -> [String: String] {
        var folders: [String] = []
        for tool in [tools.ytDlp, tools.ffmpeg, tools.deno].compactMap({ $0 }) {
            let folder = tool.deletingLastPathComponent().path
            if !folders.contains(folder) { folders.append(folder) }
        }
        if !folders.contains(ToolLocator.appBinFolder) { folders.append(ToolLocator.appBinFolder) }
        let rest = (base["PATH"].flatMap { $0.isEmpty ? nil : $0 } ?? "/usr/bin:/bin:/usr/sbin:/sbin")
            .split(separator: ":").map(String.init).filter { !folders.contains($0) }
        var environment = base
        environment["PATH"] = (folders + rest).joined(separator: ":")
        return environment
    }
}

/// Reads yt-dlp's machine-readable lines (the templates in `YtDlpCommand`), checked against
/// yt-dlp 2026.11.23's real output.
enum YtDlpOutput: Equatable {
    /// Bytes of the current part; the total is the exact size, else yt-dlp's estimate.
    /// `estimated`: the total is yt-dlp's drifting estimate, not the exact size.
    case bytes(done: Double, total: Double?, fragments: Fragments? = nil, estimated: Bool = false)
    case file(URL)
    case info(VideoInfo)
    /// A postprocessor runs: merging, embedding subtitles, converting.
    case finishing

    /// Subtitle files yt-dlp downloads beside the media; their bytes are not the video's.
    static let subtitleExtensions: Set<String> = ["vtt", "srt", "ass", "ssa", "ttml", "srv1", "srv2", "srv3", "json3", "lrc"]

    static let keychainFailure = "Could not read browser cookies: allow access in the Keychain prompt"
    static let cookieFailure = "Could not read browser cookies: open the browser once, or quit it and retry"
    static let botCheckFailure = "YouTube asks to sign in (bot check); a VPN often causes this"

    private static let progressTag = "OVH-PROGRESS "
    private static let fileTag = "OVH-FILE "
    private static let infoTag = "OVH-INFO "
    private static let finishingTag = "OVH-FINISHING"
    /// yt-dlp's placeholder for a field the site did not give.
    private static let missing = "NA"

    static func parse(_ line: String) -> YtDlpOutput? {
        if line.hasPrefix(infoTag) {
            // id, thumbnail, format ("137+140": two parts), total size, title. The title comes
            // last, so a tab inside it stays part of it.
            let fields = line.dropFirst(infoTag.count).split(separator: "\t", maxSplits: 4, omittingEmptySubsequences: false)
                .map(String.init)
            func field(_ index: Int) -> String? {
                fields.indices.contains(index) && !fields[index].isEmpty && fields[index] != missing ? fields[index] : nil
            }
            guard let id = field(0) else { return nil }
            return .info(VideoInfo(
                id: id,
                title: field(4),
                thumbnail: field(1).flatMap(URL.init(string:)).flatMap { VideoLink.isWebLink($0) ? $0 : nil },
                parts: field(2).map { $0.split(separator: "+").count } ?? 1,
                size: field(3).flatMap(Double.init).flatMap { $0 > 0 ? Int64($0) : nil }
            ))
        }
        if line.hasPrefix(fileTag) {
            let path = String(line.dropFirst(fileTag.count))
            return path.isEmpty ? nil : .file(URL(fileURLWithPath: path))
        }
        if line.hasPrefix(finishingTag) { return .finishing }
        guard line.hasPrefix(progressTag) else { return nil }
        var fields = line.dropFirst(progressTag.count).split(separator: " ", maxSplits: 5).map(String.init)
        if fields.count == 6 {
            // A subtitle file's progress (".en-orig.vtt", maybe with ".part") is not reported.
            var name = URL(fileURLWithPath: fields.removeLast())
            if name.pathExtension == "part" { name.deletePathExtension() }
            if subtitleExtensions.contains(name.pathExtension.lowercased()) { return nil }
        }
        guard fields.count == 3 || fields.count == 5, let done = Double(fields[0]) else { return nil }
        let exact = Double(fields[1]).flatMap { $0 > 0 ? $0 : nil }
        let estimate = Double(fields[2]).flatMap { $0 > 0 ? $0 : nil }
        let total = exact ?? estimate
        var fragments: Fragments?
        if fields.count == 5, let index = Int(fields[3]), let count = Int(fields[4]), count > 0 {
            fragments = Fragments(index: index, count: count)
        }
        return .bytes(done: done, total: total, fragments: fragments, estimated: exact == nil && estimate != nil)
    }

    /// The card's failure: a short reason, the full text for the info view, and the fix when
    /// macOS blocks the browser's cookie database (no Full Disk Access: yt-dlp cannot find it,
    /// or reading it is "Operation not permitted").
    static func failure(from stderr: [String], browser: String?) -> DownloadFailure {
        let detail = stderr.isEmpty ? "yt-dlp gave no error text" : stderr.joined(separator: "\n")
        let blocked = stderr.contains { line in
            let lower = line.lowercased()
            return (lower.contains("could not find") && lower.contains("cookies database"))
                || (lower.contains("operation not permitted") && lower.contains("cookie"))
        }
        if blocked {
            return DownloadFailure(
                reason: "Overhead needs Full Disk Access to read \(CookieBrowser.displayName(of: browser)) cookies",
                detail: detail, fix: .fullDiskAccess
            )
        }
        let reason = errorMessage(from: stderr)
        if reason == loginFailure {
            return DownloadFailure(reason: signInFailure(site: site(in: stderr), browser: browser), detail: detail)
        }
        return DownloadFailure(reason: reason, detail: detail)
    }

    /// What a finished run proved about the permissions behind `--cookies-from-browser`, for
    /// the Permissions page: a blocked cookie database is Full Disk Access denied; a refused
    /// Keychain read is the browser's cookie key denied; a run that succeeded with cookies
    /// proves the key (Chromium browsers keep it in the Keychain) or Full Disk Access (Safari's
    /// cookies sit in its container). Without cookies, or for another failure, nothing.
    static func permissionOutcomes(status: Int32, stderr: [String], browser: String?) -> [(PermissionID, Bool)] {
        guard let browser else { return [] }
        if status != 0 {
            if failure(from: stderr, browser: browser).fix == .fullDiskAccess { return [(.fullDiskAccess, false)] }
            let keychain = stderr.contains { $0.hasPrefix("ERROR:") && $0.lowercased().contains("keychain") }
            return keychain ? [(.browserCookies, false)] : []
        }
        switch browser {
        case "safari": return [(.fullDiskAccess, true)]
        case "firefox": return []
        default: return [(.browserCookies, true)]
        }
    }

    /// A sign-in failure naming the site and the browser whose cookies yt-dlp reads: "Instagram
    /// wants you signed in: sign in to Instagram in Brave, then retry".
    static func signInFailure(site: String?, browser: String?) -> String {
        guard let site else { return loginFailure }
        guard let browser else {
            return "\(site) wants you signed in, but Overhead reads no browser's cookies, so your sign-in can't be used"
        }
        return "\(site) wants you signed in: sign in to \(site) in \(CookieBrowser.displayName(of: browser)), then retry"
    }

    /// The site from the last error's extractor tag: "Instagram" for "[Instagram]" or
    /// "[instagram:user]"; nil for yt-dlp's generic extractor or no tag.
    static func site(in stderr: [String]) -> String? {
        guard let line = stderr.last(where: { $0.hasPrefix("ERROR:") }),
              let open = line.firstIndex(of: "["), let close = line[open...].firstIndex(of: "]")
        else { return nil }
        let tag = line[line.index(after: open)..<close].split(separator: ":").first.map(String.init) ?? ""
        guard !tag.isEmpty, tag.lowercased() != "generic" else { return nil }
        return tag.prefix(1).uppercased() + tag.dropFirst()
    }

    /// The last "ERROR:" line as one short sentence: without the prefix, the extractor tag, the
    /// video id and the advice that follows the first sentence. YouTube's bot check says what
    /// to try instead.
    /// yt-dlp could not read a page it knows (it asks for a bug report): usually the site
    /// changed and a newer yt-dlp reads it again.
    static let extractorFailure = "yt-dlp can't read this page now; update it with: brew upgrade yt-dlp"
    static let privateFailure = "This post is private; it downloads only if your browser's account can see it"
    static let loginFailure = "The site wants you signed in: sign in in your browser, then retry"
    static let blockedFailure = "The site blocks this post for your network; a VPN's region often causes this"

    static func errorMessage(from stderr: [String]) -> String {
        guard var line = stderr.last(where: { $0.hasPrefix("ERROR:") }) else { return "The download failed" }
        let lower = line.lowercased()
        if lower.contains("keychain") { return keychainFailure }
        if lower.contains("cookie database") || lower.contains("cookies database") || lower.contains(".binarycookies") {
            return cookieFailure
        }
        if line.contains("confirm you\u{2019}re not a bot") || line.contains("confirm you're not a bot") {
            return botCheckFailure
        }
        if lower.contains("ip address is blocked") { return blockedFailure }
        if lower.contains("do not have permission to view") || lower.contains("only available for registered users who follow") {
            return privateFailure
        }
        // Before "please report this issue": yt-dlp's advice on an empty Instagram response
        // ends with it, but a signed-in visitor is what the post wants (a reel).
        if lower.contains("requiring login") || lower.contains("redirected to the login page")
            || lower.contains("restricted video") || lower.contains("you need to log in")
            || lower.contains("empty media response") || lower.contains("without being logged-in")
            || lower.contains("--cookies-from-browser or --cookies for the authentication") {
            return loginFailure
        }
        if lower.contains("please report this issue") { return extractorFailure }
        line = String(line.dropFirst("ERROR:".count)).trimmingCharacters(in: .whitespaces)
        if line.hasPrefix("["), let close = line.firstIndex(of: "]") {
            line = String(line[line.index(after: close)...]).trimmingCharacters(in: .whitespaces)
            // "<video id>: reason" - an id is one word with no spaces.
            if let colon = line.range(of: ": "), !line[..<colon.lowerBound].contains(" ") {
                line = String(line[colon.upperBound...])
            }
        }
        if let cause = line.range(of: " (caused by ") { line = String(line[..<cause.lowerBound]) }
        if let end = line.range(of: ". ") { line = String(line[..<end.lowerBound]) }
        if line.hasSuffix(".") { line.removeLast() }
        if line.isEmpty { return "The download failed" }
        return line.count > 120 ? String(line.prefix(119)) + "\u{2026}" : line
    }
}

/// A fragmented download's position (HLS, DASH): fragment `index` of `count`.
struct Fragments: Equatable, Sendable {
    var index: Int
    var count: Int
}

/// One fraction across every part of a download. For a video a site that serves video and
/// audio apart (YouTube) is downloaded in two parts, each counting from zero; a new part is
/// seen when the bytes go back. The info line says how many parts there are and, usually, the
/// whole size (yt-dlp's `filesize_approx` of the merged format), so the audio continues from
/// where the video ended. Without the whole size each part takes an equal share; without the
/// part count, the parts seen so far are summed. The value only ever rises and stops at
/// `ceiling` until yt-dlp reports the finished file, since merging still follows.
struct DownloadProgress: Equatable {
    static let ceiling = 0.99
    /// An estimate replaces the shown total only when it differs by more than this share:
    /// YouTube's DASH estimates drift a few percent as fragments arrive
    /// ("of 632 MB, then 624 MB").
    static let estimateTolerance = 0.1

    private var finished: Double = 0
    private var lastDone: Double = 0
    private var lastTotal: Double?
    private var shown: Double?
    private var part = 0
    private var parts: Int?
    private var expectedSize: Double?
    /// The whole size the card shows: fixed once known (the info line's size, else the first
    /// total); replaced only by an exact total or an estimate off by more than the tolerance.
    private var shownTotal: Double?
    private var lastEstimated = false
    private var lastFragment: Int?
    /// The size is shown only once trustworthy: known up front, an exact total, or a fragment
    /// estimate after `settleFragments` (or 3%) fragments ("the 'of x' number changes
    /// every time at the beginning").
    private var settled = false
    static let settleFragments = 5

    /// A new part restarts its count: the fragment index goes back, or, without fragments,
    /// the bytes fall below half. A small step back is a retried fragment taking its partial
    /// bytes back (yt-dlp's fragment downloader), not a new part ("99%" with
    /// 38% on disk).
    private func startsNewPart(done: Double, fragments: Fragments?) -> Bool {
        guard done < lastDone else { return false }
        if let index = fragments?.index, let lastFragment { return index < lastFragment }
        return done < lastDone / 2
    }

    /// The whole size in bytes as the card shows it; nil until known.
    var size: Int64? {
        guard settled else { return nil }
        return shownTotal.map { Int64(max($0, finished + lastDone)) }
    }

    /// From the info line, before the first byte.
    mutating func expect(parts: Int?, size: Double?) {
        self.parts = parts.flatMap { $0 > 0 ? $0 : nil }
        expectedSize = size.flatMap { $0 > 0 ? $0 : nil }
        if let expectedSize { shownTotal = expectedSize; settled = true }
    }

    /// `estimated`: the total is yt-dlp's `total_bytes_estimate`, not the exact `total_bytes`.
    mutating func update(done: Double, total rawTotal: Double?, fragments: Fragments? = nil, estimated: Bool = false) -> Double? {
        // yt-dlp's fragment estimate starts as the bytes so far (1024 of 1024): an estimate no
        // larger than what arrived says nothing (a trace: it read as 100% and, never
        // going back, held the card at 99%).
        let total = estimated && (rawTotal ?? 0) <= done ? nil : rawTotal
        if startsNewPart(done: done, fragments: fragments) {
            // An estimated total may be far from what came; the bytes are what the part held.
            finished += lastEstimated ? lastDone : (lastTotal ?? lastDone)
            part += 1
        }
        lastDone = done
        lastTotal = total
        lastEstimated = estimated
        lastFragment = fragments?.index
        let wasSettled = settled
        if !settled {
            if total != nil, !estimated || fragments == nil { settled = true }
            if let fragments, fragments.index >= min(Self.settleFragments, max(1, fragments.count * 3 / 100)) {
                settled = true
            }
        }
        if let total {
            let whole = expectedSize.map { max($0, finished + total) } ?? finished + total
            if let current = shownTotal, current > 0, wasSettled {
                if !estimated || abs(whole - current) / current > Self.estimateTolerance { shownTotal = whole }
            } else {
                // Not shown yet: follow the newest estimate until it settles.
                shownTotal = whole
            }
        }
        // A fragmented download with only an estimate counts fragments: the estimate swings
        // while the fragment index only climbs.
        let byFragments = fragments.map { Double($0.index) / Double($0.count) }
        let partFraction: Double? = (estimated ? byFragments : nil) ?? total.map { done / $0 } ?? byFragments

        let value: Double?
        if expectedSize != nil, let shownTotal {
            value = (finished + done) / shownTotal
        } else if let parts, let partFraction {
            value = (Double(min(part, parts - 1)) + min(partFraction, 1)) / Double(parts)
        } else if total != nil, let shownTotal {
            value = (finished + done) / shownTotal
        } else {
            value = partFraction
        }
        guard let value else { return shown }
        shown = max(shown ?? 0, min(value, Self.ceiling))
        return shown
    }
}

// MARK: - Processes

/// A started process that can be stopped.
protocol RunningProcess: Sendable {
    func terminate()
}

/// Runs an executable with an argument array, line by line. `exit` comes after every output
/// line has been delivered. Callbacks arrive on background queues.
protocol ProcessRunning: Sendable {
    func run(
        _ executable: URL,
        arguments: [String],
        environment: [String: String],
        stdout: @escaping @Sendable (String) -> Void,
        stderr: @escaping @Sendable (String) -> Void,
        exit: @escaping @Sendable (Int32) -> Void
    ) throws -> any RunningProcess
}

/// `Process` with two pipes. No shell is involved.
struct SystemProcessRunner: ProcessRunning {
    func run(
        _ executable: URL,
        arguments: [String],
        environment: [String: String],
        stdout: @escaping @Sendable (String) -> Void,
        stderr: @escaping @Sendable (String) -> Void,
        exit: @escaping @Sendable (Int32) -> Void
    ) throws -> any RunningProcess {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        let out = Pipe()
        let err = Pipe()
        process.standardOutput = out
        process.standardError = err

        // `exit` waits for the pipes' end of file. A stopped tool's child (yt-dlp's ffmpeg) may
        // hold them open, so a stopped run waits at most `drain`; one that ended on its own
        // waits up to `safety`, so a late last line on a busy Mac is not lost.
        let pipes = DispatchGroup()
        pipes.enter()
        pipes.enter()
        Self.readLines(from: out, into: stdout) { pipes.leave() }
        Self.readLines(from: err, into: stderr) { pipes.leave() }
        let handle = Handle(process: process)
        process.terminationHandler = { _ in
            DispatchQueue.global().async {
                _ = pipes.wait(timeout: .now() + (handle.wasStopped ? Self.drain : Self.safety))
                out.fileHandleForReading.readabilityHandler = nil
                err.fileHandleForReading.readabilityHandler = nil
                exit(handle.status)
            }
        }
        do {
            try process.run()
        } catch {
            out.fileHandleForReading.readabilityHandler = nil
            err.fileHandleForReading.readabilityHandler = nil
            throw error
        }
        return handle
    }

    /// How long after a stopped tool ended its pipes may still be read.
    static let drain: DispatchTimeInterval = .seconds(1)
    /// The same for a tool that ended on its own: only a guard against a child left behind.
    static let safety: DispatchTimeInterval = .seconds(30)
    /// How long a stopped tool has to clean up before it is killed.
    static let grace: DispatchTimeInterval = .seconds(3)

    private final class Handle: RunningProcess, @unchecked Sendable {
        let process: Process
        init(process: Process) { self.process = process }
        var status: Int32 { process.terminationStatus }
        private let lock = NSLock()
        private var stopped = false
        var wasStopped: Bool { lock.withLock { stopped } }

        /// SIGINT, which yt-dlp handles by stopping its ffmpeg child (it has no SIGTERM
        /// handler); SIGKILL if it is still running after the grace period.
        func terminate() {
            guard process.isRunning else { return }
            lock.withLock { stopped = true }
            process.interrupt()
            let process = process
            let pid = process.processIdentifier
            DispatchQueue.global().asyncAfter(deadline: .now() + SystemProcessRunner.grace) {
                if process.isRunning { kill(pid, SIGKILL) }
            }
        }
    }

    /// Splits a pipe's bytes into lines; calls `done` once at end of file.
    private static func readLines(
        from pipe: Pipe,
        into deliver: @escaping @Sendable (String) -> Void,
        done: @escaping @Sendable () -> Void
    ) {
        let buffer = LineBuffer()
        pipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
                buffer.finish().forEach(deliver)
                done()
            } else {
                buffer.append(data).forEach(deliver)
            }
        }
    }
}

/// Bytes in, complete lines out. yt-dlp may also end progress lines with a carriage return.
final class LineBuffer: @unchecked Sendable {
    private var pending = Data()
    private let lock = NSLock()

    func append(_ data: Data) -> [String] {
        lock.withLock {
            pending.append(data)
            var lines: [String] = []
            while let end = pending.firstIndex(where: { $0 == 0x0A || $0 == 0x0D }) {
                let line = pending[pending.startIndex..<end]
                pending.removeSubrange(pending.startIndex...end)
                if !line.isEmpty { lines.append(String(decoding: line, as: UTF8.self)) }
            }
            return lines
        }
    }

    func finish() -> [String] {
        lock.withLock {
            defer { pending = Data() }
            return pending.isEmpty ? [] : [String(decoding: pending, as: UTF8.self)]
        }
    }
}

// MARK: - The downloader

/// Runs yt-dlp (Overhead's own copy or Homebrew's) into `folder` (Downloads in the app).
@MainActor
final class YtDlpDownloader: VideoDownloading {
    private let runner: any ProcessRunning
    private let folder: URL
    private let locate: () -> Result<DownloadTools, DownloadError>
    private var process: (any RunningProcess)?
    private var job = 0
    private var isCancelled = false
    private var file: URL?
    /// Files the run finished before `file`, each with the codec yt-dlp printed for it: a post
    /// with several videos is a playlist to yt-dlp even with --no-playlist (an X post), and
    /// each is kept.
    private var earlierFiles: [(url: URL, codec: String?)] = []
    private var errors: [String] = []
    private var progress = DownloadProgress()
    private let log: (String) -> Void
    private let cookieBrowser: () -> String?
    /// The browser the running download reads cookies from, named in a Full Disk Access failure.
    private var browser: String?
    /// Hears what a run proved about Full Disk Access and the browser's cookie key.
    private let onPermission: (PermissionID, Bool) -> Void
    /// Postprocessing was reported; each further postprocessor changes nothing on the card.
    private var finishing = false
    private var traced: Double = 0
    private var traceLines = 0
    /// A Transcript card's runs, which never touch the video.
    private var transcriber: YtDlpTranscriber?
    /// The video codec yt-dlp printed for the item; VP9 is converted to MP4 after the run.
    private var downloadedCodec: String?
    /// The codec printed for `file`.
    private var fileCodec: String?
    private let converter: MP4Converter
    /// The MP4 conversion after the download; the downloader is running while it lasts.
    private var conversion: Task<Void, Never>?
    private var shownConversion: Double = -1
    /// The running video's private folder (`MP4Conversion.jobPrefix`): yt-dlp's files and the
    /// conversion's live only here and it is removed on every ending.
    private var jobFolder: URL?

    /// `log` receives yt-dlp's full error text when a download fails; the app writes it to the
    /// unified log (Console, subsystem "Overhead", category "Shelf").
    init(
        runner: any ProcessRunning = SystemProcessRunner(),
        folder: URL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0],
        locate: @escaping () -> Result<DownloadTools, DownloadError> = { ToolLocator.locate() },
        cookieBrowser: @escaping () -> String? = { CookieBrowser.system() },
        log: @escaping (String) -> Void = YtDlpDownloader.systemLog,
        converter: MP4Converter? = nil,
        onPermission: @escaping (PermissionID, Bool) -> Void = { PermissionLog.shared.record($0, allowed: $1) }
    ) {
        self.onPermission = onPermission
        self.converter = converter ?? MP4Converter(runner: runner)
        self.runner = runner
        self.folder = folder
        self.locate = locate
        self.log = log
        self.cookieBrowser = cookieBrowser
    }

    private nonisolated static let logger = Logger(subsystem: "Overhead", category: "Shelf")

    /// The text is yt-dlp's own output about a link the user pasted, on their Mac only: public, so
    /// Console shows it instead of "<private>".
    nonisolated static func systemLog(_ text: String) {
        logger.error("\(text, privacy: .public)")
    }

    var isRunning: Bool { process != nil || conversion != nil || transcriber?.isRunning == true }

    var missingTools: String? {
        if case let .failure(error) = locate() { return error.message }
        return nil
    }

    func start(_ link: URL, options: DownloadOptions, probe: VideoProbe, onEvent: @escaping @MainActor (DownloadEvent) -> Void) {
        guard !isRunning else { return }
        if options.kind == .transcript {
            let transcriber = YtDlpTranscriber(
                runner: runner, folder: folder, locate: locate, cookieBrowser: cookieBrowser, log: log
            )
            self.transcriber = transcriber
            transcriber.start(link, options: options, probe: probe, onEvent: onEvent)
            return
        }
        let arguments: [String]
        let tools: DownloadTools
        var cookieBrowser: String?
        let track = options.kind == .video && options.subtitles ? probe.subtitleTrack : nil
        // A video is downloaded into its own hidden folder beside the destination and only its
        // finished MP4 is published (`MP4Converter`); an audio track goes straight in.
        let jobFolder = options.kind == .video
            ? folder.appendingPathComponent(MP4Conversion.jobPrefix + UUID().uuidString, isDirectory: true) : nil
        do {
            tools = try locate().get()
            cookieBrowser = self.cookieBrowser()
            arguments = try YtDlpCommand.arguments(
                link: link, folder: jobFolder ?? folder, ffmpeg: tools.ffmpeg, jsRuntime: tools.deno,
                cookiesFrom: cookieBrowser, options: options, subtitleTrack: track, formats: probe.formats
            )
        } catch {
            onEvent(.failed(DownloadFailure(error.message)))
            return
        }
        if let jobFolder {
            do {
                try FileManager.default.createDirectory(at: jobFolder, withIntermediateDirectories: true)
            } catch {
                onEvent(.failed(DownloadFailure("Couldn't write to \(folder.lastPathComponent)")))
                return
            }
        }
        self.jobFolder = jobFolder
        if let jobFolder { DownloadJobFolders.register(jobFolder) }
        if options.kind == .video, options.subtitles, track == nil {
            log("Downloading without subtitles: the video's original language was not found")
        }

        browser = cookieBrowser
        job += 1
        let current = job
        isCancelled = false
        file = nil
        earlierFiles = []
        errors = []
        progress = DownloadProgress()
        traced = 0
        traceLines = 0
        finishing = false
        downloadedCodec = nil
        fileCodec = nil
        launch(tools: tools, arguments: arguments, job: current, onEvent: onEvent)
    }

    /// Runs the yt-dlp process for `job`.
    private func launch(
        tools: DownloadTools, arguments: [String], job current: Int,
        onEvent: @escaping @MainActor (DownloadEvent) -> Void
    ) {
        // Hop to the main queue in order: a serial queue keeps the lines and the exit in sequence.
        let main: @Sendable (@escaping @MainActor () -> Void) -> Void = { work in
            DispatchQueue.main.async { MainActor.assumeIsolated { work() } }
        }
        do {
            process = try runner.run(
                tools.ytDlp,
                arguments: arguments,
                environment: YtDlpCommand.environment(base: ProcessInfo.processInfo.environment, tools: tools),
                stdout: { [weak self] line in
                    main { self?.stdout(line, job: current, onEvent: onEvent) }
                },
                stderr: { [weak self] line in
                    main { self?.stderr(line, job: current) }
                },
                exit: { [weak self] status in
                    main { self?.exited(status, job: current, onEvent: onEvent) }
                }
            )
        } catch {
            process = nil
            removeJobFolder()
            log("Could not start yt-dlp: \(error)")
            onEvent(.failed(DownloadFailure("Could not start yt-dlp")))
        }
    }

    func cancel() {
        transcriber?.cancel()
        if let conversion {
            isCancelled = true
            conversion.cancel()
            return
        }
        guard let process else { return }
        isCancelled = true
        process.terminate()
    }

    private func stdout(_ line: String, job: Int, onEvent: @MainActor (DownloadEvent) -> Void) {
        guard job == self.job, !isCancelled else { return }
        if line.hasPrefix(MP4Conversion.codecTag) {
            downloadedCodec = String(line.dropFirst(MP4Conversion.codecTag.count))
            return
        }
        switch YtDlpOutput.parse(line) {
        case let .bytes(done, total, fragments, estimated):
            finishing = false
            let before = traced
            let fraction = progress.update(done: done, total: total, fragments: fragments, estimated: estimated)
            // Trace (cards stuck at "99%" at 23-48% on disk): the raw line and what the
            // card made of it, for the first lines and whenever the shown fraction moves 5%.
            traceLines += 1
            if traceLines <= 8 || abs((fraction ?? 0) - before) >= 0.05 {
                traced = fraction ?? before
                Self.logger.info("progress \(line, privacy: .public) -> \(fraction.map { String(format: "%.3f", $0) } ?? "nil", privacy: .public) of \(self.progress.size ?? -1)")
            }
            onEvent(.progress(fraction, size: progress.size))
        case let .file(url):
            if let file, file != url, !earlierFiles.contains(where: { $0.url == file }) {
                earlierFiles.append((file, fileCodec))
            }
            file = url
            fileCodec = downloadedCodec
        case .finishing:
            guard !finishing else { return }
            finishing = true
            onEvent(.progress(nil, size: progress.size))
        case let .info(info):
            Self.logger.info("info parts \(info.parts) size \(info.size ?? -1) line \(line.prefix(120), privacy: .public)")
            // yt-dlp prints the info line once per item: a link yielding several files in one
            // run starts each item's bar from zero instead of holding the last one's ceiling.
            progress = DownloadProgress()
            finishing = false
            progress.expect(parts: info.parts, size: info.size.map(Double.init))
            onEvent(.info(info))
        case nil: break
        }
    }

    private func stderr(_ line: String, job: Int) {
        guard job == self.job else { return }
        errors.append(line)
        if errors.count > 50 { errors.removeFirst() }
    }

    private func exited(_ status: Int32, job: Int, onEvent: @escaping @MainActor (DownloadEvent) -> Void) {
        guard job == self.job, process != nil else { return }
        process = nil
        if !isCancelled {
            for (permission, allowed) in YtDlpOutput.permissionOutcomes(status: status, stderr: errors, browser: browser) {
                onPermission(permission, allowed)
            }
        }
        if isCancelled {
            removeJobFolder()
            onEvent(.cancelled)
        } else if status != 0 {
            removeJobFolder()
            log("Video download failed (yt-dlp exit \(status)):\n" + errors.joined(separator: "\n"))
            onEvent(.failed(YtDlpOutput.failure(from: errors, browser: browser)))
        } else if let file, let jobFolder, file.path.hasPrefix(jobFolder.path + "/"), !earlierFiles.isEmpty {
            let all = earlierFiles.filter { $0.url.path.hasPrefix(jobFolder.path + "/") } + [(file, fileCodec)]
            earlierFiles = []
            publishSeveral(all, from: jobFolder, job: job, onEvent: onEvent)
        } else if let file, let jobFolder, file.path.hasPrefix(jobFolder.path + "/") {
            publishVideo(file, from: jobFolder, job: job, onEvent: onEvent)
        } else if let file {
            removeJobFolder()
            onEvent(.finished(file))
        } else {
            removeJobFolder()
            onEvent(.failed(DownloadFailure("yt-dlp finished without a file")))
        }
    }

    private func removeJobFolder() {
        if let jobFolder {
            try? FileManager.default.removeItem(at: jobFolder)
            DownloadJobFolders.unregister(jobFolder)
        }
        jobFolder = nil
    }

    // MARK: Publishing the video, converted to MP4 when it is not one

    /// An H.264 or AV1 MP4 (by the codec yt-dlp printed) is published as it is; anything else
    /// goes through `MP4Converter` as a second phase on the card. Only the published MP4 ever
    /// reaches the destination; the job folder goes whatever the outcome.
    /// Several videos from one run (a post with several): each is made an MP4 by the same
    /// rules as one, inside the job folder, and all are published together at the end, so a
    /// cancel or a failure before then leaves nothing in the destination. The card shows the
    /// last.
    private func publishSeveral(
        _ files: [(url: URL, codec: String?)], from jobFolder: URL, job current: Int,
        onEvent: @escaping @MainActor (DownloadEvent) -> Void
    ) {
        let staging = jobFolder.appendingPathComponent("ready", isDirectory: true)
        let needsConversion = files.contains { !MP4Conversion.isReady(codec: $0.codec, container: $0.url.pathExtension) }
        guard needsConversion else {
            publishStaged(files.map(\.url), job: current, onEvent: onEvent)
            return
        }
        shownConversion = -1
        onEvent(.progress(nil, size: nil, converting: true))
        let converter = converter
        let main: @Sendable (@escaping @MainActor () -> Void) -> Void = { work in
            DispatchQueue.main.async { MainActor.assumeIsolated { work() } }
        }
        // One bar for every conversion: each reports its own 0...1.
        let total = Double(files.filter { !MP4Conversion.isReady(codec: $0.codec, container: $0.url.pathExtension) }.count)
        conversion = Task { [weak self] in
            var ready: [URL] = []
            var done = 0.0
            do {
                try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
                for file in files {
                    try Task.checkCancellation()
                    if MP4Conversion.isReady(codec: file.codec, container: file.url.pathExtension) {
                        ready.append(file.url)
                    } else {
                        let before = done
                        ready.append(try await converter.makeMP4(file.url, job: jobFolder, into: staging) { fraction in
                            main { self?.converted((before + fraction) / total, job: current, onEvent: onEvent) }
                        })
                        done += 1
                    }
                }
            } catch {
                self?.conversionEnded(.failure(error), job: current, onEvent: onEvent)
                return
            }
            self?.severalConverted(ready, job: current, onEvent: onEvent)
        }
    }

    private func severalConverted(_ ready: [URL], job: Int, onEvent: @escaping @MainActor (DownloadEvent) -> Void) {
        guard job == self.job, conversion != nil else { return }
        conversion = nil
        guard !isCancelled else {
            removeJobFolder()
            onEvent(.cancelled)
            return
        }
        publishStaged(ready, job: job, onEvent: onEvent)
    }

    /// Moves every made MP4 into the destination, then removes the job folder. One that cannot
    /// be saved fails the card, naming how many were saved.
    private func publishStaged(_ files: [URL], job: Int, onEvent: @MainActor (DownloadEvent) -> Void) {
        var published: [URL] = []
        for file in files {
            do {
                published.append(try MP4Converter.publish(file, into: folder))
            } catch {
                log("Publishing \(file.lastPathComponent) failed: \(error)")
            }
        }
        removeJobFolder()
        if published.count == files.count, let last = published.last {
            onEvent(.finished(last))
        } else {
            onEvent(.failed(DownloadFailure(
                "Saved \(published.count) of \(files.count) videos in \(folder.lastPathComponent)"
            )))
        }
    }

    private func publishVideo(_ file: URL, from jobFolder: URL, job current: Int, onEvent: @escaping @MainActor (DownloadEvent) -> Void) {
        if MP4Conversion.isReady(codec: downloadedCodec, container: file.pathExtension) {
            let published = Result(catching: { try MP4Converter.publish(file, into: folder) })
            removeJobFolder()
            switch published {
            case let .success(url): onEvent(.finished(url))
            case let .failure(error):
                log("Publishing the download failed: \(error)")
                onEvent(.failed(DownloadFailure("Couldn't save the video in \(folder.lastPathComponent)")))
            }
            return
        }
        shownConversion = -1
        onEvent(.progress(nil, size: nil, converting: true))
        let converter = converter
        let destination = folder
        let main: @Sendable (@escaping @MainActor () -> Void) -> Void = { work in
            DispatchQueue.main.async { MainActor.assumeIsolated { work() } }
        }
        conversion = Task { [weak self] in
            let result: Result<URL, any Error>
            do {
                result = .success(try await converter.makeMP4(file, job: jobFolder, into: destination) { fraction in
                    main { self?.converted(fraction, job: current, onEvent: onEvent) }
                })
            } catch {
                result = .failure(error)
            }
            self?.conversionEnded(result, job: current, onEvent: onEvent)
        }
    }

    /// A fraction of the conversion, shown when it moved a whole percent.
    private func converted(_ fraction: Double, job: Int, onEvent: @MainActor (DownloadEvent) -> Void) {
        guard job == self.job, conversion != nil, !isCancelled, fraction - shownConversion >= 0.01 else { return }
        shownConversion = fraction
        onEvent(.progress(fraction, size: nil, converting: true))
    }

    private func conversionEnded(_ result: Result<URL, any Error>, job: Int, onEvent: @MainActor (DownloadEvent) -> Void) {
        guard job == self.job, conversion != nil else { return }
        conversion = nil
        removeJobFolder()
        switch result {
        case let .success(mp4):
            // Published: the commit point, even if a cancel came after it.
            onEvent(.finished(mp4))
        case _ where isCancelled:
            onEvent(.cancelled)
        case let .failure(error):
            let failure = (error as? ConversionError).map {
                $0.reason == MP4Conversion.missingTools ? DownloadFailure($0.reason)
                    : DownloadFailure(reason: MP4Conversion.failureReason, detail: $0.reason)
            } ?? DownloadFailure(reason: MP4Conversion.failureReason, detail: "\(error)")
            log("Converting the download to MP4 failed:\n" + failure.detail)
            onEvent(.failed(failure))
        }
    }
}

// MARK: - The metadata run

/// Runs yt-dlp's metadata run for a choosing card, at most `timeout`: on a slow answer it is
/// stopped and answers nothing found (the check waited over a minute).
@MainActor
final class YtDlpProber: VideoProbing {
    static let timeout: TimeInterval = 15

    private let runner: any ProcessRunning
    private let locate: () -> Result<DownloadTools, DownloadError>
    private let cookieBrowser: () -> String?
    private let after: (TimeInterval, @escaping @MainActor () -> Void) -> Void
    private var process: (any RunningProcess)?
    private var done: (@MainActor (VideoProbe) -> Void)?
    private var answer = VideoProbe()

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

    func probe(_ link: URL, done: @escaping @MainActor (VideoProbe) -> Void) {
        guard self.done == nil, process == nil else { return }
        guard let tools = try? locate().get(),
              let arguments = try? YtDlpCommand.probeArguments(link: link, jsRuntime: tools.deno, cookiesFrom: cookieBrowser())
        else {
            done(VideoProbe())
            return
        }
        self.done = done
        let main: @Sendable (@escaping @MainActor () -> Void) -> Void = { work in
            DispatchQueue.main.async { MainActor.assumeIsolated { work() } }
        }
        do {
            process = try runner.run(
                tools.ytDlp, arguments: arguments,
                environment: YtDlpCommand.environment(base: ProcessInfo.processInfo.environment, tools: tools),
                stdout: { [weak self] line in
                    main {
                        guard let self, line.hasPrefix(SubtitleTrack.probeTag) else { return }
                        self.answer = VideoProbe.parse(line)
                    }
                },
                stderr: { _ in },
                exit: { [weak self] status in
                    main { self?.finish(status == 0 ? self?.answer ?? VideoProbe() : VideoProbe()) }
                }
            )
        } catch {
            process = nil
            finish(VideoProbe())
            return
        }
        after(Self.timeout) { [weak self] in
            guard let self, self.done != nil else { return }
            self.process?.terminate()
            self.finish(VideoProbe())
        }
    }

    func cancel() {
        done = nil
        process?.terminate()
        process = nil
    }

    private func finish(_ probe: VideoProbe) {
        process = nil
        let done = self.done
        self.done = nil
        done?(probe)
    }
}

// MARK: - Converting a VP9 download to MP4

/// What ffprobe says about a downloaded file.
struct MediaSource: Equatable, Sendable {
    var duration: Double?
    /// The whole file's bit rate, bits per second.
    var bitRate: Int?
    var videoCodec: String?
    var width: Int?
    var height: Int?
    var frameRate: Double?
    var audioCodec: String?
    var audioBitRate: Int?

    /// Reads `MP4Conversion.probeArguments`' JSON; nil when it is not ffprobe's JSON.
    static func parse(ffprobeJSON text: String) -> MediaSource? {
        guard let object = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else { return nil }
        let streams = object["streams"] as? [[String: Any]] ?? []
        let format = object["format"] as? [String: Any] ?? [:]
        func number(_ value: Any?) -> Double? {
            (value as? NSNumber)?.doubleValue ?? (value as? String).flatMap(Double.init)
        }
        let video = streams.first { $0["codec_type"] as? String == "video" }
        let audio = streams.first { $0["codec_type"] as? String == "audio" }
        let rate: Double? = (video?["avg_frame_rate"] as? String).flatMap { text in
            let parts = text.split(separator: "/").compactMap { Double($0) }
            guard parts.count == 2, parts[1] > 0, parts[0] > 0 else { return nil }
            return parts[0] / parts[1]
        }
        return MediaSource(
            duration: number(format["duration"]),
            bitRate: number(format["bit_rate"]).map { Int($0) },
            videoCodec: video?["codec_name"] as? String,
            width: number(video?["width"]).map { Int($0) },
            height: number(video?["height"]).map { Int($0) },
            frameRate: rate,
            audioCodec: audio?["codec_name"] as? String,
            audioBitRate: number(audio?["bit_rate"]).map { Int($0) }
        )
    }
}

/// What turns a download into an MP4 QuickTime plays.
enum MP4Plan: Equatable, Sendable {
    /// Already one: published as it is.
    case asIs
    /// An MP4-safe video (H.264, HEVC, AV1) in another container, or with audio QuickTime
    /// lacks: the video copied, HEVC tagged `hvc1`.
    case remux
    /// Anything else (VP9, VP8, ...): re-encoded to H.264.
    case transcode
}

/// QuickTime and AVFoundation cannot decode VP9, even inside an MP4 (tested), so a
/// VP9 download is re-encoded to H.264 with the Mac's hardware encoder: same size, same frames,
/// a bit rate near the source's, AAC audio (copied when it already is).
enum MP4Conversion {
    /// yt-dlp prints the downloaded video codec on this line (`DownloadOptions.ytDlpArguments`).
    static let codecTag = "OVH-VCODEC "
    /// A video's private download folder in the destination: `.overhead-download-<uuid>`.
    static let jobPrefix = ".overhead-download-"
    static let failureReason = "Couldn't convert the video to MP4; nothing was kept"
    static let missingTools = "Converting this video to MP4 needs ffmpeg: brew install ffmpeg"
    /// H.264 needs more bits than VP9 for the same picture.
    static let bitRateFactor = 1.25
    /// Without a known bit rate: bits per pixel per frame.
    static let bitsPerPixel = 0.1
    static let assumedAudioBitRate = 128_000

    /// ffprobe's names of the video codecs an MP4 carries and QuickTime plays.
    static let safeVideo: Set<String> = ["h264", "hevc", "av1"]
    /// ffprobe's names of the audio codecs QuickTime plays in an MP4.
    static let safeAudio: Set<String> = ["aac", "mp3", "alac", "ac3", "eac3"]

    /// Published without a look inside: an MP4 whose codec yt-dlp named H.264 or AV1. An
    /// unknown codec ("NA") or anything else is read by ffprobe first.
    static func isReady(codec: String?, container: String) -> Bool {
        guard container.lowercased() == "mp4", let codec = codec?.lowercased() else { return false }
        return ["avc1", "h264", "av01"].contains { codec.hasPrefix($0) }
    }

    /// From what ffprobe found in the file and its extension.
    static func plan(_ source: MediaSource, container: String) -> MP4Plan {
        guard let video = source.videoCodec?.lowercased(), safeVideo.contains(video) else { return .transcode }
        let audioSafe = source.audioCodec.map { safeAudio.contains($0.lowercased()) } ?? true
        let mp4 = ["mp4", "m4v"].contains(container.lowercased())
        return mp4 && audioSafe && video != "hevc" ? .asIs : .remux
    }

    static func probeArguments(_ input: URL) -> [String] {
        ["-v", "error", "-show_entries",
         "format=duration,bit_rate:stream=codec_type,codec_name,bit_rate,width,height,avg_frame_rate",
         "-of", "json", input.path]
    }

    /// The video bit rate to ask for, bits per second.
    static func videoBitRate(_ source: MediaSource) -> Int {
        if let whole = source.bitRate, whole > 0 {
            let video = whole - (source.audioCodec == nil ? 0 : source.audioBitRate ?? assumedAudioBitRate)
            if video > 0 { return Int(Double(video) * bitRateFactor) }
        }
        let pixels = Double((source.width ?? 1920) * (source.height ?? 1080))
        return Int(pixels * (source.frameRate ?? 30) * bitsPerPixel)
    }

    /// ffmpeg's argument list: always an array, never a shell string. The first video, the
    /// first audio and any subtitles (as MP4 text); no scaling and no forced rate, so the size
    /// and frames stay; `-allow_sw` lets a busy hardware encoder fall back to software.
    static func arguments(input: URL, output: URL, source: MediaSource, plan: MP4Plan = .transcode) -> [String] {
        let audio = source.audioCodec.map { safeAudio.contains($0.lowercased()) } ?? true
            ? ["-c:a", "copy"] : ["-c:a", "aac", "-b:a", "192k"]
        let video: [String] = switch plan {
        case .remux:
            ["-c:v", "copy"] + (source.videoCodec?.lowercased() == "hevc" ? ["-tag:v", "hvc1"] : [])
        case .asIs, .transcode:
            ["-c:v", "h264_videotoolbox", "-profile:v", "high", "-b:v", String(videoBitRate(source)), "-allow_sw", "1",
             "-pix_fmt", "yuv420p", "-fps_mode", "passthrough"]
        }
        return ["-nostdin", "-hide_banner", "-i", input.path, "-map", "0:v:0", "-map", "0:a:0?", "-map", "0:s?"]
            + video + audio
            + ["-c:s", "mov_text", "-movflags", "+faststart", "-progress", "pipe:1", "-nostats", "-n", output.path]
    }
}

/// Makes a downloaded video an MP4 QuickTime plays, through the Shelf's streaming runner
/// (`ConvertProcess`) and ffmpeg and ffprobe (`FFmpegLocator`): ffprobe reads the
/// file, ffmpeg (when needed) writes into the job folder with `-progress` on stdout, and the
/// result is published into the destination under the download's own name, numbered rather
/// than replacing anything (`ConversionPublisher`). Nothing is ever deleted here: the caller
/// removes the job folder. Cancelling the task stops ffmpeg; once published, the result
/// stands.
struct MP4Converter: Sendable {
    var runner: any ProcessRunning = SystemProcessRunner()
    var locate: @Sendable () -> FFmpegTools? = { FFmpegLocator.locate() }

    /// `input` lies in `job`; `progress` gets fractions of its duration on a background queue.
    func makeMP4(_ input: URL, job: URL, into destination: URL, progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        guard let tools = locate() else { throw ConversionError(MP4Conversion.missingTools) }
        let probe = try await ConvertProcess.run(runner, tools.ffprobe, MP4Conversion.probeArguments(input))
        try Task.checkCancellation()
        guard probe.status == 0, let source = MediaSource.parse(ffprobeJSON: probe.stdout.joined(separator: "\n")) else {
            throw ConversionError("ffprobe couldn't read the download: " + (probe.stderr.last ?? "exit \(probe.status)"))
        }
        let plan = MP4Conversion.plan(source, container: input.pathExtension)
        var result = input
        if plan != .asIs {
            let output = job.appendingPathComponent("converted-\(UUID().uuidString).mp4")
            let duration = source.duration
            let arguments = MP4Conversion.arguments(input: input, output: output, source: source, plan: plan)
            let ended = try await ConvertProcess.run(runner, tools.ffmpeg, arguments) { line in
                if let fraction = FFmpegCommand.fraction(fromProgressLine: line, duration: duration) { progress(fraction) }
            }
            try Task.checkCancellation()
            guard ended.status == 0, FileManager.default.fileExists(atPath: output.path) else {
                let tail = ended.stderr.suffix(5).joined(separator: "\n")
                throw ConversionError(tail.isEmpty ? "ffmpeg exit \(ended.status)" : tail)
            }
            result = output
        }
        try Task.checkCancellation()
        return try Self.publish(result, named: input, into: destination)
    }

    /// Moves `file` into `destination` as "<the download's name>.mp4", numbered when taken.
    static func publish(_ file: URL, named original: URL? = nil, into destination: URL) throws -> URL {
        let base = (original ?? file).deletingPathExtension().lastPathComponent
        do {
            return try ConversionPublisher.publish(file, into: destination, base: base, suffix: "", ext: "mp4")
        } catch {
            throw ConversionError("Couldn't save the MP4 in \(destination.lastPathComponent): \(error)")
        }
    }
}

/// The video downloads' private job folders (`MP4Conversion.jobPrefix`): the ones running
/// downloads own, and the launch cleanup of those a quit or crash left behind, by the rules of
/// the Convert staging cleanup (`ConversionStaging.cleanLeftovers`): only what is surely a job
/// folder is removed.
enum DownloadJobFolders {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var active: Set<String> = []

    static func register(_ folder: URL) { lock.withLock { _ = active.insert(folder.standardizedFileURL.path) } }
    static func unregister(_ folder: URL) { lock.withLock { _ = active.remove(folder.standardizedFileURL.path) } }

    /// ".overhead-download-" and an uppercase UUID, exactly, as a download names its folder.
    static func isJobName(_ name: String) -> Bool {
        guard name.hasPrefix(MP4Conversion.jobPrefix) else { return false }
        let id = name.dropFirst(MP4Conversion.jobPrefix.count)
        return id.count == 36 && id.allSatisfy { $0.isASCII && ($0.isNumber || ("A"..."F").contains($0) || $0 == "-") }
    }

    /// Removes the job folders directly inside `destination`: real directories (never a link,
    /// which is not followed) with a job folder's exact name, that no running download owns.
    /// Nothing else is touched, and subfolders are not searched.
    static func cleanLeftovers(in destination: URL) {
        let files = FileManager.default
        guard let names = try? files.contentsOfDirectory(atPath: destination.path) else { return }
        let owned = lock.withLock { active }
        for name in names where isJobName(name) {
            let folder = destination.appendingPathComponent(name, isDirectory: true)
            var info = stat()
            guard lstat(folder.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR,
                  !owned.contains(folder.standardizedFileURL.path)
            else { continue }
            try? files.removeItem(at: folder)
        }
    }
}

import Foundation

/// The YouTube Music song a Spotify or Yandex Music track's card offers.
struct MusicMatch: Equatable, Sendable {
    var id: String
    var title: String
    var artist: String?
    /// Seconds; nil when unknown.
    var duration: Int?

    /// What the download runs on.
    var link: URL {
        var components = URLComponents()
        components.scheme = "https"
        components.host = "music.youtube.com"
        components.path = "/watch"
        components.queryItems = [URLQueryItem(name: "v", value: id)]
        return components.url!
    }

    /// "Found on YouTube Music: Song - Artist, 3:41".
    var line: String {
        var text = "Found on YouTube Music: \(title)"
        if let artist { text += " - \(artist)" }
        if let duration { text += ", \(Self.clock(duration))" }
        return text
    }

    static func clock(_ seconds: Int) -> String {
        let hours = seconds / 3600, minutes = seconds / 60 % 60, rest = seconds % 60
        return hours > 0 ? String(format: "%d:%02d:%02d", hours, minutes, rest) : String(format: "%d:%02d", minutes, rest)
    }
}

/// YouTube Music's search and one song's details. A fake in tests.
@MainActor
protocol MusicSearching: AnyObject {
    /// The songs section's first video ids, in order; nil when the search failed.
    func search(_ query: String) async -> [String]?
    /// The song's title, artist and duration; nil when it could not be read.
    func details(_ id: String) async -> MusicMatch?
}

/// Finds a Spotify or Yandex Music track on YouTube Music. The installed yt-dlp (2026.11.23) has no
/// YouTube Music search prefix ("ytsearch" searches YouTube videos); its
/// youtube:music:search_url reads "music.youtube.com/search?q=...#songs", the songs section.
/// Its flat answer names each song's id and title only, so the first few are read one by one
/// for artist and duration.
enum TrackMatcher {
    /// Results read for a duration match; the first close one ends the reading.
    static let candidates = 3
    /// Seconds a match's length may differ from the original track's.
    static let tolerance = 5

    /// "Artist - Title", the title alone when the artist is unknown.
    static func query(for track: StreamedTrack) -> String {
        track.artist.map { "\($0) - \(track.title)" } ?? track.title
    }

    static func searchLink(for query: String) -> URL {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&=+#?/")
        let encoded = query.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
        return URL(string: "https://music.youtube.com/search?q=\(encoded)#songs")!
    }

    /// The first result within `tolerance` of the track's length; else the first of the same
    /// title. YouTube Music answers a song it does not have with unrelated ones: those are no
    /// match.
    static func choose(for track: StreamedTrack, among matches: [MusicMatch]) -> MusicMatch? {
        if let close = matches.first(where: { isClose($0, to: track) }) { return close }
        return matches.first { isSameTitle($0.title, track.title) }
    }

    /// Case, accents, punctuation and what stands in brackets aside, one title is or holds the
    /// other, whole words only.
    static func isSameTitle(_ a: String, _ b: String) -> Bool {
        let first = words(of: a), second = words(of: b)
        guard !first.isEmpty, !second.isEmpty else { return false }
        return " \(first) ".contains(" \(second) ") || " \(second) ".contains(" \(first) ")
    }

    private static func words(of title: String) -> String {
        let plain = title.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        let bare = plain.replacingOccurrences(of: #"\([^)]*\)|\[[^\]]*\]"#, with: " ", options: .regularExpression)
        let split = { (text: String) in
            text.split { !$0.isLetter && !$0.isNumber }.joined(separator: " ")
        }
        let words = split(bare)
        return words.isEmpty ? split(plain) : words
    }

    static func isClose(_ match: MusicMatch, to track: StreamedTrack) -> Bool {
        guard let wanted = track.duration, let length = match.duration else { return false }
        return abs(wanted - length) <= tolerance
    }

    /// nil: no match ("Couldn't find this track on YouTube Music").
    @MainActor
    static func find(_ track: StreamedTrack, using searcher: any MusicSearching) async -> MusicMatch? {
        guard let ids = await searcher.search(query(for: track)) else { return nil }
        var read: [MusicMatch] = []
        for id in ids.prefix(candidates) {
            guard !Task.isCancelled else { return nil }
            guard let match = await searcher.details(id) else { continue }
            if isClose(match, to: track) { return match }
            read.append(match)
        }
        return choose(for: track, among: read)
    }

    /// The flat search's songs: entries that are videos, in order, each once.
    static func parseSearch(_ text: String) -> [String] {
        guard let object = try? JSONSerialization.jsonObject(with: Data(text.utf8)),
              let entries = (object as? [String: Any])?["entries"] as? [Any]
        else { return [] }
        var ids: [String] = []
        for case let entry as [String: Any] in entries {
            guard entry["ie_key"] as? String == "Youtube", let id = entry["id"] as? String, !id.isEmpty, !ids.contains(id) else {
                continue
            }
            ids.append(id)
        }
        return ids
    }

    static let detailsTag = "OVH-MATCH "

    /// The details run's line: `track` (else `title`), `artists` (else `artist`, else the
    /// channel) and `duration`.
    static func parseDetails(_ line: String) -> MusicMatch? {
        guard line.hasPrefix(detailsTag),
              let object = try? JSONSerialization.jsonObject(with: Data(line.dropFirst(detailsTag.count).utf8)),
              let info = object as? [String: Any],
              let id = (info["id"] as? String).flatMap({ $0.isEmpty ? nil : $0 })
        else { return nil }
        let text = { (key: String) in (info[key] as? String).flatMap { $0.isEmpty ? nil : $0 } }
        guard let title = text("track") ?? text("title") else { return nil }
        let artists = (info["artists"] as? [String])?.filter { !$0.isEmpty }
        let artist = artists.flatMap { $0.isEmpty ? nil : $0.joined(separator: ", ") } ?? text("artist") ?? text("channel")
        let duration = (info["duration"] as? NSNumber).map { Int($0.doubleValue) }
        return MusicMatch(id: id, title: title, artist: artist, duration: duration)
    }
}

/// The searches as yt-dlp runs, with the cookies every download uses (YouTube asks a
/// cookie-less client to prove it is no bot).
@MainActor
final class YtDlpMusicSearcher: MusicSearching {
    static let timeout: TimeInterval = 30

    private let runner: any ProcessRunning
    private let locate: () -> Result<DownloadTools, DownloadError>
    private let cookieBrowser: () -> String?
    private let after: (TimeInterval, @escaping @MainActor () -> Void) -> Void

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

    func search(_ query: String) async -> [String]? {
        let link = TrackMatcher.searchLink(for: query)
        let lines = await output(["--flat-playlist", "-J", "--playlist-items", "1:\(TrackMatcher.candidates)"], link: link)
        return lines.map { TrackMatcher.parseSearch($0.joined(separator: "\n")) }
    }

    func details(_ id: String) async -> MusicMatch? {
        let link = MusicMatch(id: id, title: "").link
        let print = TrackMatcher.detailsTag + "%(.{id,title,track,artists,artist,channel,duration})j"
        let lines = await output(["--skip-download", "--no-playlist", "--print", print], link: link)
        return lines?.lazy.compactMap(TrackMatcher.parseDetails).first
    }

    /// The run's output lines; nil when it failed. Cancelling the task stops the run.
    private func output(_ options: [String], link: URL) async -> [String]? {
        guard let tools = try? locate().get() else { return nil }
        let runtime = tools.deno.map { ["--js-runtimes", "deno:\($0.path)"] } ?? []
        let cookies = cookieBrowser().map { ["--cookies-from-browser", $0] } ?? []
        let arguments = runtime + cookies + options + ["--color", "never", "--", link.absoluteString]
        let run = YtDlpOutputRun(runner: runner, after: after)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                run.start(tools: tools, arguments: arguments, timeout: Self.timeout) { continuation.resume(returning: $0) }
            }
        } onCancel: {
            Task { @MainActor in run.stop() }
        }
    }
}

/// A Spotify or Yandex Music track card's search: finding, the match to confirm, or why there is none.
struct TrackCardState: Equatable {
    enum Phase: Equatable {
        case finding
        case found(MusicMatch)
        case failed(String)
    }

    var track: StreamedTrack?
    var phase: Phase

    static let noMatch = "Couldn't find this track on YouTube Music"
    static let unreadable = "Couldn't read this track's details"
    static let notOneTrack = "Spotify albums and playlists can't be downloaded yet. Copy one track's link"

    var match: MusicMatch? { if case let .found(match) = phase { match } else { nil } }
}

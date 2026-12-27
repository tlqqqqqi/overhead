import Foundation

/// Which copied links are worth offering as a video download, and how a link reads on a card.
/// yt-dlp supports far more sites; offering is limited to video pages of the common ones so a
/// copied article never raises a card. A dropped or pasted link of any site still downloads.
enum VideoLink {
    /// Host suffix -> the site's name on a card. A host matches itself and its subdomains.
    static let sites: [(host: String, name: String)] = [
        ("youtube.com", "YouTube"),
        ("youtu.be", "YouTube"),
        ("vimeo.com", "Vimeo"),
        ("x.com", "X"),
        ("twitter.com", "X"),
        ("instagram.com", "Instagram"),
        ("tiktok.com", "TikTok"),
        ("twitch.tv", "Twitch"),
        ("dailymotion.com", "Dailymotion"),
        ("reddit.com", "Reddit"),
        ("redd.it", "Reddit"),
        ("facebook.com", "Facebook"),
        ("fb.watch", "Facebook"),
        ("rutube.ru", "Rutube"),
        ("vk.com", "VK"),
        ("vk.ru", "VK"),
        ("vkvideo.ru", "VK"),
        ("drive.google.com", "Google Drive"),
        ("docs.google.com", "Google Drive"),
        ("drive.usercontent.google.com", "Google Drive"),
        ("music.yandex.ru", "Yandex Music"),
        ("music.yandex.com", "Yandex Music"),
        ("music.yandex.by", "Yandex Music"),
        ("music.yandex.kz", "Yandex Music"),
        ("music.yandex.ua", "Yandex Music"),
        (SpotifyLink.host, "Spotify"),
    ]

    /// One web link and nothing else, surrounding whitespace aside.
    static func parse(_ text: String) -> URL? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains(where: \.isWhitespace),
              let url = URL(string: trimmed), isWebLink(url)
        else { return nil }
        return url
    }

    static func isWebLink(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return false }
        return !(url.host() ?? "").isEmpty
    }

    /// A video page of a known site: a path that names a video, not a home or channel page; a
    /// YouTube playlist page too (never a Mix).
    static func isSupported(_ url: URL) -> Bool {
        // A Pinterest pin or pin.it share link; boards and profiles are not offered.
        if PinterestLink.handles(url) { return true }
        guard isWebLink(url), let site = matchedHost(url) else { return false }
        let parts = url.pathComponents.filter { $0 != "/" }
        switch site {
        case "youtube.com":
            if parts.first == "watch" { return query(url, "v") != nil }
            if parts.first == "playlist" { return isPlaylistPage(url) }
            return parts.count >= 2 && ["shorts", "live", "embed"].contains(parts[0])
        case "youtu.be", "vimeo.com", "redd.it", "fb.watch", "dailymotion.com":
            return !parts.isEmpty
        case "x.com", "twitter.com":
            return xPostID(parts) != nil
        case "instagram.com":
            // "/reel/<id>" or, in newer links, "/<account>/reel/<id>" (yt-dlp's instagram).
            let kinds = ["reel", "reels", "p", "tv"]
            if parts.count >= 2, kinds.contains(parts[0]) { return true }
            return parts.count >= 3 && parts[0] != "share" && kinds.contains(parts[1])
        case "tiktok.com":
            // Share-sheet short links (vm., vt., /t/) and embeds (yt-dlp's vm.tiktok, tiktok).
            let host = (url.host() ?? "").lowercased()
            if host.hasPrefix("vm.") || host.hasPrefix("vt.") { return !parts.isEmpty }
            if parts.first == "t" || parts.first == "embed" { return parts.count >= 2 }
            return parts.contains("video")
        case "rutube.ru":
            return isRutubeVideo(parts)
        case "twitch.tv":
            return parts.count >= 2 && (parts[0] == "videos" || parts[1] == "clip")
        case "reddit.com":
            return parts.contains("comments")
        case "facebook.com":
            return parts.contains("videos") || parts.first == "watch" || parts.first == "reel"
        case "vk.com", "vk.ru", "vkvideo.ru":
            return vkID(url, site: site) != nil
        case "drive.google.com", "docs.google.com", "drive.usercontent.google.com":
            return driveFileID(url) != nil
        case SpotifyLink.host:
            return SpotifyLink.trackID(of: url) != nil
        default:
            return yandexTrackID(url) != nil
        }
    }

    /// Saved as audio unless the user picks Video on the card: a Yandex Music track.
    static func prefersAudio(_ url: URL) -> Bool {
        yandexTrackID(url) != nil || SpotifyLink.trackID(of: url) != nil
    }

    /// "YouTube" for a known site, else the host without "www.".
    static func site(of url: URL) -> String {
        if PinterestLink.handles(url) { return "Pinterest" }
        guard let matched = matchedHost(url) else { return host(of: url) }
        return sites.first { $0.host == matched }?.name ?? host(of: url)
    }

    /// The host as shown on the link card: "youtu.be", "youtube.com".
    static func host(of url: URL) -> String {
        let host = (url.host() ?? "").lowercased()
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    /// The post in "/<account>/status/<id>" or "/i/web/status/<id>".
    private static func xPostID(_ parts: [String]) -> String? {
        let post = parts.starts(with: ["i", "web"]) ? Array(parts.dropFirst()) : parts
        return post.count >= 3 && post[1] == "status" ? post[2] : nil
    }

    /// The video's id when the link names one, shown on a card until yt-dlp gives the title.
    static func videoID(of url: URL) -> String? {
        if let pin = PinterestLink.pinID(of: url) { return pin }
        let parts = url.pathComponents.filter { $0 != "/" }
        switch matchedHost(url) {
        case "youtube.com":
            if parts.first == "watch" { return query(url, "v") }
            return parts.count >= 2 ? parts[1] : nil
        case "youtu.be", "vimeo.com", "redd.it":
            return parts.first
        case "x.com", "twitter.com":
            return xPostID(parts)
        case let site? where ["vk.com", "vk.ru", "vkvideo.ru"].contains(site):
            return vkID(url, site: site)
        case let site? where site.hasPrefix("music.yandex."):
            return yandexTrackID(url)
        case "drive.google.com"?, "docs.google.com"?, "drive.usercontent.google.com"?:
            return driveFileID(url)
        case SpotifyLink.host?:
            return SpotifyLink.trackID(of: url)
        default:
            return parts.last
        }
    }

    /// The link's path and query as yt-dlp's patterns read them: "video-1_2?list=x".
    private static func pathAndQuery(_ url: URL) -> String {
        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let path = String((components?.percentEncodedPath ?? "").drop { $0 == "/" })
        return components?.percentEncodedQuery.map { "\(path)?\($0)" } ?? path
    }

    private static func firstMatch(_ pattern: String, in text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range(at: 1), in: text)
        else { return nil }
        return String(text[range])
    }

    /// yt-dlp's vk ("/video<owner>_<id>", "/clip<owner>_<id>", "?z=video<owner>_<id>", the
    /// video_ext.php player) and vk:wallpost (vk.com only: "/wall<owner>_<id>",
    /// "?w=wall<owner>_<id>"). A profile, wall, a user's videos or a playlist has none.
    private static func vkID(_ url: URL, site: String) -> String? {
        let host = (url.host() ?? "").lowercased()
        let prefix = host.dropLast(site.count)
        guard ["", "m.", "new.", "vksport."].contains(prefix) else { return nil }
        let path = String(url.path().drop { $0 == "/" })
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let item = { (name: String) in items.first { $0.name == name }?.value }
        let video = #"^(?:video|clip)(-?\d+_\d+)"#
        // The page itself, or a video opened over another page: the exact "z" item.
        if let id = firstMatch(video, in: path) ?? item("z").flatMap({ firstMatch(video, in: $0) }) { return id }
        if path == "video_ext.php", let owner = item("oid").flatMap({ firstMatch(#"^(-?\d+)$"#, in: $0) }),
           let id = item("id").flatMap({ firstMatch(#"^(\d+)$"#, in: $0) }) {
            return "\(owner)_\(id)"
        }
        guard site == "vk.com", prefix != "vksport." else { return nil }
        let wall = #"^wall(-?\d+_\d+)"#
        return firstMatch(wall, in: path) ?? item("w").flatMap { firstMatch(wall, in: $0) }
    }

    /// yt-dlp's GoogleDrive, single files only: "/file/d/<id>", "uc?id=", "download?id=" with
    /// an id of 28 or more characters ("open?id=" may name a folder, so it is left out).
    private static func driveFileID(_ url: URL) -> String? {
        let site = matchedHost(url)
        guard ["drive.google.com", "docs.google.com", "drive.usercontent.google.com"].contains(site),
              (url.host() ?? "").lowercased() == site
        else { return nil }
        return firstMatch(#"^(?:(?:uc|download)\?(?:.*?&)?id=|file/d/)([A-Za-z0-9_-]{28,})"#, in: pathAndQuery(url))
    }

    /// "music.yandex.(ru|kz|ua|by|com)/album/<id>/track/<id>", or "/track/<id>" alone.
    static func yandexTrackID(_ url: URL) -> String? {
        guard isWebLink(url), let site = matchedHost(url), site.hasPrefix("music.yandex."),
              (url.host() ?? "").lowercased() == site
        else { return nil }
        let parts = url.pathComponents.filter { $0 != "/" }
        let isNumber = { (part: String) in !part.isEmpty && part.allSatisfy { $0.isASCII && $0.isNumber } }
        if parts.count >= 2, parts[0] == "track", isNumber(parts[1]) { return parts[1] }
        guard parts.count >= 4, parts[0] == "album", isNumber(parts[1]), parts[2] == "track", isNumber(parts[3]) else {
            return nil
        }
        return parts[3]
    }

    /// Mix and auto lists: generated per viewer (Mix, "RD..."; liked music, "UL..."; liked
    /// videos, "LL"; watch later, "WL") or endless, so never offered as playlists.
    static let generatedListPrefixes = ["RD", "UL", "LL", "WL"]
    /// YouTube Music's curated playlists start with "RD" too, but are finite real playlists.
    static let curatedListPrefix = "RDCLAK"

    /// The YouTube playlist a link names (`list=` on a playlist page, a watch link or a short
    /// link); nil for a Mix or auto list and for other sites.
    static func playlistID(of url: URL) -> String? {
        guard isWebLink(url), let site = matchedHost(url), site == "youtube.com" || site == "youtu.be",
              let id = query(url, "list"),
              id.hasPrefix(curatedListPrefix) || !generatedListPrefixes.contains(where: id.hasPrefix)
        else { return nil }
        return id
    }

    /// `youtube.com/playlist?list=<id>` of a real playlist: the link names no single video.
    static func isPlaylistPage(_ url: URL) -> Bool {
        guard matchedHost(url) == "youtube.com", url.pathComponents.filter({ $0 != "/" }).first == "playlist" else {
            return false
        }
        return playlistID(of: url) != nil
    }

    /// A page of a known site that lists many videos and is no playlist the shelf saves into a
    /// folder: a YouTube Mix, Watch later or Liked list, a channel, an Instagram profile or tag,
    /// a TikTok profile, a Rutube channel or list. yt-dlp would save every video loose in
    /// Downloads (even with `--no-playlist`), or fail (its Instagram profile reader is broken),
    /// so it never becomes a card.
    static func isListOnly(_ url: URL) -> Bool {
        guard isWebLink(url), let site = matchedHost(url) else { return false }
        let parts = url.pathComponents.filter { $0 != "/" }
        guard let first = parts.first else { return false }
        switch site {
        case "youtube.com":
            if first == "playlist" { return !isPlaylistPage(url) }
            return first.hasPrefix("@") || ["channel", "c", "user"].contains(first)
        case "instagram.com":
            return parts.count == 1 || first == "explore"
        case "tiktok.com":
            return parts.count == 1 && first.hasPrefix("@")
        case "rutube.ru":
            return ["channel", "u", "plst", "tags", "metainfo"].contains(first)
                || (first == "video" && parts.count >= 2 && parts[1] == "person")
        case "vkvideo.ru", "vk.com", "vk.ru":
            // yt-dlp's vk:uservideos: a user's videos and playlists.
            return vkID(url, site: site) == nil
                && (first.hasPrefix("@") || first == "playlist" || (first == "video" && parts.count >= 2 && parts[1] == "playlist"))
        case let site where site.hasPrefix("music.yandex."):
            return yandexTrackID(url) == nil && ["album", "users", "artist", "playlists"].contains(first)
        case SpotifyLink.host:
            switch SpotifyLink.kind(of: url) {
            case .album?, .playlist?: return true
            default: return false
            }
        default:
            return false
        }
    }

    /// yt-dlp's rutube: "/video/<id>/", "/video/private/<id>/", "/play/embed/<id>",
    /// "/live/video/<id>/" with a 32-character id, or an embed's number.
    private static func isRutubeVideo(_ parts: [String]) -> Bool {
        let isID = { (part: String) in part.count == 32 && part.allSatisfy { $0.isHexDigit && !$0.isUppercase } }
        let isNumber = { (part: String) in !part.isEmpty && part.allSatisfy(\.isASCII) && part.allSatisfy(\.isNumber) }
        switch parts.count {
        case 2: return parts[0] == "video" && isID(parts[1])
        case 3...:
            if parts[0] == "video", parts[1] == "private" { return isID(parts[2]) }
            if parts[0] == "live", parts[1] == "video" { return isID(parts[2]) }
            if ["video", "play"].contains(parts[0]), parts[1] == "embed" { return isID(parts[2]) || isNumber(parts[2]) }
            return false
        default: return false
        }
    }

    /// The link one playlist entry downloads by itself.
    static func watchLink(videoID: String) -> URL {
        var components = URLComponents()
        components.scheme = "https"
        components.host = "www.youtube.com"
        components.path = "/watch"
        components.queryItems = [URLQueryItem(name: "v", value: videoID)]
        return components.url!
    }

    private static func matchedHost(_ url: URL) -> String? {
        let host = (url.host() ?? "").lowercased()
        return sites.first { host == $0.host || host.hasSuffix("." + $0.host) }?.host
    }

    private static func query(_ url: URL, _ name: String) -> String? {
        URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?.first { $0.name == name }?.value.flatMap { $0.isEmpty ? nil : $0 }
    }
}

/// What the silent clipboard check found when the panel opened.
enum ClipboardPeek: Equatable, Sendable {
    case nothing
    /// The clipboard's text, read without asking (the user allowed Overhead to paste).
    case text(String)
    /// The system says the clipboard holds a web link, but reading it would ask the user.
    case hiddenWebLink
}

/// The "video link detected" card's subject.
struct LinkOffer: Equatable {
    /// The clipboard's change count when it was found.
    var changeCount: Int
    /// nil while the link could not be read silently: it is read when the user clicks download.
    var link: URL?
    var host: String?
}

/// Which copied links are offered: a video link (or a Spotify track) not dismissed and not
/// downloaded yet. Kept for the app's run only; nothing is saved.
struct LinkMemory {
    private var refused: Set<String> = []
    private var refusedCounts: Set<Int> = []

    func offer(for peek: ClipboardPeek, changeCount: Int) -> LinkOffer? {
        switch peek {
        case .nothing:
            return nil
        case .hiddenWebLink:
            return refusedCounts.contains(changeCount) ? nil : LinkOffer(changeCount: changeCount)
        case let .text(text):
            guard let link = SpotifyLink.webLink(text) ?? VideoLink.parse(text), VideoLink.isSupported(link),
                  !refused.contains(link.absoluteString)
            else { return nil }
            return LinkOffer(changeCount: changeCount, link: link, host: VideoLink.host(of: link))
        }
    }

    mutating func dismiss(_ offer: LinkOffer) {
        refusedCounts.insert(offer.changeCount)
        if let link = offer.link { refused.insert(link.absoluteString) }
    }

    /// A link that was downloaded (or tried) is not offered again.
    mutating func used(_ link: URL) {
        refused.insert(link.absoluteString)
    }
}

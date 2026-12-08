import Foundation

/// Spotify links. yt-dlp has no Spotify reader (the audio is DRM-protected), so a
/// track is found on YouTube Music instead, the spotDL way; albums and playlists are
/// recognised but not offered yet.
enum SpotifyLink {
    enum Kind: Equatable {
        case track(String)
        case album(String)
        case playlist(String)
    }

    static let host = "open.spotify.com"

    /// "https://open.spotify.com/track/<id>", with an "/intl-xx" or "/embed" step and any
    /// query; "spotify:track:<id>"; the same for albums and playlists. The id is 22 base-62
    /// characters. Surrounding whitespace aside, the text must be the link alone.
    static func kind(of text: String) -> Kind? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains(where: \.isWhitespace) else { return nil }
        let parts: [String]
        if trimmed.lowercased().hasPrefix("spotify:") {
            parts = trimmed.split(separator: ":", omittingEmptySubsequences: false).dropFirst().map(String.init)
        } else {
            guard let url = URL(string: trimmed), VideoLink.isWebLink(url), (url.host() ?? "").lowercased() == host else { return nil }
            var path = url.pathComponents.filter { $0 != "/" }
            if let first = path.first, first.hasPrefix("intl-") || first == "embed" { path.removeFirst() }
            parts = path
        }
        guard parts.count == 2, isID(parts[1]) else { return nil }
        switch parts[0] {
        case "track": return .track(parts[1])
        case "album": return .album(parts[1])
        case "playlist": return .playlist(parts[1])
        default: return nil
        }
    }

    static func kind(of url: URL) -> Kind? { kind(of: url.absoluteString) }

    static func trackID(of url: URL) -> String? {
        if case let .track(id)? = kind(of: url) { id } else { nil }
    }

    /// The plain web link of a Spotify track, album or playlist (a "spotify:" URI, an
    /// "/intl-xx" link or one with "?si=" reads as the same link); nil for anything else.
    static func webLink(_ text: String) -> URL? {
        switch kind(of: text) {
        case let .track(id)?: URL(string: "https://\(host)/track/\(id)")
        case let .album(id)?: URL(string: "https://\(host)/album/\(id)")
        case let .playlist(id)?: URL(string: "https://\(host)/playlist/\(id)")
        case nil: nil
        }
    }

    private static func isID<S: StringProtocol>(_ text: S) -> Bool {
        text.count == 22 && text.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
    }
}

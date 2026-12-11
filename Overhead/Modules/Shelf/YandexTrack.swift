import Foundation

/// What Yandex Music says about one track, from its public track answer.
enum YandexTrackInfo {
    static let host = "api.music.yandex.net"

    static func link(_ id: String) -> URL { URL(string: "https://\(host)/tracks/\(id)")! }

    /// `{"result": [{"title": ..., "version": ..., "durationMs": ..., "artists": [{"name": ...}]}]}`;
    /// nil when the track is not there. The version ("Remix", "Live") is part of the title: the
    /// search must not find the plain song instead.
    static func parse(_ json: String, id: String) -> StreamedTrack? {
        guard let object = try? JSONSerialization.jsonObject(with: Data(json.utf8)),
              let track = ((object as? [String: Any])?["result"] as? [[String: Any]])?.first,
              let title = (track["title"] as? String).flatMap({ $0.isEmpty ? nil : $0 })
        else { return nil }
        let version = (track["version"] as? String).flatMap { $0.isEmpty ? nil : " (\($0))" } ?? ""
        let artists = (track["artists"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }.filter { !$0.isEmpty }
        let duration = (track["durationMs"] as? NSNumber).map { Int(($0.doubleValue / 1000).rounded()) }
        return StreamedTrack(
            id: id, title: title + version, artist: artists.isEmpty ? nil : artists.joined(separator: ", "), duration: duration
        )
    }
}

/// Reads a Yandex Music track as `SpotifyWebReader` reads Spotify's: no account, no cookies, a
/// generic client name.
@MainActor
final class YandexMusicReader: StreamedTrackReading {
    private let fetch: SpotifyWebReader.Fetch

    init(fetch: @escaping SpotifyWebReader.Fetch = SpotifyWebReader.headOnly) {
        self.fetch = fetch
    }

    func track(_ id: String) async -> StreamedTrack? {
        let fetch = self.fetch
        return await Task.detached(priority: .utility) {
            await SpotifyWebReader.text(YandexTrackInfo.link(id), fetch: fetch).flatMap { YandexTrackInfo.parse($0, id: id) }
        }.value
    }
}

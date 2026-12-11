import Foundation

/// What a streaming service (Spotify, Yandex Music) says about one track, read without an account or an API key.
struct StreamedTrack: Equatable, Sendable {
    var id: String
    var title: String
    /// nil when unknown: Spotify's oEmbed gives the title alone.
    var artist: String?
    /// Seconds; nil when unknown.
    var duration: Int?
}

/// Reads a track's title and artist. A fake in tests.
@MainActor
protocol StreamedTrackReading: AnyObject {
    /// nil when nothing could be read.
    func track(_ id: String) async -> StreamedTrack?
}

/// The two public sources: the track page's Open Graph tags (title, artist, duration) and
/// Spotify's oEmbed endpoint (the title only). Checked: from some networks the
/// track page and the embed player answer "not available in your country", oEmbed answers.
enum SpotifyTrackInfo {
    /// The track page's `music.song` Open Graph block; nil for any other page (the "not
    /// available" page is `website`).
    static func parsePage(_ html: String, id: String) -> StreamedTrack? {
        let tags = metaTags(html)
        guard tags["og:type"] == "music.song", let title = tags["og:title"], !title.isEmpty else { return nil }
        // og:description reads "Artist · Album · Song · Year".
        let described = tags["og:description"]?.components(separatedBy: " \u{00B7} ").first
        let artist = (tags["music:musician_description"] ?? described).flatMap { $0.isEmpty ? nil : $0 }
        let duration = tags["music:duration"].flatMap { Int($0) }
        return StreamedTrack(id: id, title: title, artist: artist, duration: duration)
    }

    /// `{"title": ..., "provider_name": "Spotify", ...}`.
    static func parseOEmbed(_ json: String, id: String) -> StreamedTrack? {
        guard let object = try? JSONSerialization.jsonObject(with: Data(json.utf8)),
              let title = ((object as? [String: Any])?["title"] as? String).flatMap({ $0.isEmpty ? nil : $0 })
        else { return nil }
        return StreamedTrack(id: id, title: title)
    }

    /// `<meta property|name="..." content="...">` in either attribute order, entities decoded.
    private static func metaTags(_ html: String) -> [String: String] {
        guard let tag = try? NSRegularExpression(pattern: #"<meta\s[^>]*>"#, options: [.caseInsensitive]),
              let attribute = try? NSRegularExpression(pattern: #"([a-zA-Z:-]+)\s*=\s*"([^"]*)""#)
        else { return [:] }
        var tags: [String: String] = [:]
        for match in tag.matches(in: html, range: NSRange(html.startIndex..., in: html)) {
            guard let range = Range(match.range, in: html) else { continue }
            let text = String(html[range])
            var values: [String: String] = [:]
            for found in attribute.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                guard let name = Range(found.range(at: 1), in: text), let value = Range(found.range(at: 2), in: text) else { continue }
                values[text[name].lowercased()] = decode(String(text[value]))
            }
            guard let key = values["property"] ?? values["name"], let content = values["content"], tags[key] == nil else { continue }
            tags[key] = content
        }
        return tags
    }

    private static func decode(_ text: String) -> String {
        var result = text
        for (entity, character) in [("&quot;", "\""), ("&#x27;", "'"), ("&#39;", "'"), ("&lt;", "<"), ("&gt;", ">"), ("&amp;", "&")] {
            result = result.replacingOccurrences(of: entity, with: character)
        }
        return result
    }
}

extension StreamedTrack {
    init(id: String, title: String) {
        self.init(id: id, title: title, artist: nil, duration: nil)
    }
}

/// Fetches the track page, then oEmbed when the page is not a song page. A generic client
/// name, no cookies, nothing about the user sent. At most `maxBytes` of an answer are read (the
/// page's head is all that is wanted), and reading and parsing run off the main actor.
@MainActor
final class SpotifyWebReader: StreamedTrackReading {
    typealias Fetch = @Sendable (URLRequest) async throws -> (Data, URLResponse)

    nonisolated static let userAgent = "Mozilla/5.0"
    nonisolated static let timeout: TimeInterval = 10
    nonisolated static let maxBytes = 256 * 1024

    private let fetch: Fetch

    init(fetch: @escaping Fetch = SpotifyWebReader.headOnly) {
        self.fetch = fetch
    }

    nonisolated static let session = URLSession(configuration: .ephemeral)

    /// The answer's first `maxBytes`; the rest is never downloaded.
    nonisolated static func headOnly(_ request: URLRequest) async throws -> (Data, URLResponse) {
        let (bytes, response) = try await session.bytes(for: request)
        var data = Data()
        data.reserveCapacity(maxBytes)
        for try await byte in bytes {
            data.append(byte)
            if data.count >= maxBytes { break }
        }
        return (data, response)
    }

    func track(_ id: String) async -> StreamedTrack? {
        let fetch = self.fetch
        return await Task.detached(priority: .utility) {
            await Self.read(id, fetch: fetch)
        }.value
    }

    nonisolated private static func read(_ id: String, fetch: Fetch) async -> StreamedTrack? {
        let page = URL(string: "https://\(SpotifyLink.host)/track/\(id)")!
        if let html = await text(page, fetch: fetch), let track = SpotifyTrackInfo.parsePage(html, id: id) { return track }
        var oEmbed = URLComponents()
        oEmbed.scheme = "https"
        oEmbed.host = SpotifyLink.host
        oEmbed.path = "/oembed"
        oEmbed.queryItems = [URLQueryItem(name: "url", value: page.absoluteString)]
        guard let url = oEmbed.url, let json = await text(url, fetch: fetch) else { return nil }
        return SpotifyTrackInfo.parseOEmbed(json, id: id)
    }

    /// A page or answer as text; nil unless it came back 200.
    nonisolated static func text(_ url: URL, fetch: Fetch) async -> String? {
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.httpShouldHandleCookies = false
        guard let (data, response) = try? await fetch(request),
              (response as? HTTPURLResponse)?.statusCode == 200
        else { return nil }
        return String(decoding: data.prefix(maxBytes), as: UTF8.self)
    }
}

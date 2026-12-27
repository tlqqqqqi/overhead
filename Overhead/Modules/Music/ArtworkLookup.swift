import CryptoKit
import Foundation

/// A GET that returns the body of a 2xx answer and throws otherwise. URLSession in the app, a
/// fake in tests.
protocol HTTPClient: Sendable {
    func get(_ url: URL) async throws -> Data
}

/// URLSession with a 5 s budget per request and no cookies or cache of its own (the artwork
/// cache is ours).
struct URLSessionHTTPClient: HTTPClient {
    private let session: URLSession

    init(timeout: TimeInterval = 5) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout
        configuration.httpAdditionalHeaders = ["User-Agent": "Overhead"]
        session = URLSession(configuration: configuration)
    }

    func get(_ url: URL) async throws -> Data {
        let (data, response) = try await session.data(from: url)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }
        return data
    }
}

/// Apple's public iTunes Search API (performance-partners.apple.com/search-api): songs by
/// artist and title, and the artwork of the best match. Pure, so it is tested.
enum ITunesSearch {
    private struct Response: Decodable {
        struct Item: Decodable {
            var artistName: String?
            var trackName: String?
            var collectionName: String?
            var artworkUrl100: String?
        }

        var results: [Item]
    }

    static func url(artist: String, title: String, country: String) -> URL {
        var parts = URLComponents()
        parts.scheme = "https"
        parts.host = "itunes.apple.com"
        parts.path = "/search"
        let items = [
            ("term", "\(artist) \(title)"),
            ("media", "music"),
            ("entity", "song"),
            ("country", country),
            ("limit", "10"),
        ]
        // Every reserved character in a value is encoded, so "&" or "+" in a name stays inside
        // the term.
        parts.percentEncodedQueryItems = items.map {
            URLQueryItem(name: $0.0, value: $0.1.addingPercentEncoding(withAllowedCharacters: .searchValue))
        }
        return parts.url!
    }

    /// The artwork of the result whose artist and title both match, preferring the same album;
    /// nil without a confident match.
    static func artworkURL(in data: Data, artist: String, title: String, album: String?) -> URL? {
        guard let response = try? JSONDecoder().decode(Response.self, from: data) else { return nil }
        let wantedTitle = normalized(title)
        let wantedArtists = artists(artist)
        let wantedAlbum = album.map(normalized)
        var best: (score: Int, url: URL)?
        for item in response.results {
            guard let name = item.trackName, let by = item.artistName,
                  let art = item.artworkUrl100, let url = URL(string: art) else { continue }
            guard normalized(name) == wantedTitle, !wantedTitle.isEmpty else { continue }
            let theirs = artists(by)
            guard !theirs.isDisjoint(with: wantedArtists) || normalized(by) == normalized(artist) else { continue }
            var score = 1
            if let wantedAlbum, let collection = item.collectionName, normalized(collection) == wantedAlbum { score += 1 }
            if best == nil || score > best!.score { best = (score, url) }
        }
        return best?.url
    }

    /// The artwork URLs end in "<w>x<h>bb.<ext>"; a larger size of the same image is served by
    /// changing it (not in Apple's documentation: the caller falls back to the original).
    static func upscaled(_ url: URL, to pixels: Int = 600) -> URL {
        let last = url.lastPathComponent
        guard let range = last.range(of: #"^\d+x\d+bb"#, options: .regularExpression) else { return url }
        let renamed = last.replacingCharacters(in: range, with: "\(pixels)x\(pixels)bb")
        return url.deletingLastPathComponent().appending(path: renamed)
    }

    /// Lower case, no accents, no "(feat. ...)" or "[...]" parts, no " - Remastered" suffix,
    /// letters and digits only.
    static func normalized(_ text: String) -> String {
        var text = text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        text = text.replacingOccurrences(of: #"\([^)]*\)|\[[^\]]*\]"#, with: " ", options: .regularExpression)
        if let dash = text.range(of: " - ") { text = String(text[..<dash.lowerBound]) }
        let kept = text.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? Character($0) : " " }
        return String(kept).split(separator: " ").joined(separator: " ")
    }

    /// The single artists in "A, B & C feat. D".
    private static func artists(_ text: String) -> Set<String> {
        let parts = text
            .replacingOccurrences(of: #"(?i)\s+(feat\.?|ft\.?|featuring|with|x)\s+|\s*[,&]\s*"#, with: "|", options: .regularExpression)
            .split(separator: "|")
            .map { normalized(String($0)) }
            .filter { !$0.isEmpty }
        return Set(parts)
    }
}

private extension CharacterSet {
    /// RFC 3986 unreserved ASCII characters only.
    static let searchValue = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"
    )
}

/// Covers on disk under Application Support/Overhead/Artwork, one file per key, the oldest
/// removed past `limit`. Reading a file refreshes its date, so the cap drops the least used.
struct ArtworkDiskCache: Sendable {
    let directory: URL
    let limit: Int

    static func standard() -> ArtworkDiskCache {
        ArtworkDiskCache(directory: AdapterInstaller.applicationSupport().appending(path: "Artwork"), limit: 200)
    }

    func file(for key: String) -> URL {
        let digest = SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
        return directory.appending(path: digest)
    }

    func read(_ key: String) -> Data? {
        let file = file(for: key)
        guard let data = try? Data(contentsOf: file) else { return nil }
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: file.path)
        return data
    }

    func write(_ data: Data, for key: String) {
        let manager = FileManager.default
        try? manager.createDirectory(at: directory, withIntermediateDirectories: true)
        try? data.write(to: file(for: key), options: .atomic)
        trim()
    }

    private func trim() {
        let manager = FileManager.default
        guard let files = try? manager.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.contentModificationDateKey]
        ), files.count > limit else { return }
        let dated = files.map { url in
            (url, (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast)
        }
        for (url, _) in dated.sorted(by: { $0.1 < $1.1 }).prefix(files.count - limit) {
            try? manager.removeItem(at: url)
        }
    }
}

/// Where the module gets a cover for a track the player gives none for.
@MainActor
protocol ArtworkResolving: AnyObject {
    func cover(artist: String, title: String, album: String?) async -> Data?
}

/// Memory, then disk, then the iTunes Search API. A song that found no confident match is not
/// looked up again this session; a failed or slow request is not a miss. The whole lookup gives
/// up after the timeout (5 s in the app).
@MainActor
final class ArtworkResolver: ArtworkResolving {
    private let http: HTTPClient
    private let cache: ArtworkDiskCache
    private let country: String
    private let timeout: @Sendable () async -> Void
    private var memory: [String: Data] = [:]
    private var misses: Set<String> = []

    init(
        http: HTTPClient = URLSessionHTTPClient(),
        cache: ArtworkDiskCache = .standard(),
        country: String = Locale.current.region?.identifier ?? "US",
        timeout: @escaping @Sendable () async -> Void = { try? await Task.sleep(for: .seconds(5)) }
    ) {
        self.http = http
        self.cache = cache
        self.country = country
        self.timeout = timeout
    }

    static func key(artist: String, title: String, album: String?) -> String {
        let second = (album?.isEmpty == false ? album! : title)
        return "\(artist.lowercased())|\(second.lowercased())"
    }

    func cover(artist: String, title: String, album: String?) async -> Data? {
        let key = Self.key(artist: artist, title: title, album: album)
        if let data = memory[key] { return data }
        // The album's cover may still be found through another of its songs.
        let miss = "\(key)|\(title.lowercased())"
        guard !misses.contains(miss) else { return nil }
        let cache = cache
        if let data = await Task.detached(operation: { cache.read(key) }).value {
            memory[key] = data
            return data
        }

        let outcome = await lookup(artist: artist, title: title, album: album)
        guard !Task.isCancelled else { return nil }
        switch outcome {
        case .found(let data):
            memory[key] = data
            Task.detached { cache.write(data, for: key) }
            return data
        case .noMatch:
            misses.insert(miss)
            return nil
        case .failed:
            return nil
        }
    }

    private enum Outcome: Sendable {
        case found(Data), noMatch, failed
    }

    private func lookup(artist: String, title: String, album: String?) async -> Outcome {
        let http = http
        let search = ITunesSearch.url(artist: artist, title: title, country: country)
        let timeout = timeout
        return await withTaskGroup(of: Outcome?.self) { group in
            group.addTask {
                do {
                    let answer = try await http.get(search)
                    guard let art = ITunesSearch.artworkURL(in: answer, artist: artist, title: title, album: album) else {
                        return .noMatch
                    }
                    if let large = try? await http.get(ITunesSearch.upscaled(art)) { return .found(large) }
                    try Task.checkCancellation()
                    return .found(try await http.get(art))
                } catch {
                    return .failed
                }
            }
            group.addTask {
                await timeout()
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first ?? .failed
        }
    }
}

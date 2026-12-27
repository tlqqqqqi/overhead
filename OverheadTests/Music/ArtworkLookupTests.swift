import Foundation
import Testing
@testable import Overhead

// MARK: - Fakes

/// Answers by URL from a table; records every request; never touches the network.
final class FakeHTTPClient: HTTPClient, @unchecked Sendable {
    private let lock = NSLock()
    private var table: [String: Data] = [:]
    private var _requests: [URL] = []
    /// When set, every request waits until cancelled (a hung server).
    var hangs = false

    var requests: [URL] { lock.withLock { _requests } }

    func answer(_ urlPrefix: String, with data: Data) {
        lock.withLock { table[urlPrefix] = data }
    }

    func get(_ url: URL) async throws -> Data {
        lock.withLock { _requests.append(url) }
        if hangs {
            try await Task.sleep(for: .seconds(60))
        }
        let hit = lock.withLock { table.first { url.absoluteString.hasPrefix($0.key) }?.value }
        guard let hit else { throw URLError(.badServerResponse) }
        return hit
    }
}

func searchResponse(_ results: [(artist: String, title: String, album: String, art: String?)]) -> Data {
    let items = results.map { r -> [String: Any] in
        var item: [String: Any] = [
            "wrapperType": "track", "kind": "song",
            "artistName": r.artist, "trackName": r.title, "collectionName": r.album,
        ]
        if let art = r.art { item["artworkUrl100"] = art }
        return item
    }
    return try! JSONSerialization.data(withJSONObject: ["resultCount": items.count, "results": items])
}

func temporaryDirectory() -> URL {
    let url = FileManager.default.temporaryDirectory.appending(path: "overhead-tests-\(UUID().uuidString)")
    try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

// MARK: - Search API

struct ITunesSearchTests {
    @Test func theQueryAsksForSongsByArtistAndTitle() throws {
        let url = ITunesSearch.url(artist: "Band & Co", title: "Song A", country: "DE")
        let parts = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
        #expect(parts.scheme == "https")
        #expect(parts.host == "itunes.apple.com")
        #expect(parts.path == "/search")
        let query = Dictionary(uniqueKeysWithValues: (parts.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        #expect(query["term"] == "Band & Co Song A")
        #expect(query["media"] == "music")
        #expect(query["entity"] == "song")
        #expect(query["country"] == "DE")
        #expect(query["limit"] == "10")
        // The ampersand in the term must not split the query.
        #expect(url.absoluteString.contains("%26"))
    }

    @Test func theBestMatchComparesArtistAndTitleIgnoringCase() {
        let data = searchResponse([
            ("Other Band", "Song A", "X", "https://example.com/a/100x100bb.jpg"),
            ("BAND", "song a", "Record", "https://example.com/b/100x100bb.jpg"),
        ])
        let url = ITunesSearch.artworkURL(in: data, artist: "Band", title: "Song A", album: "Record")
        #expect(url?.absoluteString == "https://example.com/b/100x100bb.jpg")
    }

    @Test func featuringAndVersionSuffixesStillMatch() {
        let data = searchResponse([
            ("David Example", "Without You (feat. Someone)", "Beat", "https://example.com/c/100x100bb.jpg"),
        ])
        let url = ITunesSearch.artworkURL(in: data, artist: "David Example, Someone", title: "Without You (feat. Someone) - Remastered", album: nil)
        #expect(url != nil)
    }

    @Test func noConfidentMatchIsNoCover() {
        let data = searchResponse([
            ("Band", "A Different Song", "Record", "https://example.com/d/100x100bb.jpg"),
            ("Someone Else", "Song A", "Record", "https://example.com/e/100x100bb.jpg"),
        ])
        #expect(ITunesSearch.artworkURL(in: data, artist: "Band", title: "Song A", album: nil) == nil)
    }

    @Test func aMatchWithoutArtworkOrGarbageIsNoCover() {
        let data = searchResponse([("Band", "Song A", "Record", nil)])
        #expect(ITunesSearch.artworkURL(in: data, artist: "Band", title: "Song A", album: nil) == nil)
        #expect(ITunesSearch.artworkURL(in: Data("nope".utf8), artist: "Band", title: "Song A", album: nil) == nil)
    }

    @Test func theArtworkURLIsUpscaled() {
        let url = URL(string: "https://example.com/x/source.jpg/100x100bb.jpg")!
        #expect(ITunesSearch.upscaled(url).absoluteString == "https://example.com/x/source.jpg/600x600bb.jpg")
        let odd = URL(string: "https://example.com/x/cover.png")!
        #expect(ITunesSearch.upscaled(odd) == odd)
    }
}

// MARK: - Disk cache

struct ArtworkDiskCacheTests {
    @Test func whatIsWrittenIsReadBackByKey() {
        let cache = ArtworkDiskCache(directory: temporaryDirectory(), limit: 200)
        cache.write(Data([1, 2, 3]), for: "band|record")
        #expect(cache.read("band|record") == Data([1, 2, 3]))
        #expect(cache.read("band|other") == nil)
    }

    @Test func theOldestFilesGoPastTheLimit() throws {
        let directory = temporaryDirectory()
        let cache = ArtworkDiskCache(directory: directory, limit: 3)
        for index in 0..<5 {
            cache.write(Data([UInt8(index)]), for: "key\(index)")
            // Distinct modification dates, oldest first.
            let file = cache.file(for: "key\(index)")
            try FileManager.default.setAttributes(
                [.modificationDate: Date(timeIntervalSince1970: TimeInterval(1000 + index))], ofItemAtPath: file.path
            )
        }
        cache.write(Data([9]), for: "key5")
        let files = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        #expect(files.count == 3)
        #expect(cache.read("key0") == nil)
        #expect(cache.read("key1") == nil)
        #expect(cache.read("key2") == nil)
        #expect(cache.read("key5") == Data([9]))
    }
}

// MARK: - Resolver

@MainActor
struct ArtworkResolverTests {
    private let image = Data([0x89, 0x50, 0x4E, 0x47])

    private func make(_ http: FakeHTTPClient, timeout: @escaping @Sendable () async -> Void = { try? await Task.sleep(for: .seconds(60)) })
        -> (ArtworkResolver, URL)
    {
        let directory = temporaryDirectory()
        let resolver = ArtworkResolver(
            http: http,
            cache: ArtworkDiskCache(directory: directory, limit: 200),
            country: "US",
            timeout: timeout
        )
        return (resolver, directory)
    }

    private func answerSearch(_ http: FakeHTTPClient) {
        http.answer(
            "https://itunes.apple.com/search",
            with: searchResponse([("Band", "Song A", "Record", "https://img.example.com/a/100x100bb.jpg")])
        )
        http.answer("https://img.example.com/a/600x600bb.jpg", with: image)
    }

    @Test func aMatchIsDownloadedAndCachedInMemoryAndOnDisk() async {
        let http = FakeHTTPClient()
        answerSearch(http)
        let (resolver, directory) = make(http)
        let first = await resolver.cover(artist: "Band", title: "Song A", album: "Record")
        #expect(first == image)
        #expect(http.requests.count == 2)

        // Another track of the same album: memory, no request.
        let second = await resolver.cover(artist: "Band", title: "Song B", album: "Record")
        #expect(second == image)
        #expect(http.requests.count == 2)

        // A new session (a new resolver) finds it on disk, once the background write is done.
        let saved = ArtworkDiskCache(directory: directory, limit: 200)
        let key = ArtworkResolver.key(artist: "Band", title: "Song A", album: "Record")
        for _ in 0..<200 where saved.read(key) == nil { try? await Task.sleep(for: .milliseconds(10)) }
        let fresh = ArtworkResolver(
            http: http, cache: ArtworkDiskCache(directory: directory, limit: 200), country: "US", timeout: {}
        )
        #expect(await fresh.cover(artist: "band", title: "Song C", album: "record") == image)
        #expect(http.requests.count == 2)
    }

    @Test func theOriginalSizeIsUsedWhenTheLargeOneFails() async {
        let http = FakeHTTPClient()
        http.answer(
            "https://itunes.apple.com/search",
            with: searchResponse([("Band", "Song A", "Record", "https://img.example.com/a/100x100bb.jpg")])
        )
        http.answer("https://img.example.com/a/100x100bb.jpg", with: image)
        let (resolver, _) = make(http)
        #expect(await resolver.cover(artist: "Band", title: "Song A", album: "Record") == image)
    }

    @Test func aMissIsNotLookedUpAgainThisSession() async {
        let http = FakeHTTPClient()
        http.answer("https://itunes.apple.com/search", with: searchResponse([]))
        let (resolver, _) = make(http)
        #expect(await resolver.cover(artist: "Band", title: "Song A", album: "Record") == nil)
        #expect(await resolver.cover(artist: "Band", title: "Song A", album: "Record") == nil)
        #expect(http.requests.count == 1)
    }

    @Test func aNetworkErrorIsNotAMiss() async {
        let http = FakeHTTPClient()
        let (resolver, _) = make(http)
        #expect(await resolver.cover(artist: "Band", title: "Song A", album: "Record") == nil)
        answerSearch(http)
        #expect(await resolver.cover(artist: "Band", title: "Song A", album: "Record") == image)
    }

    @Test func aSlowLookupTimesOut() async {
        let http = FakeHTTPClient()
        http.hangs = true
        let (resolver, _) = make(http, timeout: {})
        #expect(await resolver.cover(artist: "Band", title: "Song A", album: "Record") == nil)
    }

    @Test func aCancelledLookupGivesNothing() async {
        let http = FakeHTTPClient()
        http.hangs = true
        let (resolver, _) = make(http)
        let task = Task { await resolver.cover(artist: "Band", title: "Song A", album: "Record") }
        task.cancel()
        #expect(await task.value == nil)
    }

    @Test func theKeyIsArtistAndAlbumElseArtistAndTitle() {
        #expect(ArtworkResolver.key(artist: "Band", title: "Song", album: "Record") == "band|record")
        #expect(ArtworkResolver.key(artist: "Band", title: "Song", album: nil) == "band|song")
        #expect(ArtworkResolver.key(artist: "Band", title: "Song", album: "") == "band|song")
    }

    /// One song without a match must not hide the cover of the whole album.
    @Test func aMissBlocksOnlyItsOwnSong() async {
        let http = FakeHTTPClient()
        answerSearch(http)
        let (resolver, _) = make(http)
        #expect(await resolver.cover(artist: "Band", title: "Song B", album: "Record") == nil)
        #expect(await resolver.cover(artist: "Band", title: "Song A", album: "Record") == image)
        #expect(await resolver.cover(artist: "Band", title: "Song B", album: "Record") == image)
    }
}

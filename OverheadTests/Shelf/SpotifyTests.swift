import Foundation
import Testing
@testable import Overhead

/// Fixtures in the shapes the sources give (no real track data). The oEmbed answer was checked
/// live; the track page's Open Graph block is the documented `music.song` set
/// (Spotify serves some networks its "not available in your country" page, also below).
enum SpotifyFixtures {
    static let id = "0AbCdEfGhIjKlMnOpQrStU"

    static let page = #"""
    <!DOCTYPE html><html><head><title>Evening Song - song and lyrics by Some Band | Spotify</title>
    <meta property="og:site_name" content="Spotify"/>
    <meta property="og:title" content="Evening Song"/>
    <meta property="og:description" content="Some Band &amp; Guest · Long Album · Song · 2001"/>
    <meta property="og:url" content="https://open.spotify.com/track/0AbCdEfGhIjKlMnOpQrStU"/>
    <meta property="og:type" content="music.song"/>
    <meta name="music:duration" content="221"/>
    <meta name="music:album" content="https://open.spotify.com/album/1AbCdEfGhIjKlMnOpQrStU"/>
    <meta name="music:musician_description" content="Some Band &amp; Guest"/>
    </head><body></body></html>
    """#

    /// What the track page gave from a region where Spotify is not available.
    static let unavailable = #"""
    <!DOCTYPE html><html><head><meta property="og:title" content="Listening is everything" data-next-head=""/>
    <meta property="og:type" content="website" data-next-head=""/>
    <meta property="og:url" content="https://www.spotify.com/int/why-not-available/" data-next-head=""/>
    <title>Spotify - Home</title></head></html>
    """#

    static let oEmbed = #"{"html":"<iframe title=\"Spotify Embed: Evening Song\" src=\"https://open.spotify.com/embed/track/0AbCdEfGhIjKlMnOpQrStU?utm_source=oembed\"></iframe>","iframe_url":"https://open.spotify.com/embed/track/0AbCdEfGhIjKlMnOpQrStU?utm_source=oembed","width":456,"height":152,"version":"1.0","provider_name":"Spotify","provider_url":"https://spotify.com","type":"rich","title":"Evening Song","thumbnail_url":"https://image-cdn-ak.spotifycdn.com/image/x","thumbnail_width":300,"thumbnail_height":300}"#

    /// `yt-dlp --flat-playlist -J` on a YouTube Music songs search, as yt-dlp 2026.11.23
    /// printed it live (titles and ids replaced): entries carry only an id and a title.
    static let search = #"{"id": "Some Band - Evening Song - songs", "title": "Some Band - Evening Song - songs", "_type": "playlist", "entries": [{"title": "Evening Song", "ie_key": "Youtube", "id": "ytm-aaaa001", "_type": "url", "url": "https://music.youtube.com/watch?v=ytm-aaaa001", "__x_forwarded_for_ip": null}, {"title": "Evening Song (Live)", "ie_key": "Youtube", "id": "ytm-bbbb002", "_type": "url", "url": "https://music.youtube.com/watch?v=ytm-bbbb002"}, {"_type": "url", "ie_key": "YoutubeTab", "id": "MPREb_album", "url": "https://music.youtube.com/browse/MPREb_album"}]}"#

    /// The details run's line (yt-dlp's `track`, `artists`, `duration` fields).
    static let details = #"OVH-MATCH {"id": "ytm-aaaa001", "title": "Evening Song", "track": "Evening Song", "artists": ["Some Band", "Guest"], "artist": "Some Band, Guest", "duration": 221, "channel": "Some Band - Topic"}"#
}

struct SpotifyLinkTests {
    @Test(arguments: [
        "https://open.spotify.com/track/0AbCdEfGhIjKlMnOpQrStU",
        "https://open.spotify.com/track/0AbCdEfGhIjKlMnOpQrStU?si=abc123",
        "https://open.spotify.com/intl-de/track/0AbCdEfGhIjKlMnOpQrStU",
        "https://open.spotify.com/intl-pt/track/0AbCdEfGhIjKlMnOpQrStU?si=x",
        "https://open.spotify.com/embed/track/0AbCdEfGhIjKlMnOpQrStU",
        "spotify:track:0AbCdEfGhIjKlMnOpQrStU",
        "  spotify:track:0AbCdEfGhIjKlMnOpQrStU\n",
    ])
    func everyTrackFormGivesItsID(_ text: String) {
        #expect(SpotifyLink.kind(of: text) == .track(SpotifyFixtures.id))
    }

    @Test func albumsAndPlaylistsAreRecognised() {
        let list = "1AbCdEfGhIjKlMnOpQrStU"
        #expect(SpotifyLink.kind(of: "https://open.spotify.com/album/\(list)") == .album(list))
        #expect(SpotifyLink.kind(of: "https://open.spotify.com/album/\(list)#section") == .album(list))
        #expect(SpotifyLink.kind(of: "https://open.spotify.com/intl-fr/playlist/\(list)?si=1") == .playlist(list))
        #expect(SpotifyLink.kind(of: "spotify:album:\(list)") == .album(list))
        #expect(SpotifyLink.kind(of: "spotify:playlist:\(list)") == .playlist(list))
    }

    @Test(arguments: [
        "https://open.spotify.com/",
        "https://open.spotify.com/artist/1AbCdEfGhIjKlMnOpQrStU",
        "https://open.spotify.com/track/short",
        "https://open.spotify.com/track/0AbCdEfGhIjKlMnOpQrStU!",
        "https://example.com/track/0AbCdEfGhIjKlMnOpQrStU",
        "spotify:track:short",
        "listen spotify:track:0AbCdEfGhIjKlMnOpQrStU",
        "",
    ])
    func otherTextIsNot(_ text: String) {
        #expect(SpotifyLink.kind(of: text) == nil)
    }

    @Test func aTrackReadsAsItsPlainWebLink() {
        #expect(SpotifyLink.webLink("spotify:track:0AbCdEfGhIjKlMnOpQrStU")
            == URL(string: "https://open.spotify.com/track/0AbCdEfGhIjKlMnOpQrStU"))
        #expect(SpotifyLink.webLink("https://open.spotify.com/intl-de/track/0AbCdEfGhIjKlMnOpQrStU?si=abc")
            == URL(string: "https://open.spotify.com/track/0AbCdEfGhIjKlMnOpQrStU"))
        #expect(SpotifyLink.webLink("https://open.spotify.com/album/1AbCdEfGhIjKlMnOpQrStU")
            == URL(string: "https://open.spotify.com/album/1AbCdEfGhIjKlMnOpQrStU"))
        #expect(SpotifyLink.webLink("https://youtu.be/Xy12AbCd-34") == nil)
        // A fragment cannot spoil the album's id.
        #expect(SpotifyLink.webLink("https://open.spotify.com/album/1AbCdEfGhIjKlMnOpQrStU#section")
            == URL(string: "https://open.spotify.com/album/1AbCdEfGhIjKlMnOpQrStU"))
        #expect(SpotifyLink.webLink("https://open.spotify.com/intl-de/playlist/1AbCdEfGhIjKlMnOpQrStU?si=x#y")
            == URL(string: "https://open.spotify.com/playlist/1AbCdEfGhIjKlMnOpQrStU"))
    }

    @Test func aTrackIsOfferedAsAudioAndAListIsNot() throws {
        let track = try #require(URL(string: "https://open.spotify.com/track/0AbCdEfGhIjKlMnOpQrStU"))
        let album = try #require(URL(string: "https://open.spotify.com/album/1AbCdEfGhIjKlMnOpQrStU"))
        #expect(VideoLink.isSupported(track))
        #expect(VideoLink.prefersAudio(track))
        #expect(VideoLink.site(of: track) == "Spotify")
        #expect(VideoLink.videoID(of: track) == SpotifyFixtures.id)
        #expect(!VideoLink.isSupported(album))
        #expect(VideoLink.isListOnly(album))
    }

    @Test func aCopiedTrackURIIsOfferedAsItsWebLink() {
        let memory = LinkMemory()
        #expect(memory.offer(for: .text("spotify:track:0AbCdEfGhIjKlMnOpQrStU"), changeCount: 3) == LinkOffer(
            changeCount: 3, link: URL(string: "https://open.spotify.com/track/0AbCdEfGhIjKlMnOpQrStU"), host: "open.spotify.com"
        ))
        #expect(memory.offer(for: .text("https://open.spotify.com/album/1AbCdEfGhIjKlMnOpQrStU"), changeCount: 4) == nil)
        #expect(memory.offer(for: .text("spotify:playlist:1AbCdEfGhIjKlMnOpQrStU"), changeCount: 5) == nil)
    }
}

struct SpotifyTrackInfoTests {
    @Test func theTrackPageGivesTitleArtistAndDuration() {
        #expect(SpotifyTrackInfo.parsePage(SpotifyFixtures.page, id: SpotifyFixtures.id)
            == StreamedTrack(id: SpotifyFixtures.id, title: "Evening Song", artist: "Some Band & Guest", duration: 221))
    }

    @Test func theArtistComesFromTheDescriptionWithoutTheMusicianTag() {
        let page = SpotifyFixtures.page.replacingOccurrences(of: "music:musician_description", with: "x")
        #expect(SpotifyTrackInfo.parsePage(page, id: SpotifyFixtures.id)?.artist == "Some Band & Guest")
    }

    @Test func aPageThatIsNoSongGivesNothing() {
        #expect(SpotifyTrackInfo.parsePage(SpotifyFixtures.unavailable, id: SpotifyFixtures.id) == nil)
        #expect(SpotifyTrackInfo.parsePage("", id: SpotifyFixtures.id) == nil)
    }

    @Test func oEmbedGivesTheTitleOnly() {
        #expect(SpotifyTrackInfo.parseOEmbed(SpotifyFixtures.oEmbed, id: SpotifyFixtures.id)
            == StreamedTrack(id: SpotifyFixtures.id, title: "Evening Song", artist: nil, duration: nil))
        #expect(SpotifyTrackInfo.parseOEmbed(#"{"type": "rich"}"#, id: SpotifyFixtures.id) == nil)
        #expect(SpotifyTrackInfo.parseOEmbed("<html>", id: SpotifyFixtures.id) == nil)
    }
}

@MainActor
struct SpotifyWebReaderTests {
    final class Requests: @unchecked Sendable {
        var sent: [URLRequest] = []
        var answers: [String: (Int, String)] = [:]
    }

    private func reader(_ requests: Requests) -> SpotifyWebReader {
        SpotifyWebReader { request in
            requests.sent.append(request)
            let url = request.url!
            let key = url.path.hasPrefix("/oembed") ? "oembed" : "page"
            guard let (status, body) = requests.answers[key] else { throw URLError(.notConnectedToInternet) }
            let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!
            return (Data(body.utf8), response)
        }
    }

    @Test func theTrackPageIsReadFirstWithAGenericClientAndNoCookies() async throws {
        let requests = Requests()
        requests.answers["page"] = (200, SpotifyFixtures.page)
        let track = await reader(requests).track(SpotifyFixtures.id)
        #expect(track?.artist == "Some Band & Guest")
        let request = try #require(requests.sent.first)
        #expect(requests.sent.count == 1)
        #expect(request.url == URL(string: "https://open.spotify.com/track/0AbCdEfGhIjKlMnOpQrStU"))
        #expect(request.value(forHTTPHeaderField: "User-Agent") == SpotifyWebReader.userAgent)
        #expect(request.httpShouldHandleCookies == false)
    }

    @Test func anUnavailablePageFallsBackToOEmbed() async throws {
        let requests = Requests()
        requests.answers["page"] = (200, SpotifyFixtures.unavailable)
        requests.answers["oembed"] = (200, SpotifyFixtures.oEmbed)
        let track = await reader(requests).track(SpotifyFixtures.id)
        #expect(track == StreamedTrack(id: SpotifyFixtures.id, title: "Evening Song", artist: nil, duration: nil))
        let oEmbed = try #require(requests.sent.last?.url)
        let query = URLComponents(url: oEmbed, resolvingAgainstBaseURL: false)?.queryItems
        #expect(oEmbed.host() == "open.spotify.com")
        #expect(query?.first { $0.name == "url" }?.value == "https://open.spotify.com/track/0AbCdEfGhIjKlMnOpQrStU")
    }

    /// Only the page's head is wanted: past `SpotifyWebReader.maxBytes` nothing is read.
    @Test func onlyTheStartOfThePageIsRead() async {
        let filler = String(repeating: "<p>filler</p>", count: SpotifyWebReader.maxBytes / 10)
        let early = Requests()
        early.answers["page"] = (200, SpotifyFixtures.page + filler)
        #expect(await reader(early).track(SpotifyFixtures.id)?.artist == "Some Band & Guest")
        let late = Requests()
        late.answers["page"] = (200, filler + SpotifyFixtures.page)
        late.answers["oembed"] = (200, SpotifyFixtures.oEmbed)
        #expect(await reader(late).track(SpotifyFixtures.id)?.artist == nil)
    }

    @Test func nothingReadGivesNothing() async {
        let requests = Requests()
        requests.answers["oembed"] = (404, "{}")
        #expect(await reader(requests).track(SpotifyFixtures.id) == nil)
    }
}

struct SpotifyMatchTests {
    private let track = StreamedTrack(id: SpotifyFixtures.id, title: "Evening Song", artist: "Some Band", duration: 221)

    private func match(_ id: String, duration: Int?) -> MusicMatch {
        MusicMatch(id: id, title: "Evening Song", artist: "Some Band", duration: duration)
    }

    @Test func theQueryIsArtistThenTitleOrTheTitleAlone() {
        #expect(TrackMatcher.query(for: track) == "Some Band - Evening Song")
        #expect(TrackMatcher.query(for: StreamedTrack(id: "x", title: "Evening Song", artist: nil, duration: nil)) == "Evening Song")
    }

    @Test func theSearchIsYouTubeMusicsSongsSection() throws {
        let link = TrackMatcher.searchLink(for: "Some Band & Co - Evening Song")
        let components = try #require(URLComponents(url: link, resolvingAgainstBaseURL: false))
        #expect(components.scheme == "https")
        #expect(components.host == "music.youtube.com")
        #expect(components.path == "/search")
        #expect(components.queryItems?.first { $0.name == "q" }?.value == "Some Band & Co - Evening Song")
        #expect(components.fragment == "songs")
    }

    @Test func aResultWithinAFewSecondsIsPreferred() {
        let chosen = TrackMatcher.choose(for: track, among: [match("a", duration: 260), match("b", duration: 224), match("c", duration: 221)])
        #expect(chosen?.id == "b")
    }

    @Test func withoutACloseOneOrAKnownDurationTheFirstOfTheSameTitleIsTaken() {
        #expect(TrackMatcher.choose(for: track, among: [match("a", duration: 300), match("b", duration: 100)])?.id == "a")
        var unknown = track
        unknown.duration = nil
        #expect(TrackMatcher.choose(for: unknown, among: [match("a", duration: 300), match("b", duration: 221)])?.id == "a")
        #expect(TrackMatcher.choose(for: track, among: []) == nil)
    }

    /// What YouTube Music answered for a song it does not have.
    @Test func anUnrelatedSongIsNoMatch() {
        let wanted = StreamedTrack(id: "x", title: "Gypsy Eyes 1", artist: "Some Band", duration: 193)
        let other = MusicMatch(id: "a", title: "Pizzicato Chase 1", artist: "Some Band", duration: 120)
        #expect(TrackMatcher.choose(for: wanted, among: [other]) == nil)
        let same = MusicMatch(id: "b", title: "Gypsy Eyes 1 [Remastered]", artist: "Some Band", duration: 240)
        #expect(TrackMatcher.choose(for: wanted, among: [other, same])?.id == "b")
    }

    @Test(arguments: [
        ("Evening Song", "evening song (Live)", true),
        ("Ёлка", "Елка", true),
        ("Song - Remastered 2011", "Song", true),
        ("(Intro)", "Intro", true),
        ("Song", "Songs", false),
        ("Evening Song", "Morning Song", false),
        ("...", "Song", false),
    ])
    func titlesAreComparedByTheirWords(_ a: String, _ b: String, _ same: Bool) {
        #expect(TrackMatcher.isSameTitle(a, b) == same)
    }

    @Test func theCardLineNamesTheMatch() {
        #expect(match("a", duration: 221).line == "Found on YouTube Music: Evening Song - Some Band, 3:41")
        #expect(MusicMatch(id: "a", title: "Evening Song", artist: nil, duration: nil).line == "Found on YouTube Music: Evening Song")
        #expect(match("a", duration: 3725).line == "Found on YouTube Music: Evening Song - Some Band, 1:02:05")
        #expect(match("a", duration: 221).link == URL(string: "https://music.youtube.com/watch?v=a"))
    }

    @Test func theSearchAnswerGivesSongIDsInOrder() {
        #expect(TrackMatcher.parseSearch(SpotifyFixtures.search) == ["ytm-aaaa001", "ytm-bbbb002"])
        #expect(TrackMatcher.parseSearch("") == [])
    }

    @Test func theDetailsLineGivesTheMatch() {
        #expect(TrackMatcher.parseDetails(SpotifyFixtures.details)
            == MusicMatch(id: "ytm-aaaa001", title: "Evening Song", artist: "Some Band, Guest", duration: 221))
        #expect(TrackMatcher.parseDetails(#"OVH-MATCH {"id": "x", "title": "Song", "artist": null, "channel": "Uploader", "duration": 12.4}"#)
            == MusicMatch(id: "x", title: "Song", artist: "Uploader", duration: 12))
        #expect(TrackMatcher.parseDetails("WARNING: x") == nil)
    }
}

/// A searcher that answers from tables.
@MainActor
final class FakeMusicSearcher: MusicSearching {
    var results: [String]? = []
    var details: [String: MusicMatch] = [:]
    private(set) var queries: [String] = []
    private(set) var detailCalls: [String] = []

    func search(_ query: String) async -> [String]? {
        queries.append(query)
        return results
    }

    func details(_ id: String) async -> MusicMatch? {
        detailCalls.append(id)
        return details[id]
    }
}

@MainActor
struct SpotifyMatcherFindTests {
    private let track = StreamedTrack(id: SpotifyFixtures.id, title: "Evening Song", artist: "Some Band", duration: 221)

    @Test func theFirstCloseResultIsFoundWithoutReadingTheRest() async {
        let searcher = FakeMusicSearcher()
        searcher.results = ["a", "b", "c"]
        searcher.details = [
            "a": MusicMatch(id: "a", title: "Evening Song (Live)", artist: "Some Band", duration: 300),
            "b": MusicMatch(id: "b", title: "Evening Song", artist: "Some Band", duration: 222),
            "c": MusicMatch(id: "c", title: "Evening Song", artist: "Some Band", duration: 221),
        ]
        let found = await TrackMatcher.find(track, using: searcher)
        #expect(found?.id == "b")
        #expect(searcher.queries == ["Some Band - Evening Song"])
        #expect(searcher.detailCalls == ["a", "b"])
    }

    @Test func noResultsOrNoReadableDetailsIsNoMatch() async {
        let searcher = FakeMusicSearcher()
        #expect(await TrackMatcher.find(track, using: searcher) == nil)
        searcher.results = nil
        #expect(await TrackMatcher.find(track, using: searcher) == nil)
        searcher.results = ["a", "b"]
        #expect(await TrackMatcher.find(track, using: searcher) == nil)
    }

    @Test func atMostThreeResultsAreRead() async {
        let searcher = FakeMusicSearcher()
        searcher.results = ["a", "b", "c", "d"]
        _ = await TrackMatcher.find(track, using: searcher)
        #expect(searcher.detailCalls == ["a", "b", "c"])
    }
}

@MainActor
struct YtDlpMusicSearcherTests {
    private let runner = FakeRunner()
    private let tools = DownloadTools(
        ytDlp: URL(fileURLWithPath: "/opt/homebrew/bin/yt-dlp"), ffmpeg: URL(fileURLWithPath: "/opt/homebrew/bin/ffmpeg")
    )

    private func searcher() -> YtDlpMusicSearcher {
        YtDlpMusicSearcher(runner: runner, locate: { [tools] in .success(tools) }, cookieBrowser: { "brave" }, after: { _, _ in })
    }

    @Test func theSearchIsAFlatRunOfTheFirstThreeSongs() async throws {
        let searcher = searcher()
        async let ids = searcher.search("Some Band - Evening Song")
        await drainMain()
        let run = try #require(runner.runs.first)
        #expect(run.arguments.contains("--flat-playlist"))
        #expect(run.arguments.contains("-J"))
        #expect(run.arguments.firstIndex(of: "--playlist-items").map { run.arguments[$0 + 1] } == "1:3")
        #expect(run.arguments.firstIndex(of: "--cookies-from-browser").map { run.arguments[$0 + 1] } == "brave")
        #expect(run.arguments.suffix(2) == ["--", "https://music.youtube.com/search?q=Some%20Band%20-%20Evening%20Song#songs"])
        run.stdout(SpotifyFixtures.search)
        run.exit(0)
        #expect(await ids == ["ytm-aaaa001", "ytm-bbbb002"])
    }

    @Test func theDetailsRunPrintsOneLine() async throws {
        let searcher = searcher()
        async let match = searcher.details("ytm-aaaa001")
        await drainMain()
        let run = try #require(runner.runs.first)
        #expect(run.arguments.contains("--skip-download"))
        #expect(run.arguments.contains("--no-playlist"))
        #expect(run.arguments.suffix(2) == ["--", "https://music.youtube.com/watch?v=ytm-aaaa001"])
        run.stdout(SpotifyFixtures.details)
        run.exit(0)
        #expect(await match?.artist == "Some Band, Guest")
    }

    @Test func aFailedRunGivesNothing() async throws {
        let searcher = searcher()
        async let ids = searcher.search("x")
        await drainMain()
        try #require(runner.runs.first).exit(1)
        #expect(await ids == nil)
    }
}

/// Live: reads a real track and searches YouTube Music. Runs only when
/// `OVERHEAD_LIVE_SPOTIFY_TRACK` holds a track id (pass
/// `TEST_RUNNER_OVERHEAD_LIVE_SPOTIFY_TRACK=<id>` to xcodebuild). No browser cookies.
@MainActor
struct SpotifyLiveSmokeTests {
    nonisolated static let trackID = ProcessInfo.processInfo.environment["OVERHEAD_LIVE_SPOTIFY_TRACK"]

    @Test(.enabled(if: trackID != nil))
    func aRealTrackIsReadAndFound() async throws {
        let id = try #require(Self.trackID)
        let track = try #require(await SpotifyWebReader().track(id))
        let searcher = YtDlpMusicSearcher(cookieBrowser: { nil })
        let ids = try #require(await searcher.search(TrackMatcher.query(for: track)))
        #expect(!ids.isEmpty, "searched \(TrackMatcher.query(for: track))")
    }
}

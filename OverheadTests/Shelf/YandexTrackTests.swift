import Foundation
import Testing
@testable import Overhead

/// A Yandex Music track is found on YouTube Music, as Spotify's are (#52): its title, artist and
/// length come from Yandex, and only the match on the card is downloaded.
@MainActor
struct YandexTrackTests {
    private let answer = """
    {"invocationInfo": {}, "result": [{"id": "4878838", "title": "Evening Song", "version": "Live", "durationMs": 220600,
      "artists": [{"id": 1, "name": "Some Band"}, {"id": 2, "name": "A Guest"}]}]}
    """

    @Test func titleVersionArtistsAndLengthAreRead() {
        #expect(YandexTrackInfo.parse(answer, id: "4878838")
            == StreamedTrack(id: "4878838", title: "Evening Song (Live)", artist: "Some Band, A Guest", duration: 221))
    }

    @Test(arguments: ["", "{}", #"{"result": []}"#, #"{"result": [{"id": "1", "error": "not-found"}]}"#, #"{"error": {"name": "x"}}"#])
    func anAnswerWithNoTrackIsNil(_ json: String) {
        #expect(YandexTrackInfo.parse(json, id: "1") == nil)
    }

    @Test func missingArtistAndLengthStayUnknown() {
        #expect(YandexTrackInfo.parse(#"{"result": [{"title": "Alone"}]}"#, id: "1")
            == StreamedTrack(id: "1", title: "Alone", artist: nil, duration: nil))
    }

    @Test func theReaderAsksForTheTrackWithoutCookies() async {
        let answer = self.answer
        let reader = YandexMusicReader { request in
            #expect(request.url == URL(string: "https://api.music.yandex.net/tracks/4878838"))
            #expect(!request.httpShouldHandleCookies)
            return (Data(answer.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        #expect(await reader.track("4878838")?.artist == "Some Band, A Guest")
    }

    @Test(arguments: ["https://music.yandex.ru/album/540508/track/4878838", "https://music.yandex.ru/track/4878838?utm_source=web"])
    func aTrackCardFindsAndDownloadsItsMatch(_ link: String) async throws {
        let temp = try TempDir()
        let clock = StoreClock(), shell = ContextRecorder(), links = FakeLinks()
        let downloader = FakeDownloaders(), probers = FakeProbers()
        let spotify = FakeSpotifyReader(), yandex = FakeSpotifyReader(), searcher = FakeMusicSearcher()
        yandex.answer = StreamedTrack(id: "4878838", title: "Evening Song", artist: "Some Band", duration: 221)
        searcher.results = ["ytm-aaaa001"]
        searcher.details = ["ytm-aaaa001": MusicMatch(id: "ytm-aaaa001", title: "Evening Song", artist: "Some Band", duration: 221)]
        let module = ShelfModule(
            store: ShelfStore(root: temp.url.appendingPathComponent("Shelf"), now: { clock.now }, bootTime: { clock.bootTime }),
            drags: FakeDragWatcher(), sharing: FakeSharing(), previewer: FakePreviewer(),
            makeDownloader: downloader.make, makeProber: probers.make, links: links,
            spotifyReader: spotify, yandexReader: yandex, musicSearcher: searcher
        )
        module.attach(shell.context)
        links.text = link
        module.pasteLink()
        await module.settle()

        let card = try #require(module.downloads.cards.first)
        #expect(card.site == "Yandex Music")
        #expect(yandex.asked == ["4878838"])
        #expect(spotify.asked.isEmpty)
        #expect(probers.made.isEmpty, "yt-dlp cannot read Yandex Music")
        #expect(searcher.queries == ["Some Band - Evening Song"])
        module.startCard(card.id)
        #expect(downloader.started == [URL(string: "https://music.youtube.com/watch?v=ytm-aaaa001")!])
        #expect(downloader.startedOptions.first?.kind == .audio)
    }
}

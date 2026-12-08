import Foundation
import Testing
@testable import Overhead

@MainActor
final class FakeSpotifyReader: SpotifyTrackReading {
    var answer: SpotifyTrack?
    private(set) var asked: [String] = []

    func track(_ id: String) async -> SpotifyTrack? {
        asked.append(id)
        return answer
    }
}

/// A copied Spotify track: its card finds the song on YouTube Music, shows the match, and
/// downloads that match's audio only after the download button.
@MainActor
struct ShelfModuleSpotifyTests {
    private let temp: TempDir
    private let downloader = FakeDownloaders()
    private let probers = FakeProbers()
    private let links = FakeLinks()
    private let reader = FakeSpotifyReader()
    private let searcher = FakeMusicSearcher()
    private let options = DownloadOptionsStore()
    private let shell = ContextRecorder()
    private let module: ShelfModule
    private let track = "https://open.spotify.com/track/0AbCdEfGhIjKlMnOpQrStU"
    private let match = MusicMatch(id: "ytm-aaaa001", title: "Evening Song", artist: "Some Band", duration: 221)

    init() throws {
        temp = try TempDir()
        let clock = StoreClock()
        module = ShelfModule(
            store: ShelfStore(root: temp.url.appendingPathComponent("Shelf"), now: { clock.now }, bootTime: { clock.bootTime }),
            drags: FakeDragWatcher(), sharing: FakeSharing(), previewer: FakePreviewer(),
            makeDownloader: downloader.make, makeProber: probers.make, links: links, options: options,
            spotifyReader: reader, musicSearcher: searcher
        )
        module.attach(shell.context)
        reader.answer = SpotifyTrack(id: "0AbCdEfGhIjKlMnOpQrStU", title: "Evening Song", artist: "Some Band", duration: 221)
        searcher.results = ["ytm-aaaa001"]
        searcher.details = ["ytm-aaaa001": match]
    }

    private func paste(_ text: String) async {
        links.text = text
        module.pasteLink()
        await module.settle()
    }

    @Test func aCopiedTrackIsOfferedAndItsCardFindsTheMatch() async throws {
        links.peekResult = .text("spotify:track:0AbCdEfGhIjKlMnOpQrStU")
        module.visibilityChanged(.full)
        await module.settle()
        #expect(module.linkOffer?.link == URL(string: track))
        module.downloadOffer()
        let card = try #require(module.downloads.cards.first)
        #expect(card.site == "Spotify")
        #expect(card.options.kind == .audio)
        #expect(module.spotifyCard(card.id) == SpotifyCardState(track: nil, phase: .finding))
        await module.settle()
        #expect(reader.asked == ["0AbCdEfGhIjKlMnOpQrStU"])
        #expect(searcher.queries == ["Some Band - Evening Song"])
        #expect(module.spotifyCard(card.id)?.phase == .found(match))
        #expect(module.spotifyCard(card.id)?.track?.title == "Evening Song")
        // No video metadata run: yt-dlp cannot read Spotify.
        #expect(probers.made.isEmpty)
        #expect(downloader.started.isEmpty)
    }

    @Test func theDownloadButtonSavesTheMatchesAudio() async throws {
        await paste(track)
        let card = try #require(module.downloads.cards.first)
        module.startCard(card.id)
        #expect(downloader.started == [URL(string: "https://music.youtube.com/watch?v=ytm-aaaa001")!])
        #expect(downloader.startedOptions.first?.kind == .audio)
        #expect(downloader.folders == [nil])
    }

    @Test func nothingStartsBeforeTheMatchIsFound() throws {
        links.text = track
        module.pasteLink()
        let card = try #require(module.downloads.cards.first)
        module.startCard(card.id)
        #expect(downloader.started.isEmpty)
        #expect(module.downloads.cards.first?.isChoosing == true)
    }

    @Test func noMatchIsAClearFailureAndNothingStarts() async throws {
        searcher.results = []
        await paste(track)
        let card = try #require(module.downloads.cards.first)
        #expect(module.spotifyCard(card.id)?.phase == .failed(SpotifyCardState.noMatch))
        #expect(SpotifyCardState.noMatch == "Couldn't find this track on YouTube Music")
        module.startCard(card.id)
        #expect(downloader.started.isEmpty)
    }

    @Test func anUnreadableTrackIsAFailureToo() async throws {
        reader.answer = nil
        await paste(track)
        let card = try #require(module.downloads.cards.first)
        #expect(module.spotifyCard(card.id)?.phase == .failed(SpotifyCardState.unreadable))
        #expect(searcher.queries.isEmpty)
    }

    @Test func theKindStaysAudio() async throws {
        await paste(track)
        let card = try #require(module.downloads.cards.first)
        var changed = card.options
        changed.kind = .video
        changed.audioFormat = .mp3
        module.setOptions(card.id, changed)
        #expect(module.downloads.cards.first?.options.kind == .audio)
        #expect(module.downloads.cards.first?.options.audioFormat == .mp3)
        module.startCard(card.id)
        #expect(downloader.startedOptions.first?.audioFormat == .mp3)
        #expect(options.options.kind == .video)
    }

    @Test func aFailedDownloadRetriesTheSameMatch() async throws {
        await paste(track)
        let card = try #require(module.downloads.cards.first)
        module.startCard(card.id)
        downloader.send(.failed(DownloadFailure("Network")))
        module.retry(card.id)
        #expect(downloader.started.count == 2)
        #expect(downloader.started.last == URL(string: "https://music.youtube.com/watch?v=ytm-aaaa001"))
    }

    @Test func albumsAndPlaylistsAreNotOffered() async {
        await paste("https://open.spotify.com/album/1AbCdEfGhIjKlMnOpQrStU")
        #expect(module.downloads.cards.isEmpty)
        #expect(module.problem == SpotifyCardState.notOneTrack)
        await paste("spotify:playlist:1AbCdEfGhIjKlMnOpQrStU")
        #expect(module.downloads.cards.isEmpty)
        #expect(reader.asked.isEmpty)
    }

    @Test func aFragmentStillReadsAsAnAlbum() async {
        await paste("https://open.spotify.com/album/1AbCdEfGhIjKlMnOpQrStU#section")
        #expect(module.downloads.cards.isEmpty)
        #expect(module.problem == SpotifyCardState.notOneTrack)
    }

    @Test func aCancelledDownloadForgetsItsSearch() async throws {
        await paste(track)
        let card = try #require(module.downloads.cards.first)
        module.startCard(card.id)
        downloader.send(.cancelled)
        #expect(module.downloads.cards.isEmpty)
        #expect(module.spotifyCard(card.id) == nil)
    }

    @Test func anExpiredCardForgetsItsSearch() async throws {
        await paste(track)
        let card = try #require(module.downloads.cards.first)
        module.startCard(card.id)
        let file = temp.url.appendingPathComponent("Evening Song.m4a")
        try Data("audio".utf8).write(to: file)
        downloader.send(.finished(file))
        await module.settle()
        #expect(module.spotifyCard(card.id) != nil)
        shell.now = DownloadBoard.finishedStays + 1
        module.visibilityChanged(.full)
        #expect(module.downloads.cards.isEmpty)
        #expect(module.spotifyCard(card.id) == nil)
    }

    @Test func dismissingTheCardForgetsItsSearch() async throws {
        await paste(track)
        let card = try #require(module.downloads.cards.first)
        module.dismissCard(card.id)
        #expect(module.spotifyCard(card.id) == nil)
    }
}

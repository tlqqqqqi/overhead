import Foundation
import Testing
@testable import Overhead

/// On the module: a Yandex Music track's card starts on Audio.
@MainActor
struct ShelfModuleLinkSourcesTests {
    private let temp: TempDir
    private let downloader = FakeDownloaders()
    private let links = FakeLinks()
    private let yandex = FakeSpotifyReader()
    private let searcher = FakeMusicSearcher()
    private let shell = ContextRecorder()
    private let options = DownloadOptionsStore()
    private let module: ShelfModule
    private let track = "https://music.yandex.ru/album/540508/track/4878838"

    init() throws {
        temp = try TempDir()
        let clock = StoreClock()
        module = ShelfModule(
            store: ShelfStore(root: temp.url.appendingPathComponent("Shelf"), now: { clock.now }, bootTime: { clock.bootTime }),
            drags: FakeDragWatcher(), sharing: FakeSharing(), previewer: FakePreviewer(),
            makeDownloader: downloader.make, makeProber: FakeProbers().make, links: links, options: options,
            yandexReader: yandex, musicSearcher: searcher
        )
        module.attach(shell.context)
        yandex.answer = StreamedTrack(id: "4878838", title: "Evening Song", artist: "Some Band", duration: 221)
        searcher.results = ["ytm-aaaa001"]
        searcher.details = ["ytm-aaaa001": MusicMatch(id: "ytm-aaaa001", title: "Evening Song", artist: "Some Band", duration: 221)]
    }

    @Test func aYandexMusicTrackCardStartsOnAudio() throws {
        links.text = track
        module.pasteLink()
        let card = try #require(module.downloads.cards.first)
        #expect(card.isChoosing)
        #expect(card.site == "Yandex Music")
        #expect(card.options.kind == .audio)
    }

    /// The remembered kind stays what the user last chose for a video; the audio format is kept.
    @Test func itsAudioDefaultIsNotRememberedForTheNextVideo() async throws {
        links.text = track
        module.pasteLink()
        await module.settle()
        let card = try #require(module.downloads.cards.first)
        var chosen = card.options
        chosen.audioFormat = .mp3
        module.setOptions(card.id, chosen)
        module.startCard(card.id)
        #expect(downloader.startedOptions.first?.kind == .audio)
        #expect(options.options.kind == .video)
        #expect(options.options.audioFormat == .mp3)
        links.text = "https://youtu.be/Xy12AbCd-34"
        module.pasteLink()
        #expect(module.downloads.cards.first { $0.isChoosing }?.options.kind == .video)
    }
}

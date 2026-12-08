import Foundation
import Testing
@testable import Overhead

/// Saving a pin's files, named after the pin, through a scripted web.
@MainActor
struct PinterestDownloaderTests {
    private let temp: TempDir
    private let http = FakePinterestHTTP()
    private let fallbacks = FakeDownloaders()
    private var events: [DownloadEvent] = []
    private let folder: URL

    init() throws {
        temp = try TempDir()
        folder = temp.url.appendingPathComponent("Downloads", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    private func make() -> PinterestDownloader {
        PinterestDownloader(
            folder: folder, resolver: PinterestResolver(http: http, sleep: FakeSleeper().sleep), http: http,
            makeFallback: { [fallbacks] in fallbacks.make(folder: $0) }
        )
    }

    /// Runs the download to its end and returns its events.
    private func run(_ link: String, _ downloader: PinterestDownloader? = nil) async -> [DownloadEvent] {
        let downloader = downloader ?? make()
        let recorder = EventRecorder()
        downloader.start(URL(string: link)!, options: DownloadOptions(), probe: VideoProbe()) { recorder.events.append($0) }
        await downloader.settle()
        return recorder.events
    }

    private func names() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted()
    }

    private static func ended(_ events: [DownloadEvent]) -> [DownloadEvent] {
        events.filter {
            switch $0 {
            case .progress, .info: false
            default: true
            }
        }
    }

    private func file(_ name: String) -> URL { folder.appendingPathComponent(name) }

    // MARK: one picture

    @Test func anImagePinIsSavedAsItsTitleAndID() async throws {
        http.resource["unauth_react_main_pin"] = [PinterestFixtures.resource(PinterestFixtures.imagePin())]
        http.media["https://i.pinimg.com/originals/d4/f4/7f/lake.jpg"] = 200
        let events = await run("https://www.pinterest.com/pin/123456789012345678/")
        #expect(events.first == .info(VideoInfo(id: "123456789012345678", title: "Lake")))
        #expect(events.contains { if case .progress = $0 { true } else { false } })
        #expect(Self.ended(events) == [.finished(file("Lake - 123456789012345678.jpg"))])
        #expect(names() == ["Lake - 123456789012345678.jpg"])
        let saved = try String(contentsOf: file("Lake - 123456789012345678.jpg"), encoding: .utf8)
        #expect(saved == "https://i.pinimg.com/originals/d4/f4/7f/lake.jpg")
        #expect(fallbacks.started.isEmpty)
    }

    @Test func anUntitledPinIsNamedPinterestAndItsID() async throws {
        http.resource["unauth_react_main_pin"] = [PinterestFixtures.resource(PinterestFixtures.imagePin(id: "42", title: ""))]
        http.media["https://i.pinimg.com/originals/d4/f4/7f/lake.jpg"] = 200
        let events = await run("https://www.pinterest.com/pin/42/")
        #expect(Self.ended(events) == [.finished(file("Pinterest 42.jpg"))])
    }

    @Test func aTakenNameIsNeverOverwritten() async throws {
        try Data("old".utf8).write(to: file("Lake - 123456789012345678.jpg"))
        http.resource["unauth_react_main_pin"] = [PinterestFixtures.resource(PinterestFixtures.imagePin())]
        http.media["https://i.pinimg.com/originals/d4/f4/7f/lake.jpg"] = 200
        let events = await run("https://www.pinterest.com/pin/123456789012345678/")
        #expect(Self.ended(events) == [.finished(file("Lake - 123456789012345678 2.jpg"))])
        #expect(try String(contentsOf: file("Lake - 123456789012345678.jpg"), encoding: .utf8) == "old")
    }

    @Test func aRefusedOriginalIsFetchedUnderItsRealExtension() async throws {
        http.resource["unauth_react_main_pin"] = [PinterestFixtures.resource(
            #"{"id": "9", "title": "Chart", "images": {"orig": {"url": "https://i.pinimg.com/originals/2b/43/4f/x.jpg"}}}"#
        )]
        http.media["https://i.pinimg.com/originals/2b/43/4f/x.jpg"] = 403
        http.media["https://i.pinimg.com/originals/2b/43/4f/x.png"] = 200
        let events = await run("https://www.pinterest.com/pin/9/")
        #expect(Self.ended(events) == [.finished(file("Chart - 9.png"))])
        #expect(http.fetched.map(\.pathExtension) == ["jpg", "png"])
    }

    @Test func aVideoPinsMP4IsFetchedDirectly() async throws {
        http.resource["unauth_react_main_pin"] = [PinterestFixtures.resource(PinterestFixtures.videoPin())]
        http.media["https://v1.pinimg.com/videos/mc/720p/12/83/f0/clip.mp4"] = 200
        let events = await run("https://www.pinterest.com/pin/664281013778109217/")
        #expect(Self.ended(events) == [.finished(file("Origami - 664281013778109217.mp4"))])
        #expect(fallbacks.started.isEmpty)
    }

    // MARK: several files

    @Test func aMultiItemPinSavesEveryFileNumberedInOrder() async throws {
        http.resource["unauth_react_main_pin"] = [PinterestFixtures.resource("""
        {"id": "77", "title": "Trip: day/1", "carousel_data": {"carousel_slots": [
            {"images": {"orig": {"url": "https://i.pinimg.com/originals/1/1/1/one.jpg"}}},
            {"images": {"orig": {"url": "https://i.pinimg.com/originals/2/2/2/two.gif"}}},
            {"videos": {"video_list": {"V_720P": {"url": "https://v1.pinimg.com/videos/three.mp4"}}}}]}}
        """)]
        for url in ["https://i.pinimg.com/originals/1/1/1/one.jpg", "https://i.pinimg.com/originals/2/2/2/two.gif",
                    "https://v1.pinimg.com/videos/three.mp4"] { http.media[url] = 200 }
        let events = await run("https://www.pinterest.com/pin/77/")
        #expect(Self.ended(events) == [
            .saved(file("Trip - day - 1 - 77 - 01.jpg")),
            .saved(file("Trip - day - 1 - 77 - 02.gif")),
            .finished(file("Trip - day - 1 - 77 - 03.mp4")),
        ])
        #expect(names() == ["Trip - day - 1 - 77 - 01.jpg", "Trip - day - 1 - 77 - 02.gif", "Trip - day - 1 - 77 - 03.mp4"])
    }

    @Test func aFileThatFailsInAMultiItemPinLeavesTheOthersSaved() async throws {
        http.resource["unauth_react_main_pin"] = [PinterestFixtures.resource("""
        {"id": "78", "title": "Set", "carousel_data": {"carousel_slots": [
            {"images": {"orig": {"url": "https://i.pinimg.com/originals/1/1/1/one.gif"}}},
            {"images": {"orig": {"url": "https://i.pinimg.com/originals/2/2/2/two.gif"}}}]}}
        """)]
        http.media["https://i.pinimg.com/originals/1/1/1/one.gif"] = 200
        let events = await run("https://www.pinterest.com/pin/78/")
        #expect(Self.ended(events) == [.finished(file("Set - 78 - 01.gif"))])
    }

    // MARK: fallbacks

    @Test func aPinThatCannotBeReadGoesToYtDlpAsItsPinPage() async throws {
        http.resource["unauth_react_main_pin"] = [.init(status: 500, body: "")]
        http.resource["detailed"] = [.init(status: 500, body: "")]
        let downloader = make()
        let recorder = EventRecorder()
        downloader.start(URL(string: "https://ru.pinterest.com/pin/664281013778109217/")!, options: DownloadOptions(), probe: VideoProbe()) {
            recorder.events.append($0)
        }
        await downloader.settle()
        #expect(fallbacks.started == [URL(string: "https://www.pinterest.com/pin/664281013778109217/")!])
        #expect(fallbacks.folders == [folder])
        let saved = file("Origami [664281013778109217].mp4")
        fallbacks.send(.finished(saved))
        #expect(recorder.events.last == .finished(saved))
    }

    @Test func aVideoPinWithNoUsableFileGoesToYtDlp() async throws {
        http.resource["unauth_react_main_pin"] = [PinterestFixtures.resource(
            #"{"id": "5", "title": "x", "images": {"orig": {"url": "https://i.pinimg.com/originals/a.jpg"}}, "videos": {"video_list": {"V_DASH": {"url": "https://v1.pinimg.com/a.mpd"}}}}"#
        )]
        _ = await run("https://www.pinterest.com/pin/5/")
        #expect(fallbacks.started == [URL(string: "https://www.pinterest.com/pin/5/")!])
        #expect(http.fetched.isEmpty)
    }

    @Test func aMissingPinFailsWithoutYtDlp() async throws {
        http.resource["unauth_react_main_pin"] = [PinterestFixtures.notFound]
        http.resource["detailed"] = [PinterestFixtures.notFound]
        let events = await run("https://www.pinterest.com/pin/1/")
        #expect(Self.ended(events) == [.failed(DownloadFailure(PinterestDownloader.notFoundReason))])
        #expect(fallbacks.started.isEmpty)
    }

    @Test func aStreamOnlyVideoIsSavedThroughYtDlpUnderThePinsName() async throws {
        let hls = "https://v1.pinimg.com/videos/iht/hls/4f/x.m3u8"
        http.resource["unauth_react_main_pin"] = [PinterestFixtures.resource(
            #"{"id": "33", "title": "Loop", "videos": {"video_list": {"V_HLSV3_MOBILE": {"url": "\#(hls)"}}}}"#
        )]
        let downloader = make()
        let recorder = EventRecorder()
        downloader.start(URL(string: "https://www.pinterest.com/pin/33/")!, options: DownloadOptions(), probe: VideoProbe()) {
            recorder.events.append($0)
        }
        for _ in 0..<200 where fallbacks.running.isEmpty { await Task.yield() }
        #expect(fallbacks.started == [URL(string: hls)!])
        let job = try #require(fallbacks.folders.first ?? nil)
        #expect(job.deletingLastPathComponent().standardizedFileURL == folder.standardizedFileURL)
        let made = job.appendingPathComponent("x [x].mp4")
        try Data("video".utf8).write(to: made)
        fallbacks.send(.finished(made))
        await downloader.settle()
        #expect(Self.ended(recorder.events) == [.finished(file("Loop - 33.mp4"))])
        #expect(names() == ["Loop - 33.mp4"])
    }

    // MARK: links and cancel

    @Test func aShortLinkIsResolvedFirst() async throws {
        http.redirects[URL(string: "https://pin.it/Ab3dE5f")!] = URL(string: "https://www.pinterest.co.uk/pin/123456789012345678/sent/")!
        http.resource["unauth_react_main_pin"] = [PinterestFixtures.resource(PinterestFixtures.imagePin())]
        http.media["https://i.pinimg.com/originals/d4/f4/7f/lake.jpg"] = 200
        let events = await run("https://pin.it/Ab3dE5f")
        #expect(Self.ended(events) == [.finished(file("Lake - 123456789012345678.jpg"))])
    }

    @Test func aShortLinkThatLeadsNowhereFails() async throws {
        let events = await run("https://pin.it/broken")
        #expect(Self.ended(events) == [.failed(DownloadFailure(PinterestDownloader.notAPinReason))])
    }

    @Test func cancellingEndsAsCancelledAndLeavesNoFile() async throws {
        http.resource["unauth_react_main_pin"] = [PinterestFixtures.resource(PinterestFixtures.imagePin())]
        http.media["https://i.pinimg.com/originals/d4/f4/7f/lake.jpg"] = 200
        let downloader = make()
        let recorder = EventRecorder()
        downloader.start(URL(string: "https://www.pinterest.com/pin/123456789012345678/")!, options: DownloadOptions(), probe: VideoProbe()) {
            recorder.events.append($0)
        }
        #expect(downloader.isRunning)
        downloader.cancel()
        await downloader.settle()
        #expect(Self.ended(recorder.events) == [.cancelled])
        #expect(names().isEmpty)
        #expect(!downloader.isRunning)
    }

    // MARK: names

    @Test func namesFollowTheShelfsSanitising() {
        #expect(PinterestNames.base(title: "Lake", pinID: "1", index: 0, count: 1) == "Lake - 1")
        #expect(PinterestNames.base(title: "  ", pinID: "1", index: 0, count: 1) == "Pinterest 1")
        #expect(PinterestNames.base(title: "", pinID: "1", index: 1, count: 12) == "Pinterest 1 - 02")
        #expect(PinterestNames.base(title: ".hidden\nname", pinID: "1", index: 0, count: 1) == "hidden name - 1")
        #expect(PinterestNames.base(title: "a:b\\c", pinID: "1", index: 0, count: 1) == "a - b - c - 1")
        let long = PinterestNames.base(title: String(repeating: "я", count: 300), pinID: "123", index: 2, count: 3)
        #expect(long.utf8.count <= 200)
        #expect(long.hasSuffix(" - 123 - 03"))
    }

    @Test func theExtensionFollowsTheSavedURL() {
        #expect(PinterestNames.fileExtension(URL(string: "https://i.pinimg.com/originals/a.PNG")!, kind: .image) == "png")
        #expect(PinterestNames.fileExtension(URL(string: "https://i.pinimg.com/originals/a")!, kind: .image) == "jpg")
        #expect(PinterestNames.fileExtension(URL(string: "https://v1.pinimg.com/videos/a")!, kind: .video) == "mp4")
    }
}

@MainActor
final class EventRecorder {
    var events: [DownloadEvent] = []
}

import Foundation
import Testing
@testable import Overhead

/// The metadata run that starts with a choosing card: the video's real heights for the
/// quality picker and its subtitle track, read once while the user chooses.
@MainActor
struct ShelfModuleQualityTests {
    private let temp: TempDir
    private let downloader = FakeDownloaders()
    private let probers = FakeProbers()
    private let links = FakeLinks()
    private let shell = ContextRecorder()
    private let options = DownloadOptionsStore()
    private let module: ShelfModule

    private let formats = VideoFormats(heights: [
        HeightChoice(height: 2160, codec: .vp9),
        HeightChoice(height: 1080, codec: .avc1),
        HeightChoice(height: 360, codec: .avc1),
    ])
    private let track = SubtitleTrack(code: "en-orig", automatic: true)

    init() throws {
        temp = try TempDir()
        probers.holds = true
        module = ShelfModule(
            store: ShelfStore(root: temp.url.appendingPathComponent("Shelf")),
            drags: FakeDragWatcher(), sharing: FakeSharing(), previewer: FakePreviewer(),
            makeDownloader: downloader.make, makeProber: probers.make, links: links, options: options
        )
        module.attach(shell.context)
    }

    private var card: DownloadCard? { module.downloads.cards.first }

    @Test func aChoosingCardStartsOneCheckAndOffersAutoUntilItAnswers() throws {
        links.text = "https://example.com/v"
        module.pasteLink()
        module.pasteLink()
        #expect(probers.made.count == 1)
        #expect(probers.made.first?.link == URL(string: "https://example.com/v")!)
        #expect(card?.qualityChoices == [.auto])
        probers.made[0].finish(VideoProbe(subtitleTrack: track, formats: formats))
        #expect(card?.qualityChoices == [.auto, .height(2160), .height(1080), .height(360)])
    }

    @Test func aFailedCheckFallsBackToTheFixedChoices() {
        links.text = "https://example.com/v"
        module.pasteLink()
        probers.made[0].finish(VideoProbe())
        #expect(card?.qualityChoices == VideoFormats.fallbackChoices)
    }

    @Test func downloadAfterTheCheckUsesItsAnswerWithoutASecondRun() throws {
        links.text = "https://example.com/v"
        module.pasteLink()
        let answer = VideoProbe(subtitleTrack: track, formats: formats)
        probers.made[0].finish(answer)
        module.startChoosing()
        #expect(probers.made.count == 1)
        #expect(downloader.probes == [answer])
    }

    @Test func downloadDuringTheCheckWaitsForItThenStarts() throws {
        links.text = "https://example.com/v"
        module.pasteLink()
        module.startChoosing()
        #expect(card?.isRunning == true)
        #expect(downloader.started.isEmpty)
        let answer = VideoProbe(subtitleTrack: track, formats: formats)
        probers.made[0].finish(answer)
        #expect(downloader.probes == [answer])
    }

    @Test func cancelWhileWaitingForTheCheckStopsItAndRecordsTheCancel() throws {
        links.text = "https://example.com/v"
        module.pasteLink()
        module.startChoosing()
        module.cancelDownload(try #require(card).id)
        #expect(probers.made[0].cancelled)
        #expect(module.downloads.cards.isEmpty)
        #expect(module.history.first?.result == .cancelled)
        #expect(downloader.started.isEmpty)
    }

    @Test func dismissingAChoosingCardStopsItsCheck() throws {
        links.text = "https://example.com/v"
        module.pasteLink()
        module.dismissCard(try #require(card).id)
        #expect(probers.made[0].cancelled)
    }

    @Test func aRememberedHeightTheVideoLacksBecomesAuto() {
        options.options = DownloadOptions(quality: .height(1440))
        links.text = "https://example.com/v"
        module.pasteLink()
        probers.made[0].finish(VideoProbe(formats: formats))
        #expect(card?.options.quality == .auto)
    }

    @Test func aRememberedHeightTheVideoHasStaysChosen() {
        options.options = DownloadOptions(quality: .height(1080))
        links.text = "https://example.com/v"
        module.pasteLink()
        probers.made[0].finish(VideoProbe(formats: formats))
        #expect(card?.options.quality == .height(1080))
    }
}

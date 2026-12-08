import Foundation
import Testing
@testable import Overhead

/// When a download or conversion lacks yt-dlp or ffmpeg, the Shelf offers to fetch
/// them; once they are in, the action that needed them runs again.
@MainActor
struct ShelfModuleToolsTests {
    private let temp: TempDir
    private let downloaders = FakeDownloaders()
    private let links = FakeLinks()
    private let shell = ContextRecorder()
    private let installs = InstallLog()
    private let tools: ToolSetup
    private let module: ShelfModule

    /// The installs the fake setup ran.
    final class InstallLog: @unchecked Sendable {
        var names: [[String]] = []
    }

    private static let manifest = ToolManifest(tools: ["yt-dlp", "ffmpeg", "ffprobe"].map {
        ToolBuild(name: $0, version: "1", url: URL(string: "https://tools.example/\($0)")!,
                  sha256: String(repeating: "0", count: 64), size: 30_000_000)
    })

    init() throws {
        temp = try TempDir()
        let installs = installs
        tools = ToolSetup(manifest: Self.manifest, missing: { $0 == .download ? ["yt-dlp", "ffmpeg", "ffprobe"] : ["ffmpeg", "ffprobe"] }) { builds, _ in
            installs.names.append(builds.map(\.name))
        }
        module = Self.makeModule(temp: temp, downloaders: downloaders, links: links, tools: tools,
                                 catalogue: ConvertCatalogue(), shell: shell)
    }

    private static func makeModule(
        temp: TempDir, downloaders: FakeDownloaders, links: FakeLinks, tools: ToolSetup, catalogue: ConvertCatalogue,
        shell: ContextRecorder
    ) -> ShelfModule {
        let clock = StoreClock()
        let module = ShelfModule(
            store: ShelfStore(root: temp.url.appendingPathComponent("Shelf"), now: { clock.now }, bootTime: { clock.bootTime }),
            drags: FakeDragWatcher(), sharing: FakeSharing(), previewer: FakePreviewer(),
            makeDownloader: downloaders.make, makeProber: FakeProbers().make,
            makePlaylistProber: FakePlaylistProbers().make,
            downloadsFolder: temp.url.appendingPathComponent("Downloads", isDirectory: true), links: links,
            opener: FakeOpener(),
            convert: ConvertSetup(
                catalogue: catalogue,
                backends: ConversionBackends(
                    image: FakeImageConverter(), pdf: FakePDFTool(), media: FakeMediaConverter(), archive: FakeArchiver(),
                    office: FakeOfficeExporter()
                ),
                ledger: temp.url.appendingPathComponent("Convert", isDirectory: true)
            ),
            tools: tools
        )
        module.attach(shell.context)
        return module
    }

    private func startWithoutTools() {
        downloaders.missingTools = "Install yt-dlp and ffmpeg: brew install yt-dlp ffmpeg"
        links.text = "https://example.com/v"
        module.pasteAndStart()
    }

    @Test func aDownloadWithoutToolsOffersThem() {
        let height = module.cardsHeight
        startWithoutTools()
        #expect(module.tools.phase == .offered)
        #expect(module.tools.offerText == "Downloads need two free tools, yt-dlp and ffmpeg (about 90 MB). Download them?")
        #expect(module.downloads.cards.first?.failure != nil)
        // The offer is one more card row.
        #expect(module.cardsHeight == height + ShelfModule.cardRowHeight * 2)
    }

    @Test func installedToolsRunTheDownloadAgain() async {
        startWithoutTools()
        downloaders.missingTools = nil
        module.tools.accept()
        await module.tools.running?.value
        #expect(installs.names == [["yt-dlp", "ffmpeg", "ffprobe"]])
        #expect(downloaders.started.count == 2)
        #expect(module.downloads.cards.first?.isRunning == true)
        #expect(module.tools.phase == .hidden)
    }

    @Test func notNowLeavesTheFailedCard() {
        startWithoutTools()
        module.tools.decline()
        #expect(module.tools.phase == .hidden)
        #expect(module.downloads.cards.first?.failure?.reason == "Install yt-dlp and ffmpeg: brew install yt-dlp ffmpeg")
        #expect(downloaders.started.count == 1)
    }

    @Test func anMP4ConversionWithoutFFmpegOffersIt() throws {
        links.text = "https://example.com/v"
        module.pasteAndStart()
        try #require(downloaders.made.count == 1)
        downloaders.made[0].send(.failed(DownloadFailure(MP4Conversion.missingTools)))
        #expect(module.tools.phase == .offered)
    }

    @Test func anOrdinaryFailureOffersNothing() throws {
        links.text = "https://example.com/v"
        module.pasteAndStart()
        try #require(downloaders.made.count == 1)
        downloaders.made[0].send(.failed(DownloadFailure("Video unavailable")))
        #expect(module.tools.phase == .hidden)
    }

    @Test func thePickerOffersFFmpegWhenMediaActionsAreMissing() async throws {
        let module = Self.makeModule(
            temp: temp, downloaders: downloaders, links: links, tools: tools,
            catalogue: ConvertCatalogue(isAvailable: { $0 != .ffmpeg }), shell: shell
        )
        let clip = temp.url.appendingPathComponent("clip.mov")
        try Data("movie".utf8).write(to: clip)
        #expect(module.convertHeld([clip]))
        #expect(module.convertNeedsTools)
        module.downloadConvertTools()
        await module.tools.running?.value
        #expect(installs.names == [["ffmpeg", "ffprobe"]])
    }

    @Test func thePickerOffersNothingWhenFFmpegIsThere() throws {
        let clip = temp.url.appendingPathComponent("clip.mov")
        try Data("movie".utf8).write(to: clip)
        module.convertHeld([clip])
        #expect(!module.convertNeedsTools)
    }

    @Test func thePickerButtonNamesEveryToolAPendingDownloadOfferFetches() {
        #expect(ConvertToolOffer(tools).button == "Download ffmpeg")
        startWithoutTools()
        let offer = ConvertToolOffer(tools)
        #expect(offer.button == "Download yt-dlp and ffmpeg")
        tools.accept()
        #expect(ConvertToolOffer(tools).note.hasPrefix("Downloading yt-dlp and ffmpeg"))
    }
}

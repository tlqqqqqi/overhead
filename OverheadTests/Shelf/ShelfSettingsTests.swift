import AppKit
import Foundation
import SwiftUI
import Testing
@testable import Overhead

/// The Shelf in Settings: its live states and peeks are notices, "not in use"
/// stops only optional work, and its page holds the parallel-download limit and the folder
/// downloads and conversion results are saved in.
@MainActor
struct ShelfSettingsTests {
    private let temp: TempDir
    private let downloads: URL
    private let downloader = FakeDownloaders()
    private let playlists = FakePlaylistProbers()
    private let drags = FakeDragWatcher()
    private let links = FakeLinks()
    private let checkers = FakeLinkCheckers()
    private let converter = FakeImageConverter()

    init() throws {
        temp = try TempDir()
        downloads = temp.url.appendingPathComponent("Downloads", isDirectory: true)
        try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
    }

    private func makeModule() -> ShelfModule {
        let clock = StoreClock()
        let suite = "ShelfSettingsTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return ShelfModule(
            store: ShelfStore(root: temp.url.appendingPathComponent("Shelf"), now: { clock.now }, bootTime: { clock.bootTime }),
            drags: drags, sharing: FakeSharing(), previewer: FakePreviewer(),
            makeDownloader: downloader.make, makeProber: FakeProbers().make, makePlaylistProber: playlists.make,
            downloadsFolder: downloads, links: links, opener: FakeOpener(), options: DownloadOptionsStore(),
            convert: ConvertSetup(
                catalogue: ConvertCatalogue(defaults: defaults),
                backends: ConversionBackends(
                    image: converter, pdf: FakePDFTool(), media: FakeMediaConverter(),
                    archive: FakeArchiver(), office: FakeOfficeExporter()
                ),
                ledger: temp.url.appendingPathComponent("Convert", isDirectory: true)
            ),
            makeLinkChecker: checkers.make
        )
    }

    private func attached(_ shell: SettingsRecorder = SettingsRecorder()) -> (ShelfModule, SettingsRecorder) {
        let module = makeModule()
        module.attach(shell.context)
        module.usageChanged(true)
        return (module, shell)
    }

    private func startDownload(_ module: ShelfModule, _ n: Int) {
        links.text = "https://example.com/v\(n)"
        module.pasteAndStart()
    }

    private func picture(_ name: String = "photo.png") throws -> URL {
        try temp.file(name, bytes: 100, in: "Pictures")
    }

    private func folder(_ name: String) throws -> URL {
        let url = temp.url.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    // MARK: Notices

    @Test func itDeclaresItsLiveStatesAndEveryPeekKind() {
        let notices = makeModule().notices
        #expect(notices.map(\.id) == [
            "shelf.download", "shelf.conversion", "shelf.downloaded", "shelf.downloadFailed",
            "shelf.converted", "shelf.conversionFailed",
        ])
        #expect(notices.map(\.kind) == [.live, .live, .peek, .peek, .peek, .peek])
        #expect(notices.allSatisfy { $0.defaultOn }, "defaults keep today's behaviour")
    }

    @Test func theLiveItemsCarryTheirNotices() async throws {
        let (module, _) = attached()
        startDownload(module, 1)
        converter.holds = true
        module.convert([try picture()], action: .pngToJPG, origin: .dropped)
        await waitUntil { !converter.held.isEmpty }
        let notices = Dictionary(uniqueKeysWithValues: module.liveItems.map { ($0.feature.kind, $0.notice) })
        #expect(notices[.download] == "shelf.download")
        #expect(notices[.conversion] == "shelf.conversion")
        converter.releaseAll()
        await module.settle()
    }

    @Test func downloadPeeksCarryTheirNotices() throws {
        let (module, shell) = attached()
        startDownload(module, 1)
        downloader.send(.finished(downloads.appendingPathComponent("clip.mp4")))
        startDownload(module, 2)
        downloader.send(.failed(DownloadFailure("No video here")))
        #expect(shell.peeks.map(\.notice) == ["shelf.downloaded", "shelf.downloadFailed"])
    }

    @Test func conversionPeeksCarryTheirNotices() async throws {
        let (module, shell) = attached()
        module.convert([try picture("a.png")], action: .pngToJPG, origin: .dropped)
        await module.settle()
        converter.outcome = .fail("The image could not be read")
        module.convert([try picture("b.png")], action: .pngToJPG, origin: .dropped)
        await module.settle()
        #expect(shell.peeks.map(\.notice) == ["shelf.converted", "shelf.conversionFailed"])
    }

    @Test func theHostDropsTheDownloadShoulderWhenItsNoticeIsOff() {
        let settings = SettingsStore(backend: InMemorySettingsBackend())
        let module = makeModule()
        let rig = HostRig([module], settings: settings)
        startDownload(module, 1)
        #expect(rig.controller.live != .empty)
        settings.setNotice("shelf.download", on: false)
        #expect(rig.controller.live == .empty)
    }

    @Test func theHostDropsTheFinishPeekWhenItsNoticeIsOffButKeepsTheFailure() {
        let settings = SettingsStore(backend: InMemorySettingsBackend())
        settings.setNotice("shelf.downloaded", on: false)
        let module = makeModule()
        let rig = HostRig([module], settings: settings)
        startDownload(module, 1)
        downloader.send(.finished(downloads.appendingPathComponent("clip.mp4")))
        #expect(rig.peek == nil)
        startDownload(module, 2)
        downloader.send(.failed(DownloadFailure("No video here")))
        #expect(rig.peek?.text == "Download failed")
    }

    // MARK: Parallel downloads

    @Test func theLimitDefaultsToThreeAndReachesTheBoard() {
        let (module, shell) = attached()
        #expect(module.parallelDownloads == DownloadBoard.maxRunning)
        module.parallelDownloads = 1
        #expect(shell.settings.int(ShelfModule.parallelDownloadsKey) == 1)
        startDownload(module, 1)
        startDownload(module, 2)
        #expect(downloader.started.count == 1)
        #expect(module.downloads.cards.count(where: \.isQueued) == 1)
    }

    @Test func aLimitSetInSettingsAppliesToTheNextDownload() {
        let (module, shell) = attached()
        shell.settings.set(ShelfModule.parallelDownloadsKey, .int(2))
        for n in 1...3 { startDownload(module, n) }
        #expect(downloader.started.count == 2)
    }

    @Test func loweringTheLimitLeavesRunningDownloadsRunningAndOnlyQueuesNewOnes() {
        let (module, _) = attached()
        for n in 1...3 { startDownload(module, n) }
        #expect(downloader.running.count == 3)
        module.parallelDownloads = 1
        #expect(downloader.running.count == 3, "running jobs keep running")
        #expect(downloader.cancels == 0)
        startDownload(module, 4)
        #expect(downloader.started.count == 3)
        downloader.running[0].send(.finished(downloads.appendingPathComponent("one.mp4")))
        #expect(downloader.started.count == 3, "two still run, over the new limit of one")
        downloader.running[0].send(.finished(downloads.appendingPathComponent("two.mp4")))
        downloader.running[0].send(.finished(downloads.appendingPathComponent("three.mp4")))
        #expect(downloader.started.count == 4)
    }

    @Test func raisingTheLimitStartsQueuedDownloads() {
        let (module, _) = attached()
        module.parallelDownloads = 1
        for n in 1...3 { startDownload(module, n) }
        #expect(downloader.started.count == 1)
        module.parallelDownloads = 3
        #expect(downloader.started.count == 3)
    }

    @Test func theBoardHonoursItsLimit() {
        var board = DownloadBoard()
        board.limit = 2
        for n in 1...3 { board.start(URL(string: "https://example.com/\(n)")!, now: 0) }
        #expect(board.runningCards.count == 2)
        board.limit = 1
        #expect(board.promote().isEmpty)
        #expect(board.runningCards.count == 2)
    }

    // MARK: The folder

    @Test func withNoChoiceDownloadsAndResultsGoToDownloads() async throws {
        let (module, _) = attached()
        #expect(module.saveFolder.standardizedFileURL == downloads.standardizedFileURL)
        startDownload(module, 1)
        #expect(downloader.folders == [nil])
        module.convert([try picture()], action: .pngToJPG, origin: .dropped)
        await module.settle()
        #expect(module.conversions.board.jobs.first?.destination.standardizedFileURL == downloads.standardizedFileURL)
    }

    @Test func theChosenFolderReachesDownloadsAndConversions() async throws {
        let (module, shell) = attached()
        let chosen = try folder("Saved")
        module.saveFolderPath = chosen.path
        #expect(shell.settings.string(ShelfModule.saveFolderKey) == chosen.path)
        startDownload(module, 1)
        #expect(downloader.folders.map { $0?.standardizedFileURL } == [chosen.standardizedFileURL])
        module.convert([try picture()], action: .pngToJPG, origin: .dropped)
        await module.settle()
        #expect(FileManager.default.fileExists(atPath: chosen.appendingPathComponent("photo (JPG).jpg").path))
        #expect(!FileManager.default.fileExists(atPath: downloads.appendingPathComponent("photo (JPG).jpg").path))
    }

    @Test func aPlaylistFolderIsMadeInTheChosenFolder() throws {
        let (module, _) = attached()
        let chosen = try folder("Saved")
        module.saveFolderPath = chosen.path
        links.text = "https://www.youtube.com/playlist?list=PLa"
        module.pasteLink()
        let id = try #require(module.downloads.cards.first?.id)
        try #require(playlists.made.first).finish(.ready(PlaylistInfo(
            id: "PLa", title: "Talks", thumbnail: nil,
            entries: [PlaylistEntry(id: "PLa-v1", title: "Video 1")], unavailable: 0
        )))
        module.startCard(id)
        let made = chosen.appendingPathComponent("Talks [PLa]", isDirectory: true)
        #expect(FileManager.default.fileExists(atPath: made.path))
        #expect(downloader.folders.map { $0?.standardizedFileURL } == [made.standardizedFileURL])
    }

    @Test func aChangeAppliesToTheNextJobOnly() async throws {
        let (module, _) = attached()
        let first = try folder("First")
        let second = try folder("Second")
        module.saveFolderPath = first.path
        converter.holds = true
        module.convert([try picture("a.png")], action: .pngToJPG, origin: .dropped)
        await waitUntil { !converter.held.isEmpty }
        module.saveFolderPath = second.path
        converter.holds = false
        module.convert([try picture("b.png")], action: .pngToJPG, origin: .dropped)
        converter.releaseAll()
        await module.settle()
        #expect(FileManager.default.fileExists(atPath: first.appendingPathComponent("a (JPG).jpg").path))
        #expect(FileManager.default.fileExists(atPath: second.appendingPathComponent("b (JPG).jpg").path))
    }

    @Test func aMissingFolderFallsBackToDownloads() async throws {
        let (module, _) = attached()
        let gone = temp.url.appendingPathComponent("Gone", isDirectory: true)
        module.saveFolderPath = gone.path
        #expect(module.saveFolder.standardizedFileURL == downloads.standardizedFileURL)
        startDownload(module, 1)
        #expect(downloader.folders == [nil])
        module.convert([try picture()], action: .pngToJPG, origin: .dropped)
        await module.settle()
        #expect(FileManager.default.fileExists(atPath: downloads.appendingPathComponent("photo (JPG).jpg").path))
        #expect(!FileManager.default.fileExists(atPath: gone.path))
    }

    @Test func resettingTheFolderRemovesTheValue() throws {
        let (module, shell) = attached()
        module.saveFolderPath = try folder("Saved").path
        module.saveFolderPath = nil
        #expect(shell.settings.value(ShelfModule.saveFolderKey) == nil)
        #expect(module.saveFolder.standardizedFileURL == downloads.standardizedFileURL)
    }

    // MARK: Not in use

    @Test func notInUseStopsTheDragWatcherAndTheLinkCheckButNotDownloads() async throws {
        let (module, shell) = attached()
        #expect(drags.isRunning)
        startDownload(module, 1)
        module.usageChanged(false)
        #expect(!drags.isRunning)
        #expect(downloader.cancels == 0)
        #expect(downloader.running.count == 1, "a download in flight is owed work")
        downloader.send(.finished(downloads.appendingPathComponent("clip.mp4")))
        #expect(shell.peeks.map(\.text) == ["Downloaded clip.mp4"])

        // No clipboard check while not in use.
        links.peekResult = .text("https://x.com/someone/status/1")
        links.changeCount = 5
        module.visibilityChanged(.glance)
        await module.settle()
        #expect(links.peeks == 0)
        #expect(checkers.made.isEmpty)
    }

    @Test func aConversionInFlightGoesOnWhileNotInUse() async throws {
        let (module, shell) = attached()
        converter.holds = true
        module.convert([try picture()], action: .pngToJPG, origin: .dropped)
        await waitUntil { !converter.held.isEmpty }
        module.usageChanged(false)
        converter.releaseAll()
        await module.settle()
        #expect(shell.peeks.map(\.text) == ["Converted to JPG"])
    }

    @Test func stoppingCancelsAPendingLinkCheck() async throws {
        let (module, _) = attached()
        links.peekResult = .text("https://x.com/someone/status/1")
        links.changeCount = 1
        module.visibilityChanged(.full)
        await module.settle()
        let checker = try #require(checkers.made.first)
        module.usageChanged(false)
        #expect(checker.cancelled)
        checker.finish(true)
        #expect(module.linkOffer == nil)
    }

    @Test func resumingIsIdempotentAndSilent() {
        let (module, shell) = attached()
        module.usageChanged(false)
        module.usageChanged(false)
        module.usageChanged(true)
        module.usageChanged(true)
        #expect(drags.isRunning)
        #expect(shell.peeks.isEmpty)
        drags.send(.started)
        #expect(module.isDragActive)
    }

    // MARK: Page

    @Test func itHasASettingsPage() {
        let (module, _) = attached()
        #expect(module.settingsContent != nil)
    }
}

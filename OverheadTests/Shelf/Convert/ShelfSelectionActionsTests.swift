import Foundation
import Testing
@testable import Overhead

/// Compress, Zip and Unzip on the shelf's selection. Each starts one conversion job
/// (Zip one for the whole selection), owned by the shelf, saved to the results folder, shown
/// with the usual card, ring and peek.
@MainActor
struct ShelfSelectionActionsTests {
    private let temp: TempDir
    private let downloads: URL
    private let shell = ContextRecorder()
    private let module: ShelfModule
    /// Counts the catalogue's backend checks: one per matching action per scan.
    private let checks = Counter()

    init() throws {
        temp = try TempDir()
        downloads = temp.url.appendingPathComponent("Downloads", isDirectory: true)
        try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
        let clock = StoreClock()
        module = ShelfModule(
            store: ShelfStore(root: temp.url.appendingPathComponent("Shelf"), now: { clock.now }, bootTime: { clock.bootTime }),
            drags: FakeDragWatcher(), sharing: FakeSharing(), previewer: FakePreviewer(),
            makeDownloader: FakeDownloaders().make, makeProber: FakeProbers().make,
            makePlaylistProber: FakePlaylistProbers().make, downloadsFolder: downloads, links: FakeLinks(),
            opener: FakeOpener(),
            convert: ConvertSetup(
                catalogue: ConvertCatalogue(isAvailable: { [checks] _ in checks.count += 1; return true }),
                backends: ConversionBackends(
                    image: FakeImageConverter(), pdf: FakePDFTool(), media: FakeMediaConverter(),
                    archive: FakeArchiver(), office: FakeOfficeExporter()
                ),
                ledger: temp.url.appendingPathComponent("Convert", isDirectory: true)
            )
        )
        module.attach(shell.context)
    }

    /// Parks files on the shelf and selects them, returning their shelf copies in shelf order.
    @discardableResult
    private func park(_ names: [String]) async throws -> [URL] {
        let originals = try names.map { try temp.file($0, bytes: 2000, in: "Desktop") }
        await module.drop(originals)
        await module.settle()
        for item in module.items { module.select(item.id) }
        return module.items.map(module.fileURL(of:))
    }

    @Test func nothingSelectedOffersNothing() async throws {
        await module.drop([try temp.file("photo.png", in: "Desktop")])
        await module.settle()
        #expect(module.selectionActions.isEmpty)
    }

    @Test func aPhotoOffersCompressAndZip() async throws {
        try await park(["photo.png"])
        #expect(module.selectionActions == [.compressPNG, .zip])
    }

    @Test func aZipOffersZipAndUnzip() async throws {
        try await park(["math.zip"])
        #expect(module.selectionActions == [.zip, .unzip])
    }

    @Test func compressStartsOneShelfJobSavedToDownloads() async throws {
        let copies = try await park(["photo.png"])

        module.runOnSelection(.compressPNG)

        let job = try #require(module.conversions.board.jobs.first)
        #expect(module.conversions.board.jobs.count == 1)
        #expect(job.action == .compressPNG)
        #expect(job.owner == .shelf)
        #expect(job.inputs == copies)
        #expect(job.destination.standardizedFileURL == downloads.standardizedFileURL)
        await module.settle()
    }

    @Test func zipTakesTheWholeSelectionInOneJob() async throws {
        let copies = try await park(["a.txt", "b.png"])

        module.runOnSelection(.zip)
        await module.settle()

        #expect(module.conversions.board.jobs.map(\.action) == [.zip])
        #expect(Set(try #require(module.conversions.board.jobs.first).inputs) == Set(copies))
        #expect(module.selection.isEmpty)
        #expect(shell.peeks.last?.text == "Zipped")
    }

    @Test func unzipStartsOneJobForTheZip() async throws {
        let copies = try await park(["math.zip"])

        module.runOnSelection(.unzip)

        #expect(module.conversions.board.jobs.map(\.action) == [.unzip])
        #expect(module.conversions.board.jobs.first?.inputs == copies)
        await module.settle()
    }

    @Test func anActionTheSelectionDoesNotOfferStartsNothing() async throws {
        try await park(["photo.png"])

        module.runOnSelection(.unzip)

        #expect(module.conversions.board.jobs.isEmpty)
        #expect(!module.selection.isEmpty)
    }

    @Test func theSelectionsActionsComeFromOneScanOfTheCatalogue() async throws {
        let copies = try await park(["photo.png"])
        checks.count = 0
        _ = module.conversions.catalogue.actions(for: copies)
        let oneScan = checks.count
        #expect(oneScan > 0)

        checks.count = 0
        #expect(module.selectionActions == [.compressPNG, .zip])
        #expect(checks.count == oneScan)
    }
}

final class Counter: @unchecked Sendable {
    var count = 0
}

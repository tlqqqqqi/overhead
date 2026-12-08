import Foundation
import Testing
@testable import Overhead

@MainActor
struct ShelfModuleConvertTests {
    private let temp: TempDir
    private let converter = FakeImageConverter()
    private let pdf = FakePDFTool()
    private let media = FakeMediaConverter()
    private let archive = FakeArchiver()
    private let shell = ContextRecorder()
    private let opener = FakeOpener()
    private let downloads: URL
    private let ledger: URL
    private let pictures: URL
    private let suite = "ShelfModuleConvertTests-\(UUID().uuidString)"

    init() throws {
        temp = try TempDir()
        downloads = temp.url.appendingPathComponent("Downloads", isDirectory: true)
        ledger = temp.url.appendingPathComponent("Convert", isDirectory: true)
        pictures = temp.url.appendingPathComponent("Pictures", isDirectory: true)
        for folder in [downloads, pictures] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
    }

    private func makeModule(shelf: (any ShelfLinking)? = nil, results: URL? = nil) -> (ShelfModule, ShelfStore) {
        let clock = StoreClock()
        let store = ShelfStore(root: temp.url.appendingPathComponent("Shelf"), now: { clock.now }, bootTime: { clock.bootTime })
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        let module = ShelfModule(
            store: store, drags: FakeDragWatcher(), sharing: FakeSharing(), previewer: FakePreviewer(),
            makeDownloader: FakeDownloaders().make, makeProber: FakeProbers().make,
            makePlaylistProber: FakePlaylistProbers().make, downloadsFolder: downloads, links: FakeLinks(),
            opener: opener,
            convert: ConvertSetup(
                catalogue: ConvertCatalogue(defaults: defaults),
                backends: ConversionBackends(
                    image: converter, pdf: pdf, media: media, archive: archive, office: FakeOfficeExporter()
                ),
                ledger: ledger,
                shelf: shelf,
                results: results
            )
        )
        module.attach(shell.context)
        return (module, store)
    }

    private func picture(_ name: String = "photo.png", in folder: URL? = nil) throws -> URL {
        let url = (folder ?? pictures).appendingPathComponent(name)
        try Data("original".utf8).write(to: url)
        return url
    }

    private func hidden(in folder: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { $0.hasPrefix(".") }
    }

    /// every result goes to Downloads, a file dropped straight on Convert too.
    @Test func aDroppedFileIsSavedToDownloadsAndLinkedOnTheShelf() async throws {
        let (module, store) = makeModule()
        let original = try picture()
        module.convert([original], action: .pngToJPG, origin: .dropped)
        await module.settle()

        let saved = downloads.appendingPathComponent("photo (JPG).jpg")
        #expect(try FileManager.default.contentsOfDirectory(atPath: pictures.path) == ["photo.png"])
        #expect(FileManager.default.fileExists(atPath: saved.path))
        #expect(try String(contentsOf: original, encoding: .utf8) == "original")
        let job = try #require(module.conversions.board.jobs.first)
        #expect(job.result?.standardizedFileURL == saved.standardizedFileURL)
        #expect(job.note == nil)
        let item = try #require(store.items.first)
        #expect(item.isLinked)
        #expect(item.linkedPath == saved.standardizedFileURL.path)
        #expect(module.items.first?.id == item.id)
        #expect(hidden(in: downloads).isEmpty)
        #expect(shell.peeks.last?.text == "Converted to JPG")
    }

    @Test func resultsGoToTheFolderTheSetupNames() async throws {
        let chosen = temp.url.appendingPathComponent("Converted", isDirectory: true)
        try FileManager.default.createDirectory(at: chosen, withIntermediateDirectories: true)
        let (module, _) = makeModule(results: chosen)
        module.convert([try picture()], action: .pngToJPG, origin: .dropped)
        await module.settle()
        #expect(FileManager.default.fileExists(atPath: chosen.appendingPathComponent("photo (JPG).jpg").path))
        #expect(!FileManager.default.fileExists(atPath: downloads.appendingPathComponent("photo (JPG).jpg").path))
    }

    @Test func aShelfCopyIsSavedToDownloads() async throws {
        let (module, _) = makeModule()
        let copy = try picture("copy.png", in: temp.url.appendingPathComponent("Shelf"))
        module.convert([copy], action: .pngToJPG, origin: .shelf)
        await module.settle()
        #expect(FileManager.default.fileExists(atPath: downloads.appendingPathComponent("copy (JPG).jpg").path))
        #expect(hidden(in: downloads).isEmpty)
    }

    @Test func filesFromSeveralFoldersAreSavedToDownloads() async throws {
        let (module, _) = makeModule()
        let other = temp.url.appendingPathComponent("Desktop", isDirectory: true)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        let a = try picture("a.png")
        let b = try picture("b.png", in: other)
        module.convert([a, b], action: .pngToJPG, origin: .dropped)
        await module.settle()
        #expect(FileManager.default.fileExists(atPath: downloads.appendingPathComponent("a (JPG).jpg").path))
        #expect(FileManager.default.fileExists(atPath: downloads.appendingPathComponent("b (JPG).jpg").path))
        #expect(module.conversions.board.jobs.count == 2)
    }

    @Test func removingTheResultFromTheShelfKeepsTheSavedFile() async throws {
        let (module, _) = makeModule()
        module.convert([try picture()], action: .pngToJPG, origin: .dropped)
        await module.settle()
        let item = try #require(module.items.first)
        module.remove(item.id)
        #expect(module.items.isEmpty)
        #expect(FileManager.default.fileExists(atPath: downloads.appendingPathComponent("photo (JPG).jpg").path))
    }

    @Test func aShelfThatRefusesTheResultStillSavesIt() async throws {
        let (module, _) = makeModule(shelf: RefusingShelf())
        module.convert([try picture()], action: .pngToJPG, origin: .dropped)
        await module.settle()
        let job = try #require(module.conversions.board.jobs.first)
        #expect(job.result != nil)
        #expect(job.note == "Saved; couldn't add to Shelf")
        #expect(FileManager.default.fileExists(atPath: downloads.appendingPathComponent("photo (JPG).jpg").path))
        #expect(shell.peeks.last?.text == "Saved; couldn't add to Shelf")
    }

    @Test func aFailedConversionPublishesNothingAndLeavesNoStaging() async throws {
        let (module, store) = makeModule()
        converter.outcome = .fail("The image could not be read")
        module.convert([try picture()], action: .pngToJPG, origin: .dropped)
        await module.settle()
        let job = try #require(module.conversions.board.jobs.first)
        #expect(job.failure == "The image could not be read")
        #expect(try FileManager.default.contentsOfDirectory(atPath: downloads.path).isEmpty)
        #expect(store.items.isEmpty)
        #expect(((try? FileManager.default.contentsOfDirectory(atPath: ledger.path)) ?? []).isEmpty)
        #expect(shell.peeks.last?.text == "Conversion failed")
    }

    @Test func anInvalidOutputPublishesNothing() async throws {
        let (module, _) = makeModule()
        converter.valid = false
        module.convert([try picture()], action: .pngToJPG, origin: .dropped)
        await module.settle()
        #expect(module.conversions.board.jobs.first?.failure != nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: downloads.path).isEmpty)
    }

    @Test func anEmptyOutputPublishesNothing() async throws {
        let (module, _) = makeModule()
        converter.outcome = .write(Data())
        module.convert([try picture()], action: .pngToJPG, origin: .dropped)
        await module.settle()
        #expect(module.conversions.board.jobs.first?.failure != nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: downloads.path).isEmpty)
    }

    @Test func runningConversionsShareOneShoulderWithACount() async throws {
        let (module, _) = makeModule()
        converter.holds = true
        let files = try (1...3).map { try picture("\($0).png") }
        module.convert(files, action: .pngToJPG, origin: .dropped)
        await waitUntil { converter.held.count == 2 }
        // The two run side by side, in either order; the third waits.
        #expect(Set(converter.held) == Set(files.prefix(2)))

        let items = module.liveItems.filter { $0.feature.kind == .conversion }
        #expect(items.count == 1)
        let item = try #require(items.first)
        #expect(item.shoulder.lead == .ring(progress: nil))
        #expect(item.shoulder.count == 2)
        #expect(module.conversions.board.jobs.first { $0.inputs == [files[2]] }?.phase == .queued)

        converter.release(files[0])
        await waitUntil { converter.held.count == 2 && converter.held.contains(files[2]) }
        #expect(Set(converter.started.prefix(2)) == Set(files.prefix(2)))
        #expect(converter.started.last == files[2])
        converter.holds = false
        converter.releaseAll()
        await module.settle()
        #expect(module.liveItems.filter { $0.feature.kind == .conversion }.isEmpty)
        #expect(module.conversions.board.jobs.allSatisfy { $0.result != nil })
    }

    @Test func oneRunningConversionShowsNoCount() async throws {
        let (module, _) = makeModule()
        converter.holds = true
        module.convert([try picture()], action: .pngToJPG, origin: .dropped)
        await waitUntil { converter.held.count == 1 }
        let item = try #require(module.liveItems.first { $0.feature.kind == .conversion })
        #expect(item.shoulder.count == nil)
        converter.releaseAll()
        await module.settle()
    }

    @Test func retryOnAFailedCardRunsItAgain() async throws {
        let (module, _) = makeModule()
        converter.outcome = .fail("No")
        module.convert([try picture()], action: .pngToJPG, origin: .dropped)
        await module.settle()
        let job = try #require(module.conversions.board.jobs.first)
        #expect(job.failure == "No")
        converter.outcome = .write(Data("ok".utf8))
        module.retryConversion(job.id)
        await module.settle()
        #expect(module.conversions.board.jobs.first { $0.id == job.id }?.result != nil)
    }

    @Test func cancellingARunningConversionPublishesNothing() async throws {
        let (module, _) = makeModule()
        converter.holds = true
        module.convert([try picture()], action: .pngToJPG, origin: .dropped)
        await waitUntil { converter.held.count == 1 }
        let job = try #require(module.conversions.board.jobs.first)
        module.cancelConversion(job.id)
        converter.releaseAll()
        await module.settle()
        #expect(module.conversions.board.jobs.isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: downloads.path).isEmpty)
    }

    @Test func convertingRemembersTheChoiceForTheType() async throws {
        let (module, _) = makeModule()
        let file = try picture()
        #expect(module.convertActions(for: [file]).prefix(3) == [.pngToJPG, .pngToHEIC, .compressPNG])
        module.convert([file], action: .pngToJPG, origin: .dropped)
        await module.settle()
        #expect(module.conversions.catalogue.remembered(for: [file]) == .pngToJPG)
    }

    @Test func aCompressThatSavesBytesPeeksHowMuchFromTheWrittenBytes() async throws {
        let (module, _) = makeModule()
        let original = pictures.appendingPathComponent("photo.jpg")
        try Data(repeating: 1, count: 3_000_000).write(to: original)
        converter.outcome = .write(Data(repeating: 2, count: 1_000_000))
        module.convert([original], action: .compressJPG, origin: .dropped)
        await module.settle()
        let job = try #require(module.conversions.board.jobs.first)
        #expect(job.savedBytes == 2_000_000)
        #expect(job.result?.lastPathComponent == "photo (compressed).jpg")
        #expect(shell.peeks.last?.text == "Compressed - saved 2 MB")
        #expect(try Data(contentsOf: original).count == 3_000_000)
    }

    @Test func aCompressThatIsNotSmallerIsDiscardedAsNoSavings() async throws {
        let (module, store) = makeModule()
        let original = pictures.appendingPathComponent("photo.jpg")
        try Data(repeating: 1, count: 1000).write(to: original)
        converter.outcome = .write(Data(repeating: 2, count: 1000))
        module.convert([original], action: .compressJPG, origin: .dropped)
        await module.settle()
        let job = try #require(module.conversions.board.jobs.first)
        #expect(job.failure == ConversionRunner.noSavings)
        #expect(try FileManager.default.contentsOfDirectory(atPath: downloads.path).isEmpty)
        #expect(store.items.isEmpty)
        #expect(shell.peeks.last?.text == "No savings")
    }

    @Test func mergingPDFsIsOneJobInSelectionOrder() async throws {
        let (module, _) = makeModule()
        let b = try picture("b.pdf")
        let a = try picture("a.pdf")
        #expect(module.convertActions(for: [b, a]).contains(.mergePDFs))
        #expect(!module.convertActions(for: [b]).contains(.mergePDFs))
        module.convert([b, a], action: .mergePDFs, origin: .dropped)
        await module.settle()
        #expect(pdf.calls.map(\.0) == ["merge"])
        #expect(pdf.calls.first?.1 == [b, a])
        let job = try #require(module.conversions.board.jobs.first)
        #expect(module.conversions.board.jobs.count == 1)
        #expect(job.result?.lastPathComponent == "b (merged).pdf")
        #expect(shell.peeks.last?.text == "Merged PDFs")
    }

    @Test func imagesOfMixedTypesBecomeOnePDF() async throws {
        let (module, _) = makeModule()
        let png = try picture("one.png")
        let jpg = try picture("two.jpg")
        #expect(module.convertActions(for: [png, jpg]) == [.imagesToPDF, .zip])
        module.convert([png, jpg], action: .imagesToPDF, origin: .dropped)
        await module.settle()
        #expect(pdf.calls.first?.1 == [png, jpg])
        #expect(module.conversions.board.jobs.first?.result?.lastPathComponent == "one (PDF).pdf")
    }

    @Test func pdfPagesBecomeAFolderThatJoinsTheShelfAsOneItem() async throws {
        let (module, store) = makeModule()
        module.convert([try picture("doc.pdf")], action: .pdfToImages, origin: .dropped)
        await module.settle()
        let folder = downloads.appendingPathComponent("doc (PNG)")
        #expect(module.conversions.board.jobs.first?.result?.standardizedFileURL == folder.standardizedFileURL)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() == ["Page 1.png", "Page 2.png"])
        #expect(store.items.count == 1)
        #expect(store.items.first?.linkedPath == folder.standardizedFileURL.path)
    }

    @Test func aMediaJobShowsItsMeasuredFractionOnTheShoulderAndCard() async throws {
        let (module, _) = makeModule()
        module.convert([try picture("clip.mov")], action: .videoToMP4, origin: .dropped)
        await waitUntil { media.reached }
        await waitUntil { module.conversions.board.jobs.first?.phase == .processing(0.4) }
        let item = try #require(module.liveItems.first { $0.feature.kind == .conversion })
        #expect(item.shoulder.lead == .ring(progress: 0.4))
        let job = try #require(module.conversions.board.jobs.first)
        #expect(ConversionCardView.statusLine(job) == "Video to MP4 \u{00B7} 40%")
        media.release()
        await module.settle()
        #expect(module.conversions.board.jobs.first?.result?.lastPathComponent == "clip (MP4).mp4")
    }

    @Test func zippingSeveralFilesMakesOneArchive() async throws {
        let (module, _) = makeModule()
        let a = try picture("a.txt")
        let b = try picture("b.png")
        #expect(module.convertActions(for: [a, b]).contains(.zip))
        module.convert([a, b], action: .zip, origin: .dropped)
        await module.settle()
        #expect(archive.zipped == [[a, b]])
        #expect(module.conversions.board.jobs.first?.result?.lastPathComponent == "Archive.zip")
        #expect(shell.peeks.last?.text == "Zipped")
    }

    @Test func zippingOneItemKeepsItsFullName() async throws {
        let (module, _) = makeModule()
        module.convert([try picture("notes.txt")], action: .zip, origin: .dropped)
        await module.settle()
        #expect(module.conversions.board.jobs.first?.result?.lastPathComponent == "notes.txt.zip")
    }

    @Test func compressForAnythingElseIsAZip() throws {
        let (module, _) = makeModule()
        let text = try picture("notes.txt")
        #expect(module.conversions.catalogue.compressAction(for: [text]) == .compressAsZip)
        #expect(module.conversions.catalogue.compressAction(for: [try picture("p.png")]) == .compressPNG)
        #expect(module.conversions.catalogue.compressAction(for: [try picture("a.zip")]) == nil)
        let folder = pictures.appendingPathComponent("Folder", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        #expect(module.convertActions(for: [folder]).contains(.zip))
    }

    @Test func anUnzippedFolderJoinsTheShelfAsOneItem() async throws {
        let (module, store) = makeModule()
        let zip = try picture("Bundle.zip")
        #expect(module.convertActions(for: [zip]).contains(.unzip))
        module.convert([zip], action: .unzip, origin: .dropped)
        await module.settle()
        let folder = downloads.appendingPathComponent("Bundle")
        #expect(module.conversions.board.jobs.first?.result?.standardizedFileURL == folder.standardizedFileURL)
        #expect(store.items.count == 1)
        #expect(store.items.first?.linkedPath == folder.standardizedFileURL.path)
        #expect(shell.peeks.last?.text == "Unzipped")
    }

    @Test func aDocxBecomesAPDFInDownloadsWithTheOfficeDefault() async throws {
        let (module, store) = makeModule()
        let docx = try picture("Report.docx")
        let smart = try #require(module.conversions.catalogue.smartDefault(for: [docx]))
        #expect(smart == .officePDF(.word))
        #expect(module.convertActions(for: [docx]).first == smart)
        module.convert([docx], action: smart, origin: .dropped)
        await module.settle()
        #expect(module.conversions.board.jobs.first?.result?.lastPathComponent == "Report (PDF).pdf")
        #expect(store.items.count == 1)
        #expect(shell.peeks.last?.text == "Converted to PDF")
    }

    @Test func leftoverStagingIsCleanedWhenTheModuleStarts() throws {
        let staging = try ConversionStaging.make(for: UUID(), in: pictures, ledger: ledger)
        _ = makeModule()
        #expect(!FileManager.default.fileExists(atPath: staging.path))
    }

    @Test func conversionCardsGrowTheTabAndRevealShowsTheResult() async throws {
        let (module, _) = makeModule()
        let before = module.size.height
        module.convert([try picture()], action: .pngToJPG, origin: .dropped)
        await module.settle()
        #expect(module.size.height == before + ShelfModule.cardRowHeight)
        let job = try #require(module.conversions.board.jobs.first)
        module.revealConversion(job.id)
        #expect(opener.revealed.map(\.standardizedFileURL) == [job.result?.standardizedFileURL])
        module.dismissConversion(job.id)
        #expect(module.conversions.board.jobs.isEmpty)
    }
}

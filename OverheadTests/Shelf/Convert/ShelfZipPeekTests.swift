import Foundation
import Testing
@testable import Overhead

/// Hovering a .zip on the shelf peeks inside it: a short list of its files, the rest
/// as a count; a folder's own entry and macOS's resource-fork clutter are not listed.
@MainActor
struct ShelfZipPeekTests {
    private let temp: TempDir
    private let archive = FakeArchiver()

    init() throws { temp = try TempDir() }

    private func makeModule(archiver: any Archiving) -> ShelfModule {
        let module = ShelfModule(
            store: ShelfStore(root: temp.url.appendingPathComponent("Shelf-\(UUID().uuidString)")),
            drags: FakeDragWatcher(), sharing: FakeSharing(), previewer: FakePreviewer(),
            makeDownloader: FakeDownloaders().make, makeProber: FakeProbers().make,
            makePlaylistProber: FakePlaylistProbers().make, downloadsFolder: temp.url, links: FakeLinks(),
            opener: FakeOpener(),
            convert: ConvertSetup(
                backends: ConversionBackends(
                    image: FakeImageConverter(), pdf: FakePDFTool(), media: FakeMediaConverter(),
                    archive: archiver, office: FakeOfficeExporter()
                ),
                ledger: temp.url.appendingPathComponent("Convert", isDirectory: true)
            )
        )
        module.attach(ContextRecorder().context)
        return module
    }

    private func parked(_ name: String, in module: ShelfModule) async throws -> ShelfItem {
        await module.drop([try temp.file(name, in: "Desktop")])
        await module.settle()
        return try #require(module.items.first { $0.name == name })
    }

    @Test func aZipListsItsFilesCappedWithACountOfTheRest() async throws {
        let module = makeModule(archiver: archive)
        archive.entries = [ZipEntry(name: "math/", size: 0)]
            + (1...12).map { ZipEntry(name: "math/lesson \($0).pdf", size: 100) }
            + [ZipEntry(name: "__MACOSX/math/._lesson 1.pdf", size: 4), ZipEntry(name: "math/.DS_Store", size: 6)]
        let item = try await parked("math.zip", in: module)

        let peek = try #require(await module.zipPeek(item))

        #expect(peek.names == (1...ShelfModule.zipPeekLimit).map { "math/lesson \($0).pdf" })
        #expect(peek.more == 12 - ShelfModule.zipPeekLimit)
        #expect(peek.total == 12)
    }

    @Test func aShortZipListsEverythingWithNoRest() async throws {
        let module = makeModule(archiver: archive)
        archive.entries = [ZipEntry(name: "a.txt", size: 1), ZipEntry(name: "b.txt", size: 1)]
        let item = try await parked("small.zip", in: module)

        #expect(await module.zipPeek(item) == ZipPeek(names: ["a.txt", "b.txt"], more: 0))
    }

    @Test func otherFilesAndUnreadableZipsGetNoPeek() async throws {
        let module = makeModule(archiver: archive)
        let photo = try await parked("photo.png", in: module)
        #expect(await module.zipPeek(photo) == nil)
        #expect(archive.listed == 0)

        archive.entries = nil
        let broken = try await parked("broken.zip", in: module)
        #expect(await module.zipPeek(broken) == nil)
    }

    @Test func aHugeListingKeepsOnlyTheShownNamesAndTheCount() async throws {
        let module = makeModule(archiver: archive)
        archive.entries = (1...200_000).map { ZipEntry(name: "big/\($0).txt", size: 1) }
        let item = try await parked("big.zip", in: module)

        let peek = try #require(await module.zipPeek(item))

        #expect(peek.names == ["big/1.txt", "big/2.txt", "big/3.txt", "big/4.txt"])
        #expect(peek.total == 200_000)
    }

    @Test func theSummaryIsOnePassThatStopsWhenCancelled() async {
        let entries = (1...10).map { ZipEntry(name: "\($0).txt", size: 1) }
        #expect(ZipPeek.summary(of: entries, limit: 4) == ZipPeek(names: ["1.txt", "2.txt", "3.txt", "4.txt"], more: 6))
        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return ZipPeek.summary(of: entries, limit: 4)
        }
        #expect(await cancelled.value == nil)
    }

    @Test func aPeekCancelledWhileTheZipIsReadGivesNothing() async throws {
        let module = makeModule(archiver: archive)
        archive.entries = [ZipEntry(name: "a.txt", size: 1)]
        let item = try await parked("slow.zip", in: module)
        archive.holdsList = true

        let peek = Task { await module.zipPeek(item) }
        await waitUntil { archive.listed == 1 }
        peek.cancel()
        archive.releaseList()

        #expect(await peek.value == nil)
    }

    /// The real contract: ditto's zip read by `DittoArchiver.list`.
    @Test func aRealZipIsListed() async throws {
        let folder = temp.url.appendingPathComponent("src/math", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for name in ["one.txt", "two.txt"] { try Data(name.utf8).write(to: folder.appendingPathComponent(name)) }
        let zip = temp.url.appendingPathComponent("Desktop/math.zip")
        try FileManager.default.createDirectory(at: zip.deletingLastPathComponent(), withIntermediateDirectories: true)
        try await DittoArchiver().zip([folder], to: zip)
        let module = makeModule(archiver: DittoArchiver())
        await module.drop([zip])
        await module.settle()

        let item = try #require(module.items.first)
        let peek = try #require(await module.zipPeek(item))

        #expect(peek.names.sorted() == ["math/one.txt", "math/two.txt"])
        #expect(peek.more == 0)
    }
}

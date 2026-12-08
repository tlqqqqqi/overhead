import Foundation
import Testing
@testable import Overhead

/// A downloaded playlist's folder on the shelf: a link to the folder in Downloads, never a
/// copy, never deleted by the shelf.
struct LinkedShelfItemTests {
    private func makeStore(_ temp: TempDir, _ clock: StoreClock) -> ShelfStore {
        ShelfStore(root: temp.url.appendingPathComponent("Shelf", isDirectory: true), now: { clock.now }, bootTime: { clock.bootTime })
    }

    /// A playlist folder in the temporary "Downloads" with two videos.
    private func playlistFolder(_ temp: TempDir) throws -> URL {
        try temp.file("Talk 1 [v1].mp4", bytes: 30, in: "Downloads/Talks [PLa]")
        try temp.file("Talk 2 [v2].mp4", bytes: 12, in: "Downloads/Talks [PLa]")
        return temp.url.appendingPathComponent("Downloads/Talks [PLa]", isDirectory: true)
    }

    private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

    @Test func aLinkedFolderIsListedFromItsOwnPathWithoutACopy() throws {
        let temp = try TempDir()
        let clock = StoreClock()
        let folder = try playlistFolder(temp)
        let store = makeStore(temp, clock)
        let item = try store.addLink(folder)
        #expect(item.name == "Talks [PLa]")
        #expect(item.size == 42)
        #expect(item.source == .downloaded)
        #expect(item.isLinked)
        #expect(store.fileURL(of: item).standardizedFileURL == folder.standardizedFileURL)
        #expect(store.items == [item])
        let copies = try FileManager.default.contentsOfDirectory(atPath: store.root.path).filter { !$0.hasPrefix(".") && !$0.hasSuffix(".json") }
        #expect(copies.isEmpty)
        // Kept across a relaunch.
        let reopened = makeStore(temp, clock)
        #expect(reopened.items == [item])
        #expect(reopened.fileURL(of: item).standardizedFileURL == folder.standardizedFileURL)
    }

    @Test func linkingTheSameFolderAgainKeepsOneItem() throws {
        let temp = try TempDir()
        let folder = try playlistFolder(temp)
        let store = makeStore(temp, StoreClock())
        try store.addLink(folder)
        try store.addLink(folder)
        #expect(store.items.count == 1)
    }

    @Test func removingOrClearingNeverDeletesTheFolder() throws {
        let temp = try TempDir()
        let folder = try playlistFolder(temp)
        let store = makeStore(temp, StoreClock())
        let item = try store.addLink(folder)
        store.remove(item.id)
        #expect(store.items.isEmpty)
        #expect(exists(folder.appendingPathComponent("Talk 1 [v1].mp4")))
        try store.addLink(folder)
        store.clear()
        #expect(exists(folder.appendingPathComponent("Talk 2 [v2].mp4")))
    }

    @Test func aMissingFolderDropsTheItemAndAnExpiredOneLeavesTheFolder() throws {
        let temp = try TempDir()
        let clock = StoreClock()
        let folder = try playlistFolder(temp)
        let store = makeStore(temp, clock)
        let item = try store.addLink(folder)
        #expect(store.prune().isEmpty)
        clock.now = clock.now.addingTimeInterval(store.keepFor + 1)
        #expect(store.prune() == [item.id])
        #expect(exists(folder.appendingPathComponent("Talk 1 [v1].mp4")))

        let again = try store.addLink(folder)
        try FileManager.default.removeItem(at: folder)
        #expect(store.prune() == [again.id])
        #expect(store.items.isEmpty)
    }

    @Test func aMissingFolderCannotBeLinked() throws {
        let temp = try TempDir()
        let store = makeStore(temp, StoreClock())
        #expect(throws: (any Error).self) { try store.addLink(temp.url.appendingPathComponent("nope", isDirectory: true)) }
        #expect(store.items.isEmpty)
    }
}

/// The module's side: the playlist's last video adds its folder; the item is dragged and
/// shown from Downloads.
@MainActor
struct ShelfModuleLinkedFolderTests {
    @Test func theFirstVideoAddsThePlaylistsFolderOnceWhichIsRevealedNotCopiedAndStaysWhenRemoved() async throws {
        let temp = try TempDir()
        let downloads = temp.url.appendingPathComponent("Downloads", isDirectory: true)
        try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
        let downloader = FakeDownloaders()
        let playlists = FakePlaylistProbers()
        let probers = FakeProbers()
        let links = FakeLinks()
        let opener = FakeOpener()
        let previewer = FakePreviewer()
        let module = ShelfModule(
            store: ShelfStore(root: temp.url.appendingPathComponent("Shelf")),
            drags: FakeDragWatcher(), sharing: FakeSharing(), previewer: previewer,
            makeDownloader: downloader.make, makeProber: probers.make, makePlaylistProber: playlists.make,
            downloadsFolder: downloads, links: links, opener: opener, options: DownloadOptionsStore()
        )
        module.attach(ContextRecorder().context)
        links.text = "https://www.youtube.com/playlist?list=PLa"
        module.pasteLink()
        try #require(playlists.made.first).finish(.ready(PlaylistInfo(
            id: "PLa", title: "Talks", thumbnail: nil,
            entries: [PlaylistEntry(id: "v1", title: "One"), PlaylistEntry(id: "v2", title: "Two")], unavailable: 0
        )))
        module.startChoosing()
        let folder = downloads.appendingPathComponent("Talks [PLa]", isDirectory: true)
        let first = folder.appendingPathComponent("One [v1].mp4")
        let second = folder.appendingPathComponent("Two [v2].mp4")
        try Data(repeating: 1, count: 5).write(to: first)
        try Data(repeating: 1, count: 7).write(to: second)
        downloader.made[0].send(.finished(first))
        await module.settle()
        // The folder is on the shelf with its first saved video, as one item.
        #expect(module.items.map(\.name) == ["Talks [PLa]"])
        downloader.made[1].send(.finished(second))
        await module.settle()

        let item = try #require(module.items.first)
        #expect(module.items.count == 1)
        #expect(item.name == "Talks [PLa]")
        #expect(item.size == 12)
        #expect(module.fileURL(of: item).standardizedFileURL == folder.standardizedFileURL)
        module.preview(item)
        #expect(opener.revealed.map(\.standardizedFileURL) == [folder.standardizedFileURL])
        #expect(previewer.shown.isEmpty)
        module.remove(item.id)
        #expect(module.items.isEmpty)
        #expect(FileManager.default.fileExists(atPath: second.path))
    }
}

/// Double click or the eye on a linked item: a linked file (a conversion's result) opens in the
/// preview window like a copy; only a linked folder (a playlist, an unzipped folder) is shown in
/// Finder, where it lives.
@MainActor
struct ShelfModuleLinkedPreviewTests {
    private let temp: TempDir
    private let opener = FakeOpener()
    private let previewer = FakePreviewer()
    private let store: ShelfStore

    init() throws {
        temp = try TempDir()
        store = ShelfStore(root: temp.url.appendingPathComponent("Shelf"))
    }

    private func module() -> ShelfModule {
        let module = ShelfModule(
            store: store, drags: FakeDragWatcher(), sharing: FakeSharing(), previewer: previewer,
            makeDownloader: FakeDownloaders().make, makeProber: FakeProbers().make,
            makePlaylistProber: FakePlaylistProbers().make, downloadsFolder: temp.url, links: FakeLinks(),
            opener: opener
        )
        module.attach(ContextRecorder().context)
        return module
    }

    @Test func aLinkedFileOpensInThePreviewWindow() throws {
        let file = try temp.file("photo (JPG).jpg", bytes: 10, in: "Pictures")
        try store.addLink(file, source: .dropped)
        let module = module()

        module.preview(try #require(module.items.first))

        #expect(previewer.shown.map(\.standardizedFileURL) == [file.standardizedFileURL])
        #expect(opener.revealed.isEmpty)
    }

    @Test func aLinkedFolderIsShownInFinder() throws {
        try temp.file("a.txt", bytes: 3, in: "Downloads/math")
        let folder = temp.url.appendingPathComponent("Downloads/math", isDirectory: true)
        try store.addLink(folder, source: .dropped)
        let module = module()

        module.preview(try #require(module.items.first))

        #expect(opener.revealed.map(\.standardizedFileURL) == [folder.standardizedFileURL])
        #expect(previewer.shown.isEmpty)
    }

    @Test func aCopiedFileOpensInThePreviewWindow() async throws {
        let file = try temp.file("notes.txt", bytes: 3, in: "Desktop")
        let module = module()
        await module.drop([file])
        await module.settle()

        module.preview(try #require(module.items.first))

        #expect(previewer.shown.count == 1)
        #expect(opener.revealed.isEmpty)
    }
}

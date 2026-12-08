import Foundation
import Testing
@testable import Overhead

/// A temporary directory per test: the shelf root and the "user's" files live under it, so no
/// test touches real user files.
final class TempDir {
    let url: URL

    init() throws {
        url = FileManager.default.temporaryDirectory
            .appendingPathComponent("ShelfTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: url) }

    @discardableResult
    func file(_ name: String, bytes: Int = 10, in folder: String = "originals") throws -> URL {
        let dir = url.appendingPathComponent(folder, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent(name)
        try Data(repeating: 7, count: bytes).write(to: file)
        return file
    }
}

/// A manually advanced wall clock and boot time.
final class StoreClock {
    var now = Date(timeIntervalSince1970: 1_800_000_000)
    var bootTime = Date(timeIntervalSince1970: 1_799_000_000)
}

struct ShelfStoreTests {
    private func makeStore(_ temp: TempDir, _ clock: StoreClock, keepFor: TimeInterval = 24 * 3600) -> ShelfStore {
        ShelfStore(
            root: temp.url.appendingPathComponent("Shelf", isDirectory: true),
            keepFor: keepFor,
            now: { clock.now },
            bootTime: { clock.bootTime }
        )
    }

    @Test func addingCopiesTheFileAndKeepsTheOriginal() throws {
        let temp = try TempDir()
        let clock = StoreClock()
        let original = try temp.file("report.pdf", bytes: 42)
        let store = makeStore(temp, clock)

        let item = try store.add(original)

        #expect(FileManager.default.fileExists(atPath: original.path))
        #expect(item.name == "report.pdf")
        #expect(item.size == 42)
        #expect(item.added == clock.now)
        #expect(item.source == .dropped)
        let copy = store.fileURL(of: item)
        #expect(copy.path.hasPrefix(temp.url.appendingPathComponent("Shelf").path))
        #expect(copy != original)
        #expect(try Data(contentsOf: copy) == Data(contentsOf: original))
        #expect(store.items.map(\.id) == [item.id])
    }

    @Test func aChangeToTheOriginalDoesNotReachTheCopy() throws {
        let temp = try TempDir()
        let original = try temp.file("note.txt", bytes: 5)
        let store = makeStore(temp, StoreClock())
        let item = try store.add(original)

        try FileManager.default.removeItem(at: original)

        #expect(FileManager.default.fileExists(atPath: store.fileURL(of: item).path))
    }

    @Test func aFolderIsCopiedWholeAndCountsItsContents() throws {
        let temp = try TempDir()
        try temp.file("a.txt", bytes: 3, in: "originals/Project")
        try temp.file("b.txt", bytes: 4, in: "originals/Project/sub")
        let store = makeStore(temp, StoreClock())

        let item = try store.add(temp.url.appendingPathComponent("originals/Project"))

        #expect(item.name == "Project")
        #expect(item.size == 7)
        #expect(FileManager.default.fileExists(
            atPath: store.fileURL(of: item).appendingPathComponent("sub/b.txt").path
        ))
    }

    @Test func newestItemsComeFirst() throws {
        let temp = try TempDir()
        let clock = StoreClock()
        let store = makeStore(temp, clock)
        let first = try store.add(temp.file("one.txt"))
        clock.now += 10
        let second = try store.add(temp.file("two.txt"))
        #expect(store.items.map(\.id) == [second.id, first.id])
    }

    @Test func aNameAlreadyOnTheShelfGetsANumber() throws {
        let temp = try TempDir()
        let store = makeStore(temp, StoreClock())
        let first = try store.add(temp.file("photo.jpg", in: "a"))
        let second = try store.add(temp.file("photo.jpg", in: "b"))
        let third = try store.add(temp.file("photo.jpg", in: "c"))
        let archive = try store.add(temp.file("archive", in: "d"))
        let archive2 = try store.add(temp.file("archive", in: "e"))

        #expect(first.name == "photo.jpg")
        #expect(second.name == "photo 2.jpg")
        #expect(third.name == "photo 3.jpg")
        #expect(archive.name == "archive")
        #expect(archive2.name == "archive 2")
        #expect(store.fileURL(of: second).lastPathComponent == "photo 2.jpg")
        #expect(FileManager.default.fileExists(atPath: store.fileURL(of: second).path))
    }

    @Test func aNameIsFreeAgainOnceItsItemLeaves() throws {
        let temp = try TempDir()
        let store = makeStore(temp, StoreClock())
        let first = try store.add(temp.file("photo.jpg", in: "a"))
        store.remove(first.id)
        let again = try store.add(temp.file("photo.jpg", in: "b"))
        #expect(again.name == "photo.jpg")
    }

    @Test func removingDeletesTheCopyOnly() throws {
        let temp = try TempDir()
        let original = try temp.file("x.txt")
        let store = makeStore(temp, StoreClock())
        let item = try store.add(original)
        let copy = store.fileURL(of: item)

        store.remove(item.id)

        #expect(store.items.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: copy.deletingLastPathComponent().path))
        #expect(FileManager.default.fileExists(atPath: original.path))
    }

    @Test func clearingEmptiesTheShelf() throws {
        let temp = try TempDir()
        let store = makeStore(temp, StoreClock())
        let a = try store.add(temp.file("a.txt"))
        let b = try store.add(temp.file("b.txt"))
        store.clear()
        #expect(store.items.isEmpty)
        #expect(store.totalSize == 0)
        #expect(!FileManager.default.fileExists(atPath: store.fileURL(of: a).path))
        #expect(!FileManager.default.fileExists(atPath: store.fileURL(of: b).path))
    }

    @Test func totalSizeSumsTheItems() throws {
        let temp = try TempDir()
        let store = makeStore(temp, StoreClock())
        try store.add(temp.file("a.bin", bytes: 100))
        let b = try store.add(temp.file("b.bin", bytes: 250))
        #expect(store.totalSize == 350)
        store.remove(b.id)
        #expect(store.totalSize == 100)
    }

    @Test func anItemLeavesAfterTheKeepTime() throws {
        let temp = try TempDir()
        let clock = StoreClock()
        let store = makeStore(temp, clock, keepFor: 3600)
        let old = try store.add(temp.file("old.txt"))
        clock.now += 1800
        let young = try store.add(temp.file("young.txt"))

        clock.now += 1799
        #expect(store.prune().isEmpty)
        #expect(store.items.count == 2)

        clock.now += 1
        #expect(store.prune() == [old.id])
        #expect(store.items.map(\.id) == [young.id])
        #expect(!FileManager.default.fileExists(atPath: store.fileURL(of: old).path))
    }

    @Test func anItemAddedBeforeTheLastRestartLeaves() throws {
        let temp = try TempDir()
        let clock = StoreClock()
        let before = try makeStore(temp, clock).add(temp.file("before.txt"))

        // The Mac restarts an hour later; the app starts again with the same shelf folder.
        clock.now += 3600
        clock.bootTime = clock.now - 60
        let store = makeStore(temp, clock)
        let after = try store.add(temp.file("after.txt"))

        #expect(store.prune() == [before.id])
        #expect(store.items.map(\.id) == [after.id])
    }

    @Test func anAppRelaunchWithoutARestartKeepsTheItems() throws {
        let temp = try TempDir()
        let clock = StoreClock()
        let item = try makeStore(temp, clock).add(temp.file("keep.txt", bytes: 9))

        clock.now += 600
        let reopened = makeStore(temp, clock)
        reopened.prune()

        #expect(reopened.items == [item])
        #expect(reopened.totalSize == 9)
    }

    @Test func aFileDeletedBehindItsBackLeavesTheShelf() throws {
        let temp = try TempDir()
        let store = makeStore(temp, StoreClock())
        let gone = try store.add(temp.file("gone.txt"))
        let kept = try store.add(temp.file("kept.txt"))

        try FileManager.default.removeItem(at: store.fileURL(of: gone))

        #expect(store.prune() == [gone.id])
        #expect(store.items.map(\.id) == [kept.id])
    }

    @Test func persistenceRoundTripKeepsEveryField() throws {
        let temp = try TempDir()
        let clock = StoreClock()
        let first = makeStore(temp, clock)
        let dropped = try first.add(temp.file("a.txt", bytes: 3))
        clock.now += 5
        let downloaded = try first.add(temp.file("clip.mp4", bytes: 8), source: .downloaded)

        let second = makeStore(temp, clock)

        #expect(second.items == [downloaded, dropped])
        #expect(second.items.first?.source == .downloaded)
        #expect(try Data(contentsOf: second.fileURL(of: downloaded)).count == 8)
    }

    @Test func aRemovalIsPersisted() throws {
        let temp = try TempDir()
        let clock = StoreClock()
        let first = makeStore(temp, clock)
        let a = try first.add(temp.file("a.txt"))
        let b = try first.add(temp.file("b.txt"))
        first.remove(a.id)
        #expect(makeStore(temp, clock).items.map(\.id) == [b.id])
    }

    @Test func aDamagedIndexStartsAnEmptyShelfAndCleansUp() throws {
        let temp = try TempDir()
        let clock = StoreClock()
        let item = try makeStore(temp, clock).add(temp.file("a.txt"))
        let root = temp.url.appendingPathComponent("Shelf")
        try Data("not json".utf8).write(to: root.appendingPathComponent(ShelfStore.indexName))

        let store = makeStore(temp, clock)
        #expect(store.items.isEmpty)
        store.prune()
        #expect(!FileManager.default.fileExists(atPath: store.fileURL(of: item).path))
    }

    @Test func aFolderNoItemOwnsIsRemovedOnPrune() throws {
        let temp = try TempDir()
        let store = makeStore(temp, StoreClock())
        let item = try store.add(temp.file("a.txt"))
        let stray = temp.url.appendingPathComponent("Shelf/\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: stray, withIntermediateDirectories: true)

        store.prune()

        #expect(!FileManager.default.fileExists(atPath: stray.path))
        #expect(FileManager.default.fileExists(atPath: store.fileURL(of: item).path))
    }

    @Test func addingAMissingFileThrowsAndLeavesNothingBehind() throws {
        let temp = try TempDir()
        let store = makeStore(temp, StoreClock())
        #expect(throws: (any Error).self) {
            try store.add(temp.url.appendingPathComponent("nope.txt"))
        }
        #expect(store.items.isEmpty)
        let root = temp.url.appendingPathComponent("Shelf")
        let leftovers = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        // Hidden entries are the store's own scratch space.
        #expect(leftovers.filter { $0 != ShelfStore.indexName && !$0.hasPrefix(".") }.isEmpty)
    }

    @Test func stagingOffTheMainThreadThenCommittingAddsTheItem() async throws {
        let temp = try TempDir()
        let store = makeStore(temp, StoreClock())
        let original = try temp.file("big.mov", bytes: 64)
        let root = store.root

        let staged = try await Task.detached { try ShelfStore.stage(original, in: root) }.value
        let item = try store.commit(staged)

        #expect(item.name == "big.mov")
        #expect(item.size == 64)
        #expect(store.items == [item])
    }

    @Test func aCopyInterruptedByAQuitIsCleanedOnTheNextLaunch() throws {
        let temp = try TempDir()
        let store = makeStore(temp, StoreClock())
        _ = try ShelfStore.stage(temp.file("half.mov"), in: store.root)

        let relaunched = makeStore(temp, StoreClock())

        let staging = relaunched.root.appendingPathComponent(".staging")
        let left = (try? FileManager.default.contentsOfDirectory(atPath: staging.path)) ?? []
        #expect(left.isEmpty)
        #expect(relaunched.items.isEmpty)
    }

    @Test func theRealBootTimeIsInThePast() {
        let boot = ShelfStore.systemBootTime()
        #expect(boot < Date())
        #expect(boot > Date(timeIntervalSince1970: 1_000_000_000))
    }

    /// Video previews use AVKit's player: Quick Look stayed blank for video.
    @Test func videosPreviewInThePlayerOthersInQuickLook() {
        #expect(QuickLookPreviewer.isVideo(URL(fileURLWithPath: "/tmp/a.mp4")))
        #expect(QuickLookPreviewer.isVideo(URL(fileURLWithPath: "/tmp/a.mov")))
        #expect(!QuickLookPreviewer.isVideo(URL(fileURLWithPath: "/tmp/a.pdf")))
        #expect(!QuickLookPreviewer.isVideo(URL(fileURLWithPath: "/tmp/a.png")))
    }
}

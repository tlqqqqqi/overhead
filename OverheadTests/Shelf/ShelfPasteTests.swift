import AppKit
import Foundation
import Testing
@testable import Overhead

/// A private, uniquely named pasteboard per use, never the general one. Not released in
/// `deinit`: a temporary (`TestPasteboard().text("x").board`) may go before its board is read.
final class TestPasteboard {
    let board = NSPasteboard(name: NSPasteboard.Name("OverheadTests-\(UUID().uuidString)"))

    init() { board.clearContents() }

    func text(_ string: String) -> Self {
        board.setString(string, forType: .string)
        return self
    }

    func data(_ data: Data, _ type: NSPasteboard.PasteboardType) -> Self {
        board.setData(data, forType: type)
        return self
    }

    func files(_ urls: [URL]) -> Self {
        board.writeObjects(urls.map { $0 as NSURL })
        return self
    }
}

/// Synthetic images and rich text for the paste tests.
enum PasteFixtures {
    static func bitmap(width: Int = 4, height: Int = 3) -> NSBitmapImageRep {
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        )!
        rep.setColor(.systemOrange, atX: 0, y: 0)
        return rep
    }

    static var png: Data { bitmap().representation(using: .png, properties: [:])! }
    static var tiff: Data { bitmap().tiffRepresentation! }

    static func rtf(_ text: String) -> Data {
        let string = NSMutableAttributedString(string: text)
        string.addAttribute(.font, value: NSFont.boldSystemFont(ofSize: 14), range: NSRange(location: 0, length: 5))
        return string.rtf(from: NSRange(location: 0, length: string.length), documentAttributes: [:])!
    }

    static func html(_ body: String) -> Data { Data("<html><body>\(body)</body></html>".utf8) }

    /// The PNG signature and a decodable bitmap of the fixture's size.
    static func isPNG(_ data: Data, width: Int = 4, height: Int = 3) -> Bool {
        let signature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
        guard Array(data.prefix(8)) == signature, let rep = NSBitmapImageRep(data: data) else { return false }
        return rep.pixelsWide == width && rep.pixelsHigh == height
    }
}

// MARK: - Classification

/// What a paste brings, in this order: files, a lone web link, an image, text.
@MainActor
struct ShelfPasteClassificationTests {
    private let temp: TempDir

    init() throws { temp = try TempDir() }

    @Test func fileURLsWinOverEverythingElse() throws {
        let file = try temp.file("report.pdf")
        let board = TestPasteboard().files([file])
        board.board.setData(PasteFixtures.png, forType: .png)

        #expect(ShelfPaste.read(board.board) == .files([file.standardizedFileURL]))
    }

    @Test func aLoneWebLinkKeepsTheLinkPath() {
        let board = TestPasteboard().text("  https://youtu.be/Xy12AbCd-34\n")
        #expect(ShelfPaste.read(board.board) == .link(URL(string: "https://youtu.be/Xy12AbCd-34")!))
    }

    @Test func aLinkInsideASentenceIsText() {
        let text = "See https://example.com for the agenda"
        #expect(ShelfPaste.read(TestPasteboard().text(text).board) == .clip(.text(text)))
    }

    @Test func anImageBeatsTextAndIsKeptAsPNG() throws {
        let board = TestPasteboard().data(PasteFixtures.tiff, .tiff).text("A caption")
        guard case .clip(.image(let data)) = ShelfPaste.read(board.board) else {
            Issue.record("expected an image")
            return
        }
        #expect(PasteFixtures.isPNG(data))
    }

    @Test func aPNGOnTheClipboardStaysAPNG() {
        guard case .clip(.image(let data)) = ShelfPaste.read(TestPasteboard().data(PasteFixtures.png, .png).board) else {
            Issue.record("expected an image")
            return
        }
        #expect(PasteFixtures.isPNG(data))
    }

    @Test func richTextIsFlattenedToPlainText() {
        let rtf = TestPasteboard().data(PasteFixtures.rtf("Hello bold world"), .rtf)
        #expect(ShelfPaste.read(rtf.board) == .clip(.text("Hello bold world")))

        let html = TestPasteboard().data(PasteFixtures.html("<p>Meeting <b>notes</b> for Friday</p>"), .html)
        guard case .clip(.text(let text)) = ShelfPaste.read(html.board) else {
            Issue.record("expected text")
            return
        }
        #expect(text.trimmingCharacters(in: .whitespacesAndNewlines) == "Meeting notes for Friday")
    }

    @Test func plainTextWinsOverItsOwnRichCopy() {
        let board = TestPasteboard().data(PasteFixtures.rtf("Formatted"), .rtf).text("Plain version")
        #expect(ShelfPaste.read(board.board) == .clip(.text("Plain version")))
    }

    @Test func anEmptyOrBlankClipboardBringsNothing() {
        #expect(ShelfPaste.read(TestPasteboard().board) == .nothing)
        #expect(ShelfPaste.read(TestPasteboard().text(" \n\t ").board) == .nothing)
    }

    @Test func dropsFollowTheSamePrecedence() throws {
        let file = try temp.file("a.txt")
        #expect(ShelfPaste.content(of: [.url(file), .text("x")]) == .files([file]))
        let link = URL(string: "https://example.com/watch")!
        #expect(ShelfPaste.content(of: [.url(link)]) == .link(link))
        guard case .clip(.image(let png)) = ShelfPaste.content(of: [.text("caption"), .image(PasteFixtures.tiff)]) else {
            Issue.record("expected an image")
            return
        }
        #expect(PasteFixtures.isPNG(png))
        #expect(ShelfPaste.content(of: [.rtf(PasteFixtures.rtf("Hello bold world"))]) == .clip(.text("Hello bold world")))
        #expect(ShelfPaste.content(of: []) == .nothing)
    }
}

// MARK: - The notch path

struct DragPayloadTypeTests {
    @Test func textAndPictureDragsOpenTheDropTilesLikeFiles() {
        #expect(DragProbe.carriesPayload([.fileURL]))
        #expect(DragProbe.carriesPayload([NSPasteboard.PasteboardType("public.url")]))
        #expect(DragProbe.carriesPayload([.string]))
        #expect(DragProbe.carriesPayload([.rtf, .html]))
        #expect(DragProbe.carriesPayload([.tiff]))
        #expect(DragProbe.carriesPayload([.png]))
        #expect(DragProbe.carriesPayload([NSPasteboard.PasteboardType("public.jpeg")]))
        #expect(!DragProbe.carriesPayload([NSPasteboard.PasteboardType("com.example.private")]))
        #expect(!DragProbe.carriesPayload([]))
    }
}

// MARK: - Naming

struct ShelfPasteNamingTests {
    private let at = Date(timeIntervalSince1970: 1_800_000_000)

    private var time: String {
        let format = DateFormatter()
        format.dateFormat = "HH.mm.ss"
        return format.string(from: at)
    }

    @Test func theFirstWordsNameTheFile() {
        #expect(ShelfPaste.textName("Meeting notes for Friday\n- budget\n- hiring", at: at) == "Meeting notes for Friday.txt")
        #expect(ShelfPaste.textName("\n\n   Groceries   list  \nmilk", at: at) == "Groceries list.txt")
    }

    @Test func charactersAFileNameCannotHoldAreDropped() {
        #expect(ShelfPaste.textName("Q3: plan/review\tdraft", at: at) == "Q3 plan review draft.txt")
        #expect(ShelfPaste.textName(".hidden start", at: at) == "hidden start.txt")
    }

    @Test func longTextIsCutAtAWordBoundary() {
        let name = ShelfPaste.textName("The quick brown fox jumps over the lazy dog and keeps on running", at: at)
        #expect(name == "The quick brown fox jumps over the lazy.txt")
        let base = (name as NSString).deletingPathExtension
        #expect(base.count <= ShelfPaste.nameLimit)

        let oneWord = String(repeating: "a", count: 60)
        #expect(ShelfPaste.textName(oneWord, at: at) == String(repeating: "a", count: ShelfPaste.nameLimit) + ".txt")
    }

    @Test func textWithNoUsableWordsGetsATimedName() {
        #expect(ShelfPaste.textName("  :/:  ", at: at) == "Pasted text \(time).txt")
    }

    @Test func imagesGetATimedName() {
        #expect(ShelfPaste.imageName(at: at) == "Pasted image \(time).png")
    }
}

// MARK: - The Shelf

@MainActor
struct ShelfPasteModuleTests {
    private let temp: TempDir
    private let clock = StoreClock()
    private let drags = FakeDragWatcher()
    private let sharing = FakeSharing()
    private let shell = ContextRecorder()
    private let store: ShelfStore
    private let module: ShelfModule

    init() throws {
        temp = try TempDir()
        let clock = clock
        store = ShelfStore(root: temp.url.appendingPathComponent("Shelf"), now: { clock.now }, bootTime: { clock.bootTime })
        module = ShelfModule(
            store: store, drags: drags, sharing: sharing, previewer: FakePreviewer(),
            makeDownloader: FakeDownloaders().make, makeProber: FakeProbers().make, links: FakeLinks()
        )
        module.attach(shell.context)
    }

    private func contents(_ item: ShelfItem) throws -> Data { try Data(contentsOf: module.fileURL(of: item)) }

    @Test func pastedTextBecomesAnOwnedTxtUnderTheShelf() throws {
        module.visibilityChanged(.full)
        #expect(module.paste(from: TestPasteboard().text("Meeting notes for Friday\nItem one").board))

        let item = try #require(module.items.first)
        #expect(item.name == "Meeting notes for Friday.txt")
        #expect(item.source == .pasted)
        #expect(!item.isLinked)
        #expect(String(decoding: try contents(item), as: UTF8.self) == "Meeting notes for Friday\nItem one")
        let file = module.fileURL(of: item)
        #expect(file.path.hasPrefix(store.root.path + "/"))

        module.remove(item.id)
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    @Test func richTextIsSavedAsPlainText() throws {
        module.visibilityChanged(.full)
        #expect(module.paste(from: TestPasteboard().data(PasteFixtures.rtf("Hello bold world"), .rtf).board))
        let item = try #require(module.items.first)
        #expect(item.name == "Hello bold world.txt")
        #expect(String(decoding: try contents(item), as: UTF8.self) == "Hello bold world")
    }

    @Test func aPastedPictureBecomesAValidPNG() throws {
        module.visibilityChanged(.full)
        #expect(module.paste(from: TestPasteboard().data(PasteFixtures.tiff, .tiff).board))
        let item = try #require(module.items.first)
        #expect(item.name.hasPrefix("Pasted image "))
        #expect(item.name.hasSuffix(".png"))
        #expect(PasteFixtures.isPNG(try contents(item)))
    }

    @Test func theSameTextTwiceGetsTheShelfsUsualSuffix() throws {
        module.visibilityChanged(.full)
        module.paste(from: TestPasteboard().text("Notes").board)
        module.paste(from: TestPasteboard().text("Notes").board)
        #expect(module.items.map(\.name).sorted() == ["Notes 2.txt", "Notes.txt"])
    }

    @Test func aPastedItemExpiresWithTheShelfAndItsFileGoes() throws {
        module.visibilityChanged(.full)
        module.paste(from: TestPasteboard().text("Old notes").board)
        let file = module.fileURL(of: try #require(module.items.first))

        clock.now = clock.now.addingTimeInterval(store.keepFor + 1)
        module.prune()

        #expect(module.items.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    @Test func copiedFilesArePastedAsCopiesLikeADrop() async throws {
        let original = try temp.file("report.pdf", bytes: 20)
        module.visibilityChanged(.full)
        #expect(module.paste(from: TestPasteboard().files([original]).board))
        await module.settle()
        #expect(module.items.map(\.name) == ["report.pdf"])
        #expect(FileManager.default.fileExists(atPath: original.path))
    }

    @Test func aLoneLinkGetsTodaysDownloadCard() {
        module.visibilityChanged(.full)
        #expect(module.paste(from: TestPasteboard().text("https://www.youtube.com/watch?v=Xy12AbCd-34").board))
        #expect(module.items.isEmpty)
        #expect(module.downloads.cards.count == 1)
    }

    // MARK: Cmd-V routing

    @Test func pasteDoesNothingWhileAnotherTabOrHomeIsShown() {
        let board = TestPasteboard().text("Notes")
        #expect(!module.paste(from: board.board))
        module.visibilityChanged(.glance)
        #expect(!module.paste(from: board.board))
        module.visibilityChanged(.full)
        module.visibilityChanged(.hidden)
        #expect(!module.paste(from: board.board))
        #expect(module.items.isEmpty)
    }

    @Test func thePointerOnTheShelfTakesTheKeyboardAndCommandVPastes() throws {
        let keyboard = KeyboardRecorder()
        let keys = FakePasteKeys()
        let board = TestPasteboard().text("From the keyboard")
        let module = ShelfModule(
            store: ShelfStore(root: temp.url.appendingPathComponent("Shelf2")), drags: FakeDragWatcher(),
            sharing: FakeSharing(), previewer: FakePreviewer(), makeDownloader: FakeDownloaders().make,
            makeProber: FakeProbers().make, links: FakeLinks()
        )
        module.pasteKeys = keys
        module.pasteboard = { board.board }
        module.attach(keyboard.context)

        // Not shown: the pointer takes nothing.
        module.pointerOnShelf(true)
        #expect(keyboard.sessions.isEmpty)
        #expect(!keys.isListening)

        module.visibilityChanged(.full)
        module.pointerOnShelf(true)
        #expect(keyboard.sessions.count == 1)
        #expect(keys.isListening)

        keys.pressCommandV()
        #expect(module.items.map(\.name) == ["From the keyboard.txt"])

        // The pointer leaves the Shelf: the keyboard goes back and Cmd-V is the other app's again.
        module.pointerOnShelf(false)
        #expect(keyboard.sessions.last?.isActive == false)
        #expect(!keys.isListening)
    }

    @Test func theKeyboardGoesBackWhenTheShelfIsHiddenOrTheShellEndsIt() throws {
        let keyboard = KeyboardRecorder()
        let keys = FakePasteKeys()
        let module = ShelfModule(
            store: ShelfStore(root: temp.url.appendingPathComponent("Shelf3")), drags: FakeDragWatcher(),
            sharing: FakeSharing(), previewer: FakePreviewer(), makeDownloader: FakeDownloaders().make,
            makeProber: FakeProbers().make, links: FakeLinks()
        )
        module.pasteKeys = keys
        module.attach(keyboard.context)
        module.visibilityChanged(.full)

        module.pointerOnShelf(true)
        module.visibilityChanged(.hidden)
        #expect(keyboard.sessions.last?.isActive == false)
        #expect(!keys.isListening)

        module.visibilityChanged(.full)
        module.pointerOnShelf(true)
        keyboard.sessions.last?.finish(.resignedKey)
        #expect(!keys.isListening)
        // The next entry takes it again.
        module.pointerOnShelf(false)
        module.pointerOnShelf(true)
        #expect(keyboard.sessions.count == 3)
        #expect(keys.isListening)
    }

    @Test func onlyCommandVIsThePasteKey() throws {
        func key(_ characters: String, _ code: UInt16, _ flags: NSEvent.ModifierFlags) -> NSEvent {
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil,
                characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code
            )!
        }
        #expect(ShelfPasteKey.isPaste(key("v", 9, .command)))
        // A Russian layout: the same key, another letter.
        #expect(ShelfPasteKey.isPaste(key("\u{043C}", 9, .command)))
        #expect(!ShelfPasteKey.isPaste(key("v", 9, [])))
        #expect(!ShelfPasteKey.isPaste(key("v", 9, [.command, .shift])))
        #expect(!ShelfPasteKey.isPaste(key("c", 8, .command)))
    }

    // MARK: Drops

    @Test func textDroppedOnFilesTrayIsMaterialised() throws {
        drags.send(.started)
        #expect(module.drop([ShelfDrop.text("Dragged from Safari")], on: .filesTray))
        let item = try #require(module.items.first)
        #expect(item.name == "Dragged from Safari.txt")
        #expect(!module.isDragActive)
    }

    @Test func anImageDroppedOnTheShelfBodyIsAPNG() throws {
        #expect(module.dropOnShelf([ShelfDrop.image(PasteFixtures.tiff)]))
        #expect(PasteFixtures.isPNG(try contents(try #require(module.items.first))))
    }

    @Test func textOnAirDropOrConvertIsRefused() {
        drags.send(.started)
        #expect(!module.drop([ShelfDrop.text("x")], on: .airDrop))
        #expect(!module.drop([ShelfDrop.text("x")], on: .convert))
        #expect(module.items.isEmpty)
        #expect(sharing.sent.isEmpty)
    }

    @Test func aFileDropKeepsTodaysPath() async throws {
        let original = try temp.file("photo.jpg")
        drags.send(.started)
        #expect(module.drop([ShelfDrop.url(original)], on: .filesTray))
        await module.settle()
        #expect(module.items.map(\.name) == ["photo.jpg"])
    }

    @Test func oneDragSessionLandsOnce() {
        drags.send(.started)
        #expect(module.drop([ShelfDrop.text("Once")], on: .filesTray))
        #expect(!module.dropOnShelf([ShelfDrop.text("Once")]))
        #expect(module.items.count == 1)
    }
}

/// A shell that grants keyboard sessions and records them.
@MainActor
final class KeyboardRecorder {
    private(set) var sessions: [KeyboardSession] = []

    lazy var context = ModuleContext(
        now: { 0 }, changed: {}, peek: { _ in }, showSection: { _ in }, holdOpen: { _, _ in },
        keyboard: { [weak self] onEnd in
            let session = KeyboardSession(section: .shelf, onEnd: onEnd) { $0.finish(.ended) }
            self?.sessions.append(session)
            return session
        }
    )
}

@MainActor
final class FakePasteKeys: PasteKeyMonitoring {
    private var onPaste: (@MainActor () -> Void)?
    var isListening: Bool { onPaste != nil }

    func start(_ onPaste: @escaping @MainActor () -> Void) { self.onPaste = onPaste }
    func stop() { onPaste = nil }
    func pressCommandV() { onPaste?() }
}

// MARK: - The Pocket

@MainActor
struct PocketPasteTests {
    private let temp: TempDir
    private let shell = ContextRecorder()
    private let store: ShelfStore
    private let shelf: ShelfModule

    init() throws {
        temp = try TempDir()
        store = ShelfStore(root: temp.url.appendingPathComponent("Shelf"))
        shelf = ShelfModule(
            store: store, drags: FakeDragWatcher(), sharing: FakeSharing(), previewer: FakePreviewer(),
            makeDownloader: FakeDownloaders().make, makeProber: FakeProbers().make, links: FakeLinks()
        )
        shelf.attach(shell.context)
    }

    private func pocket() -> PocketModel {
        let model = PocketModel(actions: PocketActions(shelf: shelf))
        model.open()
        return model
    }

    private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

    @Test func pastedTextIsHeldAsAnOwnedFileUnderTheShelfStorage() throws {
        let model = pocket()
        #expect(model.paste(from: TestPasteboard().text("Pocket notes").board))

        let entry = try #require(model.entries.first)
        #expect(entry.owned)
        #expect(entry.name == "Pocket notes.txt")
        #expect(entry.url.path.hasPrefix(store.root.standardizedFileURL.path + "/"))
        #expect(String(decoding: try Data(contentsOf: entry.url), as: UTF8.self) == "Pocket notes")
        #expect(shelf.items.isEmpty)

        model.remove(entry.id)
        #expect(!exists(entry.url))
    }

    @Test func aPastedImageIsAPNGAndClosingThePocketDeletesIt() throws {
        let model = pocket()
        model.paste(from: TestPasteboard().data(PasteFixtures.png, .png).board)
        let url = try #require(model.entries.first?.url)
        #expect(PasteFixtures.isPNG(try Data(contentsOf: url)))

        model.discard()
        #expect(!exists(url))
    }

    @Test func aClosedPocketTakesNoPaste() {
        let model = PocketModel(actions: PocketActions(shelf: shelf))
        #expect(!model.paste(from: TestPasteboard().text("Nope").board))
        #expect(model.entries.isEmpty)
    }

    @Test func filesTrayCopiesItOntoTheShelfAndThePocketFileGoes() async throws {
        let model = pocket()
        model.paste(from: TestPasteboard().text("Moving on").board)
        let url = try #require(model.entries.first?.url)

        await model.filesTray()

        #expect(model.entries.isEmpty)
        #expect(shelf.items.map(\.name) == ["Moving on.txt"])
        #expect(!exists(url))
        #expect(exists(shelf.fileURL(of: shelf.items[0])))
    }

    @Test func pastedFilesAreHeldByReferenceAndNotOwned() throws {
        let file = try temp.file("report.pdf")
        let model = pocket()
        #expect(model.paste(from: TestPasteboard().files([file]).board))
        #expect(model.entries.map(\.owned) == [false])
        model.discard()
        #expect(exists(file))
    }

    @Test func textDroppedOnTheHoldAreaIsHeld() throws {
        let model = pocket()
        #expect(model.drop([ShelfDrop.html(PasteFixtures.html("<p>Dragged <i>text</i></p>"))]))
        let entry = try #require(model.entries.first)
        #expect(entry.owned)
        #expect(entry.name == "Dragged text.txt")
    }

    @Test func textDroppedOnThePocketsFilesTrayGoesToTheShelf() throws {
        let model = pocket()
        #expect(model.dropOnTile([ShelfDrop.text("Straight to the shelf")], tile: .filesTray))
        #expect(shelf.items.map(\.name) == ["Straight to the shelf.txt"])
        #expect(model.entries.isEmpty)
    }

    @Test func twoPastesOfTheSameTextGetDistinctNames() {
        let model = pocket()
        model.paste(from: TestPasteboard().text("Same").board)
        model.paste(from: TestPasteboard().text("Same").board)
        #expect(model.entries.map(\.name) == ["Same.txt", "Same 2.txt"])
    }

    @Test func leftoverPocketFilesAreClearedOnTheNextLaunch() throws {
        let model = pocket()
        model.paste(from: TestPasteboard().text("Left behind").board)
        let url = try #require(model.entries.first?.url)
        _ = ShelfStore(root: store.root)
        #expect(!exists(url))
    }

    @Test func commandVInTheKeyPocketWindowPastes() throws {
        let model = pocket()
        let board = TestPasteboard().text("Window paste")
        let window = PocketWindow(model: model, pasteboard: { board.board })
        let event = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: window.windowNumber,
            context: nil, characters: "v", charactersIgnoringModifiers: "v", isARepeat: false, keyCode: 9
        )!
        #expect(window.performKeyEquivalent(with: event))
        #expect(model.entries.map(\.name) == ["Window paste.txt"])
    }
}

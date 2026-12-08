import Foundation
import Testing
@testable import Overhead

/// Drop zones: a file drag reaching the notch offers Files Tray, AirDrop and Convert;
/// each tile takes the payload exactly once, and a drag that ends elsewhere does nothing.
@MainActor
struct ShelfDropTilesTests {
    private let temp: TempDir
    private let drags = FakeDragWatcher()
    private let sharing = FakeSharing()
    private let shell = ContextRecorder()
    private let converter = FakeImageConverter()
    private let downloaders = FakeDownloaders()
    private let module: ShelfModule
    private let store: ShelfStore
    private let pictures: URL

    init() throws {
        temp = try TempDir()
        pictures = temp.url.appendingPathComponent("Pictures", isDirectory: true)
        let downloads = temp.url.appendingPathComponent("Downloads", isDirectory: true)
        for folder in [pictures, downloads] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        let clock = StoreClock()
        store = ShelfStore(root: temp.url.appendingPathComponent("Shelf"), now: { clock.now }, bootTime: { clock.bootTime })
        module = Self.makeModule(
            temp: temp, store: store, drags: drags, sharing: sharing, converter: converter, downloaders: downloaders,
            shell: shell, catalogue: ConvertCatalogue()
        )
    }

    private static func makeModule(
        temp: TempDir, store: ShelfStore, drags: FakeDragWatcher, sharing: FakeSharing, converter: FakeImageConverter,
        downloaders: FakeDownloaders, shell: ContextRecorder, catalogue: ConvertCatalogue
    ) -> ShelfModule {
        let module = ShelfModule(
            store: store, drags: drags, sharing: sharing, previewer: FakePreviewer(),
            makeDownloader: downloaders.make, makeProber: FakeProbers().make,
            makePlaylistProber: FakePlaylistProbers().make,
            downloadsFolder: temp.url.appendingPathComponent("Downloads", isDirectory: true), links: FakeLinks(),
            opener: FakeOpener(),
            convert: ConvertSetup(
                catalogue: catalogue,
                backends: ConversionBackends(
                    image: converter, pdf: FakePDFTool(), media: FakeMediaConverter(), archive: FakeArchiver(),
                    office: FakeOfficeExporter()
                ),
                ledger: temp.url.appendingPathComponent("Convert", isDirectory: true)
            )
        )
        module.attach(shell.context)
        return module
    }

    private func picture(_ name: String = "photo.png") throws -> URL {
        let url = pictures.appendingPathComponent(name)
        try Data("original".utf8).write(to: url)
        return url
    }

    private func startDrag(_ urls: [URL]) {
        drags.payloadURLs = urls
        drags.send(.started)
    }

    // MARK: - Which tiles

    @Test func aConvertibleFileOffersAllThreeTiles() throws {
        startDrag([try picture()])
        #expect(module.dropTiles == [.filesTray, .airDrop, .convert])
    }

    @Test func aWebLinkGetsNoConvertTile() {
        startDrag([URL(string: "https://youtu.be/Xy12AbCd-34")!])
        #expect(module.dropTiles == [.filesTray, .airDrop])
    }

    @Test func aPayloadThatCannotBeReadGetsNoConvertTile() {
        startDrag([])
        #expect(module.dropTiles == [.filesTray, .airDrop])
    }

    @Test func thePayloadIsReadOncePerDrag() throws {
        startDrag([try picture()])
        _ = module.dropTiles
        _ = module.dropTiles
        #expect(drags.payloadReads == 1)
    }

    // MARK: - Each tile acts exactly once

    @Test func filesTrayParksTheFilesOnceEvenIfTheShelfAlsoAccepts() async throws {
        let file = try picture()
        startDrag([file])

        #expect(module.drop([file], on: .filesTray))
        #expect(!module.dropOnShelf([file]))
        drags.send(.ended)
        await module.settle()

        #expect(module.items.map(\.name) == ["photo.png"])
        #expect(sharing.sent.isEmpty)
        #expect(module.pendingConvert == nil)
    }

    @Test func aSecondTileDropInTheSameDragIsRefused() async throws {
        let file = try picture()
        startDrag([file])

        #expect(module.drop([file], on: .filesTray))
        #expect(!module.drop([file], on: .airDrop))
        await module.settle()

        #expect(module.items.count == 1)
        #expect(sharing.sent.isEmpty)
    }

    @Test func airDropSendsTheFilesOnceAndParksNothing() async throws {
        let file = try picture()
        startDrag([file])

        #expect(module.drop([file], on: .airDrop))
        #expect(!module.dropOnShelf([file]))
        await module.settle()

        #expect(sharing.sent == [[file]])
        #expect(module.items.isEmpty)
    }

    @Test func convertKeepsTheSelectionForThePickerAndDoesNothingElse() async throws {
        let file = try picture()
        startDrag([file])

        #expect(module.drop([file], on: .convert))
        #expect(!module.dropOnShelf([file]))
        await module.settle()

        #expect(module.pendingConvert == [file])
        #expect(module.items.isEmpty)
        #expect(sharing.sent.isEmpty)
        #expect(module.conversions.board.jobs.isEmpty)
    }

    @Test func aWebLinkOnFilesTrayKeepsTodaysChoosingCard() async {
        let link = URL(string: "https://youtu.be/Xy12AbCd-34")!
        startDrag([link])

        #expect(module.drop([link], on: .filesTray))
        await module.settle()
        #expect(module.downloads.cards.count == 1)
        #expect(module.downloads.cards.first?.isChoosing == true)
    }

    @Test func convertRefusesFilesItCannotConvert() async {
        let link = URL(string: "https://youtu.be/Xy12AbCd-34")!
        startDrag([link])

        #expect(!module.drop([link], on: .convert))
        #expect(module.pendingConvert == nil)
        #expect(module.downloads.cards.isEmpty)
    }

    @Test func aTileDropReleasesTheHoldAtOnce() async throws {
        let file = try picture()
        startDrag([file])

        module.drop([file], on: .convert)

        #expect(!module.isDragActive)
        #expect(shell.holds.map(\.held) == [true, false])
        drags.send(.ended)
        #expect(shell.holds.map(\.held) == [true, false])
    }

    @Test func theNextDragAcceptsAgain() async throws {
        let first = try picture("a.png")
        let second = try picture("b.png")
        startDrag([first])
        module.drop([first], on: .filesTray)
        drags.send(.ended)

        startDrag([second])
        #expect(module.drop([second], on: .filesTray))
        await module.settle()
        #expect(Set(module.items.map(\.name)) == ["a.png", "b.png"])
    }

    @Test func aShelfDropWithNoDragUnderWayStillParks() async throws {
        #expect(module.dropOnShelf([try picture()]))
        await module.settle()
        #expect(module.items.count == 1)
    }

    // MARK: - Release without acting

    @Test func aDragEndingElsewhereOrCancelledWithEscActsOnNothing() throws {
        startDrag([try picture()])
        drags.send(.ended)

        #expect(!module.isDragActive)
        #expect(shell.holds.map(\.held) == [true, false])
        #expect(module.items.isEmpty)
        #expect(sharing.sent.isEmpty)
        #expect(module.pendingConvert == nil)
        #expect(module.conversions.board.jobs.isEmpty)
    }

    @Test func thePanelGoingAwayClosesThePickerWithoutConverting() async throws {
        let file = try picture()
        startDrag([file])
        module.drop([file], on: .convert)
        drags.send(.ended)

        module.visibilityChanged(.hidden)

        #expect(module.pendingConvert == nil)
        #expect(module.conversions.board.jobs.isEmpty)
    }

    // MARK: - The picker stays after mouse-up

    @Test func thePickerOutlastsTheDragEnd() async throws {
        let file = try picture()
        startDrag([file])
        module.drop([file], on: .convert)
        drags.send(.ended)
        module.visibilityChanged(.full)

        #expect(module.pendingConvert == [file])
        #expect(module.pendingConvertActions.first == .pngToJPG)
    }

    @Test func choosingAnActionConvertsTheDroppedFilesAndClosesThePicker() async throws {
        let file = try picture()
        startDrag([file])
        module.drop([file], on: .convert)
        drags.send(.ended)

        module.choosePendingConvert(.pngToJPG)
        await module.settle()

        #expect(module.pendingConvert == nil)
        #expect(module.conversions.board.jobs.map(\.action) == [.pngToJPG])
    }

    @Test func cancellingThePickerConvertsNothing() async throws {
        let file = try picture()
        startDrag([file])
        module.drop([file], on: .convert)

        module.cancelPendingConvert()

        #expect(module.pendingConvert == nil)
        #expect(module.conversions.board.jobs.isEmpty)
    }

    // MARK: - The picker

    private func dropOnConvert(_ files: [URL]) {
        startDrag(files)
        module.drop(files, on: .convert)
        drags.send(.ended)
    }

    @Test func thePickerOffersAtMostFourActionsForTheType() throws {
        let file = try picture()
        #expect(module.convertActions(for: [file]).count > 4)
        dropOnConvert([file])
        #expect(module.pendingConvertActions == [.pngToJPG, .pngToHEIC, .compressPNG, .imagesToPDF])
    }

    @Test func withNoChoiceYetNothingIsHighlighted() throws {
        dropOnConvert([try picture()])
        #expect(module.pendingConvertHighlight == nil)
    }

    @Test func theLastChoiceForTheTypeIsHighlightedAndAlwaysOffered() async throws {
        let earlier = try picture("earlier.png")
        module.convert([earlier], action: .zip, origin: .shelf)
        await module.settle()

        dropOnConvert([try picture()])

        #expect(module.pendingConvertHighlight == .zip)
        #expect(module.pendingConvertActions.count == 4)
        #expect(module.pendingConvertActions.contains(.zip))
        #expect(module.pendingConvertActions.first == .pngToJPG)
    }

    @Test func choosingConvertsOnceAndASecondChoiceDoesNothing() async throws {
        dropOnConvert([try picture()])

        module.choosePendingConvert(.pngToHEIC)
        module.choosePendingConvert(.pngToJPG)
        await module.settle()

        #expect(module.conversions.board.jobs.map(\.action) == [.pngToHEIC])
        #expect(module.screen == .files)
    }

    @Test func anOfficeFileDroppedOnConvertIsExportedAtOnceWithoutThePicker() async throws {
        let docx = try picture("Report.docx")
        startDrag([docx])

        #expect(module.drop([docx], on: .convert))
        await module.settle()

        #expect(module.pendingConvert == nil)
        #expect(module.conversions.board.jobs.map(\.action) == [.officePDF(.word)])
        #expect(module.conversions.board.jobs.first?.owner == .dropped)
    }

    @Test func thePickerSaysWhyActionsAreMissing() throws {
        let catalogue = ConvertCatalogue(isAvailable: { $0 != .ffmpeg })
        let module = Self.makeModule(
            temp: temp, store: store, drags: drags, sharing: sharing, converter: converter, downloaders: downloaders,
            shell: shell, catalogue: catalogue
        )
        let clip = try picture("clip.mov")
        startDrag([clip])
        module.drop([clip], on: .convert)

        #expect(module.pendingConvertNotes == [ConvertBackend.ffmpeg.missingNote!])
        #expect(!module.pendingConvertActions.isEmpty)
    }

    // MARK: - Screens

    @Test func theTabMovesFromTheTilesToThePickerAndBack() throws {
        #expect(module.screen == .files)
        let file = try picture()
        startDrag([file])
        #expect(module.screen == .dropTiles)
        module.drop([file], on: .convert)
        #expect(module.screen == .convertPicker)
        module.cancelPendingConvert()
        #expect(module.screen == .files)
    }

    // MARK: - One claim per drag session (review)

    @Test func theShelfBodyFirstThenATileTheTileIsRefused() async throws {
        let file = try picture()
        startDrag([file])

        #expect(module.dropOnShelf([file]))
        #expect(!module.drop([file], on: .convert))
        #expect(!module.drop([file], on: .airDrop))
        await module.settle()

        #expect(module.items.map(\.name) == ["photo.png"])
        #expect(module.pendingConvert == nil)
        #expect(sharing.sent.isEmpty)
    }

    @Test func aSecondShelfBodyCallbackInTheSameDragIsRefused() async throws {
        let file = try picture()
        startDrag([file])
        #expect(module.dropOnShelf([file]))
        #expect(!module.dropOnShelf([file]))
        await module.settle()
        #expect(module.items.count == 1)
    }

    /// Two quick drags, the watcher missing the second's start: the new drag pasteboard
    /// session still counts as a new drop, never as the first one arriving twice.
    @Test func aNewDragSessionIsNeverDiscardedEvenIfItsStartWasMissed() async throws {
        let first = try picture("a.png")
        let second = try picture("b.png")
        startDrag([first])
        #expect(module.drop([first], on: .filesTray))

        drags.dragSession += 1
        #expect(module.dropOnShelf([second]))
        await module.settle()

        #expect(Set(module.items.map(\.name)) == ["a.png", "b.png"])
    }

    @Test func aNewDragSessionOnATileIsAcceptedRightAfterAnother() async throws {
        let first = try picture("a.png")
        let second = try picture("b.png")
        startDrag([first])
        #expect(module.drop([first], on: .airDrop))
        drags.send(.ended)

        drags.dragSession += 1
        #expect(module.drop([second], on: .airDrop))
        #expect(sharing.sent == [[first], [second]])
    }
}

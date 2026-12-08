import Testing
@testable import Overhead

/// The pocket names its tiles by where files go; the notch's tiles keep their own titles.
@MainActor
struct PocketLookTests {
    @Test func thePocketsFilesTrayTileReadsShelf() {
        #expect(PocketLook.title(of: .filesTray) == "Shelf")
    }

    @Test func theOtherTilesKeepTheShelfsTitles() {
        #expect(PocketLook.title(of: .airDrop) == ShelfModule.DropTile.airDrop.title)
        #expect(PocketLook.title(of: .convert) == ShelfModule.DropTile.convert.title)
    }

    @Test func theNotchTileStillSaysFilesTray() {
        #expect(ShelfModule.DropTile.filesTray.title == "Files Tray")
    }
}

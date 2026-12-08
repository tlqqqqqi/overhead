import Foundation
import Testing
@testable import Overhead

struct ConvertCatalogueTests {
    private let suite = "ConvertCatalogueTests-\(UUID().uuidString)"

    private func defaults() -> UserDefaults {
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }

    private let png = URL(fileURLWithPath: "/tmp/a/photo.png")
    private let png2 = URL(fileURLWithPath: "/tmp/b/other.PNG")
    private let jpg = URL(fileURLWithPath: "/tmp/a/photo.jpg")
    private let text = URL(fileURLWithPath: "/tmp/a/notes.txt")

    private let heic = URL(fileURLWithPath: "/tmp/a/photo.HEIC")
    private let images = ConvertCatalogue(actions: ConvertAction.images)

    @Test func aPNGSelectionOffersJPGHEICAndCompress() {
        #expect(images.actions(for: [png]) == [.pngToJPG, .pngToHEIC, .compressPNG])
        #expect(images.actions(for: [png, png2]) == [.pngToJPG, .pngToHEIC, .compressPNG])
    }

    @Test func aJPGSelectionOffersPNGHEICAndCompress() {
        #expect(images.actions(for: [jpg]) == [.jpgToPNG, .jpgToHEIC, .compressJPG])
    }

    @Test func aHEICSelectionOffersJPGPNGAndCompress() {
        #expect(images.actions(for: [heic]) == [.heicToJPG, .heicToPNG, .compressHEIC])
    }

    @Test func theCompressActionKeepsTheFormatAndSaysWhatItDoes() {
        let compress = try! #require(images.compressAction(for: [jpg]))
        #expect(compress == .compressJPG)
        #expect(compress.outputExtension == "jpg")
        #expect(compress.route == "Compress JPG")
        #expect(ConvertAction.pngToJPG.route == "PNG to JPG")
    }

    @Test func anUnknownOrMixedSelectionOffersNoImageConversion() {
        #expect(images.actions(for: [text]).isEmpty)
        #expect(images.actions(for: [png, jpg]).isEmpty)
        #expect(images.actions(for: []).isEmpty)
    }

    @Test func anActionWhoseBackendIsUnavailableIsHidden() {
        let catalogue = ConvertCatalogue(actions: ConvertAction.images, isAvailable: { $0 != .imageIO })
        #expect(catalogue.actions(for: [png]).isEmpty)
    }

    @Test func theLastChoiceIsRememberedPerTypeUnderItsKey() {
        let store = defaults()
        let catalogue = ConvertCatalogue(defaults: store)
        #expect(catalogue.remembered(for: [png]) == nil)
        catalogue.remember(.pngToJPG, for: [png])
        #expect(store.string(forKey: "module.shelf.convert.png") == ConvertAction.pngToJPG.id)
        #expect(catalogue.remembered(for: [png2]) == .pngToJPG)
        // Another type has its own memory.
        #expect(catalogue.remembered(for: [jpg]) == nil)
        // A new catalogue on the same defaults still knows it.
        #expect(ConvertCatalogue(defaults: store).remembered(for: [png]) == .pngToJPG)
    }

    @Test func theRememberedChoiceIsValidatedAgainForEachSelection() {
        let store = defaults()
        ConvertCatalogue(defaults: store).remember(.pngToJPG, for: [png])
        // Its backend went away: no longer offered, so not remembered either.
        #expect(ConvertCatalogue(isAvailable: { _ in false }, defaults: store).remembered(for: [png]) == nil)
        // A stale or foreign value under the key is ignored.
        store.set(ConvertAction.jpgToPNG.id, forKey: "module.shelf.convert.png")
        #expect(ConvertCatalogue(defaults: store).remembered(for: [png]) == nil)
        store.set("no.such.action", forKey: "module.shelf.convert.png")
        #expect(ConvertCatalogue(defaults: store).remembered(for: [png]) == nil)
    }

    @Test func anActionNotOfferedForTheSelectionIsNotRemembered() {
        let store = defaults()
        ConvertCatalogue(defaults: store).remember(.jpgToPNG, for: [png])
        #expect(store.string(forKey: "module.shelf.convert.png") == nil)
    }

    @Test func officeFilesTakeTheirAppsPDFExportAsTheSmartDefault() {
        let catalogue = ConvertCatalogue()
        for app in OfficeApp.allCases {
            let file = URL(fileURLWithPath: "/tmp/a/doc.\(app.fileExtension)")
            #expect(catalogue.smartDefault(for: [file]) == .officePDF(app), "\(app)")
        }
        #expect(catalogue.smartDefault(for: [png]) == nil)
        #expect(catalogue.smartDefault(for: [URL(fileURLWithPath: "/tmp/a/a.docx"), URL(fileURLWithPath: "/tmp/a/b.pages")]) == nil)
    }

    @Test func anOfficeAppThatIsNotInstalledOffersNoExport() {
        let catalogue = ConvertCatalogue(isAvailable: { $0 != .office(.word) })
        let docx = URL(fileURLWithPath: "/tmp/a/doc.docx")
        #expect(catalogue.smartDefault(for: [docx]) == nil)
        #expect(!catalogue.actions(for: [docx]).contains(.officePDF(.word)))
        #expect(catalogue.actions(for: [URL(fileURLWithPath: "/tmp/a/doc.pages")]).contains(.officePDF(.pages)))
    }

    @Test func aFileWithNoOrAnUnknownExtensionCanBeZippedAndCompressed() throws {
        let temp = try TempDir()
        let bare = temp.url.appendingPathComponent("Makefile")
        let odd = temp.url.appendingPathComponent("dump.zzqqx")
        for file in [bare, odd] { try Data("x".utf8).write(to: file) }
        let catalogue = ConvertCatalogue()
        for file in [bare, odd] {
            #expect(catalogue.actions(for: [file]) == [.compressAsZip, .zip], "\(file.lastPathComponent)")
            #expect(catalogue.compressAction(for: [file]) == .compressAsZip)
        }
        #expect(catalogue.actions(for: [bare, odd]) == [.compressAsZip, .zip])
        // Mixed with a known type: what fits both.
        #expect(catalogue.actions(for: [bare, png]) == [.zip])
        #expect(catalogue.actions(for: [bare, text]) == [.compressAsZip, .zip])
    }
}

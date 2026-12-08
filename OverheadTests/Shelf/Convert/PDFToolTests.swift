import AppKit
import CoreGraphics
import CoreText
import Foundation
import ImageIO
import PDFKit
import Testing
import UniformTypeIdentifiers
@testable import Overhead

enum PDFFixture {
    /// A PDF whose page k reads "<label> page k"; with an image of `imagePixels` drawn
    /// 500 points wide on each page when given; locked by `password` when given.
    static func make(at url: URL, label: String, pages: Int, imagePixels: Int? = nil, password: String? = nil) throws {
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        var info: [CFString: Any] = [:]
        if let password {
            info[kCGPDFContextUserPassword] = password
            info[kCGPDFContextOwnerPassword] = password
        }
        let context = try #require(CGContext(url as CFURL, mediaBox: &box, info as CFDictionary))
        let image = try imagePixels.map { side -> CGImage in
            var pixels = [UInt8](repeating: 0, count: side * side * 4)
            var seed: UInt32 = 3
            for i in 0..<(side * side) {
                seed = seed &* 1_664_525 &+ 1_013_904_223
                pixels[i * 4] = UInt8(truncatingIfNeeded: seed >> 24)
                pixels[i * 4 + 1] = UInt8(truncatingIfNeeded: i / side)
                pixels[i * 4 + 3] = 255
            }
            let bitmap = try #require(CGContext(
                data: &pixels, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            return try #require(bitmap.makeImage())
        }
        for page in 1...pages {
            context.beginPDFPage(nil)
            if let image { context.draw(image, in: CGRect(x: 56, y: 200, width: 500, height: 500)) }
            let text = NSAttributedString(string: "\(label) page \(page)", attributes: [.font: NSFont.systemFont(ofSize: 24)])
            context.textPosition = CGPoint(x: 56, y: 100)
            CTLineDraw(CTLineCreateWithAttributedString(text), context)
            context.endPDFPage()
        }
        context.closePDF()
    }

    /// A two-page PDF whose page tree lists page 2 as an object that does not exist: PDFKit
    /// still counts two pages, Core Graphics cannot read the second.
    static func brokenSecondPage(at url: URL) throws {
        let content = "BT /F1 12 Tf 10 10 Td (Hi) Tj ET"
        let objects = [
            "<< /Type /Catalog /Pages 2 0 R >>",
            "<< /Type /Pages /Kids [3 0 R 99 0 R] /Count 2 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 200 200] /Contents 4 0 R >>",
            "<< /Length \(content.utf8.count) >>\nstream\n\(content)\nendstream",
        ]
        var text = "%PDF-1.4\n"
        var offsets: [Int] = []
        for (index, object) in objects.enumerated() {
            offsets.append(text.utf8.count)
            text += "\(index + 1) 0 obj\n\(object)\nendobj\n"
        }
        let xref = text.utf8.count
        text += "xref\n0 \(objects.count + 1)\n0000000000 65535 f \n"
        for offset in offsets { text += String(format: "%010d 00000 n \n", offset) }
        text += "trailer\n<< /Size \(objects.count + 1) /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF\n"
        try Data(text.utf8).write(to: url)
    }

    static func texts(_ url: URL) throws -> [String] {
        let document = try #require(PDFDocument(url: url))
        return (0..<document.pageCount).map { document.page(at: $0)?.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "" }
    }

    /// The pixel widths of the images on page 1.
    static func imageWidths(_ url: URL) throws -> [Int] {
        let document = try #require(CGPDFDocument(url as CFURL))
        let page = try #require(document.page(at: 1)?.dictionary)
        var resources: CGPDFDictionaryRef?
        var objects: CGPDFDictionaryRef?
        guard CGPDFDictionaryGetDictionary(page, "Resources", &resources), let resources,
              CGPDFDictionaryGetDictionary(resources, "XObject", &objects), let objects
        else { return [] }
        final class Box { var widths: [Int] = [] }
        let box = Box()
        CGPDFDictionaryApplyBlock(objects, { _, object, _ in
            var stream: CGPDFStreamRef?
            if CGPDFObjectGetValue(object, .stream, &stream), let stream, let dict = CGPDFStreamGetDictionary(stream) {
                var width: CGPDFInteger = 0
                if CGPDFDictionaryGetInteger(dict, "Width", &width) { box.widths.append(width) }
            }
            return true
        }, nil)
        return box.widths
    }
}

struct PDFToolTests {
    private let temp: TempDir
    private let tool = PDFKitTool()

    init() throws { temp = try TempDir() }

    private func url(_ name: String) -> URL { temp.url.appendingPathComponent(name) }

    @Test func mergingKeepsTheSelectionOrderAndEveryPage() async throws {
        try PDFFixture.make(at: url("b.pdf"), label: "Bravo", pages: 1)
        try PDFFixture.make(at: url("a.pdf"), label: "Alpha", pages: 2)
        try await tool.merge([url("b.pdf"), url("a.pdf")], to: url("out.pdf"))
        #expect(try PDFFixture.texts(url("out.pdf")) == ["Bravo page 1", "Alpha page 1", "Alpha page 2"])
        #expect(tool.isValid(url("out.pdf")))
    }

    @Test func aLockedPDFFailsWithAClearReason() async throws {
        try PDFFixture.make(at: url("a.pdf"), label: "Alpha", pages: 1)
        try PDFFixture.make(at: url("locked.pdf"), label: "Secret", pages: 1, password: "pw")
        await #expect(throws: ConversionError("locked.pdf is password-protected")) {
            try await tool.merge([url("a.pdf"), url("locked.pdf")], to: url("out.pdf"))
        }
    }

    @Test func imagesBecomeOnePageEachInOrderUprightAtTheirSize() async throws {
        try ImageFixture.png(at: url("wide.png"), width: 300, height: 100)
        try ImageFixture.png(at: url("turned.png"), width: 200, height: 100, orientation: 6)
        try await tool.makePDF(from: [url("wide.png"), url("turned.png")], to: url("out.pdf"))
        let document = try #require(PDFDocument(url: url("out.pdf")))
        #expect(document.pageCount == 2)
        #expect(document.page(at: 0)?.bounds(for: .mediaBox).size == CGSize(width: 300, height: 100))
        // Orientation 6 is a quarter turn: the page stands upright.
        #expect(document.page(at: 1)?.bounds(for: .mediaBox).size == CGSize(width: 100, height: 200))
    }

    @Test func aPDFBecomesOnePNGPerPageInAFolder() async throws {
        try PDFFixture.make(at: url("doc.pdf"), label: "Doc", pages: 3)
        let folder = url("doc (PNG)")
        try await tool.renderPages(of: url("doc.pdf"), into: folder)
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
        #expect(names == ["Page 1.png", "Page 2.png", "Page 3.png"])
        let source = try #require(CGImageSourceCreateWithURL(folder.appendingPathComponent("Page 2.png") as CFURL, nil))
        #expect(CGImageSourceGetType(source) as String? == UTType.png.identifier)
        let props = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        // 612 x 792 points at 144 dpi.
        #expect(props[kCGImagePropertyPixelWidth] as? Int == 1224)
        #expect(props[kCGImagePropertyPixelHeight] as? Int == 1584)
        #expect(tool.isValidFolder(folder))
    }

    @Test func compressingDownsamplesImagesTo150DPIAndKeepsTheTextSearchable() async throws {
        try PDFFixture.make(at: url("big.pdf"), label: "Needle", pages: 2, imagePixels: 2000)
        try await tool.compress(url("big.pdf"), to: url("small.pdf"))
        let before = try #require(url("big.pdf").resourceValues(forKeys: [.fileSizeKey]).fileSize)
        let after = try #require(url("small.pdf").resourceValues(forKeys: [.fileSizeKey]).fileSize)
        #expect(after < before / 2)
        #expect(try PDFFixture.texts(url("small.pdf")) == ["Needle page 1", "Needle page 2"])
        #expect(try PDFDocument(url: url("small.pdf"))?.findString("Needle page 2").isEmpty == false)
        // 500 points = 6.94 inches; at 150 dpi about 1042 pixels.
        let widths = try PDFFixture.imageWidths(url("small.pdf"))
        #expect(widths.count == 1)
        #expect(widths.allSatisfy { (1030...1050).contains($0) })
        #expect(try FileManager.default.contentsOfDirectory(atPath: temp.url.path).sorted() == ["big.pdf", "small.pdf"])
    }

    @Test func aPageThatCannotBeReadFailsEveryPDFAction() async throws {
        try PDFFixture.make(at: url("a.pdf"), label: "Alpha", pages: 1)
        try PDFFixture.brokenSecondPage(at: url("broken.pdf"))
        #expect(PDFDocument(url: url("broken.pdf"))?.pageCount == 2)
        let reason = ConversionError("Couldn't read page 2 of broken.pdf")
        await #expect(throws: reason) { try await tool.merge([url("a.pdf"), url("broken.pdf")], to: url("merged.pdf")) }
        await #expect(throws: reason) { try await tool.renderPages(of: url("broken.pdf"), into: url("pages")) }
        await #expect(throws: reason) { try await tool.compress(url("broken.pdf"), to: url("small.pdf")) }
    }

    @Test func notAPDFIsNotValid() throws {
        try Data("nope".utf8).write(to: url("x.pdf"))
        #expect(!tool.isValid(url("x.pdf")))
    }
}

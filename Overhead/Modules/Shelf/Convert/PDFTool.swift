import CoreGraphics
import Foundation
import ImageIO
import PDFKit
import Quartz
import UniformTypeIdentifiers

/// The PDF work: merge, images to one PDF, a PDF to one PNG per page, and Compress.
protocol PDFTooling: Sendable {
    /// Every page of every input, in the given order.
    func merge(_ inputs: [URL], to output: URL) async throws
    /// One page per image, in the given order, upright, at the image's own size.
    func makePDF(from images: [URL], to output: URL) async throws
    /// "Page 1.png", "Page 2.png", ... in a new folder.
    func renderPages(of pdf: URL, into folder: URL) async throws
    /// Images downsampled to 150 dpi; text stays text, so it stays searchable.
    func compress(_ input: URL, to output: URL) async throws
    /// True when `output` opens as a PDF with at least one page.
    func isValid(_ output: URL) -> Bool
    /// True when `folder` holds at least one PNG and nothing else.
    func isValidFolder(_ folder: URL) -> Bool
}

/// PDFKit for merging and checking, Core Graphics for drawing, and a Quartz filter for
/// Compress: each page is redrawn into a new PDF context through a filter that resamples
/// images to 150 dpi as JPEG, the route Preview's "Reduce File Size" takes. Text and vector
/// drawing pass through as they are, so the text layer is kept; links, form fields and the
/// outline are not carried over by the redraw.
struct PDFKitTool: PDFTooling {
    static let compressDPI = 150
    static let compressQuality = 0.75
    /// PDF to images: 2x, sharp on a Retina screen.
    static let renderDPI: CGFloat = 144

    func merge(_ inputs: [URL], to output: URL) async throws {
        let merged = PDFDocument()
        for input in inputs {
            let document = try open(input)
            for index in 0..<document.pageCount {
                let page = try readablePage(document, index, of: input)
                guard let copy = page.copy() as? PDFPage, copy.pageRef != nil else { throw unreadable(index, of: input) }
                merged.insert(copy, at: merged.pageCount)
            }
        }
        let expected = merged.pageCount
        guard expected > 0, merged.write(to: output), Self.readablePageCount(output) == expected else {
            throw ConversionError("Couldn't write the merged PDF")
        }
    }

    func makePDF(from images: [URL], to output: URL) async throws {
        guard let context = CGContext(output as CFURL, mediaBox: nil, nil) else {
            throw ConversionError("Couldn't write the PDF")
        }
        defer { context.closePDF() }
        for url in images {
            let (image, size) = try upright(url)
            var box = CGRect(origin: .zero, size: size)
            context.beginPage(mediaBox: &box)
            context.draw(image, in: box)
            context.endPage()
        }
    }

    func renderPages(of pdf: URL, into folder: URL) async throws {
        let document = try open(pdf)
        guard document.pageCount > 0 else { throw ConversionError("\(pdf.lastPathComponent) has no pages") }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let scale = Self.renderDPI / 72
        for index in 0..<document.pageCount {
            try Task.checkCancellation()
            let page = try readablePage(document, index, of: pdf)
            var size = page.bounds(for: .mediaBox).size
            if page.rotation % 180 != 0 { size = CGSize(width: size.height, height: size.width) }
            let width = Int((size.width * scale).rounded()), height = Int((size.height * scale).rounded())
            guard width > 0, height > 0, let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { throw ConversionError("Couldn't draw page \(index + 1)") }
            context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            context.scaleBy(x: scale, y: scale)
            page.draw(with: .mediaBox, to: context)
            let file = folder.appendingPathComponent("Page \(index + 1).png")
            guard let image = context.makeImage(),
                  let destination = CGImageDestinationCreateWithURL(file as CFURL, UTType.png.identifier as CFString, 1, nil)
            else { throw ConversionError("Couldn't draw page \(index + 1)") }
            CGImageDestinationAddImage(destination, image, nil)
            guard CGImageDestinationFinalize(destination) else { throw ConversionError("Couldn't save page \(index + 1)") }
        }
    }

    func compress(_ input: URL, to output: URL) async throws {
        _ = try open(input)
        guard let source = CGPDFDocument(input as CFURL) else { throw ConversionError("\(input.lastPathComponent) is not a PDF that can be read") }
        let filterFile = output.deletingLastPathComponent().appendingPathComponent(".overhead-\(UUID().uuidString).qfilter")
        defer { try? FileManager.default.removeItem(at: filterFile) }
        try PropertyListSerialization.data(fromPropertyList: Self.filterProperties, format: .xml, options: 0)
            .write(to: filterFile)
        guard let filter = QuartzFilter(url: filterFile),
              let context = CGContext(output as CFURL, mediaBox: nil, nil)
        else { throw ConversionError("Couldn't compress \(input.lastPathComponent)") }
        guard filter.apply(to: context) else {
            context.closePDF()
            throw ConversionError("Couldn't compress \(input.lastPathComponent)")
        }
        let expected = source.numberOfPages
        guard expected > 0 else {
            context.closePDF()
            throw ConversionError("\(input.lastPathComponent) has no pages")
        }
        for number in 1...expected {
            guard let page = source.page(at: number) else {
                context.closePDF()
                throw unreadable(number - 1, of: input)
            }
            var box = page.getBoxRect(.mediaBox)
            context.beginPage(mediaBox: &box)
            context.drawPDFPage(page)
            context.endPage()
        }
        context.closePDF()
        filter.remove(from: context)
        guard Self.readablePageCount(output) == expected else { throw ConversionError("Couldn't compress \(input.lastPathComponent)") }
    }

    func isValid(_ output: URL) -> Bool {
        guard let document = PDFDocument(url: output) else { return false }
        return document.pageCount > 0
    }

    func isValidFolder(_ folder: URL) -> Bool {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return !names.isEmpty && names.allSatisfy { $0.hasSuffix(".png") }
    }

    /// The same keys as macOS's own "Reduce File Size" filter, at 150 dpi.
    static var filterProperties: [String: Any] { [
        "Domains": ["Applications": true, "Printing": true],
        "FilterType": 1,
        "Name": "Overhead 150 dpi",
        "FilterData": ["ColorSettings": ["ImageSettings": [
            "Compression Quality": compressQuality,
            "ImageCompression": "ImageJPEGCompress",
            "ImageScaleSettings": [
                "ImageResolution": compressDPI, "ImageScaleInterpolate": true, "ImageSizeMax": 0, "ImageSizeMin": 0,
            ],
        ]]],
    ] }

    /// PDFKit hands out a page object even when Core Graphics cannot read the page (it
    /// would draw and copy as a blank page), so the page's own reference is required.
    private func readablePage(_ document: PDFDocument, _ index: Int, of url: URL) throws -> PDFPage {
        guard let page = document.page(at: index), page.pageRef != nil else { throw unreadable(index, of: url) }
        return page
    }

    private func unreadable(_ index: Int, of url: URL) -> ConversionError {
        ConversionError("Couldn't read page \(index + 1) of \(url.lastPathComponent)")
    }

    /// Pages of `url` that Core Graphics can read; nil when it is not a PDF.
    private static func readablePageCount(_ url: URL) -> Int? {
        guard let document = CGPDFDocument(url as CFURL), document.numberOfPages > 0 else { return nil }
        return (1...document.numberOfPages).allSatisfy { document.page(at: $0) != nil } ? document.numberOfPages : nil
    }

    private func open(_ url: URL) throws -> PDFDocument {
        guard let document = PDFDocument(url: url) else { throw ConversionError("\(url.lastPathComponent) is not a PDF that can be read") }
        guard !document.isLocked else { throw ConversionError("\(url.lastPathComponent) is password-protected") }
        return document
    }

    /// The image turned upright by its orientation, and its page size in points (from its dpi).
    private func upright(_ url: URL) throws -> (CGImage, CGSize) {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = props[kCGImagePropertyPixelWidth] as? Int, let height = props[kCGImagePropertyPixelHeight] as? Int
        else { throw ConversionError("\(url.lastPathComponent) is not an image that can be read") }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(width, height),
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            throw ConversionError("\(url.lastPathComponent) is not an image that can be read")
        }
        let dpi = (props[kCGImagePropertyDPIWidth] as? Double).flatMap { $0 > 0 ? $0 : nil } ?? 72
        let scale = 72 / dpi
        return (image, CGSize(width: Double(image.width) * scale, height: Double(image.height) * scale))
    }
}

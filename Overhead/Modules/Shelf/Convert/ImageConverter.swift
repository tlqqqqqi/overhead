import CoreGraphics
import Foundation
import ImageIO

/// Converts one image file into another format, compresses one within its format, and checks
/// a result really is one.
protocol ImageConverting: Sendable {
    func convert(_ input: URL, to output: URL, format: ImageFormat) async throws
    /// Re-encodes `input` as `format` at the format's quality floor, keeping its orientation,
    /// transparency and colour profile.
    func compress(_ input: URL, to output: URL, format: ImageFormat) async throws
    /// True when `output` decodes as an image of `format`.
    func isValid(_ output: URL, format: ImageFormat) -> Bool
}

/// The converters a job can reach, one per kind of work; the Office, PDF, media and archive
/// converters join here with their backends.
struct ConversionBackends: Sendable {
    var image: any ImageConverting = ImageIOConverter()
    var pdf: any PDFTooling = PDFKitTool()
    var media: any MediaConverting = FFmpegConverter()
    var archive: any Archiving = DittoArchiver()
    var office: any OfficeExporting = OfficeExporter()
}

/// Image conversion through ImageIO: the image is copied from its source, so it inherits the
/// source's properties (orientation, colour profile and the rest of its metadata); a format
/// without alpha gets transparency flattened onto white.
struct ImageIOConverter: ImageConverting {
    static let jpegQuality = 0.9
    /// Compress: the lowest quality a photo is re-encoded at ("within quality floors").
    /// PNG is lossless, so its Compress is a plain re-encode and often saves nothing.
    static let compressQuality: [ImageFormat: Double] = [.jpeg: 0.7, .heic: 0.6]

    func convert(_ input: URL, to output: URL, format: ImageFormat) async throws {
        var properties: [CFString: Any] = [
            kCGImageDestinationBackgroundColor: CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1),
        ]
        if format == .jpeg { properties[kCGImageDestinationLossyCompressionQuality] = Self.jpegQuality }
        try write(input, to: output, format: format, properties: properties)
    }

    func compress(_ input: URL, to output: URL, format: ImageFormat) async throws {
        var properties: [CFString: Any] = [:]
        if let quality = Self.compressQuality[format] { properties[kCGImageDestinationLossyCompressionQuality] = quality }
        try write(input, to: output, format: format, properties: properties)
    }

    /// Copies the image from its source, so it inherits the source's properties.
    private func write(_ input: URL, to output: URL, format: ImageFormat, properties: [CFString: Any]) throws {
        guard let source = CGImageSourceCreateWithURL(input as CFURL, nil), CGImageSourceGetCount(source) > 0,
              CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete
        else { throw ConversionError("\(input.lastPathComponent) is not an image that can be read") }
        // Only frame 0 would be written: an animation or a multi-page image would lose the rest.
        guard CGImageSourceGetCount(source) == 1 else {
            throw ConversionError("\(input.lastPathComponent) has several frames; only single images are converted")
        }
        guard let destination = CGImageDestinationCreateWithURL(output as CFURL, format.type.identifier as CFString, 1, nil)
        else { throw ConversionError("Couldn't write a \(format.title) file") }
        CGImageDestinationAddImageFromSource(destination, source, 0, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            throw ConversionError("Couldn't convert \(input.lastPathComponent)")
        }
    }

    func isValid(_ output: URL, format: ImageFormat) -> Bool {
        guard let source = CGImageSourceCreateWithURL(output as CFURL, nil),
              CGImageSourceGetType(source) as String? == format.type.identifier,
              CGImageSourceGetCount(source) > 0
        else { return false }
        return CGImageSourceCreateImageAtIndex(source, 0, nil) != nil
    }
}

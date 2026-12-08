import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import Overhead

struct ImageIOConverterTests {
    private let temp: TempDir

    init() throws { temp = try TempDir() }

    private func properties(_ url: URL) throws -> (type: String, width: Int, height: Int, orientation: Int?) {
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        let type = try #require(CGImageSourceGetType(source)) as String
        let props = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        return (
            type,
            try #require(props[kCGImagePropertyPixelWidth] as? Int),
            try #require(props[kCGImagePropertyPixelHeight] as? Int),
            props[kCGImagePropertyOrientation] as? Int
        )
    }

    @Test func aPNGBecomesAJPEGOfTheSamePixelSize() async throws {
        let input = temp.url.appendingPathComponent("in.png")
        let output = temp.url.appendingPathComponent("out.jpg")
        try ImageFixture.png(at: input, width: 120, height: 80)
        try await ImageIOConverter().convert(input, to: output, format: .jpeg)
        let result = try properties(output)
        #expect(result.type == UTType.jpeg.identifier)
        #expect(result.width == 120 && result.height == 80)
        #expect(ImageIOConverter().isValid(output, format: .jpeg))
        #expect(!ImageIOConverter().isValid(output, format: .png))
    }

    @Test func theOrientationIsKept() async throws {
        let input = temp.url.appendingPathComponent("in.png")
        let output = temp.url.appendingPathComponent("out.jpg")
        try ImageFixture.png(at: input, width: 40, height: 20, orientation: 6)
        try await ImageIOConverter().convert(input, to: output, format: .jpeg)
        #expect(try properties(output).orientation == 6)
    }

    @Test func theColourProfileIsKept() async throws {
        let input = temp.url.appendingPathComponent("in.png")
        let output = temp.url.appendingPathComponent("out.jpg")
        try ImageFixture.png(at: input, width: 20, height: 20, space: CGColorSpace.displayP3)
        try await ImageIOConverter().convert(input, to: output, format: .jpeg)
        let source = try #require(CGImageSourceCreateWithURL(output as CFURL, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        #expect(image.colorSpace?.name == CGColorSpace.displayP3)
    }

    @Test func transparencyIsFlattenedOntoWhite() async throws {
        let input = temp.url.appendingPathComponent("in.png")
        let output = temp.url.appendingPathComponent("out.jpg")
        try ImageFixture.png(at: input, width: 40, height: 20)
        try await ImageIOConverter().convert(input, to: output, format: .jpeg)
        let source = try #require(CGImageSourceCreateWithURL(output as CFURL, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        // Draw into a known RGBA buffer and read the right half (transparent in the PNG).
        var pixels = [UInt8](repeating: 0, count: 40 * 20 * 4)
        let context = try #require(CGContext(
            data: &pixels, width: 40, height: 20, bitsPerComponent: 8, bytesPerRow: 160,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.draw(image, in: CGRect(x: 0, y: 0, width: 40, height: 20))
        let right = (10 * 40 + 35) * 4
        #expect(pixels[right] > 240 && pixels[right + 1] > 240 && pixels[right + 2] > 240)
        let left = (10 * 40 + 5) * 4
        #expect(pixels[left] > 200 && pixels[left + 1] < 60)
    }

    @Test func notAnImageFails() async throws {
        let input = temp.url.appendingPathComponent("in.png")
        try Data("not an image".utf8).write(to: input)
        await #expect(throws: ConversionError.self) {
            try await ImageIOConverter().convert(input, to: temp.url.appendingPathComponent("out.jpg"), format: .jpeg)
        }
    }

    @Test func aJPEGBecomesAPNG() async throws {
        let png = temp.url.appendingPathComponent("in.png")
        let jpg = temp.url.appendingPathComponent("mid.jpg")
        let back = temp.url.appendingPathComponent("out.png")
        try ImageFixture.png(at: png, width: 30, height: 30)
        try await ImageIOConverter().convert(png, to: jpg, format: .jpeg)
        try await ImageIOConverter().convert(jpg, to: back, format: .png)
        #expect(try properties(back).type == UTType.png.identifier)
        #expect(ImageIOConverter().isValid(back, format: .png))
    }
}

struct ImageCompressAndHEICTests {
    private let temp: TempDir
    private let converter = ImageIOConverter()

    init() throws { temp = try TempDir() }

    private func image(_ url: URL) throws -> (type: String, width: Int, height: Int, orientation: Int?, alpha: Bool, space: CFString?) {
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        let props = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        let cg = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        let alpha = ![.none, .noneSkipFirst, .noneSkipLast].contains(cg.alphaInfo)
        return (
            try #require(CGImageSourceGetType(source)) as String,
            try #require(props[kCGImagePropertyPixelWidth] as? Int),
            try #require(props[kCGImagePropertyPixelHeight] as? Int),
            props[kCGImagePropertyOrientation] as? Int, alpha, cg.colorSpace?.name
        )
    }

    private func size(_ url: URL) throws -> Int {
        try #require(url.resourceValues(forKeys: [.fileSizeKey]).fileSize)
    }

    @Test func aPNGBecomesAHEICAndBackKeepingSizeAndOrientation() async throws {
        let png = temp.url.appendingPathComponent("in.png")
        let heic = temp.url.appendingPathComponent("mid.heic")
        let jpg = temp.url.appendingPathComponent("out.jpg")
        try ImageFixture.png(at: png, width: 64, height: 48, orientation: 6)
        try await converter.convert(png, to: heic, format: .heic)
        #expect(converter.isValid(heic, format: .heic))
        let mid = try image(heic)
        #expect(mid.type == UTType.heic.identifier && mid.width == 64 && mid.height == 48 && mid.orientation == 6)
        try await converter.convert(heic, to: jpg, format: .jpeg)
        let out = try image(jpg)
        #expect(out.type == UTType.jpeg.identifier && out.width == 64 && out.orientation == 6)
    }

    @Test func compressingAHighQualityJPEGMakesItSmallerKeepingSizeOrientationAndProfile() async throws {
        let input = temp.url.appendingPathComponent("in.jpg")
        let output = temp.url.appendingPathComponent("out.jpg")
        try ImageFixture.photo(at: input, type: .jpeg, width: 800, height: 600, quality: 1, orientation: 3)
        try await converter.compress(input, to: output, format: .jpeg)
        #expect(converter.isValid(output, format: .jpeg))
        #expect(try size(output) < size(input))
        let result = try image(output)
        #expect(result.width == 800 && result.height == 600 && result.orientation == 3)
        #expect(result.space == CGColorSpace.sRGB)
    }

    @Test func compressingAHEICMakesItSmaller() async throws {
        let input = temp.url.appendingPathComponent("in.heic")
        let output = temp.url.appendingPathComponent("out.heic")
        try ImageFixture.photo(at: input, type: .heic, width: 600, height: 400, quality: 1)
        try await converter.compress(input, to: output, format: .heic)
        #expect(converter.isValid(output, format: .heic))
        #expect(try size(output) < size(input))
    }

    @Test func compressingAPNGKeepsItsTransparency() async throws {
        let input = temp.url.appendingPathComponent("in.png")
        let output = temp.url.appendingPathComponent("out.png")
        try ImageFixture.png(at: input, width: 40, height: 20, space: CGColorSpace.displayP3)
        try await converter.compress(input, to: output, format: .png)
        let result = try image(output)
        #expect(result.type == UTType.png.identifier && result.alpha)
        #expect(result.space == CGColorSpace.displayP3)
    }

    /// A two-frame image of `type`, written through ImageIO.
    private func twoFrames(_ name: String, type: UTType) throws -> URL {
        let url = temp.url.appendingPathComponent(name)
        let frame = try #require(CGContext(
            data: nil, width: 16, height: 16, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )?.makeImage())
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 2, nil))
        CGImageDestinationAddImage(destination, frame, nil)
        CGImageDestinationAddImage(destination, frame, nil)
        #expect(CGImageDestinationFinalize(destination))
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        #expect(CGImageSourceGetCount(source) == 2)
        return url
    }

    @Test(arguments: [("anim.gif", UTType.gif), ("pages.tiff", UTType.tiff), ("anim.png", UTType.png)])
    func anImageWithSeveralFramesIsRefusedNotCutToItsFirst(_ name: String, _ type: UTType) async throws {
        let input = try twoFrames(name, type: type)
        let output = temp.url.appendingPathComponent("out")
        let reason = ConversionError("\(name) has several frames; only single images are converted")
        await #expect(throws: reason) { try await ImageIOConverter().convert(input, to: output, format: .jpeg) }
        await #expect(throws: reason) { try await ImageIOConverter().compress(input, to: output, format: .png) }
        #expect(!FileManager.default.fileExists(atPath: output.path))
    }
}

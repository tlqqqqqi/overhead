import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
@testable import Overhead

/// An image converter that writes a fixed number of bytes, and on request holds each job until
/// the test lets it go, so the tests see jobs queue and run.
final class FakeImageConverter: ImageConverting, @unchecked Sendable {
    enum Outcome {
        case write(Data)
        case fail(String)
    }

    private let lock = NSLock()
    private var _holds = false
    private var _valid = true
    private var _outcome = Outcome.write(Data("converted".utf8))
    private var _started: [URL] = []
    private var waiting: [(input: URL, resume: CheckedContinuation<Void, Never>)] = []

    var holds: Bool {
        get { lock.withLock { _holds } }
        set { lock.withLock { _holds = newValue } }
    }

    /// What `isValid` answers for any output.
    var valid: Bool {
        get { lock.withLock { _valid } }
        set { lock.withLock { _valid = newValue } }
    }

    var outcome: Outcome {
        get { lock.withLock { _outcome } }
        set { lock.withLock { _outcome = newValue } }
    }

    /// Inputs in the order their conversion began.
    var started: [URL] { lock.withLock { _started } }
    /// Inputs held right now.
    var held: [URL] { lock.withLock { waiting.map(\.input) } }

    func convert(_ input: URL, to output: URL, format: ImageFormat) async throws {
        let hold = lock.withLock {
            _started.append(input)
            return _holds
        }
        if hold {
            await withCheckedContinuation { continuation in
                lock.withLock { waiting.append((input, continuation)) }
            }
        }
        switch outcome {
        case let .write(data): try data.write(to: output)
        case let .fail(reason): throw ConversionError(reason)
        }
    }

    func compress(_ input: URL, to output: URL, format: ImageFormat) async throws {
        try await convert(input, to: output, format: format)
    }

    func isValid(_ output: URL, format: ImageFormat) -> Bool { valid }

    /// Lets the held conversion of `input` go on.
    func release(_ input: URL) {
        let found = lock.withLock { () -> CheckedContinuation<Void, Never>? in
            guard let index = waiting.firstIndex(where: { $0.input == input }) else { return nil }
            return waiting.remove(at: index).resume
        }
        found?.resume()
    }

    func releaseAll() {
        let all = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
            defer { waiting.removeAll() }
            return waiting.map(\.resume)
        }
        all.forEach { $0.resume() }
    }
}

/// A shelf that refuses every link.
final class RefusingShelf: ShelfLinking {
    func addLink(_ url: URL, source: ShelfItem.Source) throws -> ShelfItem {
        throw CocoaError(.fileWriteNoPermission)
    }
}

/// Waits (up to about 5 s) until `condition` holds.
@MainActor
func waitUntil(_ condition: @MainActor () -> Bool) async {
    for _ in 0..<500 where !condition() {
        try? await Task.sleep(for: .milliseconds(10))
    }
}

enum ImageFixture {
    /// A photo-like image (noise over gradients) saved as `type` at `quality`.
    static func photo(at url: URL, type: UTType, width: Int, height: Int, quality: Double = 1, orientation: Int? = nil) throws {
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        var seed: UInt32 = 7
        for i in 0..<(width * height) {
            seed = seed &* 1_664_525 &+ 1_013_904_223
            pixels[i * 4] = UInt8(truncatingIfNeeded: seed >> 24)
            pixels[i * 4 + 1] = UInt8(truncatingIfNeeded: (i / width) * 255 / max(height, 1))
            pixels[i * 4 + 2] = UInt8(truncatingIfNeeded: (i % width) * 255 / max(width, 1))
            pixels[i * 4 + 3] = 255
        }
        let context = CGContext(
            data: &pixels, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        let image = context.makeImage()!
        let destination = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil)!
        var properties: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: quality]
        if let orientation { properties[kCGImagePropertyOrientation] = orientation }
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
    }

    /// A PNG of the given size, half transparent; with an EXIF orientation when given.
    static func png(at url: URL, width: Int, height: Int, orientation: Int? = nil, space: CFString = CGColorSpace.sRGB) throws {
        let space = CGColorSpace(name: space)!
        let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        // The left half red, the right half fully transparent.
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width / 2, height: height))
        let image = context.makeImage()!
        let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
        var properties: [CFString: Any] = [:]
        if let orientation { properties[kCGImagePropertyOrientation] = orientation }
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
    }
}

/// A PDF tool that records its calls and writes placeholder output.
final class FakePDFTool: PDFTooling, @unchecked Sendable {
    private let lock = NSLock()
    private var _calls: [(String, [URL])] = []
    var calls: [(String, [URL])] { lock.withLock { _calls } }
    var output = Data(repeating: 7, count: 10)

    private func record(_ name: String, _ inputs: [URL]) { lock.withLock { _calls.append((name, inputs)) } }

    func merge(_ inputs: [URL], to output: URL) async throws {
        record("merge", inputs)
        try self.output.write(to: output)
    }

    func makePDF(from images: [URL], to output: URL) async throws {
        record("images", images)
        try self.output.write(to: output)
    }

    func renderPages(of pdf: URL, into folder: URL) async throws {
        record("pages", [pdf])
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for page in 1...2 { try output.write(to: folder.appendingPathComponent("Page \(page).png")) }
    }

    func compress(_ input: URL, to output: URL) async throws {
        record("compress", [input])
        try self.output.write(to: output)
    }

    func isValid(_ output: URL) -> Bool { true }
    func isValidFolder(_ folder: URL) -> Bool { true }
}

/// A media converter that reports the fractions it is given, then holds until released.
final class FakeMediaConverter: MediaConverting, @unchecked Sendable {
    private let lock = NSLock()
    private var gate: CheckedContinuation<Void, Never>?
    private var _reached = false
    var fractions: [Double] = [0.4]
    var reached: Bool { lock.withLock { _reached } }

    func convert(_ input: URL, to output: URL, target: MediaTarget, progress: @escaping @Sendable (Double?) async -> Void) async throws {
        for fraction in fractions { await progress(fraction) }
        await withCheckedContinuation { continuation in
            lock.withLock {
                gate = continuation
                _reached = true
            }
        }
        try Data("media".utf8).write(to: output)
    }

    func isValid(_ output: URL, target: MediaTarget) async -> Bool { true }

    func release() {
        let continuation = lock.withLock { () -> CheckedContinuation<Void, Never>? in
            defer { gate = nil }
            return gate
        }
        continuation?.resume()
    }
}

/// An archiver that records its calls; unzip leaves a folder of two files.
final class FakeArchiver: Archiving, @unchecked Sendable {
    private let lock = NSLock()
    private var _zipped: [[URL]] = []
    var zipped: [[URL]] { lock.withLock { _zipped } }

    func zip(_ items: [URL], to output: URL) async throws {
        lock.withLock { _zipped.append(items) }
        try Data("zip".utf8).write(to: output)
    }

    func unzip(_ zip: URL, into staging: URL, limits: UnzipLimits) async throws -> URL {
        let folder = staging.appendingPathComponent(zip.deletingPathExtension().lastPathComponent, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("a".utf8).write(to: folder.appendingPathComponent("a.txt"))
        try Data("b".utf8).write(to: folder.appendingPathComponent("b.txt"))
        return folder
    }

    private var _entries: [ZipEntry] = []
    /// What `list` answers; nil: it throws, as for a zip that cannot be read.
    var entries: [ZipEntry]? {
        get { lock.withLock { _entries } }
        set { lock.withLock { _entries = newValue ?? []; _unreadable = newValue == nil } }
    }
    private var _unreadable = false
    private var _listed = 0
    var listed: Int { lock.withLock { _listed } }

    private var _holdsList = false
    private var _waiting: [CheckedContinuation<Void, Never>] = []
    /// While true, `list` waits for `releaseList()`.
    var holdsList: Bool {
        get { lock.withLock { _holdsList } }
        set { lock.withLock { _holdsList = newValue } }
    }

    func releaseList() {
        let waiting = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
            _holdsList = false
            defer { _waiting = [] }
            return _waiting
        }
        waiting.forEach { $0.resume() }
    }

    func list(_ zip: URL) async throws -> [ZipEntry] {
        let holds = lock.withLock { () -> Bool in
            _listed += 1
            return _holdsList
        }
        if holds {
            await withCheckedContinuation { continuation in
                let resumeNow = lock.withLock { () -> Bool in
                    guard _holdsList else { return true }
                    _waiting.append(continuation)
                    return false
                }
                if resumeNow { continuation.resume() }
            }
        }
        return try lock.withLock {
            if _unreadable { throw ConversionError("not a zip") }
            return _entries
        }
    }
    func isValidZip(_ url: URL) async -> Bool { true }
}

/// An Office exporter that says it is waiting, then writes a placeholder PDF.
final class FakeOfficeExporter: OfficeExporting, @unchecked Sendable {
    func export(_ input: URL, app: OfficeApp, to output: URL, waiting: @escaping @Sendable (String) async -> Void) async throws {
        await waiting("Opening in \(app.title)")
        try Data("%PDF".utf8).write(to: output)
    }
}

import AppKit
import Foundation
import ImageIO
import SwiftUI
import Testing
import UniformTypeIdentifiers
@testable import Overhead

@MainActor
struct ConversionCardTests {
    private func job(_ phase: ConversionJob.Phase, note: String? = nil) -> ConversionJob {
        var job = ConversionJob(
            id: UUID(), owner: .dropped, inputs: [URL(fileURLWithPath: "/tmp/photo.png")], action: .pngToJPG,
            destination: URL(fileURLWithPath: "/tmp"), phase: phase, sequence: 1
        )
        job.note = note
        return job
    }

    @Test func theLineSaysWhatTheJobIsDoing() {
        #expect(ConversionCardView.statusLine(job(.queued)) == "PNG to JPG \u{00B7} Queued")
        #expect(ConversionCardView.statusLine(job(.processing(nil))) == "PNG to JPG \u{00B7} Converting")
        #expect(ConversionCardView.statusLine(job(.processing(0.42))) == "PNG to JPG \u{00B7} 42%")
        #expect(ConversionCardView.statusLine(job(.waiting("Waiting for Pages"))) == "PNG to JPG \u{00B7} Waiting for Pages")
        #expect(ConversionCardView.statusLine(job(.validating)) == "PNG to JPG \u{00B7} Checking")
        #expect(ConversionCardView.statusLine(job(.publishing)) == "PNG to JPG \u{00B7} Saving")
        #expect(ConversionCardView.statusLine(job(.done(URL(fileURLWithPath: "/tmp/x.jpg")))) == "PNG to JPG \u{00B7} Saved")
        #expect(ConversionCardView.statusLine(job(.failed("No"))) == "PNG to JPG")
    }

    @Test func aDoneJobWithANoteSaysTheNote() {
        let line = ConversionCardView.statusLine(job(.done(URL(fileURLWithPath: "/tmp/x.jpg")), note: ConversionCenter.notOnShelf))
        #expect(line == "PNG to JPG \u{00B7} Saved; couldn't add to Shelf")
    }

    @Test func theActionReadsFromInputToOutput() {
        #expect(ConversionCardView.route(.pngToJPG) == "PNG to JPG")
        #expect(ConversionCardView.route(.jpgToPNG) == "JPG to PNG")
    }
}

/// Renders the conversion cards to PNGs for a look; only with `OVERHEAD_RENDER_DIR` set.
@MainActor
struct ConversionCardRenderTests {
    nonisolated static let folder = ProcessInfo.processInfo.environment["OVERHEAD_RENDER_DIR"]

    @Test(.enabled(if: folder != nil))
    func renderTheConversionCards() throws {
        let folder = URL(fileURLWithPath: try #require(Self.folder), isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let temp = try TempDir()
        let module = ShelfModule(
            store: ShelfStore(root: temp.url.appendingPathComponent("Shelf")),
            drags: FakeDragWatcher(), sharing: FakeSharing(), previewer: FakePreviewer(),
            makeDownloader: FakeDownloaders().make, makeProber: FakeProbers().make, links: FakeLinks()
        )
        let input = URL(fileURLWithPath: "/tmp/Holiday photo.png")
        let phases: [(ConversionJob.Phase, String?)] = [
            (.processing(nil), nil), (.queued, nil), (.processing(0.6), nil),
            (.done(URL(fileURLWithPath: "/tmp/Holiday photo (JPG).jpg")), nil),
            (.done(URL(fileURLWithPath: "/tmp/Holiday photo (JPG).jpg")), ConversionCenter.notOnShelf),
            (.failed("Holiday photo.png is not an image that can be read"), nil),
        ]
        let cards = VStack(spacing: 8) {
            ForEach(Array(phases.enumerated()), id: \.offset) { _, entry in
                var job = ConversionJob(
                    id: UUID(), owner: .dropped, inputs: [input], action: .pngToJPG,
                    destination: URL(fileURLWithPath: "/tmp"), phase: entry.0, sequence: 1
                )
                let _ = job.note = entry.1
                ConversionCardView(module: module, job: job)
            }
        }
        let content = cards
            .frame(width: 488)
            .padding(16)
            .background(Color.black)
            .environment(\.colorScheme, .dark)
        let renderer = ImageRenderer(content: content)
        renderer.scale = 2
        let image = try #require(renderer.cgImage)
        let url = folder.appendingPathComponent("conversion-cards.png")
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
    }
}

import AppKit
import SwiftUI
import Testing
import UniformTypeIdentifiers
@testable import Overhead

/// Renders the pocket's states to PNGs for a look. Runs only when
/// `OVERHEAD_RENDER_DIR` is set (`TEST_RUNNER_OVERHEAD_RENDER_DIR=<dir>` on xcodebuild).
@MainActor
struct PocketRenderTests {
    nonisolated static let folder = ProcessInfo.processInfo.environment["OVERHEAD_RENDER_DIR"]

    private final class Gone { var urls: Set<URL> = [] }

    /// Every Files Tray copy fails; files in `gone` count as moved or deleted.
    private func makeModel(gone: Gone = Gone()) -> PocketModel {
        PocketModel(
            actions: PocketActions(
                keep: { urls in
                    Dictionary(uniqueKeysWithValues: urls.map { ($0, .failure(CocoaError(.fileWriteNoPermission))) })
                },
                airDrop: { _ in }, convert: { _ in true }, canConvert: { _ in true }, dropOnTile: { _, _ in true }
            ),
            isReachable: { !gone.urls.contains($0) }
        )
    }

    @Test(.enabled(if: folder != nil))
    func renderThePocketStates() async throws {
        let folder = URL(fileURLWithPath: try #require(Self.folder), isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let temp = try TempDir()
        let names = ["Quarterly report.pdf", "Beach at dusk.png", "notes.txt", "Invoice 2026-11.pdf"]
        let files = try names.map { try temp.file($0, in: "Desktop") }

        // 1. Just opened by a shake: empty.
        do {
            let model = makeModel()
            model.open()
            try render(model, .standard, to: folder.appendingPathComponent("pocket-1-empty.png"))
        }

        // 2. Holding four files, one selected.
        do {
            let model = makeModel()
            model.open()
            model.add(files)
            model.toggleSelection(model.entries[1].id)
            try render(model, .standard, to: folder.appendingPathComponent("pocket-2-holding.png"))
            // Near the top edge: the hold area moves above the tiles and the buttons.
            try render(model, .holdAbove, to: folder.appendingPathComponent("pocket-2b-hold-above.png"))
            // The pointer on the third file: the Shelf's remove badge on its corner.
            try render(model, .standard, hovering: model.entries[2].id,
                       to: folder.appendingPathComponent("pocket-2c-hover-remove.png"))
        }

        // 3. Files Tray failed for two, one file vanished.
        do {
            let gone = Gone()
            let model = makeModel(gone: gone)
            model.open()
            model.add(files)
            model.toggleSelection(model.entries[0].id)
            model.toggleSelection(model.entries[1].id)
            await model.filesTray()
            gone.urls.insert(model.entries[3].url.standardizedFileURL)
            model.airDrop()
            try render(model, .standard, to: folder.appendingPathComponent("pocket-3-failed.png"))
        }

        // 4. Collapsed to the pill.
        do {
            let model = makeModel()
            model.open()
            model.add(files)
            model.collapse()
            try render(model, .standard, to: folder.appendingPathComponent("pocket-4-collapsed.png"))
        }
    }

    /// The pocket holding a pasted text file and a pasted picture beside a dropped file.
    @Test(.enabled(if: folder != nil))
    func renderPastedItems() throws {
        let folder = URL(fileURLWithPath: try #require(Self.folder), isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let temp = try TempDir()
        let store = ShelfStore(root: temp.url.appendingPathComponent("Shelf"))
        var actions = PocketActions(
            keep: { _ in [:] }, airDrop: { _ in }, convert: { _ in true }, canConvert: { _ in true },
            dropOnTile: { _, _ in true }
        )
        actions.materialise = { clip, taken in
            try? store.writeLoose(ShelfPaste.data(for: clip), named: ShelfPaste.name(for: clip, at: Date()), taken: taken)
        }
        let model = PocketModel(actions: actions)
        model.open()
        model.add([try temp.file("Quarterly report.pdf", in: "Desktop")])
        model.paste(from: TestPasteboard().text("Meeting notes for Friday\n- budget").board)
        model.paste(from: TestPasteboard().data(PasteFixtures.bitmap(width: 320, height: 200).tiffRepresentation!, .tiff).board)
        try render(model, .standard, to: folder.appendingPathComponent("paste-2-pocket.png"))
    }

    private func render(
        _ model: PocketModel, _ arrangement: PocketLayout.Arrangement, hovering: UUID? = nil, to url: URL
    ) throws {
        let state = PocketWindowState()
        state.arrangement = arrangement
        let content = PocketView(model: model, state: state, isLive: false)
            .padding(20)
            // A desktop-like backdrop, so the pocket's dark base and edge show.
            .background(Color(white: 0.32))
            .environment(\.colorScheme, .dark)
            .environment(\.pocketHoverPreview, hovering)
        let renderer = ImageRenderer(content: content)
        renderer.scale = 2
        let image = try #require(renderer.cgImage)
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
    }
}

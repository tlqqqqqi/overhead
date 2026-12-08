import AppKit
import SwiftUI
import Testing
@testable import Overhead

/// The empty music widget with all four shortcuts, drawn to a PNG when `OVERHEAD_RENDER_DIR` is set.
@MainActor
struct PlayerShortcutsRenderTests {
    @Test func theRowFitsFourShortcuts() throws {
        let workspace = FakeWorkspace()
        workspace.files = ["/System/Applications/Music.app", "/Applications/Spotify.app"]
        let model = PlayerShortcutsModel(workspace: workspace, home: URL(filePath: "/tmp/overhead-test-home"))
        model.refresh()
        #expect(model.shortcuts.map(\.kind) == [.music, .spotify, .youtube, .yandexMusic])
        try VPNRenderOutput.render(MusicEmptyView(shortcuts: model), width: 260, height: 90, name: "music-empty-four-shortcuts.png")
    }
}

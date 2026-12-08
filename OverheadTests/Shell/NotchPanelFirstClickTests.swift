import AppKit
import SwiftUI
import Testing
@testable import Overhead

/// The panel never becomes the active window, so every click on it is a window's first click.
/// AppKit hands that click on only to views that accept it (NSView.acceptsFirstMouse defaults
/// to false); on macOS 26 SwiftUI's gestures (the pill's tabs) then never saw it (#50).
@MainActor
struct NotchPanelFirstClickTests {
    @Test func thePanelsContentTakesTheFirstClick() throws {
        let panel = NotchPanel(rootView: Text("Overhead"))
        let content = try #require(panel.contentView)
        #expect(content.acceptsFirstMouse(for: nil))
    }
}

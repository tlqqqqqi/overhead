import AppKit
import QuickLookUI
import UniformTypeIdentifiers
import AVKit

/// Sends files somewhere else; AirDrop in the app, a fake in tests.
@MainActor
protocol FileSharing: AnyObject {
    func canSend(_ urls: [URL]) -> Bool
    func send(_ urls: [URL])
}

/// Shows one file in a preview window; Quick Look in the app, a fake in tests.
@MainActor
protocol FilePreviewing: AnyObject {
    func show(_ url: URL)
}

/// AirDrop through `NSSharingService(named: .sendViaAirDrop)`. The system shows its own
/// sheet; whether it shows from a never-key panel is checked by hand.
@MainActor
final class AirDropSharing: FileSharing {
    private var service: NSSharingService? { NSSharingService(named: .sendViaAirDrop) }

    func canSend(_ urls: [URL]) -> Bool {
        !urls.isEmpty && (service?.canPerform(withItems: urls) ?? false)
    }

    func send(_ urls: [URL]) {
        guard let service, service.canPerform(withItems: urls) else { return }
        service.perform(withItems: urls)
    }
}

/// The module's own small Quick Look window: a panel that may become key
/// without activating the app, so Escape reaches it; Escape or a click elsewhere closes it.
/// The notch panel itself never takes focus.
@MainActor
final class QuickLookPreviewer: NSObject, FilePreviewing, NSWindowDelegate {
    private var window: PreviewPanel?

    func show(_ url: URL) {
        close()
        let frame = NSRect(x: 0, y: 0, width: 640, height: 440)
        let panel = PreviewPanel(
            contentRect: frame,
            styleMask: [.titled, .closable, .resizable, .nonactivatingPanel, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        panel.title = url.lastPathComponent
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.level = .floating
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.delegate = self
        if Self.isVideo(url) {
            // Quick Look's view stays blank for video in this non-activating panel:
            // a 1080p H.264 mp4 that AVFoundation plays showed an empty window;
            // AVKit's player shows it.
            let player = AVPlayerView(frame: frame)
            player.controlsStyle = .floating
            player.showsFullScreenToggleButton = true
            player.player = AVPlayer(url: url)
            panel.contentView = player
        } else if let preview = QLPreviewView(frame: frame, style: .normal) {
            preview.shouldCloseWithWindow = true
            preview.previewItem = url as NSURL
            panel.contentView = preview
        }
        panel.center()
        panel.makeKeyAndOrderFront(nil)
        window = panel
    }

    /// Video and audio-visual files get AVKit's player instead of Quick Look.
    nonisolated static func isVideo(_ url: URL) -> Bool {
        guard let type = UTType(filenameExtension: url.pathExtension) else { return false }
        return type.conforms(to: .movie)
    }

    func close() {
        (window?.contentView as? AVPlayerView)?.player?.pause()
        window?.delegate = nil
        window?.close()
        window = nil
    }

    nonisolated func windowDidResignKey(_ notification: Notification) {
        MainActor.assumeIsolated { close() }
    }

    nonisolated func windowWillClose(_ notification: Notification) {
        MainActor.assumeIsolated {
            window?.delegate = nil
            window = nil
        }
    }
}

/// Closes on Escape, whichever view inside holds the keyboard.
private final class PreviewPanel: NSPanel {
    override var canBecomeKey: Bool { true }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, event.keyCode == 53 {
            close()
            return
        }
        super.sendEvent(event)
    }
}

/// The clipboard, for the "video link detected" card and the "Paste link" button. A fake in
/// tests.
@MainActor
protocol LinkSource: AnyObject {
    /// Changes whenever anything is copied; reading it never alerts.
    var changeCount: Int { get }
    /// What the clipboard holds, found without making macOS ask the user (only when the panel opens).
    func peek() async -> ClipboardPeek
    /// The clipboard's text; macOS may ask the user first (a click on download or "Paste link").
    func pastedText() -> String?
}

/// The general pasteboard. Since macOS 15.4 a programmatic read of another app's copy shows a
/// "paste from other apps" alert unless the user chose "Allow" for Overhead in System Settings
/// (Privacy & Security > Paste from Other Apps). So the check on panel open reads the text
/// only when access is always allowed; otherwise it only asks the system whether the clipboard
/// holds a web link (`detectedPatterns(for:)`, which never alerts) and the link is read when
/// the user clicks download.
@MainActor
final class GeneralPasteboardLinks: LinkSource {
    private var pasteboard: NSPasteboard { .general }

    var changeCount: Int { pasteboard.changeCount }

    func peek() async -> ClipboardPeek {
        switch pasteboard.accessBehavior {
        case .alwaysAllow:
            return pastedText().map(ClipboardPeek.text) ?? .nothing
        case .alwaysDeny:
            return .nothing
        default:
            return await Self.holdsWebLink() ? .hiddenWebLink : .nothing
        }
    }

    /// The system's pattern check, which never alerts. Its own pasteboard reference, so nothing
    /// main-actor bound crosses into the async call.
    private nonisolated static func holdsWebLink() async -> Bool {
        let pasteboard = NSPasteboard.general
        let found = try? await pasteboard.detectedPatterns(for: [\NSPasteboard.DetectedValues.probableWebURL])
        return found?.contains(\NSPasteboard.DetectedValues.probableWebURL) == true
    }

    func pastedText() -> String? {
        if let url = pasteboard.string(forType: .URL) { return url }
        return pasteboard.string(forType: .string)
    }
}

/// Opens System Settings panes and shows files in Finder. A fake in tests.
@MainActor
protocol SystemOpening: AnyObject {
    func open(_ url: URL)
    func reveal(_ url: URL)
}

@MainActor
final class WorkspaceOpener: SystemOpening {
    func open(_ url: URL) { NSWorkspace.shared.open(url) }
    func reveal(_ url: URL) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
}

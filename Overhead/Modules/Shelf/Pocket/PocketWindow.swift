import AppKit
import Observation
import SwiftUI

/// Where the pocket's parts sit and where a shake puts the window (pure). Part
/// rects are in the window's own coordinates, origin top-left and y down (as SwiftUI lays them
/// out); frames are global AppKit rects (origin bottom-left of the main screen, y up).
enum PocketLayout {
    /// Top to bottom; the hold area moves when the screen edge would put a button or a tile
    /// under the pointer.
    enum Arrangement: CaseIterable, Equatable {
        /// Buttons, hold area, tiles.
        case standard
        /// Buttons, tiles, hold area: near the bottom edge.
        case holdBelow
        /// Hold area, tiles, buttons: near the top edge.
        case holdAbove
    }

    static let size = CGSize(width: 300, height: 210)
    static let padding: CGFloat = 10
    static let headerHeight: CGFloat = 26
    static let tilesHeight: CGFloat = 62
    static let gap: CGFloat = 6
    static let tileSpacing: CGFloat = 8
    static var holdHeight: CGFloat { size.height - 2 * padding - headerHeight - tilesHeight - 2 * gap }

    struct Parts: Equatable {
        var header: CGRect
        var holdArea: CGRect
        var tiles: CGRect

        var collapseButton: CGRect { CGRect(x: header.minX, y: header.minY, width: header.height, height: header.height) }
        var closeButton: CGRect {
            CGRect(x: header.maxX - header.height, y: header.minY, width: header.height, height: header.height)
        }

        /// The tile slots, left to right: Files Tray, AirDrop, Convert.
        var tileSlots: [CGRect] {
            let width = (tiles.width - 2 * PocketLayout.tileSpacing) / 3
            return (0..<3).map {
                CGRect(x: tiles.minX + CGFloat($0) * (width + PocketLayout.tileSpacing), y: tiles.minY,
                       width: width, height: tiles.height)
            }
        }

        /// What a released drag must never land on by accident: the button row and the tiles.
        var controls: [CGRect] { [header, tiles] }
    }

    static func parts(_ arrangement: Arrangement) -> Parts {
        let width = size.width - 2 * padding
        func row(_ y: CGFloat, _ height: CGFloat) -> CGRect { CGRect(x: padding, y: y, width: width, height: height) }
        let top = padding
        switch arrangement {
        case .standard:
            let header = row(top, headerHeight)
            let hold = row(header.maxY + gap, holdHeight)
            return Parts(header: header, holdArea: hold, tiles: row(hold.maxY + gap, tilesHeight))
        case .holdBelow:
            let header = row(top, headerHeight)
            let tiles = row(header.maxY + gap, tilesHeight)
            return Parts(header: header, holdArea: row(tiles.maxY + gap, holdHeight), tiles: tiles)
        case .holdAbove:
            let hold = row(top, holdHeight)
            let tiles = row(hold.maxY + gap, tilesHeight)
            return Parts(header: row(tiles.maxY + gap, headerHeight), holdArea: hold, tiles: tiles)
        }
    }

    struct Placement: Equatable {
        var frame: CGRect
        var arrangement: Arrangement
    }

    /// The window for a shake at `pointer`: the hold area's centre under the pointer, the frame
    /// clamped inside `visibleFrame` (the pointer's screen). When the clamp would leave a button
    /// or a tile under the pointer, the next arrangement is tried (the hold area shifts instead).
    static func place(pointer: CGPoint, visibleFrame: CGRect) -> Placement {
        var first: Placement?
        for arrangement in Arrangement.allCases {
            let parts = parts(arrangement)
            let hold = parts.holdArea
            let ideal = CGPoint(x: pointer.x - hold.midX, y: pointer.y - (size.height - hold.midY))
            let origin = CGPoint(
                x: max(visibleFrame.minX, min(ideal.x, visibleFrame.maxX - size.width)),
                y: max(visibleFrame.minY, min(ideal.y, visibleFrame.maxY - size.height))
            )
            let placement = Placement(frame: CGRect(origin: origin, size: size), arrangement: arrangement)
            first = first ?? placement
            let local = CGPoint(x: pointer.x - origin.x, y: origin.y + size.height - pointer.y)
            if !parts.controls.contains(where: { $0.contains(local) }) { return placement }
        }
        return first!
    }

    // MARK: - The collapsed pill (the pill is the handle)

    static let pillSize = CGSize(width: 76, height: 32)
    /// A press that moves no further than this is a click (expand), not a move.
    static let clickSlop: CGFloat = 3

    /// The pill, centred in the hold area, in the window's own coordinates (top-left, y down).
    static func pillRect(_ arrangement: Arrangement) -> CGRect {
        let hold = parts(arrangement).holdArea
        return CGRect(x: hold.midX - pillSize.width / 2, y: hold.midY - pillSize.height / 2,
                      width: pillSize.width, height: pillSize.height)
    }

    /// The pill in global AppKit coordinates for a window at `frame`.
    static func globalPill(frame: CGRect, arrangement: Arrangement) -> CGRect {
        let local = pillRect(arrangement)
        return CGRect(x: frame.minX + local.minX, y: frame.maxY - local.maxY,
                      width: local.width, height: local.height)
    }

    /// The window moved by the pointer's travel since the press (both global).
    static func dragged(frame: CGRect, from start: CGPoint, to point: CGPoint) -> CGRect {
        frame.offsetBy(dx: point.x - start.x, dy: point.y - start.y)
    }

    static func isPillClick(from start: CGPoint, to point: CGPoint) -> Bool {
        hypot(point.x - start.x, point.y - start.y) <= clickSlop
    }

    /// Where a moved pill comes to rest: fully inside the visible frame of the screen its centre
    /// is on, or of the nearest screen when it was let go between or past them. Only the pill
    /// counts; the window's transparent rest may hang over an edge until it expands.
    static func settle(frame: CGRect, arrangement: Arrangement, screens: [CGRect]) -> CGRect {
        let pill = globalPill(frame: frame, arrangement: arrangement)
        guard let screen = screen(for: CGPoint(x: pill.midX, y: pill.midY), in: screens) else { return frame }
        let dx = max(screen.minX - pill.minX, min(0, screen.maxX - pill.maxX))
        let dy = max(screen.minY - pill.minY, min(0, screen.maxY - pill.maxY))
        return frame.offsetBy(dx: dx, dy: dy)
    }

    /// The open pocket for a pill at rest: the hold area where the pill was, the whole window on
    /// that screen (as a shake places it).
    static func expand(frame: CGRect, arrangement: Arrangement, screens: [CGRect]) -> Placement {
        let pill = globalPill(frame: frame, arrangement: arrangement)
        let centre = CGPoint(x: pill.midX, y: pill.midY)
        guard let screen = screen(for: centre, in: screens), !screen.contains(frame) else {
            return Placement(frame: frame, arrangement: arrangement)
        }
        return place(pointer: centre, visibleFrame: screen)
    }

    /// The screen containing `point`, else the nearest one.
    private static func screen(for point: CGPoint, in screens: [CGRect]) -> CGRect? {
        if let hit = screens.first(where: { $0.contains(point) }) { return hit }
        func distance(_ rect: CGRect) -> CGFloat {
            let dx = max(rect.minX - point.x, 0, point.x - rect.maxX)
            let dy = max(rect.minY - point.y, 0, point.y - rect.maxY)
            return hypot(dx, dy)
        }
        return screens.min { distance($0) < distance($1) }
    }
}

/// Keys the pocket answers while it has the keyboard (after a click in it).
enum PocketKeyCommand: Equatable {
    /// Esc: close and forget the files.
    case close
    /// Delete or Forward Delete: drop the selected items from the pocket only.
    case removeSelection

    init?(keyCode: UInt16) {
        switch keyCode {
        case 53: self = .close
        case 51, 117: self = .removeSelection
        default: return nil
        }
    }
}

/// What the window tells its view: the arrangement and each appearance (the contents spring
/// in on every show; the frame never animates).
@MainActor
@Observable
final class PocketWindowState {
    var arrangement: PocketLayout.Arrangement = .standard
    /// Counts the shows, so the contents can animate in each time.
    var appearances = 0
    /// The window re-places itself when the pill expands (set by `PocketWindow`).
    @ObservationIgnored var onExpand: (() -> Void)?
}

/// The pocket's window: a non-activating panel on the notch panel's baseline - every
/// Space, over full-screen apps, out of Cmd-Tab and Mission Control's window cycling, never
/// hidden when Overhead loses focus. One level above the notch panel,
/// which spans the top 500 pt of the notch screen, so a pocket near the top stays on top. Built
/// once at launch and kept, so its drop destinations already exist when a shake shows it; on a
/// shake its final frame is set before it is ordered front. It takes mouse events whenever it
/// shows and becomes key only on a click in it, so Esc then closes it; Esc during a drag
/// belongs to the drag.
final class PocketWindow: NSPanel, PocketPresenting {
    private let model: PocketModel
    private let state = PocketWindowState()
    /// False until a click in the pocket (NotchPanel's pattern): ordering it front never takes
    /// the keyboard from the frontmost app.
    private var allowsKey = false
    /// The keyboard was taken because the pointer came over the pocket, not by a
    /// click: it goes back when the pointer leaves.
    private var keyFromHover = false
    /// The clipboard Cmd-V reads; a private pasteboard in tests.
    private let pasteboard: @MainActor () -> NSPasteboard

    override var canBecomeKey: Bool { allowsKey }

    init(model: PocketModel, pasteboard: @escaping @MainActor () -> NSPasteboard = { .general }) {
        self.model = model
        self.pasteboard = pasteboard
        super.init(
            contentRect: NSRect(origin: .zero, size: PocketLayout.size), styleMask: [.nonactivatingPanel],
            backing: .buffered, defer: false
        )
        level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
        collectionBehavior = [
            .canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary, .canJoinAllApplications,
        ]
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isMovable = true
        isMovableByWindowBackground = false
        ignoresMouseEvents = false
        isReleasedWhenClosed = false
        appearance = NSAppearance(named: .darkAqua)

        let host = NSHostingView(rootView: PocketView(
            model: model, state: state,
            isInsidePocket: { [weak self] point in
                guard let self else { return false }
                return MainActor.assumeIsolated { self.isVisible && self.frame.contains(point) }
            }
        ))
        host.sizingOptions = []
        contentView = host
        host.addTrackingArea(NSTrackingArea(
            rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil
        ))
        state.onExpand = { [weak self] in self?.expandInPlace() }
        NotificationCenter.default.addObserver(
            self, selector: #selector(didResignKey), name: NSWindow.didResignKeyNotification, object: self
        )
    }

    @objc private func didResignKey(_ note: Notification) {
        allowsKey = false
        keyFromHover = false
    }

    /// A click in the pocket lets it take the keyboard (for Esc), and keeps it after the
    /// pointer leaves.
    override func sendEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown {
            keyFromHover = false
            if !allowsKey {
                allowsKey = true
                makeKey()
            }
        }
        super.sendEvent(event)
    }

    /// The pointer over the open pocket takes the keyboard, so Cmd-V lands here with no click
    /// first. Not while a button is down: a drag arriving keeps the frontmost app's
    /// keyboard, and Esc stays the drag's.
    override func mouseEntered(with event: NSEvent) {
        guard isVisible, model.isOpen, !model.isCollapsed, !allowsKey, NSEvent.pressedMouseButtons == 0 else { return }
        allowsKey = true
        keyFromHover = true
        makeKey()
    }

    /// The pointer left: a keyboard taken by hover goes back to the app that had it.
    override func mouseExited(with event: NSEvent) {
        guard keyFromHover else { return }
        keyFromHover = false
        if isKeyWindow {
            makeFirstResponder(nil)
            resignKey()
        }
        allowsKey = false
    }

    /// Cmd-V pastes into the open pocket.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if ShelfPasteKey.isPaste(event), model.paste(from: pasteboard()) { return true }
        return super.performKeyEquivalent(with: event)
    }

    /// Esc while the pocket has the keyboard closes it: the files are forgotten, the originals
    /// stay where they are.
    override func cancelOperation(_ sender: Any?) {
        model.discard()
    }

    override func keyDown(with event: NSEvent) {
        switch PocketKeyCommand(keyCode: event.keyCode) {
        case .close: model.discard()
        case .removeSelection: model.removeSelected()
        case nil: super.keyDown(with: event)
        }
    }

    // MARK: - The pill as handle

    /// A moved pill comes to rest fully on a screen.
    func settlePill() {
        let screens = NSScreen.screens.map(\.visibleFrame)
        setFrame(PocketLayout.settle(frame: frame, arrangement: state.arrangement, screens: screens),
                 display: true, animate: false)
    }

    /// The pill expanded: the open pocket goes where the pill was, fully on its screen.
    private func expandInPlace() {
        guard isVisible else { return }
        let screens = NSScreen.screens.map(\.visibleFrame)
        let placement = PocketLayout.expand(frame: frame, arrangement: state.arrangement, screens: screens)
        state.arrangement = placement.arrangement
        setFrame(placement.frame, display: true, animate: false)
    }

    // MARK: - PocketPresenting

    func show(under point: CGPoint) {
        let screen = NSScreen.screens.first { NSMouseInRect(point, $0.frame, false) } ?? NSScreen.main ?? NSScreen.screens.first
        guard let screen else { return }
        let placement = PocketLayout.place(pointer: point, visibleFrame: screen.visibleFrame)
        state.arrangement = placement.arrangement
        setFrame(placement.frame, display: false, animate: false)
        orderFrontRegardless()
        state.appearances += 1
    }

    func hide() {
        if isKeyWindow {
            makeFirstResponder(nil)
            resignKey()
        }
        allowsKey = false
        keyFromHover = false
        orderOut(nil)
    }
}

import CoreGraphics
import Foundation
import Testing
@testable import Overhead

/// The collapsed pill is the pocket's handle: a drag moves the window, a
/// click expands it, and wherever it is let go it stays on a screen, across displays too.
struct PocketPillMoveTests {
    private static let main = CGRect(x: 0, y: 0, width: 1470, height: 924)
    /// A display left of and below the main one: negative origin.
    private static let left = CGRect(x: -1920, y: -300, width: 1920, height: 1055)
    private let screens = [main, left]

    private func pill(of frame: CGRect, _ arrangement: PocketLayout.Arrangement = .standard) -> CGRect {
        PocketLayout.globalPill(frame: frame, arrangement: arrangement)
    }

    private func frame(withPillCentre centre: CGPoint, _ arrangement: PocketLayout.Arrangement = .standard) -> CGRect {
        let local = PocketLayout.pillRect(arrangement)
        let origin = CGPoint(x: centre.x - local.midX, y: centre.y - (PocketLayout.size.height - local.midY))
        return CGRect(origin: origin, size: PocketLayout.size)
    }

    @Test func thePillSitsInTheMiddleOfTheHoldArea() {
        for arrangement in PocketLayout.Arrangement.allCases {
            let hold = PocketLayout.parts(arrangement).holdArea
            let pill = PocketLayout.pillRect(arrangement)
            #expect(pill.size == PocketLayout.pillSize)
            #expect(abs(pill.midX - hold.midX) < 0.001 && abs(pill.midY - hold.midY) < 0.001)
        }
    }

    @Test func aDragMovesTheWindowByThePointersTravel() {
        let start = CGRect(x: 100, y: 200, width: 300, height: 210)
        let moved = PocketLayout.dragged(frame: start, from: CGPoint(x: 10, y: 10), to: CGPoint(x: 260, y: -40))
        #expect(moved == CGRect(x: 350, y: 150, width: 300, height: 210))
    }

    @Test func aPressThatBarelyMovesIsAClick() {
        #expect(PocketLayout.isPillClick(from: .zero, to: CGPoint(x: 2, y: 2)))
        #expect(!PocketLayout.isPillClick(from: .zero, to: CGPoint(x: 4, y: 0)))
    }

    @Test func aPillLetGoInsideAScreenStaysWhereItIs() {
        let frame = frame(withPillCentre: CGPoint(x: 700, y: 400))
        #expect(PocketLayout.settle(frame: frame, arrangement: .standard, screens: screens) == frame)
    }

    @Test func aPillPushedPastAnyEdgeComesBackFullyOnScreen() {
        let outside = [
            CGPoint(x: -10, y: 400), CGPoint(x: 1480, y: 400), CGPoint(x: 700, y: -20), CGPoint(x: 700, y: 940),
            CGPoint(x: 1480, y: 940), CGPoint(x: 1480, y: -20),
        ]
        for centre in outside {
            let settled = PocketLayout.settle(frame: frame(withPillCentre: centre), arrangement: .standard, screens: screens)
            let pill = pill(of: settled)
            #expect(screens.contains { $0.contains(pill) }, "pill at \(centre) ended at \(pill)")
        }
    }

    @Test func aPillMovedOntoTheOtherDisplayStaysThere() {
        let frame = frame(withPillCentre: CGPoint(x: -900, y: 100))
        let settled = PocketLayout.settle(frame: frame, arrangement: .standard, screens: screens)
        #expect(settled == frame)
        #expect(Self.left.contains(pill(of: settled)))
    }

    @Test func aPillOffTheNegativeDisplaysEdgeComesBackOntoIt() {
        let settled = PocketLayout.settle(
            frame: frame(withPillCentre: CGPoint(x: -1930, y: -310)), arrangement: .standard, screens: screens
        )
        #expect(Self.left.contains(pill(of: settled)))
    }

    @Test func aPillInTheGapBetweenDisplaysGoesToTheNearestOne() {
        // Below the main screen, right of the left display's bottom: nearest is the main screen.
        let settled = PocketLayout.settle(
            frame: frame(withPillCentre: CGPoint(x: 600, y: -200)), arrangement: .standard, screens: screens
        )
        #expect(Self.main.contains(pill(of: settled)))
    }

    @Test func withNoScreensTheFrameIsLeftAlone() {
        let frame = frame(withPillCentre: CGPoint(x: 5000, y: 5000))
        #expect(PocketLayout.settle(frame: frame, arrangement: .standard, screens: []) == frame)
    }

    @Test func expandingPutsTheHoldAreaWhereThePillWasAndTheWholePocketOnScreen() {
        let middle = frame(withPillCentre: CGPoint(x: 700, y: 400))
        let placed = PocketLayout.expand(frame: middle, arrangement: .standard, screens: screens)
        #expect(placed.frame == middle)
        #expect(placed.arrangement == .standard)

        // A pill moved to the bottom-right corner: the open pocket must fit on that screen.
        let corner = frame(withPillCentre: CGPoint(x: 1440, y: 20))
        let fitted = PocketLayout.expand(frame: corner, arrangement: .standard, screens: screens)
        #expect(Self.main.contains(fitted.frame))
    }

    @Test func expandingOnTheNegativeDisplayStaysOnIt() {
        let corner = frame(withPillCentre: CGPoint(x: -1900, y: -280))
        let fitted = PocketLayout.expand(frame: corner, arrangement: .standard, screens: screens)
        #expect(Self.left.contains(fitted.frame))
    }
}

/// Held items leave the pocket one by one, as on the Shelf: a hover (x) per item, and
/// Delete or Backspace on a selection. Only the pocket forgets them; the files stay.
@MainActor
struct PocketRemoveTests {
    private func pocket(_ names: [String]) throws -> (PocketModel, [URL]) {
        let folder = FileManager.default.temporaryDirectory.appending(path: "pocket-remove-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let urls = try names.map { name in
            let url = folder.appending(path: name)
            try Data("x".utf8).write(to: url)
            return url
        }
        let model = PocketModel(actions: PocketActions(
            keep: { _ in [:] }, airDrop: { _ in }, convert: { _ in false }, canConvert: { _ in false },
            dropOnTile: { _, _ in false }
        ))
        model.open()
        model.add(urls)
        return (model, urls)
    }

    @Test func deleteRemovesTheSelectedItemsOnlyAndKeepsTheFiles() throws {
        let (model, urls) = try pocket(["a.txt", "b.txt", "c.txt"])
        model.toggleSelection(model.entries[0].id)
        model.toggleSelection(model.entries[2].id)
        #expect(model.removeSelected() == 2)
        #expect(model.entries.map(\.name) == ["b.txt"])
        #expect(model.selection.isEmpty)
        #expect(model.isOpen)
        for url in urls { #expect(FileManager.default.fileExists(atPath: url.path)) }
    }

    @Test func deleteWithNothingSelectedRemovesNothing() throws {
        let (model, _) = try pocket(["a.txt", "b.txt"])
        #expect(model.removeSelected() == 0)
        #expect(model.entries.count == 2)
    }

    @Test func theHoverBadgeRemovesOneHeldItem() throws {
        let (model, urls) = try pocket(["a.txt", "b.txt"])
        model.remove(model.entries[1].id)
        #expect(model.entries.map(\.name) == ["a.txt"])
        #expect(FileManager.default.fileExists(atPath: urls[1].path))
    }

    @Test func theKeysMapToTheirCommands() {
        #expect(PocketKeyCommand(keyCode: 53) == .close)
        #expect(PocketKeyCommand(keyCode: 51) == .removeSelection)
        #expect(PocketKeyCommand(keyCode: 117) == .removeSelection)
        #expect(PocketKeyCommand(keyCode: 0) == nil)
    }

    @Test func onlyHeldItemsShowTheHoverBadge() {
        #expect(PocketLook.showsRemoveBadge(state: .held, isHovered: true))
        #expect(!PocketLook.showsRemoveBadge(state: .held, isHovered: false))
        #expect(!PocketLook.showsRemoveBadge(state: .pending, isHovered: true))
        #expect(PocketLook.showsRemoveBadge(state: .failed(.vanished), isHovered: false))
    }
}

import CoreGraphics
import Foundation

/// Edit mode in the panel as plain state: a press on the pill arms
/// it, holding for `longPressDuration` starts editing, and while editing a press and a move
/// drag an item until it drops, back to editing, as often as the user likes. No views and no clock
/// of its own: the controller feeds it times and schedules the long press.
struct EditSession: Equatable {
    /// What a press lands on: a pill tab or a Home widget (by its widget id).
    enum Item: Hashable {
        case tab(SectionID)
        case widget(String)
    }

    enum State: Equatable {
        case idle
        /// A press on the pill waits for the long press.
        case armed
        case editing
        /// `index` is where the item would drop now.
        case dragging(item: Item, index: Int)
    }

    /// What a release meant.
    enum Release: Equatable {
        /// An ordinary click on the item.
        case click(Item)
        /// The release that ended a long press: not a click.
        case consumed
        case dropped(Item, from: Int, to: Int)
        /// Nothing (a press cancelled by movement, or no press at all).
        case none
    }

    enum EndReason: Equatable, CaseIterable {
        case done, escape, outsideClick, panelClosed, appResigned, screenGone
    }

    static let longPressDuration: TimeInterval = 0.5
    /// Movement (points) that turns a press into a drag, or cancels arming.
    static let moveThreshold: CGFloat = 6

    private struct Press: Equatable {
        var item: Item
        /// Its index in its list; nil for a pinned item, which never drags.
        var index: Int?
        var origin: CGPoint
        var time: TimeInterval
    }

    private(set) var state: State = .idle
    private var press: Press?
    private var consumeRelease = false

    var isEditing: Bool {
        switch state {
        case .editing, .dragging: true
        case .idle, .armed: false
        }
    }

    /// When the long press completes, while armed.
    var longPressDeadline: TimeInterval? {
        guard state == .armed, let press else { return nil }
        return press.time + Self.longPressDuration
    }

    /// The item being dragged, if any.
    var dragging: (item: Item, from: Int, to: Int)? {
        guard case .dragging(let item, let index) = state, let from = press?.index else { return nil }
        return (item, from, index)
    }

    mutating func pressDown(on item: Item, index: Int?, at point: CGPoint, time: TimeInterval) {
        switch state {
        case .idle:
            state = .armed
            press = Press(item: item, index: index, origin: point, time: time)
            consumeRelease = false
        case .editing:
            press = Press(item: item, index: index, origin: point, time: time)
            consumeRelease = false
        case .armed, .dragging:
            break
        }
    }

    mutating func pointerMoved(to point: CGPoint) {
        guard let press, hypot(point.x - press.origin.x, point.y - press.origin.y) > Self.moveThreshold else { return }
        switch state {
        case .armed:
            state = .idle
            self.press = nil
        case .editing:
            if let index = press.index {
                state = .dragging(item: press.item, index: index)
            } else {
                self.press = nil   // a pinned item does not drag, and a moved press is no click
            }
        case .idle, .dragging:
            break
        }
    }

    mutating func dragMoved(to index: Int) {
        guard case .dragging(let item, _) = state else { return }
        state = .dragging(item: item, index: index)
    }

    /// The long-press timer fired; true when it started editing.
    mutating func longPressElapsed(at time: TimeInterval) -> Bool {
        guard let deadline = longPressDeadline, time + 1e-9 >= deadline else { return false }
        state = .editing
        press = nil
        consumeRelease = true
        return true
    }

    mutating func release() -> Release {
        defer { press = nil }
        if consumeRelease {
            consumeRelease = false
            return .consumed
        }
        switch state {
        case .armed:
            state = .idle
            return press.map { .click($0.item) } ?? .none
        case .editing:
            return press.map { .click($0.item) } ?? .none
        case .dragging(let item, let index):
            state = .editing
            return .dropped(item, from: press?.index ?? index, to: index)
        case .idle:
            return .none
        }
    }

    /// Edit mode from the gear menu, with no press to consume.
    mutating func begin() {
        guard !isEditing else { return }
        state = .editing
        press = nil
        consumeRelease = false
    }

    mutating func end(_ reason: EndReason) {
        state = .idle
        press = nil
        consumeRelease = false
    }

    // MARK: Geometry helpers

    /// Where an item dragged to `x` drops, given the midpoints of the slots: the last slot
    /// whose midpoint it has passed, never before `first` (Home is pinned).
    static func targetIndex(for x: CGFloat, midpoints: [CGFloat], first: Int) -> Int {
        guard !midpoints.isEmpty else { return first }
        let passed = midpoints.filter { $0 < x }.count - 1
        return min(max(passed, first), midpoints.count - 1)
    }

    /// The list with the element at `from` moved to `to`; unchanged when `from` is out of range.
    static func moving<T>(_ list: [T], from: Int, to: Int) -> [T] {
        guard list.indices.contains(from) else { return list }
        var result = list
        let element = result.remove(at: from)
        result.insert(element, at: min(max(to, 0), result.count))
        return result
    }
}

/// The edit-mode wobble: a small rotation swinging back and forth, neighbours in opposite
/// phase; none under Reduce Motion (a still outline marks edit mode instead).
enum EditWobble {
    /// Degrees each way.
    static let amplitude: Double = 1.6
    static let period: TimeInterval = 0.26

    /// `phase` 0 or 1: odd items swing against even ones.
    static func angle(at time: TimeInterval, phase: Int, reduceMotion: Bool) -> Double {
        guard !reduceMotion else { return 0 }
        return amplitude * sin(2 * .pi * time / period + Double(phase % 2) * .pi)
    }
}

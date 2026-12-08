import CoreGraphics
import Foundation

/// Tells a deliberate sideways shake from ordinary drag movement, fed one pointer sample at a
/// time (monotonic seconds, global AppKit points). Plain so tests can replay traces.
///
/// The pointer's path is cut into legs between running x extrema. A new direction is confirmed
/// once x has come `reversal` points back from the extremum, so every confirmed leg is at least
/// that long and small jitter never reverses. A shake is `legs` confirmed legs (`legs - 1`
/// reversals) inside a sliding `window`, each leg mostly sideways: its vertical travel (the sum
/// of vertical moves along it, which also bounds the endpoints' |dy|) stays under
/// `maxVerticalRatio` of its |dx|. Measuring travel rather than only the endpoints keeps
/// circles and diagonal loops out: their legs climb and fall as far as they go sideways.
///
/// A sample more than `maxGap` after the previous one (or earlier than it) restarts the
/// sequence. It fires once, then stays quiet until `reset()`; the owner resets it per drag
/// session. The constants are provisional.
struct ShakeDetector: Equatable {
    /// How far back from an extremum x must come to confirm a new direction, in points.
    static let reversal: CGFloat = 30
    /// Confirmed legs in a shake: three reversals.
    static let legs = 4
    /// The longest a shake may take, from the first leg's start to the last reversal.
    static let window: TimeInterval = 0.7
    /// A longer silence between samples restarts the sequence.
    static let maxGap: TimeInterval = 0.15
    /// A leg's vertical travel must stay below this share of its horizontal distance.
    static let maxVerticalRatio: CGFloat = 0.5

    private(set) var hasFired = false

    private struct Point: Equatable {
        var time: TimeInterval
        var location: CGPoint
    }

    private struct Leg: Equatable {
        var start: TimeInterval
        var sideways: Bool
    }

    private var last: Point?
    /// +1 rightwards, -1 leftwards, 0 before the first direction is confirmed.
    private var direction: CGFloat = 0
    /// Where the leg under way began (the previous extremum).
    private var legStart: Point?
    /// The running extremum of the leg under way; before a direction, the running minimum.
    private var extremum: Point?
    /// Before a direction, the running maximum.
    private var maximum: Point?
    /// Vertical travel from `legStart` to `extremum`, and from `extremum` to now.
    private var travelToExtremum: CGFloat = 0
    private var travelSinceExtremum: CGFloat = 0
    /// Before a direction: vertical travel since the running minimum and maximum.
    private var travelSinceMaximum: CGFloat = 0
    /// Completed legs, newest last, at most `legs - 1`.
    private var completed: [Leg] = []

    /// Feeds one sample; true exactly when this sample completes the shake.
    mutating func feed(time: TimeInterval, location: CGPoint) -> Bool {
        guard !hasFired else { return false }
        let point = Point(time: time, location: location)
        guard let last, time >= last.time, time - last.time <= Self.maxGap else {
            restart(at: point)
            return false
        }
        self.last = point
        let dy = abs(location.y - last.location.y)
        if direction == 0 {
            return findFirstDirection(point, dy: dy)
        }
        return follow(point, dy: dy)
    }

    /// Forgets everything, including that it fired.
    mutating func reset() {
        self = ShakeDetector()
    }

    private mutating func restart(at point: Point) {
        let fired = hasFired
        self = ShakeDetector()
        hasFired = fired
        last = point
        extremum = point
        maximum = point
    }

    private mutating func findFirstDirection(_ point: Point, dy: CGFloat) -> Bool {
        guard let minimum = extremum, let maximum else { return false }
        travelSinceExtremum += dy
        travelSinceMaximum += dy
        let x = point.location.x
        if x < minimum.location.x {
            extremum = point
            travelSinceExtremum = 0
        }
        if x > maximum.location.x {
            self.maximum = point
            travelSinceMaximum = 0
        }
        if x - minimum.location.x >= Self.reversal {
            begin(direction: 1, from: minimum, travel: travelSinceExtremum, at: point)
        } else if maximum.location.x - x >= Self.reversal {
            begin(direction: -1, from: maximum, travel: travelSinceMaximum, at: point)
        }
        return false
    }

    private mutating func begin(direction: CGFloat, from start: Point, travel: CGFloat, at point: Point) {
        self.direction = direction
        legStart = start
        extremum = point
        maximum = nil
        travelToExtremum = travel
        travelSinceExtremum = 0
        travelSinceMaximum = 0
    }

    private mutating func follow(_ point: Point, dy: CGFloat) -> Bool {
        guard let start = legStart, let turn = extremum else { return false }
        travelSinceExtremum += dy
        let x = point.location.x
        if (x - turn.location.x) * direction > 0 {
            extremum = point
            travelToExtremum += travelSinceExtremum
            travelSinceExtremum = 0
            return false
        }
        guard (turn.location.x - x) * direction >= Self.reversal else { return false }

        // Reversal confirmed: the leg start...turn is done, a new one runs turn...now.
        completed.append(Leg(start: start.time, sideways: Self.sideways(
            dx: turn.location.x - start.location.x, travel: travelToExtremum
        )))
        if completed.count > Self.legs - 1 { completed.removeFirst() }
        direction = -direction
        legStart = turn
        extremum = point
        travelToExtremum = travelSinceExtremum
        travelSinceExtremum = 0

        let current = Self.sideways(dx: x - turn.location.x, travel: travelToExtremum)
        guard completed.count == Self.legs - 1,
              completed.allSatisfy(\.sideways), current,
              point.time - completed[0].start <= Self.window
        else { return false }
        hasFired = true
        return true
    }

    private static func sideways(dx: CGFloat, travel: CGFloat) -> Bool {
        travel < abs(dx) * maxVerticalRatio
    }
}

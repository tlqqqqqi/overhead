import Foundation

/// The alarm's rhythm: a group of beats, a pause, repeat, until the limit. Times are seconds
/// since the alarm started; the player asks which beats fell between two of its ticks.
struct AlarmPattern {
    var group = 3
    var spacing: TimeInterval = 0.35
    var cycle: TimeInterval = 2.5
    /// How long the alarm rings unless stopped; `TimerModule.alarmLimit` reads it.
    var limit: TimeInterval = 120

    /// How many beats fall in `(after, upTo]`, before the limit.
    func beats(after start: TimeInterval, upTo end: TimeInterval) -> Int {
        let end = min(end, limit.nextDown)
        guard end > start, end >= 0 else { return 0 }
        let first = Int((max(start, 0) / cycle).rounded(.down))
        let last = Int((end / cycle).rounded(.down))
        var count = 0
        for k in first...last {
            for i in 0..<group {
                let t = Double(k) * cycle + Double(i) * spacing
                if t > start, t <= end { count += 1 }
            }
        }
        return count
    }

    /// One sound per player tick at most: a late tick (sleep, a busy main thread) plays one
    /// beat, never a burst.
    func playsBeat(after start: TimeInterval, upTo end: TimeInterval) -> Bool {
        beats(after: start, upTo: end) > 0
    }

    func isOver(at elapsed: TimeInterval) -> Bool { elapsed >= limit }
}

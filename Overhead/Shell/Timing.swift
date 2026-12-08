import Foundation

/// A one-shot timer the shell rules ask for. The app's driver schedules it on the run loop and
/// reports it back with `id`; a firing whose id is no longer pending is stale and ignored.
struct PendingTimer: Equatable {
    let id: UInt64
    let deadline: TimeInterval
}

/// Hands out timer ids. Ids are never reused, so a late firing can never match a newer timer.
struct TimerIDs {
    private var last: UInt64 = 0

    mutating func next() -> UInt64 {
        last += 1
        return last
    }
}

extension TimeInterval {
    /// Clock values are sums of fractional seconds; treat a hair before the deadline as on time.
    func hasReached(_ deadline: TimeInterval) -> Bool {
        self >= deadline - 1e-9
    }
}

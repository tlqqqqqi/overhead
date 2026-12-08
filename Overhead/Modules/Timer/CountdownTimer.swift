import Foundation

/// The timer's rules. Time comes from an end date on the wall clock, never from counted
/// ticks, so sleep or a closed panel cannot drift it, and a saved timer survives a restart.
struct CountdownTimer: Equatable, Codable {
    enum State: Equatable, Codable {
        case idle
        case running(endsAt: Date)
        case paused(remaining: TimeInterval)
    }

    static let minuteRange = 1...120

    /// The set length, in whole minutes; the dial returns to it after a finish.
    private(set) var minutes: Int
    private(set) var state: State = .idle

    init(minutes: Int = 25) { self.minutes = Self.clamp(minutes) }

    var length: TimeInterval { TimeInterval(minutes * 60) }

    /// A dial position in minutes, snapped to a whole minute inside the range.
    static func snap(_ minutes: Double) -> Int { clamp(Int(minutes.rounded())) }

    private static func clamp(_ minutes: Int) -> Int {
        min(max(minutes, minuteRange.lowerBound), minuteRange.upperBound)
    }

    func remaining(now: Date) -> TimeInterval {
        switch state {
        case .idle: length
        case .running(let endsAt): max(0, endsAt.timeIntervalSince(now))
        case .paused(let remaining): remaining
        }
    }

    /// From idle starts the full length; from paused resumes. Running: no change.
    mutating func start(now: Date) {
        switch state {
        case .idle: state = .running(endsAt: now + length)
        case .paused(let remaining): state = .running(endsAt: now + remaining)
        case .running: break
        }
    }

    mutating func pause(now: Date) {
        guard case .running = state else { return }
        state = .paused(remaining: remaining(now: now))
    }

    mutating func reset() { state = .idle }

    /// A new length. Running restarts it from now; paused holds the new full length.
    mutating func setMinutes(_ newValue: Int, now: Date) {
        minutes = Self.clamp(newValue)
        switch state {
        case .idle: break
        case .running: state = .running(endsAt: now + length)
        case .paused: state = .paused(remaining: length)
        }
    }

    /// True once, when a running timer reaches its end; it then returns to idle.
    mutating func tick(now: Date) -> Bool {
        guard case .running(let endsAt) = state, now >= endsAt else { return false }
        state = .idle
        return true
    }
}

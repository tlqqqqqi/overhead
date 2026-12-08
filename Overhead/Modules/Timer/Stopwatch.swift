import Foundation

/// The count-up mode. Like the timer, time comes from dates on the wall clock, never from
/// counted ticks, so sleep cannot drift it and a saved stopwatch survives a restart.
struct Stopwatch: Equatable, Codable {
    enum State: Equatable, Codable {
        case idle
        /// Counting since `since`, with `before` seconds from earlier runs.
        case running(since: Date, before: TimeInterval)
        case paused(elapsed: TimeInterval)
    }

    private(set) var state: State = .idle

    func elapsed(now: Date) -> TimeInterval {
        switch state {
        case .idle: 0
        case .running(let since, let before): before + max(0, now.timeIntervalSince(since))
        case .paused(let elapsed): elapsed
        }
    }

    mutating func start(now: Date) {
        switch state {
        case .idle: state = .running(since: now, before: 0)
        case .paused(let elapsed): state = .running(since: now, before: elapsed)
        case .running: break
        }
    }

    mutating func pause(now: Date) {
        guard case .running = state else { return }
        state = .paused(elapsed: elapsed(now: now))
    }

    mutating func reset() { state = .idle }
}

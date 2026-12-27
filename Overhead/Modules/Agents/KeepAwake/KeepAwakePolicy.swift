import Foundation

/// What the Keep awake switch is set to.
enum KeepAwakeMode: Equatable, Sendable {
    case off
    /// Awake while agents or their background work run.
    case auto
    /// Awake until this time; nil until turned off.
    case on(until: TimeInterval?)
}

/// Work an agent left running when its turn ended.
struct AgentBackgroundWork: Equatable, Sendable {
    /// Tasks still running at the turn's end.
    var tasks: Int
    /// When the turn ended.
    var since: TimeInterval
    /// The next scheduled wake-up; nil for none.
    var nextWakeUp: TimeInterval?
    /// It may come this much later.
    var wakeUpDelay: TimeInterval = 0
}

/// Whether the Mac is held awake now, and why. Plain rules with a manual clock (one that also
/// runs during sleep); it holds nothing itself.
struct KeepAwakePolicy: Equatable, Sendable {
    /// Seconds the hold lasts after the last work ends.
    static let grace: TimeInterval = 90
    /// Background work alone holds this long after the turn: a dev server never ends by itself.
    static let backgroundLimit: TimeInterval = 3600
    /// A scheduled wake-up holds only when it is due this soon, and then until it must have come.
    static let wakeUpLead: TimeInterval = 1800
    /// At this charge or below, off the charger, normal sleep returns.
    static let batteryFloor = 5
    /// The longest hold in a row, in every mode; a stuck agent must not keep a closed Mac awake
    /// for days.
    static let longestHold: TimeInterval = 12 * 3600

    struct Input: Equatable, Sendable {
        var mode: KeepAwakeMode
        /// Agents at work. One waiting for an approval is not: nobody can answer with the lid
        /// closed.
        var workingAgents = 0
        var background: [AgentBackgroundWork] = []
        /// Percent; nil on a Mac without a battery.
        var battery: Int?
        var isCharging = false
        var thermal: ProcessInfo.ThermalState = .nominal
    }

    enum Verdict: Equatable, Sendable {
        case off
        /// Auto with nothing running: the Mac sleeps as usual.
        case idle
        /// Held by the manual On, until then.
        case on(until: TimeInterval?)
        case working(agents: Int)
        case background(tasks: Int)
        case wakeUp(at: TimeInterval)
        /// The last work ended; the hold ends then.
        case ending(at: TimeInterval)
        /// Normal sleep, whatever the switch says.
        case lowBattery
        case tooHot
        /// Held for `longestHold`. Stays until the work ends or the switch changes.
        case tooLong

        var holds: Bool {
            switch self {
            case .off, .idle, .lowBattery, .tooHot, .tooLong: false
            case .on, .working, .background, .wakeUp, .ending: true
            }
        }
    }

    /// When work was last seen in Auto; nil once its grace is over.
    private var lastWork: TimeInterval?
    /// When the hold in a row began; nil while nothing is held.
    private var heldSince: TimeInterval?
    private var isOverCap = false
    private var lastMode: KeepAwakeMode?

    /// Called at every change and at least every 20 s.
    mutating func evaluate(_ input: Input, now: TimeInterval) -> Verdict {
        if input.mode != lastMode {
            lastMode = input.mode
            heldSince = nil
            isOverCap = false
        }
        let verdict = capped(uncapped(input, now: now), now: now)
        if !verdict.holds { heldSince = nil }
        return verdict
    }

    private mutating func capped(_ verdict: Verdict, now: TimeInterval) -> Verdict {
        if isOverCap {
            switch verdict {
            case .off, .idle:
                isOverCap = false
                return verdict
            case .ending:
                isOverCap = false
                lastWork = nil
                return .idle
            default:
                return .tooLong
            }
        }
        guard verdict.holds else { return verdict }
        let since = heldSince ?? now
        heldSince = since
        guard now >= since + Self.longestHold else { return verdict }
        isOverCap = true
        return .tooLong
    }

    private mutating func uncapped(_ input: Input, now: TimeInterval) -> Verdict {
        let verdict: Verdict
        switch input.mode {
        case .off:
            lastWork = nil
            return .off
        case .on(let until):
            lastWork = nil
            if let until, now >= until { return .off }
            verdict = .on(until: until)
        case .auto:
            verdict = automatic(input, now: now)
        }
        guard verdict.holds else { return verdict }
        if input.thermal == .serious || input.thermal == .critical { return .tooHot }
        if let battery = input.battery, battery <= Self.batteryFloor, !input.isCharging { return .lowBattery }
        return verdict
    }

    private mutating func automatic(_ input: Input, now: TimeInterval) -> Verdict {
        if let work = Self.work(input, now: now) {
            lastWork = now
            return work
        }
        guard let last = lastWork, now < last + Self.grace else {
            lastWork = nil
            return .idle
        }
        return .ending(at: last + Self.grace)
    }

    private static func work(_ input: Input, now: TimeInterval) -> Verdict? {
        if input.workingAgents > 0 { return .working(agents: input.workingAgents) }
        let tasks = input.background.filter { now < $0.since + backgroundLimit }.reduce(0) { $0 + $1.tasks }
        if tasks > 0 { return .background(tasks: tasks) }
        let due = input.background.compactMap { work in
            work.nextWakeUp.flatMap { now >= $0 - wakeUpLead && now <= $0 + work.wakeUpDelay ? $0 : nil }
        }
        return due.min().map { .wakeUp(at: $0) }
    }
}

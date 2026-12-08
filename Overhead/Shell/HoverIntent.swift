import Foundation

/// What lies under the pointer, as the panel's hit regions report it.
enum HoverRegion: Hashable {
    /// The camera-centred notch: hovering it opens the shell.
    case trigger
    /// A live shoulder or the island: reveals its own action and never opens the shell.
    case liveItem
    /// The open body or the pill. The gap between them is in no region (close grace).
    case keepOpen
}

struct HoverTiming: Equatable {
    var openDelay: TimeInterval
    var closeDelay: TimeInterval

    /// Open after NotchNook's 0.12 s. Close after 0.3 s: the user found NotchNook's 0.6 s too long
    /// on the real build; still enough to cross the 8 pt body-pill gap.
    static let standard = HoverTiming(openDelay: 0.12, closeDelay: 0.3)
}

/// Turns pointer samples and timer firings into open and close intents. It never changes the
/// shell itself; `ShellMachine` is the only owner of presentation.
///
/// Contract: a pointer sample at time t is applied before a timer due at t, so re-entering
/// exactly at the close deadline keeps the shell open.
struct HoverIntent {
    enum Intent: Equatable {
        case open
        case close
    }

    private enum Mode { case idle, open }
    private enum Kind { case open, close }

    let timing: HoverTiming
    private(set) var pendingTimer: PendingTimer?
    private var pendingKind: Kind?
    private var mode: Mode = .idle
    private var ids = TimerIDs()

    init(timing: HoverTiming = .standard) {
        self.timing = timing
    }

    /// The regions under the pointer now. Call on every move, and again whenever the panel
    /// shows or its live geometry changes under a still pointer.
    mutating func pointer(in regions: Set<HoverRegion>, at now: TimeInterval) {
        switch mode {
        case .idle:
            if regions.contains(.liveItem) {
                cancel()
            } else if regions.contains(.trigger) {
                if pendingKind != .open { schedule(.open, at: now + timing.openDelay) }
            } else {
                cancel()
            }
        case .open:
            if !regions.isDisjoint(with: [.trigger, .keepOpen]) {
                cancel()
            } else if pendingKind != .close {
                schedule(.close, at: now + timing.closeDelay)
            }
        }
    }

    /// A timer the driver scheduled has fired. Returns the intent, or nil when it is stale
    /// (cancelled or replaced) or early.
    mutating func timerFired(id: UInt64, at now: TimeInterval) -> Intent? {
        guard let pending = pendingTimer, pending.id == id, now.hasReached(pending.deadline),
              let kind = pendingKind
        else { return nil }
        cancel()
        switch kind {
        case .open:
            mode = .open
            return .open
        case .close:
            mode = .idle
            return .close
        }
    }

    /// The shell was opened for another reason (a module holds it open for a file drag).
    mutating func shellDidOpen() {
        mode = .open
        cancel()
    }

    /// The shell closed for another reason (a click, a section action, the screen went away).
    mutating func shellDidClose() {
        mode = .idle
        cancel()
    }

    private mutating func schedule(_ kind: Kind, at deadline: TimeInterval) {
        pendingTimer = PendingTimer(id: ids.next(), deadline: deadline)
        pendingKind = kind
    }

    private mutating func cancel() {
        pendingTimer = nil
        pendingKind = nil
    }
}

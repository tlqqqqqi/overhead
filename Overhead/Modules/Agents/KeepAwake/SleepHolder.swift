import Foundation

/// Holds the Mac awake: an assertion against idle sleep, and the kernel's lid switch with a
/// watchdog that clears it should Overhead die.
@MainActor
final class SleepHolder {
    /// How far the hold reaches.
    enum Lid: Equatable, Sendable {
        case off
        /// Awake with the lid closed too.
        case covered
        /// Only while the lid is open: no watchdog, or this Mac does not obey the switch.
        case openOnly
        /// macOS refused the hold: the Mac may sleep at any time. Tried again at every tick.
        case failed
    }

    /// What the holder does to the Mac and reads from it.
    struct Services {
        /// False when macOS refused.
        var holdIdleSleep: @MainActor () -> Bool
        /// The hold ends by itself soon after Overhead stops renewing it.
        var renewIdleSleep: @MainActor () -> Bool
        var releaseIdleSleep: @MainActor () -> Void
        /// False when the kernel refused.
        var setLidSwitch: @MainActor (Bool) -> Bool
        /// True once the watchdog has answered.
        var startWatchdog: @MainActor () -> Bool
        /// Tells the watchdog that Overhead lives; false when the watchdog is gone.
        var beat: @MainActor () -> Bool
        /// True: the switch is clear or a new watchdog takes over, so this one leaves it alone.
        /// False: this one still has to clear it.
        var endWatchdog: @MainActor (Bool) -> Void
        var isLidClosed: @MainActor () -> Bool
        var hasExternalDisplay: @MainActor () -> Bool
        var isBuiltInScreenOn: @MainActor () -> Bool
        var turnScreenOff: @MainActor () -> Void
        /// Seconds this Mac has slept since it started.
        var timeAsleep: @MainActor () -> TimeInterval
        var lastSleepReason: @MainActor () -> String?
        /// Seconds since the last key, click or movement.
        var timeWithoutInput: @MainActor () -> TimeInterval
        /// Something, such as a video or a call, keeps the display on.
        var isDisplayHeld: @MainActor () -> Bool
        /// Seconds of awake time, from any start.
        var now: @MainActor () -> TimeInterval
        /// An earlier Overhead left the switch set and the kernel refused to clear it at launch.
        var owesClear: Bool
    }

    static let tickInterval: Duration = .seconds(5)
    /// Two clocks read one after the other differ a little; a real sleep is longer.
    private static let shortestSleep: TimeInterval = 1

    /// A watchdog that keeps dying is replaced this often in one hold, then the lid is given up.
    private static let mostReplacements = 3

    /// The lid is tried again this long after it was given up, while it is open.
    private static let retryDelay: TimeInterval = 60
    /// After this many sleeps by the lid in one hold, this Mac does not obey the switch.
    private static let mostLidSleeps = 3

    private(set) var lid = Lid.off
    private let services: Services
    private var isHolding = false
    /// The kernel took the switch and has not taken it back.
    private var isSwitchSet = false
    /// The kernel refused to clear the switch and no watchdog is left to try: every tick does,
    /// also after the release.
    private var owesClear = false
    private var replacements = 0
    private var lidSleeps = 0
    /// When a lid given up is tried again.
    private var retryAt: TimeInterval = 0
    private var wasLidClosed = false
    private var asleepBefore: TimeInterval = 0
    private var rest = ScreenRest(now: 0)
    private var ticking: Task<Void, Never>?

    var isLidClosed: Bool { services.isLidClosed() }
    var hasExternalDisplay: Bool { services.hasExternalDisplay() }

    init(services: Services) {
        self.services = services
        owesClear = services.owesClear
        if owesClear { startTicking() }
    }

    func set(_ on: Bool) {
        guard on != isHolding else {
            // Overhead may be quitting: the last chance for a clear still owed.
            if !on, owesClear { clearAlone() }
            return
        }
        isHolding = on
        if on { hold() } else { release() }
    }

    /// Every `tickInterval` while holding.
    func tick() {
        if owesClear { clearAlone() }
        guard isHolding else { return stopTicking() }
        guard lid != .failed else { return startAgain() }
        guard services.renewIdleSleep() else {
            if lid == .covered { giveUpSwitch() }
            lid = .failed
            return
        }
        checkSleep()
        retryLid()
        keepSwitch()
        darkenScreen()
    }

    private func hold() {
        replacements = 0
        lidSleeps = 0
        wasLidClosed = services.isLidClosed()
        asleepBefore = services.timeAsleep()
        rest = ScreenRest(now: services.now())
        start()
        startTicking()
    }

    private func startTicking() {
        ticking?.cancel()
        ticking = Task { [weak self] in
            while true {
                try? await Task.sleep(for: Self.tickInterval)
                guard !Task.isCancelled, let self else { return }
                tick()
            }
        }
    }

    private func start() {
        guard services.holdIdleSleep() else { lid = .failed; return }
        coverLid()
    }

    /// macOS had refused the hold. A lid given up before stays so, under the rules of `retryLid`.
    private func startAgain() {
        guard lidSleeps > 0 else { return start() }
        guard services.holdIdleSleep() else { return }
        lid = .openOnly
        retryLid()
    }

    private func coverLid() {
        if services.startWatchdog() { switchOn() } else { leaveLid() }
    }

    private func leaveLid() {
        lid = .openOnly
        retryAt = services.now() + Self.retryDelay
    }

    /// Only with the lid open: behind a closed one the Mac may be about to sleep.
    private func retryLid() {
        guard lid == .openOnly, lidSleeps < Self.mostLidSleeps, services.now() >= retryAt, !services.isLidClosed() else { return }
        replacements = 0
        coverLid()
    }

    /// The switch goes first and only once: powerd sets the same bit itself while the Mac goes to
    /// sleep, and clearing it then would disturb that.
    private func release() {
        if lid == .covered { giveUpSwitch() }
        services.releaseIdleSleep()
        lid = .off
        stopTicking()
    }

    private func stopTicking() {
        guard !owesClear else { return }
        ticking?.cancel()
        ticking = nil
    }

    private func switchOn() {
        guard services.setLidSwitch(true) else { return giveUpSwitch() }
        isSwitchSet = true
        owesClear = false
        lid = .covered
        // Again after the switch: a watchdog that cleared it just before must clear it once more
        // when Overhead dies.
        _ = services.beat()
    }

    /// A clear the kernel refused stays with the watchdog, which goes on trying.
    private func giveUpSwitch() {
        let isClear = services.setLidSwitch(false) || !isSwitchSet
        isSwitchSet = false
        if !isClear, !services.beat() { owesClear = true }
        services.endWatchdog(isClear)
        leaveLid()
    }

    private func clearAlone() {
        owesClear = !services.setLidSwitch(false)
        if !owesClear { isSwitchSet = false }
    }

    /// Slept because of the lid while the switch was set: another program made macOS clear it, or
    /// this Mac does not obey it. Covered again as soon as the lid is open.
    private func checkSleep() {
        let asleep = services.timeAsleep()
        guard asleep - asleepBefore > Self.shortestSleep else { return }
        asleepBefore = asleep
        rest = ScreenRest(now: services.now())
        if lid == .covered, services.lastSleepReason() == "Clamshell Sleep" {
            giveUpSwitch()
            lidSleeps += 1
            retryAt = services.now()
        }
    }

    /// Set again each time: powerd uses the same bit and may have cleared it.
    private func keepSwitch() {
        guard lid == .covered else { return }
        if !services.beat() {
            services.endWatchdog(true)
            replacements += 1
            guard replacements <= Self.mostReplacements, services.startWatchdog() else {
                clearAlone()
                leaveLid()
                return
            }
        }
        switchOn()
    }

    /// macOS leaves the panel lit behind a closed lid held awake, and the session unlocked.
    /// The command darkens every display, so one on the desk is left alone.
    private func darkenScreen() {
        let isClosed = services.isLidClosed(), hasExternal = services.hasExternalDisplay()
        // Opening the lid is use, though no key was pressed.
        if wasLidClosed, !isClosed { rest = ScreenRest(now: services.now()) }
        wasLidClosed = isClosed
        let isRested = rest.isDue(
            withoutInput: services.timeWithoutInput(), isDisplayHeld: services.isDisplayHeld() || hasExternal,
            now: services.now())
        guard !hasExternal else { return }
        if isClosed {
            // Asked again when it failed, or when something lit the panel behind the lid.
            if lid == .covered, services.isBuiltInScreenOn() { services.turnScreenOff() }
        } else if isRested {
            services.turnScreenOff()
        }
    }
}

/// When the screen of an open Mac held awake goes dark: once per stretch without input, and never
/// sooner than `delay` after a video or a call let go of the display.
struct ScreenRest: Equatable, Sendable {
    static let delay: TimeInterval = 300

    /// When the hold began or the display was last held.
    private var lastNeeded: TimeInterval
    private var isDark = false

    init(now: TimeInterval) {
        lastNeeded = now
    }

    /// True once, when the screen should go off now.
    mutating func isDue(withoutInput: TimeInterval, isDisplayHeld: Bool, now: TimeInterval) -> Bool {
        if isDisplayHeld { lastNeeded = now }
        guard min(withoutInput, now - lastNeeded) >= Self.delay else {
            isDark = false
            return false
        }
        defer { isDark = true }
        return !isDark
    }
}

import AppKit
import Observation

/// Keep awake as the user sees it: what the bolt on Home is set to, what that does now, and the
/// hold itself. Off until switched on.
@MainActor
@Observable
final class KeepAwake {
    enum Choice: String, CaseIterable, Sendable {
        case off, auto, oneHour, threeHours, untilOff

        static let manual: [Choice] = [.oneHour, .threeHours, .untilOff]
        var isManual: Bool { Self.manual.contains(self) }

        var title: String {
            switch self {
            case .off: "Off"
            case .auto: "Auto"
            case .oneHour: "1 Hour"
            case .threeHours: "3 Hours"
            case .untilOff: "Until I Turn It Off"
            }
        }

        fileprivate var duration: TimeInterval? {
            switch self {
            case .oneHour: 3600
            case .threeHours: 3 * 3600
            case .off, .auto, .untilOff: nil
            }
        }
    }

    /// What it reads and does outside itself.
    struct Services {
        /// Seconds on a clock that also runs during sleep.
        var now: @MainActor () -> TimeInterval
        /// The agents' work, on that clock.
        var work: @MainActor () -> (agents: Int, background: [AgentBackgroundWork])
        /// Nil on a Mac without a battery.
        var battery: @MainActor () -> (percent: Int, isPowered: Bool)?
        var thermal: @MainActor () -> ProcessInfo.ThermalState
        var announce: @MainActor (String) -> Void
        var turnScreenOff: @MainActor () -> Void
    }

    static let settingKey = "keepAwake.auto"
    /// The choice an update carries over its restart: what, until when, and when it was kept.
    private static let keptKey = "keepAwake.kept"
    private static let keptFor: TimeInterval = 600
    private static let interval: TimeInterval = 5

    private(set) var choice: Choice
    private(set) var verdict = KeepAwakePolicy.Verdict.off
    private(set) var lid = SleepHolder.Lid.off

    @ObservationIgnored private let services: Services
    @ObservationIgnored private let holder: SleepHolder
    @ObservationIgnored private let settings: SettingsStore
    @ObservationIgnored private var policy = KeepAwakePolicy()
    /// When the chosen time is over; nil for none.
    @ObservationIgnored private var until: TimeInterval?
    @ObservationIgnored private var timer: Timer?

    /// Auto comes back after a restart; a time chosen by hand only after an update's.
    init(services: Services, holder: SleepHolder, settings: SettingsStore) {
        self.services = services
        self.holder = holder
        self.settings = settings
        choice = settings.bool(Self.settingKey) == true ? .auto : .off
        takeKept()
    }

    func start() {
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: Self.interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
    }

    func choose(_ new: Choice) {
        until = new.duration.map { services.now() + $0 }
        // Chosen anew, everything counts from now, the longest hold included.
        policy = KeepAwakePolicy()
        choice = new
        settings.set(Self.settingKey, .bool(new == .auto))
        settings.set(Self.keptKey, nil)
        refresh()
    }

    /// The lid is closed and only the hold keeps the Mac awake: a restart would let it sleep. With
    /// a display on the desk and power macOS itself keeps it awake.
    var isHoldingClosedLid: Bool {
        guard verdict.holds, lid == .covered, holder.isLidClosed else { return false }
        return !(holder.hasExternalDisplay && services.battery()?.isPowered ?? true)
    }

    /// Before the restart of an update: a time chosen by hand goes on after it.
    func keepForUpdate() {
        guard choice.isManual else { return }
        let parts = [choice.rawValue, until.map { String($0) } ?? "", String(services.now())]
        settings.set(Self.keptKey, .string(parts.joined(separator: "|")))
    }

    /// Once, and only right after it: the clock starts over with the Mac.
    private func takeKept() {
        guard let kept = settings.string(Self.keptKey) else { return }
        settings.set(Self.keptKey, nil)
        let parts = kept.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 3, let old = Choice(rawValue: parts[0]), old.isManual, let at = TimeInterval(parts[2]) else { return }
        let age = services.now() - at
        guard age >= 0, age <= Self.keptFor else { return }
        choice = old
        until = TimeInterval(parts[1])
    }

    func turnScreenOff() { services.turnScreenOff() }

    /// Overhead quits: the Mac sleeps as usual again.
    func stop() {
        timer?.invalidate()
        timer = nil
        holder.set(false)
        lid = holder.lid
    }

    func refresh() {
        guard choice != .off || verdict != .off else { return }
        let work = services.work(), battery = services.battery()
        let mode: KeepAwakeMode = switch choice {
        case .off: .off
        case .auto: .auto
        case .oneHour, .threeHours, .untilOff: .on(until: until)
        }
        let new = policy.evaluate(
            KeepAwakePolicy.Input(
                mode: mode, workingAgents: work.agents, background: work.background,
                battery: battery?.percent, isCharging: battery?.isPowered ?? false, thermal: services.thermal()),
            now: services.now())
        let old = verdict
        verdict = new
        holder.set(new.holds)
        lid = holder.lid
        if new == .tooLong, old != .tooLong { services.announce("Awake for 12 hours, sleep is back to normal") }
        // A time chosen by hand is over, by itself or by the longest hold.
        if choice.isManual, new == .off || new == .tooLong { choose(.off) }
    }

    /// Switched on, but the Mac is not held as asked.
    var isWarning: Bool {
        switch verdict {
        case .lowBattery, .tooHot, .tooLong: true
        case .off, .idle: false
        case .on, .working, .background, .wakeUp, .ending: lid != .covered
        }
    }

    /// One line on what it does now.
    var status: String {
        let text = switch verdict {
        case .off: "Keep awake is off"
        case .idle: "No agents working, the Mac sleeps as usual"
        case .on(let until): until.map { "Awake until \(clock($0))" } ?? "Awake until you turn it off"
        case .working(let agents): "Awake: \(agents) \(agents == 1 ? "agent" : "agents") working"
        case .background(let tasks): "Awake: \(tasks) background \(tasks == 1 ? "task" : "tasks") running"
        case .wakeUp: "Awake: an agent continues soon"
        case .ending: "Agents finished, normal sleep in a moment"
        case .lowBattery: "Paused: the battery is low"
        case .tooHot: "Paused: the Mac is too hot"
        case .tooLong: "Paused after 12 hours awake"
        }
        guard verdict.holds else { return text }
        return switch lid {
        case .openOnly: text + ", but only with the lid open"
        case .failed: "macOS does not let Overhead keep the Mac awake"
        case .covered, .off: text
        }
    }

    private func clock(_ time: TimeInterval) -> String {
        Date(timeIntervalSinceNow: time - services.now()).formatted(date: .omitted, time: .shortened)
    }
}

extension KeepAwake {
    /// The real one, reading the agents' sessions.
    static func live(agents: AgentsModule?, settings: SettingsStore) -> KeepAwake {
        let now: @MainActor @Sendable () -> TimeInterval = { PowerClock.awake() + PowerClock.asleep() }
        return KeepAwake(
            services: Services(
                now: now,
                work: { [weak agents] in agents?.keepAwakeWork(now: now()) ?? (0, []) },
                battery: { (try? LiveBatteryReader().read()).map { ($0.percent, $0.isPowered) } },
                thermal: { ProcessInfo.processInfo.thermalState },
                announce: { [weak agents] in agents?.announceKeepAwake($0) },
                turnScreenOff: { PowerState.turnScreenOff() }),
            holder: SleepHolder(services: .live(marker: LidMarker(backend: UserDefaults.standard))), settings: settings)
    }
}

/// Remembers that the lid switch may be set, so that the next launch clears it when both
/// Overhead and its watchdog were killed. A restart of the Mac clears the switch by itself.
@MainActor
struct LidMarker {
    static let key = "keepAwake.lidSwitch"
    var backend: any SettingsBackend
    /// Names this start of the Mac.
    var boot: String? = Self.currentBoot

    static var currentBoot: String? {
        var size = 0
        guard sysctlbyname("kern.bootsessionuuid", nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var bytes = [UInt8](repeating: 0, count: size)
        guard sysctlbyname("kern.bootsessionuuid", &bytes, &size, nil, 0) == 0 else { return nil }
        return String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
    }

    /// Sets the switch with the marker written first; a clear the kernel took removes it.
    func set(_ on: Bool, _ change: (Bool) -> Bool) -> Bool {
        if on, backend.object(forKey: Self.key) as? String != boot { backend.set(boot, forKey: Self.key) }
        let isDone = change(on)
        if !on, isDone { backend.set(nil, forKey: Self.key) }
        return isDone
    }

    /// At launch: clears a switch the last Overhead left behind, and nobody else's. False when
    /// the kernel refused: the clear is still owed.
    func recover(_ change: (Bool) -> Bool) -> Bool {
        guard let left = backend.object(forKey: Self.key) as? String else { return true }
        if left == boot { return set(false, change) }
        backend.set(nil, forKey: Self.key)
        return true
    }
}

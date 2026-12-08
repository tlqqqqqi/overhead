import CoreGraphics
import Foundation
import Observation
import SwiftUI

/// A plain countdown: set on a minutes dial, shown in the closed notch while it runs,
/// announced with a peek and an optional sound when it ends.
@MainActor
@Observable
final class TimerModule: NotchModule, TimerProviding {
    let id = "timer"

    enum Mode: String, Codable { case timer, stopwatch }

    private(set) var timer: CountdownTimer
    private(set) var stopwatch: Stopwatch
    /// Timer and stopwatch are one state: only the current mode can run.
    private(set) var mode: Mode
    /// When the alarm started; nil when silent.
    private(set) var ringingSince: Date?
    /// Kept in Settings (`soundKey`), migrated from `module.timer.sound`.
    var soundOn: Bool {
        didSet {
            guard soundOn != oldValue else { return }
            context?.settings.set(Self.soundKey, .bool(soundOn))
        }
    }
    /// Bumped each second while running, so views and the shoulder read a fresh value.
    private(set) var now: Date
    /// What the countdown is for, when another module started it (a task's title): shown on the
    /// shoulder and in the finish peek.
    private(set) var label: String?
    /// Who started the countdown; told when it finishes. Saved with it, cleared on reset or
    /// replacement.
    private(set) var origin: TimerOrigin?

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let wallClock: () -> Date
    @ObservationIgnored private let ticker: TimerTicking
    @ObservationIgnored private let sound: TimerSoundPlaying
    @ObservationIgnored private var context: ModuleContext?
    @ObservationIgnored private var ticking = false

    private enum Keys {
        /// Session data: stays out of the settings document.
        static let state = "module.timer.saved"
        static let legacySound = "module.timer.sound"
    }

    static let soundKey = "timer.sound"
    @ObservationIgnored private var settingsObservation: SettingsObservation?

    /// The countdown or stopwatch in a shoulder, and the ringing alarm.
    static let liveNotice = Notice(id: "timer.live", title: "Running timer and stopwatch", defaultOn: true, kind: .live)
    /// "Timer finished" and "ended at" peeks.
    static let finishedNotice = Notice(id: "timer.finished", title: "Timer finished", defaultOn: true, kind: .peek)
    var notices: [Notice] { [Self.liveNotice, Self.finishedNotice] }

    var settingsContent: AnyView? { AnyView(TimerSettingsView(module: self)) }

    private struct Saved: Codable {
        var timer: CountdownTimer
        var stopwatch: Stopwatch
        var mode: Mode
        var label: String?
        var origin: TimerOrigin?
    }

    static let finishedPeek = PeekItem(key: "timer.finished", text: "Timer finished", symbol: "timer",
                                       notice: finishedNotice.id)
    /// How long the alarm rings unless stopped.
    static let alarmLimit: TimeInterval = AlarmPattern().limit

    convenience init() {
        self.init(defaults: .standard, wallClock: Date.init, ticker: SystemTicker(), sound: RingtoneAlarm())
    }

    init(defaults: UserDefaults, wallClock: @escaping () -> Date, ticker: TimerTicking, sound: TimerSoundPlaying) {
        self.defaults = defaults
        self.wallClock = wallClock
        self.ticker = ticker
        self.sound = sound
        now = wallClock()
        let saved = defaults.data(forKey: Keys.state).flatMap { try? JSONDecoder().decode(Saved.self, from: $0) }
        timer = saved?.timer ?? CountdownTimer()
        stopwatch = saved?.stopwatch ?? Stopwatch()
        mode = saved?.mode ?? .timer
        label = saved?.label
        origin = saved?.origin
        soundOn = true
    }

    /// Nothing here is optional work: a countdown, a stopwatch and the alarm run on whether the
    /// Timer is in use or not (owed work), so `usageChanged` keeps its default.
    func attach(_ context: ModuleContext) {
        context.settings.migrateBool(legacyKey: Keys.legacySound, to: Self.soundKey)
        soundOn = context.settings.bool(Self.soundKey) ?? true
        settingsObservation = context.settings.observe { [weak self] settings in
            let value = settings.bool(Self.soundKey) ?? true
            if self?.soundOn != value { self?.soundOn = value }
        }
        self.context = context
        dropStaleFinish()
        syncTicker()
        if isRunning { tick() }
    }

    /// A timer that ended more than this long before launch is reported, not rung.
    static let staleFinishLimit: TimeInterval = 60

    /// A restored timer that ran out long ago while Overhead was quit: a silent peek with
    /// its end time, then idle. One that ended just now still rings through tick().
    private func dropStaleFinish() {
        guard mode == .timer, case .running(let endsAt) = timer.state,
              now.timeIntervalSince(endsAt) > Self.staleFinishLimit else { return }
        timer.reset()
        let (label, origin) = (label, origin)
        clearOrigin()
        save()
        context?.peek(Self.endedPeek(at: endsAt, label: label, origin: origin))
        if let origin { context?.timerFinished(origin) }
    }

    static func endedPeek(at endsAt: Date, label: String? = nil, origin: TimerOrigin? = nil) -> PeekItem {
        PeekItem(
            key: "timer.ended",
            text: "\(label ?? "Timer") ended at \(endsAt.formatted(date: .omitted, time: .shortened))",
            symbol: "timer",
            section: origin?.section,
            notice: finishedNotice.id
        )
    }

    /// The finish peek: "Timer finished", or the label's ("Send notes finished") opening the
    /// section of the module that started it.
    static func finishedPeek(label: String?, origin: TimerOrigin?) -> PeekItem {
        guard let label else { return finishedPeek }
        var peek = finishedPeek
        peek.text = "\(label) finished"
        peek.section = origin?.section
        return peek
    }

    // MARK: Countdowns for other modules

    /// Another module's countdown (ModuleContext.startTimer): starts the timer for `minutes`
    /// with a label, only when nothing runs, is paused or rings - never replaces the user's.
    func startTimer(minutes: Int, label: String, origin: TimerOrigin) -> TimerStartResult {
        guard !isActive, !isRinging else { return .busy }
        update {
            $0.stopwatch.reset()
            $0.mode = .timer
            $0.timer.reset()
            $0.timer.setMinutes(minutes, now: $0.now)
            $0.timer.start(now: $0.now)
            $0.label = label
            $0.origin = origin
        }
        return .started
    }

    private func clearOrigin() {
        label = nil
        origin = nil
    }

    // MARK: State

    var isRunning: Bool {
        switch mode {
        case .timer: if case .running = timer.state { true } else { false }
        case .stopwatch: if case .running = stopwatch.state { true } else { false }
        }
    }

    /// Running or paused, in either mode.
    var isActive: Bool {
        switch mode {
        case .timer: timer.state != .idle
        case .stopwatch: stopwatch.state != .idle
        }
    }

    var isRinging: Bool { ringingSince != nil }

    /// What the big number shows: remaining for the timer, elapsed for the stopwatch.
    var displayed: TimeInterval {
        mode == .timer ? timer.remaining(now: now) : stopwatch.elapsed(now: now)
    }

    var remaining: TimeInterval { timer.remaining(now: now) }

    // MARK: Actions

    /// Starts or resumes the timer (leaving stopwatch mode).
    func start() {
        update {
            if $0.mode == .stopwatch { $0.stopwatch.reset(); $0.mode = .timer }
            $0.timer.start(now: $0.now)
        }
    }

    func startStopwatch() {
        update {
            $0.clearOrigin()
            $0.timer.reset()
            $0.mode = .stopwatch
            $0.stopwatch.start(now: $0.now)
        }
    }

    func pause() {
        update { $0.mode == .timer ? $0.timer.pause(now: $0.now) : $0.stopwatch.pause(now: $0.now) }
    }

    /// Pause or resume whichever mode is current.
    func toggle() {
        if isRunning { pause() } else if mode == .timer { start() } else { update { $0.stopwatch.start(now: $0.now) } }
    }

    /// Stops either mode and returns to the idle timer.
    func close() {
        update {
            $0.clearOrigin()
            $0.timer.reset()
            $0.stopwatch.reset()
            $0.mode = .timer
        }
    }

    func reset() { close() }

    /// A new length from the dial replaces another module's countdown: its origin goes.
    func setMinutes(_ minutes: Int) {
        update {
            $0.clearOrigin()
            $0.timer.setMinutes(minutes, now: $0.now)
        }
    }

    func stopAlarm() {
        guard isRinging else { return }
        ringingSince = nil
        sound.stopAlarm()
        syncTicker()
        context?.changed()
    }

    private func update(_ change: (TimerModule) -> Void) {
        now = wallClock()
        if isRinging { ringingSince = nil; sound.stopAlarm() }
        change(self)
        save()
        syncTicker()
        context?.changed()
    }

    /// The beat runs while counting or ringing, and only then.
    private func syncTicker() {
        let needed = isRunning || isRinging
        if needed, !ticking { ticker.start { [weak self] in self?.tick() } }
        if !needed, ticking { ticker.stop() }
        ticking = needed
    }

    private func tick() {
        now = wallClock()
        if let since = ringingSince, now.timeIntervalSince(since) >= Self.alarmLimit {
            ringingSince = nil
            sound.stopAlarm()
        }
        if mode == .timer, timer.tick(now: now) {
            let (label, origin) = (label, origin)
            clearOrigin()
            save()
            context?.peek(Self.finishedPeek(label: label, origin: origin))
            if let origin { context?.timerFinished(origin) }
            if soundOn {
                ringingSince = now
                sound.startAlarm()
            }
        }
        syncTicker()
        context?.changed()
    }

    private func save() {
        let saved = Saved(timer: timer, stopwatch: stopwatch, mode: mode, label: label, origin: origin)
        if let data = try? JSONEncoder().encode(saved) { defaults.set(data, forKey: Keys.state) }
    }

    // MARK: Notch

    var liveItems: [LiveItem] {
        if isRinging {
            return [LiveItem(
                feature: LiveFeature(kind: .timer, pausedSince: nil),
                shoulder: ShoulderContent(lead: .symbol("bell.fill"), trail: .value("0:00"), tint: Palette.timer),
                peek: nil,
                action: ShoulderAction(symbol: "bell.slash.fill", label: "Stop alarm") { [weak self] in
                    self?.stopAlarm()
                },
                notice: Self.liveNotice.id
            )]
        }
        guard isActive else { return [] }
        let paused = !isRunning
        let lead: ShoulderContent.Lead = mode == .timer
            ? .ring(progress: timer.length > 0 ? remaining / timer.length : 0)
            : .ring(progress: Self.minuteProgress(displayed))
        return [LiveItem(
            feature: LiveFeature(kind: .timer, pausedSince: nil),
            shoulder: ShoulderContent(
                lead: lead,
                trail: .value(showsLabel ? Self.shoulderLabel(label ?? "") : displayedText),
                tint: paused ? .secondary : Palette.timer
            ),
            peek: nil,
            action: ShoulderAction(
                symbol: paused ? "play.fill" : "pause.fill",
                label: paused ? "Resume" : "Pause"
            ) { [weak self] in self?.toggle() },
            notice: Self.liveNotice.id
        )]
    }

    /// A labelled countdown shows its label on the shoulder for the first seconds of every
    /// `labelCycle` while it runs, the time the rest of it; paused, the time.
    static let labelCycle = 15
    static let labelSeconds = 3

    private var showsLabel: Bool {
        guard label != nil, mode == .timer, isRunning else { return false }
        let elapsed = Int(max(0, timer.length - remaining).rounded(.down))
        return elapsed % Self.labelCycle < Self.labelSeconds
    }

    /// The label as it fits a shoulder: at most ten characters, else nine and an ellipsis.
    static func shoulderLabel(_ label: String) -> String {
        let label = label.trimmingCharacters(in: .whitespacesAndNewlines)
        guard label.count > 10 else { return label }
        return label.prefix(9).trimmingCharacters(in: .whitespaces) + "…"
    }

    /// The stopwatch ring: whole seconds into the current minute over 60, so it fills once a
    /// minute in step with the shown time and starts empty again on each whole minute.
    static func minuteProgress(_ elapsed: TimeInterval) -> Double {
        Double(Int(max(0, elapsed).rounded(.down)) % 60) / 60
    }

    /// The big number as text: a countdown rounds up (its last second shows 0:01), a stopwatch
    /// rounds down (it shows 0:00 for its whole first second, then counts whole seconds).
    var displayedText: String { Self.format(displayed, rounding: mode == .timer ? .up : .down) }

    /// "m:ss", or "h:mm:ss" from an hour. Rounds up by default, so the last second shows 0:01.
    static func format(_ seconds: TimeInterval, rounding: FloatingPointRoundingRule = .up) -> String {
        let total = Int(max(0, seconds).rounded(rounding))
        let h = total / 3600, m = total / 60 % 60, s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }

    // MARK: Panel

    /// No tab: the timer lives on Home only.
    var section: ModuleSection? { nil }

    var widgets: [ModuleWidget] {
        [ModuleWidget(id: "timer", title: "Timer", width: 255) { AnyView(TimerPanelView(module: self)) }]
    }
}

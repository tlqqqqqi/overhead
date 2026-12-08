import Foundation
@testable import Overhead

/// A delay scheduler the test fires by hand; the wall clock is moved separately.
@MainActor
final class FakeCalendarScheduler: CalendarScheduling {
    final class Entry: CalendarScheduled {
        let delay: TimeInterval
        let action: @MainActor () -> Void
        private(set) var cancelled = false
        init(delay: TimeInterval, action: @escaping @MainActor () -> Void) {
            self.delay = delay
            self.action = action
        }

        func cancel() { cancelled = true }
    }

    private(set) var entries: [Entry] = []
    var pending: [Entry] { entries.filter { !$0.cancelled } }

    func after(_ delay: TimeInterval, _ action: @escaping @MainActor () -> Void) -> any CalendarScheduled {
        let entry = Entry(delay: delay, action: action)
        entries.append(entry)
        return entry
    }

    /// Runs every pending action once, in the order scheduled.
    func fire() {
        let due = pending
        due.forEach { $0.cancel() }
        due.forEach { $0.action() }
    }
}

/// A shell recorder for the Calendar's reminders and timer capability: peeks, withdrawals,
/// sections shown and timer starts (answered with `timerResult`).
@MainActor
final class CalendarShellRecorder {
    struct TimerStart: Equatable {
        var minutes: Int
        var label: String
        var originID: String
    }

    private(set) var timerStarts: [TimerStart] = []
    var timerResult: TimerStartResult = .started
    private(set) var peeks: [PeekItem] = []
    private(set) var withdrawn: [String] = []
    private(set) var shownSections: [SectionID] = []
    let settings: SettingsStore

    init(settings: SettingsStore = SettingsStore(backend: InMemorySettingsBackend())) {
        self.settings = settings
    }

    lazy var context = ModuleContext(
        now: { 0 },
        settings: settings,
        changed: {},
        peek: { [weak self] in self?.peeks.append($0) },
        showSection: { [weak self] in self?.shownSections.append($0) },
        holdOpen: { _, _ in },
        withdraw: { [weak self] in self?.withdrawn.append($0) },
        startTimer: { [weak self] minutes, label, originID in
            guard let self else { return .busy }
            self.timerStarts.append(TimerStart(minutes: minutes, label: label, originID: originID))
            return self.timerResult
        }
    )
}

/// The wall clock a reminder test moves.
@MainActor
final class WallClock {
    var now: Date
    init(_ now: Date) { self.now = now }
}

enum ReminderFixture {
    /// Fresh defaults; reminders on unless `on` is false.
    static func defaults(on: Bool = true) -> UserDefaults {
        let defaults = UserDefaults(suiteName: "overhead.tests.calendar.\(UUID().uuidString)")!
        defaults.set(on, forKey: CalendarModule.Keys.meetingReminders)
        return defaults
    }

    /// Meeting reminders off in a context's settings, as the old switch set to false was.
    @MainActor
    static func switchOff(_ settings: SettingsStore) {
        settings.setNotice(CalendarModule.meetingSoonNotice.id, on: false)
        settings.setNotice(CalendarModule.meetingNowNotice.id, on: false)
    }

    struct Rig {
        let module: CalendarModule
        let shell: CalendarShellRecorder
        let scheduler: FakeCalendarScheduler
        let clock: WallClock
        let center: NotificationCenter
        let workspace: NotificationCenter
        let defaults: UserDefaults
    }

    /// A module with reminders wired to fakes, attached and settled.
    @MainActor
    /// Settings live in `defaults` too, so the old reminder switch migrates; `prepare` changes
    /// them before the module attaches.
    static func rig(_ source: FakeCalendarSource, at now: Date, defaults: UserDefaults = defaults(),
                    prepare: (SettingsStore) -> Void = { _ in }) async -> Rig {
        let clock = WallClock(now)
        let scheduler = FakeCalendarScheduler()
        let center = NotificationCenter()
        let workspace = NotificationCenter()
        let module = CalendarModule(source: source, opener: FakeCalendarOpener(), wallClock: { clock.now },
                                    calendar: CalendarFixture.calendar, notifications: center,
                                    defaults: defaults, scheduler: scheduler, workspaceNotifications: workspace)
        let settings = SettingsStore(backend: defaults)
        prepare(settings)
        let shell = CalendarShellRecorder(settings: settings)
        module.attach(shell.context)
        await module.settle()
        return Rig(module: module, shell: shell, scheduler: scheduler, clock: clock, center: center,
                   workspace: workspace, defaults: defaults)
    }
}

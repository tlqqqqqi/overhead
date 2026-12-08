import Foundation
@testable import Overhead

/// A shell for quick-add tests: hands out keyboard sessions like `PanelController` (one at a
/// time, a newer one replaces the older), or refuses them; records section switches and every
/// end reason in order.
@MainActor
final class FakeKeyboardShell {
    /// True: `beginKeyboardSession` returns nil (panel not open, another tab shown).
    var refuses = false
    private(set) var sessions: [KeyboardSession] = []
    private(set) var ends: [KeyboardSessionEnd] = []
    /// "show:<section>" and "keyboard", in call order.
    private(set) var log: [String] = []

    /// Holds the shell strongly (a cycle, fine in a test): the module keeps the context, so
    /// the shell lives as long as the module even when the test drops its own reference.
    lazy var context = ModuleContext(
        now: { 0 },
        changed: {},
        peek: { _ in },
        showSection: { self.log.append("show:\($0.rawValue)") },
        holdOpen: { _, _ in },
        keyboard: { onEnd in self.begin(onEnd) }
    )

    var active: KeyboardSession? { sessions.last.flatMap { $0.isActive ? $0 : nil } }

    private func begin(_ onEnd: @escaping (KeyboardSessionEnd) -> Void) -> KeyboardSession? {
        guard !refuses else { return nil }
        log.append("keyboard")
        let previous = active
        let session = KeyboardSession(section: .calendar, onEnd: { [weak self] reason in
            self?.ends.append(reason)
            onEnd(reason)
        }, endRequested: { $0.finish(.ended) })
        sessions.append(session)
        previous?.finish(.replaced)
        return session
    }

    /// Ends the active session as the shell would: tab change, outside click, screen loss.
    func end(_ reason: KeyboardSessionEnd) { active?.finish(reason) }
}

@MainActor
final class FakePasteboard: CalendarCopying {
    private(set) var copied: [String] = []
    func copy(_ string: String) { copied.append(string) }
}

enum NewItemFixture {
    /// Two writable calendars and a read-only one; the source's default is the second.
    static let calendars = [
        CalendarList(id: "cal-1", title: "Work", color: CalendarFixture.red, entity: .events, isWritable: true),
        CalendarList(id: "cal-2", title: "Home", color: CalendarFixture.blue, entity: .events, isWritable: true),
        CalendarList(id: "cal-ro", title: "Holidays", color: CalendarFixture.red, entity: .events, isWritable: false),
    ]

    static func source(calendars: [CalendarList] = calendars, lists: [CalendarList] = CalendarFixture.lists,
                       defaultCalendar: String? = "cal-2", defaultList: String? = "list-1",
                       events: CalendarAccess = .full, reminders: CalendarAccess = .full) async -> FakeCalendarSource {
        let source = await CalendarFixture.source(events: events, reminders: reminders)
        await source.update {
            $0.calendarList = calendars
            $0.reminderLists = lists
            $0.defaultCalendarID = defaultCalendar
            $0.defaultListID = defaultList
        }
        return source
    }

    /// A module on the fake shell, shown in full, loaded.
    @MainActor
    static func module(_ source: FakeCalendarSource, clock: @escaping () -> Date = { CalendarFixture.now },
                       opener: FakeCalendarOpener = FakeCalendarOpener(),
                       pasteboard: FakePasteboard = FakePasteboard()) async -> (CalendarModule, FakeKeyboardShell) {
        let module = CalendarModule(source: source, opener: opener, wallClock: clock, calendar: CalendarFixture.calendar,
                                    notifications: NotificationCenter(), pasteboard: pasteboard,
                                    defaults: ReminderFixture.defaults(on: false))
        let shell = FakeKeyboardShell()
        ReminderFixture.switchOff(shell.context.settings)
        module.attach(shell.context)
        module.visibilityChanged(.full)
        await module.settle()
        return (module, shell)
    }
}

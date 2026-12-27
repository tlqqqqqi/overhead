import AppKit
import CoreGraphics
import Foundation
import Observation
import SwiftUI

/// Apple's two apps the tab hands over to. No exact-item handoff is documented for macOS 26,
/// so the buttons open the app only.
enum CalendarApp: Equatable {
    case calendar, reminders

    var bundleID: String { self == .calendar ? "com.apple.iCal" : "com.apple.reminders" }
}

/// Opening other apps and links: the system in the app, a recorder in tests.
@MainActor
protocol CalendarOpening {
    func openApp(_ app: CalendarApp)
    func open(_ url: URL)
}

@MainActor
struct SystemCalendarOpener: CalendarOpening {
    func openApp(_ app: CalendarApp) {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: app.bundleID) else { return }
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
    }

    func open(_ url: URL) { NSWorkspace.shared.open(url) }
}

/// A delayed action that can be called off.
@MainActor
protocol CalendarScheduled: AnyObject {
    func cancel()
}

/// The delay scheduler for meeting reminders: real waits in the app, fired by hand in tests.
/// It never tells the time; the wall clock is injected separately.
@MainActor
protocol CalendarScheduling {
    func after(_ delay: TimeInterval, _ action: @escaping @MainActor () -> Void) -> any CalendarScheduled
}

@MainActor
struct SystemCalendarScheduler: CalendarScheduling {
    private final class Wait: CalendarScheduled {
        var task: Task<Void, Never>?
        func cancel() { task?.cancel() }
    }

    func after(_ delay: TimeInterval, _ action: @escaping @MainActor () -> Void) -> any CalendarScheduled {
        let wait = Wait()
        wait.task = Task { @MainActor in
            try? await Task.sleep(for: .seconds(max(0, delay)))
            guard !Task.isCancelled else { return }
            action()
        }
        return wait
    }
}

/// The clipboard: the system's in the app, a recorder in tests.
@MainActor
protocol CalendarCopying {
    func copy(_ string: String)
}

@MainActor
struct SystemPasteboard: CalendarCopying {
    func copy(_ string: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(string, forType: .string)
    }
}

/// One entry of a row's right-click menu.
enum AgendaMenuAction: Equatable {
    case open(CalendarApp)
    /// Mark as Done (true) or Not Done (false): the checkbox's toggle.
    case setDone(Bool)
    case copyTitle
    case copyLink(URL)
    /// Run the task on Overhead's Timer for its duration.
    case startTimer
    /// The New sheet filled with the item (Save instead of Add).
    case edit
    /// Hide the row with a 5 s undo line; the real delete runs when the line goes.
    case delete
}

struct AgendaMenuEntry: Equatable {
    var action: AgendaMenuAction
    var title: String
    var enabled: Bool
}

/// What a row's menu is about: an agenda, No date or widget row.
struct AgendaMenuSubject: Equatable {
    var kind: AgendaRow.Kind
    /// The task id, or the event's occurrence id.
    var sourceID: String
    var title: String
    var done: Bool
    var canTick: Bool
    /// The event's meeting link, else its URL.
    var link: URL?
    /// A Home widget row: Edit switches to the Calendar tab first.
    var inWidget = false

    init(_ item: AgendaItem, inWidget: Bool = false) {
        self.inWidget = inWidget
        kind = item.kind
        sourceID = item.sourceID
        title = item.title
        done = item.done
        canTick = item.canTick
        link = item.link
    }

    init(_ event: WidgetEvent) {
        kind = .event
        sourceID = event.id
        title = event.title
        done = false
        canTick = false
        link = event.link
        inWidget = true
    }
}

/// The line at the bottom of the agenda (tab, expanded list, widget): a delete that can still
/// be undone, or why something failed.
enum AgendaLine: Hashable {
    case deleted(title: String)
    case failed(String)
}

/// A delete waiting out its undo line, or being written: its rows stay hidden meanwhile.
private struct DeleteTarget: Equatable {
    enum Item: Equatable {
        case event(OccurrenceKey, EditSpan)
        case task(String)
    }

    var item: Item
    var title: String

    /// This occurrence; with All Future Events also the series' later ones.
    func hidesEvent(_ event: CalendarEvent) -> Bool {
        guard case .event(let key, let span) = item else { return false }
        if span == .futureEvents { return event.key.eventID == key.eventID && event.key.occurrence >= key.occurrence }
        return event.key == key
    }

    func hidesTask(_ id: String) -> Bool { item == .task(id) }
}

/// What the tab says about one entity's access instead of its rows.
enum AccessNotice: Equatable {
    /// Not decided yet, or events only write-only: a "Connect" button asks.
    case connect
    /// Denied: "Open Privacy Settings".
    case openSettings
    /// Restricted by a profile or Screen Time: nothing the user can do here.
    case restricted
}

/// Snapshots onto the rules' inputs.
enum CalendarMapping {
    /// One string per occurrence: the event plus its occurrence date.
    static func id(of key: OccurrenceKey) -> String {
        "\(key.eventID)|\(key.occurrence.timeIntervalSinceReferenceDate)"
    }

    static func input(_ event: CalendarEvent) -> AgendaInputEvent {
        AgendaInputEvent(id: id(of: event.key), title: event.title, start: event.start, end: event.end, allDay: event.isAllDay)
    }

    /// `done` is the state the tab shows (a tick in flight, or one kept visible this session).
    static func input(_ task: CalendarTask, done: Bool) -> AgendaInputTask {
        var due = task.due?.components
        if let zone = task.due?.timeZone { due?.timeZone = zone }
        return AgendaInputTask(id: task.id, title: task.title, due: due, done: done)
    }
}

/// The tab header: "SAT 5" left, "DEC 2026" right. English, as all UI strings.
struct CalendarHeader: Equatable {
    var weekday: String
    var day: String
    var month: String
    var year: String

    init(weekday: String, day: String, month: String, year: String) {
        self.weekday = weekday
        self.day = day
        self.month = month
        self.year = year
    }

    init(day date: Date, calendar: Calendar) {
        var english = calendar
        english.locale = Locale(identifier: "en_US_POSIX")
        let comps = calendar.dateComponents([.weekday, .day, .month, .year], from: date)
        weekday = english.shortWeekdaySymbols[(comps.weekday ?? 1) - 1].uppercased()
        day = String(comps.day ?? 1)
        month = english.shortMonthSymbols[(comps.month ?? 1) - 1].uppercased()
        year = String(comps.year ?? 0)
    }
}

/// One agenda row as the views draw it.
struct AgendaItem: Identifiable, Equatable {
    /// What the time column shows, or nil for a row without one (an untimed task due today).
    var timeText: String? {
        if allDay { return "All day" }
        if overdue && !timed { return "Overdue" }
        return time?.formatted(date: .omitted, time: .shortened)
    }

    var id: String
    var kind: AgendaRow.Kind
    /// The task id, or the event's occurrence id (`CalendarMapping.id(of:)`).
    var sourceID: String
    var title: String
    var time: Date?
    var timed: Bool
    var allDay: Bool
    var overdue: Bool
    var color: CalendarColor
    var done: Bool
    var canTick: Bool
    var meetingLink: URL?
    /// For Copy Link: the meeting link, else the event's URL.
    var link: URL? = nil
}

/// What the expanded view lists on its right: the chosen day, or the undated reminders.
enum CalendarListMode: Equatable {
    case day, noDate
}

/// One upcoming event on the Home widget.
struct WidgetEvent: Identifiable, Equatable {
    var id: String
    var title: String
    /// "9:00 - 10:00" today, "Mon 9:00 - 10:00" on a later day.
    var timeText: String
    var isToday: Bool
    var color: CalendarColor
    /// For Copy Link: the meeting link, else the event's URL.
    var link: URL? = nil
}

/// The Calendar tab: the chosen day's events and tasks next to the month, from Apple
/// Calendar and Reminders through `CalendarSource`. Each entity is connected on its own.
@MainActor
@Observable
final class CalendarModule: NotchModule, TimerFinishReceiving {
    let id = "calendar"
    static let size = CGSize(width: 580, height: 290)
    /// The expanded view: the panel's largest body.
    static let expandedSize = ShellLook.openMaxSize
    static let widgetWidth: CGFloat = 215
    /// Home widget budget: two events, up to three tasks, then "N more".
    static let widgetEventBudget = 2
    static let widgetTaskBudget = 3
    /// Days ahead the widget looks for its next events, past the end of the month.
    static let lookAheadDays = 8

    enum Keys {
        /// Legacy Bool, default true: meeting reminder peeks on or off. Migrated into the two
        /// meeting notices, which are now its only switch.
        static let meetingReminders = "module.calendar.meetingReminders"
        /// [occurrence|moment|start: moment time] of reminder peeks already shown, pruned daily.
        static let remindedToday = "module.calendar.remindedToday"
        /// [reminder id: minutes]: a task's Timer duration (Reminders has no such field).
        static let durations = "module.calendar.durations"
    }

    /// The duration menu's choices, in minutes, and the one a task has until set.
    static let durationChoices = [5, 10, 15, 25, 45, 60]
    static let defaultDuration = 25
    /// How long a row says "Timer busy" after the Timer refused it.
    static let busyNoticeLife: TimeInterval = 2

    /// How long the "Deleted - Undo" line (and an error line) stays; the delete runs after it.
    static let undoLife: TimeInterval = 5

    /// How long a reminder peek's target waits for the tab to open on it.
    static let focusLife: TimeInterval = 15 * 60

    /// nil until the first check.
    private(set) var access: CalendarAccessState?
    /// The row drawn highlighted (an event's occurrence id or a task id): what a reminder or
    /// timer peek opened the tab on. Cleared when the tab is left.
    private(set) var highlightedID: String?
    /// The task whose row says "Timer busy" for a moment.
    private(set) var timerBusyID: String?
    /// Task durations by reminder id; read once, written on each change.
    private var durations: [String: Int]
    private(set) var isLoaded = false
    /// One line when a read failed; Retry clears it.
    private(set) var failure: String?
    private(set) var writeInFlight = false
    private(set) var now: Date
    private(set) var isExpanded = false
    private(set) var listMode: CalendarListMode = .day
    /// Undated open reminders; nil until fetched or after a store change (cache dropped).
    private var undated: [CalendarTask]?
    /// One line when the No date read failed; showing the list again retries.
    private(set) var undatedFailed = false
    private var chosenDay: Date?
    private var events: [CalendarEvent] = []
    private var tasks: [CalendarTask] = []
    private var writableLists: Set<String> = []
    private var writableCalendars: Set<String> = []
    /// Ticks shown before the write lands; removed on success or failure.
    private var pendingDone: [String: Bool] = [:]
    /// Tasks ticked this session stay on the agenda, ticked, until the tab is left.
    private var keptVisible: Set<String> = []

    @ObservationIgnored private let source: any CalendarSource
    @ObservationIgnored private let opener: any CalendarOpening
    @ObservationIgnored private let pasteboard: any CalendarCopying
    @ObservationIgnored private let wallClock: () -> Date
    @ObservationIgnored private let calendar: Calendar
    @ObservationIgnored private let notifications: NotificationCenter
    @ObservationIgnored private var context: ModuleContext?
    @ObservationIgnored private var visibility: ModuleVisibility = .hidden
    @ObservationIgnored private let latest = LatestRequest()
    @ObservationIgnored private var coalescer: RefreshCoalescer?
    @ObservationIgnored private var refreshLoop: Task<Void, Never>?
    @ObservationIgnored private var watcher: Task<Void, Never>?
    @ObservationIgnored private var activeObserver: NSObjectProtocol?
    /// The New sheet's draft: kept when the sheet closes involuntarily, dropped on Add or Cancel.
    var newItemDraft: NewItemDraft?
    /// The New sheet is shown (a keyboard session is active for it).
    private(set) var isComposing = false
    /// Writable calendars and lists for the sheet; nil while being read.
    private(set) var newItemDestinations: NewItemDestinations?
    /// One line under the form when the last save failed.
    private(set) var newItemError: String?
    @ObservationIgnored private var keyboardSession: KeyboardSession?
    @ObservationIgnored private var destinationLoad: Task<Void, Never>?
    /// Bumped per destinations read; a read applies its result only while it is still the latest.
    @ObservationIgnored private var destinationGeneration = 0
    /// Bumped when the No date cache is dropped, so a late result of an older read is ignored.
    @ObservationIgnored private var undatedGeneration = 0
    @ObservationIgnored private var undatedLoad: Task<Void, Never>?
    /// The edit sheet's one-item snapshot read.
    @ObservationIgnored private var editLoad: Task<Void, Never>?
    /// A repeating event's Save waits for "This Event" / "All Future Events".
    private(set) var saveSpanAsked = false
    /// The row (its source id) asking "This Event" / "All Future Events" before a delete.
    private(set) var deleteSpanAskedID: String?
    /// The delete the undo line is for: its rows are hidden, nothing is written yet.
    private var pendingDelete: DeleteTarget?
    /// Deletes being written: their rows stay hidden until the write lands or fails.
    private var committingDeletes: [DeleteTarget] = []
    /// One line after a failure, for `undoLife`.
    private var lineFailure: String?
    @ObservationIgnored private var undoExpiry: (any CalendarScheduled)?
    @ObservationIgnored private var failureExpiry: (any CalendarScheduled)?
    @ObservationIgnored private var deleteWrites: [Task<Void, Never>] = []
    /// The reminder horizon's last read, re-planned without hidden deletes.
    @ObservationIgnored private var reminderHorizon: [CalendarEvent] = []

    // Meeting reminders: their own horizon fetch, independent of the visible month.
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let scheduler: any CalendarScheduling
    @ObservationIgnored private let workspaceNotifications: NotificationCenter
    @ObservationIgnored private var reminders: MeetingReminders
    @ObservationIgnored private var reminderWake: (any CalendarScheduled)?
    @ObservationIgnored private var reminderLoad: Task<Void, Never>?
    @ObservationIgnored private var reminderGeneration = 0
    @ObservationIgnored private var systemObservers: [(NotificationCenter, NSObjectProtocol)] = []
    /// Where the next showing of the tab goes (a peek's target), and when it was set.
    @ObservationIgnored private var pendingFocus: (target: CalendarFocus, since: Date)?
    @ObservationIgnored private var busyNoticeEnd: (any CalendarScheduled)?
    @ObservationIgnored private var settingsObservation: SettingsObservation?
    /// Reminders were switched on while running: the next evaluation records what is due
    /// without peeking.
    @ObservationIgnored private var remindersBaseline = false
    @ObservationIgnored private var remindersWereOn = false

    static let meetingSoonNotice = Notice(id: "calendar.meetingSoon", title: "Peek before a meeting",
                                          defaultOn: true, kind: .peek)
    static let meetingNowNotice = Notice(id: "calendar.meetingNow", title: "Peek when a meeting starts",
                                         defaultOn: true, kind: .peek)
    var notices: [Notice] { [Self.meetingSoonNotice, Self.meetingNowNotice] }

    /// Minutes before a meeting its first peek comes; in Settings.
    static let reminderMinutesKey = "calendar.reminderMinutes"
    static let reminderChoices = [5, 10, 15]
    var reminderMinutes: Int {
        get { context?.settings.int(Self.reminderMinutesKey) ?? Int(MeetingReminders.defaultLead / 60) }
        set { context?.settings.set(Self.reminderMinutesKey, .int(newValue)) }
    }

    var settingsContent: AnyView? { AnyView(CalendarSettingsView(module: self)) }

    convenience init() {
        self.init(source: EventKitCalendarSource())
    }

    /// `wallClock` is the date clock: the shell's `ModuleContext.now()` is uptime and cannot
    /// say which day it is.
    init(source: any CalendarSource, opener: any CalendarOpening = SystemCalendarOpener(),
         wallClock: @escaping () -> Date = Date.init, calendar: Calendar = .autoupdatingCurrent,
         notifications: NotificationCenter = .default, pasteboard: any CalendarCopying = SystemPasteboard(),
         defaults: UserDefaults = .standard, scheduler: any CalendarScheduling = SystemCalendarScheduler(),
         workspaceNotifications: NotificationCenter = NSWorkspace.shared.notificationCenter) {
        self.source = source
        self.defaults = defaults
        self.scheduler = scheduler
        self.workspaceNotifications = workspaceNotifications
        durations = (defaults.dictionary(forKey: Keys.durations) as? [String: Int]) ?? [:]
        let saved = (defaults.dictionary(forKey: Keys.remindedToday) as? [String: Double]) ?? [:]
        reminders = MeetingReminders(fired: saved.mapValues { Date(timeIntervalSince1970: $0) })
        self.opener = opener
        self.pasteboard = pasteboard
        self.wallClock = wallClock
        self.calendar = calendar
        self.notifications = notifications
        now = wallClock()
    }

    var section: ModuleSection? {
        ModuleSection(id: .calendar, title: "Calendar", symbol: "calendar",
                      size: isExpanded ? Self.expandedSize : Self.size) { [unowned self] in
            AnyView(CalendarSectionView(module: self))
        }
    }

    var widgets: [ModuleWidget] {
        [ModuleWidget(id: id, title: "Calendar", width: Self.widgetWidth) { [unowned self] in
            AnyView(CalendarWidgetView(module: self))
        }]
    }

    func attach(_ context: ModuleContext) {
        self.context = context
        coalescer = RefreshCoalescer { [weak self] in await self?.load() }
        // One consumer for the whole life of the module: an AsyncStream ends when its consuming
        // task is cancelled, so the watch is not stopped when hidden; it ignores changes then.
        let changes = source.changes
        watcher = Task { [weak self] in
            for await _ in changes {
                guard let self else { return }
                self.dropUndated()
                self.invalidateIfVisible()
                self.loadUndatedIfShown()
                self.refreshReminders()
            }
        }
        // Access is changed in System Settings; it is read again when Overhead is next active.
        activeObserver = notifications.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.invalidateIfVisible()
                self?.refreshReminders()
            }
        }
        // The reminder horizon is read again whenever wall time may have moved under it.
        let wallTimeChanges: [(NotificationCenter, Notification.Name)] = [
            (notifications, .NSSystemClockDidChange), (notifications, .NSSystemTimeZoneDidChange),
            (notifications, .NSCalendarDayChanged), (workspaceNotifications, NSWorkspace.didWakeNotification),
        ]
        systemObservers = wallTimeChanges.map { center, name in
            (center, center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshReminders() }
            })
        }
        context.settings.migrateBoolToNotices(legacyKey: Keys.meetingReminders,
                                              notices: [Self.meetingSoonNotice.id, Self.meetingNowNotice.id])
        reminders.lead = TimeInterval(reminderMinutes * 60)
        remindersWereOn = remindersOn
        settingsObservation = context.settings.observe { [weak self] _ in self?.settingsChanged() }
        refreshReminders()
    }

    /// The meeting notices or the lead changed: reminders switched on at runtime take a silent
    /// baseline; off, the horizon is dropped and queued peeks are withdrawn.
    private func settingsChanged() {
        let lead = TimeInterval(reminderMinutes * 60)
        let on = remindersOn
        guard on != remindersWereOn || lead != reminders.lead else { return }
        if on, !remindersWereOn { remindersBaseline = true }
        remindersWereOn = on
        reminders.lead = lead
        refreshReminders()
    }

    func visibilityChanged(_ visibility: ModuleVisibility) {
        let wasShown = self.visibility != .hidden
        self.visibility = visibility
        if visibility == .hidden {
            // The undo line goes with the panel or the tab: the delete runs now, never lost.
            commitPendingDelete()
            deleteSpanAskedID = nil
            latest.invalidate()
            highlightedID = nil
            keptVisible = []
            chosenDay = nil
            listMode = .day
            if isExpanded {
                isExpanded = false
                context?.changed()
            }
        } else if !wasShown {
            refresh()
            expireFailureIfShown()
        }
        loadUndatedIfShown()
    }

    /// Waits for the refresh in flight, if any (tests, render).
    func settle() async {
        while let load = editLoad {
            await load.value
            if editLoad == nil || editLoad == load { break }
        }
        while !deleteWrites.isEmpty {
            let write = deleteWrites.removeFirst()
            await write.value
        }
        while let loop = refreshLoop {
            await loop.value
            if coalescer?.isIdle ?? true { break }
        }
        while let load = undatedLoad {
            await load.value
            if undatedLoad == nil || undatedLoad == load { break }
        }
        while let load = destinationLoad {
            await load.value
            if destinationLoad == nil || destinationLoad == load { break }
        }
        while let load = reminderLoad {
            await load.value
            if reminderLoad == nil || reminderLoad == load { break }
        }
        // A reminder read may have asked for the tab's own reload (a focus to apply).
        while let loop = refreshLoop {
            await loop.value
            if coalescer?.isIdle ?? true { break }
        }
    }

    private func invalidateIfVisible() {
        guard visibility != .hidden else { return }
        refresh()
    }

    private func refresh() {
        if let loop = coalescer?.invalidate() { refreshLoop = loop }
    }

    func retry() {
        failure = nil
        refresh()
    }

    // MARK: Loading

    private struct Snapshot {
        var access: CalendarAccessState
        var events: [CalendarEvent] = []
        var tasks: [CalendarTask] = []
        var writableLists: Set<String> = []
        var writableCalendars: Set<String> = []
        var failure: String?
    }

    private func monthRange(of date: Date) -> (start: Date, end: Date) {
        let start = calendar.date(from: calendar.dateComponents([.year, .month], from: date)) ?? calendar.startOfDay(for: date)
        let monthEnd = calendar.date(byAdding: .month, value: 1, to: start) ?? start.addingTimeInterval(31 * 86_400)
        // The widget's next events may lie in the first days of the next month.
        let ahead = calendar.date(byAdding: .day, value: Self.lookAheadDays, to: calendar.startOfDay(for: date)) ?? monthEnd
        return (start, max(monthEnd, ahead))
    }

    private func load() async {
        let moment = wallClock()
        let (start, end) = monthRange(of: moment)
        let source = source
        guard let snapshot = await latest.run({ await Self.fetch(source, from: start, to: end, now: moment) }) else { return }
        now = moment
        access = snapshot.access
        events = snapshot.events
        tasks = snapshot.tasks
        writableLists = snapshot.writableLists
        writableCalendars = snapshot.writableCalendars
        failure = snapshot.failure
        isLoaded = true
        if let chosen = chosenDay, !(chosen >= start && chosen < end) { chosenDay = nil }
        if !snapshot.access.reminders.canRead { dropUndated() }
        loadUndatedIfShown()
        applyFocus()
    }

    // MARK: No date (expanded view only)

    /// Whether the No date list is on screen now: only then is it read.
    private var isNoDateShown: Bool {
        visibility == .full && isExpanded && listMode == .noDate && access?.reminders.canRead == true
    }

    private func dropUndated() {
        undatedGeneration += 1
        undated = nil
        undatedLoad = nil
    }

    private func loadUndatedIfShown() {
        guard isNoDateShown, undated == nil, undatedLoad == nil else { return }
        undatedGeneration += 1
        let generation = undatedGeneration
        let source = source
        undatedFailed = false
        undatedLoad = Task { [weak self] in
            let result: [CalendarTask]?
            do { result = try await source.undatedReminders() } catch CalendarSourceError.noAccess {
                result = []
            } catch { result = nil }
            guard let self, self.undatedGeneration == generation else { return }
            self.undatedLoad = nil
            if let result { self.undated = result } else { self.undatedFailed = true }
        }
    }

    /// The No date list: open undated reminders by title; one ticked this session stays, ticked.
    /// nil while it has not been read.
    var undatedItems: [AgendaItem]? {
        guard let undated else { return nil }
        return undated
            .filter { (!shownDone($0) || keptVisible.contains($0.id)) && !isHidden(taskID: $0.id) }
            .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
            .map { task in
                AgendaItem(id: "task:\(task.id)", kind: .task, sourceID: task.id, title: task.title, time: nil,
                           timed: false, allDay: false, overdue: false, color: task.color, done: shownDone(task),
                           canTick: writableLists.contains(task.listID), meetingLink: nil)
            }
    }

    /// Grows the section to the panel's largest body, or back.
    func setExpanded(_ expanded: Bool) {
        guard expanded != isExpanded else { return }
        isExpanded = expanded
        context?.changed()
        loadUndatedIfShown()
    }

    /// The Day / No date switch.
    func showList(_ mode: CalendarListMode) {
        listMode = mode
        if mode == .noDate && undatedFailed { undatedFailed = false }
        loadUndatedIfShown()
    }

    /// The Today button: back to today in the month and the list.
    func goToToday() {
        chosenDay = nil
        listMode = .day
    }

    /// The expanded view's list title: "Today" or the chosen day ("Monday, December 7").
    var dayTitle: String {
        if isSelectedToday { return "Today" }
        var english = calendar
        english.locale = Locale(identifier: "en_US_POSIX")
        let comps = calendar.dateComponents([.weekday, .day, .month], from: selectedDay)
        let weekday = english.weekdaySymbols[(comps.weekday ?? 1) - 1]
        let month = english.monthSymbols[(comps.month ?? 1) - 1]
        return "\(weekday), \(month) \(comps.day ?? 1)"
    }

    // MARK: Home widget

    /// The next timed events that have not ended (one under way counts), in start order; at
    /// most two. All-day events stay on the tab: they would use up the budget all day.
    var widgetEvents: [WidgetEvent] {
        guard access?.events.canRead == true else { return [] }
        var english = calendar
        english.locale = Locale(identifier: "en_US_POSIX")
        let upcoming = visibleEvents
            .filter { !$0.isAllDay && ($0.end > now || ($0.start == $0.end && $0.start >= now)) }
            .sorted { ($0.start, $0.title) < ($1.start, $1.title) }
        return upcoming.prefix(Self.widgetEventBudget).map { event in
            let isToday = event.start < now || calendar.isDate(event.start, inSameDayAs: now)
            let range = "\(event.start.formatted(date: .omitted, time: .shortened)) – \(event.end.formatted(date: .omitted, time: .shortened))"
            let weekday = english.shortWeekdaySymbols[calendar.component(.weekday, from: event.start) - 1]
            return WidgetEvent(id: CalendarMapping.id(of: event.key), title: event.title,
                               timeText: isToday ? range : "\(weekday) \(range)", isToday: isToday, color: event.color,
                               link: link(event))
        }
    }

    private var todayTasks: [AgendaItem] { items(for: today).filter { $0.kind == .task } }

    /// Today's open tasks (overdue carried over first), at most three.
    var widgetTasks: [AgendaItem] { Array(todayTasks.prefix(Self.widgetTaskBudget)) }

    /// Today's tasks past the widget's budget: "N more".
    var widgetMoreTasks: Int { max(0, todayTasks.count - Self.widgetTaskBudget) }

    /// From the widget: switch to the Calendar tab (its Connect buttons ask; Home never does).
    func openTab() { context?.showSection(.calendar) }

    /// Reads only what each entity's access allows; a revoked entity comes back empty, which
    /// clears its rows. A noAccess error (access lost mid-read) counts as revoked.
    private static func fetch(_ source: any CalendarSource, from start: Date, to end: Date, now: Date) async -> Snapshot {
        var snapshot = Snapshot(access: await source.authorization())
        if snapshot.access.events.canRead {
            do {
                snapshot.events = try await source.events(from: start, to: end)
                snapshot.writableCalendars = Set(await source.calendars().filter(\.isWritable).map(\.id))
            } catch CalendarSourceError.noAccess {
                snapshot.access.events = await source.authorization().events
            } catch { snapshot.failure = "Could not read Calendar" }
        }
        if snapshot.access.reminders.canRead {
            do {
                let dated = try await source.reminders(dueFrom: start, to: end)
                let overdue = try await source.incompleteReminders(dueBefore: now)
                var seen = Set<String>()
                snapshot.tasks = (dated + overdue).filter { seen.insert($0.id).inserted }
                snapshot.writableLists = Set(await source.lists().filter(\.isWritable).map(\.id))
            } catch CalendarSourceError.noAccess {
                snapshot.access.reminders = await source.authorization().reminders
            } catch { snapshot.failure = snapshot.failure ?? "Could not read Reminders" }
        }
        return snapshot
    }

    // MARK: What the views read

    func notice(_ entity: CalendarEntity) -> AccessNotice? {
        guard let access else { return nil }
        switch access[entity] {
        case .full: return nil
        case .notDetermined, .writeOnly: return .connect
        case .denied: return .openSettings
        case .restricted: return .restricted
        }
    }

    var today: Date { calendar.startOfDay(for: now) }
    var selectedDay: Date { chosenDay ?? today }
    var isSelectedToday: Bool { calendar.isDate(selectedDay, inSameDayAs: now) }
    func isSelected(_ day: Date) -> Bool { calendar.isDate(day, inSameDayAs: selectedDay) }

    var header: CalendarHeader { CalendarHeader(day: selectedDay, calendar: calendar) }

    /// A day of the shown month; today clears the choice.
    func select(_ day: Date) {
        chosenDay = calendar.isDate(day, inSameDayAs: now) ? nil : calendar.startOfDay(for: day)
    }

    private func shownDone(_ task: CalendarTask) -> Bool { pendingDone[task.id] ?? task.isDone }

    private var hiddenDeletes: [DeleteTarget] { (pendingDelete.map { [$0] } ?? []) + committingDeletes }
    private func isHidden(_ event: CalendarEvent) -> Bool { hiddenDeletes.contains { $0.hidesEvent(event) } }
    private func isHidden(taskID: String) -> Bool { hiddenDeletes.contains { $0.hidesTask(taskID) } }
    /// Events and tasks less those a delete has hidden.
    private var visibleEvents: [CalendarEvent] { events.filter { !isHidden($0) } }
    private var visibleTasks: [CalendarTask] { tasks.filter { !isHidden(taskID: $0.id) } }

    private var eventInputs: [AgendaInputEvent] { visibleEvents.map(CalendarMapping.input) }

    /// Tasks as the rules see them: a ticked task kept this session counts as open so it stays.
    private var taskInputs: [AgendaInputTask] {
        visibleTasks.map { CalendarMapping.input($0, done: shownDone($0) && !keptVisible.contains($0.id)) }
    }

    var agenda: [AgendaItem] { items(for: selectedDay) }

    private func items(for day: Date) -> [AgendaItem] {
        let eventsByID = Dictionary(events.map { (CalendarMapping.id(of: $0.key), $0) }, uniquingKeysWith: { a, _ in a })
        let tasksByID = Dictionary(tasks.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let rows = AgendaBuilder.rows(for: day, events: eventInputs, tasks: taskInputs, calendar: calendar, now: now)
        return rows.compactMap { row in
            switch row.kind {
            case .event:
                guard let event = eventsByID[row.id] else { return nil }
                return AgendaItem(id: row.key, kind: .event, sourceID: row.id, title: row.title, time: row.time,
                                  timed: row.timed, allDay: event.isAllDay, overdue: false, color: event.color, done: false,
                                  canTick: false, meetingLink: meeting(event), link: link(event))
            case .task:
                guard let task = tasksByID[row.id] else { return nil }
                return AgendaItem(id: row.key, kind: .task, sourceID: row.id, title: row.title, time: row.time,
                                  timed: row.timed, allDay: false, overdue: row.overdue, color: task.color,
                                  done: shownDone(task), canTick: writableLists.contains(task.listID), meetingLink: nil)
            }
        }
    }

    private func meeting(_ event: CalendarEvent) -> URL? {
        MeetingLink.find(url: event.url, location: event.location, notes: event.notes)
    }

    private func link(_ event: CalendarEvent) -> URL? { meeting(event) ?? event.url }

    var month: MonthGrid {
        MonthGrid(month: now, calendar: calendar, now: now, events: eventInputs,
                  tasks: visibleTasks.map { CalendarMapping.input($0, done: shownDone($0)) })
    }

    // MARK: Actions

    /// Asks macOS for one entity's access (from its Connect button only), then reloads.
    @discardableResult
    func connect(_ entity: CalendarEntity) -> Task<Void, Never> {
        let source = source
        return Task { [weak self] in
            _ = await source.requestAccess(entity)
            self?.refresh()
            self?.refreshReminders()
        }
    }

    /// Ticks or unticks a task. One write at a time: returns nil (refused) while another is in
    /// flight, or when the task's list is read-only. A failed write reverts the checkbox.
    @discardableResult
    func toggle(_ taskID: String) -> Task<Void, Never>? {
        guard !writeInFlight,
              let task = tasks.first(where: { $0.id == taskID }) ?? undated?.first(where: { $0.id == taskID }),
              writableLists.contains(task.listID) else { return nil }
        let done = !shownDone(task)
        writeInFlight = true
        pendingDone[taskID] = done
        let wasKept = !keptVisible.insert(taskID).inserted
        let source = source
        return Task { [weak self] in
            do {
                try await source.setCompleted(taskID, done)
                guard let self else { return }
                if let i = self.tasks.firstIndex(where: { $0.id == taskID }) { self.tasks[i].isDone = done }
                if let i = self.undated?.firstIndex(where: { $0.id == taskID }) { self.undated?[i].isDone = done }
            } catch {
                self?.showFailure("Could not update “\(task.title)”")
                // A failed write leaves the row as it was: kept only if an earlier tick kept it.
                if !wasKept { self?.keptVisible.remove(taskID) }
            }
            self?.pendingDone[taskID] = nil
            self?.writeInFlight = false
        }
    }

    func open(_ item: AgendaItem) {
        opener.openApp(item.kind == .event ? .calendar : .reminders)
    }

    /// Only a link `MeetingLink` accepts (https, known host) is ever opened.
    func join(_ item: AgendaItem) {
        guard let link = item.meetingLink, MeetingLink.isMeeting(link) else { return }
        opener.open(link)
    }

    static func privacyURL(_ entity: CalendarEntity) -> URL {
        let pane = entity == .events ? "Privacy_Calendars" : "Privacy_Reminders"
        return URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?\(pane)")!
    }

    /// The header's arrow: Apple Calendar itself.
    func openCalendarApp() { opener.openApp(.calendar) }

    /// False when no row of the chosen day shows a time, so titles start at the left edge.
    var agendaShowsTimes: Bool { agenda.contains { $0.timeText != nil } }

    func openPrivacySettings(_ entity: CalendarEntity) { opener.open(Self.privacyURL(entity)) }

    // MARK: Row menu

    /// The right-click menu: open the app, Mark as Done / Not Done for tasks (disabled when the
    /// list is read-only or another write is in flight), Copy Title, Copy Link when there is one.
    func menuEntries(for subject: AgendaMenuSubject) -> [AgendaMenuEntry] {
        var entries: [AgendaMenuEntry] = []
        switch subject.kind {
        case .event:
            entries.append(AgendaMenuEntry(action: .open(.calendar), title: "Open in Calendar", enabled: true))
        case .task:
            entries.append(AgendaMenuEntry(action: .open(.reminders), title: "Open in Reminders", enabled: true))
            entries.append(AgendaMenuEntry(action: .setDone(!subject.done),
                                           title: subject.done ? "Mark as Not Done" : "Mark as Done",
                                           enabled: subject.canTick && !writeInFlight))
            entries.append(AgendaMenuEntry(action: .startTimer,
                                           title: "Start Timer (\(duration(for: subject.sourceID)) min)",
                                           enabled: !subject.done))
        }
        entries.append(AgendaMenuEntry(action: .copyTitle, title: "Copy Title", enabled: true))
        if let link = subject.link {
            entries.append(AgendaMenuEntry(action: .copyLink(link), title: "Copy Link", enabled: true))
        }
        let editable = canEdit(subject)
        entries.append(AgendaMenuEntry(action: .edit, title: "Edit…", enabled: editable))
        entries.append(AgendaMenuEntry(action: .delete, title: "Delete", enabled: editable))
        return entries
    }

    private func event(for subject: AgendaMenuSubject) -> CalendarEvent? {
        guard subject.kind == .event else { return nil }
        return events.first { CalendarMapping.id(of: $0.key) == subject.sourceID }
    }

    private func task(for subject: AgendaMenuSubject) -> CalendarTask? {
        guard subject.kind == .task else { return nil }
        return tasks.first { $0.id == subject.sourceID } ?? undated?.first { $0.id == subject.sourceID }
    }

    /// Edit and Delete need the item in a writable calendar or list.
    private func canEdit(_ subject: AgendaMenuSubject) -> Bool {
        switch subject.kind {
        case .event: event(for: subject).map { writableCalendars.contains($0.calendarID) } ?? false
        case .task: task(for: subject).map { writableLists.contains($0.listID) } ?? false
        }
    }

    /// Runs a menu entry. Mark as Done goes through `toggle` (one write, revert on failure) and
    /// returns its write; the rest act at once.
    @discardableResult
    func perform(_ action: AgendaMenuAction, on subject: AgendaMenuSubject) -> Task<Void, Never>? {
        switch action {
        case .open(let app):
            opener.openApp(app)
        case .setDone(let done):
            guard subject.kind == .task, subject.canTick, done != subject.done else { return nil }
            return toggle(subject.sourceID)
        case .copyTitle:
            pasteboard.copy(subject.title)
        case .copyLink(let url):
            pasteboard.copy(url.absoluteString)
        case .startTimer:
            guard subject.kind == .task else { return nil }
            startTimer(taskID: subject.sourceID, title: subject.title)
        case .edit:
            beginEdit(subject)
        case .delete:
            return delete(subject)
        }
        return nil
    }

    // MARK: New sheet (quick add)

    /// The + button, the empty state's New, the widget's Add a task: takes the keyboard and
    /// shows the sheet, restoring a draft kept from an involuntary close. False (nothing shown)
    /// when the shell refuses the keyboard. `kind` switches the draft's kind; nil keeps it.
    @discardableResult
    func beginNewItem(_ kind: NewItemKind? = nil) -> Bool {
        if isComposing {
            if let kind, !isEditing { newItemDraft?.kind = kind }
            return true
        }
        guard let session = context?.beginKeyboardSession(onEnd: { [weak self] in self?.newItemEnded($0) }) else {
            return false
        }
        keyboardSession = session
        // An edit kept from an involuntary close belongs to Edit on its item, not to +.
        if isEditing {
            newItemDraft = nil
            newItemError = nil
        }
        if newItemDraft == nil {
            newItemDraft = NewItemDraft(kind: kind ?? .event, now: wallClock(), day: chosenDay, calendar: calendar)
        } else if let kind {
            newItemDraft?.kind = kind
        }
        isComposing = true
        loadDestinations()
        return true
    }

    /// The widget's "+ Add a task": the Calendar tab first, then the sheet in Task mode.
    func addTaskFromWidget() {
        context?.showSection(.calendar)
        beginNewItem(.task)
    }

    private func loadDestinations() {
        let source = source
        destinationLoad?.cancel()
        destinationGeneration += 1
        let generation = destinationGeneration
        let load = Task { [weak self] in
            let access = await source.authorization()
            let calendars = await source.calendars().filter(\.isWritable)
            let lists = await source.lists().filter(\.isWritable)
            let defaultCalendar = await source.defaultCalendar()
            let defaultList = await source.defaultList()
            guard let self, generation == self.destinationGeneration, !Task.isCancelled else { return }
            let destinations = NewItemDestinations(eventAccess: access.events, reminderAccess: access.reminders,
                                                   calendars: calendars, lists: lists,
                                                   defaultCalendarID: defaultCalendar?.id, defaultListID: defaultList?.id)
            self.newItemDestinations = destinations
            self.newItemDraft?.adopt(destinations)
        }
        destinationLoad = load
        Task { [weak self] in
            await load.value
            if self?.destinationLoad == load { self?.destinationLoad = nil }
        }
    }

    /// Why Add is disabled; nil when it may save. Disabled while destinations are read.
    var newItemBlocker: NewItemBlocker? {
        guard let draft = newItemDraft, let destinations = newItemDestinations else { return .emptyTitle }
        return draft.blocker(destinations)
    }

    var canAddNewItem: Bool { isComposing && !writeInFlight && newItemDestinations != nil && newItemBlocker == nil }

    var selectedNewItemChip: DayChip? { newItemDraft?.selectedChip(now: wallClock(), calendar: calendar) }

    func chooseDay(_ chip: DayChip) { newItemDraft?.apply(chip, now: wallClock(), calendar: calendar) }

    /// Add or Save. One write at a time: nil (refused) while one is in flight or the button is
    /// disabled. A repeating event's Save first asks for the span (`saveSpanAsked`, then
    /// `saveEdit(span:)`). Success drops the draft, ends the session and refreshes; a failure
    /// keeps the sheet and the draft and shows why.
    @discardableResult
    func addNewItem() -> Task<Void, Never>? {
        guard canAddNewItem, let draft = newItemDraft else { return nil }
        if case .event(_, isRecurring: true) = draft.editing {
            saveSpanAsked = true
            return nil
        }
        return save(draft, span: .thisEvent)
    }

    /// The span question's "This Event" / "All Future Events".
    @discardableResult
    func saveEdit(span: EditSpan) -> Task<Void, Never>? {
        guard saveSpanAsked, canAddNewItem, let draft = newItemDraft else { return nil }
        saveSpanAsked = false
        return save(draft, span: span)
    }

    /// The span question's Cancel (and Esc while it is asked): back to the sheet, nothing sent.
    func cancelSpanChoice() { saveSpanAsked = false }

    private func save(_ draft: NewItemDraft, span: EditSpan) -> Task<Void, Never> {
        writeInFlight = true
        newItemError = nil
        let source = source
        let kind = draft.kind
        let editing = draft.editing
        let event = draft.newEvent()
        let reminder = draft.newReminder(calendar: calendar)
        return Task { [weak self] in
            let failure: Error?
            do {
                switch (editing, kind) {
                // After All Future Events EventKit may split the series: the refresh re-reads
                // it, nothing relies on the old key.
                case (.event(let key, _)?, _): try await source.updateEvent(key, event, span: span)
                case (.task(let id)?, _): try await source.updateReminder(id, reminder)
                case (nil, .event): _ = try await source.addEvent(event)
                case (nil, .task): _ = try await source.addReminder(reminder)
                }
                failure = nil
            } catch { failure = error }
            guard let self else { return }
            self.writeInFlight = false
            if let failure {
                self.newItemError = Self.saveMessage(failure, kind: kind)
            } else {
                // Saved: a later + starts fresh even if the sheet already closed on its own.
                self.newItemDraft = nil
                self.keyboardSession?.end()
                self.invalidateIfVisible()
                if editing != nil { self.refreshReminders() }
            }
        }
    }

    /// Cancel and Esc. While the span is asked, Esc closes the question only.
    func cancelNewItem() {
        if saveSpanAsked {
            saveSpanAsked = false
            return
        }
        if let keyboardSession, keyboardSession.isActive {
            keyboardSession.end()
        } else {
            newItemEnded(.ended)
        }
    }

    private func newItemEnded(_ reason: KeyboardSessionEnd) {
        keyboardSession = nil
        isComposing = false
        saveSpanAsked = false
        editLoad = nil
        if reason == .ended {
            newItemDraft = nil
            newItemError = nil
        }
    }

    private static func saveMessage(_ error: Error, kind: NewItemKind) -> String {
        let app = kind == .event ? "Calendar" : "Reminders"
        switch error as? CalendarSourceError {
        case .noAccess: return "\(app) access is off"
        case .notWritable: return kind == .event ? "This calendar is read-only" : "This list is read-only"
        case .emptyTitle: return "Add a title"
        case .invalidDates: return "The end is before the start"
        case .notFound: return kind == .event ? "This event is no longer there" : "This task is no longer there"
        default: return "Could not save to \(app)"
        }
    }

    // MARK: Edit

    /// The draft edits an existing item (kind fixed, Save instead of Add).
    var isEditing: Bool { newItemDraft?.editing != nil }

    /// Edit in a row menu: takes the keyboard and opens the New sheet filled from a fresh
    /// one-item snapshot (the sheet shows once it is read). A widget row switches to the
    /// Calendar tab first. False when the item is read-only, the sheet is already open or the
    /// shell refuses the keyboard. An edit kept from an involuntary close of the same item is
    /// restored instead of read again.
    @discardableResult
    func beginEdit(_ subject: AgendaMenuSubject) -> Bool {
        guard !isComposing, canEdit(subject) else { return false }
        let target: EditTarget
        if let event = event(for: subject) {
            target = .event(event.key, isRecurring: event.isRecurring)
        } else {
            target = .task(subject.sourceID)
        }
        if subject.inWidget { context?.showSection(.calendar) }
        guard let session = context?.beginKeyboardSession(onEnd: { [weak self] in self?.newItemEnded($0) }) else {
            return false
        }
        keyboardSession = session
        isComposing = true
        saveSpanAsked = false
        loadDestinations()
        if let kept = newItemDraft?.editing, Self.sameItem(kept, target) { return true }
        newItemDraft = nil
        newItemError = nil
        let source = source
        let now = wallClock()
        let calendar = calendar
        let title = subject.title
        editLoad = Task { [weak self] in
            var draft: NewItemDraft?
            switch target {
            case .event(let key, _):
                if let event = try? await source.event(key) { draft = NewItemDraft(editing: event) }
            case .task(let id):
                if let task = try? await source.reminder(id) { draft = NewItemDraft(editing: task, now: now, calendar: calendar) }
            }
            guard let self, self.keyboardSession === session, session.isActive else { return }
            self.editLoad = nil
            if var draft {
                if let destinations = self.newItemDestinations { draft.adopt(destinations) }
                self.newItemDraft = draft
            } else {
                self.showFailure("“\(title)” is no longer there")
                session.end()
            }
        }
        return true
    }

    private static func sameItem(_ a: EditTarget, _ b: EditTarget) -> Bool {
        switch (a, b) {
        case (.event(let x, _), .event(let y, _)): x == y
        case (.task(let x), .task(let y)): x == y
        default: false
        }
    }

    // MARK: Delete

    /// The line at the bottom of the agenda: a failure while it lasts, else the undo line.
    var agendaLine: AgendaLine? {
        if let lineFailure { return .failed(lineFailure) }
        return pendingDelete.map { .deleted(title: $0.title) }
    }

    /// Delete in a row menu. A repeating event asks in its row first (`deleteSpanAskedID`);
    /// anything else hides at once (see `delete(_:span:)`). Returns the write of an earlier
    /// delete this one committed, if any; nil for a read-only item.
    @discardableResult
    func delete(_ subject: AgendaMenuSubject) -> Task<Void, Never>? {
        guard canEdit(subject) else { return nil }
        if event(for: subject)?.isRecurring == true {
            deleteSpanAskedID = subject.sourceID
            return nil
        }
        return delete(subject, span: .thisEvent)
    }

    /// Hides the row (with All Future Events the series' later rows too) and shows the undo line
    /// for `undoLife`; the real delete runs when the line expires or the module is hidden. One
    /// pending delete at a time: an earlier one is committed now (its write is returned).
    @discardableResult
    func delete(_ subject: AgendaMenuSubject, span: EditSpan) -> Task<Void, Never>? {
        guard canEdit(subject) else { return nil }
        deleteSpanAskedID = nil
        let item: DeleteTarget.Item
        if let event = event(for: subject) {
            item = .event(event.key, span)
        } else {
            item = .task(subject.sourceID)
        }
        let earlier = commitPendingDelete()
        pendingDelete = DeleteTarget(item: item, title: subject.title)
        clearFailure()
        undoExpiry = scheduler.after(Self.undoLife) { [weak self] in self?.commitPendingDelete() }
        // A hidden meeting does not peek; its queued "in 10 min" is withdrawn.
        applyReminderEvents(reminderHorizon)
        return earlier
    }

    /// The row question's Cancel.
    func cancelDelete() { deleteSpanAskedID = nil }

    /// Undo: the row comes back; nothing was written.
    func undoDelete() {
        undoExpiry?.cancel()
        undoExpiry = nil
        guard pendingDelete != nil else { return }
        pendingDelete = nil
        applyReminderEvents(reminderHorizon)
    }

    /// Runs the pending delete once. Its rows stay hidden while it is written; an item already
    /// gone counts as deleted; a failure brings the rows back with an error line.
    @discardableResult
    private func commitPendingDelete() -> Task<Void, Never>? {
        undoExpiry?.cancel()
        undoExpiry = nil
        guard let target = pendingDelete else { return nil }
        pendingDelete = nil
        committingDeletes.append(target)
        let source = source
        let write = Task { [weak self] in
            var failed = false
            do {
                switch target.item {
                case .event(let key, let span): try await source.deleteEvent(key, span: span)
                case .task(let id): try await source.deleteReminder(id)
                }
            } catch CalendarSourceError.notFound {
            } catch {
                failed = true
            }
            guard let self else { return }
            if let i = self.committingDeletes.firstIndex(of: target) { self.committingDeletes.remove(at: i) }
            if failed {
                self.showFailure("Could not delete “\(target.title)”")
                self.applyReminderEvents(self.reminderHorizon)
            } else {
                self.events.removeAll(where: target.hidesEvent)
                self.tasks.removeAll { target.hidesTask($0.id) }
                self.undated?.removeAll { target.hidesTask($0.id) }
                self.reminderHorizon.removeAll(where: target.hidesEvent)
                self.invalidateIfVisible()
                self.refreshReminders()
            }
        }
        deleteWrites.append(write)
        return write
    }

    private func showFailure(_ message: String) {
        failureExpiry?.cancel()
        failureExpiry = nil
        lineFailure = message
        expireFailureIfShown()
    }

    /// The error line's time runs only while it can be seen: a delete written as the panel
    /// closed may fail unseen, and says so when the panel opens again.
    private func expireFailureIfShown() {
        guard lineFailure != nil, failureExpiry == nil, visibility != .hidden else { return }
        failureExpiry = scheduler.after(Self.undoLife) { [weak self] in self?.clearFailure() }
    }

    private func clearFailure() {
        failureExpiry?.cancel()
        failureExpiry = nil
        lineFailure = nil
    }

    // MARK: Meeting reminders

    /// Either meeting notice on: the reminder horizon is read. Not in use implies both are off,
    /// so `usageChanged` needs nothing more (the tab loads only while shown).
    private var remindersOn: Bool {
        guard let settings = context?.settings else { return true }
        return settings.isOn(Self.meetingSoonNotice) || settings.isOn(Self.meetingNowNotice)
    }

    /// Reads the reminder horizon (now to a day ahead) on its own, hidden tab or not, then
    /// peeks what is due and schedules the next moment. Off, or without full events access, it
    /// holds no events: nothing peeks and queued peeks are withdrawn.
    private func refreshReminders() {
        reminderGeneration += 1
        let generation = reminderGeneration
        guard remindersOn else {
            reminderLoad = nil
            reminderHorizon = []
            applyReminderEvents([])
            return
        }
        let now = wallClock()
        let source = source
        reminderLoad = Task { [weak self] in
            var events: [CalendarEvent]? = []
            if await source.authorization().events.canRead {
                do {
                    events = try await source.events(from: now - MeetingReminders.lateness,
                                                      to: now + MeetingReminders.horizon)
                } catch CalendarSourceError.noAccess {
                    events = []
                } catch {
                    events = nil
                }
            }
            guard let self, self.reminderGeneration == generation else { return }
            self.reminderLoad = nil
            // A failed read keeps the horizon it had.
            if let events {
                self.reminderHorizon = events
                self.applyReminderEvents(events)
            } else {
                self.evaluateReminders()
            }
        }
    }

    /// Plans the horizon less the meetings a delete has hidden.
    private func applyReminderEvents(_ events: [CalendarEvent]) {
        let meetings = events.filter { !isHidden($0) }.map {
            MeetingEvent(id: CalendarMapping.id(of: $0.key), title: $0.title, start: $0.start, allDay: $0.isAllDay)
        }
        reminders.setEvents(meetings, now: wallClock()).forEach { context?.withdrawPeek($0) }
        evaluateReminders()
    }

    /// Peeks what is due now and schedules a wake at the next moment.
    private func evaluateReminders() {
        reminderWake?.cancel()
        reminderWake = nil
        let now = wallClock()
        let due = reminders.due(at: now)
        due.withdraw.forEach { context?.withdrawPeek($0) }
        // Switched on just now: what is already due counts as shown.
        let silent = remindersBaseline
        remindersBaseline = false
        for peek in due.peeks where !silent {
            let notice = peek.moment == .soon ? Self.meetingSoonNotice : Self.meetingNowNotice
            context?.peek(PeekItem(key: peek.key, text: peek.text, symbol: "calendar", tint: Palette.calendar,
                                   section: .calendar, notice: notice.id))
            let day = calendar.startOfDay(for: peek.start)
            focus(peek.eventIDs.count == 1 ? .event(id: peek.eventIDs[0], day: day) : .day(day))
        }
        reminders.prune(now: now)
        defaults.set(reminders.fired.mapValues(\.timeIntervalSince1970), forKey: Keys.remindedToday)
        guard let next = reminders.nextMoment(after: now) else { return }
        reminderWake = scheduler.after(next.timeIntervalSince(now)) { [weak self] in self?.evaluateReminders() }
    }

    // MARK: Task timer

    /// A task's Timer duration in minutes: the one set for it, else 25.
    func duration(for taskID: String) -> Int { durations[taskID] ?? Self.defaultDuration }

    func setDuration(_ minutes: Int, for taskID: String) {
        durations[taskID] = minutes
        defaults.set(durations, forKey: Keys.durations)
    }

    /// The row's play button: the Timer for the task's duration, labelled with its title. A
    /// refusal (the Timer is in use) shows "Timer busy" on the row for a moment.
    @discardableResult
    func startTimer(for item: AgendaItem) -> TimerStartResult {
        startTimer(taskID: item.sourceID, title: item.title)
    }

    @discardableResult
    private func startTimer(taskID: String, title: String) -> TimerStartResult {
        let result = context?.startTimer(minutes: duration(for: taskID), label: title, originID: taskID) ?? .busy
        busyNoticeEnd?.cancel()
        busyNoticeEnd = nil
        if result == .busy {
            timerBusyID = taskID
            busyNoticeEnd = scheduler.after(Self.busyNoticeLife) { [weak self] in self?.timerBusyID = nil }
        } else {
            timerBusyID = nil
        }
        return result
    }

    /// A task's countdown ended: the tab opens on it next (the finish peek's hover).
    func timerFinished(originID: String) { focus(.task(id: originID)) }

    // MARK: Focus from a peek

    /// Remembers where the tab opens next (the peek's event, task or day). Applied after the
    /// tab's next load while it is shown in full; it lapses after `focusLife`.
    func focus(_ target: CalendarFocus) {
        pendingFocus = (target, wallClock())
        if visibility == .full { refresh() }
    }

    private func applyFocus() {
        guard visibility == .full, let pending = pendingFocus else { return }
        pendingFocus = nil
        guard wallClock().timeIntervalSince(pending.since) <= Self.focusLife else { return }
        switch pending.target {
        case .event(let id, let day):
            listMode = .day
            select(day)
            highlightedID = id
        case .day(let day):
            listMode = .day
            select(day)
            highlightedID = nil
        case .task(let id):
            listMode = .day
            if items(for: today).contains(where: { $0.kind == .task && $0.sourceID == id }) {
                select(today)
                highlightedID = id
            } else if let due = tasks.first(where: { $0.id == id })?.due?.date(in: calendar) {
                select(due)
                highlightedID = id
            } else if undated?.contains(where: { $0.id == id }) == true {
                setExpanded(true)
                showList(.noDate)
                highlightedID = id
            } else {
                // Gone (deleted, or done elsewhere): the day it ran on.
                select(today)
                highlightedID = nil
            }
        }
    }
}

/// Where a peek opens the tab: on one event (its occurrence id and day) or on a day.
enum CalendarFocus: Equatable {
    case event(id: String, day: Date)
    case day(Date)
    /// A task, by reminder id: its day (today when overdue), or the day when it is gone.
    case task(id: String)
}

import Foundation
import Synchronization
@testable import Overhead

/// A store-like seam the real adapter runs on in tests: no EventKit, no access prompt.
/// It returns everything it holds for any query, so the adapter's own filtering is what the
/// tests prove (EventKit predicates are wider than the adapter's rules, see calendar.md).
final class FakeEventStore: EventStoreBackend, @unchecked Sendable {
    struct State {
        var status: [CalendarEntity: CalendarAccess] = [.events: .notDetermined, .reminders: .notDetermined]
        var grants: [CalendarEntity: Bool] = [.events: true, .reminders: true]
        var requests: [CalendarEntity] = []
        var resets = 0
        var events: [CalendarEvent] = []
        var eventRanges: [DateInterval] = []
        var incomplete: [CalendarTask] = []
        var completed: [CalendarTask] = []
        var reminderQueries: [ReminderQuery] = []
        var containers: [CalendarEntity: [CalendarList]] = [:]
        var defaults: [CalendarEntity: String] = [:]
        var savedEvents: [(NewEvent, String?)] = []
        var savedReminders: [(NewReminder, String?)] = []
        var completions: [(String, Bool)] = []
        var edits = FakeStoreEdits()
    }

    let state: Mutex<State>
    let changes: AsyncStream<Void>
    private let changeSink: AsyncStream<Void>.Continuation

    init(_ state: State = State()) {
        self.state = Mutex(state)
        (changes, changeSink) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
    }

    func update(_ body: (inout State) -> Void) { state.withLock { body(&$0) } }
    func read<T>(_ body: (State) -> T) -> T { state.withLock { body($0) } }
    func postChange() { changeSink.yield() }

    func status(_ entity: CalendarEntity) -> CalendarAccess { read { $0.status[entity] ?? .notDetermined } }

    func requestFullAccess(_ entity: CalendarEntity) async throws -> Bool {
        state.withLock { s in
            s.requests.append(entity)
            let granted = s.grants[entity] ?? false
            s.status[entity] = granted ? .full : .denied
            return granted
        }
    }

    func reset() { update { $0.resets += 1 } }

    func events(from: Date, to: Date) -> [CalendarEvent] {
        state.withLock { s in
            s.eventRanges.append(DateInterval(start: from, end: to))
            return s.events
        }
    }

    func reminders(_ query: ReminderQuery) async -> [CalendarTask] {
        state.withLock { s in
            s.reminderQueries.append(query)
            switch query {
            case .incomplete: return s.incomplete
            case .completed: return s.completed
            }
        }
    }

    func containers(_ entity: CalendarEntity) -> [CalendarList] { read { $0.containers[entity] ?? [] } }
    func defaultContainerID(_ entity: CalendarEntity) -> String? { read { $0.defaults[entity] } }

    func setCompleted(_ taskID: String, _ done: Bool) throws {
        try state.withLock { s in
            guard s.incomplete.contains(where: { $0.id == taskID }) || s.completed.contains(where: { $0.id == taskID })
            else { throw CalendarSourceError.notFound }
            s.completions.append((taskID, done))
        }
    }

    func save(_ event: NewEvent, in calendarID: String?) throws -> OccurrenceKey {
        update { $0.savedEvents.append((event, calendarID)) }
        return OccurrenceKey(eventID: "new-event", occurrence: event.start)
    }

    func save(_ reminder: NewReminder, in listID: String?) throws -> String {
        update { $0.savedReminders.append((reminder, listID)) }
        return "new-reminder"
    }
}

/// A whole `CalendarSource` for module and view tests (tasks 4-6): data and access are set by
/// the test, writes are recorded, and a write can be made to fail.
actor FakeCalendarSource: CalendarSource {
    var access = CalendarAccessState(events: .full, reminders: .full)
    var grantOnRequest = true
    var eventList: [CalendarEvent] = []
    var taskList: [CalendarTask] = []
    var calendarList: [CalendarList] = []
    var reminderLists: [CalendarList] = []
    var failWrites = false
    /// The default calendar / list for new items by id, as the adapter reports it: nil when
    /// that one is missing or read-only. Unset: the first writable one.
    var defaultCalendarID: String?
    var defaultListID: String?
    private(set) var completions: [(String, Bool)] = []
    private(set) var addedEvents: [NewEvent] = []
    private(set) var addedReminders: [NewReminder] = []
    /// Edits and deletes, in order (FakeCalendarSource+Edit.swift).
    var edits: [FakeCalendarEdit] = []
    /// Every requestAccess call, in order.
    private(set) var requests: [CalendarEntity] = []
    /// Read calls per kind: events, dated reminders, overdue reminders.
    private(set) var eventFetches = 0
    private(set) var reminderFetches = 0
    /// undatedReminders() calls ("No date" in the expanded view).
    private(set) var undatedFetches = 0
    /// While true, setCompleted, addEvent, addReminder and the edits and deletes wait until
    /// `releaseWrites()` (a write held in flight).
    var holdWrites = false
    var heldWrites: [CheckedContinuation<Void, Never>] = []
    var heldWriteCount: Int { heldWrites.count }

    nonisolated let changes: AsyncStream<Void>
    private let changeSink: AsyncStream<Void>.Continuation

    init() {
        (changes, changeSink) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
    }

    func set(_ body: (isolated FakeCalendarSource) -> Void) { body(self) }
    /// `set` for callers on another actor (module tests on the main actor).
    func update(_ body: @Sendable (isolated FakeCalendarSource) -> Void) { body(self) }
    nonisolated func postChange() { changeSink.yield() }

    func authorization() -> CalendarAccessState { access }

    func requestAccess(_ entity: CalendarEntity) -> CalendarAccess {
        requests.append(entity)
        if access[entity] == .notDetermined { access[entity] = grantOnRequest ? .full : .denied }
        return access[entity]
    }

    private func readable(_ entity: CalendarEntity) throws {
        guard access[entity] == .full else { throw CalendarSourceError.noAccess(entity) }
    }

    func events(from: Date, to: Date) throws -> [CalendarEvent] {
        try readable(.events)
        eventFetches += 1
        return eventList.filter { $0.overlaps(from: from, to: to) }
    }

    func reminders(dueFrom: Date, to: Date) throws -> [CalendarTask] {
        try readable(.reminders)
        reminderFetches += 1
        return taskList.filter { $0.due?.isDue(from: dueFrom, to: to, calendar: .current) == true }
    }

    func incompleteReminders(dueBefore date: Date) throws -> [CalendarTask] {
        try readable(.reminders)
        return taskList.filter { !$0.isDone && $0.due?.isBefore(date, calendar: .current) == true }
    }

    func undatedReminders() throws -> [CalendarTask] {
        try readable(.reminders)
        undatedFetches += 1
        return taskList.filter { !$0.isDone && $0.due == nil }
    }

    func releaseWrites() {
        holdWrites = false
        let waiting = heldWrites
        heldWrites = []
        waiting.forEach { $0.resume() }
    }

    func setCompleted(_ taskID: String, _ done: Bool) async throws {
        try readable(.reminders)
        if holdWrites { await withCheckedContinuation { heldWrites.append($0) } }
        if failWrites { throw CalendarSourceError.saveFailed("fake") }
        completions.append((taskID, done))
        if let i = taskList.firstIndex(where: { $0.id == taskID }) { taskList[i].isDone = done }
    }

    func addEvent(_ event: NewEvent) async throws -> OccurrenceKey {
        if holdWrites { await withCheckedContinuation { heldWrites.append($0) } }
        if failWrites { throw CalendarSourceError.saveFailed("fake") }
        addedEvents.append(event)
        return OccurrenceKey(eventID: "fake-\(addedEvents.count)", occurrence: event.start)
    }

    func addReminder(_ reminder: NewReminder) async throws -> String {
        if holdWrites { await withCheckedContinuation { heldWrites.append($0) } }
        if failWrites { throw CalendarSourceError.saveFailed("fake") }
        addedReminders.append(reminder)
        return "fake-\(addedReminders.count)"
    }

    func calendars() -> [CalendarList] { access.events == .full ? calendarList : [] }
    func lists() -> [CalendarList] { access.reminders == .full ? reminderLists : [] }
    func defaultCalendar() -> CalendarList? {
        guard let id = defaultCalendarID else { return calendars().first(where: \.isWritable) }
        return calendars().first { $0.id == id && $0.isWritable }
    }

    /// While true, defaultList() (the last read of the sheet's destinations) waits until
    /// `releaseReads()`, so a destinations read can be held in flight.
    var holdReads = false
    var heldReads: [CheckedContinuation<Void, Never>] = []
    var heldReadCount: Int { heldReads.count }

    func releaseReads() {
        holdReads = false
        let waiting = heldReads
        heldReads = []
        waiting.forEach { $0.resume() }
    }

    func defaultList() async -> CalendarList? {
        if holdReads { await withCheckedContinuation { heldReads.append($0) } }
        guard let id = defaultListID else { return lists().first(where: \.isWritable) }
        return lists().first { $0.id == id && $0.isWritable }
    }
}

import CoreGraphics
import EventKit
import Foundation

/// The calendar module's only door to Apple Calendar and Reminders. Every call runs off the
/// main actor and returns value snapshots; nothing here prompts for access unless
/// `requestAccess` is called. Query semantics follow EventKit's documentation.
protocol CalendarSource: Sendable {
    func authorization() async -> CalendarAccessState
    /// Asks for full access to one entity if macOS has not decided yet (or events are only
    /// write-only); returns the access afterwards. A decided entity is never asked again.
    func requestAccess(_ entity: CalendarEntity) async -> CalendarAccess
    func events(from: Date, to: Date) async throws -> [CalendarEvent]
    /// Tasks, done or not, due in [from, to).
    func reminders(dueFrom: Date, to: Date) async throws -> [CalendarTask]
    /// Unfinished tasks due before the moment (date-only ones: before its day).
    func incompleteReminders(dueBefore: Date) async throws -> [CalendarTask]
    func undatedReminders() async throws -> [CalendarTask]
    func setCompleted(_ taskID: String, _ done: Bool) async throws
    func addEvent(_ event: NewEvent) async throws -> OccurrenceKey
    func addReminder(_ reminder: NewReminder) async throws -> String
    /// One occurrence as it is now (for the edit sheet), or nil when it is gone.
    func event(_ key: OccurrenceKey) async throws -> CalendarEvent?
    func reminder(_ id: String) async throws -> CalendarTask?
    /// Saves the changed fields of one occurrence, or of it and every later one; nil calendar
    /// keeps the event's own. Returns the occurrence's key after the save.
    @discardableResult
    func updateEvent(_ key: OccurrenceKey, _ changes: NewEvent, span: EditSpan) async throws -> OccurrenceKey
    func deleteEvent(_ key: OccurrenceKey, span: EditSpan) async throws
    /// Saves a task's title, due date (nil clears it) and list (nil keeps it).
    func updateReminder(_ id: String, _ changes: NewReminder) async throws
    func deleteReminder(_ id: String) async throws
    func calendars() async -> [CalendarList]
    func lists() async -> [CalendarList]
    /// The default calendar for new events, or nil when it is missing or read-only.
    func defaultCalendar() async -> CalendarList?
    func defaultList() async -> CalendarList?
    /// One element per store change (EKEventStoreChanged): an invalidation, not a diff.
    var changes: AsyncStream<Void> { get }
}

/// What the adapter is asked of a reminder fetch; EventKit's predicates behind it are wider
/// than the adapter's rules, and the adapter filters the result.
enum ReminderQuery: Sendable, Equatable {
    case incomplete(dueFrom: Date?, dueTo: Date?)
    case completed(from: Date?, to: Date?)
}

/// The store-like seam under the adapter: `EventKitBackend` in the app, a fake in tests.
/// Calls come only from the owning `EventKitCalendarSource` actor.
protocol EventStoreBackend: Sendable {
    func status(_ entity: CalendarEntity) -> CalendarAccess
    func requestFullAccess(_ entity: CalendarEntity) async throws -> Bool
    func reset()
    func events(from: Date, to: Date) -> [CalendarEvent]
    func reminders(_ query: ReminderQuery) async -> [CalendarTask]
    func containers(_ entity: CalendarEntity) -> [CalendarList]
    func defaultContainerID(_ entity: CalendarEntity) -> String?
    func setCompleted(_ taskID: String, _ done: Bool) throws
    func save(_ event: NewEvent, in calendarID: String?) throws -> OccurrenceKey
    func save(_ reminder: NewReminder, in listID: String?) throws -> String
    func event(_ key: OccurrenceKey) -> CalendarEvent?
    func reminder(_ id: String) -> CalendarTask?
    /// Writes the changes into the occurrence and moves it to `calendarID`.
    func update(_ key: OccurrenceKey, _ changes: NewEvent, in calendarID: String, span: EditSpan) throws -> OccurrenceKey
    func deleteEvent(_ key: OccurrenceKey, span: EditSpan) throws
    func update(reminder id: String, _ changes: NewReminder, in listID: String) throws
    func deleteReminder(_ id: String) throws
    var changes: AsyncStream<Void> { get }
}

extension EKSpan {
    init(_ span: EditSpan) {
        switch span {
        case .thisEvent: self = .thisEvent
        case .futureEvents: self = .futureEvents
        }
    }
}

extension CalendarAccess {
    init(_ status: EKAuthorizationStatus) {
        switch status {
        case .notDetermined: self = .notDetermined
        case .restricted: self = .restricted
        case .denied: self = .denied
        case .writeOnly: self = .writeOnly
        case .fullAccess: self = .full
        @unknown default: self = .denied
        }
    }
}

/// The one serialized owner of the event store. Rules it adds on top of EventKit: per-entity
/// access checks, reset after a grant, event overlap, civil-day reminder dates, writable
/// destinations.
actor EventKitCalendarSource: CalendarSource {
    private let backend: any EventStoreBackend
    private let calendar: Calendar
    nonisolated let changes: AsyncStream<Void>

    /// `predicateForEvents` matches at most four years; longer ranges are fetched in pieces.
    static let longestEventFetch: TimeInterval = 4 * 365 * 86_400
    /// Reminder predicates take `Date`s while due dates are components (date-only, floating or
    /// zoned); the incomplete fetch is widened by this much and filtered here.
    static let reminderSlack: TimeInterval = 2 * 86_400
    /// Done tasks are fetched by completion date: those finished up to a week before the range.
    static let completedLookback: TimeInterval = 7 * 86_400

    init(backend: any EventStoreBackend = EventKitBackend(), calendar: Calendar = .autoupdatingCurrent) {
        self.backend = backend
        self.calendar = calendar
        changes = backend.changes
    }

    func authorization() -> CalendarAccessState {
        CalendarAccessState(events: backend.status(.events), reminders: backend.status(.reminders))
    }

    func requestAccess(_ entity: CalendarEntity) async -> CalendarAccess {
        let before = backend.status(entity)
        guard before == .notDetermined || before == .writeOnly else { return before }
        _ = try? await backend.requestFullAccess(entity)
        let after = backend.status(entity)
        // A store made before the grant returns no data until it is reset (EventKit docs).
        if after == .full { backend.reset() }
        return after
    }

    private func requireRead(_ entity: CalendarEntity) throws {
        guard backend.status(entity).canRead else { throw CalendarSourceError.noAccess(entity) }
    }

    func events(from: Date, to: Date) throws -> [CalendarEvent] {
        try requireRead(.events)
        guard from < to else { return [] }
        var seen = Set<OccurrenceKey>()
        var found: [CalendarEvent] = []
        var pieceStart = from
        while pieceStart < to {
            let pieceEnd = min(to, pieceStart + Self.longestEventFetch)
            for event in backend.events(from: pieceStart, to: pieceEnd)
            where event.overlaps(from: from, to: to) && seen.insert(event.key).inserted {
                found.append(event)
            }
            pieceStart = pieceEnd
        }
        return found.sorted { ($0.start, $0.title) < ($1.start, $1.title) }
    }

    func reminders(dueFrom from: Date, to: Date) async throws -> [CalendarTask] {
        try requireRead(.reminders)
        let open = await backend.reminders(.incomplete(dueFrom: from - Self.reminderSlack, dueTo: to + Self.reminderSlack))
        let done = await backend.reminders(.completed(from: from - Self.completedLookback, to: nil))
        return unique(open + done).filter { $0.due?.isDue(from: from, to: to, calendar: calendar) == true }
    }

    func incompleteReminders(dueBefore moment: Date) async throws -> [CalendarTask] {
        try requireRead(.reminders)
        let open = await backend.reminders(.incomplete(dueFrom: nil, dueTo: moment + Self.reminderSlack))
        return unique(open).filter { !$0.isDone && $0.due?.isBefore(moment, calendar: calendar) == true }
    }

    func undatedReminders() async throws -> [CalendarTask] {
        try requireRead(.reminders)
        return unique(await backend.reminders(.incomplete(dueFrom: nil, dueTo: nil))).filter { !$0.isDone && $0.due == nil }
    }

    private func unique(_ tasks: [CalendarTask]) -> [CalendarTask] {
        var seen = Set<String>()
        return tasks.filter { seen.insert($0.id).inserted }
    }

    func setCompleted(_ taskID: String, _ done: Bool) throws {
        try requireRead(.reminders)
        try backend.setCompleted(taskID, done)
    }

    func addEvent(_ event: NewEvent) throws -> OccurrenceKey {
        let access = backend.status(.events)
        guard access == .full || access == .writeOnly else { throw CalendarSourceError.noAccess(.events) }
        var draft = event
        draft.title = try trimmedTitle(event.title)
        guard draft.end >= draft.start else { throw CalendarSourceError.invalidDates }
        // Write-only access cannot read calendars; the store's default takes the event.
        let destination = access == .full ? try writableDestination(event.calendarID, .events) : nil
        return try backend.save(draft, in: destination)
    }

    func addReminder(_ reminder: NewReminder) throws -> String {
        try requireRead(.reminders)
        var draft = reminder
        draft.title = try trimmedTitle(reminder.title)
        return try backend.save(draft, in: try writableDestination(reminder.listID, .reminders))
    }

    // MARK: Edit and delete

    func event(_ key: OccurrenceKey) throws -> CalendarEvent? {
        try requireRead(.events)
        return backend.event(key)
    }

    func reminder(_ id: String) throws -> CalendarTask? {
        try requireRead(.reminders)
        return backend.reminder(id)
    }

    /// The item must exist and sit in a writable container; so must the destination.
    private func editableEvent(_ key: OccurrenceKey) throws -> CalendarEvent {
        try requireRead(.events)
        guard let current = backend.event(key) else { throw CalendarSourceError.notFound }
        guard isWritable(current.calendarID, .events) else { throw CalendarSourceError.notWritable }
        return current
    }

    private func editableReminder(_ id: String) throws -> CalendarTask {
        try requireRead(.reminders)
        guard let current = backend.reminder(id) else { throw CalendarSourceError.notFound }
        guard isWritable(current.listID, .reminders) else { throw CalendarSourceError.notWritable }
        return current
    }

    @discardableResult
    func updateEvent(_ key: OccurrenceKey, _ changes: NewEvent, span: EditSpan) throws -> OccurrenceKey {
        let current = try editableEvent(key)
        var draft = changes
        draft.title = try trimmedTitle(changes.title)
        guard draft.end >= draft.start else { throw CalendarSourceError.invalidDates }
        let destination = changes.calendarID ?? current.calendarID
        guard isWritable(destination, .events) else { throw CalendarSourceError.notWritable }
        draft.calendarID = destination
        return try backend.update(key, draft, in: destination, span: span)
    }

    func deleteEvent(_ key: OccurrenceKey, span: EditSpan) throws {
        _ = try editableEvent(key)
        try backend.deleteEvent(key, span: span)
    }

    func updateReminder(_ id: String, _ changes: NewReminder) throws {
        let current = try editableReminder(id)
        var draft = changes
        draft.title = try trimmedTitle(changes.title)
        let destination = changes.listID ?? current.listID
        guard isWritable(destination, .reminders) else { throw CalendarSourceError.notWritable }
        draft.listID = destination
        try backend.update(reminder: id, draft, in: destination)
    }

    func deleteReminder(_ id: String) throws {
        _ = try editableReminder(id)
        try backend.deleteReminder(id)
    }

    private func isWritable(_ id: String, _ entity: CalendarEntity) -> Bool {
        backend.containers(entity).first { $0.id == id }?.isWritable == true
    }

    private func trimmedTitle(_ title: String) throws -> String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw CalendarSourceError.emptyTitle }
        return trimmed
    }

    private func writableDestination(_ id: String?, _ entity: CalendarEntity) throws -> String {
        guard let id = id ?? backend.defaultContainerID(entity),
              backend.containers(entity).first(where: { $0.id == id })?.isWritable == true
        else { throw CalendarSourceError.notWritable }
        return id
    }

    func calendars() -> [CalendarList] { readableContainers(.events) }
    func lists() -> [CalendarList] { readableContainers(.reminders) }
    func defaultCalendar() -> CalendarList? { writableDefault(.events) }
    func defaultList() -> CalendarList? { writableDefault(.reminders) }

    private func readableContainers(_ entity: CalendarEntity) -> [CalendarList] {
        backend.status(entity).canRead ? backend.containers(entity) : []
    }

    private func writableDefault(_ entity: CalendarEntity) -> CalendarList? {
        guard let id = backend.defaultContainerID(entity) else { return nil }
        return readableContainers(entity).first { $0.id == id && $0.isWritable }
    }
}

/// The live store. Only the `EventKitCalendarSource` actor calls it, one call at a time apart
/// from overlapping awaits on `fetchReminders`, which EventKit runs on its own queue.
final class EventKitBackend: EventStoreBackend, @unchecked Sendable {
    private let store = EKEventStore()
    let changes: AsyncStream<Void>
    private let observer: NSObjectProtocol

    init() {
        let (stream, sink) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        changes = stream
        observer = NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: store, queue: nil) { _ in
            sink.yield()
        }
    }

    deinit { NotificationCenter.default.removeObserver(observer) }

    private static func type(_ entity: CalendarEntity) -> EKEntityType { entity == .events ? .event : .reminder }

    func status(_ entity: CalendarEntity) -> CalendarAccess {
        CalendarAccess(EKEventStore.authorizationStatus(for: Self.type(entity)))
    }

    func requestFullAccess(_ entity: CalendarEntity) async throws -> Bool {
        switch entity {
        case .events: try await store.requestFullAccessToEvents()
        case .reminders: try await store.requestFullAccessToReminders()
        }
    }

    func reset() { store.reset() }

    func events(from: Date, to: Date) -> [CalendarEvent] {
        let predicate = store.predicateForEvents(withStart: from, end: to, calendars: nil)
        return store.events(matching: predicate).compactMap(Self.snapshot)
    }

    func reminders(_ query: ReminderQuery) async -> [CalendarTask] {
        let predicate = switch query {
        case let .incomplete(from, to):
            store.predicateForIncompleteReminders(withDueDateStarting: from, ending: to, calendars: nil)
        case let .completed(from, to):
            store.predicateForCompletedReminders(withCompletionDateStarting: from, ending: to, calendars: nil)
        }
        return await withCheckedContinuation { done in
            _ = store.fetchReminders(matching: predicate) { found in
                done.resume(returning: (found ?? []).map(Self.snapshot))
            }
        }
    }

    func containers(_ entity: CalendarEntity) -> [CalendarList] {
        store.calendars(for: Self.type(entity)).map { Self.snapshot($0, entity) }
    }

    func defaultContainerID(_ entity: CalendarEntity) -> String? {
        switch entity {
        case .events: store.defaultCalendarForNewEvents?.calendarIdentifier
        case .reminders: store.defaultCalendarForNewReminders()?.calendarIdentifier
        }
    }

    func setCompleted(_ taskID: String, _ done: Bool) throws {
        guard let reminder = store.calendarItem(withIdentifier: taskID) as? EKReminder else {
            throw CalendarSourceError.notFound
        }
        reminder.isCompleted = done
        do { try store.save(reminder, commit: true) } catch {
            store.reset()
            throw CalendarSourceError.saveFailed(error.localizedDescription)
        }
    }

    func save(_ draft: NewEvent, in calendarID: String?) throws -> OccurrenceKey {
        let event = EKEvent(eventStore: store)
        event.title = draft.title
        event.startDate = draft.start
        event.endDate = draft.end
        event.isAllDay = draft.isAllDay
        event.location = draft.location
        event.url = draft.url
        guard let target = calendarID.flatMap(store.calendar(withIdentifier:)) ?? store.defaultCalendarForNewEvents else {
            throw CalendarSourceError.notWritable
        }
        event.calendar = target
        do { try store.save(event, span: .thisEvent, commit: true) } catch {
            store.reset()
            throw CalendarSourceError.saveFailed(error.localizedDescription)
        }
        return OccurrenceKey(eventID: event.eventIdentifier ?? event.calendarItemIdentifier,
                             occurrence: event.occurrenceDate ?? draft.start)
    }

    func save(_ draft: NewReminder, in listID: String?) throws -> String {
        let reminder = EKReminder(eventStore: store)
        reminder.title = draft.title
        reminder.dueDateComponents = draft.due?.componentsForSaving
        guard let target = listID.flatMap(store.calendar(withIdentifier:)) ?? store.defaultCalendarForNewReminders() else {
            throw CalendarSourceError.notWritable
        }
        reminder.calendar = target
        do { try store.save(reminder, commit: true) } catch {
            store.reset()
            throw CalendarSourceError.saveFailed(error.localizedDescription)
        }
        return reminder.calendarItemIdentifier
    }

    // MARK: Edit and delete

    /// A moved occurrence keeps its occurrence date, so the fetch around it is this wide.
    static let occurrenceSlack: TimeInterval = 7 * 86_400

    static func occurrenceWindow(around occurrence: Date) -> DateInterval {
        DateInterval(start: occurrence - occurrenceSlack, end: occurrence + occurrenceSlack + 86_400)
    }

    static func occurrence<T>(_ key: OccurrenceKey, in items: [T], id: (T) -> String?, occurrence: (T) -> Date?) -> T? {
        // EventKit can round an occurrence date by a fraction of a second: within 1 s, closest wins.
        items.compactMap { item -> (T, TimeInterval)? in
            guard id(item) == key.eventID, let date = occurrence(item) else { return nil }
            let gap = abs(date.timeIntervalSince(key.occurrence))
            return gap <= 1 ? (item, gap) : nil
        }.min { $0.1 < $1.1 }?.0
    }

    /// The exact occurrence: `event(withIdentifier:)` gives only a series' first one, so a
    /// repeating event is found by a fetch around its occurrence date.
    private func find(_ key: OccurrenceKey) -> EKEvent? {
        guard let first = store.event(withIdentifier: key.eventID) else { return nil }
        if !first.hasRecurrenceRules {
            return (first.occurrenceDate ?? first.startDate) == key.occurrence ? first : nil
        }
        let window = Self.occurrenceWindow(around: key.occurrence)
        let candidates = store.events(matching: store.predicateForEvents(withStart: window.start, end: window.end,
                                                                         calendars: first.calendar.map { [$0] }))
        return Self.occurrence(key, in: candidates, id: { $0.eventIdentifier }, occurrence: { $0.occurrenceDate })
    }

    func event(_ key: OccurrenceKey) -> CalendarEvent? { find(key).flatMap(Self.snapshot) }

    func reminder(_ id: String) -> CalendarTask? {
        (store.calendarItem(withIdentifier: id) as? EKReminder).map(Self.snapshot)
    }

    /// Runs one write; on failure the store's unsaved changes are dropped and the error mapped.
    private func write(_ body: () throws -> Void) throws {
        do { try body() } catch let error as CalendarSourceError {
            throw error
        } catch {
            store.reset()
            throw CalendarSourceError.saveFailed(error.localizedDescription)
        }
    }

    func update(_ key: OccurrenceKey, _ changes: NewEvent, in calendarID: String, span: EditSpan) throws -> OccurrenceKey {
        // Saving an event that was deleted meanwhile would recreate it (EventKit docs): look it
        // up fresh and refuse when it is gone.
        guard let event = find(key) else { throw CalendarSourceError.notFound }
        guard let target = store.calendar(withIdentifier: calendarID), target.allowsContentModifications else {
            throw CalendarSourceError.notWritable
        }
        event.title = changes.title
        event.startDate = changes.start
        event.endDate = changes.end
        event.isAllDay = changes.isAllDay
        event.location = changes.location
        event.url = changes.url
        if event.calendar?.calendarIdentifier != calendarID { event.calendar = target }
        try write { try store.save(event, span: EKSpan(span), commit: true) }
        return OccurrenceKey(eventID: event.eventIdentifier ?? key.eventID, occurrence: event.occurrenceDate ?? key.occurrence)
    }

    func deleteEvent(_ key: OccurrenceKey, span: EditSpan) throws {
        guard let event = find(key) else { throw CalendarSourceError.notFound }
        try write { try store.remove(event, span: EKSpan(span), commit: true) }
    }

    func update(reminder id: String, _ changes: NewReminder, in listID: String) throws {
        guard let reminder = store.calendarItem(withIdentifier: id) as? EKReminder else { throw CalendarSourceError.notFound }
        guard let target = store.calendar(withIdentifier: listID), target.allowsContentModifications else {
            throw CalendarSourceError.notWritable
        }
        reminder.title = changes.title
        reminder.dueDateComponents = changes.due?.componentsForSaving
        if reminder.calendar?.calendarIdentifier != listID { reminder.calendar = target }
        try write { try store.save(reminder, commit: true) }
    }

    func deleteReminder(_ id: String) throws {
        guard let reminder = store.calendarItem(withIdentifier: id) as? EKReminder else { throw CalendarSourceError.notFound }
        try write { try store.remove(reminder, commit: true) }
    }

    // MARK: Snapshots

    private static func color(_ calendar: EKCalendar?) -> CalendarColor {
        guard let rgb = calendar?.cgColor?.converted(to: CGColorSpace(name: CGColorSpace.sRGB)!, intent: .defaultIntent, options: nil),
              let c = rgb.components, c.count >= 4
        else { return CalendarColor(red: 0.5, green: 0.5, blue: 0.5, alpha: 1) }
        return CalendarColor(red: c[0], green: c[1], blue: c[2], alpha: c[3])
    }

    private static func snapshot(_ calendar: EKCalendar, _ entity: CalendarEntity) -> CalendarList {
        CalendarList(id: calendar.calendarIdentifier, title: calendar.title, color: color(calendar),
                     entity: entity, isWritable: calendar.allowsContentModifications)
    }

    static func snapshot(_ event: EKEvent) -> CalendarEvent? {
        guard let start = event.startDate, let end = event.endDate else { return nil }
        let id = event.eventIdentifier ?? event.calendarItemIdentifier
        return CalendarEvent(key: OccurrenceKey(eventID: id, occurrence: event.occurrenceDate ?? start),
                             title: event.title ?? "", start: start, end: end, isAllDay: event.isAllDay,
                             calendarID: event.calendar?.calendarIdentifier ?? "", color: color(event.calendar),
                             location: event.location, url: event.url, notes: event.notes,
                             isRecurring: event.hasRecurrenceRules)
    }

    private static func snapshot(_ reminder: EKReminder) -> CalendarTask {
        CalendarTask(id: reminder.calendarItemIdentifier, title: reminder.title ?? "",
                     due: reminder.dueDateComponents.flatMap(DueDate.init), isDone: reminder.isCompleted,
                     completedAt: reminder.completionDate, listID: reminder.calendar?.calendarIdentifier ?? "",
                     color: color(reminder.calendar))
    }
}

/// Store changes are invalidations: a burst while a refresh runs gives one more refresh, never
/// one per change (one refresh plus one pending).
@MainActor
final class RefreshCoalescer {
    private let refresh: @MainActor () async -> Void
    private var running = false
    private var pending = false

    init(refresh: @escaping @MainActor () async -> Void) { self.refresh = refresh }

    var isIdle: Bool { !running }

    /// Starts a refresh loop and returns it, or marks one pending and returns nil.
    @discardableResult
    func invalidate() -> Task<Void, Never>? {
        guard !running else {
            pending = true
            return nil
        }
        running = true
        return Task { @MainActor in
            repeat {
                pending = false
                await refresh()
            } while pending
            running = false
        }
    }
}

/// Keeps only the newest request's result: an earlier one that finishes late returns nil.
@MainActor
final class LatestRequest {
    private var generation = 0

    func run<T>(_ operation: () async throws -> T) async rethrows -> T? {
        generation += 1
        let mine = generation
        let result = try await operation()
        return mine == generation ? result : nil
    }

    /// Drops whatever is in flight (access revoked, view gone).
    func invalidate() { generation += 1 }
}

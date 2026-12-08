import Foundation
@testable import Overhead

/// What the fake store was asked to edit, and a failure every edit throws when set.
struct FakeStoreEdits {
    var updatedEvents: [(key: OccurrenceKey, changes: NewEvent, calendarID: String, span: EditSpan)] = []
    var deletedEvents: [(key: OccurrenceKey, span: EditSpan)] = []
    var updatedReminders: [(id: String, changes: NewReminder, listID: String)] = []
    var deletedReminders: [String] = []
    var failure: CalendarSourceError?
}

extension FakeEventStore {
    func event(_ key: OccurrenceKey) -> CalendarEvent? { read { $0.events.first { $0.key == key } } }

    func reminder(_ id: String) -> CalendarTask? {
        read { s in (s.incomplete + s.completed).first { $0.id == id } }
    }

    func update(_ key: OccurrenceKey, _ changes: NewEvent, in calendarID: String, span: EditSpan) throws -> OccurrenceKey {
        try state.withLock { s in
            if let failure = s.edits.failure { throw failure }
            guard let i = s.events.firstIndex(where: { $0.key == key }) else { throw CalendarSourceError.notFound }
            s.edits.updatedEvents.append((key, changes, calendarID, span))
            s.events[i].title = changes.title
            s.events[i].start = changes.start
            s.events[i].end = changes.end
            s.events[i].isAllDay = changes.isAllDay
            s.events[i].calendarID = calendarID
            s.events[i].location = changes.location
            s.events[i].url = changes.url
            return key
        }
    }

    func deleteEvent(_ key: OccurrenceKey, span: EditSpan) throws {
        try state.withLock { s in
            if let failure = s.edits.failure { throw failure }
            guard let i = s.events.firstIndex(where: { $0.key == key }) else { throw CalendarSourceError.notFound }
            s.edits.deletedEvents.append((key, span))
            s.events.remove(at: i)
        }
    }

    func update(reminder id: String, _ changes: NewReminder, in listID: String) throws {
        try state.withLock { s in
            if let failure = s.edits.failure { throw failure }
            func apply(_ task: inout CalendarTask) {
                task.title = changes.title
                task.due = changes.due
                task.listID = listID
            }
            if let i = s.incomplete.firstIndex(where: { $0.id == id }) {
                apply(&s.incomplete[i])
            } else if let i = s.completed.firstIndex(where: { $0.id == id }) {
                apply(&s.completed[i])
            } else {
                throw CalendarSourceError.notFound
            }
            s.edits.updatedReminders.append((id, changes, listID))
        }
    }

    func deleteReminder(_ id: String) throws {
        try state.withLock { s in
            if let failure = s.edits.failure { throw failure }
            let before = s.incomplete.count + s.completed.count
            s.incomplete.removeAll { $0.id == id }
            s.completed.removeAll { $0.id == id }
            guard s.incomplete.count + s.completed.count < before else { throw CalendarSourceError.notFound }
            s.edits.deletedReminders.append(id)
        }
    }
}

/// One edit the module asked the fake source for, in order (`FakeCalendarSource.edits`).
enum FakeCalendarEdit: Equatable {
    case updateEvent(OccurrenceKey, NewEvent, EditSpan)
    case deleteEvent(OccurrenceKey, EditSpan)
    case updateReminder(String, NewReminder)
    case deleteReminder(String)
}

/// Edits on the fake source: recorded in `edits`, applied to `eventList` / `taskList`, failing
/// with `failWrites`, held by `holdWrites`. An unknown item is `notFound`.
extension FakeCalendarSource {
    func event(_ key: OccurrenceKey) throws -> CalendarEvent? {
        guard access.events == .full else { throw CalendarSourceError.noAccess(.events) }
        return eventList.first { $0.key == key }
    }

    func reminder(_ id: String) throws -> CalendarTask? {
        guard access.reminders == .full else { throw CalendarSourceError.noAccess(.reminders) }
        return taskList.first { $0.id == id }
    }

    func updateEvent(_ key: OccurrenceKey, _ changes: NewEvent, span: EditSpan) async throws -> OccurrenceKey {
        guard access.events == .full else { throw CalendarSourceError.noAccess(.events) }
        if holdWrites { await withCheckedContinuation { heldWrites.append($0) } }
        if failWrites { throw CalendarSourceError.saveFailed("fake") }
        guard let i = eventList.firstIndex(where: { $0.key == key }) else { throw CalendarSourceError.notFound }
        edits.append(.updateEvent(key, changes, span))
        eventList[i].title = changes.title
        eventList[i].start = changes.start
        eventList[i].end = changes.end
        eventList[i].isAllDay = changes.isAllDay
        if let calendar = changes.calendarID { eventList[i].calendarID = calendar }
        eventList[i].location = changes.location
        eventList[i].url = changes.url
        return key
    }

    func deleteEvent(_ key: OccurrenceKey, span: EditSpan) async throws {
        guard access.events == .full else { throw CalendarSourceError.noAccess(.events) }
        if holdWrites { await withCheckedContinuation { heldWrites.append($0) } }
        if failWrites { throw CalendarSourceError.saveFailed("fake") }
        guard let i = eventList.firstIndex(where: { $0.key == key }) else { throw CalendarSourceError.notFound }
        edits.append(.deleteEvent(key, span))
        eventList.remove(at: i)
    }

    func updateReminder(_ id: String, _ changes: NewReminder) async throws {
        guard access.reminders == .full else { throw CalendarSourceError.noAccess(.reminders) }
        if holdWrites { await withCheckedContinuation { heldWrites.append($0) } }
        if failWrites { throw CalendarSourceError.saveFailed("fake") }
        guard let i = taskList.firstIndex(where: { $0.id == id }) else { throw CalendarSourceError.notFound }
        edits.append(.updateReminder(id, changes))
        taskList[i].title = changes.title
        taskList[i].due = changes.due
        if let list = changes.listID { taskList[i].listID = list }
    }

    func deleteReminder(_ id: String) async throws {
        guard access.reminders == .full else { throw CalendarSourceError.noAccess(.reminders) }
        if holdWrites { await withCheckedContinuation { heldWrites.append($0) } }
        if failWrites { throw CalendarSourceError.saveFailed("fake") }
        guard let i = taskList.firstIndex(where: { $0.id == id }) else { throw CalendarSourceError.notFound }
        edits.append(.deleteReminder(id))
        taskList.remove(at: i)
    }
}

/// The edit calls of `FailingEventsSource` (CalendarModuleTests.swift) go to its inner fake.
extension FailingEventsSource {
    func event(_ key: OccurrenceKey) async throws -> CalendarEvent? { try await inner.event(key) }
    func reminder(_ id: String) async throws -> CalendarTask? { try await inner.reminder(id) }
    func updateEvent(_ key: OccurrenceKey, _ changes: NewEvent, span: EditSpan) async throws -> OccurrenceKey {
        try await inner.updateEvent(key, changes, span: span)
    }
    func deleteEvent(_ key: OccurrenceKey, span: EditSpan) async throws { try await inner.deleteEvent(key, span: span) }
    func updateReminder(_ id: String, _ changes: NewReminder) async throws { try await inner.updateReminder(id, changes) }
    func deleteReminder(_ id: String) async throws { try await inner.deleteReminder(id) }
}

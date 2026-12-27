import AppKit
import Foundation
import Testing
@testable import Overhead

@MainActor
private func spin(until condition: () async -> Bool) async {
    for _ in 0..<2_000 {
        if await condition() { return }
        await Task.yield()
    }
}

/// Delete from the row menu: the row hides at once with a 5 s "Deleted - Undo" line; the real
/// delete runs once, when the line expires or the module stops being shown.
@MainActor
struct DeleteItemModuleTests {
    private func shown(_ module: CalendarModule, _ title: String) -> Bool { module.agenda.contains { $0.title == title } }

    @Test func deleteHidesTheRowAtOnceAndShowsTheUndoLineWithoutWriting() async throws {
        let rig = await EditFixture.rig()
        let module = rig.module
        #expect(module.delete(try EditFixture.subject(module, "Lunch")) == nil)
        #expect(!shown(module, "Lunch"))
        #expect(module.agendaLine == .deleted(title: "Lunch"))
        #expect(rig.scheduler.pending.map(\.delay) == [CalendarModule.undoLife])
        #expect(CalendarModule.undoLife == 5)
        await module.settle()
        #expect(await rig.source.edits.isEmpty)
        // A store change re-reads the day; the row stays hidden.
        rig.source.postChange()
        await spin { await rig.source.eventFetches > 1 }
        await module.settle()
        #expect(!shown(module, "Lunch"))
    }

    @Test func undoRestoresTheRowWithNoWrite() async throws {
        let rig = await EditFixture.rig()
        let module = rig.module
        module.delete(try EditFixture.subject(module, "Lunch"))
        module.undoDelete()
        #expect(shown(module, "Lunch"))
        #expect(module.agendaLine == nil)
        #expect(rig.scheduler.pending.isEmpty)
        rig.scheduler.fire()
        module.visibilityChanged(.hidden)
        await module.settle()
        #expect(await rig.source.edits.isEmpty)
    }

    @Test func whenTheLineExpiresTheDeleteRunsExactlyOnce() async throws {
        let rig = await EditFixture.rig()
        let module = rig.module
        module.delete(try EditFixture.subject(module, "Lunch"))
        rig.scheduler.fire()
        await module.settle()
        #expect(await rig.source.edits == [.deleteEvent(EditFixture.key("e3", hour: 12), .thisEvent)])
        #expect(module.agendaLine == nil)
        #expect(!shown(module, "Lunch"))
        module.undoDelete()
        module.visibilityChanged(.hidden)
        rig.scheduler.fire()
        await module.settle()
        #expect(await rig.source.edits.count == 1)
    }

    @Test(arguments: [ModuleVisibility.hidden])
    func hidingThePanelCommitsThePendingDeleteOnce(_ visibility: ModuleVisibility) async throws {
        let rig = await EditFixture.rig()
        let module = rig.module
        module.delete(try EditFixture.subject(module, "Send notes"))
        module.visibilityChanged(visibility)
        #expect(module.agendaLine == nil)
        await module.settle()
        #expect(await rig.source.edits == [.deleteReminder("t1")])
        rig.scheduler.fire()
        module.visibilityChanged(.full)
        module.visibilityChanged(.hidden)
        await module.settle()
        #expect(await rig.source.edits == [.deleteReminder("t1")])
    }

    @Test func movingFromTheWidgetToTheTabKeepsTheLine() async throws {
        let rig = await EditFixture.rig(visibility: .glance)
        let module = rig.module
        let task = try #require(module.widgetTasks.first { $0.title == "Send notes" })
        module.delete(AgendaMenuSubject(task, inWidget: true))
        #expect(!module.widgetTasks.contains { $0.title == "Send notes" })
        #expect(module.agendaLine == .deleted(title: "Send notes"))
        module.visibilityChanged(.full)
        await module.settle()
        #expect(module.agendaLine == .deleted(title: "Send notes"))
        #expect(!shown(module, "Send notes"))
        #expect(await rig.source.edits.isEmpty)
        let event = try #require(module.widgetEvents.first { $0.title == "Lunch" })
        module.delete(AgendaMenuSubject(event))
        #expect(!module.widgetEvents.contains { $0.title == "Lunch" })
    }

    @Test func aSecondDeleteCommitsTheFirstAtOnce() async throws {
        let rig = await EditFixture.rig()
        let module = rig.module
        module.delete(try EditFixture.subject(module, "Lunch"))
        module.delete(try EditFixture.subject(module, "Send notes"))
        await module.settle()
        #expect(await rig.source.edits == [.deleteEvent(EditFixture.key("e3", hour: 12), .thisEvent)])
        #expect(module.agendaLine == .deleted(title: "Send notes"))
        #expect(rig.scheduler.pending.count == 1)
        rig.scheduler.fire()
        await module.settle()
        #expect(await rig.source.edits == [.deleteEvent(EditFixture.key("e3", hour: 12), .thisEvent), .deleteReminder("t1")])
    }

    @Test func aFailedDeleteRestoresTheRowWithAnErrorLine() async throws {
        let rig = await EditFixture.rig()
        let module = rig.module
        await rig.source.update { $0.failWrites = true }
        module.delete(try EditFixture.subject(module, "Lunch"))
        rig.scheduler.fire()
        await module.settle()
        #expect(shown(module, "Lunch"))
        #expect(module.agendaLine == .failed("Could not delete “Lunch”"))
        #expect(await rig.source.edits.isEmpty)
        // The error line goes after its own 5 s.
        rig.scheduler.fire()
        #expect(module.agendaLine == nil)
    }

    @Test func anItemAlreadyGoneCountsAsDeleted() async throws {
        let rig = await EditFixture.rig()
        let module = rig.module
        module.delete(try EditFixture.subject(module, "Lunch"))
        await rig.source.update { $0.eventList.removeAll { $0.title == "Lunch" } }
        rig.scheduler.fire()
        await module.settle()
        #expect(module.agendaLine == nil)
        #expect(!shown(module, "Lunch"))
    }

    @Test func aRepeatingEventAsksInTheRowAndCancelSendsNothing() async throws {
        let rig = await EditFixture.rig()
        let module = rig.module
        let sync = try EditFixture.subject(module, "Weekly sync")
        #expect(module.delete(sync) == nil)
        #expect(module.deleteSpanAskedID == sync.sourceID)
        #expect(shown(module, "Weekly sync"))
        #expect(module.agendaLine == nil)
        module.cancelDelete()
        #expect(module.deleteSpanAskedID == nil)
        module.visibilityChanged(.hidden)
        rig.scheduler.fire()
        await module.settle()
        #expect(await rig.source.edits.isEmpty)
    }

    @Test func allFutureEventsHidesTheLaterOccurrencesAndDeletesWithThatSpan() async throws {
        let rig = await EditFixture.rig()
        let module = rig.module
        let sync = try EditFixture.subject(module, "Weekly sync")
        module.delete(sync)
        module.delete(sync, span: .futureEvents)
        #expect(module.deleteSpanAskedID == nil)
        #expect(!shown(module, "Weekly sync"))
        module.select(CalendarFixture.date(12))
        #expect(!shown(module, "Weekly sync"))
        rig.scheduler.fire()
        await module.settle()
        #expect(await rig.source.edits == [.deleteEvent(EditFixture.key("r1", hour: 11), .futureEvents)])
    }

    @Test func thisEventHidesOnlyThatOccurrence() async throws {
        let rig = await EditFixture.rig()
        let module = rig.module
        module.delete(try EditFixture.subject(module, "Weekly sync"), span: .thisEvent)
        #expect(!shown(module, "Weekly sync"))
        module.select(CalendarFixture.date(12))
        #expect(shown(module, "Weekly sync"))
    }

    @Test func aNoDateTaskHidesFromTheNoDateList() async throws {
        let rig = await EditFixture.rig()
        let module = rig.module
        module.setExpanded(true)
        module.showList(.noDate)
        await module.settle()
        let row = try #require(module.undatedItems?.first { $0.title == "Someday" })
        module.delete(AgendaMenuSubject(row))
        #expect(module.undatedItems?.contains { $0.title == "Someday" } == false)
        rig.scheduler.fire()
        await module.settle()
        #expect(await rig.source.edits == [.deleteReminder("u1")])
    }

    /// A delete written as the panel closed fails unseen; its line waits for the panel.
    @Test func aDeleteThatFailsWhileHiddenSaysSoWhenShownAgain() async throws {
        let rig = await EditFixture.rig()
        let module = rig.module
        await rig.source.update { $0.failWrites = true }
        module.delete(try EditFixture.subject(module, "Lunch"))
        module.visibilityChanged(.hidden)
        await module.settle()
        rig.scheduler.fire()
        module.visibilityChanged(.full)
        await module.settle()
        #expect(module.agendaLine == .failed("Could not delete “Lunch”"))
        rig.scheduler.fire()
        #expect(module.agendaLine == nil)
    }

    @Test func aFailedTickSaysSo() async throws {
        let rig = await EditFixture.rig()
        await rig.source.update { $0.failWrites = true }
        await rig.module.toggle("t1")?.value
        #expect(rig.module.agendaLine == .failed("Could not update “Send notes”"))
    }
}

/// A pending (hidden) delete never peeks: its occurrence leaves reminder planning at once.
@MainActor
struct DeleteItemReminderTests {
    private static let start = CalendarFixture.date(5, 10, 30)

    private func rig() async -> ReminderFixture.Rig {
        let source = await CalendarFixture.source(eventList: [CalendarFixture.event("m1", "Standup", hour: 10).moved(to: Self.start)],
                                                  taskList: [])
        let rig = await ReminderFixture.rig(source, at: CalendarFixture.now)
        rig.module.visibilityChanged(.full)
        await rig.module.settle()
        return rig
    }

    @Test func aPendingDeleteDropsItsReminderAndUndoBringsItBack() async throws {
        let rig = await rig()
        let module = rig.module
        #expect(rig.scheduler.pending.map(\.delay) == [20 * 60])
        module.delete(try EditFixture.subject(module, "Standup"))
        // Only the undo line's expiry is left: no reminder wake for the hidden meeting.
        #expect(rig.scheduler.pending.map(\.delay) == [CalendarModule.undoLife])

        rig.clock.now = Self.start - 600
        rig.workspace.post(name: NSWorkspace.didWakeNotification, object: nil)
        await module.settle()
        #expect(rig.shell.peeks.isEmpty)

        module.undoDelete()
        #expect(rig.shell.peeks.map(\.text) == ["Standup in 10 min"])
    }

    @Test func aQueuedPeekIsWithdrawnWhenItsMeetingIsDeleted() async throws {
        let rig = await rig()
        let module = rig.module
        rig.clock.now = Self.start - 600
        rig.scheduler.fire()
        let soon = try #require(rig.shell.peeks.last)
        module.delete(try EditFixture.subject(module, "Standup"))
        #expect(rig.shell.withdrawn.contains(soon.key))
    }
}

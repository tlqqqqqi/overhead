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

/// A module for edit and delete tests: the keyboard shell, a hand-fired scheduler (the undo
/// line's 5 s), reminders off, shown in full and loaded.
enum EditFixture {
    struct Rig {
        let module: CalendarModule
        let shell: FakeKeyboardShell
        let scheduler: FakeCalendarScheduler
        let source: FakeCalendarSource
    }

    static let meeting = URL(string: "https://meet.google.com/abc-defg-hij")!

    static func repeating(_ id: String, _ title: String, day: Int = 5, hour: Int) -> CalendarEvent {
        var event = CalendarFixture.event(id, title, day: day, hour: hour)
        event.isRecurring = true
        return event
    }

    static func readOnly(_ id: String, _ title: String, hour: Int) -> CalendarEvent {
        var event = CalendarFixture.event(id, title, hour: hour)
        event.calendarID = "cal-ro"
        return event
    }

    static let events = [
        CalendarFixture.event("e1", "Standup", hour: 9, url: meeting),
        CalendarFixture.event("e2", "Review", hour: 14),
        CalendarFixture.event("e3", "Lunch", hour: 12, location: "Cafe"),
        repeating("r1", "Weekly sync", hour: 11),
        repeating("r1", "Weekly sync", day: 12, hour: 11),
        readOnly("h1", "Holiday", hour: 16),
    ]

    static let tasks = [
        CalendarFixture.task("t1", "Send notes"),
        CalendarFixture.task("t4", "Call back", hour: 16),
        CalendarFixture.task("ro", "Shared", list: "list-ro"),
        CalendarFixture.task("u1", "Someday", day: nil),
    ]

    @MainActor
    static func rig(events: [CalendarEvent] = events, tasks: [CalendarTask] = tasks,
                    visibility: ModuleVisibility = .full) async -> Rig {
        let source = await NewItemFixture.source()
        await source.update {
            $0.eventList = events
            $0.taskList = tasks
        }
        let scheduler = FakeCalendarScheduler()
        let module = CalendarModule(source: source, opener: FakeCalendarOpener(), wallClock: { CalendarFixture.now },
                                    calendar: CalendarFixture.calendar, notifications: NotificationCenter(),
                                    pasteboard: FakePasteboard(), defaults: ReminderFixture.defaults(on: false),
                                    scheduler: scheduler)
        let shell = FakeKeyboardShell()
        ReminderFixture.switchOff(shell.context.settings)
        module.attach(shell.context)
        module.visibilityChanged(visibility)
        await module.settle()
        return Rig(module: module, shell: shell, scheduler: scheduler, source: source)
    }

    @MainActor
    static func subject(_ module: CalendarModule, _ title: String) throws -> AgendaMenuSubject {
        AgendaMenuSubject(try #require(module.agenda.first { $0.title == title }))
    }

    static func key(_ id: String, day: Int = 5, hour: Int) -> OccurrenceKey {
        OccurrenceKey(eventID: id, occurrence: CalendarFixture.date(day, hour))
    }
}

/// Edit from the row menu: the New sheet filled from a fresh snapshot, Save sends the update.
@MainActor
struct EditItemModuleTests {
    @Test func editingAnEventFillsTheSheetFromAFreshSnapshotAndSaveSendsTheUpdate() async throws {
        let rig = await EditFixture.rig()
        let module = rig.module
        let subject = try EditFixture.subject(module, "Review")
        // Changed in Calendar since the tab loaded: the sheet shows the store's version.
        await rig.source.update { $0.eventList[1].title = "Design review" }

        #expect(module.beginEdit(subject))
        await module.settle()
        #expect(module.isComposing)
        let draft = try #require(module.newItemDraft)
        #expect(draft.editing == .event(EditFixture.key("e2", hour: 14), isRecurring: false))
        #expect(draft.kind == .event)
        #expect(draft.title == "Design review")
        #expect(draft.start == CalendarFixture.date(5, 14))
        #expect(draft.end == CalendarFixture.date(5, 15))
        #expect(draft.calendarID == "cal-1")
        #expect(module.isEditing)

        module.newItemDraft?.title = "Design review v2"
        module.newItemDraft?.duration = .minutes30
        let save = try #require(module.addNewItem())
        await save.value
        await module.settle()
        #expect(await rig.source.edits == [.updateEvent(
            EditFixture.key("e2", hour: 14),
            NewEvent(title: "Design review v2", start: CalendarFixture.date(5, 14), end: CalendarFixture.date(5, 14, 30),
                     isAllDay: false, calendarID: "cal-1", location: nil, url: nil),
            .thisEvent)])
        #expect(!module.isComposing)
        #expect(module.newItemDraft == nil)
        #expect(rig.shell.ends == [.ended])
        #expect(module.agenda.contains { $0.title == "Design review v2" })
        #expect(await rig.source.addedEvents.isEmpty)
    }

    @Test func anUntouchedLocationFieldKeepsTheEventsOwnLinkAndLocation() async throws {
        let rig = await EditFixture.rig()
        let module = rig.module
        #expect(module.beginEdit(try EditFixture.subject(module, "Standup")))
        await module.settle()
        #expect(module.newItemDraft?.location == EditFixture.meeting.absoluteString)
        module.newItemDraft?.title = "Daily standup"
        await module.addNewItem()?.value
        guard case .updateEvent(_, let changes, _) = await rig.source.edits.first else {
            Issue.record("no update")
            return
        }
        #expect(changes.url == EditFixture.meeting)
        #expect(changes.location == nil)

        #expect(module.beginEdit(try EditFixture.subject(module, "Lunch")))
        await module.settle()
        #expect(module.newItemDraft?.location == "Cafe")
        module.newItemDraft?.location = "https://meet.google.com/xyz-abcd-efg"
        await module.addNewItem()?.value
        guard case .updateEvent(_, let lunch, _) = await rig.source.edits.last else {
            Issue.record("no update")
            return
        }
        #expect(lunch.url == URL(string: "https://meet.google.com/xyz-abcd-efg"))
        #expect(lunch.location == nil)
    }

    @Test func anEventWhoseLengthIsNotAChoiceKeepsItsLengthUntilADurationIsPicked() async throws {
        var long = CalendarFixture.event("e9", "Workshop", hour: 13)
        long.end = CalendarFixture.date(5, 13, 50)
        let rig = await EditFixture.rig(events: [long])
        let module = rig.module
        #expect(module.beginEdit(try EditFixture.subject(module, "Workshop")))
        await module.settle()
        #expect(module.newItemDraft?.end == CalendarFixture.date(5, 13, 50))
        #expect(module.newItemDraft?.lengthTitle == "50 min")
        module.newItemDraft?.duration = .hour1
        #expect(module.newItemDraft?.end == CalendarFixture.date(5, 14))
    }

    @Test func editingATaskFillsItsDayAndListAndNoDateClearsTheDueDate() async throws {
        let rig = await EditFixture.rig()
        let module = rig.module
        #expect(module.beginEdit(try EditFixture.subject(module, "Send notes")))
        await module.settle()
        let draft = try #require(module.newItemDraft)
        #expect(draft.editing == .task("t1"))
        #expect(draft.kind == .task)
        #expect(draft.title == "Send notes")
        #expect(draft.taskDay == CalendarFixture.date(5))
        #expect(!draft.taskHasTime)
        #expect(draft.listID == "list-1")
        #expect(module.selectedNewItemChip == .today)

        module.chooseDay(.noDate)
        await module.addNewItem()?.value
        await module.settle()
        #expect(await rig.source.edits == [.updateReminder("t1", NewReminder(title: "Send notes", due: nil, listID: "list-1"))])
        #expect(!module.agenda.contains { $0.title == "Send notes" })
    }

    @Test func aTimedTaskKeepsItsTime() async throws {
        let rig = await EditFixture.rig()
        let module = rig.module
        #expect(module.beginEdit(try EditFixture.subject(module, "Call back")))
        await module.settle()
        #expect(module.newItemDraft?.taskHasTime == true)
        #expect(module.newItemDraft?.taskTime == CalendarFixture.date(5, 16))
        await module.addNewItem()?.value
        var comps = DateComponents(year: 2026, month: 12, day: 5, hour: 16, minute: 0)
        comps.timeZone = CalendarFixture.calendar.timeZone
        #expect(await rig.source.edits == [.updateReminder("t4", NewReminder(title: "Call back", due: DueDate(comps), listID: "list-1"))])
    }

    @Test func theKindIsFixedWhileEditing() async throws {
        let rig = await EditFixture.rig()
        let module = rig.module
        #expect(module.beginEdit(try EditFixture.subject(module, "Review")))
        await module.settle()
        module.beginNewItem(.task)
        #expect(module.newItemDraft?.kind == .event)
        #expect(module.newItemDraft?.editing != nil)
    }

    @Test(arguments: [EditSpan.thisEvent, .futureEvents])
    func aRepeatingEventAsksForTheSpanBeforeSaving(_ span: EditSpan) async throws {
        let rig = await EditFixture.rig()
        let module = rig.module
        #expect(module.beginEdit(try EditFixture.subject(module, "Weekly sync")))
        await module.settle()
        #expect(module.newItemDraft?.editing == .event(EditFixture.key("r1", hour: 11), isRecurring: true))
        module.newItemDraft?.title = "Weekly sync (moved)"

        #expect(module.addNewItem() == nil)
        #expect(module.saveSpanAsked)
        #expect(await rig.source.edits.isEmpty)

        let save = try #require(module.saveEdit(span: span))
        await save.value
        await module.settle()
        guard case .updateEvent(let key, let changes, let sent) = await rig.source.edits.first else {
            Issue.record("no update")
            return
        }
        #expect(key == EditFixture.key("r1", hour: 11))
        #expect(changes.title == "Weekly sync (moved)")
        #expect(sent == span)
        #expect(!module.saveSpanAsked)
        #expect(!module.isComposing)
    }

    @Test func cancellingTheSpanChoiceSendsNothingAndKeepsTheSheet() async throws {
        let rig = await EditFixture.rig()
        let module = rig.module
        #expect(module.beginEdit(try EditFixture.subject(module, "Weekly sync")))
        await module.settle()
        module.newItemDraft?.title = "Moved"
        #expect(module.addNewItem() == nil)
        module.cancelSpanChoice()
        #expect(!module.saveSpanAsked)
        #expect(module.isComposing)
        #expect(module.newItemDraft?.title == "Moved")
        #expect(await rig.source.edits.isEmpty)
        // Esc while asking closes the question first, not the sheet.
        #expect(module.addNewItem() == nil)
        module.cancelNewItem()
        #expect(!module.saveSpanAsked)
        #expect(module.isComposing)
    }

    @Test func aSingleEventNeverAsksForTheSpan() async throws {
        let rig = await EditFixture.rig()
        #expect(rig.module.saveEdit(span: .thisEvent) == nil)
        #expect(rig.module.beginEdit(try EditFixture.subject(rig.module, "Review")))
        await rig.module.settle()
        #expect(rig.module.addNewItem() != nil)
        #expect(!rig.module.saveSpanAsked)
    }

    @Test func aFailedEditKeepsTheDraftAndTheSheetWithTheErrorInline() async throws {
        let rig = await EditFixture.rig()
        let module = rig.module
        #expect(module.beginEdit(try EditFixture.subject(module, "Review")))
        await module.settle()
        module.newItemDraft?.title = "Renamed"
        await rig.source.update { $0.failWrites = true }
        await module.addNewItem()?.value
        #expect(module.isComposing)
        #expect(module.newItemDraft?.title == "Renamed")
        #expect(module.newItemDraft?.editing != nil)
        #expect(module.newItemError == "Could not save to Calendar")
        #expect(rig.shell.ends == [])
        #expect(!module.writeInFlight)
    }

    @Test func oneWriteInFlightForEdits() async throws {
        let rig = await EditFixture.rig()
        let module = rig.module
        #expect(module.beginEdit(try EditFixture.subject(module, "Review")))
        await module.settle()
        await rig.source.update { $0.holdWrites = true }
        let save = try #require(module.addNewItem())
        await spin { await rig.source.heldWriteCount == 1 }
        #expect(module.writeInFlight)
        #expect(module.addNewItem() == nil)
        await rig.source.releaseWrites()
        await save.value
        #expect(await rig.source.edits.count == 1)
    }

    @Test func anItemGoneSinceTheTabLoadedClosesTheSheetWithALine() async throws {
        let rig = await EditFixture.rig()
        let module = rig.module
        let subject = try EditFixture.subject(module, "Review")
        await rig.source.update { $0.eventList.remove(at: 1) }
        #expect(module.beginEdit(subject))
        await module.settle()
        #expect(!module.isComposing)
        #expect(module.newItemDraft == nil)
        #expect(rig.shell.active == nil)
        #expect(module.agendaLine == .failed("“Review” is no longer there"))
    }

    @Test func anInvoluntaryCloseKeepsTheEditForTheSameItemButPlusStartsFresh() async throws {
        let rig = await EditFixture.rig()
        let module = rig.module
        let subject = try EditFixture.subject(module, "Review")
        #expect(module.beginEdit(subject))
        await module.settle()
        module.newItemDraft?.title = "Half edited"
        rig.shell.end(.resignedKey)
        #expect(!module.isComposing)
        #expect(module.beginEdit(subject))
        await module.settle()
        #expect(module.newItemDraft?.title == "Half edited")
        rig.shell.end(.resignedKey)
        #expect(module.beginNewItem())
        #expect(module.newItemDraft?.editing == nil)
        #expect(module.newItemDraft?.title == "")
    }

    @Test func withoutAKeyboardSessionEditDoesNothing() async throws {
        let rig = await EditFixture.rig()
        rig.shell.refuses = true
        #expect(!rig.module.beginEdit(try EditFixture.subject(rig.module, "Review")))
        await rig.module.settle()
        #expect(!rig.module.isComposing)
        #expect(rig.module.newItemDraft == nil)
    }

    @Test func aWidgetEditSwitchesToTheTabFirst() async throws {
        let rig = await EditFixture.rig(visibility: .glance)
        let module = rig.module
        let event = try #require(module.widgetEvents.first { $0.title == "Lunch" })
        module.perform(.edit, on: AgendaMenuSubject(event))
        await module.settle()
        #expect(rig.shell.log == ["show:calendar", "keyboard"])
        #expect(module.newItemDraft?.title == "Lunch")

        module.cancelNewItem()
        let task = try #require(module.widgetTasks.first { $0.title == "Send notes" })
        module.perform(.edit, on: AgendaMenuSubject(task, inWidget: true))
        await module.settle()
        #expect(rig.shell.log == ["show:calendar", "keyboard", "show:calendar", "keyboard"])
        #expect(module.newItemDraft?.editing == .task("t1"))
    }
}

/// The row menu gains Edit and Delete, both disabled on a read-only calendar or list.
@MainActor
struct EditItemMenuTests {
    @Test func editAndDeleteComeLastAndFollowWritability() async throws {
        let rig = await EditFixture.rig()
        let module = rig.module
        let standup = module.menuEntries(for: try EditFixture.subject(module, "Standup"))
        #expect(standup.map(\.action) == [.open(.calendar), .copyTitle, .copyLink(EditFixture.meeting), .edit, .delete])
        #expect(standup.suffix(2).map(\.title) == ["Edit…", "Delete"])
        #expect(standup.allSatisfy { $0.enabled })

        let task = module.menuEntries(for: try EditFixture.subject(module, "Send notes"))
        #expect(task.suffix(2).map(\.action) == [.edit, .delete])
        #expect(task.suffix(2).allSatisfy { $0.enabled })

        for title in ["Holiday", "Shared"] {
            let entries = module.menuEntries(for: try EditFixture.subject(module, title))
            #expect(entries.suffix(2).map(\.action) == [.edit, .delete])
            #expect(entries.suffix(2).allSatisfy { !$0.enabled }, "\(title)")
        }
    }

    @Test func aReadOnlyItemIsNeitherEditedNorDeleted() async throws {
        let rig = await EditFixture.rig()
        let module = rig.module
        let holiday = try EditFixture.subject(module, "Holiday")
        #expect(!module.beginEdit(holiday))
        #expect(module.delete(holiday) == nil)
        #expect(module.agenda.contains { $0.title == "Holiday" })
        #expect(module.agendaLine == nil)
        #expect(!module.isComposing)
        #expect(rig.shell.sessions.isEmpty)
    }
}

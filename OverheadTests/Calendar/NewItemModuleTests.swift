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

/// Quick add through the module: the keyboard session, destinations, Add, Cancel and every way
/// the sheet closes.
@MainActor
struct NewItemModuleTests {
    @Test func withoutAKeyboardSessionTheSheetDoesNotOpen() async {
        let (module, shell) = await NewItemFixture.module(await NewItemFixture.source())
        shell.refuses = true
        #expect(!module.beginNewItem())
        #expect(!module.isComposing)
        #expect(module.newItemDraft == nil)
    }

    @Test func aDestinationsReadFromAClosedSheetDoesNotReachTheReopenedOne() async {
        let source = await NewItemFixture.source()
        let (module, _) = await NewItemFixture.module(source)
        await source.update { $0.holdReads = true }
        #expect(module.beginNewItem())
        await spin { await source.heldReadCount == 1 }
        module.cancelNewItem()
        let only = CalendarList(id: "cal-new", title: "New", color: CalendarFixture.blue, entity: .events, isWritable: true)
        await source.update {
            $0.holdReads = false
            $0.calendarList = [only]
            $0.defaultCalendarID = "cal-new"
        }
        #expect(module.beginNewItem())
        await spin { module.newItemDestinations?.calendars.map(\.id) == ["cal-new"] }
        await source.releaseReads()
        for _ in 0..<200 { await Task.yield() }
        await module.settle()
        #expect(module.newItemDestinations?.calendars.map(\.id) == ["cal-new"])
        #expect(module.newItemDraft?.calendarID == "cal-new")
    }

    @Test func plusTakesTheKeyboardAndOpensAnEventOnTheSourcesDefaultWritableCalendar() async {
        let (module, shell) = await NewItemFixture.module(await NewItemFixture.source())
        #expect(module.beginNewItem())
        #expect(module.isComposing)
        #expect(shell.active != nil)
        #expect(module.newItemDraft?.kind == .event)
        await module.settle()
        #expect(module.newItemDestinations?.calendars.map(\.id) == ["cal-1", "cal-2"])
        #expect(module.newItemDestinations?.lists.map(\.id) == ["list-1"])
        #expect(module.newItemDraft?.calendarID == "cal-2")
        #expect(module.newItemDraft?.listID == "list-1")
        #expect(module.newItemBlocker == .emptyTitle)
        #expect(module.addNewItem() == nil)
    }

    @Test func addSavesTheEventToTheChosenCalendarClosesEndsTheSessionAndRefreshes() async throws {
        let source = await NewItemFixture.source()
        let (module, shell) = await NewItemFixture.module(source)
        module.beginNewItem()
        await module.settle()
        module.newItemDraft?.title = " Lunch "
        module.newItemDraft?.calendarID = "cal-1"
        module.chooseDay(.tomorrow)
        let fetchesBefore = await source.eventFetches
        let save = try #require(module.addNewItem())
        await save.value
        await module.settle()
        let added = await source.addedEvents
        #expect(added == [NewEvent(title: "Lunch", start: CalendarFixture.date(6, 10), end: CalendarFixture.date(6, 10, 30),
                                   isAllDay: false, calendarID: "cal-1", location: nil, url: nil)])
        #expect(!module.isComposing)
        #expect(module.newItemDraft == nil)
        #expect(shell.ends == [.ended])
        #expect(await source.eventFetches > fetchesBefore)
        #expect(!module.writeInFlight)
    }

    @Test func addSavesATaskToTheChosenList() async throws {
        let lists = CalendarFixture.lists + [CalendarList(id: "list-2", title: "Home", color: CalendarFixture.red,
                                                          entity: .reminders, isWritable: true)]
        let source = await NewItemFixture.source(lists: lists)
        let (module, _) = await NewItemFixture.module(source)
        module.beginNewItem(.task)
        await module.settle()
        module.newItemDraft?.title = "Pay rent"
        module.newItemDraft?.listID = "list-2"
        module.chooseDay(.noDate)
        await module.addNewItem()?.value
        #expect(await source.addedReminders == [NewReminder(title: "Pay rent", due: nil, listID: "list-2")])
    }

    @Test func noWritableCalendarBlocksAddUntilTheTaskSwitch() async {
        let readOnly = [NewItemFixture.calendars[2]]
        let (module, _) = await NewItemFixture.module(await NewItemFixture.source(calendars: readOnly, defaultCalendar: "cal-ro"))
        module.beginNewItem()
        await module.settle()
        module.newItemDraft?.title = "Lunch"
        #expect(module.newItemDestinations?.calendars == [])
        #expect(module.newItemBlocker == .noWritableCalendar)
        #expect(module.addNewItem() == nil)
        module.newItemDraft?.kind = .task
        #expect(module.newItemBlocker == nil)
    }

    @Test func oneWriteInFlight() async throws {
        let source = await NewItemFixture.source()
        let (module, _) = await NewItemFixture.module(source)
        module.beginNewItem()
        await module.settle()
        module.newItemDraft?.title = "Lunch"
        await source.update { $0.holdWrites = true }
        let save = try #require(module.addNewItem())
        await spin { await source.heldWriteCount == 1 }
        #expect(module.writeInFlight)
        #expect(module.addNewItem() == nil)
        #expect(module.toggle("t1") == nil)
        await source.releaseWrites()
        await save.value
        #expect(await source.addedEvents.count == 1)
    }

    @Test func aFailedSaveKeepsTheDraftAndTheSheetWithTheErrorInline() async throws {
        let source = await NewItemFixture.source()
        let (module, shell) = await NewItemFixture.module(source)
        module.beginNewItem()
        await module.settle()
        module.newItemDraft?.title = "Lunch"
        await source.update { $0.failWrites = true }
        await module.addNewItem()?.value
        #expect(module.isComposing)
        #expect(module.newItemDraft?.title == "Lunch")
        #expect(module.newItemError == "Could not save to Calendar")
        #expect(shell.ends == [])
        #expect(shell.active != nil)
        #expect(!module.writeInFlight)
        // A retry that works clears the error and closes.
        await source.update { $0.failWrites = false }
        await module.addNewItem()?.value
        #expect(module.newItemError == nil)
        #expect(!module.isComposing)
    }

    @Test func cancelEndsTheSessionAndDropsTheDraft() async {
        let (module, shell) = await NewItemFixture.module(await NewItemFixture.source())
        module.beginNewItem()
        module.newItemDraft?.title = "Half typed"
        module.cancelNewItem()
        #expect(shell.ends == [.ended])
        #expect(!module.isComposing)
        #expect(module.newItemDraft == nil)
        module.beginNewItem()
        #expect(module.newItemDraft?.title == "")
    }

    @Test(arguments: [KeyboardSessionEnd.resignedKey, .sectionChanged, .panelHidden, .replaced])
    func anInvoluntaryEndClosesButKeepsTheDraftForTheNextPlus(_ reason: KeyboardSessionEnd) async {
        let (module, shell) = await NewItemFixture.module(await NewItemFixture.source())
        module.beginNewItem()
        module.newItemDraft?.title = "Half typed"
        module.chooseDay(.nextWeek)
        shell.end(reason)
        #expect(!module.isComposing)
        #expect(module.newItemDraft?.title == "Half typed")
        #expect(module.beginNewItem())
        #expect(module.isComposing)
        #expect(module.newItemDraft?.title == "Half typed")
        #expect(module.newItemDraft?.start == CalendarFixture.date(12, 10))
    }

    @Test func plusWhileOpenKeepsTheOneSession() async {
        let (module, shell) = await NewItemFixture.module(await NewItemFixture.source())
        module.beginNewItem()
        module.beginNewItem()
        #expect(shell.sessions.count == 1)
        #expect(module.isComposing)
    }

    @Test func aFreshDraftFromAChosenDayStartsOnThatDay() async {
        let (module, _) = await NewItemFixture.module(await NewItemFixture.source())
        module.select(CalendarFixture.date(9))
        module.beginNewItem()
        #expect(module.newItemDraft?.start == CalendarFixture.date(9, 10))
    }

    @Test func theWidgetsAddATaskSwitchesToTheTabThenOpensTheSheetInTaskMode() async {
        let source = await NewItemFixture.source()
        let module = CalendarModule(source: source, opener: FakeCalendarOpener(), wallClock: { CalendarFixture.now },
                                    calendar: CalendarFixture.calendar, notifications: NotificationCenter(),
                                    defaults: ReminderFixture.defaults(on: false))
        let shell = FakeKeyboardShell()
        ReminderFixture.switchOff(shell.context.settings)
        module.attach(shell.context)
        module.visibilityChanged(.glance)
        await module.settle()
        module.addTaskFromWidget()
        #expect(shell.log == ["show:calendar", "keyboard"])
        #expect(module.isComposing)
        #expect(module.newItemDraft?.kind == .task)
    }
}

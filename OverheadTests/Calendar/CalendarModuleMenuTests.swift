import Foundation
import Testing
@testable import Overhead

/// The right-click menu on agenda, No date and widget rows, through the module.
@MainActor
struct CalendarModuleMenuTests {
    private static let meeting = URL(string: "https://meet.google.com/abc-defg-hij")!
    private static let page = URL(string: "https://example.com/agenda")!

    private func loaded(_ opener: FakeCalendarOpener = FakeCalendarOpener(),
                        _ pasteboard: FakePasteboard = FakePasteboard()) async -> (CalendarModule, FakeCalendarSource) {
        let source = await CalendarFixture.source(eventList: [
            CalendarFixture.event("e1", "Standup", hour: 9, url: Self.meeting),
            CalendarFixture.event("e2", "Review", hour: 14, url: Self.page),
            CalendarFixture.event("e3", "Lunch", hour: 12),
        ], taskList: [
            CalendarFixture.task("t1", "Send notes"),
            CalendarFixture.task("t2", "Filed", done: true),
            CalendarFixture.task("ro", "Shared", list: "list-ro"),
        ])
        let (module, _) = await NewItemFixture.module(source, opener: opener, pasteboard: pasteboard)
        return (module, source)
    }

    private func item(_ module: CalendarModule, _ title: String) throws -> AgendaItem {
        try #require(module.agenda.first { $0.title == title })
    }

    @Test func anEventOffersOpenCopyTitleAndCopyLinkOnlyWithALink() async throws {
        let (module, _) = await loaded()
        let standup = AgendaMenuSubject(try item(module, "Standup"))
        #expect(module.menuEntries(for: standup).map(\.action) == [.open(.calendar), .copyTitle, .copyLink(Self.meeting), .edit, .delete])
        #expect(module.menuEntries(for: standup).map(\.title) == ["Open in Calendar", "Copy Title", "Copy Link", "Edit…", "Delete"])
        let review = AgendaMenuSubject(try item(module, "Review"))
        #expect(module.menuEntries(for: review).map(\.action) == [.open(.calendar), .copyTitle, .copyLink(Self.page), .edit, .delete])
        let lunch = AgendaMenuSubject(try item(module, "Lunch"))
        #expect(module.menuEntries(for: lunch).map(\.action) == [.open(.calendar), .copyTitle, .edit, .delete])
    }

    @Test func aTaskOffersOpenMarkDoneOrNotDoneAndCopyTitle() async throws {
        let (module, _) = await loaded()
        let open = module.menuEntries(for: AgendaMenuSubject(try item(module, "Send notes")))
        #expect(open.map(\.action) == [.open(.reminders), .setDone(true), .startTimer, .copyTitle, .edit, .delete])
        #expect(open.map(\.title) == ["Open in Reminders", "Mark as Done", "Start Timer (25 min)", "Copy Title", "Edit…", "Delete"])
        #expect(open.allSatisfy { $0.enabled })
        // A done task stays on today's agenda only while kept visible; tick it first.
        await module.toggle("t1")?.value
        let ticked = module.menuEntries(for: AgendaMenuSubject(try item(module, "Send notes")))
        #expect(ticked[1] == AgendaMenuEntry(action: .setDone(false), title: "Mark as Not Done", enabled: true))
        let readOnly = module.menuEntries(for: AgendaMenuSubject(try item(module, "Shared")))
        #expect(readOnly[1].enabled == false)
    }

    @Test func markAsDoneTicksAndAFailureReverts() async throws {
        let (module, source) = await loaded()
        let subject = AgendaMenuSubject(try item(module, "Send notes"))
        await module.perform(.setDone(true), on: subject)?.value
        #expect(await source.completions.map(\.0) == ["t1"])
        #expect(try item(module, "Send notes").done)

        await source.update { $0.failWrites = true }
        await module.perform(.setDone(false), on: AgendaMenuSubject(try item(module, "Send notes")))?.value
        #expect(try item(module, "Send notes").done)
        // A read-only task's entry does nothing.
        #expect(module.perform(.setDone(true), on: AgendaMenuSubject(try item(module, "Shared"))) == nil)
    }

    @Test func markingWhileAnotherWriteIsInFlightIsDisabledAndRefused() async throws {
        let (module, source) = await loaded()
        await source.update { $0.holdWrites = true }
        let held = module.toggle("t1")
        let shared = AgendaMenuSubject(try item(module, "Send notes"))
        #expect(module.menuEntries(for: shared)[1].enabled == false)
        await source.releaseWrites()
        await held?.value
    }

    @Test func openAndCopyActOnTheSystemSeams() async throws {
        let opener = FakeCalendarOpener()
        let pasteboard = FakePasteboard()
        let (module, _) = await loaded(opener, pasteboard)
        let standup = AgendaMenuSubject(try item(module, "Standup"))
        module.perform(.open(.calendar), on: standup)
        module.perform(.copyTitle, on: standup)
        module.perform(.copyLink(Self.meeting), on: standup)
        module.perform(.open(.reminders), on: AgendaMenuSubject(try item(module, "Send notes")))
        #expect(opener.apps == [.calendar, .reminders])
        #expect(pasteboard.copied == ["Standup", Self.meeting.absoluteString])
        #expect(opener.urls.isEmpty)
    }

    @Test func aWidgetEventCarriesItsLinkIntoTheMenu() async throws {
        let (module, _) = await loaded()
        let events = module.widgetEvents
        let standup = try #require(events.first { $0.title == "Review" })
        #expect(module.menuEntries(for: AgendaMenuSubject(standup)).map(\.action) == [.open(.calendar), .copyTitle, .copyLink(Self.page), .edit, .delete])
    }

    @Test func noDateRowsHaveTheTaskMenu() async throws {
        let source = await CalendarFixture.source(taskList: [CalendarFixture.task("u1", "Someday", day: nil)])
        let (module, _) = await NewItemFixture.module(source)
        module.setExpanded(true)
        module.showList(.noDate)
        await module.settle()
        let row = try #require(module.undatedItems?.first)
        #expect(module.menuEntries(for: AgendaMenuSubject(row)).map(\.action) == [.open(.reminders), .setDone(true), .startTimer, .copyTitle, .edit, .delete])
    }
}

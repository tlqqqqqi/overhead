import CoreGraphics
import Foundation
import SwiftUI
import Testing
@testable import Overhead

@MainActor
private final class FakeModule: NotchModule {
    let id: String
    var section: ModuleSection?
    var widgets: [ModuleWidget] = []
    var liveItems: [LiveItem] = []
    private(set) var context: ModuleContext?
    private(set) var visibilities: [ModuleVisibility] = []

    init(_ id: String, section: SectionID? = nil, size: CGSize = ShellLook.openSize, widgetWidth: CGFloat? = nil) {
        self.id = id
        self.section = section.map {
            ModuleSection(id: $0, title: id.capitalized, symbol: "circle", size: size) { AnyView(EmptyView()) }
        }
        self.widgets = widgetWidth.map { [ModuleWidget(id: id, title: id, width: $0) { AnyView(EmptyView()) }] } ?? []
    }

    func attach(_ context: ModuleContext) { self.context = context }
    func visibilityChanged(_ visibility: ModuleVisibility) { visibilities.append(visibility) }
}

@MainActor
struct ModuleHostTests {
    private final class Clock { var now: TimeInterval = 0 }
    private let camera = CGPoint(x: 735, y: 16)
    /// The host is held weakly by the contexts; tests that drop it keep it alive here.
    private static var hosts: [ModuleHost] = []

    private func make(_ modules: [any NotchModule]) -> (PanelController, ModuleHost, SchedulerSpy, Clock) {
        let clock = Clock()
        let scheduler = SchedulerSpy()
        let air = ScreenSnapshot(
            frame: CGRect(x: 0, y: 0, width: 1470, height: 956), safeAreaTop: 32,
            auxiliaryTopLeft: CGRect(x: 0, y: 924, width: 645.5, height: 32),
            auxiliaryTopRight: CGRect(x: 824.5, y: 924, width: 645.5, height: 32)
        )
        let controller = PanelController(
            panelHeight: 500, screens: { [air] }, clock: { clock.now },
            mouseLocation: { CGPoint(x: 10, y: 10) }, scheduler: scheduler, makePanel: { PanelSpy() }
        )
        controller.screensChanged()
        let host = ModuleHost(modules, controller: controller, clock: { clock.now })
        Self.hosts.append(host)
        return (controller, host, scheduler, clock)
    }

    private func open(_ controller: PanelController, _ scheduler: SchedulerSpy, _ clock: Clock) {
        controller.pointerMoved(to: camera)
        clock.now += 0.12
        scheduler.fire(until: clock.now)
    }

    @Test func homeComesFirstThenTheModulesSectionsInOrder() {
        let (controller, _, _, _) = make([
            FakeModule("music", section: .music), FakeModule("vpn"), FakeModule("timer", section: .timer),
        ])
        #expect(controller.sections.map(\.id) == [.home, .music, .timer])
        #expect(controller.selection.selected == .home)
    }

    @Test func aModuleWhoseSectionGoesLeavesThePill() {
        let music = FakeModule("music", section: .music)
        let (controller, _, _, _) = make([music, FakeModule("timer", section: .timer)])
        controller.select(.music)
        music.section = nil
        music.context?.changed()
        #expect(controller.sections.map(\.id) == [.home, .timer])
        #expect(controller.selection.selected == .timer)
    }

    @Test func severalLiveItemsFromOneModuleArePlacedAndTheUrgentOnePeeks() {
        let agents = FakeModule("agents")
        let (controller, _, _, _) = make([agents])
        agents.liveItems = [
            LiveItem(feature: LiveFeature(kind: .agentWorking), shoulder: ShoulderContent(lead: .symbol("terminal"))),
            LiveItem(
                feature: LiveFeature(kind: .agentApproval),
                shoulder: ShoulderContent(lead: .symbol("terminal.fill")),
                peek: PeekItem(key: "x", text: "Claude wants to run a command", symbol: "terminal.fill", tint: .blue)
            ),
        ]
        agents.context?.changed()
        #expect(controller.live.shoulders == .split(left: .agentApproval, right: .agentWorking))
        #expect(controller.shoulderContent[.agentWorking]?.lead == .symbol("terminal"))
        #expect(controller.shell.state == .peek(PeekItem(
            key: "live.agentApproval", text: "Claude wants to run a command", symbol: "terminal.fill", tint: .blue
        )))
    }

    @Test func aLiveItemThatGoesLeavesTheNotch() {
        let timer = FakeModule("timer")
        let (controller, _, _, _) = make([timer])
        timer.liveItems = [LiveItem(feature: LiveFeature(kind: .timer), shoulder: ShoulderContent(lead: .symbol("timer")))]
        timer.context?.changed()
        #expect(controller.live.shoulders == .single(.timer))
        timer.liveItems = []
        timer.context?.changed()
        #expect(controller.live == .empty)
    }

    @Test func aPeekOnlyEventReachesTheShell() {
        let music = FakeModule("music")
        let (controller, _, _, _) = make([music])
        music.context?.peek(PeekItem(key: "track", text: "Next song"))
        #expect(controller.shell.state == .peek(PeekItem(key: "track", text: "Next song")))
    }

    @Test func theHoverActionBelongsToItsOwnItem() {
        final class Counter { var count = 0 }
        let counter = Counter()
        let music = FakeModule("music")
        let (controller, _, _, _) = make([music])
        music.liveItems = [LiveItem(
            feature: LiveFeature(kind: .nowPlaying),
            shoulder: ShoulderContent(lead: .artwork(), trail: .waveform()),
            action: ShoulderAction(symbol: "pause.fill", label: "Pause") { counter.count += 1 }
        )]
        music.context?.changed()
        controller.pointerMoved(to: CGPoint(x: 824.5 + 20, y: 16))
        controller.performHoverAction()
        #expect(counter.count == 1)
        music.liveItems = []
        music.context?.changed()
        #expect(controller.shoulderActions.isEmpty)
    }

    @Test func theContextCarriesTheShellClock() {
        let music = FakeModule("music")
        let (_, _, _, clock) = make([music])
        clock.now = 42
        #expect(music.context?.now() == 42)
    }

    // MARK: Visibility

    @Test func modulesAreHiddenWhileThePanelIsClosed() {
        let music = FakeModule("music", section: .music, widgetWidth: 200)
        _ = make([music])
        #expect(music.visibilities.last == .hidden)
    }

    @Test func openingOnHomeShowsWidgetModulesAtAGlanceAndHidesTheRest() {
        let music = FakeModule("music", section: .music, widgetWidth: 200)
        let shelf = FakeModule("shelf", section: .shelf)
        let (controller, _, scheduler, clock) = make([music, shelf])
        open(controller, scheduler, clock)
        #expect(controller.shell.state == .open)
        #expect(music.visibilities.last == .glance)
        #expect(shelf.visibilities.last == .hidden)
    }

    @Test func selectingASectionShowsItInFullAndClosingHidesIt() {
        let music = FakeModule("music", section: .music, widgetWidth: 200)
        let shelf = FakeModule("shelf", section: .shelf)
        let (controller, _, scheduler, clock) = make([music, shelf])
        open(controller, scheduler, clock)
        controller.select(.shelf)
        #expect(shelf.visibilities.last == .full)
        #expect(music.visibilities.last == .hidden)
        controller.pointerMoved(to: nil)
        clock.now += 0.3
        scheduler.fire(until: clock.now)
        #expect(controller.shell.state == .closed)
        #expect(shelf.visibilities.last == .hidden)
    }

    @Test func visibilityIsReportedOnlyWhenItChanges() {
        let music = FakeModule("music", section: .music, widgetWidth: 200)
        let (controller, _, scheduler, clock) = make([music])
        open(controller, scheduler, clock)
        let count = music.visibilities.count
        music.context?.changed()
        #expect(music.visibilities.count == count)
    }

    @Test func aModuleCanHoldThePanelOpenOnItsSectionAndReleaseIt() {
        let shelf = FakeModule("shelf", section: .shelf)
        let (controller, _, scheduler, clock) = make([shelf])
        shelf.context?.holdPanelOpen(true, showing: .shelf)
        #expect(controller.shell.state == .open)
        #expect(controller.selection.selected == .shelf)
        #expect(shelf.visibilities.last == .full)
        // The pointer is nowhere near, yet nothing closes it while held.
        controller.pointerMoved(to: nil)
        clock.now += 5
        scheduler.fire(until: clock.now)
        #expect(controller.shell.state == .open)
        // Released: the usual close grace runs.
        shelf.context?.holdPanelOpen(false)
        clock.now += 0.3
        scheduler.fire(until: clock.now)
        #expect(controller.shell.state == .closed)
    }

    // MARK: Section size

    @Test func theOpenBodyTakesTheSelectedSectionsSize() {
        let system = FakeModule("system", section: .system, size: CGSize(width: 700, height: 360))
        let (controller, _, _, _) = make([system])
        controller.select(.system)
        #expect(controller.openSize == CGSize(width: 700, height: 360))
    }

    @Test func sectionSizesAreClamped() {
        let huge = FakeModule("system", section: .system, size: CGSize(width: 4000, height: 900))
        let tiny = FakeModule("timer", section: .timer, size: CGSize(width: 10, height: 10))
        let (controller, _, _, _) = make([huge, tiny])
        controller.select(.system)
        #expect(controller.openSize == ShellLook.openMaxSize)
        controller.select(.timer)
        #expect(controller.openSize == ShellLook.openMinSize)
    }

    @Test func hoverRegionsFollowTheSelectedSectionsSize() {
        let system = FakeModule("system", section: .system, size: CGSize(width: 700, height: 360))
        let (controller, _, scheduler, clock) = make([system])
        open(controller, scheduler, clock)
        controller.select(.system)
        // 300 pt down is inside a 360 pt body but below the default 200 pt one: it keeps the
        // shell open, so no close is pending.
        controller.pointerMoved(to: CGPoint(x: 735, y: 300))
        clock.now += 1
        scheduler.fire(until: clock.now)
        #expect(controller.shell.state == .open)
    }

    // MARK: Home

    @Test func aModuleCanPutSeveralWidgetsOnHome() throws {
        let calendar = FakeModule("calendar", section: .calendar)
        calendar.widgets = ["calendar", "tasks"].map { id in
            ModuleWidget(id: id, title: id, width: 150) { AnyView(EmptyView()) }
        }
        let (controller, _, scheduler, clock) = make([calendar])
        let home = try #require(controller.sections.first)
        #expect(home.size.width == 2 * HomeLayout.sidePadding + 150 + HomeLayout.dividerWidth + 150)
        open(controller, scheduler, clock)
        #expect(calendar.visibilities.last == .glance)
    }

    @Test func homeIsAsWideAsItsWidgets() throws {
        let (controller, _, _, _) = make([
            FakeModule("music", section: .music, widgetWidth: 240), FakeModule("timer", widgetWidth: 200),
        ])
        let home = try #require(controller.sections.first)
        #expect(home.id == .home)
        #expect(home.size.width == HomeLayout.place(
            offers: [("music", 240), ("timer", 200)], order: ModuleHost.defaultHomeOrder, maxWidth: ShellLook.openMaxSize.width
        ).width)
    }
}

@MainActor
struct HomeOrderTests {
    @Test func vpnComesLastSoItShowsOnlyWhenThereIsRoom() {
        #expect(ModuleHost.defaultHomeOrder.last == "vpn")
        #expect(ModuleHost.defaultHomeOrder.prefix(4) == ["music", "system", "timer", "calendar"])
    }
}

struct HomeLayoutTests {
    private let order = ["music", "system", "timer", "calendar"]

    @Test func widgetsFollowTheHomeOrderNotTheOrderOffered() {
        let result = HomeLayout.place(offers: [("timer", 200), ("music", 240)], order: order, maxWidth: 1040)
        #expect(result.ids == ["music", "timer"])
    }

    @Test func theRowIsAsWideAsItsWidgetsDividersAndPadding() {
        let result = HomeLayout.place(offers: [("music", 240), ("timer", 200)], order: order, maxWidth: 1040)
        #expect(result.width == 2 * HomeLayout.sidePadding + 240 + HomeLayout.dividerWidth + 200)
    }

    @Test func aMissingModuleLeavesNoGap() {
        let both = HomeLayout.place(offers: [("music", 240), ("calendar", 180)], order: order, maxWidth: 1040)
        #expect(both.ids == ["music", "calendar"])
        #expect(both.width == 2 * HomeLayout.sidePadding + 240 + HomeLayout.dividerWidth + 180)
    }

    @Test func whatDoesNotFitIsDroppedFromTheEnd() {
        let result = HomeLayout.place(
            offers: [("music", 400), ("system", 300), ("timer", 300), ("calendar", 100)], order: order, maxWidth: 1040
        )
        #expect(result.ids == ["music", "system"])
        #expect(result.width <= 1040)
    }

    @Test func widgetsOutsideTheListComeLast() {
        let result = HomeLayout.place(offers: [("shelf", 100), ("music", 240)], order: order, maxWidth: 1040)
        #expect(result.ids == ["music", "shelf"])
    }

    @Test func anEmptyHomeKeepsTheDefaultWidth() {
        let result = HomeLayout.place(offers: [], order: order, maxWidth: 1040)
        #expect(result.ids.isEmpty)
        #expect(result.width == ShellLook.openSize.width)
    }

    @Test func aNarrowRowIsNotNarrowerThanTheSmallestBody() {
        let result = HomeLayout.place(offers: [("timer", 100)], order: order, maxWidth: 1040)
        #expect(result.width == ShellLook.openMinSize.width)
    }

    // MARK: Empty slots

    @Test func slotsKeepTheirPlaceInTheRow() {
        let slots = [HomeSlot(position: 1, widgetID: "x"), HomeSlot(position: 3, widgetID: "y")]
        #expect(HomeLayout.row(widgets: ["a", "b", "c"], slots: slots) == [
            .widget("a"), .slot(slots[0]), .widget("b"), .slot(slots[1]), .widget("c"),
        ])
        // A slot past the widgets goes last; none at all is just the widgets.
        let late = HomeSlot(position: 9, widgetID: "z")
        #expect(HomeLayout.row(widgets: ["a"], slots: [late]) == [.widget("a"), .slot(late)])
        #expect(HomeLayout.row(widgets: ["a", "b"], slots: []) == [.widget("a"), .widget("b")])
    }

    @Test func slotsWidenTheRowButNeverPushAWidgetOut() {
        let placed = HomeLayout.place(offers: [("music", 300), ("timer", 300)], order: order, maxWidth: 1040)
        let slot = HomeSlot(position: 1, widgetID: "system")
        let withSlot = HomeLayout.withSlots(placed, slots: [(slot, 300)], maxWidth: 1040)
        #expect(withSlot.slots == [slot])
        #expect(withSlot.width == placed.width + HomeLayout.dividerWidth + 300)
        // A slot with no room is dropped, the widgets stay.
        let wide = HomeLayout.withSlots(placed, slots: [(slot, 600)], maxWidth: 1040)
        #expect(wide.slots.isEmpty)
        #expect(wide.width == placed.width)
        // Only slots left: the row is the slots.
        let empty = HomeLayout.place(offers: [], order: order, maxWidth: 1040)
        let alone = HomeLayout.withSlots(empty, slots: [(HomeSlot(position: 0, widgetID: "music"), 300)], maxWidth: 1040)
        #expect(alone.width == max(2 * HomeLayout.sidePadding + 300, ShellLook.openMinSize.width))
    }
}

@MainActor
struct ModuleRegistryTests {
    @Test func theModulesComeInPillOrder() {
        #expect(ModuleRegistry.all().map(\.id) == ["music", "system", "vpn", "calendar", "shelf", "timer", "weather", "bluetooth", "agents", "focus", "level"])
    }

    @Test func moduleIdsAndSectionIdsAreUnique() {
        let modules = ModuleRegistry.all()
        #expect(Set(modules.map(\.id)).count == modules.count)
        let sections = modules.compactMap { $0.section?.id }
        #expect(Set(sections).count == sections.count)
        #expect(!sections.contains(.home))
    }
}

@MainActor
struct ModuleHostKeyboardTests {
    @Test func aModulesKeyboardSessionReachesThePanelAndHearsWhyItEnded() throws {
        let scheduler = SchedulerSpy()
        var now: TimeInterval = 0
        let air = ScreenSnapshot(
            frame: CGRect(x: 0, y: 0, width: 1470, height: 956), safeAreaTop: 32,
            auxiliaryTopLeft: CGRect(x: 0, y: 924, width: 645.5, height: 32),
            auxiliaryTopRight: CGRect(x: 824.5, y: 924, width: 645.5, height: 32)
        )
        let panel = PanelSpy()
        let controller = PanelController(
            panelHeight: 500, screens: { [air] }, clock: { now },
            mouseLocation: { CGPoint(x: 10, y: 10) }, scheduler: scheduler, makePanel: { panel }
        )
        controller.screensChanged()
        let calendar = FakeModule("calendar", section: .calendar)
        let host = ModuleHost([calendar, FakeModule("timer", section: .timer)], controller: controller, clock: { now })
        controller.pointerMoved(to: CGPoint(x: 735, y: 16))
        now += 0.12
        scheduler.fire(until: now)
        controller.select(.calendar)

        var ends: [KeyboardSessionEnd] = []
        let context = try #require(calendar.context)
        let session = try #require(context.beginKeyboardSession { ends.append($0) })
        #expect(panel.isKey)
        controller.select(.timer)
        #expect(ends == [.sectionChanged])
        #expect(session.isActive == false)
        #expect(panel.allowsKey == false)

        // Timer's tab is shown now: Calendar may not take the keyboard from it.
        #expect(context.beginKeyboardSession { ends.append($0) } == nil)
        #expect(panel.allowsKey == false)
        #expect(panel.isKey == false)
        withExtendedLifetime(host) {}
    }
}

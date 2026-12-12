import CoreGraphics
import Foundation
import SwiftUI
import Testing
@testable import Overhead

/// Records the edit monitors the controller starts (Esc, clicks, app resign).
@MainActor
final class EditMonitorSpy: EditEventMonitoring {
    private(set) var starts = 0
    private(set) var stops = 0
    private var escape: (() -> Void)?
    private var mouseDown: ((CGPoint) -> Void)?
    private var resigned: (() -> Void)?
    var isRunning: Bool { escape != nil }

    func start(escape: @escaping () -> Void, mouseDown: @escaping (CGPoint) -> Void, appResigned: @escaping () -> Void) {
        starts += 1
        self.escape = escape
        self.mouseDown = mouseDown
        self.resigned = appResigned
    }

    func stop() {
        stops += 1
        escape = nil
        mouseDown = nil
        resigned = nil
    }

    func pressEscape() { escape?() }
    /// A click at a global AppKit point.
    func click(_ point: CGPoint) { mouseDown?(point) }
    func resignApp() { resigned?() }
}

@MainActor
private final class EditModule: NotchModule {
    let id: String
    var section: ModuleSection?
    var widgets: [ModuleWidget]

    init(_ id: String, section: SectionID?, widgetWidth: CGFloat = 120) {
        self.id = id
        self.section = section.map {
            ModuleSection(id: $0, title: id.capitalized, symbol: "circle") { AnyView(EmptyView()) }
        }
        widgets = [ModuleWidget(id: id, title: id.capitalized, width: widgetWidth) { AnyView(EmptyView()) }]
    }

    func attach(_ context: ModuleContext) {}
}

@MainActor
private final class ShellEditFixture {
    var now: TimeInterval = 100
    var screens: [ScreenSnapshot]
    var mouse = CGPoint(x: 735, y: 940)   // on the camera (global, AppKit)
    let scheduler = SchedulerSpy()
    let monitor = EditMonitorSpy()
    var panels: [PanelSpy] = []
    let settings = SettingsStore(backend: InMemorySettingsBackend())
    var changes: [EditChange] = []
    private(set) var controller: PanelController!
    private(set) var host: ModuleHost?

    static let air = ScreenSnapshot(
        frame: CGRect(x: 0, y: 0, width: 1470, height: 956), safeAreaTop: 32,
        auxiliaryTopLeft: CGRect(x: 0, y: 924, width: 645.5, height: 32),
        auxiliaryTopRight: CGRect(x: 824.5, y: 924, width: 645.5, height: 32)
    )
    /// Panel coordinates are top-left, 500 high, across the top of the 956 pt screen.
    static func global(_ local: CGPoint) -> CGPoint { CGPoint(x: local.x, y: 956 - local.y) }

    init(withHost: Bool = false, modules: [any NotchModule]? = nil) {
        screens = [Self.air]
        controller = PanelController(
            panelHeight: 500, screens: { [unowned self] in self.screens }, clock: { [unowned self] in self.now },
            mouseLocation: { [unowned self] in self.mouse }, scheduler: scheduler,
            makePanel: { [unowned self] in
                let panel = PanelSpy()
                self.panels.append(panel)
                return panel
            },
            editMonitor: monitor
        )
        controller.screensChanged()
        if withHost {
            host = ModuleHost(modules ?? [
                EditModule("music", section: .music), EditModule("system", section: .system),
                EditModule("timer", section: .timer),
            ], controller: controller, settings: settings, clock: { [unowned self] in self.now })
        } else {
            controller.setSections([SectionID.home, .music, .system, .timer].map {
                ModuleSection(id: $0, title: $0.rawValue, symbol: "circle") { AnyView(EmptyView()) }
            })
            controller.onEditChange = { [unowned self] in self.changes.append($0) }
        }
        open()
    }

    var panel: PanelSpy { panels.last! }

    func advance(by dt: TimeInterval) {
        now += dt
        scheduler.fire(until: now)
    }

    func open() {
        controller.pointerMoved(to: CGPoint(x: 735, y: 16))
        advance(by: 0.12)
    }

    func longPress(_ item: EditSession.Item = .tab(.music), index: Int? = 1) {
        controller.editPress(item, index: index, at: CGPoint(x: 40, y: 10))
        advance(by: EditSession.longPressDuration)
        controller.editRelease()
    }

    /// Moves the pointer away from every shape.
    func pointerAway() {
        mouse = CGPoint(x: 100, y: 500)
        controller.pointerMoved(to: nil)
    }
}

@MainActor
struct EditModeTests {
    @Test func aLongPressStartsEditingWithoutSwitchingTabs() {
        let f = ShellEditFixture()
        #expect(f.controller.shell.state == .open)
        f.controller.editPress(.tab(.music), index: 1, at: CGPoint(x: 40, y: 10))
        f.advance(by: 0.3)
        #expect(!f.controller.isEditing)
        f.advance(by: 0.2)
        #expect(f.controller.isEditing)
        f.controller.editRelease()
        #expect(f.controller.selection.selected == .home)
        #expect(f.monitor.isRunning)
        #expect(f.panel.isKey)
    }

    @Test func aQuickClickSelectsTheTab() {
        let f = ShellEditFixture()
        f.controller.editPress(.tab(.music), index: 1, at: CGPoint(x: 40, y: 10))
        f.advance(by: 0.2)
        f.controller.editRelease()
        #expect(f.controller.selection.selected == .music)
        #expect(!f.controller.isEditing)
        f.advance(by: 1)
        #expect(!f.controller.isEditing)
    }

    @Test func movingBeforeTheLongPressCancelsIt() {
        let f = ShellEditFixture()
        f.controller.editPress(.tab(.music), index: 1, at: CGPoint(x: 40, y: 10))
        f.controller.editMove(to: CGPoint(x: 80, y: 10))
        f.advance(by: 1)
        #expect(!f.controller.isEditing)
    }

    @Test func theGearMenuStartsEditing() {
        let f = ShellEditFixture()
        f.controller.beginEditing()
        #expect(f.controller.isEditing)
        #expect(f.monitor.isRunning)
    }

    @Test func doneEscapeAndAppResignEndIt() {
        let f = ShellEditFixture()
        f.longPress()
        f.controller.endEditing(.done)
        #expect(!f.controller.isEditing)
        #expect(!f.monitor.isRunning)
        #expect(!f.panel.isKey)
        #expect(!f.panel.allowsKey)

        f.controller.beginEditing()
        f.monitor.pressEscape()
        #expect(!f.controller.isEditing)
        #expect(!f.panel.isKey)

        f.controller.beginEditing()
        f.monitor.resignApp()
        #expect(!f.controller.isEditing)
    }

    @Test func anotherAppTakingTheKeyboardEndsIt() {
        let f = ShellEditFixture()
        f.controller.beginEditing()
        f.panel.loseKeyElsewhere()
        #expect(!f.controller.isEditing)
        #expect(!f.monitor.isRunning)
    }

    @Test func theScreenGoingEndsIt() {
        let f = ShellEditFixture()
        f.controller.beginEditing()
        f.screens = []
        f.controller.screensChanged()
        #expect(!f.controller.isEditing)
        #expect(!f.monitor.isRunning)
    }

    @Test func clicksInsideThePillAndFootprintKeepEditingAndOutsideEndsIt() throws {
        let f = ShellEditFixture()
        f.controller.beginEditing()
        let notch = try #require(f.controller.notchInPanel)
        let body = ShellLook.metrics(for: .open, notch: notch, openSize: f.controller.openSize).bodyFrame
        let pill = ShellLook.pillFrame(under: body, width: f.controller.pillWidth)
        f.monitor.click(ShellEditFixture.global(CGPoint(x: pill.midX, y: pill.midY)))
        #expect(f.controller.isEditing)
        // Home shows: its widgets are inside.
        f.monitor.click(ShellEditFixture.global(CGPoint(x: body.midX, y: body.midY)))
        #expect(f.controller.isEditing)
        // The + chooser below the pill, measured by the view, is inside too.
        let chooser = CGRect(x: pill.maxX - 20, y: pill.maxY + 6, width: 180, height: 60)
        f.controller.editFootprint = [.chooser: chooser]
        f.monitor.click(ShellEditFixture.global(CGPoint(x: chooser.midX, y: chooser.maxY - 4)))
        #expect(f.controller.isEditing)
        f.monitor.click(ShellEditFixture.global(CGPoint(x: 100, y: 300)))
        #expect(!f.controller.isEditing)
    }

    @Test func aClickOnAnotherTabsBodyEndsIt() throws {
        let f = ShellEditFixture()
        f.controller.select(.music)
        f.controller.beginEditing()
        let notch = try #require(f.controller.notchInPanel)
        let body = ShellLook.metrics(for: .open, notch: notch, openSize: f.controller.openSize).bodyFrame
        f.monitor.click(ShellEditFixture.global(CGPoint(x: body.midX, y: body.midY)))
        #expect(!f.controller.isEditing)
    }

    @Test func aClickOutsideTheChooserClosesIt() throws {
        let f = ShellEditFixture()
        f.controller.beginEditing()
        f.controller.toggleChooser(.tabs)
        #expect(f.controller.editChooser == .tabs)
        let notch = try #require(f.controller.notchInPanel)
        let body = ShellLook.metrics(for: .open, notch: notch, openSize: f.controller.openSize).bodyFrame
        f.monitor.click(ShellEditFixture.global(CGPoint(x: body.midX, y: body.midY)))
        #expect(f.controller.editChooser == nil)
        #expect(f.controller.isEditing)
    }

    @Test func editingHoldsThePanelOpenApartFromTheDragHold() {
        let f = ShellEditFixture()
        f.controller.beginEditing()
        f.pointerAway()
        f.advance(by: 2)
        #expect(f.controller.shell.state == .open)
        // A drag hold coming and going does not release the edit hold.
        f.controller.holdOpen(true)
        f.controller.holdOpen(false)
        f.advance(by: 2)
        #expect(f.controller.shell.state == .open)
        // Ending edit mode does not release a drag hold.
        f.controller.holdOpen(true)
        f.controller.endEditing(.done)
        f.advance(by: 2)
        #expect(f.controller.shell.state == .open)
        f.controller.holdOpen(false)
        f.advance(by: 1)
        #expect(f.controller.shell.state == .closed)
    }

    @Test func endingEditingWithThePointerAwayClosesAfterTheGrace() {
        let f = ShellEditFixture()
        f.controller.beginEditing()
        f.pointerAway()
        f.controller.endEditing(.done)
        f.advance(by: 1)
        #expect(f.controller.shell.state == .closed)
    }

    @Test func noKeyboardSessionWhileEditingAndEditingReplacesOne() {
        let f = ShellEditFixture()
        var ended: [KeyboardSessionEnd] = []
        let session = f.controller.beginKeyboardSession { ended.append($0) }
        #expect(session != nil)
        f.controller.beginEditing()
        #expect(ended == [.replaced])
        #expect(f.panel.isKey)
        #expect(f.controller.beginKeyboardSession { _ in } == nil)
    }

    @Test func aDropWritesTheNewTabOrder() {
        let f = ShellEditFixture()
        f.longPress()
        f.controller.editPress(.tab(.music), index: 1, at: CGPoint(x: 40, y: 10))
        f.controller.editMove(to: CGPoint(x: 90, y: 10))
        f.controller.editDragMoved(to: 3)
        #expect(f.controller.editPreviewTabs.map(\.id) == [.home, .system, .timer, .music])
        f.controller.editRelease()
        #expect(f.changes == [.tabOrder([.system, .timer, .music])])
        #expect(f.controller.isEditing)
    }

    @Test func aTabCannotBeDraggedBeforeHome() {
        let f = ShellEditFixture()
        f.controller.beginEditing()
        f.controller.editPress(.tab(.timer), index: 3, at: CGPoint(x: 40, y: 10))
        f.controller.editMove(to: CGPoint(x: 0, y: 10))
        f.controller.editDragMoved(to: 0)
        f.controller.editRelease()
        #expect(f.changes == [.tabOrder([.timer, .music, .system])])
    }

    @Test func moveEarlierAndLaterWriteTheOrder() {
        let f = ShellEditFixture()
        f.controller.moveTab(.system, by: -1)
        f.controller.moveTab(.music, by: -1)   // already first after Home
        f.controller.moveTab(.music, by: 1)
        #expect(f.changes == [.tabOrder([.system, .music, .timer]), .tabOrder([.system, .music, .timer])])
    }

    @Test func homeCannotBeRemovedOrMoved() {
        let f = ShellEditFixture()
        f.controller.beginEditing()
        f.controller.removeTab(.home)
        f.controller.moveTab(.home, by: 1)
        #expect(f.changes.isEmpty)
    }

    // MARK: Through the host into Settings

    /// Audit: a click that opens a hidden tab (the Agents tab for an approval) held the panel
    /// and released it at once, which dropped the tab again. The tab stays while the panel is
    /// open and goes once it has closed.
    @Test func aHiddenTabOpenedByAClickStaysUntilThePanelCloses() {
        let f = ShellEditFixture(withHost: true)
        f.controller.beginEditing()
        f.controller.removeTab(.system)
        f.controller.endEditing(.done)
        f.pointerAway()
        f.advance(by: 2)
        #expect(f.controller.shell.state != .open)
        f.controller.holdOpen(true, showing: .system)
        f.controller.holdOpen(false)
        #expect(f.controller.sections.map(\.id).contains(.system))
        #expect(f.controller.selection.selected == .system)
        f.advance(by: 2)
        #expect(f.controller.shell.state != .open)
        f.advance(by: 1)  // the close animation
        #expect(!f.controller.sections.map(\.id).contains(.system))
    }

    @Test func removingAndRestoringATabWritesSettings() {
        let f = ShellEditFixture(withHost: true)
        f.controller.beginEditing()
        f.controller.removeTab(.system)
        #expect(f.settings.isTabHidden(.system))
        #expect(f.controller.sections.map(\.id) == [.home, .music, .timer])
        #expect(f.controller.hiddenSections.map(\.id) == [.system])
        f.controller.restoreTab(.system)
        #expect(!f.settings.isTabHidden(.system))
        #expect(f.controller.sections.map(\.id) == [.home, .music, .system, .timer])
        #expect(f.controller.isEditing)
    }

    @Test func hidingTheSelectedTabSelectsHome() {
        let f = ShellEditFixture(withHost: true)
        f.controller.select(.system)
        f.controller.beginEditing()
        f.controller.removeTab(.system)
        #expect(f.controller.selection.selected == .home)
    }

    @Test func homeStaysPinnedThroughTheHost() {
        let f = ShellEditFixture(withHost: true)
        f.controller.removeTab(.home)
        #expect(f.controller.sections.first?.id == .home)
        #expect(f.settings.document.hiddenTabs.isEmpty)
    }

    @Test func aTabDropReachesSettings() {
        let f = ShellEditFixture(withHost: true)
        f.controller.beginEditing()
        f.controller.editPress(.tab(.music), index: 1, at: CGPoint(x: 40, y: 10))
        f.controller.editMove(to: CGPoint(x: 90, y: 10))
        f.controller.editDragMoved(to: 3)
        f.controller.editRelease()
        #expect(f.settings.tabs(available: [.music, .system, .timer]).shown == [.home, .system, .timer, .music])
        #expect(f.controller.sections.map(\.id) == [.home, .system, .timer, .music])
    }

    @Test func homeWidgetsHideRestoreAndReorderInSettings() {
        let f = ShellEditFixture(withHost: true)
        f.settings.setWidget("timer", hidden: false)
        #expect(f.controller.homeWidgets.map(\.id) == ["music", "system", "timer"])
        f.controller.beginEditing()
        f.controller.removeWidget("system")
        #expect(f.settings.home().hidden.contains("system"))
        #expect(f.controller.homeWidgets.map(\.id) == ["music", "timer"])
        #expect(f.controller.hiddenWidgets.map(\.id).contains("system"))
        f.controller.restoreWidget("system")
        #expect(f.controller.homeWidgets.map(\.id) == ["music", "system", "timer"])

        f.controller.editPress(.widget("system"), index: 1, at: CGPoint(x: 300, y: 80))
        f.controller.editMove(to: CGPoint(x: 100, y: 80))
        f.controller.editDragMoved(to: 0)
        #expect(f.controller.editPreviewWidgets == ["system", "music", "timer"])
        f.controller.editRelease()
        #expect(f.settings.home().shown == ["system", "music", "timer"])
        f.controller.moveWidget("system", by: 1)
        #expect(f.settings.home().shown == ["music", "system", "timer"])
    }

    /// Three 300 pt widgets fill Home (1040 pt at most); the default 400 pt calendar has no
    /// room, and the 200 pt "weather" is off Home.
    private func fullHome() -> ShellEditFixture {
        ShellEditFixture(withHost: true, modules: [
            EditModule("music", section: .music, widgetWidth: 300), EditModule("system", section: .system, widgetWidth: 300),
            EditModule("timer", section: .timer, widgetWidth: 300), EditModule("calendar", section: .calendar, widgetWidth: 400),
            EditModule("weather", section: nil, widgetWidth: 200),
        ])
    }

    @Test func widgetsWithNoRoomAreInTheAddListAndMarkedAsNotFitting() {
        let f = fullHome()
        f.controller.beginEditing()
        #expect(f.controller.homeWidgets.map(\.id) == ["music", "system", "timer"])
        let listed = Dictionary(uniqueKeysWithValues: f.controller.hiddenWidgets.map { ($0.id, $0.fits) })
        #expect(listed == ["calendar": false, "weather": false])
    }

    @Test func addingToAFullHomeChangesNothing() {
        let f = fullHome()
        f.controller.beginEditing()
        f.controller.restoreWidget("weather")
        #expect(f.settings.home().hidden.contains("weather"))
        #expect(f.controller.homeWidgets.map(\.id) == ["music", "system", "timer"])
        #expect(f.controller.editChooser == nil || f.controller.hiddenWidgets.contains { $0.id == "weather" })
    }

    @Test func anAddedWidgetAlwaysShowsOnHome() {
        let f = fullHome()
        f.controller.beginEditing()
        f.controller.removeWidget("system")
        let listed = Dictionary(uniqueKeysWithValues: f.controller.hiddenWidgets.map { ($0.id, $0.fits) })
        #expect(f.controller.homeWidgets.map(\.id) == ["music", "timer"])
        #expect(listed == ["system": true, "calendar": false, "weather": true])
        // Weather goes right after the shown widgets, ahead of calendar (configured, no room).
        f.controller.restoreWidget("weather")
        #expect(f.controller.homeWidgets.map(\.id) == ["music", "timer", "weather"])
        #expect(f.controller.hiddenWidgets.map { "\($0.id) \($0.fits)" }.sorted() == ["calendar false", "system false"])
    }

    // MARK: Empty slots

    /// Four 300 pt widgets: three fill Home (1010 pt), calendar has no room.
    private func fourWide() -> ShellEditFixture {
        ShellEditFixture(withHost: true, modules: [
            EditModule("music", section: .music, widgetWidth: 300), EditModule("system", section: .system, widgetWidth: 300),
            EditModule("timer", section: .timer, widgetWidth: 300), EditModule("calendar", section: .calendar, widgetWidth: 300),
        ])
    }

    private func homeWidth(_ f: ShellEditFixture) -> CGFloat? {
        f.controller.sections.first { $0.id == .home }?.size.width
    }

    @Test func removingAWidgetNeverBringsInOneThatHadNoRoom() {
        let f = fourWide()
        f.controller.beginEditing()
        #expect(f.controller.homeWidgets.map(\.id) == ["music", "system", "timer"])
        f.controller.removeWidget("system")
        #expect(f.controller.homeWidgets.map(\.id) == ["music", "timer"])
        #expect(f.settings.home().shown == ["music", "timer"])
        #expect(f.controller.hiddenWidgets.map(\.id).contains("calendar"))
    }

    @Test func aRemovedWidgetLeavesAnEmptySlotOfItsWidthWhileEditing() {
        let f = fourWide()
        f.controller.beginEditing()
        let before = homeWidth(f)
        f.controller.removeWidget("system")
        #expect(f.controller.homeSlots == [HomeSlot(position: 1, widgetID: "system")])
        #expect(homeWidth(f) == before)
        // A second removal leaves a second slot.
        f.controller.removeWidget("music")
        #expect(f.controller.homeSlots == [HomeSlot(position: 1, widgetID: "system"), HomeSlot(position: 0, widgetID: "music")])
        #expect(f.controller.homeWidgets.map(\.id) == ["timer"])
        #expect(homeWidth(f) == before)
    }

    @Test func aWidgetChosenFromASlotLandsInThatPlace() throws {
        let f = fourWide()
        f.controller.beginEditing()
        f.controller.removeWidget("system")
        let slot = try #require(f.controller.homeSlots.first)
        f.controller.openChooser(for: slot)
        #expect(f.controller.editChooser == .widgets)
        #expect(f.controller.hiddenWidgets.first { $0.id == "calendar" }?.fits == true)
        f.controller.restoreWidget("calendar")
        #expect(f.controller.homeWidgets.map(\.id) == ["music", "calendar", "timer"])
        #expect(f.controller.homeSlots.isEmpty)
        #expect(f.controller.editChooser == nil)
    }

    @Test func theRemovedWidgetComingBackFromThePlusTakesItsSlotBack() {
        let f = fourWide()
        f.controller.beginEditing()
        f.controller.removeWidget("system")
        f.controller.toggleChooser(.widgets)
        f.controller.restoreWidget("system")
        #expect(f.controller.homeWidgets.map(\.id) == ["music", "system", "timer"])
        #expect(f.controller.homeSlots.isEmpty)
    }

    @Test func doneClearsTheSlotsAndHomeShrinksToItsWidgets() {
        let f = fourWide()
        f.controller.beginEditing()
        f.controller.removeWidget("system")
        f.controller.removeWidget("timer")
        f.controller.endEditing(.done)
        #expect(f.controller.homeSlots.isEmpty)
        #expect(f.controller.homeWidgets.map(\.id) == ["music"])
        #expect(homeWidth(f) == max(2 * HomeLayout.sidePadding + 300, ShellLook.openMinSize.width))
        // The no-room widget still stays off Home.
        #expect(!f.settings.home().shown.contains("calendar"))
    }

    @Test func slotsOnlyAppearWhileEditing() {
        let f = fourWide()
        f.controller.removeWidget("system")
        #expect(f.controller.homeSlots.isEmpty)
    }

    @Test func theFootprintKeepsTheShellOpenUnderThePointer() throws {
        let notch = CGRect(x: 645.5, y: 0, width: 179, height: 32)
        let done = CGRect(x: 900, y: 220, width: 60, height: 28)
        let regions = ShellLook.regions(
            at: CGPoint(x: 930, y: 230), state: .open, notch: notch, pillWidth: 140, extra: [done]
        )
        #expect(regions == [.keepOpen])
        #expect(ShellLook.regions(at: CGPoint(x: 930, y: 230), state: .open, notch: notch, pillWidth: 140).isEmpty)
    }
}

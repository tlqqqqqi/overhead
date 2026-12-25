import CoreGraphics
import Foundation
import SwiftUI
import Testing
@testable import Overhead

@MainActor
private final class NoticeModule: NotchModule {
    let id: String
    var section: ModuleSection?
    var widgets: [ModuleWidget] = []
    var liveItems: [LiveItem] = []
    var notices: [Notice] = []
    private(set) var context: ModuleContext?
    private(set) var usage: [Bool] = []

    init(_ id: String, section: SectionID? = nil, widget: Bool = false) {
        self.id = id
        self.section = section.map {
            ModuleSection(id: $0, title: id, symbol: "circle") { AnyView(EmptyView()) }
        }
        if widget { widgets = [ModuleWidget(id: id, title: id, width: 200) { AnyView(EmptyView()) }] }
    }

    func attach(_ context: ModuleContext) { self.context = context }
    func usageChanged(_ inUse: Bool) { usage.append(inUse) }
}

@MainActor
struct NoticeGateTests {
    private final class Clock { var now: TimeInterval = 0 }
    private static var hosts: [ModuleHost] = []
    private let camera = CGPoint(x: 735, y: 16)

    private static let live = Notice(id: "agents.approval", title: "Approval", defaultOn: true, kind: .live)
    private static let peek = Notice(id: "agents.approval.peek", title: "Approval peek", defaultOn: true, kind: .peek)

    private func make(
        _ modules: [any NotchModule], settings: SettingsStore = SettingsStore(backend: InMemorySettingsBackend())
    ) -> (PanelController, ModuleHost, SchedulerSpy, Clock) {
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
        let host = ModuleHost(modules, controller: controller, settings: settings, clock: { clock.now })
        Self.hosts.append(host)
        return (controller, host, scheduler, clock)
    }

    private func approvalModule() -> NoticeModule {
        let module = NoticeModule("agents")
        module.notices = [Self.live, Self.peek]
        module.liveItems = [LiveItem(
            feature: LiveFeature(kind: .agentApproval),
            shoulder: ShoulderContent(lead: .symbol("terminal.fill")),
            peek: PeekItem(key: "x", text: "Claude wants to run a command", notice: Self.peek.id),
            notice: Self.live.id
        )]
        return module
    }

    private func isPeeking(_ controller: PanelController) -> Bool {
        if case .peek = controller.shell.state { true } else { false }
    }

    // MARK: Live x peek

    @Test(arguments: [(true, true), (true, false), (false, true), (false, false)])
    func liveAndPeekSwitchesAreIndependent(liveOn: Bool, peekOn: Bool) {
        let settings = SettingsStore(backend: InMemorySettingsBackend())
        settings.setNotice(Self.live.id, on: liveOn)
        settings.setNotice(Self.peek.id, on: peekOn)
        let module = approvalModule()
        let (controller, _, _, _) = make([module], settings: settings)
        module.context?.changed()
        #expect(controller.live.kind(in: .left) == (liveOn ? .agentApproval : nil))
        #expect(isPeeking(controller) == (liveOn && peekOn))
    }

    @Test func switchingTheLiveNoticeOffTakesTheItemAndItsPeekAway() {
        let settings = SettingsStore(backend: InMemorySettingsBackend())
        let module = approvalModule()
        let (controller, _, _, _) = make([module], settings: settings)
        #expect(isPeeking(controller))
        settings.setNotice(Self.live.id, on: false)
        #expect(controller.live == .empty)
        #expect(controller.shell.state == .closed)
    }

    @Test func theFallbackPeekOfAnUrgentItemFollowsTheLiveNotice() {
        let settings = SettingsStore(backend: InMemorySettingsBackend())
        let module = NoticeModule("system")
        module.notices = [Notice(id: "system.alert", title: "", defaultOn: true, kind: .live)]
        module.liveItems = [LiveItem(
            feature: LiveFeature(kind: .systemAlert), shoulder: ShoulderContent(lead: .symbol("cpu")), notice: "system.alert"
        )]
        let (controller, _, _, _) = make([module], settings: settings)
        #expect(isPeeking(controller))
        settings.setNotice("system.alert", on: false)
        #expect(controller.shell.state == .closed)
    }

    // MARK: Peeks and levels

    @Test func aPeekWithItsNoticeOffNeverShows() {
        let settings = SettingsStore(backend: InMemorySettingsBackend())
        settings.setNotice("timer.finished", on: false)
        let module = NoticeModule("timer")
        module.notices = [Notice(id: "timer.finished", title: "", defaultOn: true, kind: .peek)]
        let (controller, _, _, _) = make([module], settings: settings)
        module.context?.peek(PeekItem(key: "timer", text: "Done", notice: "timer.finished"))
        #expect(controller.shell.state == .closed)
    }

    @Test func aPeekWithoutANoticeIdBelongsToTheCatchAllAndShowsByDefault() {
        let settings = SettingsStore(backend: InMemorySettingsBackend())
        let module = NoticeModule("shelf")
        let (controller, host, _, _) = make([module], settings: settings)
        #expect(host.notices(of: module).map(\.id) == ["shelf.other"])
        module.context?.peek(PeekItem(key: "download", text: "Saved"))
        #expect(controller.shell.state == .peek(PeekItem(key: "download", text: "Saved")))
        settings.setNotice("shelf.other", on: false)
        #expect(controller.shell.state == .closed)
    }

    @Test func aQueuedPeekBehindAnotherLeavesTheQueueWhenSwitchedOff() {
        let settings = SettingsStore(backend: InMemorySettingsBackend())
        let module = NoticeModule("timer")
        module.notices = [
            Notice(id: "timer.finished", title: "", defaultOn: true, kind: .peek),
            Notice(id: "timer.other", title: "", defaultOn: true, kind: .peek),
        ]
        let (controller, _, scheduler, clock) = make([module], settings: settings)
        module.context?.peek(PeekItem(key: "a", text: "First", notice: "timer.other"))
        module.context?.peek(PeekItem(key: "b", text: "Second", notice: "timer.finished"))
        settings.setNotice("timer.finished", on: false)
        #expect(controller.shell.state == .peek(PeekItem(key: "a", text: "First", notice: "timer.other")))
        clock.now += 3.1
        scheduler.fire(until: clock.now)
        #expect(controller.shell.state == .closed)
    }

    @Test func theLevelStripHasItsSwitchAndLeavesWhenTurnedOff() {
        let settings = SettingsStore(backend: InMemorySettingsBackend())
        let module = NoticeModule("level")
        module.notices = [Notice(id: "level.volume", title: "", defaultOn: true, kind: .level)]
        let (controller, _, _, _) = make([module], settings: settings)
        module.context?.showLevel(LevelItem(kind: .volume, value: 0.5, notice: "level.volume"))
        #expect(controller.shell.state == .level(LevelItem(kind: .volume, value: 0.5, notice: "level.volume")))
        settings.setNotice("level.volume", on: false)
        #expect(controller.shell.state == .closed)
        module.context?.showLevel(LevelItem(kind: .volume, value: 0.6, notice: "level.volume"))
        #expect(controller.shell.state == .closed)
    }

    // MARK: In use

    @Test func everyModuleHearsItsUsageOnceAfterAttaching() {
        let used = NoticeModule("music", section: .music)
        let unused = NoticeModule("focus")
        unused.notices = [Notice(id: "focus.changed", title: "", defaultOn: false, kind: .peek)]
        _ = make([used, unused])
        #expect(used.usage == [true])
        #expect(unused.usage == [false])
    }

    @Test func aModuleIsNotInUseOnlyWhenTabWidgetsAndNoticesAreAllOff() {
        let settings = SettingsStore(backend: InMemorySettingsBackend())
        let module = NoticeModule("timer", section: .timer, widget: true)
        module.notices = [Notice(id: "timer.finished", title: "", defaultOn: true, kind: .peek)]
        let (_, host, _, _) = make([module], settings: settings)
        settings.setTab(.timer, hidden: true)
        settings.setWidget("timer", hidden: true)
        #expect(module.usage == [true])
        settings.setNotice("timer.finished", on: false)
        #expect(module.usage == [true, false])
        #expect(!host.isInUse(module))
        settings.setWidget("timer", hidden: false)
        #expect(module.usage == [true, false, true])
    }

    @Test func aWidgetThatDoesNotFitStillCountsAsInUse() {
        let settings = SettingsStore(backend: InMemorySettingsBackend())
        // Wide widgets: the last configured one does not fit Home's width.
        let modules = ["music", "system", "timer", "calendar", "vpn"].map { id -> NoticeModule in
            let module = NoticeModule(id, widget: true)
            module.widgets = [ModuleWidget(id: id, title: id, width: 300) { AnyView(EmptyView()) }]
            module.notices = [Notice(id: "\(id).x", title: "", defaultOn: false, kind: .peek)]
            return module
        }
        let (controller, host, scheduler, clock) = make(modules, settings: settings)
        controller.pointerMoved(to: camera)
        clock.now += 0.12
        scheduler.fire(until: clock.now)
        let vpn = modules.last!
        #expect(host.isInUse(vpn))
        #expect(vpn.usage == [true])
    }

    // MARK: Tabs and Home

    @Test func homeStaysWhenEveryWidgetIsHidden() {
        let settings = SettingsStore(backend: InMemorySettingsBackend())
        let module = NoticeModule("music", section: .music, widget: true)
        let (controller, _, _, _) = make([module], settings: settings)
        settings.setWidget("music", hidden: true)
        settings.setTab(.music, hidden: true)
        #expect(controller.sections.map(\.id) == [.home])
    }

    @Test func aHiddenTabLeavesThePillAndItsActionsOpenHome() {
        let settings = SettingsStore(backend: InMemorySettingsBackend())
        let timer = NoticeModule("timer", section: .timer)
        let music = NoticeModule("music", section: .music)
        let (controller, _, _, _) = make([music, timer], settings: settings)
        controller.select(.music)
        settings.setTab(.timer, hidden: true)
        #expect(controller.sections.map(\.id) == [.home, .music])
        #expect(controller.hiddenSections.map(\.id) == [.timer])
        timer.context?.showSection(.timer)
        #expect(controller.selection.selected == .home)
    }

    @Test func aHiddenTabsFinishPeekOpensHome() {
        let settings = SettingsStore(backend: InMemorySettingsBackend())
        let timer = NoticeModule("timer", section: .timer)
        let (controller, _, scheduler, clock) = make([NoticeModule("music", section: .music), timer], settings: settings)
        settings.setTab(.timer, hidden: true)
        timer.context?.peek(PeekItem(key: "timer", text: "Done", section: .timer))
        controller.pointerMoved(to: camera)
        clock.now += 0.12
        scheduler.fire(until: clock.now)
        #expect(controller.shell.state == .open)
        #expect(controller.selection.selected == .home)
    }

    @Test func aHoldOnAHiddenTabShowsItWhileHeld() {
        let settings = SettingsStore(backend: InMemorySettingsBackend())
        let shelf = NoticeModule("shelf", section: .shelf)
        let (controller, _, _, _) = make([NoticeModule("music", section: .music), shelf], settings: settings)
        settings.setTab(.shelf, hidden: true)
        shelf.context?.holdPanelOpen(true, showing: .shelf)
        #expect(controller.selection.selected == .shelf)
        shelf.context?.holdPanelOpen(false)
        // Released, it stays while the panel is open; it goes once the panel has closed
        // (EditModeTests.aHiddenTabOpenedByAClickStaysUntilThePanelCloses).
        #expect(controller.sections.map(\.id) == [.home, .music, .shelf])
    }

    @Test func tabsFollowTheConfiguredOrder() {
        let settings = SettingsStore(backend: InMemorySettingsBackend())
        settings.setTabOrder([.home, .timer, .music])
        let (controller, _, _, _) = make(
            [NoticeModule("music", section: .music), NoticeModule("timer", section: .timer)], settings: settings
        )
        #expect(controller.sections.map(\.id) == [.home, .timer, .music])
    }

    // MARK: Focus, end to end

    @Test func focusIsOffByDefaultThenOnOffOnWithoutRelaunch() {
        let settings = SettingsStore(backend: InMemorySettingsBackend())
        let watcher = GateFocusWatcher()
        watcher.files = (FocusFixtures.assertions([]), FocusFixtures.configurations)
        let focus = FocusModule(watcher: watcher)
        let (controller, _, scheduler, clock) = make([focus], settings: settings)
        #expect(!watcher.isWatching)

        // On: a silent baseline, then changes peek.
        watcher.files = (FocusFixtures.assertions([("com.apple.focus.work", 1)]), FocusFixtures.configurations)
        settings.setNotice(FocusModule.changedNotice.id, on: true)
        #expect(watcher.isWatching)
        #expect(controller.shell.state == .closed)
        watcher.write([])
        #expect(isPeeking(controller))
        clock.now += 3.1
        scheduler.fire(until: clock.now)

        // Off: nothing is watched and nothing peeks.
        settings.setNotice(FocusModule.changedNotice.id, on: false)
        #expect(!watcher.isWatching)
        watcher.write([("com.apple.focus.work", 2)])
        #expect(controller.shell.state == .closed)

        // On again: one watcher callback, baseline silent.
        settings.setNotice(FocusModule.changedNotice.id, on: true)
        #expect(watcher.starts == 2)
        #expect(controller.shell.state == .closed)
        watcher.write([])
        #expect(isPeeking(controller))
    }
}

@MainActor
private final class GateFocusWatcher: FocusWatching {
    var files: (assertions: Data, configurations: Data)?
    private var onChange: (@MainActor () -> Void)?
    private(set) var starts = 0
    func read() -> (assertions: Data, configurations: Data)? { files }
    func start(_ onChange: @escaping @MainActor () -> Void) {
        starts += 1
        self.onChange = onChange
    }
    func stop() { onChange = nil }
    var isWatching: Bool { onChange != nil }
    func write(_ modes: [(String, Double)]) {
        files = (FocusFixtures.assertions(modes), FocusFixtures.configurations)
        onChange?()
    }
}

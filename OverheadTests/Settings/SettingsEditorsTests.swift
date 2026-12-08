import Foundation
import SwiftUI
import Testing
@testable import Overhead

/// A stand-in for the module host: a fixed list of modules and who is in use.
@MainActor
final class FakeSettingsCatalogue: SettingsCatalogue {
    var settingsModules: [SettingsModule]
    var notInUse: Set<String> = []

    init(_ modules: [SettingsModule]) { settingsModules = modules }

    func isInUse(moduleID: String) -> Bool { !notInUse.contains(moduleID) }

    static func standard() -> FakeSettingsCatalogue {
        FakeSettingsCatalogue([
            module("music", tab: .music, notices: [Notice.catchAll(for: "music")]),
            module("system", tab: .system, notices: [Notice.catchAll(for: "system")]),
            module("vpn", tab: .vpn, notices: [Notice.catchAll(for: "vpn")]),
            module("timer", tab: .timer, notices: [
                Notice(id: "timer.live", title: "Running timer and stopwatch", defaultOn: true, kind: .live),
                Notice(id: "timer.finished", title: "Timer finished", defaultOn: true, kind: .peek),
            ]),
            module("focus", tab: nil, notices: [
                Notice(id: "focus.changed", title: "Focus turned on or off", defaultOn: false, kind: .peek),
            ]),
        ])
    }

    static func module(_ id: String, tab: SectionID?, notices: [Notice]) -> SettingsModule {
        let look = ModuleAppearance.of(id)
        return SettingsModule(id: id, name: look.name, symbol: look.symbol, hue: look.hue, tab: tab, notices: notices, content: nil)
    }
}

@MainActor
struct SettingsEditorsTests {
    private func store() -> SettingsStore { SettingsStore(backend: InMemorySettingsBackend()) }

    // MARK: Tabs

    @Test func tabsListHomePinnedFirstThenModuleTabsWithVPNCalledConnection() {
        let editor = TabsEditor(store: store(), catalogue: FakeSettingsCatalogue.standard())
        #expect(editor.rows.map(\.id) == [.home, .music, .system, .vpn, .timer])
        #expect(editor.rows.map(\.title) == ["Home", "Music", "System", "Connection", "Timer"])
        #expect(editor.rows[0].isPinned)
        #expect(editor.rows.allSatisfy { $0.isShown })
    }

    @Test func unticksATabHidesItInTheStoreAndKeepsItsPlace() {
        let settings = store()
        let editor = TabsEditor(store: settings, catalogue: FakeSettingsCatalogue.standard())
        editor.setShown(.system, false)
        #expect(settings.isTabHidden(.system))
        #expect(editor.rows.map(\.id) == [.home, .music, .system, .vpn, .timer])
        #expect(editor.rows[2].isShown == false)
        editor.setShown(.system, true)
        #expect(!settings.isTabHidden(.system))
    }

    @Test func homeCannotBeUntickedOrMoved() {
        let settings = store()
        let editor = TabsEditor(store: settings, catalogue: FakeSettingsCatalogue.standard())
        editor.setShown(.home, false)
        editor.move(fromOffsets: IndexSet(integer: 0), toOffset: 3)
        editor.move(fromOffsets: IndexSet(integer: 2), toOffset: 0)
        #expect(editor.rows.first?.id == .home)
        #expect(editor.rows.first?.isShown == true)
        #expect(editor.rows.map(\.id) == [.home, .system, .music, .vpn, .timer])
    }

    @Test func aDragReorderWritesTheStoreAndThePillOrder() {
        let settings = store()
        let editor = TabsEditor(store: settings, catalogue: FakeSettingsCatalogue.standard())
        editor.setShown(.vpn, false)
        editor.move(fromOffsets: IndexSet(integer: 4), toOffset: 1)
        #expect(editor.rows.map(\.id) == [.home, .timer, .music, .system, .vpn])
        let pill = settings.tabs(available: [.music, .system, .vpn, .timer])
        #expect(pill.shown == [.home, .timer, .music, .system])
        #expect(pill.hidden == [.vpn])
    }

    @Test func moveEarlierAndLaterStepOnePlaceAndStopAtTheEnds() {
        let settings = store()
        let editor = TabsEditor(store: settings, catalogue: FakeSettingsCatalogue.standard())
        #expect(!editor.canMoveEarlier(.music))
        #expect(!editor.canMoveLater(.timer))
        #expect(!editor.canMoveEarlier(.home) && !editor.canMoveLater(.home))
        editor.moveLater(.music)
        #expect(editor.rows.map(\.id) == [.home, .system, .music, .vpn, .timer])
        editor.moveEarlier(.timer)
        #expect(editor.rows.map(\.id) == [.home, .system, .music, .timer, .vpn])
        editor.moveEarlier(.system)
        #expect(editor.rows.map(\.id) == [.home, .system, .music, .timer, .vpn])
        #expect(settings.tabs(available: [.music, .system, .vpn, .timer]).shown == [.home, .system, .music, .timer, .vpn])
    }

    // MARK: Home widgets

    private func homeStore() -> SettingsStore {
        let settings = store()
        settings.homeCatalogue = [
            HomeWidgetInfo(id: "music", owner: "music", title: "Music", defaultIncluded: true),
            HomeWidgetInfo(id: "system", owner: "system", title: "CPU and Memory", defaultIncluded: true),
            HomeWidgetInfo(id: "timer", owner: "timer", title: "Timer", defaultIncluded: true),
            HomeWidgetInfo(id: "shelf", owner: "shelf", title: "Shelf", defaultIncluded: false),
        ]
        return settings
    }

    @Test func homeWidgetsListShownInOrderThenHiddenWithTheirOwner() {
        let editor = HomeEditor(store: homeStore(), catalogue: FakeSettingsCatalogue.standard())
        #expect(editor.rows.map(\.id) == ["music", "system", "timer", "shelf"])
        #expect(editor.rows.map(\.isShown) == [true, true, true, false])
        #expect(editor.rows[1].title == "CPU and Memory")
        #expect(editor.rows[1].owner == "System")
        #expect(editor.rows[3].owner == "Shelf")
    }

    @Test func tickingAndUntickingAWidgetWritesTheStore() {
        let settings = homeStore()
        let editor = HomeEditor(store: settings, catalogue: FakeSettingsCatalogue.standard())
        editor.setShown("system", false)
        #expect(settings.home().shown == ["music", "timer"])
        editor.setShown("shelf", true)
        #expect(settings.home().shown == ["music", "timer", "shelf"])
        #expect(editor.rows.map(\.isShown) == [true, true, true, false])
        #expect(editor.rows.map(\.id) == ["music", "timer", "shelf", "system"])
    }

    @Test func reorderingWidgetsWritesHomesOrder() {
        let settings = homeStore()
        let editor = HomeEditor(store: settings, catalogue: FakeSettingsCatalogue.standard())
        editor.move(fromOffsets: IndexSet(integer: 2), toOffset: 0)
        #expect(settings.home().shown == ["timer", "music", "system"])
        editor.moveLater("timer")
        #expect(settings.home().shown == ["music", "timer", "system"])
        editor.moveEarlier("system")
        #expect(settings.home().shown == ["music", "system", "timer"])
        #expect(!editor.canMoveEarlier("music"))
        #expect(!editor.canMoveLater("shelf"))
    }

    /// Widths that overflow Home's widest body (1040 pt with 2 x 30 pt padding and 25 pt dividers):
    /// music + system fit (785 pt), a third 300 pt widget does not.
    private func wideHomeStore() -> SettingsStore {
        let settings = store()
        settings.homeCatalogue = [
            HomeWidgetInfo(id: "music", owner: "music", title: "Music", defaultIncluded: true, width: 400),
            HomeWidgetInfo(id: "system", owner: "system", title: "CPU and Memory", defaultIncluded: true, width: 300),
            HomeWidgetInfo(id: "timer", owner: "timer", title: "Timer", defaultIncluded: true, width: 300),
            HomeWidgetInfo(id: "shelf", owner: "shelf", title: "Shelf", defaultIncluded: false, width: 300),
        ]
        return settings
    }

    @Test func aShownWidgetPastHomesWidthIsTaggedNoRoom() {
        let editor = HomeEditor(store: wideHomeStore(), catalogue: FakeSettingsCatalogue.standard())
        #expect(editor.rows.map(\.id) == ["music", "system", "timer", "shelf"])
        #expect(editor.rows.map(\.noRoom) == [false, false, true, false])
    }

    @Test func theNoRoomTagFollowsReorder() {
        let editor = HomeEditor(store: wideHomeStore(), catalogue: FakeSettingsCatalogue.standard())
        editor.move(fromOffsets: IndexSet(integer: 2), toOffset: 0)
        #expect(editor.rows.map(\.id) == ["timer", "music", "system", "shelf"])
        #expect(editor.rows.map(\.noRoom) == [false, false, true, false])
    }

    @Test func theNoRoomTagFollowsEnableAndDisable() {
        let editor = HomeEditor(store: wideHomeStore(), catalogue: FakeSettingsCatalogue.standard())
        editor.setShown("music", false)
        #expect(editor.rows.allSatisfy { !$0.noRoom })
        editor.setShown("shelf", true)
        // system 300 + timer 300 + shelf 300 with two dividers and padding: 1010 pt, fits.
        #expect(editor.rows.allSatisfy { !$0.noRoom })
        editor.setShown("music", true)
        // Music keeps its first place, so the last two no longer fit.
        #expect(editor.rows.filter(\.noRoom).map(\.id) == ["timer", "shelf"])
    }

    @Test func aWidgetWithoutAKnownWidthIsNeverTagged() {
        let editor = HomeEditor(store: homeStore(), catalogue: FakeSettingsCatalogue.standard())
        #expect(editor.rows.allSatisfy { !$0.noRoom })
    }

    // MARK: Notices

    @Test func noticesAreGroupedByModuleAndSwitchesWriteTheStore() {
        let settings = store()
        let editor = NoticesEditor(store: settings, catalogue: FakeSettingsCatalogue.standard())
        #expect(editor.groups.map(\.module.id) == ["music", "system", "vpn", "timer", "focus"])
        let focus = editor.groups[4].notices[0]
        #expect(!editor.isOn(focus))
        editor.set(focus, on: true)
        #expect(settings.isOn(focus))
        let finished = editor.groups[3].notices[1]
        editor.set(finished, on: false)
        #expect(settings.document.noticeOverrides["timer.finished"] == false)
        #expect(!editor.isOn(finished))
    }

    @Test func aCatchAllNoticeIsNamedAfterItsModule() {
        let editor = NoticesEditor(store: store(), catalogue: FakeSettingsCatalogue.standard())
        #expect(editor.title(of: editor.groups[2].notices[0], in: editor.groups[2].module) == "Connection notices")
        #expect(editor.title(of: editor.groups[3].notices[0], in: editor.groups[3].module) == "Running timer and stopwatch")
    }

    // MARK: Priorities

    @Test func priorityReorderWritesTheStoreAndResetRestoresTheDefault() {
        let settings = store()
        let editor = PriorityEditor(store: settings)
        #expect(editor.rows == FeatureKind.defaultOrder)
        #expect(editor.isDefault)
        editor.move(fromOffsets: IndexSet(integer: 5), toOffset: 0)
        #expect(settings.priorityOrder.first == .nowPlaying)
        #expect(!editor.isDefault)
        editor.moveLater(.nowPlaying)
        #expect(settings.priorityOrder.prefix(2) == [.agentApproval, .nowPlaying])
        editor.reset()
        #expect(settings.priorityOrder == FeatureKind.defaultOrder)
        #expect(editor.isDefault)
    }

    @Test func everyFeatureKindHasATitleAndUrgentOnesSayTheyPeek() {
        for kind in FeatureKind.allCases {
            #expect(!PriorityEditor.title(kind).isEmpty)
        }
        #expect(PriorityEditor.title(.vpnDropped) == "Connection dropped")
        #expect(PriorityEditor.peeks(.agentApproval))
        #expect(!PriorityEditor.peeks(.nowPlaying))
    }

    // MARK: Motion and navigation

    @Test func theMotionPickerWritesThePreset() {
        let settings = store()
        let model = SettingsModel(store: settings, catalogue: FakeSettingsCatalogue.standard(),
                                  launchAtLogin: LaunchAtLogin(service: FakeLoginItemService(status: .notRegistered)))
        #expect(model.motion == .lively)
        model.motion = .bouncy
        #expect(settings.motion == .bouncy)
        #expect(settings.document.motion == "bouncy")
    }

    @Test func manageNoticesSelectsNotchAndNoticesAtThatModule() {
        let model = SettingsModel(store: store(), catalogue: FakeSettingsCatalogue.standard(),
                                  launchAtLogin: LaunchAtLogin(service: FakeLoginItemService(status: .notRegistered)))
        model.page = .module("timer")
        model.manageNotices(of: "timer")
        #expect(model.page == .notices)
        #expect(model.noticeTarget == "timer")
    }

    @Test func theModulePageShowsInUse() {
        let catalogue = FakeSettingsCatalogue.standard()
        catalogue.notInUse = ["focus"]
        let model = SettingsModel(store: store(), catalogue: catalogue,
                                  launchAtLogin: LaunchAtLogin(service: FakeLoginItemService(status: .notRegistered)))
        #expect(model.isInUse("timer"))
        #expect(!model.isInUse("focus"))
    }
}

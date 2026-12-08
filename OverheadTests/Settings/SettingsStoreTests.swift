import Foundation
import Testing
@testable import Overhead

@MainActor
struct SettingsStoreTests {
    private let catalogue = [
        HomeWidgetInfo(id: "music", owner: "music", title: "Music", defaultIncluded: true),
        HomeWidgetInfo(id: "timer", owner: "timer", title: "Timer", defaultIncluded: true),
        HomeWidgetInfo(id: "vpn", owner: "vpn", title: "Connection", defaultIncluded: true),
        HomeWidgetInfo(id: "shelf", owner: "shelf", title: "Shelf", defaultIncluded: false),
    ]
    private let tabs: [SectionID] = [.home, .music, .timer, .vpn]

    private func raw(_ json: String) -> InMemorySettingsBackend {
        let backend = InMemorySettingsBackend()
        backend.set(Data(json.utf8), forKey: SettingsStore.key)
        return backend
    }

    // MARK: Defaults equal today's behaviour

    @Test func anEmptyStoreKeepsTodaysBehaviour() {
        let store = SettingsStore(backend: InMemorySettingsBackend())
        store.homeCatalogue = catalogue
        #expect(store.tabs(available: tabs).shown == tabs)
        #expect(store.tabs(available: tabs).hidden.isEmpty)
        #expect(store.home().shown == ["music", "timer", "vpn"])
        #expect(store.home().hidden == ["shelf"])
        #expect(store.priorityOrder == FeatureKind.defaultOrder)
        #expect(store.motion == .default)
        #expect(store.isOn(Notice(id: "focus.changed", title: "Focus", defaultOn: false, kind: .peek)) == false)
        #expect(store.isOn(Notice(id: "timer.finished", title: "Timer", defaultOn: true, kind: .peek)))
    }

    // MARK: Round trip

    @Test func everyChangeSurvivesANewStoreOnTheSameBackend() {
        let backend = InMemorySettingsBackend()
        let store = SettingsStore(backend: backend)
        store.homeCatalogue = catalogue
        store.setTabOrder([.home, .vpn, .music, .timer])
        store.setTab(.timer, hidden: true)
        store.setHomeOrder(["vpn", "music", "timer"])
        store.setWidget("music", hidden: true)
        store.setNotice("focus.changed", on: true)
        store.setNotice("timer.finished", on: false)
        store.setPriorityOrder([.timer] + FeatureKind.defaultOrder.filter { $0 != .timer })
        store.setMotion(.calm)
        store.set("module.timer.sound", .string("Glass"))

        let again = SettingsStore(backend: backend)
        again.homeCatalogue = catalogue
        #expect(again.tabs(available: tabs).shown == [.home, .vpn, .music])
        #expect(again.tabs(available: tabs).hidden == [.timer])
        #expect(again.home().shown == ["vpn", "timer"])
        #expect(again.home().hidden == ["music", "shelf"])
        #expect(again.isOn(Notice(id: "focus.changed", title: "", defaultOn: false, kind: .peek)))
        #expect(!again.isOn(Notice(id: "timer.finished", title: "", defaultOn: true, kind: .peek)))
        #expect(again.priorityOrder.first == .timer)
        #expect(again.motion == .calm)
        #expect(again.string("module.timer.sound") == "Glass")
    }

    // MARK: Tolerant decoding

    @Test func aMissingFieldTakesItsDefaultAndTheRestIsKept() {
        let store = SettingsStore(backend: raw(#"{"version":1,"motion":"snappy"}"#))
        store.homeCatalogue = catalogue
        #expect(store.motion == .snappy)
        #expect(store.priorityOrder == FeatureKind.defaultOrder)
        #expect(store.home().shown == ["music", "timer", "vpn"])
    }

    @Test func aWrongTypedFieldIsIgnoredWithoutLosingTheDocument() {
        let store = SettingsStore(backend: raw(#"{"version":1,"motion":"calm","hiddenTabs":42}"#))
        store.homeCatalogue = catalogue
        #expect(store.motion == .calm)
        #expect(store.tabs(available: tabs).hidden.isEmpty)
    }

    @Test func anUnknownIdBetweenKnownOnesIsKeptAndSkipped() {
        let backend = raw(#"{"version":1,"tabOrder":["vpn","future","music"],"priorityOrder":["timer","hologram","nowPlaying"]}"#)
        let store = SettingsStore(backend: backend)
        store.homeCatalogue = catalogue
        #expect(store.tabs(available: tabs).shown == [.home, .vpn, .music, .timer])
        #expect(Array(store.priorityOrder.prefix(2)) == [.timer, .nowPlaying])
        #expect(store.priorityOrder.count == FeatureKind.allCases.count)
        // Writing something else keeps the unknown ids for a later version.
        store.setMotion(.calm)
        let document = SettingsStore(backend: backend).document
        #expect(document.tabOrder == ["vpn", "future", "music"])
        #expect(document.priorityOrder.contains("hologram"))
    }

    @Test func reorderingKeepsUnknownIdsAtTheirPlace() {
        let backend = raw(#"{"version":1,"tabOrder":["vpn","future","music"]}"#)
        let store = SettingsStore(backend: backend)
        store.homeCatalogue = catalogue
        store.setTabOrder([.home, .music, .vpn, .timer])
        #expect(store.document.tabOrder.contains("future"))
        #expect(store.tabs(available: tabs).shown == [.home, .music, .vpn, .timer])
    }

    @Test func duplicatesAreDroppedKeepingTheFirst() {
        let store = SettingsStore(backend: raw(#"{"version":1,"tabOrder":["vpn","music","vpn"],"homeOrder":["timer","timer","music"]}"#))
        store.homeCatalogue = catalogue
        #expect(store.tabs(available: tabs).shown == [.home, .vpn, .music, .timer])
        #expect(store.home().shown == ["timer", "music", "vpn"])
    }

    @Test func anUnknownMotionFallsBackToTheDefault() {
        let store = SettingsStore(backend: raw(#"{"version":1,"motion":"wobbly"}"#))
        store.homeCatalogue = catalogue
        #expect(store.motion == .default)
    }

    // MARK: Unreadable documents

    @Test func aCorruptDocumentIsBackedUpBeforeAnythingWrites() {
        let backend = raw("{not json")
        let store = SettingsStore(backend: backend)
        store.homeCatalogue = catalogue
        #expect(store.motion == .default)
        #expect(backend.data(forKey: SettingsStore.backupKey) == Data("{not json".utf8))
        store.setMotion(.calm)
        #expect(backend.data(forKey: SettingsStore.backupKey) == Data("{not json".utf8))
        #expect(SettingsStore(backend: backend).motion == .calm)
    }

    @Test func aNewerDocumentIsBackedUpAndReadAsFarAsKnown() {
        let json = #"{"version":7,"motion":"calm","hologram":true}"#
        let backend = raw(json)
        let store = SettingsStore(backend: backend)
        store.homeCatalogue = catalogue
        #expect(store.motion == .calm)
        #expect(backend.data(forKey: SettingsStore.backupKey) == Data(json.utf8))
    }

    @Test func aReadableCurrentDocumentIsNotBackedUp() {
        let backend = raw(#"{"version":1}"#)
        _ = SettingsStore(backend: backend)
        #expect(backend.data(forKey: SettingsStore.backupKey) == nil)
    }

    // MARK: Home and tabs

    @Test func homeIsPinnedFirstAndCannotBeHidden() {
        let store = SettingsStore(backend: InMemorySettingsBackend())
        store.homeCatalogue = catalogue
        store.setTab(.home, hidden: true)
        store.setTabOrder([.music, .home, .timer, .vpn])
        #expect(store.tabs(available: tabs).shown == [.home, .music, .timer, .vpn])
    }

    @Test func aNewTabJoinsAtTheEndAndANewWidgetOnlyIfItsDefaultSaysSo() {
        let store = SettingsStore(backend: InMemorySettingsBackend())
        store.homeCatalogue = catalogue
        store.setTabOrder([.home, .timer, .music])
        store.setHomeOrder(["timer", "music"])
        #expect(store.tabs(available: tabs).shown == [.home, .timer, .music, .vpn])
        let more = catalogue + [HomeWidgetInfo(id: "agents.usage", owner: "agents", title: "Usage", defaultIncluded: true)]
        store.homeCatalogue = more
        #expect(store.home().shown == ["timer", "music", "vpn", "agents.usage"])
        #expect(store.home().hidden == ["shelf"])
    }

    @Test func restoringAWidgetBringsItBackWhereItWas() {
        let store = SettingsStore(backend: InMemorySettingsBackend())
        store.homeCatalogue = catalogue
        store.setWidget("timer", hidden: true)
        #expect(store.home().shown == ["music", "vpn"])
        store.setWidget("timer", hidden: false)
        #expect(store.home().shown == ["music", "timer", "vpn"])
        store.setWidget("shelf", hidden: false)
        #expect(store.home().shown == ["music", "timer", "vpn", "shelf"])
        #expect(store.home().hidden.isEmpty)
    }

    /// Removing a widget in edit mode pins Home to what shows; a configured widget that
    /// had no room is hidden too, so the freed width never pulls it in.
    @Test func removingAWidgetHidesTheConfiguredOnesThatHadNoRoom() {
        let store = SettingsStore(backend: InMemorySettingsBackend())
        store.homeCatalogue = catalogue
        // Home shows music and timer; vpn is configured but had no room.
        store.hideWidget("timer", keeping: ["music"])
        #expect(store.home().shown == ["music"])
        #expect(Set(store.home().hidden) == ["timer", "vpn", "shelf"])
    }

    @Test func aWidgetInsertedAtAnIndexLandsThere() {
        let store = SettingsStore(backend: InMemorySettingsBackend())
        store.homeCatalogue = catalogue
        store.hideWidget("timer", keeping: ["music", "vpn"])
        store.insertWidget("shelf", at: 1, among: ["music", "vpn"])
        #expect(store.home().shown == ["music", "shelf", "vpn"])
        store.insertWidget("timer", at: 3, among: ["music", "shelf", "vpn"])
        #expect(store.home().shown == ["music", "shelf", "vpn", "timer"])
        store.hideWidget("music", keeping: ["shelf", "vpn", "timer"])
        store.insertWidget("music", at: 0, among: ["shelf", "vpn", "timer"])
        #expect(store.home().shown == ["music", "shelf", "vpn", "timer"])
    }

    @Test func hidingAndRestoringATabKeepsItsPlace() {
        let store = SettingsStore(backend: InMemorySettingsBackend())
        store.homeCatalogue = catalogue
        store.setTab(.timer, hidden: true)
        #expect(store.tabs(available: tabs).shown == [.home, .music, .vpn])
        store.setTab(.timer, hidden: false)
        #expect(store.tabs(available: tabs).shown == tabs)
    }

    // MARK: Notices, priorities, values

    @Test func noticeOverridesAreExplicitBothWays() {
        let store = SettingsStore(backend: InMemorySettingsBackend())
        store.homeCatalogue = catalogue
        let focus = Notice(id: "focus.changed", title: "", defaultOn: false, kind: .peek)
        store.setNotice(focus.id, on: true)
        #expect(store.isOn(focus))
        store.setNotice(focus.id, on: false)
        #expect(!store.isOn(focus))
        #expect(store.document.noticeOverrides[focus.id] == false)
    }

    @Test func resetPriorityOrderRestoresTheDefault() {
        let store = SettingsStore(backend: InMemorySettingsBackend())
        store.homeCatalogue = catalogue
        store.setPriorityOrder(FeatureKind.defaultOrder.reversed())
        store.resetPriorityOrder()
        #expect(store.priorityOrder == FeatureKind.defaultOrder)
    }

    @Test func everyFeatureKindHasADistinctWireID() {
        let ids = FeatureKind.allCases.map(\.wireID)
        #expect(Set(ids).count == ids.count)
        #expect(FeatureKind.allCases.allSatisfy { FeatureKind(wireID: $0.wireID) == $0 })
    }

    @Test func observersHearEachRealChangeOnce() {
        let store = SettingsStore(backend: InMemorySettingsBackend())
        store.homeCatalogue = catalogue
        var heard = 0
        let token = store.observe { _ in heard += 1 }
        store.setMotion(.calm)
        store.setMotion(.calm)
        store.setNotice("x", on: true)
        #expect(heard == 2)
        token.cancel()
        store.setMotion(.snappy)
        #expect(heard == 2)
    }

    @Test func aLegacyKeyMigratesOnceAndAnExplicitFalseSurvives() {
        let backend = InMemorySettingsBackend()
        backend.set(false, forKey: "module.calendar.meetingReminders")
        let store = SettingsStore(backend: backend)
        store.homeCatalogue = catalogue
        store.migrateBool(legacyKey: "module.calendar.meetingReminders", to: "calendar.meetingReminders")
        #expect(store.bool("calendar.meetingReminders") == false)
        // A later change is not overwritten by a second migration.
        store.set("calendar.meetingReminders", .bool(true))
        store.migrateBool(legacyKey: "module.calendar.meetingReminders", to: "calendar.meetingReminders")
        #expect(store.bool("calendar.meetingReminders") == true)
    }

    @Test func aMissingLegacyKeyLeavesTheValueUnset() {
        let store = SettingsStore(backend: InMemorySettingsBackend())
        store.homeCatalogue = catalogue
        store.migrateBool(legacyKey: "module.bluetooth.hideSystemPill", to: "bluetooth.hideSystemPill")
        #expect(store.bool("bluetooth.hideSystemPill") == nil)
    }
}

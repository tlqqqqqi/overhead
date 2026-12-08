import Foundation
import Testing
@testable import Overhead

/// The macOS "Connected" pill off and back: turning it off saves the old value and sets
/// the key; turning it back restores exactly what was there, across relaunches.
@MainActor
struct ConnectPillSwitchTests {
    let domain = FakePreferenceDomain()
    let saved: UserDefaults

    init() {
        let suite = "overhead.tests.pill.\(UUID().uuidString)"
        saved = UserDefaults(suiteName: suite)!
        saved.removePersistentDomain(forName: suite)
    }

    private func makeSwitch(_ posted: @escaping () -> Void = {}) -> PreferencesConnectPillSwitch {
        PreferencesConnectPillSwitch(domain: domain, saved: saved, postChange: posted)
    }

    private var key: String { PreferencesConnectPillSwitch.key }

    @Test func hidingSetsTheKeyAndTellsBluetoothToReload() {
        var posts = 0
        makeSwitch { posts += 1 }.hideSystemPill()
        #expect(domain.values[key] as? Bool == true)
        #expect(posts == 1)
    }

    @Test func restoringAnAbsentKeyRemovesItAgain() {
        let pill = makeSwitch()
        pill.hideSystemPill()
        pill.restoreSystemPill()
        #expect(domain.values[key] == nil)
    }

    @Test func restoringPutsBackTheOldValue() {
        domain.values[key] = false
        let pill = makeSwitch()
        pill.hideSystemPill()
        #expect(domain.values[key] as? Bool == true)
        pill.restoreSystemPill()
        #expect(domain.values[key] as? Bool == false)
    }

    @Test func hidingTwiceKeepsTheFirstSavedValue() {
        domain.values[key] = false
        let pill = makeSwitch()
        pill.hideSystemPill()
        pill.hideSystemPill()
        pill.restoreSystemPill()
        #expect(domain.values[key] as? Bool == false)
    }

    @Test func restoringWithoutHidingChangesNothing() {
        domain.values[key] = true
        var posts = 0
        makeSwitch { posts += 1 }.restoreSystemPill()
        #expect(domain.values[key] as? Bool == true)
        #expect(domain.writes == 0)
        #expect(posts == 0)
    }

    @Test func theSavedValueSurvivesARelaunch() {
        domain.values[key] = false
        makeSwitch().hideSystemPill()
        makeSwitch().restoreSystemPill()
        #expect(domain.values[key] as? Bool == false)
    }

    @Test func theModuleLeavesThePillAloneByDefault() {
        let pill = FakePillSwitch()
        let module = BluetoothModule(watcher: FakeConnectWatcher(), reader: FakeBatteryReader(), scheduler: SchedulerSpy(), pillSwitch: pill)
        module.attach(SettingsRecorder(backend: saved).context)
        #expect(!module.hidesSystemPill)
        #expect(pill.calls.isEmpty)
    }

    @Test func theModuleSettingHidesAndRestoresThePill() {
        let pill = FakePillSwitch()
        let module = BluetoothModule(watcher: FakeConnectWatcher(), reader: FakeBatteryReader(), scheduler: SchedulerSpy(), pillSwitch: pill)
        module.attach(SettingsRecorder(backend: saved).context)
        module.hidesSystemPill = true
        module.hidesSystemPill = false
        #expect(pill.calls == ["hide", "restore"])

        // Remembered: a later launch with the setting on hides the pill at attach.
        module.hidesSystemPill = true
        let next = FakePillSwitch()
        let relaunched = BluetoothModule(watcher: FakeConnectWatcher(), reader: FakeBatteryReader(), scheduler: SchedulerSpy(), pillSwitch: next)
        relaunched.attach(SettingsRecorder(backend: saved).context)
        #expect(next.calls == ["hide"])
    }
}

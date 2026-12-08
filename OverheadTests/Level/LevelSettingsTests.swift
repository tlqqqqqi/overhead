import AppKit
import CoreAudio
import AudioToolbox
import Foundation
import Testing
@testable import Overhead

/// Volume and brightness in Settings: each strip is a notice; with both off the module
/// listens to nothing and takes no key; resuming shows no strip. The key-takeover safety switch
/// stays a UserDefaults key outside the settings document (`defaults write`, issue #13).
@MainActor
struct LevelSettingsTests {
    let hardware = FakeAudioHardware()
    let keys = FakeKeyWatcher()
    let access = FakeKeyAccess()
    let scheduler = SchedulerSpy()
    let defaults = scratchDefaults()

    private func module(takesKeys: Bool) -> LevelModule {
        defaults.set(takesKeys, forKey: LevelModule.takeKeysDefaultsKey)
        return LevelModule(
            volume: CoreAudioVolumeSource(hardware: hardware), brightness: FakeBrightnessSource(),
            keys: keys, access: access, notifications: NotificationCenter(), scheduler: scheduler, defaults: defaults
        )
    }

    private func outsideChange(to value: Float32) {
        hardware.volumes[40] = value
        hardware.fire(40, kAudioHardwareServiceDeviceProperty_VirtualMainVolume)
    }

    @Test func itDeclaresTheVolumeAndBrightnessStrips() {
        let notices = module(takesKeys: false).notices
        #expect(notices.map(\.id) == ["level.volume", "level.brightness"])
        #expect(notices.allSatisfy { $0.kind == .level && $0.defaultOn })
    }

    @Test func eachStripCarriesItsNotice() {
        let shell = SettingsRecorder()
        let module = module(takesKeys: true)
        module.attach(shell.context)
        outsideChange(to: 0.3)
        _ = keys.press(.brightnessUp)
        #expect(shell.levels.map(\.notice) == ["level.volume", "level.brightness"])
    }

    @Test(arguments: [true, false])
    func theHostShowsTheVolumeStripOnlyWhenItsNoticeIsOn(on: Bool) {
        let settings = SettingsStore(backend: InMemorySettingsBackend())
        settings.setNotice("level.volume", on: on)
        let rig = HostRig([module(takesKeys: false)], settings: settings)
        outsideChange(to: 0.3)
        #expect((rig.level != nil) == on)
    }

    @Test func notInUseListensToNothingAndTakesNoKey() {
        let shell = SettingsRecorder()
        let module = module(takesKeys: true)
        module.attach(shell.context)
        module.usageChanged(true)
        #expect(keys.isRunning)
        #expect(!hardware.listeners.isEmpty)

        module.usageChanged(false)
        #expect(!keys.isRunning)
        #expect(hardware.listeners.isEmpty)
        #expect(scheduler.live.isEmpty, "no Accessibility re-checks")
        outsideChange(to: 0.2)
        #expect(shell.levels.isEmpty)
    }

    @Test func resumingListensAgainWithoutAStrip() {
        let shell = SettingsRecorder()
        let module = module(takesKeys: true)
        module.attach(shell.context)
        module.usageChanged(false)
        module.usageChanged(true)
        module.usageChanged(true)
        #expect(keys.isRunning)
        #expect(keys.starts == 2)
        #expect(shell.levels.isEmpty, "resuming shows nothing")
        outsideChange(to: 0.3)
        #expect(shell.levels.count == 1)
    }

    @Test func theTakeKeysSwitchStaysOutOfTheSettingsDocument() {
        let backend = scratchDefaults()
        backend.set(true, forKey: LevelModule.takeKeysDefaultsKey)
        let shell = SettingsRecorder(backend: backend)
        let module = LevelModule(
            volume: CoreAudioVolumeSource(hardware: hardware), brightness: FakeBrightnessSource(),
            keys: keys, access: access, notifications: NotificationCenter(), scheduler: scheduler, defaults: backend
        )
        module.attach(shell.context)
        #expect(shell.settings.document.values.isEmpty)
        #expect(backend.object(forKey: LevelModule.takeKeysDefaultsKey) as? Bool == true)
    }

    @Test func itHasASettingsPage() {
        #expect(module(takesKeys: false).settingsContent != nil)
    }
}

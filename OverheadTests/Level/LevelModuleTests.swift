import AppKit
import CoreGraphics
import CoreAudio
import AudioToolbox
import Foundation
import Testing
@testable import Overhead

/// The real tap decision (`KeyTapCore`) without a tap: a press is decided as the callback
/// would, and a taken key's action runs on the main actor right after.
@MainActor
final class FakeKeyWatcher: KeyWatcher {
    var canStart = true
    private(set) var core: KeyTapCore?
    private(set) var starts = 0
    private(set) var snapshots: [KeyCapabilities] = []
    private var pending: [(LevelAction, MediaKey)] = []
    private var onAction: (@MainActor @Sendable (LevelAction, MediaKey) -> Void)?
    private var onStopped: (@MainActor @Sendable (KeyTapStopReason) -> Void)?
    private(set) var finishedKeys: [MediaKey] = []
    var isRunning: Bool { core != nil }

    func start(
        _ capabilities: KeyCapabilities,
        onAction: @escaping @MainActor @Sendable (LevelAction, MediaKey) -> Void,
        onStopped: @escaping @MainActor @Sendable (KeyTapStopReason) -> Void
    ) -> Bool {
        starts += 1
        guard canStart else { return false }
        let inbox = self.inbox
        self.onAction = onAction
        self.onStopped = onStopped
        // Like the app's main-queue blocks, a queued delivery outlives the tap's stop.
        core = KeyTapCore(capabilities: capabilities, deliver: { action, key in inbox.add { onAction(action, key) } }, onDisabled: { _ in })
        snapshots.append(capabilities)
        return true
    }

    func stop() {
        core = nil
        onAction = nil
        onStopped = nil
    }

    func finished(_ key: MediaKey) {
        finishedKeys.append(key)
        core?.finished(key)
    }

    /// The system disabled the tap, as the app's watcher reports it: stopped, then told.
    func disable(_ reason: KeyTapStopReason) {
        let onStopped = self.onStopped
        stop()
        onStopped?(reason)
    }

    func update(_ capabilities: KeyCapabilities) {
        snapshots.append(capabilities)
        core?.update(capabilities)
    }

    private let inbox = Inbox()

    final class Inbox: @unchecked Sendable {
        var items: [@MainActor @Sendable () -> Void] = []
        func add(_ item: @escaping @MainActor @Sendable () -> Void) { items.append(item) }
    }

    /// Sends a key as the tap would; true when it was taken from macOS. Unless `deferred`, the
    /// handed-on action runs at once, as the main queue would run it.
    @discardableResult
    func press(_ key: MediaKey, option: Bool = false, shift: Bool = false, down: Bool = true, repeating: Bool = false, deferred: Bool = false) -> Bool {
        guard let core else { return false }
        var flags: CGEventFlags = []
        if option { flags.insert(.maskAlternate) }
        if shift { flags.insert(.maskShift) }
        let code = switch key {
        case .soundUp: 0
        case .soundDown: 1
        case .brightnessUp: 2
        case .brightnessDown: 3
        case .mute: 7
        }
        let taken = core.verdict(subtype: 8, data1: mediaData1(key: code, down: down, repeating: repeating), flags: flags) == .take
        if !deferred { drain() }
        return taken
    }

    /// Runs the actions handed on so far, in order.
    func drain() {
        let items = inbox.items
        inbox.items = []
        for item in items { item() }
    }
}

@MainActor
final class FakeKeyAccess: KeyAccess {
    var trusted = true
    private(set) var prompts: [Bool] = []
    func isTrusted(prompt: Bool) -> Bool {
        prompts.append(prompt)
        return trusted
    }
}

@MainActor
struct LevelModuleTests {
    @MainActor
    final class Rig {
        let hardware = FakeAudioHardware()
        let brightness = FakeBrightnessSource()
        let keys = FakeKeyWatcher()
        let access = FakeKeyAccess()
        let center = NotificationCenter()
        let scheduler = SchedulerSpy()
        /// The level.takeKeys switch the module reads at start; nil leaves it unset.
        var takesKeys: Bool? = true
        var now: TimeInterval = 100
        var levels: [LevelItem] = []
        let suite: String
        let defaults: UserDefaults

        /// Rigs built with the same `suite` share one defaults domain (a relaunch).
        init(suite: String = "overhead.tests.level.\(UUID().uuidString)") {
            self.suite = suite
            defaults = UserDefaults(suiteName: suite)!
        }

        deinit {
            UserDefaults().removePersistentDomain(forName: suite)
        }

        /// Leaves the switch as the domain has it (a relaunch).
        var leavesSwitch = false

        lazy var module: LevelModule = {
            if leavesSwitch {
            } else if let takesKeys {
                defaults.set(takesKeys, forKey: LevelModule.takeKeysDefaultsKey)
            } else {
                defaults.removeObject(forKey: LevelModule.takeKeysDefaultsKey)
            }
            return LevelModule(
                volume: CoreAudioVolumeSource(hardware: hardware), brightness: brightness,
                keys: keys, access: access, notifications: center, scheduler: scheduler, defaults: defaults
            )
        }()

        func advance(by seconds: TimeInterval) {
            let end = now + seconds
            while let next = scheduler.live.map(\.deadline).min(), next <= end + 1e-9 {
                now = next
                scheduler.fire(until: next)
            }
            now = end
        }

        func attach() {
            module.attach(ModuleContext(
                now: { [unowned self] in self.now }, changed: {}, peek: { _ in }, showSection: { _ in },
                holdOpen: { _, _ in }, level: { [unowned self] in
                    // These tests compare values; the notice ids have LevelSettingsTests.
                    var item = $0
                    item.notice = nil
                    self.levels.append(item)
                }
            ))
        }
    }

    /// The first key tap froze clicks system-wide. Until the rebuilt tap is reviewed,
    /// the module never asks for Accessibility, never starts a tap and never retries.
    @Test func byDefaultTheKeysAreLeftToMacOS() {
        #expect(LevelModule.takesKeysByDefault == false)
        let rig = Rig()
        rig.takesKeys = nil
        rig.attach()
        rig.center.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        rig.advance(by: 30)
        #expect(rig.access.prompts.isEmpty)
        #expect(rig.keys.starts == 0)
        #expect(rig.scheduler.live.isEmpty)
    }

    /// The safety switch: `defaults write <app> level.takeKeys -bool true` turns key takeover
    /// on; unset or false leaves the keys to macOS.
    @Test func theTakeKeysSwitchIsReadFromDefaultsAndIsOffUnlessSet() throws {
        let suite = "overhead.tests.level.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        #expect(LevelModule.takeKeysDefaultsKey == "level.takeKeys")
        #expect(LevelModule.takesKeys(in: defaults) == false)
        defaults.set(true, forKey: LevelModule.takeKeysDefaultsKey)
        #expect(LevelModule.takesKeys(in: defaults) == true)
        defaults.set(false, forKey: LevelModule.takeKeysDefaultsKey)
        #expect(LevelModule.takesKeys(in: defaults) == false)
    }

    /// Switched on but not trusted: no tap, only the Accessibility checks.
    @Test func theSwitchAloneStartsNoTapWithoutAccessibility() {
        let rig = Rig()
        rig.access.trusted = false
        rig.attach()
        rig.advance(by: LevelModule.retryInterval * 3)
        #expect(rig.keys.starts == 0)
        #expect(!rig.keys.isRunning)
    }

    /// Both gates are checked again while the tap runs, every 5 s and on activation, without
    /// a prompt: Accessibility revoked stops the tap, granted again starts it.
    @Test func revokingAccessibilityStopsTheRunningTap() {
        let rig = Rig()
        rig.attach()
        #expect(rig.keys.isRunning)
        rig.access.trusted = false
        rig.advance(by: LevelModule.retryInterval)
        #expect(!rig.keys.isRunning)
        rig.access.trusted = true
        rig.advance(by: LevelModule.retryInterval)
        #expect(rig.keys.isRunning)
        #expect(rig.keys.starts == 2)
        #expect(rig.access.prompts.dropFirst().allSatisfy { !$0 })
    }

    @Test func activationReChecksAccessibilityAtOnce() {
        let rig = Rig()
        rig.attach()
        rig.access.trusted = false
        rig.center.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        #expect(!rig.keys.isRunning)
    }

    /// The switch turned off while running stops the tap for good (until a relaunch with it on).
    @Test func turningTheSwitchOffStopsTheTapAndTheChecks() {
        let rig = Rig()
        rig.attach()
        rig.defaults.set(false, forKey: LevelModule.takeKeysDefaultsKey)
        rig.advance(by: LevelModule.retryInterval)
        #expect(!rig.keys.isRunning)
        #expect(rig.scheduler.live.isEmpty)
        rig.center.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        rig.advance(by: LevelModule.retryInterval * 3)
        #expect(rig.keys.starts == 1)
    }

    /// An action the stopped tap had already queued for main changes nothing.
    @Test func aDeliveryQueuedBeforeAStopIsDropped() {
        let rig = Rig()
        rig.attach()
        #expect(rig.keys.press(.soundUp, deferred: true))
        rig.access.trusted = false
        rig.advance(by: LevelModule.retryInterval)
        #expect(!rig.keys.isRunning)
        rig.keys.drain()
        #expect(rig.hardware.sets.isEmpty)
        #expect(rig.levels.isEmpty)
    }

    private let system = AudioObjectID(kAudioObjectSystemObject)

    @Test func startingAsksForAccessibilityOnceAndTakesTheKeys() {
        let rig = Rig()
        rig.attach()
        #expect(rig.access.prompts == [true])
        #expect(rig.keys.isRunning)
    }

    @Test func withoutAccessibilityNoTapUntilTheAppBecomesActiveTrusted() {
        let rig = Rig()
        rig.access.trusted = false
        rig.attach()
        #expect(!rig.keys.isRunning)
        rig.center.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        #expect(!rig.keys.isRunning)
        rig.access.trusted = true
        rig.center.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        #expect(rig.keys.isRunning)
        // Only the first check prompts.
        #expect(rig.access.prompts == [true, false, false])
        rig.center.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        #expect(rig.keys.starts == 1)
    }

    @Test func aVolumeKeyIsTakenAppliedAndShownAtOnce() {
        let rig = Rig()
        rig.attach()
        #expect(rig.keys.press(.soundUp))
        #expect(rig.keys.press(.soundUp, down: false))
        #expect(rig.hardware.volumes[40] == 0.5625)
        #expect(rig.levels == [LevelItem(kind: .volume, value: 0.5625, muted: false)])
    }

    @Test func ourOwnChangeComingBackFromTheListenerShowsNoSecondStrip() {
        let rig = Rig()
        rig.attach()
        _ = rig.keys.press(.soundUp)
        rig.now += 0.05
        rig.hardware.fire(40, kAudioHardwareServiceDeviceProperty_VirtualMainVolume)
        #expect(rig.levels.count == 1)
    }

    @Test func anOutsideChangeShowsTheStrip() {
        let rig = Rig()
        rig.attach()
        rig.hardware.volumes[40] = 0.3
        rig.hardware.fire(40, kAudioHardwareServiceDeviceProperty_VirtualMainVolume)
        #expect(rig.levels == [LevelItem(kind: .volume, value: Double(Float32(0.3)), muted: false)])
    }

    @Test func aRouteAwayAndBackStepsFromTheFreshLevel() {
        let rig = Rig()
        rig.attach()
        rig.hardware.volumes[77] = 0.75
        rig.hardware.mutes[77] = false
        _ = rig.keys.press(.soundUp)                 // 40 at 0.5625, no listener echo yet
        _ = rig.keys.press(.soundUp, down: false)
        rig.hardware.defaultDevice = 77
        rig.hardware.fire(system, kAudioHardwarePropertyDefaultOutputDevice)
        rig.hardware.defaultDevice = 40
        rig.hardware.fire(system, kAudioHardwarePropertyDefaultOutputDevice)
        rig.hardware.volumes[40] = 0.25
        _ = rig.keys.press(.soundUp)
        #expect(rig.hardware.volumes[40] == 0.3125)
    }

    @Test func brightnessAndMuteKeysApply() {
        let rig = Rig()
        rig.attach()
        #expect(rig.keys.press(.brightnessDown, option: true, shift: true))
        #expect(rig.keys.press(.mute))
        #expect(rig.levels == [
            LevelItem(kind: .brightness, value: 0.484375, muted: false),
            LevelItem(kind: .volume, value: 0.5, muted: true),
        ])
    }

    @Test func optionAloneAndUnsettableOutputsPassToMacOS() {
        let rig = Rig()
        rig.attach()
        #expect(!rig.keys.press(.soundUp, option: true))
        rig.hardware.settableVolume = []
        rig.hardware.fire(40, kAudioHardwareServiceDeviceProperty_VirtualMainVolume)
        #expect(!rig.keys.press(.soundUp))
        #expect(!rig.keys.press(.soundUp, down: false))
        rig.brightness.canSet = false
        rig.center.post(name: NSApplication.didChangeScreenParametersNotification, object: nil)
        #expect(!rig.keys.press(.brightnessUp))
        #expect(rig.levels == [LevelItem(kind: .volume, value: 0.5, muted: false)])   // the listener's
        #expect(rig.hardware.sets.isEmpty)
    }

    /// The tap answers before the change is made, so a failed change cannot give its key back;
    /// from then on that kind's keys go to macOS, until Overhead is next active.
    @Test func aChangeThatFailsSendsTheNextPressesToMacOS() {
        let rig = Rig()
        rig.attach()
        rig.brightness.value = nil   // settable, but the reading fails
        #expect(rig.keys.press(.brightnessUp))
        #expect(rig.keys.press(.brightnessUp, down: false))
        #expect(rig.levels.isEmpty)
        #expect(!rig.keys.press(.brightnessUp))
        #expect(!rig.keys.press(.brightnessUp, down: false))
        // Volume keys are unaffected.
        #expect(rig.keys.press(.soundUp))
        rig.brightness.value = 0.5
        rig.center.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        #expect(rig.keys.press(.brightnessUp))
    }

    /// The tap decides with a snapshot the main actor keeps current: an output that stops
    /// being settable reaches the tap on the next volume event.
    @Test func theSnapshotFollowsTheOutput() {
        let rig = Rig()
        rig.attach()
        #expect(rig.keys.press(.soundUp))
        _ = rig.keys.press(.soundUp, down: false)
        rig.hardware.settableVolume = []
        rig.hardware.fire(40, kAudioHardwareServiceDeviceProperty_VirtualMainVolume)
        #expect(!rig.keys.press(.soundUp))
    }

    /// A route change reaches the tap's snapshot at once, before any volume notification:
    /// to a fixed-volume output the keys go to macOS, back to a settable one they are taken.
    @Test func aRouteChangeRefreshesTheSnapshotBothWays() {
        let rig = Rig()
        rig.attach()
        rig.hardware.volumes[77] = 1
        rig.hardware.mutes[77] = false
        rig.hardware.defaultDevice = 77            // fixed volume, no mute
        rig.hardware.fire(system, kAudioHardwarePropertyDefaultOutputDevice)
        #expect(rig.keys.snapshots.last?.volume == false)
        #expect(rig.keys.snapshots.last?.mute == false)
        #expect(!rig.keys.press(.soundUp))
        #expect(!rig.keys.press(.soundUp, down: false))
        rig.hardware.defaultDevice = 40
        rig.hardware.fire(system, kAudioHardwarePropertyDefaultOutputDevice)
        #expect(rig.keys.snapshots.last?.volume == true)
        #expect(rig.keys.press(.soundUp))
        #expect(rig.hardware.volumes[40] == 0.5625)
    }

    @Test func untilAccessibilityIsGrantedItChecksEvery5sAndStartsTheTapOnce() {
        let rig = Rig()
        rig.access.trusted = false
        rig.attach()
        rig.advance(by: 9)
        #expect(!rig.keys.isRunning)
        rig.access.trusted = true
        rig.advance(by: 1)        // the 10 s check
        #expect(rig.keys.isRunning)
        #expect(rig.keys.starts == 1)
        #expect(rig.access.prompts == [true, false, false])
        // The checks go on while the tap runs; they start nothing more.
        rig.advance(by: 30)
        #expect(rig.keys.starts == 1)
        #expect(rig.keys.isRunning)
    }

    /// A tap the system disabled stays off: no retry, no restart on becoming active, until
    /// it is explicitly taken again.
    @Test func aDisabledTapStaysOffUntilExplicitlyStartedAgain() {
        for reason in [KeyTapStopReason.timeout, .userInput] {
            let rig = Rig()
            rig.attach()
            rig.keys.disable(reason)
            #expect(!rig.keys.isRunning)
            #expect(rig.module.keysStopReason == reason)
            rig.center.post(name: NSApplication.didBecomeActiveNotification, object: nil)
            rig.advance(by: LevelModule.retryInterval * 4)
            #expect(rig.keys.starts == 1)
            #expect(rig.scheduler.live.isEmpty)
            rig.module.takeKeysAgain()
            #expect(rig.keys.isRunning)
            #expect(rig.keys.starts == 2)
            #expect(rig.module.keysStopReason == nil)
        }
    }

    /// A system disable turns the switch off for good: a relaunch (a second module on the same
    /// defaults) takes no keys until the user turns level.takeKeys on again by hand.
    @Test func aSystemDisableTurnsTheSwitchOffAcrossARelaunch() {
        for reason in [KeyTapStopReason.timeout, .userInput] {
            let first = Rig()
            first.attach()
            first.keys.disable(reason)
            #expect(first.defaults.object(forKey: LevelModule.takeKeysDefaultsKey) as? Bool == false)
            let relaunch = Rig(suite: first.suite)
            relaunch.leavesSwitch = true   // reads what the first module wrote
            relaunch.attach()
            relaunch.advance(by: LevelModule.retryInterval * 3)
            #expect(relaunch.keys.starts == 0)
            #expect(relaunch.access.prompts.isEmpty)
        }
    }

    /// A gate check that stops the tap before the queued disable notice
    /// runs must still persist level.takeKeys = false, once.
    @Test func aGateCheckThatStopsBeforeTheDisableNoticeStillPersistsTheSwitchOff() async {
        let rig = Rig()
        let watcher = EventTapKeyWatcher(makeSession: dummyTapSession)
        rig.defaults.set(true, forKey: LevelModule.takeKeysDefaultsKey)
        let module = LevelModule(
            volume: CoreAudioVolumeSource(hardware: rig.hardware), brightness: rig.brightness,
            keys: watcher, access: rig.access, notifications: rig.center, scheduler: rig.scheduler,
            defaults: rig.defaults
        )
        module.attach(ModuleContext(
            now: { [unowned rig] in rig.now }, changed: {}, peek: { _ in }, showSection: { _ in },
            holdOpen: { _, _ in }, level: { _ in }
        ))
        #expect(watcher.isRunning)
        watcher.core?.disable(.timeout)     // the notice is queued for main
        rig.access.trusted = false
        rig.advance(by: LevelModule.retryInterval)   // the gate check stops the tap first
        #expect(!watcher.isRunning)
        #expect(module.keysStopReason == .timeout)
        #expect(rig.defaults.object(forKey: LevelModule.takeKeysDefaultsKey) as? Bool == false)
        #expect(rig.scheduler.live.isEmpty)
        await mainQueueDrained()
        #expect(module.keysStopReason == .timeout)
        rig.access.trusted = true
        rig.center.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        rig.advance(by: LevelModule.retryInterval * 3)
        #expect(!watcher.isRunning)
    }

    /// Queued actions of a tap the system disabled are dropped too.
    @Test func aDeliveryQueuedBeforeASystemDisableIsDropped() {
        let rig = Rig()
        rig.attach()
        #expect(rig.keys.press(.soundUp, deferred: true))
        rig.keys.disable(.timeout)
        rig.keys.drain()
        #expect(rig.hardware.sets.isEmpty)
    }

    /// Retry and activation due together, then a disable: one start at most, and it stays off.
    @Test func retryAndActivationTogetherThenADisableStartNothingMore() {
        let rig = Rig()
        rig.access.trusted = false
        rig.attach()
        rig.access.trusted = true
        rig.center.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        rig.advance(by: LevelModule.retryInterval)
        #expect(rig.keys.starts == 1)
        rig.keys.disable(.timeout)
        rig.advance(by: LevelModule.retryInterval * 3)
        rig.center.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        #expect(rig.keys.starts == 1)
        #expect(!rig.keys.isRunning)
    }

    @Test func eachHandledActionTellsTheTapItIsDone() {
        let rig = Rig()
        rig.attach()
        _ = rig.keys.press(.soundUp, deferred: true)
        _ = rig.keys.press(.soundUp, repeating: true, deferred: true)
        #expect(rig.keys.finishedKeys.isEmpty)
        rig.keys.drain()
        #expect(rig.keys.finishedKeys == [.soundUp])
        #expect(rig.levels.count == 1)
    }

    @Test func whileRunningTheGatesAreCheckedEvery5sWithoutAPrompt() {
        let rig = Rig()
        rig.attach()
        #expect(rig.keys.isRunning)
        #expect(rig.scheduler.live.map(\.deadline) == [100 + LevelModule.retryInterval])
        rig.advance(by: LevelModule.retryInterval * 2)
        #expect(rig.access.prompts == [true, false, false])
        #expect(rig.keys.starts == 1)
    }

    @Test func aTapThatCannotStartIsRetriedEvery5s() {
        let rig = Rig()
        rig.keys.canStart = false
        rig.attach()
        #expect(rig.keys.starts == 1)
        rig.advance(by: 5)
        #expect(rig.keys.starts == 2)
        rig.keys.canStart = true
        rig.advance(by: 5)
        #expect(rig.keys.isRunning)
        #expect(rig.keys.starts == 3)
    }
}

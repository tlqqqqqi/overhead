import AppKit
import Foundation
import Observation
import SwiftUI

/// The key takeover as Settings shows it.
@MainActor
@Observable
final class KeyTakeover {
    /// The user's switch (`LevelModule.takeKeysDefaultsKey`).
    fileprivate(set) var isOn: Bool
    /// Switched on, but Accessibility is not granted: the keys are still with macOS.
    fileprivate(set) var needsAccessibility = false
    /// Set when the system disabled the tap; the switch is off then too.
    fileprivate(set) var stopReason: KeyTapStopReason?

    fileprivate init(isOn: Bool) { self.isOn = isOn }
}

/// The volume and brightness strip. Overhead takes the five keys
/// itself through an active event tap and applies them, so macOS shows no overlay; the
/// strip shows the applied level at once. Volume changes from elsewhere (the Control Center
/// slider, AirPods, other apps) arrive through the CoreAudio listener and show it too. No
/// section, no widget, no live item. Each strip is a notice; with both off the module is not
/// in use and neither listens nor takes a key.
@MainActor
final class LevelModule: NotchModule {
    let id = "level"

    private let volume: VolumeSource
    private let keys: KeyWatcher
    private let access: KeyAccess
    private let notifications: NotificationCenter
    private let applier: LevelApplier
    /// Kinds whose last change failed: their keys go to macOS until Overhead is next active.
    private var failed: Set<LevelItem.Kind> = []
    private var ownChanges = OwnChangeFilter()
    private var context: ModuleContext?
    private var activeObserver: NSObjectProtocol?
    private var screenObserver: NSObjectProtocol?
    private var hasPrompted = false
    private let scheduler: ShellScheduling
    private var retry: ShellCancellable?
    /// Bumped whenever the tap starts or stops: a delivery from an earlier tap is dropped.
    private var generation = 0
    /// Set when the system disabled the tap: no retry or activation starts it again, only
    /// `setTakesKeys(true)`; the switch is turned off too, so no relaunch does either.
    var keysStopReason: KeyTapStopReason? { takeover.stopReason }
    let takeover: KeyTakeover

    /// False while not in use: no listener, no tap, no re-checks.
    private var isActive = false

    static let volumeNotice = Notice(id: "level.volume", title: "Volume strip in the notch", defaultOn: true, kind: .level)
    static let brightnessNotice = Notice(id: "level.brightness", title: "Brightness strip in the notch",
                                         defaultOn: true, kind: .level)
    var notices: [Notice] { [Self.volumeNotice, Self.brightnessNotice] }

    /// How often the switch, Accessibility and the tap are checked again.
    static let retryInterval: TimeInterval = 5

    /// Off: the first key tap froze mouse clicks system-wide (its
    /// callback waited on the main thread for every system-defined event, clicks included).
    /// Volume changes still show the strip through the CoreAudio listener, beside the macOS
    /// overlay. The rebuilt tap stays the user's choice, made in Settings.
    static let takesKeysByDefault = false
    private let defaults: UserDefaults

    /// The persistent safety switch: key takeover runs only when it is true and Accessibility
    /// is granted. Unset means `takesKeysByDefault` (off). It stays a UserDefaults key outside
    /// the settings document, so `defaults write` can also turn it off without the app.
    static let takeKeysDefaultsKey = "level.takeKeys"

    static func takesKeys(in defaults: UserDefaults) -> Bool {
        defaults.object(forKey: takeKeysDefaultsKey) == nil ? takesKeysByDefault : defaults.bool(forKey: takeKeysDefaultsKey)
    }

    init(
        volume: VolumeSource = CoreAudioVolumeSource(),
        brightness: BrightnessSource = DisplayServicesBrightness(),
        keys: KeyWatcher = EventTapKeyWatcher(),
        access: KeyAccess = AccessibilityKeyAccess(),
        notifications: NotificationCenter = .default,
        scheduler: ShellScheduling = MainActorScheduler(),
        defaults: UserDefaults = .standard
    ) {
        self.defaults = defaults
        takeover = KeyTakeover(isOn: Self.takesKeys(in: defaults))
        self.scheduler = scheduler
        self.volume = volume
        self.keys = keys
        self.access = access
        self.notifications = notifications
        applier = LevelApplier(volume: volume, brightness: brightness)
    }

    func attach(_ context: ModuleContext) {
        self.context = context
        start()
    }

    /// Both strips off: nothing listens and the keys go back to macOS. Resuming listens again
    /// without showing a strip (the listener reports changes, not the level it starts at).
    func usageChanged(_ inUse: Bool) {
        if inUse { start() } else { stop() }
    }

    var settingsContent: AnyView? {
        AnyView(LevelSettingsView(takeover: takeover) { [weak self] in self?.setTakesKeys($0) })
    }

    private func start() {
        guard !isActive else { return }
        isActive = true
        volume.start(
            { [weak self] reading in self?.volumeChanged(reading) },
            // A new output may differ in what can be set: the tap's snapshot follows at once.
            outputChanged: { [weak self] in self?.refreshCapabilities() }
        )
        // It may have been changed with `defaults write` while not in use.
        takeover.isOn = Self.takesKeys(in: defaults)
        guard takeover.isOn else {
            LevelLog.log.notice("Key takeover off (level.takeKeys); the keys stay with macOS")
            return
        }
        startTakingKeys()
    }

    /// Watches for what opens or closes the gates and checks them now. Once per takeover.
    private func startTakingKeys() {
        guard activeObserver == nil else {
            checkKeys()
            return
        }
        LevelLog.log.notice("Key takeover on (level.takeKeys); waiting for Accessibility")
        // Accessibility granted in System Settings takes effect the next time Overhead is active.
        activeObserver = notifications.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.failed = []
                self?.checkKeys()
                self?.refreshCapabilities()
            }
        }
        // The built-in display can stop being the main one.
        screenObserver = notifications.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshCapabilities() }
        }
        checkKeys()
    }

    private func stop() {
        guard isActive else { return }
        isActive = false
        volume.stop()
        stopTakingKeys(because: "not in use")
    }

    private func stopTakingKeys(because why: String) {
        for observer in [activeObserver, screenObserver].compactMap({ $0 }) { notifications.removeObserver(observer) }
        activeObserver = nil
        screenObserver = nil
        retry?.cancel()
        retry = nil
        takeover.needsAccessibility = false
        stopKeys(because: why)
    }

    /// Checks both gates on the main actor, never in the tap callback: the level.takeKeys
    /// switch and Accessibility trust (the system prompt only the first time). Both open:
    /// the tap is started if it is not running. Either closed: a running tap stops, and its
    /// queued actions are dropped. The check repeats every `retryInterval` (and on
    /// activation) while the switch is on and the system has not disabled the tap; the switch
    /// turned off ends the checks until it is turned on again.
    private func checkKeys() {
        retry?.cancel()
        retry = nil
        guard isActive, keysStopReason == nil else { return }
        guard Self.takesKeys(in: defaults) else {
            takeover.isOn = false
            stopTakingKeys(because: "level.takeKeys turned off")
            return
        }
        let prompt = !hasPrompted
        hasPrompted = true
        let trusted = access.isTrusted(prompt: prompt)
        takeover.needsAccessibility = !trusted
        if keys.isRunning, !trusted {
            stopKeys(because: "Accessibility no longer granted")
        } else if !keys.isRunning, trusted {
            generation += 1
            let current = generation
            keys.start(
                capabilities(),
                onAction: { [weak self] action, key in
                    guard let self, self.generation == current else { return }
                    self.perform(action, key)
                },
                onStopped: { [weak self] reason in
                    guard let self, self.generation == current else { return }
                    self.keysStopped(reason)
                }
            )
        }
        if keysStopReason == nil, let context {
            retry = scheduler.schedule(at: context.now() + Self.retryInterval) { [weak self] in
                self?.retry = nil
                self?.checkKeys()
            }
        }
    }

    /// Stops a running tap; actions it already queued for main are dropped.
    private func stopKeys(because why: String) {
        // Stopped first, under the current generation: a system disable found at teardown is
        // still reported and persisted.
        if keys.isRunning {
            keys.stop()
            LevelLog.log.notice("Key takeover stopped: \(why, privacy: .public)")
        }
        generation += 1
    }

    /// The user's switch in Settings, the only thing that turns the takeover on (also again,
    /// after the system disabled the tap): applies at once, and asks for Accessibility when it
    /// is missing.
    func setTakesKeys(_ on: Bool) {
        defaults.set(on, forKey: Self.takeKeysDefaultsKey)
        takeover.isOn = on
        guard on else {
            stopTakingKeys(because: "turned off in Settings")
            return
        }
        takeover.stopReason = nil
        failed = []
        hasPrompted = false
        if isActive { startTakingKeys() }
    }

    /// The system disabled the tap. It stays off in this run and, through the switch, in every
    /// later one: level.takeKeys is turned off and only the user turns it on again. Actions the
    /// tap had queued are dropped.
    private func keysStopped(_ reason: KeyTapStopReason) {
        takeover.stopReason = reason
        takeover.isOn = false
        defaults.set(false, forKey: Self.takeKeysDefaultsKey)
        stopTakingKeys(because: "disabled by the system")
        LevelLog.log.notice("level.takeKeys turned off after a system disable (\(reason.label, privacy: .public)); turn it on again by hand")
    }

    /// What the tap may take now; read here on the main actor, never in the tap callback.
    private func capabilities() -> KeyCapabilities {
        var now = applier.capabilities(trusted: true)
        if failed.contains(.volume) { now.volume = false; now.mute = false }
        if failed.contains(.brightness) { now.brightness = false }
        return now
    }

    private func refreshCapabilities() {
        if keys.isRunning { keys.update(capabilities()) }
    }

    /// A taken key's action, after the tap already answered. A change that fails cannot give
    /// the key back; its kind's keys go to macOS from now on.
    private func perform(_ action: LevelAction, _ key: MediaKey) {
        defer {
            keys.finished(key)
            refreshCapabilities()
        }
        guard let item = applier.apply(action) else {
            let kind: LevelItem.Kind = if case .brightness = action { .brightness } else { .volume }
            failed.insert(kind)
            LevelLog.log.error("A \(kind == .volume ? "volume" : "brightness", privacy: .public) change failed; its keys go to macOS")
            return
        }
        if item.kind == .volume, let context { ownChanges.applied(at: context.now()) }
        context?.showLevel(Self.tagged(item))
    }

    private func volumeChanged(_ reading: VolumeReading) {
        refreshCapabilities()
        guard let context, !ownChanges.isOwn(at: context.now()) else { return }
        context.showLevel(Self.tagged(LevelItem(kind: .volume, value: reading.value, muted: reading.muted)))
    }

    /// The strip with its notice.
    private static func tagged(_ item: LevelItem) -> LevelItem {
        var item = item
        item.notice = item.kind == .volume ? volumeNotice.id : brightnessNotice.id
        return item
    }
}

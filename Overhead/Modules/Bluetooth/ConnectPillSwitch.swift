import CoreFoundation
import Foundation
import notify

/// Turns the macOS "Connected" pill for Bluetooth devices off and back on.
@MainActor
protocol ConnectPillSwitching: AnyObject {
    func hideSystemPill()
    func restoreSystemPill()
}

/// Another app's preferences for the current user.
@MainActor
protocol PreferenceDomain: AnyObject {
    func value(forKey key: String) -> Any?
    /// nil removes the key.
    func set(_ value: Any?, forKey key: String)
}

/// `disableConnectNotification` in the user's `com.apple.bluetooth` preferences, as NotchNook
/// does: the old value is saved in Overhead's own defaults (so it survives a relaunch) and put
/// back on restore, and Bluetooth is told to reload with `com.apple.bluetooth.prefsChanged`.
///
/// Found on macOS 26 (static): `audioaccessoryd` runs as the user and its
/// `BTServicesDaemon` reads this key when the notification fires. Not yet confirmed live, so
/// the module keeps it off unless the user turns it on.
@MainActor
final class PreferencesConnectPillSwitch: ConnectPillSwitching {
    static let key = "disableConnectNotification"
    static let changeNotification = "com.apple.bluetooth.prefsChanged"

    private enum Saved {
        static let active = "module.bluetooth.pill.hidden"
        static let existed = "module.bluetooth.pill.previousExisted"
        static let value = "module.bluetooth.pill.previousValue"
    }

    private let domain: PreferenceDomain
    private let saved: UserDefaults
    private let postChange: () -> Void

    convenience init() {
        self.init(domain: CFPreferenceDomain("com.apple.bluetooth"), saved: .standard) {
            notify_post(PreferencesConnectPillSwitch.changeNotification)
        }
    }

    init(domain: PreferenceDomain, saved: UserDefaults, postChange: @escaping () -> Void) {
        self.domain = domain
        self.saved = saved
        self.postChange = postChange
    }

    func hideSystemPill() {
        if !saved.bool(forKey: Saved.active) {
            let previous = domain.value(forKey: Self.key)
            saved.set(previous != nil, forKey: Saved.existed)
            saved.set(previous, forKey: Saved.value)
            saved.set(true, forKey: Saved.active)
        }
        domain.set(true, forKey: Self.key)
        postChange()
    }

    func restoreSystemPill() {
        guard saved.bool(forKey: Saved.active) else { return }
        let previous = saved.bool(forKey: Saved.existed) ? saved.object(forKey: Saved.value) : nil
        domain.set(previous, forKey: Self.key)
        for key in [Saved.active, Saved.existed, Saved.value] { saved.removeObject(forKey: key) }
        postChange()
    }
}

/// CFPreferences for another application id, current user, any host.
@MainActor
final class CFPreferenceDomain: PreferenceDomain {
    private let id: CFString

    init(_ id: String) { self.id = id as CFString }

    func value(forKey key: String) -> Any? {
        CFPreferencesCopyAppValue(key as CFString, id)
    }

    func set(_ value: Any?, forKey key: String) {
        CFPreferencesSetAppValue(key as CFString, value as CFPropertyList?, id)
        CFPreferencesAppSynchronize(id)
    }
}

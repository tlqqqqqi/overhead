import AudioToolbox
import CoreAudio
import Foundation

/// The default output's level: 0...1, and whether it is muted.
struct VolumeReading: Equatable {
    var value: Double
    var muted: Bool
}

/// Reports every volume or mute change of the default output, from wherever it comes (keys,
/// the Control Center slider, AirPods, other apps).
@MainActor
protocol VolumeSource: AnyObject {
    /// `outputChanged` reports a new default output (not the first one at start).
    func start(_ onChange: @escaping (VolumeReading) -> Void, outputChanged: @escaping () -> Void)
    func stop()
    /// The default output's level now; nil without an output device.
    func current() -> VolumeReading?
    /// Whether the default output's volume and mute can be set now.
    var canSetVolume: Bool { get }
    var canSetMute: Bool { get }
    /// The default output now; one action keeps to the device it read.
    func outputDevice() -> AudioObjectID?
    func reading(of device: AudioObjectID) -> VolumeReading?
    /// One key step on `device` (`step` a signed fraction of the range, which is also the
    /// grid): the target comes from the read made right before the write, never from an
    /// earlier one, and a muted output is unmuted after the level is set. Answers the level
    /// applied; nil when the device refuses or is no longer the default output (nothing is
    /// written then).
    func step(by step: Double, on device: AudioObjectID) -> VolumeReading?
    /// Sets only `device`'s mute, never its level; false when the device refuses or is no
    /// longer the default output.
    func setMuted(_ muted: Bool, on device: AudioObjectID) -> Bool
}

extension VolumeSource {
    func start(_ onChange: @escaping (VolumeReading) -> Void) {
        start(onChange, outputChanged: {})
    }
}

/// A registered HAL listener, kept to remove it again.
struct AudioListenerToken: Hashable {
    let id: Int
    init(_ id: Int) { self.id = id }
}

/// The few HAL calls the volume source needs; `CoreAudioHardware` in the app, a fake in tests.
@MainActor
protocol AudioHardware: AnyObject {
    func defaultOutputDevice() -> AudioObjectID?
    func volume(of device: AudioObjectID) -> Float32?
    /// nil when the device has no mute control.
    func isMuted(_ device: AudioObjectID) -> Bool?
    func canSetVolume(_ device: AudioObjectID) -> Bool
    func canSetMute(_ device: AudioObjectID) -> Bool
    func setVolume(_ device: AudioObjectID, _ value: Float32) -> Bool
    func setMuted(_ device: AudioObjectID, _ muted: Bool) -> Bool
    func addListener(object: AudioObjectID, selector: AudioObjectPropertySelector, _ block: @escaping () -> Void) -> AudioListenerToken?
    func removeListener(_ token: AudioListenerToken)
}

/// Follows the default output with HAL listeners: volume and mute on the device, and the
/// system's default-output choice, which moves the device listeners to the new device.
@MainActor
final class CoreAudioVolumeSource: VolumeSource {
    private let hardware: AudioHardware
    private let system = AudioObjectID(kAudioObjectSystemObject)
    private var onChange: ((VolumeReading) -> Void)?
    private var onOutputChange: (() -> Void)?
    private var systemToken: AudioListenerToken?
    private var deviceTokens: [AudioListenerToken] = []

    init(hardware: AudioHardware = CoreAudioHardware()) {
        self.hardware = hardware
    }

    func start(_ onChange: @escaping (VolumeReading) -> Void, outputChanged: @escaping () -> Void) {
        stop()
        self.onChange = onChange
        onOutputChange = outputChanged
        systemToken = hardware.addListener(object: system, selector: kAudioHardwarePropertyDefaultOutputDevice) { [weak self] in
            self?.followDefaultDevice()
            self?.onOutputChange?()
        }
        followDefaultDevice()
    }

    func stop() {
        if let systemToken { hardware.removeListener(systemToken) }
        systemToken = nil
        removeDeviceListeners()
        onChange = nil
        onOutputChange = nil
    }

    func current() -> VolumeReading? {
        hardware.defaultOutputDevice().flatMap(reading(of:))
    }

    var canSetVolume: Bool {
        hardware.defaultOutputDevice().map(hardware.canSetVolume) ?? false
    }

    var canSetMute: Bool {
        hardware.defaultOutputDevice().map(hardware.canSetMute) ?? false
    }

    func outputDevice() -> AudioObjectID? {
        hardware.defaultOutputDevice()
    }

    /// Reads once, then writes the level and only then unmutes, so the sound comes back at
    /// the new level; a failed level write leaves a muted output muted.
    func step(by step: Double, on device: AudioObjectID) -> VolumeReading? {
        guard hardware.defaultOutputDevice() == device, let now = reading(of: device),
              // The route may have moved while the device was read.
              hardware.defaultOutputDevice() == device
        else { return nil }
        let target = LevelStep.next(from: now.value, by: step)
        if abs(now.value - target) > 1e-6, !hardware.setVolume(device, Float32(target)) { return nil }
        if now.muted, !hardware.setMuted(device, false) { return nil }
        return VolumeReading(value: target, muted: false)
    }

    func setMuted(_ muted: Bool, on device: AudioObjectID) -> Bool {
        hardware.defaultOutputDevice() == device && hardware.setMuted(device, muted)
    }

    private func followDefaultDevice() {
        removeDeviceListeners()
        guard let device = hardware.defaultOutputDevice() else { return }
        for selector in [kAudioHardwareServiceDeviceProperty_VirtualMainVolume, kAudioDevicePropertyMute] {
            let token = hardware.addListener(object: device, selector: selector) { [weak self] in
                self?.deviceChanged(device)
            }
            if let token { deviceTokens.append(token) }
        }
    }

    private func removeDeviceListeners() {
        deviceTokens.forEach(hardware.removeListener)
        deviceTokens = []
    }

    private func deviceChanged(_ device: AudioObjectID) {
        guard let reading = reading(of: device) else { return }
        onChange?(reading)
    }

    func reading(of device: AudioObjectID) -> VolumeReading? {
        guard let volume = hardware.volume(of: device) else { return nil }
        return VolumeReading(value: Double(volume), muted: hardware.isMuted(device) ?? false)
    }
}

/// The real HAL. Device properties are read in the output scope; listeners run on the main
/// queue and are removed with the very block and queue they were added with (the header's rule).
@MainActor
final class CoreAudioHardware: AudioHardware {
    private struct Registration {
        let object: AudioObjectID
        var address: AudioObjectPropertyAddress
        let block: AudioObjectPropertyListenerBlock
    }

    private var registrations: [AudioListenerToken: Registration] = [:]
    private var nextID = 0

    func defaultOutputDevice() -> AudioObjectID? {
        var id = AudioObjectID(kAudioObjectUnknown)
        guard read(AudioObjectID(kAudioObjectSystemObject), Self.address(kAudioHardwarePropertyDefaultOutputDevice), into: &id),
              id != kAudioObjectUnknown
        else { return nil }
        return id
    }

    func volume(of device: AudioObjectID) -> Float32? {
        var volume: Float32 = 0
        return read(device, Self.address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, output: true), into: &volume)
            ? volume : nil
    }

    func isMuted(_ device: AudioObjectID) -> Bool? {
        var muted: UInt32 = 0
        return read(device, Self.address(kAudioDevicePropertyMute, output: true), into: &muted) ? muted != 0 : nil
    }

    func canSetVolume(_ device: AudioObjectID) -> Bool {
        isSettable(device, Self.address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, output: true))
    }

    func canSetMute(_ device: AudioObjectID) -> Bool {
        isSettable(device, Self.address(kAudioDevicePropertyMute, output: true))
    }

    func setVolume(_ device: AudioObjectID, _ value: Float32) -> Bool {
        var value = min(max(value, 0), 1)
        return write(device, Self.address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, output: true), &value)
    }

    func setMuted(_ device: AudioObjectID, _ muted: Bool) -> Bool {
        var value: UInt32 = muted ? 1 : 0
        return write(device, Self.address(kAudioDevicePropertyMute, output: true), &value)
    }

    func addListener(object: AudioObjectID, selector: AudioObjectPropertySelector, _ block: @escaping () -> Void) -> AudioListenerToken? {
        var address = Self.address(selector, output: object != AudioObjectID(kAudioObjectSystemObject))
        let listener: AudioObjectPropertyListenerBlock = { _, _ in
            MainActor.assumeIsolated { block() }
        }
        guard AudioObjectAddPropertyListenerBlock(object, &address, DispatchQueue.main, listener) == noErr else { return nil }
        nextID += 1
        let token = AudioListenerToken(nextID)
        registrations[token] = Registration(object: object, address: address, block: listener)
        return token
    }

    func removeListener(_ token: AudioListenerToken) {
        guard var registration = registrations.removeValue(forKey: token) else { return }
        _ = AudioObjectRemovePropertyListenerBlock(registration.object, &registration.address, DispatchQueue.main, registration.block)
    }

    private static func address(_ selector: AudioObjectPropertySelector, output: Bool = false) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: output ? kAudioObjectPropertyScopeOutput : kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
    }

    /// False when the property is missing or read-only.
    private func isSettable(_ object: AudioObjectID, _ address: AudioObjectPropertyAddress) -> Bool {
        var address = address
        guard AudioObjectHasProperty(object, &address) else { return false }
        var settable: DarwinBoolean = false
        return AudioObjectIsPropertySettable(object, &address, &settable) == noErr && settable.boolValue
    }

    private func write<T>(_ object: AudioObjectID, _ address: AudioObjectPropertyAddress, _ value: inout T) -> Bool {
        var address = address
        return AudioObjectSetPropertyData(object, &address, 0, nil, UInt32(MemoryLayout<T>.size), &value) == noErr
    }

    private func read<T>(_ object: AudioObjectID, _ address: AudioObjectPropertyAddress, into value: inout T) -> Bool {
        var address = address
        var size = UInt32(MemoryLayout<T>.size)
        return AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr
    }
}

import AudioToolbox
import CoreAudio
import Foundation
import Testing
@testable import Overhead

/// A HAL the test drives: devices with a volume and mute, listeners it fires by hand.
@MainActor
final class FakeAudioHardware: AudioHardware {
    struct Listener {
        let object: AudioObjectID
        let selector: AudioObjectPropertySelector
        let block: () -> Void
        let token: Int
    }

    var defaultDevice: AudioObjectID? = 40
    var volumes: [AudioObjectID: Float32] = [40: 0.5]
    var mutes: [AudioObjectID: Bool] = [40: false]
    private(set) var listeners: [Listener] = []
    private var nextToken = 0

    var settableVolume: Set<AudioObjectID> = [40]
    var settableMute: Set<AudioObjectID> = [40]
    /// Every set, in order: ("volume", value) or ("mute", 0/1).
    private(set) var sets: [(String, Float32)] = []
    /// What the device keeps of a written level (a real one may quantize it).
    var settle: (Float32) -> Float32 = { $0 }
    /// Readings returned before the stored level, oldest first (a lagging device).
    var staleReads: [Float32] = []
    /// Runs after each volume read (a route change between read and write).
    var afterRead: () -> Void = {}

    /// Runs after each default-output lookup with its count (an outside change at that moment).
    var afterLookup: (Int) -> Void = { _ in }
    private(set) var lookups = 0
    private(set) var volumeReads = 0

    func defaultOutputDevice() -> AudioObjectID? {
        lookups += 1
        defer { afterLookup(lookups) }
        return defaultDevice
    }
    func canSetVolume(_ device: AudioObjectID) -> Bool { settableVolume.contains(device) }
    func canSetMute(_ device: AudioObjectID) -> Bool { settableMute.contains(device) }

    func setVolume(_ device: AudioObjectID, _ value: Float32) -> Bool {
        guard canSetVolume(device) else { return false }
        volumes[device] = settle(value)
        sets.append(("volume", value))
        return true
    }

    func setMuted(_ device: AudioObjectID, _ muted: Bool) -> Bool {
        guard canSetMute(device) else { return false }
        mutes[device] = muted
        sets.append(("mute", muted ? 1 : 0))
        return true
    }
    func volume(of device: AudioObjectID) -> Float32? {
        volumeReads += 1
        defer { afterRead() }
        guard volumes[device] != nil, !staleReads.isEmpty else { return volumes[device] }
        return staleReads.removeFirst()
    }
    func isMuted(_ device: AudioObjectID) -> Bool? { mutes[device] }

    func addListener(object: AudioObjectID, selector: AudioObjectPropertySelector, _ block: @escaping () -> Void) -> AudioListenerToken? {
        nextToken += 1
        listeners.append(Listener(object: object, selector: selector, block: block, token: nextToken))
        return AudioListenerToken(nextToken)
    }

    func removeListener(_ token: AudioListenerToken) {
        listeners.removeAll { AudioListenerToken($0.token) == token }
    }

    func listening(on object: AudioObjectID) -> Set<AudioObjectPropertySelector> {
        Set(listeners.filter { $0.object == object }.map(\.selector))
    }

    func fire(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) {
        for listener in listeners where listener.object == object && listener.selector == selector {
            listener.block()
        }
    }
}

@MainActor
struct VolumeSourceTests {
    private let system = AudioObjectID(kAudioObjectSystemObject)

    private func make() -> (FakeAudioHardware, CoreAudioVolumeSource, Box) {
        let hardware = FakeAudioHardware()
        let source = CoreAudioVolumeSource(hardware: hardware)
        let box = Box()
        source.start { box.readings.append($0) }
        return (hardware, source, box)
    }

    final class Box { var readings: [VolumeReading] = [] }

    @Test func listensToTheDefaultDeviceAndTheDefaultChoice() {
        let (hardware, source, _) = make()
        defer { withExtendedLifetime(source) {} }
        #expect(hardware.listening(on: system) == [kAudioHardwarePropertyDefaultOutputDevice])
        #expect(hardware.listening(on: 40) == [kAudioHardwareServiceDeviceProperty_VirtualMainVolume, kAudioDevicePropertyMute])
    }

    @Test func aVolumeEventEmitsTheNewValue() {
        let (hardware, source, box) = make()
        defer { withExtendedLifetime(source) {} }
        hardware.volumes[40] = 0.44
        hardware.fire(40, kAudioHardwareServiceDeviceProperty_VirtualMainVolume)
        #expect(box.readings == [VolumeReading(value: Double(Float32(0.44)), muted: false)])
    }

    @Test func aMuteEventEmitsMuted() {
        let (hardware, source, box) = make()
        defer { withExtendedLifetime(source) {} }
        hardware.mutes[40] = true
        hardware.fire(40, kAudioDevicePropertyMute)
        #expect(box.readings == [VolumeReading(value: 0.5, muted: true)])
    }

    @Test func aDeviceWithoutMuteReadsAsNotMuted() {
        let (hardware, source, box) = make()
        defer { withExtendedLifetime(source) {} }
        hardware.mutes[40] = nil
        hardware.volumes[40] = 0.25
        hardware.fire(40, kAudioHardwareServiceDeviceProperty_VirtualMainVolume)
        #expect(box.readings == [VolumeReading(value: 0.25, muted: false)])
    }

    @Test func aDeviceChangeMovesTheListenersToTheNewDevice() {
        let (hardware, source, box) = make()
        defer { withExtendedLifetime(source) {} }
        hardware.defaultDevice = 77
        hardware.volumes[77] = 0.75
        hardware.mutes[77] = false
        hardware.fire(system, kAudioHardwarePropertyDefaultOutputDevice)
        #expect(hardware.listening(on: 40).isEmpty)
        #expect(hardware.listening(on: 77) == [kAudioHardwareServiceDeviceProperty_VirtualMainVolume, kAudioDevicePropertyMute])
        // Switching outputs is not a volume change: no strip for it.
        #expect(box.readings.isEmpty)
        hardware.volumes[77] = 0.8
        hardware.fire(77, kAudioHardwareServiceDeviceProperty_VirtualMainVolume)
        #expect(box.readings.map(\.value) == [Double(Float32(0.8))])
    }

    @Test func stopRemovesEveryListener() {
        let (hardware, source, _) = make()
        source.stop()
        #expect(hardware.listeners.isEmpty)
    }

    @Test func aRouteChangeIsReportedButStartingIsNot() {
        let hardware = FakeAudioHardware()
        let source = CoreAudioVolumeSource(hardware: hardware)
        var routes = 0
        source.start({ _ in }, outputChanged: { routes += 1 })
        #expect(routes == 0)
        hardware.defaultDevice = 77
        hardware.fire(system, kAudioHardwarePropertyDefaultOutputDevice)
        #expect(routes == 1)
    }

    @Test func settingMuteWritesOnlyTheMuteProperty() {
        let (hardware, source, _) = make()
        hardware.staleReads = [0.9]
        #expect(source.setMuted(true, on: 40))
        #expect(source.setMuted(false, on: 40))
        #expect(hardware.sets.map(\.0) == ["mute", "mute"])
        #expect(hardware.volumes[40] == 0.5)
    }

    @Test func muteIsNotWrittenToADeviceNoLongerTheDefault() {
        let (hardware, source, _) = make()
        hardware.defaultDevice = 77
        hardware.settableMute = [40, 77]
        #expect(!source.setMuted(true, on: 40))
        #expect(hardware.sets.isEmpty)
    }

    @Test func settingWritesTheLevelBeforeUnmuting() {
        let (hardware, source, _) = make()
        hardware.mutes[40] = true
        #expect(source.step(by: -1.0 / 16, on: 40) == VolumeReading(value: 0.4375, muted: false))
        #expect(hardware.sets.map(\.0) == ["volume", "mute"])
        #expect(hardware.mutes[40] == false)
    }

    @Test func aFailedLevelWriteLeavesTheOutputMuted() {
        let (hardware, source, _) = make()
        hardware.mutes[40] = true
        hardware.settableVolume = []
        #expect(source.step(by: -1.0 / 16, on: 40) == nil)
        #expect(hardware.mutes[40] == true)
        #expect(hardware.sets.isEmpty)
    }

    @Test func aDeviceNoLongerTheDefaultIsNotWritten() {
        let (hardware, source, _) = make()
        hardware.defaultDevice = 77
        hardware.volumes[77] = 0.75
        #expect(source.step(by: -1.0 / 16, on: 40) == nil)
        #expect(hardware.sets.isEmpty)
    }

    /// The step is taken from the one read right before the write.
    @Test func aStepIsTakenFromTheReadRightBeforeTheWrite() {
        let (hardware, source, _) = make()
        hardware.volumes[40] = 1.0
        hardware.staleReads = [0.1]
        #expect(source.step(by: -1.0 / 16, on: 40) == VolumeReading(value: 0.0625, muted: false))
        #expect(hardware.sets.filter { $0.0 == "volume" }.map(\.1) == [0.0625])
        #expect(hardware.volumeReads == 1)
    }

    @Test func currentReadsTheDefaultDeviceNow() {
        let (hardware, source, _) = make()
        hardware.volumes[40] = 1.0
        #expect(source.current() == VolumeReading(value: 1.0, muted: false))
        hardware.defaultDevice = nil
        #expect(source.current() == nil)
    }
}

/// The real HAL on this Mac: the default output answers the volume property with a level in
/// 0...1, and a listener registers and is removed. Reads only; changes nothing.
@MainActor
struct VolumeSourceContractTests {
    @Test func theRealDefaultOutputReportsAVolumeAndAcceptsListeners() throws {
        let hardware = CoreAudioHardware()
        let device = try #require(hardware.defaultOutputDevice())
        let volume = try #require(hardware.volume(of: device))
        #expect((0...1).contains(volume))
        // Asking whether the volume can be set answers without changing anything.
        _ = hardware.canSetVolume(device)
        _ = hardware.canSetMute(device)
        let token = try #require(hardware.addListener(object: device, selector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume) {})
        hardware.removeListener(token)
    }
}

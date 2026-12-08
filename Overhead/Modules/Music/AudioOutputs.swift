import CoreAudio
import Foundation

/// A device sound can play through.
struct AudioOutputDevice: Equatable, Identifiable, Sendable {
    enum Kind: Equatable, Sendable {
        case builtIn, bluetooth, airPlay, usb, display, other

        var symbol: String {
            switch self {
            case .builtIn: "laptopcomputer"
            case .bluetooth: "headphones"
            case .airPlay: "airplay.audio"
            case .usb: "hifispeaker"
            case .display: "display"
            case .other: "speaker.wave.2"
            }
        }
    }

    var id: AudioObjectID
    var name: String
    var kind: Kind
}

/// The Mac's output devices: CoreAudio in the app, a fake in tests.
@MainActor
protocol AudioOutputs: AnyObject {
    func devices() -> [AudioOutputDevice]
    func defaultDevice() -> AudioOutputDevice.ID?
    /// Makes the device the default output; false if CoreAudio refused.
    func setDefault(_ id: AudioOutputDevice.ID) -> Bool
}

/// Public CoreAudio: the system object's device list filtered to devices with output streams,
/// and the default output device, read and set. No entitlement, no prompt.
@MainActor
final class CoreAudioOutputs: AudioOutputs {
    private let system = AudioObjectID(kAudioObjectSystemObject)

    func devices() -> [AudioOutputDevice] {
        var address = Self.address(kAudioHardwarePropertyDevices)
        let ids: [AudioObjectID] = Self.array(of: system, &address)
        return ids.compactMap { id in
            guard Self.hasOutputStreams(id), let name = Self.name(of: id) else { return nil }
            return AudioOutputDevice(id: id, name: name, kind: Self.kind(of: id))
        }
    }

    func defaultDevice() -> AudioOutputDevice.ID? {
        var address = Self.address(kAudioHardwarePropertyDefaultOutputDevice)
        var id = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = AudioObjectGetPropertyData(system, &address, 0, nil, &size, &id)
        guard status == noErr, id != kAudioObjectUnknown else { return nil }
        return id
    }

    func setDefault(_ id: AudioOutputDevice.ID) -> Bool {
        var address = Self.address(kAudioHardwarePropertyDefaultOutputDevice)
        var device = id
        let size = UInt32(MemoryLayout<AudioObjectID>.size)
        return AudioObjectSetPropertyData(system, &address, 0, nil, size, &device) == noErr
    }

    private static func address(
        _ selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
    ) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    private static func array<T>(of object: AudioObjectID, _ address: inout AudioObjectPropertyAddress) -> [T] {
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(object, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        let count = Int(size) / MemoryLayout<T>.stride
        let buffer = UnsafeMutablePointer<T>.allocate(capacity: count)
        defer { buffer.deallocate() }
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, buffer) == noErr else { return [] }
        return Array(UnsafeBufferPointer(start: buffer, count: Int(size) / MemoryLayout<T>.stride))
    }

    private static func hasOutputStreams(_ id: AudioObjectID) -> Bool {
        var address = address(kAudioDevicePropertyStreams, scope: kAudioObjectPropertyScopeOutput)
        var size: UInt32 = 0
        return AudioObjectGetPropertyDataSize(id, &address, 0, nil, &size) == noErr && size > 0
    }

    /// The header says the caller releases the returned CFString: `Unmanaged` takes it retained.
    private static func name(of id: AudioObjectID) -> String? {
        var address = address(kAudioObjectPropertyName)
        var name: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &name) == noErr,
              let name else { return nil }
        return name.takeRetainedValue() as String
    }

    private static func kind(of id: AudioObjectID) -> AudioOutputDevice.Kind {
        var address = address(kAudioDevicePropertyTransportType)
        var transport: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &transport) == noErr else { return .other }
        switch transport {
        case kAudioDeviceTransportTypeBuiltIn: return .builtIn
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE: return .bluetooth
        case kAudioDeviceTransportTypeAirPlay: return .airPlay
        case kAudioDeviceTransportTypeUSB: return .usb
        case kAudioDeviceTransportTypeHDMI, kAudioDeviceTransportTypeDisplayPort: return .display
        default: return .other
        }
    }
}

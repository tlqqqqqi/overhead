import Darwin
import Foundation
import IOKit

// Temperatures and fans: reliability class 3.
// Temperatures come from the private IOHID event system (`IOHIDEventSystemClient*`), resolved at
// run time with dlsym so nothing private is linked: if a symbol is gone, the reader throws and
// only the sensors tile hides. Fans come from the AppleSMC user client, read only; a Mac
// without fans (an Air) has no `FNum` key, so it shows no fan UI. No code is copied from other monitors; the SMC struct
// layout mirrors the kernel's SMCKeyData_t, which open-source monitors (Stats, MIT) document.

struct SensorReading: Equatable, Sendable {
    var name: String
    var celsius: Double
}

struct FanReading: Equatable, Sendable {
    var index: Int
    var rpm: Double
}

struct SensorStats: Equatable, Sendable {
    /// Usable readings, in the order read.
    var readings: [SensorReading]
    var fans: [FanReading]

    /// Drops calibration entries (`tcal`) and impossible values (at or below 0, above 130).
    /// Throws when nothing usable is left.
    init(readings: [SensorReading], fans: [FanReading]) throws {
        self.readings = readings.filter { reading in
            !reading.name.contains("tcal") && reading.celsius > 0 && reading.celsius < 130
        }
        self.fans = fans
        guard !self.readings.isEmpty else { throw ReaderUnavailable("no usable temperature sensor") }
    }

    /// The hottest SoC die sensor (`tdie`), the figure iStat Menus calls CPU.
    var soc: Double? { readings.filter { $0.name.contains("tdie") }.map(\.celsius).max() }
    var battery: Double? { Self.average(readings.filter { $0.name.hasPrefix("gas gauge battery") }) }
    var ssd: Double? { readings.first { $0.name.hasPrefix("NAND") }?.celsius }
    var hottest: Double? { readings.map(\.celsius).max() }

    private static func average(_ readings: [SensorReading]) -> Double? {
        guard !readings.isEmpty else { return nil }
        return readings.map(\.celsius).reduce(0, +) / Double(readings.count)
    }
}

// MARK: - SMC values

enum SMCValue {
    enum KeyResult: Equatable {
        case notFound
        case value(type: String, bytes: [UInt8])
    }

    /// `FNum` holds the fan count; a Mac without fans has no such key.
    static func fanCount(fromKeyResult result: KeyResult) -> Int {
        guard case let .value(type, bytes) = result, let count = decode(type: type, bytes: bytes) else { return 0 }
        return Int(count)
    }

    /// Decodes the SMC types fans use: `flt ` (little-endian Float on Apple Silicon), `fpe2`
    /// (big-endian unsigned 14.2 fixed point on Intel), `ui8 `, `ui16`.
    static func decode(type: String, bytes: [UInt8]) -> Double? {
        switch type {
        case "flt " where bytes.count >= 4:
            let bits = UInt32(bytes[0]) | UInt32(bytes[1]) << 8 | UInt32(bytes[2]) << 16 | UInt32(bytes[3]) << 24
            return Double(Float(bitPattern: bits))
        case "fpe2" where bytes.count >= 2:
            return Double(UInt16(bytes[0]) << 8 | UInt16(bytes[1])) / 4
        case "ui8 " where !bytes.isEmpty:
            return Double(bytes[0])
        case "ui16" where bytes.count >= 2:
            return Double(UInt16(bytes[0]) << 8 | UInt16(bytes[1]))
        default:
            return nil
        }
    }
}

/// A read-only AppleSMC connection.
private final class SMCConnection {
    private struct Version { var major: UInt8 = 0, minor: UInt8 = 0, build: UInt8 = 0, reserved: UInt8 = 0; var release: UInt16 = 0 }
    private struct PowerLimit { var version: UInt16 = 0, length: UInt16 = 0; var cpu: UInt32 = 0, gpu: UInt32 = 0, memory: UInt32 = 0 }
    // Padded to its C size (12): Swift places the next field right after a struct's size.
    private struct KeyInfo { var dataSize: UInt32 = 0, dataType: UInt32 = 0; var attributes: UInt8 = 0; var padding: (UInt8, UInt8, UInt8) = (0, 0, 0) }
    private struct KeyData {
        var key: UInt32 = 0
        var version = Version()
        var powerLimit = PowerLimit()
        var keyInfo = KeyInfo()
        var result: UInt8 = 0, status: UInt8 = 0, data8: UInt8 = 0
        var data32: UInt32 = 0
        var bytes: (UInt64, UInt64, UInt64, UInt64) = (0, 0, 0, 0)
    }

    private static let handleEvent: UInt32 = 2
    private static let readKey: UInt8 = 5
    private static let keyInfo: UInt8 = 9

    private var connection: io_connect_t = 0

    init?() {
        guard MemoryLayout<KeyData>.stride == 80 else { return nil }
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard service != IO_OBJECT_NULL else { return nil }
        defer { IOObjectRelease(service) }
        guard IOServiceOpen(service, mach_task_self_, 0, &connection) == KERN_SUCCESS else { return nil }
    }

    deinit { IOServiceClose(connection) }

    func read(_ key: String) -> SMCValue.KeyResult? {
        let code = key.utf8.reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
        var request = KeyData()
        request.key = code
        request.data8 = Self.keyInfo
        guard let info = call(&request) else { return nil }
        // 132: kSMCKeyNotFound.
        if info.result == 132 { return .notFound }
        guard info.result == 0 else { return nil }
        var valueRequest = KeyData()
        valueRequest.key = code
        valueRequest.keyInfo.dataSize = info.keyInfo.dataSize
        valueRequest.data8 = Self.readKey
        guard let value = call(&valueRequest), value.result == 0 else { return nil }
        let type = info.keyInfo.dataType
        let typeName = String(decoding: [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: type >> $0) }, as: UTF8.self)
        let all = withUnsafeBytes(of: value.bytes) { Array($0) }
        return .value(type: typeName, bytes: Array(all.prefix(Int(info.keyInfo.dataSize))))
    }

    private func call(_ input: inout KeyData) -> KeyData? {
        var output = KeyData()
        var outputSize = MemoryLayout<KeyData>.stride
        let result = IOConnectCallStructMethod(connection, Self.handleEvent, &input, MemoryLayout<KeyData>.stride, &output, &outputSize)
        return result == KERN_SUCCESS ? output : nil
    }
}

// MARK: - IOHID thermal sensors

/// The private IOHID event system calls, resolved once.
private struct HIDThermal {
    typealias Create = @convention(c) (CFAllocator?) -> Unmanaged<AnyObject>?
    typealias SetMatching = @convention(c) (AnyObject, CFDictionary) -> Void
    typealias CopyServices = @convention(c) (AnyObject) -> Unmanaged<CFArray>?
    typealias CopyProperty = @convention(c) (AnyObject, CFString) -> Unmanaged<AnyObject>?
    typealias CopyEvent = @convention(c) (AnyObject, Int64, Int32, Int64) -> Unmanaged<AnyObject>?
    typealias GetFloat = @convention(c) (AnyObject, Int32) -> Double

    /// kIOHIDEventTypeTemperature, and its level field (type << 16).
    static let temperatureEvent: Int64 = 15
    static let temperatureField: Int32 = 15 << 16

    let create: Create
    let setMatching: SetMatching
    let copyServices: CopyServices
    let copyProperty: CopyProperty
    let copyEvent: CopyEvent
    let getFloat: GetFloat

    init?() {
        guard let handle = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_NOW) else { return nil }
        func load<T>(_ name: String, _ type: T.Type) -> T? {
            dlsym(handle, name).map { unsafeBitCast($0, to: type) }
        }
        guard let create = load("IOHIDEventSystemClientCreate", Create.self),
              let setMatching = load("IOHIDEventSystemClientSetMatching", SetMatching.self),
              let copyServices = load("IOHIDEventSystemClientCopyServices", CopyServices.self),
              let copyProperty = load("IOHIDServiceClientCopyProperty", CopyProperty.self),
              let copyEvent = load("IOHIDServiceClientCopyEvent", CopyEvent.self),
              let getFloat = load("IOHIDEventGetFloatValue", GetFloat.self)
        else { return nil }
        self.create = create
        self.setMatching = setMatching
        self.copyServices = copyServices
        self.copyProperty = copyProperty
        self.copyEvent = copyEvent
        self.getFloat = getFloat
    }
}

final class LiveSensorReader: MetricReader, @unchecked Sendable {
    // Used from the sampler's actor only.
    private let hid = HIDThermal()
    private var client: AnyObject?
    private var services: [(service: AnyObject, name: String)] = []
    private let smc = SMCConnection()
    private lazy var fanCount: Int = smc?.read("FNum").map(SMCValue.fanCount(fromKeyResult:)) ?? 0

    func read() throws -> SensorStats {
        guard let hid else { throw ReaderUnavailable("IOHID event system symbols not found") }
        if services.isEmpty { connect(hid) }
        let readings = services.compactMap { entry -> SensorReading? in
            guard let event = hid.copyEvent(entry.service, HIDThermal.temperatureEvent, 0, 0)?.takeRetainedValue() else { return nil }
            return SensorReading(name: entry.name, celsius: hid.getFloat(event, HIDThermal.temperatureField))
        }
        return try SensorStats(readings: readings, fans: fans())
    }

    private func connect(_ hid: HIDThermal) {
        guard let client = hid.create(kCFAllocatorDefault)?.takeRetainedValue() else { return }
        // Apple vendor page 0xff00, usage 5: temperature sensors.
        hid.setMatching(client, ["PrimaryUsagePage": 0xff00, "PrimaryUsage": 5] as CFDictionary)
        let list = hid.copyServices(client)?.takeRetainedValue() as? [AnyObject] ?? []
        self.client = client
        services = list.map { service in
            let name = hid.copyProperty(service, "Product" as CFString)?.takeRetainedValue() as? String
            return (service, name ?? "Sensor")
        }
    }

    private func fans() -> [FanReading] {
        guard fanCount > 0, let smc else { return [] }
        return (0..<fanCount).compactMap { index in
            guard case let .value(type, bytes)? = smc.read("F\(index)Ac"),
                  let rpm = SMCValue.decode(type: type, bytes: bytes)
            else { return nil }
            return FanReading(index: index, rpm: rpm)
        }
    }
}

import Foundation
import IOKit

// Readers for undocumented but read-only IORegistry properties (reliability class 2):
// GPU utilisation from `IOAccelerator` and battery details from
// `AppleSmartBattery`. No private symbols; a missing key throws and hides only that tile.

enum Registry {
    /// One property of the first service of a class.
    static func property(_ key: String, ofClass className: String) -> Any? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching(className))
        guard service != IO_OBJECT_NULL else { return nil }
        defer { IOObjectRelease(service) }
        return IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
    }

    /// Every property of the first service of a class.
    static func properties(ofClass className: String) -> [String: Any]? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching(className))
        guard service != IO_OBJECT_NULL else { return nil }
        defer { IOObjectRelease(service) }
        var properties: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(service, &properties, kCFAllocatorDefault, 0) == KERN_SUCCESS else { return nil }
        return properties?.takeRetainedValue() as? [String: Any]
    }

    static func number(_ value: Any?) -> NSNumber? { value as? NSNumber }
}

// MARK: - GPU

struct GPUStats: Equatable, Sendable {
    /// 0...1.
    var utilization: Double
    var renderer: Double?
    var tiler: Double?
    var memoryInUseBytes: UInt64?

    init(utilization: Double, renderer: Double? = nil, tiler: Double? = nil, memoryInUseBytes: UInt64? = nil) {
        self.utilization = utilization
        self.renderer = renderer
        self.tiler = tiler
        self.memoryInUseBytes = memoryInUseBytes
    }

    /// Parses `IOAccelerator`'s `PerformanceStatistics`.
    init(performanceStatistics stats: [String: Any]) throws {
        guard let device = Registry.number(stats["Device Utilization %"]) else {
            throw ReaderUnavailable("IOAccelerator PerformanceStatistics has no Device Utilization %")
        }
        utilization = Self.share(device)
        renderer = Registry.number(stats["Renderer Utilization %"]).map(Self.share)
        tiler = Registry.number(stats["Tiler Utilization %"]).map(Self.share)
        memoryInUseBytes = Registry.number(stats["In use system memory"])?.uint64Value
    }

    private static func share(_ percent: NSNumber) -> Double {
        min(max(percent.doubleValue / 100, 0), 1)
    }
}

struct LiveGPUReader: MetricReader {
    func read() throws -> GPUStats {
        guard let stats = Registry.property("PerformanceStatistics", ofClass: "IOAccelerator") as? [String: Any] else {
            throw ReaderUnavailable("no IOAccelerator PerformanceStatistics")
        }
        return try GPUStats(performanceStatistics: stats)
    }
}

// MARK: - Battery details

struct BatteryDetails: Equatable, Sendable {
    var cycleCount: Int
    /// Full charge capacity against design capacity, as System Settings shows it.
    var healthPercent: Int?
    /// Into (+) or out of (-) the battery, in watts.
    var batteryWatts: Double?
    /// What the whole Mac draws, in watts (`PowerTelemetryData.SystemLoad`, mW).
    var systemWatts: Double?

    init(cycleCount: Int, healthPercent: Int? = nil, batteryWatts: Double? = nil, systemWatts: Double? = nil) {
        self.cycleCount = cycleCount
        self.healthPercent = healthPercent
        self.batteryWatts = batteryWatts
        self.systemWatts = systemWatts
    }

    /// Parses `AppleSmartBattery`'s properties. On macOS 27 the capacities sit in `BatteryData`;
    /// older releases had `AppleRawMaxCapacity` and `DesignCapacity` at the top.
    init(registry: [String: Any]) throws {
        guard let cycles = Registry.number(registry["CycleCount"]) else {
            throw ReaderUnavailable("AppleSmartBattery has no CycleCount")
        }
        cycleCount = cycles.intValue
        let data = registry["BatteryData"] as? [String: Any] ?? [:]
        let design = Registry.number(data["DesignCapacity"] ?? registry["DesignCapacity"])?.doubleValue
        let full = Registry.number(data["NominalChargeCapacity"] ?? registry["AppleRawMaxCapacity"])?.doubleValue
        if let design, let full, design > 0 {
            healthPercent = Int((full / design * 100).rounded())
        }
        // Amperage is signed (negative while discharging) but stored as an unsigned pattern;
        // `int64Value` reinterprets it.
        if let volts = Registry.number(registry["Voltage"])?.doubleValue,
           let amps = Registry.number(registry["InstantAmperage"] ?? registry["Amperage"])?.int64Value {
            batteryWatts = volts / 1000 * Double(amps) / 1000
        }
        let telemetry = registry["PowerTelemetryData"] as? [String: Any] ?? [:]
        systemWatts = Registry.number(telemetry["SystemLoad"]).map { $0.doubleValue / 1000 }
    }
}

struct LiveBatteryDetailsReader: MetricReader {
    func read() throws -> BatteryDetails {
        guard let properties = Registry.properties(ofClass: "AppleSmartBattery") else {
            throw ReaderUnavailable("no AppleSmartBattery")
        }
        return try BatteryDetails(registry: properties)
    }
}

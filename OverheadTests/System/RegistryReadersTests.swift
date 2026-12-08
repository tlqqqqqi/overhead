import Foundation
import Testing
@testable import Overhead

/// Dictionaries captured with `ioreg` on an Apple silicon MacBook Air, macOS 27 (values only, nothing
/// identifying).
struct GPUStatsParsingTests {
    private let captured: [String: Any] = [
        "In use system memory (driver)": 0, "Alloc system memory": 1_751_711_744,
        "Tiler Utilization %": 21, "recoveryCount": 0, "Renderer Utilization %": 20,
        "Device Utilization %": 21, "In use system memory": 440_352_768,
    ]

    @Test func utilisationAndMemoryComeFromPerformanceStatistics() throws {
        let gpu = try GPUStats(performanceStatistics: captured)
        #expect(gpu.utilization == 0.21)
        #expect(gpu.renderer == 0.20)
        #expect(gpu.tiler == 0.21)
        #expect(gpu.memoryInUseBytes == 440_352_768)
    }

    @Test func withoutDeviceUtilisationTheGPUIsUnavailable() {
        var broken = captured
        broken["Device Utilization %"] = nil
        #expect(throws: ReaderUnavailable.self) { try GPUStats(performanceStatistics: broken) }
    }

    @Test func optionalFiguresMayBeMissing() throws {
        let gpu = try GPUStats(performanceStatistics: ["Device Utilization %": 5])
        #expect(gpu.renderer == nil)
        #expect(gpu.memoryInUseBytes == nil)
    }
}

struct BatteryDetailsParsingTests {
    /// Amperage is a signed value the registry stores as an unsigned 64-bit pattern.
    private let captured: [String: Any] = [
        "CycleCount": 427,
        "Voltage": 12_765,
        "InstantAmperage": NSNumber(value: UInt64(18_446_744_073_709_550_604)),
        "MaxCapacity": 100,
        "BatteryData": ["DesignCapacity": 4_563, "NominalChargeCapacity": 3_999, "FullChargeCapacity": 3_872] as [String: Any],
        "PowerTelemetryData": ["SystemLoad": 13_115, "SystemPowerIn": 0] as [String: Any],
    ]

    @Test func cyclesHealthAndPowerAreParsed() throws {
        let details = try BatteryDetails(registry: captured)
        #expect(details.cycleCount == 427)
        #expect(details.healthPercent == 88)       // 3999 / 4563
        let watts = try #require(details.batteryWatts)
        #expect(abs(watts - (-12.92)) < 0.01)      // 12.765 V x -1.012 A, discharging
        #expect(details.systemWatts == 13.115)
    }

    @Test func healthFallsBackToTheRawMaxCapacity() throws {
        var older = captured
        older["BatteryData"] = nil
        older["AppleRawMaxCapacity"] = 4_000
        older["DesignCapacity"] = 5_000
        #expect(try BatteryDetails(registry: older).healthPercent == 80)
    }

    @Test func missingFiguresAreLeftOutNotGuessed() throws {
        let details = try BatteryDetails(registry: ["CycleCount": 3])
        #expect(details.healthPercent == nil)
        #expect(details.batteryWatts == nil)
        #expect(details.systemWatts == nil)
    }

    @Test func withoutACycleCountTheDetailsAreUnavailable() {
        var broken = captured
        broken["CycleCount"] = nil
        #expect(throws: ReaderUnavailable.self) { try BatteryDetails(registry: broken) }
    }
}

struct LiveRegistryContractTests {
    @Test func theGPUAndTheBatteryRegistryAreReadOnThisMac() throws {
        let gpu = try LiveGPUReader().read()
        #expect((0...1).contains(gpu.utilization))
        let battery = try LiveBatteryDetailsReader().read()
        #expect(battery.cycleCount > 0)
        #expect((1...120).contains(battery.healthPercent ?? 0))
    }
}

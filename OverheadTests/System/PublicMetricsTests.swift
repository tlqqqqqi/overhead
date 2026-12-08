import Foundation
import Testing
@testable import Overhead

struct CPUMathTests {
    @Test func busyShareIsUserPlusSystemPlusNiceOverAllTicks() {
        let old = CoreTicks(user: 100, system: 50, idle: 800, nice: 0)
        let new = CoreTicks(user: 160, system: 70, idle: 900, nice: 20)
        let load = CPUMath.load(from: old, to: new)
        // 80 user (incl. nice) + 20 system of 200 ticks.
        #expect(load.user == 0.4)
        #expect(load.system == 0.1)
        #expect(load.total == 0.5)
    }

    @Test func tickCountersThatWrapStillGiveTheRightShare() {
        let old = CoreTicks(user: UInt32.max - 9, system: 0, idle: 100, nice: 0)
        let new = CoreTicks(user: 10, system: 0, idle: 120, nice: 0)
        // 20 user ticks across the wrap, 20 idle.
        #expect(CPUMath.load(from: old, to: new).total == 0.5)
    }

    @Test func noTicksBetweenReadingsIsIdle() {
        let ticks = CoreTicks(user: 5, system: 5, idle: 5, nice: 0)
        #expect(CPUMath.load(from: ticks, to: ticks).total == 0)
    }

    @Test func coresSplitIntoPerformanceAndEfficiencyFromTheirClusterTypes() {
        let kinds = CoreLayout.kinds(clusterTypes: [0: "E", 1: "E", 2: "P", 3: "P"], count: 4)
        #expect(kinds == [.efficiency, .efficiency, .performance, .performance])
    }

    @Test func aCoreWithNoClusterTypeIsUnknown() {
        #expect(CoreLayout.kinds(clusterTypes: [0: "E"], count: 2) == [.efficiency, .unknown])
    }

    @Test func statsAverageAllCoresAndEachKind() {
        let stats = CPUStats(cores: [
            CoreUsage(kind: .efficiency, load: CoreLoad(user: 0.2, system: 0)),
            CoreUsage(kind: .efficiency, load: CoreLoad(user: 0.4, system: 0)),
            CoreUsage(kind: .performance, load: CoreLoad(user: 0.8, system: 0.2)),
            CoreUsage(kind: .performance, load: CoreLoad(user: 0.6, system: 0.2)),
        ], loadAverage: [1, 2, 3], uptime: 60)
        #expect(abs(stats.total - 0.6) < 1e-9)
        #expect(abs(stats.efficiency! - 0.3) < 1e-9)
        #expect(abs(stats.performance! - 0.9) < 1e-9)
        #expect(abs(stats.system - 0.1) < 1e-9)
    }

    @Test func noCoresOfAKindLeavesItsAverageEmpty() {
        let stats = CPUStats(cores: [CoreUsage(kind: .unknown, load: CoreLoad(user: 0.5, system: 0))], loadAverage: [], uptime: 0)
        #expect(stats.performance == nil)
        #expect(stats.efficiency == nil)
    }
}

struct CounterMathTests {
    @Test func aRisingCounterGivesItsDifference() {
        #expect(CounterMath.delta(from: 1_000, to: 1_500) == 500)
    }

    @Test func aSixtyFourBitCounterThatGoesBackWasResetAndGivesNothing() {
        #expect(CounterMath.delta(from: 1_000, to: 200) == nil)
    }

    @Test func aThirtyTwoBitCounterNearItsTopWrapsAround() {
        let old = UInt64(UInt32.max) - 99
        #expect(CounterMath.delta(from: old, to: 50, width: .bits32) == 150)
    }

    @Test func aThirtyTwoBitCounterFarFromItsTopThatGoesBackWasReset() {
        #expect(CounterMath.delta(from: 10_000, to: 50, width: .bits32) == nil)
    }

    @Test func rateIsTheDifferenceOverTheElapsedSeconds() {
        #expect(CounterMath.rate(from: 0, to: 4_000, seconds: 2) == 2_000)
    }

    @Test func noElapsedTimeGivesNoRate() {
        #expect(CounterMath.rate(from: 0, to: 4_000, seconds: 0) == nil)
    }

    @Test func networkRatesPairInterfacesByNameAndSkipNewOrResetOnes() {
        let previous = [
            InterfaceCounters(name: "en0", bytesIn: 1_000, bytesOut: 500),
            InterfaceCounters(name: "utun4", bytesIn: 9_000, bytesOut: 9_000),
        ]
        let current = [
            InterfaceCounters(name: "en0", bytesIn: 3_000, bytesOut: 1_500),
            InterfaceCounters(name: "utun4", bytesIn: 10, bytesOut: 10),
            InterfaceCounters(name: "en5", bytesIn: 100, bytesOut: 100),
        ]
        let rates = NetworkMath.rates(previous: previous, current: current, seconds: 2)
        #expect(rates.map(\.name) == ["en0", "utun4", "en5"])
        #expect(rates[0].inPerSecond == 1_000)
        #expect(rates[0].outPerSecond == 500)
        #expect(rates[1].inPerSecond == 0)
        #expect(rates[2].inPerSecond == 0)
    }

    @Test func networkTotalsUseThePrimaryInterfaceWhenKnown() {
        let stats = NetworkStats(interfaces: [
            InterfaceRate(name: "en0", inPerSecond: 100, outPerSecond: 10),
            InterfaceRate(name: "utun4", inPerSecond: 90, outPerSecond: 9),
        ], primary: "en0")
        #expect(stats.inPerSecond == 100)
        #expect(stats.outPerSecond == 10)
        let none = NetworkStats(interfaces: stats.interfaces, primary: nil)
        #expect(none.inPerSecond == 190)
    }

    @Test func diskRatesComeFromTheByteCounters() {
        let old = DiskRaw(bytesRead: 0, bytesWritten: 1_000, freeBytes: 10, totalBytes: 20)
        let new = DiskRaw(bytesRead: 3_000, bytesWritten: 1_000, freeBytes: 9, totalBytes: 20)
        let stats = DiskStats(previous: old, current: new, seconds: 3)
        #expect(stats.readPerSecond == 1_000)
        #expect(stats.writePerSecond == 0)
        #expect(stats.freeBytes == 9)
        #expect(stats.usedFraction == 11.0 / 20.0)
    }

    @Test func aResetDiskCounterReadsAsNoTraffic() {
        let old = DiskRaw(bytesRead: 9_000, bytesWritten: 9_000, freeBytes: nil, totalBytes: nil)
        let new = DiskRaw(bytesRead: 10, bytesWritten: 10, freeBytes: nil, totalBytes: nil)
        let stats = DiskStats(previous: old, current: new, seconds: 1)
        #expect(stats.readPerSecond == 0)
        #expect(stats.usedFraction == nil)
    }
}

struct MemoryStatsTests {
    private let page: UInt64 = 16_384

    private func raw(pressure: Int = 1) -> MemoryRaw {
        MemoryRaw(
            totalBytes: 1_000 * page,
            pageSize: page,
            free: 50, active: 300, inactive: 200, speculative: 10, wired: 150, compressed: 100,
            internal: 400, purgeable: 20, external: 180,
            pressureLevel: pressure,
            swapUsedBytes: 2_000, swapTotalBytes: 4_000
        )
    }

    @Test func categoriesFollowActivityMonitor() {
        let stats = MemoryStats(raw())
        #expect(stats.app == 380 * page)          // internal - purgeable
        #expect(stats.wired == 150 * page)
        #expect(stats.compressed == 100 * page)
        #expect(stats.cached == 200 * page)       // external + purgeable
        #expect(stats.used == 630 * page)         // app + wired + compressed
        #expect(stats.free == 170 * page)         // total - used - cached
        #expect(stats.usedFraction == 0.63)
        #expect(stats.swapUsedBytes == 2_000)
    }

    @Test func purgeableAboveInternalNeverGoesNegative() {
        var r = raw()
        r.purgeable = 500
        #expect(MemoryStats(r).app == 0)
    }

    @Test func kernelPressureLevelsMapToNormalWarningCritical() {
        #expect(MemoryStats(raw(pressure: 1)).pressure == .normal)
        #expect(MemoryStats(raw(pressure: 2)).pressure == .warning)
        #expect(MemoryStats(raw(pressure: 4)).pressure == .critical)
        #expect(MemoryStats(raw(pressure: 0)).pressure == .normal)
    }
}

struct BatteryRawTests {
    private let unplugged: [String: Any] = [
        "Type": "InternalBattery", "Current Capacity": 83, "Max Capacity": 100,
        "Is Charging": false, "Power Source State": "Battery Power", "Time to Empty": 271,
        "Time to Full Charge": -1, "Is Charged": false,
    ]

    @Test func anUnpluggedBatteryReportsItsPercentAndTimeLeft() {
        let battery = BatteryRaw(description: unplugged)
        #expect(battery == BatteryRaw(percent: 83, isCharging: false, onAC: false, minutesToEmpty: 271))
    }

    @Test func stillCalculatingLeavesTheTimeEmpty() {
        var description = unplugged
        description["Time to Empty"] = -1
        #expect(BatteryRaw(description: description)?.minutesToEmpty == nil)
    }

    /// plugging the charger in and out showed nothing. macOS starts charging
    /// seconds later, or holds the charge (Optimized Charging); the adapter itself is instant.
    @Test func onTheAdapterCountsAsPoweredEvenWhileTheChargeIsHeld() {
        #expect(BatteryRaw(percent: 80, isCharging: false, onAC: true).isPowered)
        #expect(BatteryRaw(percent: 50, isCharging: true, onAC: true).isPowered)
        #expect(!BatteryRaw(percent: 50, isCharging: false, onAC: false).isPowered)
    }

    @Test func chargingReportsTimeToFull() {
        var description = unplugged
        description["Is Charging"] = true
        description["Power Source State"] = "AC Power"
        description["Time to Full Charge"] = 40
        let battery = BatteryRaw(description: description)
        #expect(battery?.onAC == true)
        #expect(battery?.minutesToFull == 40)
        #expect(battery?.minutesToEmpty == nil)
    }

    @Test func aSourceThatIsNotAnInternalBatteryIsIgnored() {
        var description = unplugged
        description["Type"] = "UPS"
        #expect(BatteryRaw(description: description) == nil)
    }
}

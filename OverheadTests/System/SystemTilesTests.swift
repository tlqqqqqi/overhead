import Foundation
import Testing
@testable import Overhead

struct SystemTilesTests {
    private func fullSnapshot() -> StatsSnapshot {
        var snapshot = StatsSnapshot()
        snapshot.cpu = CPUStats(cores: [
            CoreUsage(kind: .efficiency, load: CoreLoad(user: 0.1, system: 0)),
            CoreUsage(kind: .performance, load: CoreLoad(user: 0.3, system: 0.1)),
        ], loadAverage: [1, 1, 1], uptime: 3_600)
        snapshot.memory = MemoryStats(MemoryRaw(
            totalBytes: 100, pageSize: 1, free: 10, active: 0, inactive: 0, speculative: 0, wired: 20, compressed: 10,
            internal: 30, purgeable: 0, external: 10, pressureLevel: 2, swapUsedBytes: 0, swapTotalBytes: 0
        ))
        snapshot.gpu = GPUStats(utilization: 0.2)
        snapshot.network = NetworkStats(interfaces: [InterfaceRate(name: "en0", inPerSecond: 1_234_000, outPerSecond: 0)], primary: "en0")
        snapshot.disk = DiskStats(readPerSecond: 0, writePerSecond: 0, freeBytes: 100_000_000_000, totalBytes: 500_000_000_000)
        snapshot.battery = BatteryRaw(percent: 83, isCharging: false, onAC: false, minutesToEmpty: 271)
        snapshot.sensors = try? SensorStats(readings: [SensorReading(name: "PMU tdie1", celsius: 48.6)], fans: [])
        for group in MetricGroup.allCases { snapshot.availability[group] = .available }
        snapshot.availability[.power] = .unavailable("frozen")
        return snapshot
    }

    @Test func everyReadableGroupHasATileInAFixedOrder() {
        let tiles = SystemTiles.tiles(fullSnapshot())
        #expect(tiles.map(\.id) == [.cpu, .memory, .gpu, .network, .disk, .battery, .sensors])
    }

    @Test func anUnavailableReaderHidesItsTileAndNothingElse() {
        var snapshot = fullSnapshot()
        snapshot.availability[.sensors] = .unavailable("no symbols")
        snapshot.availability[.gpu] = .unavailable("no key")
        let tiles = SystemTiles.tiles(snapshot)
        #expect(tiles.map(\.id) == [.cpu, .memory, .network, .disk, .battery])
    }

    @Test func aMacWithoutABatteryHasNoBatteryTile() {
        var snapshot = fullSnapshot()
        snapshot.battery = nil
        snapshot.availability[.battery] = .unavailable("no internal battery")
        #expect(!SystemTiles.tiles(snapshot).contains { $0.id == .battery })
    }

    @Test func aGroupNotReadYetShowsALoadingTile() {
        var snapshot = fullSnapshot()
        snapshot.cpu = nil
        snapshot.availability[.cpu] = .available
        let cpu = SystemTiles.tiles(snapshot).first { $0.id == .cpu }
        #expect(cpu?.isLoading == true)
    }

    @Test func tilesShowShortValuesWithUnits() {
        let tiles = SystemTiles.tiles(fullSnapshot())
        let byID = Dictionary(uniqueKeysWithValues: tiles.map { ($0.id, $0) })
        #expect(byID[.cpu]?.value == "25")
        #expect(byID[.cpu]?.unit == "%")
        #expect(byID[.memory]?.secondary == "Pressure high")
        #expect(byID[.network]?.value == "1.2")
        #expect(byID[.network]?.unit == "MB/s")
        #expect(byID[.disk]?.value == "100")
        #expect(byID[.disk]?.unit == "GB free")
        #expect(byID[.battery]?.secondary == "4:31 left")
        #expect(byID[.sensors]?.value == "49")
    }

    @Test func withNeitherCPUNorMemoryReadableTheTabShowsItsErrorState() {
        var snapshot = fullSnapshot()
        #expect(!SystemTiles.isBroken(snapshot))
        snapshot.availability[.cpu] = .unavailable("x")
        snapshot.availability[.memory] = .unavailable("y")
        #expect(SystemTiles.isBroken(snapshot))
    }
}

struct SystemHuesTests {
    private func tiles(_ change: (inout StatsSnapshot) -> Void = { _ in }) -> [SystemDetail: TileModel] {
        var snapshot = StatsSnapshot()
        snapshot.cpu = CPUStats(cores: [CoreUsage(kind: .performance, load: CoreLoad(user: 0.25, system: 0))], loadAverage: [], uptime: 0)
        snapshot.memory = MemoryStats(MemoryRaw(
            totalBytes: 100, pageSize: 1, free: 10, active: 0, inactive: 0, speculative: 0, wired: 20, compressed: 10,
            internal: 50, purgeable: 0, external: 10, pressureLevel: 1, swapUsedBytes: 0, swapTotalBytes: 0
        ))
        snapshot.gpu = GPUStats(utilization: 0.1)
        snapshot.network = NetworkStats(interfaces: [], primary: nil)
        snapshot.disk = DiskStats(readPerSecond: 0, writePerSecond: 0, freeBytes: 1, totalBytes: 2)
        snapshot.battery = BatteryRaw(percent: 60, isCharging: false, onAC: false)
        snapshot.sensors = try? SensorStats(readings: [SensorReading(name: "PMU tdie1", celsius: 45)], fans: [])
        change(&snapshot)
        return Dictionary(uniqueKeysWithValues: SystemTiles.tiles(snapshot).map { ($0.id, $0) })
    }

    @Test func eachMetricDrawsInItsOwnHue() {
        let byID = tiles()
        #expect(byID[.cpu]?.hue == Palette.cpu)
        #expect(byID[.memory]?.hue == Palette.memory)
        #expect(byID[.gpu]?.hue == Palette.gpu)
        #expect(byID[.network]?.hue == Palette.network)
        #expect(byID[.disk]?.hue == Palette.disk)
        #expect(byID[.battery]?.hue == Palette.battery)
        #expect(byID[.sensors]?.hue == Palette.temperature)
        #expect(byID[.cpu]?.valueColor == Palette.cpu)
    }

    @Test func aLoadValueTurnsWarningThenCritical() {
        let busy = tiles { $0.cpu?.cores[0].load.user = 0.8 }
        #expect(busy[.cpu]?.valueColor == Palette.warning)
        #expect(busy[.cpu]?.hue == Palette.cpu)
        let pegged = tiles { $0.gpu = GPUStats(utilization: 0.95) }
        #expect(pegged[.gpu]?.valueColor == Palette.critical)
    }

    @Test func memoryIsColouredByPressureNotByUsedShare() {
        // macOS keeps memory mostly used; only pressure means trouble.
        #expect(tiles()[.memory]?.valueColor == Palette.memory)
        #expect(tiles { $0.memory?.pressure = .warning }[.memory]?.valueColor == Palette.warning)
        #expect(tiles { $0.memory?.pressure = .critical }[.memory]?.valueColor == Palette.critical)
    }

    @Test func aLowUnpluggedBatteryWarns() {
        #expect(tiles { $0.battery?.percent = 15 }[.battery]?.valueColor == Palette.warning)
        #expect(tiles { $0.battery?.percent = 8 }[.battery]?.valueColor == Palette.critical)
        #expect(tiles { $0.battery = BatteryRaw(percent: 8, isCharging: true, onAC: true) }[.battery]?.valueColor == Palette.battery)
    }

    @Test func pairedSeriesUseTwoDistinctShadesOfTheirHue() {
        #expect(SystemHues.download != SystemHues.upload)
        #expect(SystemHues.performanceCores != SystemHues.efficiencyCores)
        #expect(SystemHues.download == Palette.network)
        #expect(SystemHues.performanceCores == Palette.cpu)
    }
}

import Foundation
import Testing
@testable import Overhead

/// Readings captured from the IOHID thermal sensors on an Apple silicon MacBook Air, macOS 27.
struct SensorStatsTests {
    private let captured: [SensorReading] = [
        SensorReading(name: "NAND CH0 temp", celsius: 36.0),
        SensorReading(name: "PMU tcal", celsius: 51.9),
        SensorReading(name: "PMU tdev1", celsius: -1.4),
        SensorReading(name: "PMU tdev2", celsius: 38.6),
        SensorReading(name: "PMU tdie1", celsius: 49.2),
        SensorReading(name: "PMU tdie2", celsius: 46.0),
        SensorReading(name: "PMU2 tdie1", celsius: 45.0),
        SensorReading(name: "gas gauge battery", celsius: 29.0),
        SensorReading(name: "gas gauge battery", celsius: 29.4),
    ]

    @Test func theSummaryTakesTheHottestDieTheBatteryAverageAndTheSSD() throws {
        let stats = try SensorStats(readings: captured, fans: [])
        #expect(stats.soc == 49.2)
        #expect(abs((stats.battery ?? 0) - 29.2) < 1e-9)
        #expect(stats.ssd == 36.0)
    }

    @Test func calibrationAndImpossibleValuesAreDropped() throws {
        let stats = try SensorStats(readings: captured, fans: [])
        #expect(!stats.readings.contains { $0.name.contains("tcal") })
        #expect(!stats.readings.contains { $0.celsius <= 0 })
        #expect(stats.readings.count == 7)
    }

    @Test func noUsableReadingIsUnavailable() {
        #expect(throws: ReaderUnavailable.self) {
            try SensorStats(readings: [SensorReading(name: "PMU tdev1", celsius: -1.4)], fans: [])
        }
    }

    @Test func aFanlessMacHasNoFans() throws {
        #expect(try SensorStats(readings: captured, fans: []).fans.isEmpty)
    }
}

struct SMCValueTests {
    @Test func aMissingFanCountKeyMeansNoFans() {
        #expect(SMCValue.fanCount(fromKeyResult: .notFound) == 0)
        #expect(SMCValue.fanCount(fromKeyResult: .value(type: "ui8 ", bytes: [2])) == 2)
    }

    @Test func floatValuesAreLittleEndian() {
        let bytes = withUnsafeBytes(of: Float(1_850.5).bitPattern.littleEndian) { Array($0) }
        #expect(SMCValue.decode(type: "flt ", bytes: bytes) == 1_850.5)
    }

    @Test func fixedPointFpe2IsBigEndianWithTwoFractionBits() {
        // 1200 rpm << 2 = 0x12C0.
        #expect(SMCValue.decode(type: "fpe2", bytes: [0x12, 0xC0]) == 1_200)
    }

    @Test func anUnknownTypeDecodesToNothing() {
        #expect(SMCValue.decode(type: "zzzz", bytes: [1, 2]) == nil)
    }
}

struct NettopParserTests {
    /// The shape of `nettop -P -L 1 -x -J bytes_in,bytes_out -n`; names are truncated to 15
    /// characters, so a process is keyed by pid.
    private let captured = """
    ,bytes_in,bytes_out,
    apsd.391,723328,294607,
    mDNSResponder.493,1434310,604239,
    Some Browser He.1150,798998,182820,
    garbage line
    """

    @Test func eachLineGivesPidNameAndBytes() {
        let rows = NettopParser.parse(captured)
        #expect(rows.count == 3)
        #expect(rows[0] == AppNetworkCounters(pid: 391, name: "apsd", bytesIn: 723_328, bytesOut: 294_607))
        #expect(rows[2].name == "Some Browser He")
        #expect(rows[2].pid == 1150)
    }

    @Test func ratesPairByPidRankByTrafficAndDropIdleOnes() {
        let previous = [
            AppNetworkCounters(pid: 1, name: "a", bytesIn: 100, bytesOut: 100),
            AppNetworkCounters(pid: 2, name: "b", bytesIn: 100, bytesOut: 100),
            AppNetworkCounters(pid: 3, name: "c", bytesIn: 100, bytesOut: 100),
        ]
        let current = [
            AppNetworkCounters(pid: 1, name: "a", bytesIn: 300, bytesOut: 100),
            AppNetworkCounters(pid: 2, name: "b", bytesIn: 100, bytesOut: 100),
            AppNetworkCounters(pid: 3, name: "c", bytesIn: 2_100, bytesOut: 100),
            AppNetworkCounters(pid: 4, name: "new", bytesIn: 9_000, bytesOut: 0),
        ]
        let usage = AppNetworkMath.rates(previous: previous, current: current, seconds: 2)
        #expect(usage.map(\.pid) == [3, 1])
        #expect(usage[0].inPerSecond == 1_000)
        #expect(usage[1].inPerSecond == 100)
    }
}

struct ComponentPowerTests {
    @Test func componentPowerShipsUnavailableOnThisRelease() {
        #expect(throws: ReaderUnavailable.self) { try ComponentPowerReader().read() }
    }
}

struct LivePrivateReaderContractTests {
    @Test func theThermalSensorsAndAnyFansAreRead() throws {
        let stats = try LiveSensorReader().read()
        #expect(stats.soc != nil)
        #expect((10...110).contains(stats.soc ?? 0))
        // An Air has none; a MacBook Pro's may stand still (0 rpm).
        #expect(Set(stats.fans.map(\.index)).count == stats.fans.count)
        #expect(stats.fans.allSatisfy { (0...10_000).contains($0.rpm) })
    }

    @Test func nettopRunsWithoutRootAndParses() throws {
        let rows = try LiveAppNetworkReader().read()
        #expect(!rows.isEmpty)
    }
}

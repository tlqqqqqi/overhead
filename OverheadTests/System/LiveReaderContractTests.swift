import Foundation
import Testing
@testable import Overhead

/// The live readers against this Mac: read-only system calls, no network, no other app. They
/// prove the declarations and the struct layouts match the system, which no fake can.
struct LiveReaderContractTests {
    @Test func cpuReadsEveryCoreWithItsKindAndTicksMove() throws {
        let reader = LiveCPUReader()
        let first = try reader.read()
        #expect(first.cores.count == Sysctl.int("hw.logicalcpu"))
        #expect(first.kinds.count == first.cores.count)
        #expect(!first.kinds.contains(.unknown))
        #expect(first.loadAverage.count == 3)
        #expect(first.uptime > 0)
        Thread.sleep(forTimeInterval: 0.05)
        let second = try reader.read()
        let stats = try #require(CPUStats.between(first, second))
        #expect((0...1).contains(stats.total))
    }

    @Test func memoryCategoriesFitInsideTheInstalledMemory() throws {
        let stats = MemoryStats(try LiveMemoryReader().read())
        #expect(stats.total == UInt64(Sysctl.int("hw.memsize") ?? 0))
        #expect(stats.used > 0)
        #expect(stats.used + stats.cached <= stats.total + stats.total / 10)
    }

    @Test func networkCountersHaveNamesAndNoLoopback() throws {
        let raw = try LiveNetworkReader().read()
        #expect(!raw.interfaces.contains { $0.name.hasPrefix("lo") })
        #expect(raw.interfaces.allSatisfy { !$0.name.isEmpty })
    }

    @Test func diskCountersAndCapacityAreRead() throws {
        let raw = try LiveDiskReader().read()
        #expect(raw.bytesRead > 0)
        let total = try #require(raw.totalBytes)
        #expect(total > 0)
        #expect((raw.freeBytes ?? 0) <= total + total)
    }

    @Test func theInternalBatteryIsRead() throws {
        let battery = try LiveBatteryReader().read()
        #expect((0...100).contains(battery.percent))
    }
}

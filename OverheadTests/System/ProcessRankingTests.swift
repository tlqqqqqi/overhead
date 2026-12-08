import Darwin
import Foundation
import Testing
@testable import Overhead

struct ProcessRankingTests {
    private let second: UInt64 = 1_000_000_000

    @Test func cpuIsTheShareOfOneCoreBetweenTwoSweeps() {
        let previous = [ProcessSample(pid: 10, name: "busy", cpuNanoseconds: 0, memoryBytes: 1)]
        let current = [ProcessSample(pid: 10, name: "busy", cpuNanoseconds: 3 * second, memoryBytes: 1)]
        let list = ProcessRanking.rank(previous: previous, current: current, seconds: 2)
        // 3 s of CPU in 2 s: 150%, as Activity Monitor shows it.
        #expect(list.byCPU.first?.cpu == 1.5)
    }

    @Test func rankingIsBusiestFirstAndCutToTheLimit() {
        let previous = (1...8).map { ProcessSample(pid: Int32($0), name: "p\($0)", cpuNanoseconds: 0, memoryBytes: 0) }
        let current = (1...8).map {
            ProcessSample(pid: Int32($0), name: "p\($0)", cpuNanoseconds: UInt64($0) * 100_000_000, memoryBytes: UInt64(9 - $0))
        }
        let list = ProcessRanking.rank(previous: previous, current: current, seconds: 1, limit: 3)
        #expect(list.byCPU.map(\.pid) == [8, 7, 6])
        #expect(list.byMemory.map(\.pid) == [1, 2, 3])
    }

    @Test func aNewProcessShowsNoCPUUntilItsSecondSweep() {
        let current = [ProcessSample(pid: 5, name: "new", cpuNanoseconds: 9 * second, memoryBytes: 100)]
        let list = ProcessRanking.rank(previous: [], current: current, seconds: 1)
        #expect(list.byCPU.isEmpty)
        #expect(list.byMemory.first?.memoryBytes == 100)
    }

    @Test func aReusedPidWhoseTimeWentBackIsTreatedAsNew() {
        let previous = [ProcessSample(pid: 5, name: "old", cpuNanoseconds: 9 * second, memoryBytes: 1)]
        let current = [ProcessSample(pid: 5, name: "reused", cpuNanoseconds: second, memoryBytes: 1)]
        #expect(ProcessRanking.rank(previous: previous, current: current, seconds: 1).byCPU.isEmpty)
    }

    @Test func idleProcessesAreLeftOutOfTheCPUList() {
        let sample = ProcessSample(pid: 1, name: "idle", cpuNanoseconds: 5, memoryBytes: 1)
        #expect(ProcessRanking.rank(previous: [sample], current: [sample], seconds: 1).byCPU.isEmpty)
    }

    @Test func machTimeConvertsWithTheTimebase() {
        // Apple silicon: 125/3, so 24 units are 1000 ns.
        #expect(MachTime.nanoseconds(24, numer: 125, denom: 3) == 1_000)
    }
}

struct LiveProcessReaderContractTests {
    private func cpuMilliseconds() -> Double {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        let user = Double(usage.ru_utime.tv_sec) * 1000 + Double(usage.ru_utime.tv_usec) / 1000
        let system = Double(usage.ru_stime.tv_sec) * 1000 + Double(usage.ru_stime.tv_usec) / 1000
        return user + system
    }

    @Test func theSweepFindsThisProcessAndCostsLittle() throws {
        let reader = LiveProcessReader()
        _ = try reader.read()
        let before = cpuMilliseconds()
        let rounds = 10
        var samples: [ProcessSample] = []
        for _ in 0..<rounds { samples = try reader.read() }
        let perSweep = (cpuMilliseconds() - before) / Double(rounds)
        let mine = try #require(samples.first { $0.pid == getpid() })
        #expect(mine.memoryBytes > 0)
        #expect(mine.cpuNanoseconds > 0)
        // Measured about 2 ms on a MacBook Air; at one sweep per 5 s that is 0.04% of a core.
        #expect(perSweep < 15, "sweep cost \(perSweep) ms")
    }
}

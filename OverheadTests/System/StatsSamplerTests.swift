import Foundation
import Synchronization
import Testing
@testable import Overhead

/// Counts how often each fake reader runs.
final class ReadLog: Sendable {
    private let counts = Mutex<[MetricGroup: Int]>([:])
    func record(_ group: MetricGroup) { counts.withLock { $0[group, default: 0] += 1 } }
    func count(_ group: MetricGroup) -> Int { counts.withLock { $0[group, default: 0] } }
    func reset() { counts.withLock { $0 = [:] } }
    var ran: Set<MetricGroup> { counts.withLock { Set($0.filter { $0.value > 0 }.keys) } }
}

final class Step: Sendable {
    private let value = Mutex(0)
    func next() -> Int { value.withLock { $0 += 1; return $0 } }
}

/// Fake readers: counters that grow by a fixed step per read, so deltas are known.
enum FakeReaders {
    static func make(log: ReadLog, failing: Set<MetricGroup> = []) -> SystemReaders {
        let step = Step()
        func reader<V: Sendable>(_ group: MetricGroup, _ value: @escaping @Sendable () -> V) -> ClosureReader<V> {
            ClosureReader {
                log.record(group)
                if failing.contains(group) { throw ReaderUnavailable("fake failure") }
                return value()
            }
        }
        let cpuStep = Step()
        return SystemReaders(
            cpu: reader(.cpu) {
                // Each read adds 50 busy and 50 idle ticks: 50% load.
                let n = UInt32(cpuStep.next())
                let ticks = CoreTicks(user: 50 * n, system: 0, idle: 50 * n, nice: 0)
                return CPURaw(cores: [ticks, ticks], kinds: [.efficiency, .performance], loadAverage: [1, 1, 1], uptime: 100)
            },
            memory: reader(.memory) {
                MemoryRaw(totalBytes: 100, pageSize: 1, free: 10, active: 0, inactive: 0, speculative: 0, wired: 20,
                          compressed: 10, internal: 30, purgeable: 0, external: 10, pressureLevel: 1,
                          swapUsedBytes: 0, swapTotalBytes: 0)
            },
            network: reader(.network) {
                let n = UInt64(step.next())
                return NetworkRaw(interfaces: [InterfaceCounters(name: "en0", bytesIn: n * 1_000, bytesOut: n * 100)], primary: "en0")
            },
            disk: reader(.disk) { DiskRaw(bytesRead: 0, bytesWritten: 0, freeBytes: 1, totalBytes: 2) },
            battery: reader(.battery) { BatteryRaw(percent: 50, isCharging: false, onAC: false) },
            thermal: reader(.thermal) { ThermalLevel.nominal },
            gpu: reader(.gpu) { GPUStats(utilization: 0.25) },
            batteryDetails: reader(.batteryDetails) { BatteryDetails(cycleCount: 1) },
            sensors: reader(.sensors) { try! SensorStats(readings: [SensorReading(name: "PMU tdie1", celsius: 40)], fans: []) },
            processes: reader(.processes) { [ProcessSample(pid: 1, name: "a", cpuNanoseconds: UInt64(step.next()) * 1_000_000_000, memoryBytes: 5)] },
            appNetwork: reader(.appNetwork) { [] },
            power: reader(.power) { ComponentPower(cpuWatts: 0, gpuWatts: 0, aneWatts: 0, dramWatts: 0) }
        )
    }
}

struct SamplingPlanTests {
    private let alertInputs: Set<MetricGroup> = [.cpu, .memory, .thermal, .battery]

    /// The graphs' inputs keep their live window full while the panel is hidden, so a graph
    /// opened later spans its width instead of hugging the right edge.
    /// The temperature sensors cost about ten times a counter read: every 30 s is enough for
    /// a value that moves slowly.
    private let graphInputs: Set<MetricGroup> = [.network, .disk, .gpu]

    @Test func hiddenRunsTheAlertAndGraphInputsEveryTenSecondsAndTheSensorsEveryThirty() {
        for group in MetricGroup.allCases {
            let interval = SamplingPlan.interval(for: group, visibility: .hidden, detail: nil)
            let expected: TimeInterval? = group == .sensors ? 30 : (alertInputs.union(graphInputs).contains(group) ? 10 : nil)
            #expect(interval == expected, "\(group)")
        }
        #expect(SamplingPlan.tick(for: .hidden) == 10)
    }

    @Test func homeKeepsTheOtherGraphsFed() {
        for group in graphInputs {
            #expect(SamplingPlan.interval(for: group, visibility: .glance, detail: nil) == 10, "\(group)")
        }
        #expect(SamplingPlan.interval(for: .sensors, visibility: .glance, detail: nil) == 30)
        #expect(SamplingPlan.interval(for: .processes, visibility: .glance, detail: nil) == nil)
        #expect(SamplingPlan.interval(for: .appNetwork, visibility: .glance, detail: nil) == nil)
    }

    @Test func homeTilesRefreshCPUAndMemoryEveryTwoSeconds() {
        #expect(SamplingPlan.interval(for: .cpu, visibility: .glance, detail: nil) == 2)
        #expect(SamplingPlan.interval(for: .memory, visibility: .glance, detail: nil) == 2)
        #expect(SamplingPlan.interval(for: .thermal, visibility: .glance, detail: nil) == 10)
        #expect(SamplingPlan.tick(for: .glance) == 2)
    }

    @Test func theFullTabRunsFastMetricsEverySecondAndSlowOnesEveryFive() {
        for group in [MetricGroup.cpu, .memory, .network, .disk, .gpu] {
            #expect(SamplingPlan.interval(for: group, visibility: .full, detail: nil) == 1, "\(group)")
        }
        for group in [MetricGroup.sensors, .battery, .batteryDetails, .thermal, .power] {
            #expect(SamplingPlan.interval(for: group, visibility: .full, detail: nil) == 5, "\(group)")
        }
        #expect(SamplingPlan.tick(for: .full) == 1)
    }

    @Test func processesAndPerAppNetworkRunOnlyWhileTheirDetailIsShown() {
        #expect(SamplingPlan.interval(for: .processes, visibility: .full, detail: nil) == nil)
        #expect(SamplingPlan.interval(for: .processes, visibility: .full, detail: .cpu) == 5)
        #expect(SamplingPlan.interval(for: .processes, visibility: .full, detail: .memory) == 5)
        #expect(SamplingPlan.interval(for: .processes, visibility: .full, detail: .network) == nil)
        #expect(SamplingPlan.interval(for: .appNetwork, visibility: .full, detail: .network) == 10)
        #expect(SamplingPlan.interval(for: .appNetwork, visibility: .full, detail: .cpu) == nil)
        #expect(SamplingPlan.interval(for: .processes, visibility: .hidden, detail: .cpu) == nil)
    }
}

struct RingBufferTests {
    @Test func keepsTheNewestValuesOldestFirst() {
        var buffer = RingBuffer(capacity: 3)
        for value in 1...5 { buffer.append(Double(value)) }
        #expect(buffer.values == [3, 4, 5])
        #expect(buffer.last == 5)
        #expect(buffer.appended == 5)
    }

    @Test func aPartlyFilledBufferHoldsWhatItHas() {
        var buffer = RingBuffer(capacity: 120)
        buffer.append(1)
        buffer.append(2)
        #expect(buffer.values == [1, 2])
    }
}

struct StatsSamplerTests {
    @Test func hiddenRunsAlertAndGraphInputsAtTenSecondIntervals() async {
        let log = ReadLog()
        let sampler = StatsSampler(readers: FakeReaders.make(log: log))
        _ = await sampler.tick(at: 0)
        #expect(Set(log.ran) == [.cpu, .memory, .network, .disk, .gpu, .battery, .thermal, .sensors])
        _ = await sampler.tick(at: 5)
        #expect(log.count(.cpu) == 1)
        _ = await sampler.tick(at: 10)
        #expect(log.count(.cpu) == 2)
        #expect(log.count(.memory) == 2)
    }

    @Test func glanceRunsCPUAndMemoryEveryTwoSeconds() async {
        let log = ReadLog()
        let sampler = StatsSampler(readers: FakeReaders.make(log: log))
        await sampler.show(.glance, detail: nil)
        for second in 0...6 { _ = await sampler.tick(at: TimeInterval(second)) }
        #expect(log.count(.cpu) == 4)          // 0, 2, 4, 6
        #expect(log.count(.thermal) == 1)      // 0; next at 10
        #expect(log.count(.network) == 1)      // 0; next at 10
    }

    @Test func fullRunsFastEverySecondAndSensorsEveryFive() async {
        let log = ReadLog()
        let sampler = StatsSampler(readers: FakeReaders.make(log: log))
        await sampler.show(.full, detail: nil)
        for second in 0...10 { _ = await sampler.tick(at: TimeInterval(second)) }
        #expect(log.count(.network) == 11)
        #expect(log.count(.sensors) == 3)      // 0, 5, 10
        #expect(log.count(.processes) == 0)
    }

    @Test func aSmallTimerJitterStillCountsAsDue() async {
        let log = ReadLog()
        let sampler = StatsSampler(readers: FakeReaders.make(log: log))
        _ = await sampler.tick(at: 0)
        _ = await sampler.tick(at: 9.95)
        #expect(log.count(.cpu) == 2)
    }

    @Test func goingFromHiddenToFullSamplesAtOnce() async {
        let log = ReadLog()
        let sampler = StatsSampler(readers: FakeReaders.make(log: log))
        _ = await sampler.tick(at: 0)
        await sampler.show(.full, detail: nil)
        _ = await sampler.tick(at: 1)
        #expect(log.count(.cpu) == 2)
        #expect(log.count(.network) == 2)
    }

    @Test func ratesComeFromConsecutiveReadings() async {
        let sampler = StatsSampler(readers: FakeReaders.make(log: ReadLog()))
        await sampler.show(.full, detail: nil)
        let first = await sampler.tick(at: 0)
        #expect(first.cpu == nil)              // one reading is not a share yet
        let second = await sampler.tick(at: 1)
        #expect(second.cpu?.total == 0.5)
        #expect(second.network?.inPerSecond == 1_000)
        #expect(second.memory?.used == 60)
    }

    @Test func historyKeepsOnePointPerReadingUpToItsLength() async {
        let sampler = StatsSampler(readers: FakeReaders.make(log: ReadLog()), historyLength: 3)
        await sampler.show(.full, detail: nil)
        var snapshot = StatsSnapshot()
        for second in 0...5 { snapshot = await sampler.tick(at: TimeInterval(second)) }
        #expect(snapshot.history[.cpu] == [0.5, 0.5, 0.5])
        #expect(snapshot.history[.memory]?.count == 3)
        #expect(snapshot.historyCounts[.cpu] == 5)
    }

    @Test func batteryChargeAndSoCTemperatureKeepAHistoryForTheirTiles() async {
        let sampler = StatsSampler(readers: FakeReaders.make(log: ReadLog()), historyLength: 3)
        await sampler.show(.full, detail: nil)
        var snapshot = StatsSnapshot()
        for second in 0...5 { snapshot = await sampler.tick(at: TimeInterval(second)) }
        #expect(snapshot.history[.battery] == [0.5, 0.5])
        #expect(snapshot.history[.temperature] == [40, 40])
        #expect(snapshot.history[.charging] == [0, 0])
    }

    @Test func cpuHistoryKeepsUserAndSystemApartForTheStackedBars() async {
        let sampler = StatsSampler(readers: FakeReaders.make(log: ReadLog()), historyLength: 3)
        await sampler.show(.full, detail: nil)
        var snapshot = StatsSnapshot()
        for second in 0...3 { snapshot = await sampler.tick(at: TimeInterval(second)) }
        #expect(snapshot.history[.cpuUser] == [0.5, 0.5, 0.5])
        #expect(snapshot.history[.cpuSystem] == [0, 0, 0])
        #expect(snapshot.historyCounts[.cpuUser] == snapshot.historyCounts[.cpu])
    }

    @Test func aFailingReaderMarksOnlyItsGroupUnavailable() async {
        let sampler = StatsSampler(readers: FakeReaders.make(log: ReadLog(), failing: [.power, .sensors]))
        await sampler.show(.full, detail: nil)
        let snapshot = await sampler.tick(at: 0)
        #expect(snapshot.availability[.power] == .unavailable("fake failure"))
        #expect(snapshot.availability[.sensors] == .unavailable("fake failure"))
        #expect(snapshot.availability[.gpu] == .available)
        #expect(!snapshot.isShown(.power))
        #expect(snapshot.isShown(.gpu))
    }

    @Test func processesRunWhileTheirDetailIsShownAndTakeABaselineFirst() async {
        let log = ReadLog()
        let sampler = StatsSampler(readers: FakeReaders.make(log: log))
        await sampler.show(.full, detail: .cpu)
        let baseline = await sampler.tick(at: 0)
        #expect(baseline.processes == nil)
        // The baseline is followed by a reading on the next tick, not five seconds later.
        let ranked = await sampler.tick(at: 1)
        #expect(log.count(.processes) == 2)
        #expect(ranked.processes?.byMemory.first?.pid == 1)
        await sampler.show(.full, detail: nil)
        _ = await sampler.tick(at: 10)
        #expect(log.count(.processes) == 2)
    }
}

/// Process rows in the CPU, Memory and Network details carry the shared display
/// identity (name and icon), resolved for the ranked rows only.
struct ProcessDisplayInSamplerTests {
    @Test func rankedProcessesAndAppNetworkRowsCarryTheirDisplay() async throws {
        var readers = FakeReaders.make(log: ReadLog())
        let network = Step()
        readers.appNetwork = ClosureReader {
            let n = UInt64(network.next())
            return [AppNetworkCounters(pid: 7, name: "curl", bytesIn: n * 1_000, bytesOut: n * 10)]
        }
        readers.processDisplay = { pid, name in
            ProcessDisplay(name: "\(name) #\(pid)", icon: .bundle("/Applications/A.app"))
        }
        let sampler = StatsSampler(readers: readers)
        await sampler.show(.full, detail: .cpu)
        _ = await sampler.tick(at: 0)
        let snapshot = await sampler.tick(at: 5)
        let top = try #require(snapshot.processes?.byCPU.first)
        #expect(top.display == ProcessDisplay(name: "a #1", icon: .bundle("/Applications/A.app")))
        #expect(snapshot.processes?.byMemory.first?.display == top.display)

        await sampler.show(.full, detail: .network)
        _ = await sampler.tick(at: 10)
        let apps = try #require(await sampler.tick(at: 20).appNetwork)
        #expect(apps.first?.display == ProcessDisplay(name: "curl #7", icon: .bundle("/Applications/A.app")))
    }
}

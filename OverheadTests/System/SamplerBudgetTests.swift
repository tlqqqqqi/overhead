import Darwin
import Foundation
import Testing
@testable import Overhead

/// The sampler's own cost with the live readers: CPU time (its thread plus children, for
/// nettop) per second of sampling, at the busiest cadence. Budget: under 1% of a core, which is
/// 10 ms per second. SwiftUI drawing is not included; the user checks the whole app by hand.
///
/// A CPU-time measurement is not a unit test: with every module's tests running in parallel the
/// sampler's work lands on efficiency cores and other tests' child processes count as ours, so
/// it failed on a loaded machine. It runs only on request, alone:
///
///     TEST_RUNNER_OVERHEAD_MEASURE_BUDGET=1 xcodebuild -scheme Overhead -destination 'platform=macOS' \
///         test -only-testing:OverheadTests/SamplerBudgetTests
///
/// The deterministic part - which readers run how often - is `SamplerWorkloadTests`.
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["OVERHEAD_MEASURE_BUDGET"] == "1"))
struct SamplerBudgetTests {
    /// CPU time of reaped child processes (nettop); only this suite spawns any, one test at a
    /// time.
    private func childMilliseconds() -> Double {
        var usage = rusage()
        getrusage(RUSAGE_CHILDREN, &usage)
        return (Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec) * 1000)
            + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1000
    }

    /// The sampler's own thread time plus its children's, in ms. Other suites running in
    /// parallel do not count.
    private func spent(_ sampler: StatsSampler) async -> Double {
        Double(await sampler.cpuNanoseconds) / 1e6 + childMilliseconds()
    }

    private func costPerSecond(detail: SystemDetail, seconds: Int = 20) async -> Double {
        let sampler = StatsSampler(readers: .live())
        await sampler.show(.full, detail: detail)
        // Warm up: connections opened, baselines taken.
        for second in 0..<6 { _ = await sampler.tick(at: TimeInterval(second)) }
        let before = await spent(sampler)
        for second in 6..<(6 + seconds) { _ = await sampler.tick(at: TimeInterval(second)) }
        return (await spent(sampler) - before) / Double(seconds)
    }

    @Test func theFullTabWithTopProcessesStaysUnderOnePercent() async {
        let cost = await costPerSecond(detail: .cpu)
        #expect(cost < 10, "sampler cost \(cost) ms per second")
    }

    @Test func theFullTabWithPerAppNetworkStaysUnderOnePercent() async {
        let cost = await costPerSecond(detail: .network)
        #expect(cost < 10, "sampler cost \(cost) ms per second")
    }

    @Test func hiddenCostsAlmostNothing() async {
        let sampler = StatsSampler(readers: .live())
        _ = await sampler.tick(at: 0)
        let before = await spent(sampler)
        for tick in 1...6 { _ = await sampler.tick(at: TimeInterval(tick * 10)) }
        let perSecond = (await spent(sampler) - before) / 60
        #expect(perSecond < 0.5, "hidden cost \(perSecond) ms per second")
    }
}

/// How much reading each visibility asks for in a minute: the deterministic side of the budget.
struct SamplerWorkloadTests {
    private func reads(_ visibility: ModuleVisibility, detail: SystemDetail?) async -> ReadLog {
        let log = ReadLog()
        let sampler = StatsSampler(readers: FakeReaders.make(log: log))
        await sampler.show(visibility, detail: detail)
        // Ticks at the visibility's own cadence, as the module's loop does.
        let step = SamplingPlan.tick(for: visibility)
        for time in stride(from: 0, to: 60, by: step) { _ = await sampler.tick(at: time) }
        return log
    }

    @Test func hiddenReadsTheAlertAndGraphInputsAboutSixTimesAMinute() async {
        let log = await reads(.hidden, detail: nil)
        let fed = SamplingPlan.alertInputs.union(SamplingPlan.graphInputs)
        for group in MetricGroup.allCases {
            let expected = group == .sensors ? 2 : (fed.contains(group) ? 6 : 0)
            #expect(log.count(group) == expected, "\(group)")
        }
    }

    @Test func theExpensiveReadersStayRareInTheFullTab() async {
        let cpu = await reads(.full, detail: .cpu)
        #expect(cpu.count(.processes) == 13)       // every 5 s, plus the baseline's follow-up
        #expect(cpu.count(.sensors) == 12)
        #expect(cpu.count(.appNetwork) == 0)
        let network = await reads(.full, detail: .network)
        #expect(network.count(.appNetwork) == 7)   // every 10 s, plus the baseline's follow-up
        #expect(network.count(.processes) == 0)
    }
}

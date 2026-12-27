import Foundation
import Testing
@testable import Overhead

struct KeepAwakePolicyTests {
    typealias Input = KeepAwakePolicy.Input

    @Test func offNeverHolds() {
        var policy = KeepAwakePolicy()
        #expect(policy.evaluate(Input(mode: .off, workingAgents: 3), now: 0) == .off)
    }

    @Test func autoHoldsWhileAgentsWorkAndNinetySecondsAfter() {
        var policy = KeepAwakePolicy()
        #expect(policy.evaluate(Input(mode: .auto), now: 0) == .idle)
        #expect(policy.evaluate(Input(mode: .auto, workingAgents: 2), now: 100) == .working(agents: 2))
        #expect(policy.evaluate(Input(mode: .auto), now: 110) == .ending(at: 190))
        #expect(policy.evaluate(Input(mode: .auto), now: 189) == .ending(at: 190))
        #expect(policy.evaluate(Input(mode: .auto), now: 190) == .idle)
        #expect(policy.evaluate(Input(mode: .auto), now: 191) == .idle)
    }

    @Test func workThatStartsAgainDuringTheGraceHoldsAgain() {
        var policy = KeepAwakePolicy()
        _ = policy.evaluate(Input(mode: .auto, workingAgents: 1), now: 0)
        #expect(policy.evaluate(Input(mode: .auto), now: 50).holds)
        #expect(policy.evaluate(Input(mode: .auto, workingAgents: 1), now: 80) == .working(agents: 1))
        #expect(policy.evaluate(Input(mode: .auto), now: 160) == .ending(at: 170))
    }

    @Test func backgroundWorkAloneHoldsForAnHourAfterTheTurn() {
        var policy = KeepAwakePolicy()
        let input = Input(mode: .auto, background: [AgentBackgroundWork(tasks: 2, since: 1_000)])
        #expect(policy.evaluate(input, now: 1_001) == .background(tasks: 2))
        #expect(policy.evaluate(input, now: 4_599) == .background(tasks: 2))
        #expect(policy.evaluate(input, now: 4_600) == .ending(at: 4_689))
        #expect(policy.evaluate(input, now: 4_689) == .idle)
    }

    @Test func aWakeUpThatMayComeLateHoldsUntilThen() {
        var policy = KeepAwakePolicy()
        let input = Input(mode: .auto, background: [AgentBackgroundWork(tasks: 0, since: 0, nextWakeUp: 5_000, wakeUpDelay: 900)])
        #expect(policy.evaluate(input, now: 3_199) == .idle)
        #expect(policy.evaluate(input, now: 3_200) == .wakeUp(at: 5_000))
        #expect(policy.evaluate(input, now: 5_900) == .wakeUp(at: 5_000))
        #expect(policy.evaluate(input, now: 5_910) == .ending(at: 5_990))
    }

    @Test func aWakeUpOnTimeHoldsFromHalfAnHourBefore() {
        var policy = KeepAwakePolicy()
        let input = Input(mode: .auto, background: [AgentBackgroundWork(tasks: 0, since: 0, nextWakeUp: 5_000)])
        #expect(policy.evaluate(input, now: 3_199) == .idle)
        #expect(policy.evaluate(input, now: 3_200) == .wakeUp(at: 5_000))
        #expect(policy.evaluate(input, now: 5_000) == .wakeUp(at: 5_000))
        // It was due and nothing started: the grace, then sleep.
        #expect(policy.evaluate(input, now: 5_010) == .ending(at: 5_090))
        #expect(policy.evaluate(input, now: 5_090) == .idle)
    }

    @Test func onHoldsUntilItsTimeOrForEver() {
        var policy = KeepAwakePolicy()
        #expect(policy.evaluate(Input(mode: .on(until: 3_600)), now: 3_599) == .on(until: 3_600))
        #expect(policy.evaluate(Input(mode: .on(until: 3_600)), now: 3_600) == .off)
        #expect(policy.evaluate(Input(mode: .on(until: nil)), now: 1e9) == .on(until: nil))
    }

    @Test(arguments: [KeepAwakeMode.auto, .on(until: nil)])
    func aLowBatteryOffTheChargerEndsTheHoldInEveryMode(_ mode: KeepAwakeMode) {
        var policy = KeepAwakePolicy()
        #expect(policy.evaluate(Input(mode: mode, workingAgents: 1, battery: 6), now: 0).holds)
        #expect(policy.evaluate(Input(mode: mode, workingAgents: 1, battery: 5), now: 1) == .lowBattery)
        #expect(policy.evaluate(Input(mode: mode, workingAgents: 1, battery: 3, isCharging: true), now: 2).holds)
    }

    @Test(arguments: [KeepAwakeMode.auto, .on(until: nil)], [ProcessInfo.ThermalState.serious, .critical])
    func heatEndsTheHoldInEveryMode(_ mode: KeepAwakeMode, _ thermal: ProcessInfo.ThermalState) {
        var policy = KeepAwakePolicy()
        #expect(policy.evaluate(Input(mode: mode, workingAgents: 1, battery: 90, isCharging: true, thermal: thermal), now: 0) == .tooHot)
        #expect(policy.evaluate(Input(mode: mode, workingAgents: 1, battery: 90, thermal: .fair), now: 1).holds)
    }

    @Test func theSafetyLimitsDoNotShowWhenNothingWouldHold() {
        var policy = KeepAwakePolicy()
        #expect(policy.evaluate(Input(mode: .auto, battery: 5), now: 0) == .idle)
        #expect(policy.evaluate(Input(mode: .off, battery: 5, thermal: .critical), now: 0) == .off)
    }

    // MARK: 12 h in a row

    @Test(arguments: [KeepAwakeMode.auto, .on(until: nil)])
    func aHoldEndsAfterTwelveHoursInARow(_ mode: KeepAwakeMode) {
        var policy = KeepAwakePolicy()
        let input = Input(mode: mode, workingAgents: 1)
        #expect(policy.evaluate(input, now: 0).holds)
        #expect(policy.evaluate(input, now: 43_199).holds)
        #expect(policy.evaluate(input, now: 43_200) == .tooLong)
        #expect(policy.evaluate(input, now: 90_000) == .tooLong)
    }

    @Test func afterTheCapOnlyNewWorkHoldsAgain() {
        var policy = KeepAwakePolicy()
        _ = policy.evaluate(Input(mode: .auto, workingAgents: 1), now: 0)
        #expect(policy.evaluate(Input(mode: .auto, workingAgents: 1), now: 43_200) == .tooLong)
        // The last work ends: no grace after the cap.
        #expect(policy.evaluate(Input(mode: .auto), now: 43_210) == .idle)
        #expect(policy.evaluate(Input(mode: .auto, workingAgents: 1), now: 43_220) == .working(agents: 1))
        #expect(policy.evaluate(Input(mode: .auto, workingAgents: 1), now: 86_419).holds)
        #expect(policy.evaluate(Input(mode: .auto, workingAgents: 1), now: 86_420) == .tooLong)
    }

    @Test func changingTheSwitchStartsTheTwelveHoursOver() {
        var policy = KeepAwakePolicy()
        _ = policy.evaluate(Input(mode: .auto, workingAgents: 1), now: 0)
        #expect(policy.evaluate(Input(mode: .auto, workingAgents: 1), now: 43_200) == .tooLong)
        #expect(policy.evaluate(Input(mode: .on(until: nil), workingAgents: 1), now: 43_201) == .on(until: nil))
        #expect(policy.evaluate(Input(mode: .on(until: nil), workingAgents: 1), now: 86_400).holds)
    }

    @Test func aPauseForTheBatteryStartsTheTwelveHoursOver() {
        var policy = KeepAwakePolicy()
        _ = policy.evaluate(Input(mode: .auto, workingAgents: 1, battery: 50), now: 0)
        #expect(policy.evaluate(Input(mode: .auto, workingAgents: 1, battery: 5), now: 40_000) == .lowBattery)
        #expect(policy.evaluate(Input(mode: .auto, workingAgents: 1, battery: 50), now: 50_000).holds)
        #expect(policy.evaluate(Input(mode: .auto, workingAgents: 1, battery: 50), now: 93_199).holds)
    }
}

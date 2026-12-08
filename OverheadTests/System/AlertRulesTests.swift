import Foundation
import Testing
@testable import Overhead

struct AlertRulesTests {
    private func cpu(_ value: Double) -> AlertInputs { AlertInputs(cpu: value) }

    /// Feeds one reading every `step` seconds from `start` through `end` and returns what was
    /// raised, in order.
    private func feed(_ rules: inout AlertRules, _ inputs: AlertInputs, from start: TimeInterval, through end: TimeInterval, step: TimeInterval = 10) -> [SystemAlert] {
        var raised: [SystemAlert] = []
        var time = start
        while time <= end {
            raised += rules.update(inputs, at: time)
            time += step
        }
        return raised
    }

    @Test func cpuRaisesOnlyAfterThreeMinutesAbove85() {
        var rules = AlertRules()
        #expect(feed(&rules, cpu(0.9), from: 0, through: 170).isEmpty)
        #expect(rules.update(cpu(0.9), at: 180) == [.cpu])
        #expect(rules.active == [.cpu])
    }

    @Test func aDipBelowTheThresholdRestartsTheThreeMinutes() {
        var rules = AlertRules()
        _ = feed(&rules, cpu(0.9), from: 0, through: 120)
        _ = rules.update(cpu(0.5), at: 130)
        #expect(feed(&rules, cpu(0.9), from: 140, through: 310).isEmpty)
        #expect(rules.update(cpu(0.9), at: 320) == [.cpu])
    }

    @Test func cpuClearsAfterOneMinuteBelowTheHysteresisBand() {
        var rules = AlertRules()
        _ = feed(&rules, cpu(0.9), from: 0, through: 180)
        // 80% is under the threshold but inside the band: it stays.
        _ = feed(&rules, cpu(0.8), from: 190, through: 400)
        #expect(rules.active == [.cpu])
        _ = feed(&rules, cpu(0.5), from: 410, through: 460)
        #expect(rules.active == [.cpu])
        _ = rules.update(cpu(0.5), at: 470)
        #expect(rules.active.isEmpty)
    }

    @Test func goingBackOverWhileClearingKeepsTheAlert() {
        var rules = AlertRules()
        _ = feed(&rules, cpu(0.9), from: 0, through: 180)
        _ = feed(&rules, cpu(0.5), from: 190, through: 230)
        _ = rules.update(cpu(0.95), at: 240)
        _ = feed(&rules, cpu(0.5), from: 250, through: 300)
        #expect(rules.active == [.cpu])
    }

    @Test func eachAlertIsRaisedOnceWhileItLasts() {
        var rules = AlertRules()
        let raised = feed(&rules, cpu(0.99), from: 0, through: 1_000)
        #expect(raised == [.cpu])
    }

    @Test func anAlertThatClearedCanBeRaisedAgain() {
        var rules = AlertRules()
        _ = feed(&rules, cpu(0.9), from: 0, through: 180)
        _ = feed(&rules, cpu(0.1), from: 190, through: 260)
        #expect(rules.active.isEmpty)
        #expect(feed(&rules, cpu(0.9), from: 270, through: 450) == [.cpu])
    }

    @Test func memoryRaisesAfterTwoMinutesAtWarningOrWorse() {
        var rules = AlertRules()
        let warning = AlertInputs(pressure: .warning)
        #expect(feed(&rules, warning, from: 0, through: 110).isEmpty)
        #expect(rules.update(AlertInputs(pressure: .critical), at: 120) == [.memory])
        _ = feed(&rules, AlertInputs(pressure: .normal), from: 130, through: 190)
        #expect(rules.active.isEmpty)
    }

    @Test func seriousThermalStateRaisesAtOnceAndFairClearsIt() {
        var rules = AlertRules()
        #expect(rules.update(AlertInputs(thermal: .fair), at: 0).isEmpty)
        #expect(rules.update(AlertInputs(thermal: .serious), at: 10) == [.thermal])
        _ = feed(&rules, AlertInputs(thermal: .fair), from: 20, through: 70)
        #expect(rules.active == [.thermal])
        _ = rules.update(AlertInputs(thermal: .nominal), at: 80)
        #expect(rules.active.isEmpty)
    }

    @Test func lowBatteryRaisesOnlyUnplugged() {
        var rules = AlertRules()
        let pluggedLow = AlertInputs(battery: BatteryRaw(percent: 15, isCharging: true, onAC: true))
        #expect(rules.update(pluggedLow, at: 0).isEmpty)
        let unpluggedLow = AlertInputs(battery: BatteryRaw(percent: 19, isCharging: false, onAC: false))
        #expect(rules.update(unpluggedLow, at: 10) == [.battery])
        let twenty = AlertInputs(battery: BatteryRaw(percent: 20, isCharging: false, onAC: false))
        #expect(rules.update(twenty, at: 20).isEmpty)
        #expect(rules.active == [.battery])
    }

    @Test func pluggingInClearsTheBatteryAlertAtOnce() {
        var rules = AlertRules()
        _ = rules.update(AlertInputs(battery: BatteryRaw(percent: 12, isCharging: false, onAC: false)), at: 0)
        _ = rules.update(AlertInputs(battery: BatteryRaw(percent: 12, isCharging: true, onAC: true)), at: 10)
        #expect(rules.active.isEmpty)
    }

    @Test func aMissingInputChangesNothing() {
        var rules = AlertRules()
        _ = feed(&rules, cpu(0.9), from: 0, through: 100)
        _ = rules.update(AlertInputs(), at: 110)
        #expect(rules.update(cpu(0.9), at: 180) == [.cpu])
    }

    @Test func severalAlertsStayInTheOrderTheyRose() {
        var rules = AlertRules()
        _ = rules.update(AlertInputs(thermal: .serious), at: 0)
        _ = rules.update(AlertInputs(battery: BatteryRaw(percent: 5, isCharging: false, onAC: false)), at: 10)
        #expect(rules.active == [.thermal, .battery])
    }
}

import Foundation
import Testing
@testable import Overhead

/// System in Settings: the alert shoulder, the alert peeks and the battery peeks are
/// notices; not in use stops sampling and drops the alert; resuming raises what is already
/// wrong without a peek; the CPU alert's delay is a value in Settings.
@MainActor
struct SystemSettingsTests {
    private func make(_ shell: SettingsRecorder = SettingsRecorder()) -> (SystemModule, SettingsRecorder) {
        let module = SystemModule(readers: FakeReaders.make(log: ReadLog()), runsSampler: false)
        module.attach(shell.context)
        module.usageChanged(true)
        return (module, shell)
    }

    private func snapshot(at time: TimeInterval, cpu: Double = 0.1, thermal: ThermalLevel? = nil,
                          battery: Int? = nil) -> StatsSnapshot {
        var snapshot = StatsSnapshot()
        snapshot.time = time
        snapshot.cpu = CPUStats(cores: [CoreUsage(kind: .performance, load: CoreLoad(user: cpu, system: 0))], loadAverage: [], uptime: 0)
        snapshot.thermal = thermal
        if let battery { snapshot.battery = BatteryRaw(percent: battery, isCharging: false, onAC: false, isCharged: false) }
        return snapshot
    }

    private func feed(_ module: SystemModule, from start: TimeInterval, through end: TimeInterval, cpu: Double) {
        var time = start
        while time <= end {
            module.apply(snapshot(at: time, cpu: cpu))
            time += 10
        }
    }

    @Test func itDeclaresTheAlertShoulderAndItsPeeks() {
        let notices = make().0.notices
        #expect(notices.map(\.id) == ["system.alert", "system.alert.peek", "system.battery"])
        #expect(notices.map(\.kind) == [.live, .peek, .peek])
        #expect(notices.allSatisfy { $0.defaultOn })
    }

    @Test func itemsAndPeeksCarryTheirNotices() throws {
        let (module, shell) = make()
        module.apply(snapshot(at: 0, thermal: .serious))
        let item = try #require(module.liveItems.first)
        #expect(item.notice == "system.alert")
        #expect(item.peek?.notice == "system.alert.peek")
        module.apply(snapshot(at: 10, thermal: .serious, battery: 15))
        #expect(shell.peeks.map(\.notice) == ["system.battery"])
    }

    @Test func notInUseStopsSamplingAndDropsTheAlert() {
        let (module, shell) = make()
        module.apply(snapshot(at: 0, thermal: .serious))
        #expect(!module.liveItems.isEmpty)
        let before = shell.changes
        module.usageChanged(false)
        module.usageChanged(false)
        #expect(!module.isSampling)
        #expect(module.liveItems.isEmpty)
        #expect(shell.changes > before)
    }

    @Test func resumingShowsAnAlertAlreadyRaisedWithoutAnnouncingIt() throws {
        let (module, _) = make()
        module.usageChanged(false)
        module.usageChanged(true)
        module.usageChanged(true)
        module.apply(snapshot(at: 100, thermal: .serious))
        let item = try #require(module.liveItems.first)
        #expect(!item.announces, "already wrong when resuming: shown, not announced")
    }

    @Test func resumingPeeksNothingThatWasAlreadyTrue() {
        let (module, shell) = make()
        module.usageChanged(false)
        module.usageChanged(true)
        module.apply(snapshot(at: 100, thermal: .serious, battery: 12))
        #expect(shell.peeks.isEmpty)
        // A new crossing after the baseline still peeks.
        module.apply(snapshot(at: 110, thermal: .serious, battery: 9))
        #expect(shell.peeks.map(\.text) == ["Battery at 10%"])
    }

    @Test func theCPUAlertDelayReadsAndWritesThroughTheStore() throws {
        let (module, shell) = make()
        #expect(module.cpuAlertMinutes == 3)
        module.cpuAlertMinutes = 5
        #expect(shell.settings.int(SystemModule.cpuAlertMinutesKey) == 5)
        feed(module, from: 0, through: 290, cpu: 0.95)
        #expect(module.liveItems.isEmpty, "not yet after 3 minutes")
        module.apply(snapshot(at: 300, cpu: 0.95))
        let item = try #require(module.liveItems.first)
        #expect(item.peek?.text == "CPU above 85% for 5 minutes")
    }

    @Test func aStoredDelayAppliesAtLaunch() {
        let shell = SettingsRecorder()
        shell.settings.set(SystemModule.cpuAlertMinutesKey, .int(2))
        let (module, _) = make(shell)
        feed(module, from: 0, through: 120, cpu: 0.95)
        #expect(module.liveItems.count == 1)
    }

    @Test func itHasASettingsPage() {
        #expect(make().0.settingsContent != nil)
    }
}

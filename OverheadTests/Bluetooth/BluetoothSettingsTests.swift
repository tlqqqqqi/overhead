import Foundation
import Testing
@testable import Overhead

/// Bluetooth in Settings: its two peeks are notices (connect off by default, low bud
/// on), "not in use" stops the watcher and the poll, resuming is silent, and the system-pill
/// value lives in the settings document, migrated from its old key.
@MainActor
struct BluetoothSettingsTests {
    let watcher = FakeConnectWatcher()
    let reader = FakeBatteryReader()
    let scheduler = SchedulerSpy()

    private func module(pill: ConnectPillSwitching = NoPillSwitch()) -> BluetoothModule {
        BluetoothModule(watcher: watcher, reader: reader, scheduler: scheduler, pillSwitch: pill)
    }

    @Test func itDeclaresTheConnectAndLowBudPeeks() {
        let notices = module().notices
        #expect(notices.map(\.id) == ["bluetooth.connected", "bluetooth.low"])
        #expect(notices.map(\.defaultOn) == [false, true])
        #expect(notices.allSatisfy { $0.kind == .peek })
    }

    @Test func eachPeekCarriesItsNotice() async {
        let shell = SettingsRecorder()
        let module = module()
        shell.now = 100
        module.attach(shell.context)
        module.usageChanged(true)
        reader.answers = [[buds(left: 8, right: 80)]]
        shell.now = 110
        watcher.connect(budsAddress)
        await module.settle()
        #expect(shell.peeks.map(\.notice) == ["bluetooth.connected", "bluetooth.low"])
    }

    /// the macOS pill cannot be hidden, so the connect peek is off by default;
    /// the low-bud warning shows. Switching the connect notice on shows it.
    @Test(arguments: [false, true])
    func theHostShowsTheConnectPeekOnlyWhenSwitchedOn(connectOn: Bool) async {
        let module = module()
        let settings = SettingsStore(backend: InMemorySettingsBackend())
        if connectOn { settings.setNotice("bluetooth.connected", on: true) }
        let rig = HostRig([module], settings: settings)
        reader.answers = [[buds(left: 80, right: 80)]]
        rig.now = 10
        watcher.connect(budsAddress)
        await module.settle()
        #expect(rig.peek?.text == (connectOn ? "Test Buds connected" : nil))
    }

    @Test func theHostShowsALowBudByDefault() async {
        let module = module()
        let rig = HostRig([module])
        reader.answers = [[buds(left: 5, right: 80)]]
        rig.now = 10
        watcher.connect(budsAddress)
        await module.settle()
        #expect(rig.peek?.text == "Test Buds: left bud low")
    }

    @Test func notInUseStopsTheWatcherThePollAndRetries() async {
        let shell = SettingsRecorder()
        let module = module()
        shell.now = 100
        module.attach(shell.context)
        module.usageChanged(true)
        #expect(watcher.isRunning)
        reader.answers = [[buds(left: nil, right: nil)]]
        shell.now = 110
        watcher.connect(budsAddress)
        await module.settle()
        #expect(!scheduler.live.isEmpty)

        module.usageChanged(false)
        #expect(!watcher.isRunning)
        #expect(scheduler.live.isEmpty, "no retry and no poll while not in use")
    }

    @Test func aReadThatFinishesAfterStoppingDoesNotPeek() async {
        let shell = SettingsRecorder()
        let module = module()
        shell.now = 100
        module.attach(shell.context)
        module.usageChanged(true)
        reader.answers = [[buds(left: 5, right: 80)]]
        shell.now = 110
        watcher.connect(budsAddress)
        module.usageChanged(false)
        await module.settle()
        #expect(shell.peeks.isEmpty)
    }

    @Test func resumingIsSilentForDevicesAlreadyConnected() async {
        let shell = SettingsRecorder()
        let module = module()
        shell.now = 100
        module.attach(shell.context)
        module.usageChanged(true)
        module.usageChanged(false)
        shell.now = 500
        module.usageChanged(true)
        module.usageChanged(true)
        #expect(watcher.isRunning)
        reader.answers = [[buds(left: 80, right: 80)]]
        shell.now = 500.5
        watcher.connect(budsAddress)
        await module.settle()
        #expect(shell.peeks.isEmpty, "the burst after resuming is a silent baseline")

        shell.now = 520
        watcher.disconnect(budsAddress)
        watcher.connect(budsAddress)
        await module.settle()
        #expect(shell.peeks.count == 1, "a real connect after resuming still peeks")
    }

    // MARK: The system pill value

    @Test(arguments: [nil, true, false] as [Bool?])
    func theOldPillKeyMovesIntoSettings(legacy: Bool?) {
        let defaults = scratchDefaults()
        if let legacy { defaults.set(legacy, forKey: "module.bluetooth.hideSystemPill") }
        let shell = SettingsRecorder(backend: defaults)
        let pill = FakePillSwitch()
        let module = module(pill: pill)
        module.attach(shell.context)
        #expect(shell.settings.bool(BluetoothModule.hidesPillKey) == legacy)
        #expect(module.hidesSystemPill == (legacy ?? false))
        #expect(pill.calls == (legacy == true ? ["hide"] : []))
    }

    @Test func thePillValueReadsAndWritesThroughTheStore() {
        let shell = SettingsRecorder()
        let pill = FakePillSwitch()
        let module = module(pill: pill)
        module.attach(shell.context)
        module.hidesSystemPill = true
        #expect(shell.settings.bool(BluetoothModule.hidesPillKey) == true)
        shell.settings.set(BluetoothModule.hidesPillKey, .bool(false))
        #expect(!module.hidesSystemPill)
        #expect(pill.calls == ["hide", "restore"])
    }

    @Test func itHasASettingsPage() {
        #expect(module().settingsContent != nil)
    }
}

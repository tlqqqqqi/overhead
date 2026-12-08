import Foundation
import SwiftUI
import Testing
@testable import Overhead

/// Connect peeks: the start burst is ignored, a connect peeks name, symbol and ring
/// after the battery read, empty reads retry after 1 s and 3 s, a low bud peeks once per
/// crossing, disconnects are silent.
@MainActor
struct BluetoothModuleTests {
    let watcher = FakeConnectWatcher()
    let reader = FakeBatteryReader()
    let scheduler = SchedulerSpy()
    let shell = ContextRecorder()
    let module: BluetoothModule

    init() {
        module = BluetoothModule(watcher: watcher, reader: reader, scheduler: scheduler)
        shell.now = 100
        module.attach(shell.context)
        module.usageChanged(true)
    }

    /// Past the start burst.
    private func later(_ seconds: TimeInterval = 10) { shell.now += seconds }

    private func fire(at t: TimeInterval) async {
        shell.now = t
        scheduler.fire(until: t)
        await module.settle()
    }

    private var connectPeeks: [PeekItem] { shell.peeks.filter { $0.key == BluetoothModule.connectedKey } }
    private var lowPeeks: [PeekItem] { shell.peeks.filter { $0.key.hasPrefix(BluetoothModule.lowKeyPrefix) } }

    @Test func attachingStartsTheWatcher() {
        #expect(watcher.isRunning)
    }

    @Test func theStartBurstForDevicesAlreadyConnectedIsIgnored() async {
        reader.answers = [[buds(left: 80, right: 80)]]
        shell.now = 101
        watcher.connect(budsAddress)
        await module.settle()
        #expect(shell.peeks.isEmpty)
    }

    @Test func aConnectPeeksNameSymbolAndRingAfterTheBatteryRead() async {
        reader.answers = [[buds(left: 84, right: 87, caseLevel: 100)]]
        later()
        watcher.connect(budsAddress)
        #expect(shell.peeks.isEmpty)
        await module.settle()
        #expect(connectPeeks == [PeekItem(
            key: BluetoothModule.connectedKey,
            text: "Test Buds connected",
            symbol: "airpods.pro",
            tint: .white,
            ring: 0.84,
            notice: BluetoothModule.connectedNotice.id
        )])
    }

    @Test func emptyReadsRetryAfterOneAndThreeSeconds() async {
        reader.answers = [[buds(left: nil, right: nil)], [buds(left: nil, right: nil)], [buds(left: 50, right: 60)]]
        later()
        let connectedAt = shell.now
        watcher.connect(budsAddress)
        await module.settle()
        #expect(shell.peeks.isEmpty)

        await fire(at: connectedAt + 1)
        #expect(reader.reads == 2)
        #expect(shell.peeks.isEmpty)

        await fire(at: connectedAt + 3)
        #expect(reader.reads == 3)
        #expect(connectPeeks.map(\.ring) == [0.5])
    }

    @Test func stillEmptyAfterTheRetriesPeeksTheFirstGuessOrNoRing() async {
        reader.answers = [[]]
        later()
        let connectedAt = shell.now
        watcher.connect(budsAddress, guess: BluetoothBattery(left: 70, right: 65))
        await module.settle()
        await fire(at: connectedAt + 1)
        #expect(shell.peeks.isEmpty)
        await fire(at: connectedAt + 3)
        #expect(connectPeeks.count == 1)
        #expect(connectPeeks.first?.ring == 0.65)
        #expect(connectPeeks.first?.symbol == DeviceSymbol.generic)
    }

    @Test func aSecondConnectWithoutADisconnectDoesNotPeekAgain() async {
        reader.answers = [[buds(left: 84, right: 87)]]
        later()
        watcher.connect(budsAddress)
        await module.settle()
        watcher.connect(budsAddress)
        await module.settle()
        #expect(connectPeeks.count == 1)
    }

    @Test func disconnectsAreSilentAndAReconnectPeeksAgain() async {
        reader.answers = [[buds(left: 84, right: 87)]]
        later()
        watcher.connect(budsAddress)
        await module.settle()
        watcher.disconnect(budsAddress)
        await module.settle()
        #expect(shell.peeks.count == 1)
        #expect(scheduler.live.isEmpty, "no polling with nothing connected")

        later()
        watcher.connect(budsAddress)
        await module.settle()
        #expect(connectPeeks.count == 2)
    }

    @Test func aLowBudPeeksOncePerCrossing() async {
        reader.answers = [[buds(left: 30, right: 40)]]
        later()
        let start = shell.now
        watcher.connect(budsAddress)
        await module.settle()
        #expect(lowPeeks.isEmpty)

        reader.answers = [[buds(left: 10, right: 40)]]
        await fire(at: start + BluetoothModule.pollInterval)
        #expect(lowPeeks.map(\.text) == ["Test Buds: left bud low"])
        #expect(lowPeeks.first?.tint == .orange)

        reader.answers = [[buds(left: 9, right: 40)]]
        await fire(at: start + 2 * BluetoothModule.pollInterval)
        #expect(lowPeeks.count == 1, "still low: no second peek")

        reader.answers = [[buds(left: 60, right: 40)]]
        await fire(at: start + 3 * BluetoothModule.pollInterval)
        reader.answers = [[buds(left: 8, right: 7)]]
        await fire(at: start + 4 * BluetoothModule.pollInterval)
        #expect(lowPeeks.map(\.text) == ["Test Buds: left bud low", "Test Buds: left bud low", "Test Buds: right bud low"])
    }

    @Test func aDeviceConnectedAtStartIsStillWatchedForALowBud() async {
        reader.answers = [[buds(left: 30, right: 40)]]
        shell.now = 100.5
        watcher.connect(budsAddress)
        await module.settle()
        reader.answers = [[buds(left: 40, right: 5)]]
        await fire(at: 100.5 + BluetoothModule.pollInterval)
        #expect(lowPeeks.map(\.text) == ["Test Buds: right bud low"])
        #expect(connectPeeks.isEmpty)
    }
}

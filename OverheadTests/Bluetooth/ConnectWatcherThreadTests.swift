import Foundation
import Testing
@testable import Overhead

/// IOBluetooth delivers connect notifications on a CoreBluetooth queue, not the main thread
/// (crash reports): the watcher must take them anywhere and report on main.
@MainActor
struct ConnectWatcherThreadTests {
    @Test func aConnectDeliveredOffTheMainThreadIsReportedOnMain() async {
        let watcher = IOBluetoothConnectWatcher()
        let connection = BluetoothConnection(address: BluetoothAddress("00-11-22-33-44-55"), name: "Test Buds")
        let reported = await withCheckedContinuation { (done: CheckedContinuation<(ConnectEvent, Bool), Never>) in
            watcher.onEvent = { event in done.resume(returning: (event, Thread.isMainThread)) }
            DispatchQueue.global().async { watcher.deliver(.connected(connection)) }
        }
        #expect(reported.0 == .connected(connection))
        #expect(reported.1)
    }

    @Test func aDisconnectDeliveredOffTheMainThreadIsReportedOnMain() async {
        let watcher = IOBluetoothConnectWatcher()
        let address = BluetoothAddress("00-11-22-33-44-55")
        let reported = await withCheckedContinuation { (done: CheckedContinuation<(ConnectEvent, Bool), Never>) in
            watcher.onEvent = { event in done.resume(returning: (event, Thread.isMainThread)) }
            DispatchQueue.global().async { watcher.deliver(.disconnected(address)) }
        }
        #expect(reported.0 == .disconnected(address))
        #expect(reported.1)
    }
}

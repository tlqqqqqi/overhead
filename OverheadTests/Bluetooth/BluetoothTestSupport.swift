import Foundation
@testable import Overhead

@MainActor
final class FakeConnectWatcher: ConnectWatching {
    var onEvent: ((ConnectEvent) -> Void)?
    private(set) var isRunning = false

    func start() { isRunning = true }
    func stop() { isRunning = false }

    func connect(_ address: String, name: String? = "Test Buds", guess: BluetoothBattery? = nil) {
        onEvent?(.connected(BluetoothConnection(address: BluetoothAddress(address), name: name, firstGuess: guess)))
    }

    func disconnect(_ address: String) {
        onEvent?(.disconnected(BluetoothAddress(address)))
    }
}

/// Answers each read with the next queued answer, then repeats the last one.
@MainActor
final class FakeBatteryReader: BatteryReading {
    var answers: [[BluetoothDeviceInfo]] = []
    private(set) var reads = 0

    func connectedDevices() async throws -> [BluetoothDeviceInfo] {
        reads += 1
        guard !answers.isEmpty else { return [] }
        return answers.count > 1 ? answers.removeFirst() : answers[0]
    }
}

let budsAddress = "aa-bb-cc-00-00-01"

func buds(left: Int?, right: Int?, caseLevel: Int? = nil) -> BluetoothDeviceInfo {
    BluetoothDeviceInfo(
        name: "Test Buds",
        address: BluetoothAddress(budsAddress),
        vendorID: 0x004C,
        productID: 0x2014,
        minorType: "Headphones",
        battery: BluetoothBattery(left: left, right: right, caseLevel: caseLevel)
    )
}

@MainActor
final class FakePillSwitch: ConnectPillSwitching {
    private(set) var calls: [String] = []

    func hideSystemPill() { calls.append("hide") }
    func restoreSystemPill() { calls.append("restore") }
}

/// Another app's preferences, as a dictionary.
@MainActor
final class FakePreferenceDomain: PreferenceDomain {
    var values: [String: Any] = [:]
    private(set) var writes = 0

    func value(forKey key: String) -> Any? { values[key] }
    func set(_ value: Any?, forKey key: String) {
        writes += 1
        values[key] = value
    }
}

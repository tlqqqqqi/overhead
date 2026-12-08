import Foundation
import IOBluetooth
import os

/// A device that just connected. The name and address are runtime data only.
struct BluetoothConnection: Equatable, Sendable {
    var address: BluetoothAddress
    var name: String?
    /// The instant buds levels IOBluetooth may offer before system_profiler answers.
    var firstGuess: BluetoothBattery?
}

enum ConnectEvent: Equatable, Sendable {
    case connected(BluetoothConnection)
    case disconnected(BluetoothAddress)
}

/// Reports Bluetooth connects and disconnects on the main actor; IOBluetooth in the app, a
/// fake in tests. It reports everything, including the burst for devices already connected
/// when it starts: the module decides what is worth a peek.
@MainActor
protocol ConnectWatching: AnyObject {
    var onEvent: ((ConnectEvent) -> Void)? { get set }
    func start()
    func stop()
}

/// `IOBluetoothDevice.registerForConnectNotifications:selector:` for any connect, and a
/// per-device `registerForDisconnectNotification:selector:` for its disconnect
/// (IOBluetoothDevice.h, macOS SDK). Callbacks are delivered on the registering run loop.
@MainActor
final class IOBluetoothConnectWatcher: NSObject, ConnectWatching {
    var onEvent: ((ConnectEvent) -> Void)?

    private var connectNotification: IOBluetoothUserNotification?
    private var disconnectNotifications: [BluetoothAddress: IOBluetoothUserNotification] = [:]
    private nonisolated static let log = Logger(subsystem: "dev.overhead.Overhead", category: "bluetooth")

    func start() {
        guard connectNotification == nil else { return }
        connectNotification = IOBluetoothDevice.register(
            forConnectNotifications: self,
            selector: #selector(deviceConnected(_:device:))
        )
    }

    func stop() {
        connectNotification?.unregister()
        connectNotification = nil
        for notification in disconnectNotifications.values { notification.unregister() }
        disconnectNotifications = [:]
    }

    // IOBluetooth calls these on a CoreBluetooth queue, not the main thread (crash reports,
    //): read the device where the call lands, then hop to main.
    @objc private nonisolated func deviceConnected(_ notification: IOBluetoothUserNotification, device: IOBluetoothDevice) {
        guard let addressString = device.addressString else { return }
        let connection = BluetoothConnection(
            address: BluetoothAddress(addressString), name: device.name, firstGuess: Self.firstGuess(device)
        )
        Self.log.debug("connected \(addressString, privacy: .private)")
        let box = DeviceBox(device: device)
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { self?.connected(connection, device: box.device) }
        }
    }

    @objc private nonisolated func deviceDisconnected(_ notification: IOBluetoothUserNotification, device: IOBluetoothDevice) {
        notification.unregister()
        guard let addressString = device.addressString else { return }
        deliver(.disconnected(BluetoothAddress(addressString)))
    }

    /// Reports an event on the main thread, wherever it was called from.
    nonisolated func deliver(_ event: ConnectEvent) {
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { self?.report(event) }
        }
    }

    private func connected(_ connection: BluetoothConnection, device: IOBluetoothDevice) {
        if disconnectNotifications[connection.address] == nil {
            disconnectNotifications[connection.address] = device.register(
                forDisconnectNotification: self,
                selector: #selector(deviceDisconnected(_:device:))
            )
        }
        onEvent?(.connected(connection))
    }

    private func report(_ event: ConnectEvent) {
        if case let .disconnected(address) = event { disconnectNotifications[address] = nil }
        onEvent?(event)
    }

    /// The private `batteryPercentLeft/Right` keys, read only when the device answers to them.
    private nonisolated static func firstGuess(_ device: IOBluetoothDevice) -> BluetoothBattery? {
        func level(_ key: String) -> Int? {
            guard device.responds(to: NSSelectorFromString(key)),
                  let value = (device.value(forKey: key) as? NSNumber)?.intValue,
                  value > 0, value <= 100
            else { return nil }
            return value
        }
        let battery = BluetoothBattery(left: level("batteryPercentLeft"), right: level("batteryPercentRight"))
        return battery.isEmpty ? nil : battery
    }
}

/// Carries an IOBluetoothDevice to the main thread; it is only read there.
private struct DeviceBox: @unchecked Sendable {
    let device: IOBluetoothDevice
}

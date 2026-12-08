import Foundation
import SwiftUI

/// AirPods and Bluetooth connect peeks: a connect peeks the device's symbol, name and
/// one battery ring; a bud crossing 10% peeks a warning once. Disconnects are silent. No
/// section, widget or shoulder. Not in use (both peeks off), nothing is watched or polled.
@MainActor
final class BluetoothModule: NotchModule {
    let id = "bluetooth"

    static let connectedKey = "bluetooth.connected"
    static let lowKeyPrefix = "bluetooth.low."
    /// Connects this soon after start are the burst for devices already connected.
    static let startQuiet: TimeInterval = 2
    /// Re-reads after a connect while system_profiler has no levels yet, from the connect.
    static let retryDelays: [TimeInterval] = [1, 3]
    static let pollInterval: TimeInterval = 5 * 60
    static let lowLevel = 10

    private enum Side: String, CaseIterable {
        case left, right
        func level(_ battery: BluetoothBattery) -> Int? { self == .left ? battery.left : battery.right }
    }

    private struct Tracked {
        var connection: BluetoothConnection
        var connectedAt: TimeInterval
        /// Waiting for a battery read to peek the connect; false for the start burst.
        var awaitsConnectPeek: Bool
        var symbol: String = DeviceSymbol.generic
        var lowSides: Set<Side> = []
        var retry: ShellCancellable?
    }

    private let watcher: ConnectWatching
    private let reader: BatteryReading
    private let scheduler: ShellScheduling
    private let pillSwitch: ConnectPillSwitching
    private var context: ModuleContext?
    private var startedAt: TimeInterval = 0
    private var devices: [BluetoothAddress: Tracked] = [:]
    private var poll: ShellCancellable?
    /// Battery reads in flight, removed as they finish.
    private var reads: [UUID: Task<Void, Never>] = [:]
    private var isWatching = false
    /// Bumped on every stop, so a read that started before it is ignored when it finishes.
    private var generation = 0
    private var settingsObservation: SettingsObservation?

    /// Off: the macOS "Connected" pill cannot be hidden on macOS 26 (both
    /// preference switches failed), and two notices for one connect is one too many. The
    /// low-bud warning stays.
    static let connectedNotice = Notice(id: "bluetooth.connected", title: "Peek when a device connects",
                                        defaultOn: false, kind: .peek)
    static let lowNotice = Notice(id: "bluetooth.low", title: "Peek when an earbud runs low",
                                  defaultOn: true, kind: .peek)
    var notices: [Notice] { [Self.connectedNotice, Self.lowNotice] }

    /// In Settings; migrated from the old UserDefaults key.
    static let hidesPillKey = "bluetooth.hideSystemPill"
    private static let legacyHidesPillKey = "module.bluetooth.hideSystemPill"

    /// Turns the macOS "Connected" pill off while on. Off by default: the preference key is
    /// not yet confirmed live on macOS 26. Kept in Settings (`hidesPillKey`).
    var hidesSystemPill = false {
        didSet {
            guard hidesSystemPill != oldValue else { return }
            context?.settings.set(Self.hidesPillKey, .bool(hidesSystemPill))
            if hidesSystemPill { pillSwitch.hideSystemPill() } else { pillSwitch.restoreSystemPill() }
        }
    }

    convenience init() {
        self.init(
            watcher: IOBluetoothConnectWatcher(),
            reader: SystemProfilerBatteryReader(),
            scheduler: MainActorScheduler(),
            pillSwitch: PreferencesConnectPillSwitch()
        )
    }

    init(
        watcher: ConnectWatching,
        reader: BatteryReading,
        scheduler: ShellScheduling,
        pillSwitch: ConnectPillSwitching = NoPillSwitch()
    ) {
        self.watcher = watcher
        self.reader = reader
        self.scheduler = scheduler
        self.pillSwitch = pillSwitch
    }

    func attach(_ context: ModuleContext) {
        self.context = context
        watcher.onEvent = { [weak self] in self?.handle($0) }
        context.settings.migrateBool(legacyKey: Self.legacyHidesPillKey, to: Self.hidesPillKey)
        let hides = context.settings.bool(Self.hidesPillKey) ?? false
        if hides {
            hidesSystemPill = true
        }
        settingsObservation = context.settings.observe { [weak self] settings in
            self?.hidesSystemPill = settings.bool(Self.hidesPillKey) ?? false
        }
    }

    /// Watches connects only while one of its peeks is on. Starting again is a silent
    /// baseline: the devices already connected arrive as the start burst.
    func usageChanged(_ inUse: Bool) {
        guard inUse != isWatching else { return }
        isWatching = inUse
        if inUse {
            startedAt = now
            watcher.start()
        } else {
            watcher.stop()
            generation += 1
            poll?.cancel()
            poll = nil
            for device in devices.values { device.retry?.cancel() }
            devices = [:]
            for read in reads.values { read.cancel() }
        }
    }

    var settingsContent: AnyView? { AnyView(BluetoothSettingsView(settings: context?.settings)) }

    func visibilityChanged(_ visibility: ModuleVisibility) {}

    /// Waits for every battery read in flight; for tests.
    func settle() async {
        while let task = reads.values.first {
            await task.value
        }
    }

    private var now: TimeInterval { context?.now() ?? 0 }

    // MARK: Events

    private func handle(_ event: ConnectEvent) {
        switch event {
        case .connected(let connection):
            guard devices[connection.address] == nil else { return }
            let isBurst = now - startedAt < Self.startQuiet
            devices[connection.address] = Tracked(connection: connection, connectedAt: now, awaitsConnectPeek: !isBurst)
            if !isBurst { read(attempt: 0, for: connection.address) }
            schedulePoll()
        case .disconnected(let address):
            devices[address]?.retry?.cancel()
            devices[address] = nil
            if devices.isEmpty {
                poll?.cancel()
                poll = nil
            }
        }
    }

    // MARK: Battery reads

    private func read(attempt: Int, for address: BluetoothAddress) {
        devices[address]?.retry = nil
        let generation = generation
        track { [weak self] in
            guard let self else { return }
            let found = try? await self.reader.connectedDevices()
            // Stopped meanwhile: a stale answer.
            guard generation == self.generation else { return }
            self.answer(found ?? [], attempt: attempt, for: address)
        }
    }

    private func answer(_ found: [BluetoothDeviceInfo], attempt: Int, for address: BluetoothAddress) {
        guard var device = devices[address], device.awaitsConnectPeek else { return }
        let info = found.first { $0.address == address }
        if let info {
            device.symbol = DeviceSymbol.name(vendorID: info.vendorID, productID: info.productID, minorType: info.minorType)
        }
        let battery = info?.battery ?? BluetoothBattery()
        if battery.isEmpty, attempt < Self.retryDelays.count {
            let deadline = device.connectedAt + Self.retryDelays[attempt]
            device.retry = scheduler.schedule(at: deadline) { [weak self] in
                self?.read(attempt: attempt + 1, for: address)
            }
            devices[address] = device
            return
        }
        device.awaitsConnectPeek = false
        devices[address] = device
        let ring = battery.ring ?? device.connection.firstGuess?.ring
        context?.peek(PeekItem(
            key: Self.connectedKey,
            text: "\(name(of: device, info: info)) connected",
            symbol: device.symbol,
            tint: .white,
            ring: ring,
            notice: Self.connectedNotice.id
        ))
        if !battery.isEmpty { checkLow(address, battery: battery, info: info) }
    }

    // MARK: Low buds

    private func schedulePoll() {
        guard poll == nil, !devices.isEmpty else { return }
        poll = scheduler.schedule(at: now + Self.pollInterval) { [weak self] in
            guard let self else { return }
            self.poll = nil
            let generation = self.generation
            self.track { [weak self] in
                guard let self else { return }
                let found = (try? await self.reader.connectedDevices()) ?? []
                guard generation == self.generation else { return }
                for info in found where self.devices[info.address] != nil {
                    self.checkLow(info.address, battery: info.battery, info: info)
                }
                self.schedulePoll()
            }
        }
    }

    /// Peeks once when a bud goes to 10% or below; it re-arms when the bud is above again.
    private func checkLow(_ address: BluetoothAddress, battery: BluetoothBattery, info: BluetoothDeviceInfo?) {
        guard var device = devices[address] else { return }
        if let info {
            device.symbol = DeviceSymbol.name(vendorID: info.vendorID, productID: info.productID, minorType: info.minorType)
        }
        for side in Side.allCases {
            guard let level = side.level(battery) else { continue }
            if level <= Self.lowLevel {
                guard !device.lowSides.contains(side) else { continue }
                device.lowSides.insert(side)
                context?.peek(PeekItem(
                    key: Self.lowKeyPrefix + side.rawValue,
                    text: "\(name(of: device, info: info)): \(side.rawValue) bud low",
                    symbol: device.symbol,
                    tint: .orange,
                    ring: Double(level) / 100,
                    notice: Self.lowNotice.id
                ))
            } else {
                device.lowSides.remove(side)
            }
        }
        devices[address] = device
    }

    private func name(of device: Tracked, info: BluetoothDeviceInfo?) -> String {
        device.connection.name ?? info?.name ?? "Bluetooth device"
    }

    private func track(_ work: @escaping @MainActor () async -> Void) {
        let id = UUID()
        reads[id] = Task { @MainActor [weak self] in
            await work()
            self?.reads[id] = nil
        }
    }
}

/// Leaves the macOS pill alone.
@MainActor
final class NoPillSwitch: ConnectPillSwitching {
    func hideSystemPill() {}
    func restoreSystemPill() {}
}

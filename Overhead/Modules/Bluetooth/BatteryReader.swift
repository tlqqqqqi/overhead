import Foundation

/// A Bluetooth address compared by its hex digits only, so IOBluetooth's `aa-bb-cc-...` and
/// system_profiler's `AA:BB:CC:...` match. Runtime data only: never logged above debug.
struct BluetoothAddress: Hashable, Sendable {
    let digits: String

    init(_ text: String) {
        digits = String(text.uppercased().filter(\.isHexDigit))
    }
}

/// Battery levels in percent, as macOS reports them; any may be missing.
struct BluetoothBattery: Equatable, Sendable {
    var left: Int?
    var right: Int?
    var caseLevel: Int?
    var main: Int?

    init(left: Int? = nil, right: Int? = nil, caseLevel: Int? = nil, main: Int? = nil) {
        self.left = left
        self.right = right
        self.caseLevel = caseLevel
        self.main = main
    }

    var isEmpty: Bool { left == nil && right == nil && caseLevel == nil && main == nil }

    /// The peek's one ring (0-1): the lower bud, else the single level. The case never counts
    ///.
    var ring: Double? {
        let buds = [left, right].compactMap { $0 }
        guard let level = buds.min() ?? main else { return nil }
        return Double(min(max(level, 0), 100)) / 100
    }
}

/// One connected device as system_profiler lists it.
struct BluetoothDeviceInfo: Equatable, Sendable {
    var name: String
    var address: BluetoothAddress
    var vendorID: Int?
    var productID: Int?
    var minorType: String?
    var battery: BluetoothBattery
}

/// Reads the connected devices and their batteries. Slow work runs off the main actor.
@MainActor
protocol BatteryReading: AnyObject {
    func connectedDevices() async throws -> [BluetoothDeviceInfo]
}

/// Parses `system_profiler SPBluetoothDataType -json`.
enum BluetoothProfile {
    struct Malformed: Error {}

    static func parse(_ data: Data) throws -> [BluetoothDeviceInfo] {
        guard
            let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
            let sections = root["SPBluetoothDataType"] as? [[String: Any]]
        else { throw Malformed() }
        var devices: [BluetoothDeviceInfo] = []
        for section in sections {
            // A list of one-key dictionaries: device name -> fields.
            let connected = section["device_connected"] as? [[String: Any]] ?? []
            for entry in connected {
                for (name, value) in entry {
                    guard let fields = value as? [String: Any] else { continue }
                    devices.append(device(name: name, fields: fields))
                }
            }
        }
        return devices
    }

    private static func device(name: String, fields: [String: Any]) -> BluetoothDeviceInfo {
        BluetoothDeviceInfo(
            name: name,
            address: BluetoothAddress(fields["device_address"] as? String ?? ""),
            vendorID: hex(fields["device_vendorID"]),
            productID: hex(fields["device_productID"]),
            minorType: fields["device_minorType"] as? String,
            battery: BluetoothBattery(
                left: percent(fields["device_batteryLevelLeft"]),
                right: percent(fields["device_batteryLevelRight"]),
                caseLevel: percent(fields["device_batteryLevelCase"]),
                main: percent(fields["device_batteryLevelMain"])
            )
        )
    }

    /// "0x2014" -> 0x2014.
    private static func hex(_ value: Any?) -> Int? {
        guard let text = value as? String else { return nil }
        let digits = text.lowercased().hasPrefix("0x") ? String(text.dropFirst(2)) : text
        return Int(digits, radix: 16)
    }

    /// "84 %", "84%" or "84" with a no-break space -> 84. The separator follows the locale.
    private static func percent(_ value: Any?) -> Int? {
        guard let text = value as? String else { return nil }
        let digits = text.prefix { $0.isWholeNumber || $0.isWhitespace }.filter(\.isWholeNumber)
        guard let level = Int(digits) else { return nil }
        return min(max(level, 0), 100)
    }
}

/// Runs `/usr/sbin/system_profiler SPBluetoothDataType -json` (about 0.4 s) off the main
/// actor, with an argument array and no shell.
final class SystemProfilerBatteryReader: BatteryReading {
    nonisolated static let tool = URL(fileURLWithPath: "/usr/sbin/system_profiler")

    nonisolated struct Failed: Error { let status: Int32 }

    func connectedDevices() async throws -> [BluetoothDeviceInfo] {
        try BluetoothProfile.parse(try await rawOutput())
    }

    nonisolated func rawOutput() async throws -> Data {
        try await Task.detached(priority: .utility) {
            let process = Process()
            process.executableURL = Self.tool
            process.arguments = ["SPBluetoothDataType", "-json"]
            process.standardInput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            let out = Pipe()
            process.standardOutput = out
            try process.run()
            // Read before waiting, so a full pipe cannot stall the tool.
            let data = try out.fileHandleForReading.readToEnd() ?? Data()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { throw Failed(status: process.terminationStatus) }
            return data
        }.value
    }
}

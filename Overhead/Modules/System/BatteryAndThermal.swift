import Foundation

/// `ProcessInfo.thermalState`, the only public thermal signal.
enum ThermalLevel: Int, Comparable, Sendable {
    case nominal, fair, serious, critical

    init(_ state: ProcessInfo.ThermalState) {
        switch state {
        case .nominal: self = .nominal
        case .fair: self = .fair
        case .serious: self = .serious
        case .critical: self = .critical
        @unknown default: self = .critical
        }
    }

    static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }

    var title: String {
        switch self {
        case .nominal: "Normal"
        case .fair: "Fair"
        case .serious: "Serious"
        case .critical: "Critical"
        }
    }
}

/// The internal battery from the public power-source API (`IOPSGetPowerSourceDescription`).
struct BatteryRaw: Equatable, Sendable {
    var percent: Int
    var isCharging: Bool
    var onAC: Bool
    var isCharged: Bool
    /// Nil while macOS is still estimating, or when it does not apply.
    var minutesToEmpty: Int?
    var minutesToFull: Int?

    /// On the power adapter, charging or holding the charge: what the Battery history marks.
    var isPowered: Bool { onAC || isCharging }

    /// Parses one power source description; nil when it is not an internal battery.
    /// Keys from IOPSKeys.h ("Type", "Current Capacity", "Max Capacity", "Is Charging",
    /// "Power Source State", "Time to Empty", "Time to Full Charge", "Is Charged").
    init?(description: [String: Any]) {
        guard description["Type"] as? String == "InternalBattery",
              let current = description["Current Capacity"] as? Int,
              let max = description["Max Capacity"] as? Int, max > 0
        else { return nil }
        percent = Int((Double(current) / Double(max) * 100).rounded())
        isCharging = description["Is Charging"] as? Bool ?? false
        onAC = description["Power Source State"] as? String == "AC Power"
        isCharged = description["Is Charged"] as? Bool ?? false
        // -1 means "still calculating".
        let empty = description["Time to Empty"] as? Int ?? -1
        let full = description["Time to Full Charge"] as? Int ?? -1
        minutesToEmpty = !onAC && empty > 0 ? empty : nil
        minutesToFull = isCharging && full > 0 ? full : nil
    }

    init(percent: Int, isCharging: Bool, onAC: Bool, isCharged: Bool = false, minutesToEmpty: Int? = nil, minutesToFull: Int? = nil) {
        self.percent = percent
        self.isCharging = isCharging
        self.onAC = onAC
        self.isCharged = isCharged
        self.minutesToEmpty = minutesToEmpty
        self.minutesToFull = minutesToFull
    }
}

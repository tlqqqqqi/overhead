import Foundation

enum SystemAlert: CaseIterable, Hashable, Sendable {
    case cpu, memory, thermal, battery
}

/// The readings alerts look at. Nil means not read: it changes nothing.
struct AlertInputs: Equatable, Sendable {
    var cpu: Double?
    var pressure: MemoryPressure?
    var thermal: ThermalLevel?
    var battery: BatteryRaw?

    init(cpu: Double? = nil, pressure: MemoryPressure? = nil, thermal: ThermalLevel? = nil, battery: BatteryRaw? = nil) {
        self.cpu = cpu
        self.pressure = pressure
        self.thermal = thermal
        self.battery = battery
    }

    init(_ snapshot: StatsSnapshot) {
        self.init(cpu: snapshot.cpu?.total, pressure: snapshot.memory?.pressure, thermal: snapshot.thermal, battery: snapshot.battery)
    }
}

/// When the notch warns: CPU above 85% for 3 minutes (Settings: 2 to 10), memory pressure at
/// warning or worse for 2 minutes, thermal state serious, battery below 20% unplugged. An alert
/// clears after a minute back under its threshold with a hysteresis band (CPU under 75%,
/// pressure normal, thermal fair or better); a low battery clears at once when plugged in.
struct AlertRules: Equatable, Sendable {
    struct Rule: Sendable {
        var raiseAfter: TimeInterval
        var clearAfter: TimeInterval
        /// Nil when the input is missing.
        var isOver: @Sendable (AlertInputs) -> Bool?
        var isClear: @Sendable (AlertInputs) -> Bool?
    }

    /// The CPU alert's default delay, in seconds (Settings may change it).
    static let defaultCPURaiseAfter: TimeInterval = 180

    static func rule(for alert: SystemAlert, cpuRaiseAfter: TimeInterval = defaultCPURaiseAfter) -> Rule {
        switch alert {
        case .cpu:
            Rule(raiseAfter: cpuRaiseAfter, clearAfter: 60, isOver: { $0.cpu.map { $0 > 0.85 } }, isClear: { $0.cpu.map { $0 < 0.75 } })
        case .memory:
            Rule(raiseAfter: 120, clearAfter: 60, isOver: { $0.pressure.map { $0 >= .warning } }, isClear: { $0.pressure.map { $0 == .normal } })
        case .thermal:
            Rule(raiseAfter: 0, clearAfter: 60, isOver: { $0.thermal.map { $0 >= .serious } }, isClear: { $0.thermal.map { $0 <= .fair } })
        case .battery:
            Rule(
                raiseAfter: 0, clearAfter: 0,
                isOver: { $0.battery.map { !$0.onAC && $0.percent < 20 } },
                isClear: { $0.battery.map { $0.onAC || $0.percent >= 25 } }
            )
        }
    }

    /// How long the CPU must stay high before its alert.
    var cpuRaiseAfter: TimeInterval = AlertRules.defaultCPURaiseAfter

    /// Active alerts, in the order they were raised.
    private(set) var active: [SystemAlert] = []
    private var overSince: [SystemAlert: TimeInterval] = [:]
    private var clearSince: [SystemAlert: TimeInterval] = [:]

    /// Applies one reading and returns the alerts it raised; each alert is raised once until it
    /// clears.
    mutating func update(_ inputs: AlertInputs, at now: TimeInterval) -> [SystemAlert] {
        var raised: [SystemAlert] = []
        for alert in SystemAlert.allCases {
            let rule = Self.rule(for: alert, cpuRaiseAfter: cpuRaiseAfter)
            if active.contains(alert) {
                guard let clear = rule.isClear(inputs) else { continue }
                if !clear {
                    clearSince[alert] = nil
                    continue
                }
                let since = clearSince[alert] ?? now
                clearSince[alert] = since
                if now - since >= rule.clearAfter {
                    active.removeAll { $0 == alert }
                    clearSince[alert] = nil
                }
            } else {
                guard let over = rule.isOver(inputs) else { continue }
                if !over {
                    overSince[alert] = nil
                    continue
                }
                let since = overSince[alert] ?? now
                overSince[alert] = since
                if now - since >= rule.raiseAfter {
                    active.append(alert)
                    overSince[alert] = nil
                    raised.append(alert)
                }
            }
        }
        return raised
    }

    static func == (lhs: AlertRules, rhs: AlertRules) -> Bool {
        lhs.cpuRaiseAfter == rhs.cpuRaiseAfter && lhs.active == rhs.active && lhs.overSince == rhs.overSince && lhs.clearSince == rhs.clearSince
    }
}

/// When a low battery peeks: on battery only, once per level per discharge,
/// at 20, 15, 10 and 5%. A drop past several levels announces only the lowest one reached.
/// Plugging in or rising to 25% or more starts over; on AC the level band the charge is in counts
/// as announced, so unplugging at 18% stays quiet until 15%, while 16% on AC then 15% on battery
/// peeks.
struct BatteryPeeks: Equatable, Sendable {
    static let levels = [20, 15, 10, 5]

    private var announced: Int?

    /// Applies one reading and returns the level to announce, if any.
    mutating func update(_ battery: BatteryRaw?) -> Int? {
        guard let battery else { return nil }
        if battery.onAC {
            announced = Self.levels.last { battery.percent <= $0 }
            return nil
        }
        let reached = Self.levels.last { battery.percent <= $0 }
        if battery.percent >= 25 { announced = nil }
        guard let reached else { return nil }
        if let announced, reached >= announced { return nil }
        announced = reached
        return reached
    }

    /// True when the reading ends the discharge: a pending level peek is stale.
    static func resets(_ battery: BatteryRaw?) -> Bool {
        guard let battery else { return false }
        return battery.onAC || battery.percent >= 25
    }

    static func text(for level: Int) -> String {
        level <= 5 ? "Plug in the charger now" : "Battery at \(level)%"
    }
}

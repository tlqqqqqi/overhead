import SwiftUI

/// One glance tile of the System tab (DESIGN.md, Metric): caption, a display value with its
/// unit, an optional sparkline and one secondary line.
struct TileModel: Identifiable, Equatable {
    var id: SystemDetail
    var caption: String
    var value: String
    var unit: String
    var secondary: String
    var series: HistorySeries?
    /// The graph's top; nil scales to the series' own peak.
    var seriesMax: Double?
    /// The metric's own hue (Palette): graph line, area, bars.
    var hue: Color
    /// The value's colour: the hue, or warning and critical when a load needs attention.
    var valueColor: Color
    var isLoading: Bool
}

/// The Home tile: the caption and the figure on top, no
/// symbol and no hairline, then the graph over the rest of the tile at its full width, no axes
/// or labels. The text keeps its size on a short tile; only the graph shrinks.
struct HomeTileLayout: Equatable {
    static let captionHeight: CGFloat = 14
    /// Room for a 20 pt rounded figure.
    static let figureHeight: CGFloat = 24
    static let gap: CGFloat = 4

    let caption: CGRect
    let figure: CGRect
    let graph: CGRect

    init(size: CGSize) {
        let width = max(size.width, 0)
        let height = max(size.height, 0)
        caption = CGRect(x: 0, y: 0, width: width, height: Self.captionHeight)
        figure = CGRect(x: 0, y: caption.maxY, width: width, height: Self.figureHeight)
        let top = min(figure.maxY + Self.gap, height)
        graph = CGRect(x: 0, y: top, width: width, height: height - top)
    }
}

/// Shades for two series of one metric, told apart on black.
enum SystemHues {
    static let cpuUser = Palette.cpu
    static let cpuSystem = Palette.cpu.opacity(0.45)
    static let download = Palette.network
    static let upload = Palette.network.opacity(0.5)
    static let performanceCores = Palette.cpu
    static let efficiencyCores = Palette.cpu.opacity(0.5)
    static let diskRead = Palette.disk
    static let diskWrite = Palette.disk.opacity(0.5)
    /// Charge bars while charging and the charging strip: the system accent, apart from the
    /// battery's mint on battery.
    static let charging = Color.accentColor

    static func symbol(_ detail: SystemDetail) -> String {
        switch detail {
        case .cpu: "cpu"
        case .memory: "memorychip"
        case .gpu: "display"
        case .network: "network"
        case .disk: "internaldrive"
        case .battery: "battery.75percent"
        case .sensors: "thermometer.medium"
        }
    }

    static func hue(_ detail: SystemDetail) -> Color {
        switch detail {
        case .cpu: Palette.cpu
        case .memory: Palette.memory
        case .gpu: Palette.gpu
        case .network: Palette.network
        case .disk: Palette.disk
        case .battery: Palette.battery
        case .sensors: Palette.temperature
        }
    }

    /// Memory is coloured by pressure: macOS keeps memory mostly used, so a used share would
    /// always read as a warning.
    static func memory(_ pressure: MemoryPressure?) -> Color {
        switch pressure {
        case .warning: Palette.warning
        case .critical: Palette.critical
        default: Palette.memory
        }
    }

    static func battery(_ battery: BatteryRaw) -> Color {
        guard !battery.onAC else { return Palette.battery }
        return battery.percent < 10 ? Palette.critical : battery.percent < 20 ? Palette.warning : Palette.battery
    }

    static func thermal(_ level: ThermalLevel?) -> Color {
        switch level {
        case .critical: Palette.critical
        case .serious: Palette.warning
        default: Palette.temperature
        }
    }
}

/// Builds the tiles from a snapshot. A group whose reader failed has no tile; a group not read
/// yet shows a loading tile on the real layout.
enum SystemTiles {
    static func tiles(_ s: StatsSnapshot) -> [TileModel] {
        var tiles: [TileModel] = []
        func add(_ group: MetricGroup, _ tile: TileModel) {
            if s.isShown(group) { tiles.append(tile) }
        }

        let cpuSecondary = s.cpu.map { cpu in
            [cpu.performance.map { "P \(Format.percent($0))" }, cpu.efficiency.map { "E \(Format.percent($0))" }]
                .compactMap { $0 }.joined(separator: "  ")
        }
        add(.cpu, load(.cpu, "CPU", s.cpu?.total, secondary: cpuSecondary, series: .cpu))

        let pressure = s.memory?.pressure
        var memory = load(.memory, "Memory", s.memory?.usedFraction, secondary: pressure.map { "Pressure \(title($0))" }, series: .memory)
        memory.valueColor = SystemHues.memory(pressure)
        add(.memory, memory)

        add(.gpu, load(.gpu, "GPU", s.gpu?.utilization, secondary: s.gpu?.memoryInUseBytes.map { Format.bytes($0) + " in use" }, series: .gpu))

        let down = s.network.map { Format.parts($0.inPerSecond, suffix: "/s") }
        add(.network, TileModel(
            id: .network, caption: "Network", value: down?.0 ?? "0", unit: down?.1 ?? "B/s",
            secondary: s.network.map { "Up " + Format.compactRate($0.outPerSecond) } ?? "",
            series: .networkIn, seriesMax: nil, hue: Palette.network, valueColor: Palette.network, isLoading: s.network == nil
        ))

        let free = s.disk?.freeBytes.map { Format.parts(Double($0), suffix: " free") }
        add(.disk, TileModel(
            id: .disk, caption: "Disk", value: free?.0 ?? "0", unit: free?.1 ?? "GB free",
            secondary: s.disk.map { "R \(Format.compactRate($0.readPerSecond))  W \(Format.compactRate($0.writePerSecond))" } ?? "",
            series: .diskRead, seriesMax: nil, hue: Palette.disk, valueColor: Palette.disk, isLoading: s.disk == nil
        ))

        if let battery = s.battery {
            tiles.append(TileModel(
                id: .battery, caption: "Battery", value: "\(battery.percent)", unit: "%",
                secondary: batteryState(battery), series: .battery, seriesMax: 1,
                hue: Palette.battery, valueColor: SystemHues.battery(battery), isLoading: false
            ))
        } else if s.isShown(.battery), s.availability[.battery] != .available {
            tiles.append(TileModel(
                id: .battery, caption: "Battery", value: "00", unit: "%", secondary: "", series: .battery, seriesMax: 1,
                hue: Palette.battery, valueColor: Palette.battery, isLoading: true
            ))
        }

        add(.sensors, TileModel(
            id: .sensors, caption: "Temperature", value: s.sensors?.soc.map { "\(Int($0.rounded()))" } ?? "00", unit: "°C",
            secondary: [s.sensors?.battery.map { "Battery \(Format.celsius($0))" }, s.sensors?.ssd.map { "SSD \(Format.celsius($0))" }]
                .compactMap { $0 }.joined(separator: "  "),
            series: .temperature, seriesMax: RingValue.temperatureRange.upperBound,
            hue: Palette.temperature, valueColor: SystemHues.thermal(s.thermal),
            isLoading: s.sensors?.soc == nil
        ))
        return tiles
    }

    /// Neither CPU nor memory can be read: the tab shows its error state.
    static func isBroken(_ s: StatsSnapshot) -> Bool {
        !s.isShown(.cpu) && !s.isShown(.memory)
    }

    static func title(_ pressure: MemoryPressure) -> String {
        switch pressure {
        case .normal: "normal"
        case .warning: "high"
        case .critical: "critical"
        }
    }

    static func batteryState(_ battery: BatteryRaw) -> String {
        if battery.isCharging {
            return battery.minutesToFull.map { "\(Format.duration(minutes: $0)) to full" } ?? "Charging"
        }
        if battery.onAC { return battery.isCharged ? "Charged" : "On power" }
        return battery.minutesToEmpty.map { "\(Format.duration(minutes: $0)) left" } ?? "On battery"
    }

    /// A percentage tile whose value turns warning from 75% and critical from 90%.
    private static func load(
        _ id: SystemDetail, _ caption: String, _ fraction: Double?, secondary: String?, series: HistorySeries
    ) -> TileModel {
        let hue = SystemHues.hue(id)
        return TileModel(
            id: id, caption: caption,
            value: fraction.map { String(Format.percent($0).dropLast()) } ?? "00", unit: "%",
            secondary: secondary ?? "", series: series, seriesMax: 1,
            hue: hue, valueColor: fraction.map { Palette.load($0, hue: hue) } ?? hue, isLoading: fraction == nil
        )
    }
}

extension Format {
    /// A byte count split into the number and its unit, for a display value: ("1.2", "MB/s").
    static func parts(_ count: Double, suffix: String = "") -> (String, String) {
        let text = bytes(count)
        guard let space = text.lastIndex(of: " ") else { return (text, suffix) }
        return (String(text[..<space]), String(text[text.index(after: space)...]) + suffix)
    }
}

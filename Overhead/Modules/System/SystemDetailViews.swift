import SwiftUI

// The detail layer of the System tab: one tile's figures, grown out of its tile in place of the
// grid. Every page fills the body (DetailLayout): a history card the full height of its column
// with the graph spanning the card, beside rings, rows and lists that scroll inside the body.
// Summary values, graphs and bars take the metric's hue; labels stay gray; list values `label`.

struct SystemDetailView: View {
    let module: SystemModule
    let detail: SystemDetail
    let close: () -> Void

    var body: some View {
        GeometryReader { geometry in
            let layout = DetailLayout(size: geometry.size)
            VStack(alignment: .leading, spacing: DetailLayout.gap) {
                HStack(spacing: 4) {
                    IconButton(symbol: "chevron.left", label: "Back to all figures", action: close)
                    Image(systemName: SystemHues.symbol(detail))
                        .font(.system(size: 13, weight: .semibold))
                        .symbolRenderingMode(.hierarchical)
                        .foregroundStyle(SystemHues.hue(detail))
                    Text(Self.title(detail))
                        .font(.system(size: 15, weight: .semibold))
                    Spacer()
                    RangeSwitch(range: Binding(get: { module.range }, set: { module.range = $0 }))
                }
                .frame(width: layout.header.width, height: layout.header.height)
                content(layout.body.size)
                    .frame(width: layout.body.width, height: layout.body.height, alignment: .topLeading)
            }
        }
    }

    static func title(_ detail: SystemDetail) -> String {
        switch detail {
        case .cpu: "CPU"
        case .memory: "Memory"
        case .gpu: "GPU"
        case .network: "Network"
        case .disk: "Disk"
        case .battery: "Battery"
        case .sensors: "Temperature"
        }
    }

    @ViewBuilder private func content(_ size: CGSize) -> some View {
        let s = module.snapshot
        let interval = module.sampleInterval
        let data = module.graphData
        switch detail {
        case .cpu: CPUDetail(snapshot: s, data: data, interval: interval, size: size)
        case .memory: MemoryDetail(snapshot: s, data: data, interval: interval, size: size)
        case .gpu: GPUDetail(snapshot: s, data: data, interval: interval, size: size)
        case .network: NetworkDetail(snapshot: s, data: data, interval: interval, size: size)
        case .disk: DiskDetail(snapshot: s, data: data, interval: interval, size: size)
        case .battery: BatteryDetail(snapshot: s, data: data, interval: interval, size: size)
        case .sensors: SensorsDetail(snapshot: s, data: data, interval: interval, size: size)
        }
    }
}

// MARK: - Details

private struct CPUDetail: View {
    let snapshot: StatsSnapshot
    let data: GraphData
    let interval: TimeInterval
    let size: CGSize

    var body: some View {
        Columns(size: size) {
            StackedHistoryCard(data: data, components: [
                (.cpuUser, "User", SystemHues.cpuUser, snapshot.cpu.map { Format.percent($0.user) } ?? "-"),
                (.cpuSystem, "System", SystemHues.cpuSystem, snapshot.cpu.map { Format.percent($0.system) } ?? "-"),
            ], interval: interval)
        } trailing: {
            if let cpu = snapshot.cpu {
                CoreRingRow(cores: cpu.cores, width: (size.width - DetailLayout.columnGap) / 2 - 16)
                    .padding(.horizontal, 8)
                HStack(spacing: 12) {
                    if let efficiency = cpu.efficiency {
                        LegendItem(color: SystemHues.efficiencyCores, label: "Efficiency", value: Format.percent(efficiency))
                    }
                    if let performance = cpu.performance {
                        LegendItem(color: SystemHues.performanceCores, label: "Performance", value: Format.percent(performance))
                    }
                }
                .padding(.horizontal, 8)
                DetailRow("Load", cpu.loadAverage.map { String(format: "%.2f", $0) }.joined(separator: "  "), note: "up " + Format.uptime(cpu.uptime))
            } else {
                LoadingRows(count: 3)
            }
            ProcessRows(title: "Top processes", processes: snapshot.processes?.byCPU) { Format.percent($0.cpu) }
        }
    }
}

private struct MemoryDetail: View {
    let snapshot: StatsSnapshot
    let data: GraphData
    let interval: TimeInterval
    let size: CGSize

    var body: some View {
        Columns(size: size) {
            if let memory = snapshot.memory {
                HStack(spacing: 10) {
                    ValueRing(
                        value: RingValue(memory.usedFraction), color: SystemHues.memory(memory.pressure),
                        figure: String(Format.percent(memory.usedFraction).dropLast()), unit: "%", label: "Used", diameter: 56
                    )
                    VStack(spacing: 0) {
                        DetailRow("Pressure", SystemTiles.title(memory.pressure).capitalized, tint: SystemHues.memory(memory.pressure))
                        DetailRow("Used", "\(Format.bytes(memory.used)) of \(Format.bytes(memory.total))")
                    }
                }
                .padding(.leading, 8)
                VStack(spacing: 0) {
                    DetailRow("App", Format.bytes(memory.app))
                    DetailRow("Wired", Format.bytes(memory.wired))
                    DetailRow("Compressed", Format.bytes(memory.compressed))
                    DetailRow("Cached files", Format.bytes(memory.cached))
                    DetailRow("Swap", "\(Format.bytes(memory.swapUsedBytes)) of \(Format.bytes(memory.swapTotalBytes))")
                }
            } else {
                LoadingRows(count: 6)
            }
        } trailing: {
            StackedHistoryCard(data: data, components: [
                (.memory, "Used", Palette.memory, snapshot.memory.map { Format.percent($0.usedFraction) } ?? "-"),
            ], interval: interval)
            .frame(height: size.height * 0.5)
            ProcessRows(title: "Top processes", processes: snapshot.processes?.byMemory) { Format.bytes($0.memoryBytes) }
        }
    }
}

private struct GPUDetail: View {
    let snapshot: StatsSnapshot
    let data: GraphData
    let interval: TimeInterval
    let size: CGSize

    var body: some View {
        Columns(size: size, share: 0.62) {
            StackedHistoryCard(data: data, components: [
                (.gpu, "Utilisation", Palette.gpu, snapshot.gpu.map { Format.percent($0.utilization) } ?? "-"),
            ], interval: interval)
        } trailing: {
            if let gpu = snapshot.gpu {
                let shares = [(gpu.utilization, "GPU"), gpu.renderer.map { ($0, "Render") }, gpu.tiler.map { ($0, "Tiler") }].compactMap { $0 }
                let diameter = min(72, ((size.width - DetailLayout.columnGap) * 0.38 - 16) / CGFloat(max(shares.count, 1)) - 8)
                HStack(spacing: 8) {
                    ForEach(shares, id: \.1) { share, label in
                        ValueRing(
                            value: RingValue(share), color: Palette.load(share, hue: Palette.gpu),
                            figure: String(Format.percent(share).dropLast()), unit: "%", label: label, diameter: diameter
                        )
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                VStack(spacing: 0) {
                    if let summary = HistorySummary(data.values(.gpu)) {
                        DetailRow("Average", Format.percent(summary.average), note: data.title.lowercased())
                        DetailRow("Peak", Format.percent(summary.peak), tint: Palette.gpu)
                    }
                    if let memory = gpu.memoryInUseBytes { DetailRow("Memory in use", Format.bytes(memory)) }
                    if let power = snapshot.power { DetailRow("Power", String(format: "%.1f W", power.gpuWatts), tint: Palette.gpu) }
                }
            } else {
                LoadingRows(count: 3)
            }
        }
    }
}

private struct NetworkDetail: View {
    let snapshot: StatsSnapshot
    let data: GraphData
    let interval: TimeInterval
    let size: CGSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Columns(size: size, share: 0.55) {
            if let network = snapshot.network {
                MirroredHistoryCard(
                    data: data,
                    up: .init(series: .networkOut, label: "Upload", color: SystemHues.upload, current: network.outPerSecond),
                    down: .init(series: .networkIn, label: "Download", color: SystemHues.download, current: network.inPerSecond),
                    interval: interval
                )
            } else {
                LoadingRows(count: 4)
            }
        } trailing: {
            if let network = snapshot.network {
                ProcessListGroup(title: "Interfaces") {
                    ForEach(network.interfaces, id: \.name) { interface in
                        DetailRow(
                            interface.name + (interface.name == network.primary ? " (primary)" : ""),
                            "\(Format.compactRate(interface.inPerSecond)) / \(Format.compactRate(interface.outPerSecond))",
                            note: interface.address,
                            tint: .primary
                        )
                        .transition(.opacity)
                    }
                }
                .frame(height: min(CGFloat(network.interfaces.count) * 28 + 18, size.height * 0.45))
                .animation(SystemMotion.value(reduceMotion), value: network.interfaces.map(\.name))
            }
            if snapshot.isShown(.appNetwork) {
                ProcessListGroup(title: "Apps, down / up") {
                    if let apps = snapshot.appNetwork {
                        if apps.isEmpty {
                            EmptyLine("No app is moving data")
                        } else {
                            ForEach(apps.prefix(20), id: \.pid) { app in
                                let display = app.display ?? ProcessDisplay(name: app.name, icon: .terminal)
                                DetailRow(display.name, "\(Format.compactRate(app.inPerSecond)) / \(Format.compactRate(app.outPerSecond))",
                                          icon: display.icon)
                                    .transition(.opacity)
                            }
                        }
                    } else {
                        LoadingRows(count: 4)
                    }
                }
                .animation(SystemMotion.value(reduceMotion), value: snapshot.appNetwork?.prefix(20).map(\.pid))
            }
        }
    }
}

private struct DiskDetail: View {
    let snapshot: StatsSnapshot
    let data: GraphData
    let interval: TimeInterval
    let size: CGSize

    var body: some View {
        Columns(size: size, share: 0.6) {
            if let disk = snapshot.disk {
                MirroredHistoryCard(
                    data: data,
                    up: .init(series: .diskRead, label: "Read", color: SystemHues.diskRead, current: disk.readPerSecond),
                    down: .init(series: .diskWrite, label: "Write", color: SystemHues.diskWrite, current: disk.writePerSecond),
                    interval: interval
                )
            } else {
                LoadingRows(count: 4)
            }
        } trailing: {
            if let disk = snapshot.disk {
                if let used = disk.usedFraction {
                    ValueRing(
                        value: RingValue(used), color: Palette.disk,
                        figure: String(Format.percent(used).dropLast()), unit: "%", label: "Used",
                        note: "Startup disk", diameter: min(110, size.height - 2 * 28 - 24)
                    )
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                }
                VStack(spacing: 0) {
                    if let free = disk.freeBytes { DetailRow("Available", Format.bytes(free), tint: Palette.disk) }
                    if let total = disk.totalBytes { DetailRow("Capacity", Format.bytes(total)) }
                }
            } else {
                LoadingRows(count: 3)
            }
        }
    }
}

private struct BatteryDetail: View {
    let snapshot: StatsSnapshot
    let data: GraphData
    let interval: TimeInterval
    let size: CGSize

    var body: some View {
        Columns(size: size) {
            if let battery = snapshot.battery {
                HStack(spacing: 16) {
                    ValueRing(
                        value: RingValue(Double(battery.percent), in: 0...100), color: SystemHues.battery(battery),
                        figure: "\(battery.percent)", unit: "%", label: "Charge",
                        note: SystemTiles.batteryState(battery), diameter: 88
                    )
                    if let health = snapshot.batteryDetails?.healthPercent {
                        ValueRing(
                            value: RingValue(Double(health), in: 0...100), color: Palette.battery,
                            figure: "\(health)", unit: "%", label: "Health", diameter: 88
                        )
                    }
                }
                .frame(maxWidth: .infinity)
                VStack(spacing: 0) {
                    DetailRow("Power source", battery.onAC ? "Power adapter" : "Battery")
                    if snapshot.isShown(.batteryDetails), let details = snapshot.batteryDetails {
                        DetailRow("Cycles", "\(details.cycleCount)")
                        if let watts = details.batteryWatts {
                            DetailRow(watts < 0 ? "Battery out" : "Battery in", String(format: "%.1f W", abs(watts)), tint: Palette.battery)
                        }
                        if let system = details.systemWatts, system > 0 {
                            DetailRow("Mac draws", String(format: "%.1f W", system), tint: Palette.battery)
                        }
                    }
                }
            } else {
                LoadingRows(count: 4)
            }
        } trailing: {
            ChargeHistoryCard(data: data, value: snapshot.battery.map { "\($0.percent)%" } ?? "-", interval: interval)
        }
    }
}

private struct SensorsDetail: View {
    let snapshot: StatsSnapshot
    let data: GraphData
    let interval: TimeInterval
    let size: CGSize

    var body: some View {
        Columns(size: size) {
            StackedHistoryCard(data: data, components: [
                (.temperature, "SoC, hottest die", Palette.temperature, snapshot.sensors?.soc.map(Format.celsius) ?? "-"),
            ], interval: interval, maxValue: RingValue.temperatureRange.upperBound)
            VStack(spacing: 0) {
                if let thermal = snapshot.thermal {
                    DetailRow("Thermal state", thermal.title, tint: SystemHues.thermal(thermal))
                }
                if let sensors = snapshot.sensors {
                    if let battery = sensors.battery { DetailRow("Battery", Format.celsius(battery), tint: Palette.temperature, celsius: battery) }
                    if let ssd = sensors.ssd { DetailRow("SSD", Format.celsius(ssd), tint: Palette.temperature, celsius: ssd) }
                    // Fans only exist in the UI when the SMC reports some: never on the Air.
                    ForEach(sensors.fans, id: \.index) { fan in
                        DetailRow("Fan \(fan.index + 1)", "\(Int(fan.rpm)) rpm", tint: Palette.temperature)
                    }
                }
            }
        } trailing: {
            ProcessListGroup(title: "All sensors") {
                if let sensors = snapshot.sensors {
                    ForEach(Array(sensors.readings.sorted { $0.name < $1.name }.enumerated()), id: \.offset) { _, reading in
                        DetailRow(reading.name, Format.celsius(reading.celsius), celsius: reading.celsius)
                    }
                } else {
                    LoadingRows(count: 4)
                }
            }
        }
    }
}

// MARK: - Building blocks

/// Two columns over the detail's body (DetailLayout): each a fixed width and the full height,
/// so cards and lists fill it instead of leaving the lower half empty.
private struct Columns<Leading: View, Trailing: View>: View {
    let size: CGSize
    var share: CGFloat = 0.5
    @ViewBuilder let leading: Leading
    @ViewBuilder let trailing: Trailing

    var body: some View {
        let layout = DetailLayout(size: CGSize(width: size.width, height: size.height + DetailLayout.headerHeight + DetailLayout.gap))
        let columns = layout.columns(leadingShare: share)
        HStack(alignment: .top, spacing: DetailLayout.columnGap) {
            VStack(alignment: .leading, spacing: 6) { leading }
                .frame(width: columns.leading.width, height: columns.leading.height, alignment: .topLeading)
            VStack(alignment: .leading, spacing: 6) { trailing }
                .frame(width: columns.trailing.width, height: columns.trailing.height, alignment: .topLeading)
        }
    }
}

/// List row (DESIGN.md): 28 pt, body text, value right-aligned and tabular, hover surface.
/// The value rolls to each new figure. A process row leads with its 16 pt icon.
struct DetailRow: View {
    let label: String
    let value: String
    var note: String?
    var tint: Color?
    /// A temperature row ends with a tiny ring on the fixed temperature scale.
    var celsius: Double?
    var icon: ProcessDisplay.Icon?
    @State private var hovered = false

    init(_ label: String, _ value: String, note: String? = nil, tint: Color? = nil, celsius: Double? = nil,
         icon: ProcessDisplay.Icon? = nil) {
        self.label = label
        self.value = value
        self.note = note
        self.tint = tint
        self.celsius = celsius
        self.icon = icon
    }

    var body: some View {
        HStack(spacing: 8) {
            if let icon {
                ProcessIconView(icon: icon)
            }
            Text(label)
                .font(SystemLook.body)
                .lineLimit(1)
                .truncationMode(.tail)
                .help(label)
            if let note {
                Text(note)
                    .font(SystemLook.micro)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            Text(value)
                .font(SystemLook.value)
                .foregroundStyle(tint.map(AnyShapeStyle.init) ?? AnyShapeStyle(.primary))
                .lineLimit(1)
                .modifier(AnimatedNumber(value: value))
            if let celsius {
                RingGauge(value: RingValue(celsius: celsius), color: Palette.temperature, diameter: 14)
            }
        }
        .padding(.horizontal, 8)
        .frame(height: 28)
        .background(hovered ? AnyShapeStyle(.fill.quaternary) : AnyShapeStyle(.clear), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .onHover { hovered = $0 }
        .accessibilityElement(children: .combine)
    }
}

private struct LoadingRows: View {
    let count: Int

    var body: some View {
        VStack(spacing: 0) {
            ForEach(0..<count, id: \.self) { _ in
                DetailRow("Placeholder", "00.0 MB")
            }
        }
        .modifier(DelayedPlaceholder(isLoading: true))
    }
}

private struct EmptyLine: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(SystemLook.secondary)
            .foregroundStyle(.secondary)
            .padding(8)
    }
}

/// A `caption` header over a list; the list scrolls inside the body only when it does not fit.
private struct ProcessListGroup<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(SystemLook.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8)
            ScrollingRows { content }
        }
    }
}

/// Top processes: rows keyed by pid, so a new ranking moves them instead of rewriting them.
private struct ProcessRows: View {
    let title: String
    let processes: [ProcessUsage]?
    let value: (ProcessUsage) -> String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ProcessListGroup(title: title) {
            if let processes {
                if processes.isEmpty {
                    EmptyLine("Nothing busy right now")
                } else {
                    ForEach(processes, id: \.pid) { process in
                        let display = process.display ?? ProcessDisplay(name: process.name, icon: .terminal)
                        DetailRow(display.name, value(process), icon: display.icon)
                            .transition(.opacity)
                    }
                }
            } else {
                LoadingRows(count: 5)
            }
        }
        .animation(SystemMotion.value(reduceMotion), value: processes?.map(\.pid))
    }
}

/// The graphs' range: the live two minutes or a stored range. Plain capsule buttons, as the
/// rest of the panel, since the panel never becomes key.
private struct RangeSwitch: View {
    @Binding var range: HistoryRange?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 2) {
            chip("2 min", nil)
            ForEach(HistoryRange.allCases, id: \.self) { chip($0.title, $0) }
        }
        .padding(2)
        .background(.fill.quinary, in: Capsule())
        .animation(SystemMotion.content(reduceMotion), value: range)
    }

    private func chip(_ title: String, _ value: HistoryRange?) -> some View {
        let selected = range == value
        return Button { range = value } label: {
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(selected ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
                .padding(.horizontal, 8)
                .frame(height: 22)
                .background(selected ? AnyShapeStyle(.fill.tertiary) : AnyShapeStyle(.clear), in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// One ring per core across the column, efficiency cores first, in two shades of the CPU hue.
private struct CoreRingRow: View {
    let cores: [CoreUsage]
    let width: CGFloat

    var body: some View {
        let rings = CoreRings.rings(cores)
        let spacing: CGFloat = 6
        let count = CGFloat(max(rings.count, 1))
        let diameter = min(34, max(14, (width - spacing * (count - 1)) / count))
        HStack(spacing: spacing) {
            ForEach(Array(rings.enumerated()), id: \.offset) { _, ring in
                RingGauge(value: ring.value, color: ring.color, diameter: diameter)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Load per core")
    }
}

/// Icon button (DESIGN.md): 28 pt circular hit area, hover surface, no focus.
struct IconButton: View {
    let symbol: String
    let label: String
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .semibold))
                .symbolRenderingMode(.hierarchical)
                .frame(width: 28, height: 28)
                .background(hovered ? AnyShapeStyle(.fill.quaternary) : AnyShapeStyle(.clear), in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .onHover { hovered = $0 }
        .accessibilityLabel(label)
    }
}

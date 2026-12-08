import Foundation

/// The groups of figures, one reader each.
enum MetricGroup: CaseIterable, Hashable, Sendable {
    case cpu, memory, network, disk, gpu, battery, batteryDetails, thermal, sensors, processes, appNetwork, power
}

/// A tile's detail open in the System tab. Some readers run only while their detail is shown.
enum SystemDetail: Hashable, Sendable, CaseIterable {
    case cpu, memory, gpu, network, disk, battery, sensors
}

enum MetricAvailability: Equatable, Sendable {
    /// Not read yet.
    case unknown
    case available
    /// The reader failed; its tile is hidden. The reason is for the log.
    case unavailable(String)
}

/// The graphs' series.
enum HistorySeries: String, CaseIterable, Hashable, Sendable {
    case cpu, cpuUser, cpuSystem, memory, gpu, networkIn, networkOut, diskRead, diskWrite
    /// Battery charge as a share; the hottest SoC die in degrees Celsius.
    case battery, temperature
    /// 1 while the battery charges, 0 otherwise; a stored bucket holds the share of charging samples.
    case charging

    /// The reader that feeds the series, for its cadence.
    var group: MetricGroup {
        switch self {
        case .cpu, .cpuUser, .cpuSystem: .cpu
        case .memory: .memory
        case .gpu: .gpu
        case .networkIn, .networkOut: .network
        case .diskRead, .diskWrite: .disk
        case .battery, .charging: .battery
        case .temperature: .sensors
        }
    }
}

/// Every reader the sampler owns.
struct SystemReaders: Sendable {
    var cpu: any MetricReader<CPURaw>
    var memory: any MetricReader<MemoryRaw>
    var network: any MetricReader<NetworkRaw>
    var disk: any MetricReader<DiskRaw>
    var battery: any MetricReader<BatteryRaw>
    var thermal: any MetricReader<ThermalLevel>
    var gpu: any MetricReader<GPUStats>
    var batteryDetails: any MetricReader<BatteryDetails>
    var sensors: any MetricReader<SensorStats>
    var processes: any MetricReader<[ProcessSample]>
    var appNetwork: any MetricReader<[AppNetworkCounters]>
    var power: any MetricReader<ComponentPower>
    /// Names and icons for the ranked process and per-app network rows (one row per process).
    var processDisplay: @Sendable (Int32, String) -> ProcessDisplay = { pid, name in
        ProcessLookup.display(pid: pid, name: name, scope: .process)
    }

    /// The readers that talk to this Mac.
    static func live() -> SystemReaders {
        SystemReaders(
            cpu: LiveCPUReader(),
            memory: LiveMemoryReader(),
            network: LiveNetworkReader(),
            disk: LiveDiskReader(),
            battery: LiveBatteryReader(),
            thermal: ClosureReader { ThermalLevel(ProcessInfo.processInfo.thermalState) },
            gpu: LiveGPUReader(),
            batteryDetails: LiveBatteryDetailsReader(),
            sensors: LiveSensorReader(),
            processes: LiveProcessReader(),
            appNetwork: LiveAppNetworkReader(),
            power: ComponentPowerReader()
        )
    }
}

/// Which readers run how often, by what is on screen.
/// Hidden runs the alert inputs and the graph inputs.
enum SamplingPlan {
    static let alertInputs: Set<MetricGroup> = [.cpu, .memory, .thermal, .battery]
    /// The other graphs' readers, fed while hidden and on Home so each live window is full
    /// when the System tab opens and its line spans the width. Counters and
    /// registry properties, every 10 s; no process is spawned. Measured hidden cost with these
    /// added, the sensors at 30 s: about 0.2 ms of CPU per second, against 0.01 for the alert
    /// inputs alone.
    static let graphInputs: Set<MetricGroup> = [.network, .disk, .gpu]
    /// The temperature sensors cost about ten times the disk or GPU read (about 2 ms a read), and
    /// the value moves slowly: every 30 s outside the full tab.
    static let backgroundSensorInterval: TimeInterval = 30

    /// Seconds between readings, nil when the group does not run.
    static func interval(for group: MetricGroup, visibility: ModuleVisibility, detail: SystemDetail?) -> TimeInterval? {
        switch visibility {
        case .hidden:
            if group == .sensors { return backgroundSensorInterval }
            return alertInputs.contains(group) || graphInputs.contains(group) ? 10 : nil
        case .glance:
            switch group {
            case .cpu, .memory: return 2
            case .thermal, .battery: return 10
            case .sensors: return backgroundSensorInterval
            case _ where graphInputs.contains(group): return 10
            default: return nil
            }
        case .full:
            switch group {
            case .cpu, .memory, .network, .disk, .gpu: return 1
            case .sensors, .battery, .batteryDetails, .thermal, .power: return 5
            case .processes: return detail == .cpu || detail == .memory ? 5 : nil
            // nettop costs about 30 ms of CPU per run: every 10 s keeps the tab under 1%.
            case .appNetwork: return detail == .network ? 10 : nil
            }
        }
    }

    /// How often the sampler wakes: the fastest interval of the visibility.
    static func tick(for visibility: ModuleVisibility) -> TimeInterval {
        switch visibility {
        case .hidden: 10
        case .glance: 2
        case .full: 1
        }
    }

    /// Timer leeway, as a share of the tick (`Task.sleep` tolerance).
    static let tolerance = 0.1

    /// How early a reading still counts as due: a tenth of its interval, but never half a tick
    /// or more, so a 10 s reader on 1 s ticks runs every 10 s, not every 9.
    static func earliness(interval: TimeInterval, visibility: ModuleVisibility) -> TimeInterval {
        min(interval * 0.1, tick(for: visibility) * 0.5)
    }
}

/// A fixed-length history, oldest first.
struct RingBuffer: Equatable, Sendable {
    let capacity: Int
    private var storage: [Double] = []
    private var start = 0
    /// Every point ever appended: a graph slides when this grows, even if the values repeat.
    private(set) var appended = 0

    init(capacity: Int) { self.capacity = max(1, capacity) }

    /// A buffer that starts with `seed`'s newest values, oldest first.
    init(capacity: Int, seed: [Double]) {
        self.init(capacity: capacity)
        for value in seed.suffix(self.capacity) { append(value) }
    }

    mutating func append(_ value: Double) {
        appended += 1
        if storage.count < capacity {
            storage.append(value)
        } else {
            storage[start] = value
            start = (start + 1) % capacity
        }
    }

    var values: [Double] { Array(storage[start...] + storage[..<start]) }
    var last: Double? { storage.isEmpty ? nil : storage[(start + storage.count - 1) % storage.count] }
}

/// Everything the sampler knows, published whole after each tick.
struct StatsSnapshot: Equatable, Sendable {
    var time: TimeInterval = 0
    var cpu: CPUStats?
    var memory: MemoryStats?
    var network: NetworkStats?
    var disk: DiskStats?
    var gpu: GPUStats?
    var battery: BatteryRaw?
    var batteryDetails: BatteryDetails?
    var thermal: ThermalLevel?
    var sensors: SensorStats?
    var processes: ProcessList?
    var appNetwork: [AppNetworkUsage]?
    var power: ComponentPower?
    var availability: [MetricGroup: MetricAvailability] = [:]
    var history: [HistorySeries: [Double]] = [:]
    /// Points appended per series so far.
    var historyCounts: [HistorySeries: Int] = [:]

    /// A group's tile shows unless its reader failed.
    func isShown(_ group: MetricGroup) -> Bool {
        if case .unavailable = availability[group] { return false }
        return true
    }
}

/// Owns the readers, runs the due ones on each tick, turns counters into shares and rates and
/// keeps the graphs' history. Off the main actor; the module publishes its snapshots.
actor StatsSampler {
    private let readers: SystemReaders
    private let historyLength: Int
    private var visibility: ModuleVisibility = .hidden
    private var detail: SystemDetail?
    private var lastRun: [MetricGroup: TimeInterval] = [:]
    private var failures: [MetricGroup: Int] = [:]
    private var snapshot = StatsSnapshot()
    private var history: [HistorySeries: RingBuffer] = [:]

    /// The stored ranges, fed on the wall clock (the shell clock restarts with the Mac).
    private var archive = HistoryArchive()
    private let store: HistoryStore?
    private let wallClock: @Sendable () -> TimeInterval
    private var lastSave: TimeInterval?
    private var unsaved = false
    /// The file has been read: before that a write would replace it with this run alone.
    private var restored = false
    /// Seconds between writes. A normal quit writes at once (`persistNow`); a crash or a kill
    /// loses at most this much of the stored ranges (it was 300 s with no write on quit).
    static let saveInterval: TimeInterval = 60

    // Previous readings, for deltas.
    private var lastCPU: CPURaw?
    private var lastNetwork: (raw: NetworkRaw, time: TimeInterval)?
    private var lastDisk: (raw: DiskRaw, time: TimeInterval)?
    private var lastProcesses: (samples: [ProcessSample], time: TimeInterval)?
    private var lastAppNetwork: (counters: [AppNetworkCounters], time: TimeInterval)?

    /// CPU time the ticks have used on their own thread, for the budget check (under 1%).
    /// Child processes (nettop) are not included.
    private(set) var cpuNanoseconds: UInt64 = 0

    init(
        readers: SystemReaders,
        historyLength: Int = 120,
        store: HistoryStore? = nil,
        wallClock: @escaping @Sendable () -> TimeInterval = { Date().timeIntervalSince1970 }
    ) {
        self.readers = readers
        self.historyLength = historyLength
        self.store = store
        self.wallClock = wallClock
    }

    // MARK: Stored history

    /// Loads the stored ranges and folds in anything sampled meanwhile. `visibility` is what
    /// the first samples will be taken for: the seed uses its cadence.
    func restoreHistory(visibility: ModuleVisibility = .hidden) async {
        guard let store else { return }
        let now = wallClock()
        let loaded = await store.load(now: now)
        seedLiveWindows(from: loaded, now: now, visibility: visibility)
        archive = loaded.merging(archive)
        lastSave = now
        restored = true
    }

    /// Starts each live window from the stored last hour, ahead of anything sampled since
    /// launch, so the Home and overview graphs span their width at once. The seed is laid out
    /// on the live cadence of each series (the stored 10 s buckets went in one per slot,
    /// so the graph's left part ran at another time scale) and joins the live line with no
    /// gap for the time the app was closed (`HistoryArchive.liveSeed`). Only a series
    /// with nothing stored in the last hour starts empty.
    private func seedLiveWindows(from stored: HistoryArchive, now: TimeInterval, visibility: ModuleVisibility) {
        let tick = SamplingPlan.tick(for: visibility)
        for series in HistorySeries.allCases {
            let spacing = max(SamplingPlan.interval(for: series.group, visibility: visibility, detail: nil) ?? tick, tick)
            let past = stored.liveSeed(series, now: now, spacing: spacing, slots: historyLength - 1)
            guard !past.isEmpty else { continue }
            let sampled = history[series]?.values ?? []
            history[series] = RingBuffer(capacity: historyLength, seed: past + sampled)
        }
        snapshot.history = history.mapValues(\.values)
        snapshot.historyCounts = history.mapValues(\.appended)
    }

    /// Writes the stored ranges once per `saveInterval`, on the store's actor.
    func persistIfDue() async {
        guard let store, unsaved else { return }
        let now = wallClock()
        guard let lastSave else {
            // The first write waits a full interval after the first sample.
            self.lastSave = now
            return
        }
        guard now - lastSave >= Self.saveInterval else { return }
        self.lastSave = now
        unsaved = false
        archive.prune(now: now)
        await store.save(archive)
    }

    /// Writes the stored ranges now, whatever the batch interval: on quit.
    func persistNow() async {
        guard let store, restored else { return }
        let now = wallClock()
        lastSave = now
        unsaved = false
        archive.prune(now: now)
        await store.save(archive)
    }

    /// Columns of every series for a stored range, ending now.
    func columns(_ range: HistoryRange) -> [HistorySeries: [Double?]] {
        let now = wallClock()
        var columns: [HistorySeries: [Double?]] = [:]
        for series in HistorySeries.allCases where !archive.buckets(series, range).isEmpty {
            columns[series] = archive.columns(series, range, now: now)
        }
        return columns
    }

    func show(_ visibility: ModuleVisibility, detail: SystemDetail?) {
        self.visibility = visibility
        self.detail = detail
    }

    /// Runs every group that is due at `now` and returns the updated snapshot.
    func tick(at now: TimeInterval) -> StatsSnapshot {
        let started = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        defer { cpuNanoseconds &+= clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) &- started }
        snapshot.time = now
        for group in MetricGroup.allCases {
            guard let interval = SamplingPlan.interval(for: group, visibility: visibility, detail: detail) else { continue }
            if let last = lastRun[group], now - last < interval - SamplingPlan.earliness(interval: interval, visibility: visibility) { continue }
            lastRun[group] = now
            do {
                let complete = try run(group, at: now, interval: interval)
                if !complete {
                    // A baseline only: read again on the next tick instead of a full interval later.
                    lastRun[group] = now - interval + SamplingPlan.tick(for: visibility)
                }
                failures[group] = 0
                snapshot.availability[group] = .available
            } catch {
                let count = failures[group, default: 0] + 1
                failures[group] = count
                // One failure after success may be a hiccup; three in a row, or a first read
                // that fails, hides the tile.
                if count >= 3 || snapshot.availability[group] != .available {
                    snapshot.availability[group] = .unavailable(String(describing: error))
                }
            }
        }
        snapshot.history = history.mapValues(\.values)
        snapshot.historyCounts = history.mapValues(\.appended)
        return snapshot
    }

    /// Reads one group into the snapshot. Returns false when the reading was only a baseline
    /// for a delta that needs a second one soon.
    private func run(_ group: MetricGroup, at now: TimeInterval, interval: TimeInterval) throws -> Bool {
        switch group {
        case .cpu:
            let raw = try readers.cpu.read()
            if let lastCPU, let stats = CPUStats.between(lastCPU, raw) {
                snapshot.cpu = stats
                record(.cpu, stats.total)
                record(.cpuUser, stats.user)
                record(.cpuSystem, stats.system)
            }
            lastCPU = raw
        case .memory:
            let stats = MemoryStats(try readers.memory.read())
            snapshot.memory = stats
            record(.memory, stats.usedFraction)
        case .network:
            let raw = try readers.network.read()
            if let lastNetwork {
                let stats = NetworkStats(
                    interfaces: NetworkMath.rates(previous: lastNetwork.raw.interfaces, current: raw.interfaces, seconds: now - lastNetwork.time),
                    primary: raw.primary
                )
                snapshot.network = stats
                record(.networkIn, stats.inPerSecond)
                record(.networkOut, stats.outPerSecond)
            }
            lastNetwork = (raw, now)
        case .disk:
            let raw = try readers.disk.read()
            if let lastDisk {
                let stats = DiskStats(previous: lastDisk.raw, current: raw, seconds: now - lastDisk.time)
                snapshot.disk = stats
                record(.diskRead, stats.readPerSecond)
                record(.diskWrite, stats.writePerSecond)
            }
            lastDisk = (raw, now)
        case .gpu:
            let stats = try readers.gpu.read()
            snapshot.gpu = stats
            record(.gpu, stats.utilization)
        case .battery:
            let battery = try readers.battery.read()
            snapshot.battery = battery
            record(.battery, Double(battery.percent) / 100)
            // On the adapter, not only charging: macOS charges seconds after plugging in, or holds
            // the charge, and the history showed nothing.
            record(.charging, battery.isPowered ? 1 : 0)
        case .batteryDetails:
            snapshot.batteryDetails = try readers.batteryDetails.read()
        case .thermal:
            snapshot.thermal = try readers.thermal.read()
        case .sensors:
            let sensors = try readers.sensors.read()
            snapshot.sensors = sensors
            if let soc = sensors.soc, Self.isPlausibleCelsius(soc) { record(.temperature, soc) }
        case .power:
            snapshot.power = try readers.power.read()
        case .processes:
            let samples = try readers.processes.read()
            defer { lastProcesses = (samples, now) }
            guard let previous = lastProcesses, now - previous.time <= interval * 2 else {
                snapshot.processes = nil
                return false
            }
            snapshot.processes = ProcessRanking.rank(previous: previous.samples, current: samples, seconds: now - previous.time)
                .identified(by: readers.processDisplay)
        case .appNetwork:
            let counters = try readers.appNetwork.read()
            defer { lastAppNetwork = (counters, now) }
            guard let previous = lastAppNetwork, now - previous.time <= interval * 2 else {
                snapshot.appNetwork = nil
                return false
            }
            snapshot.appNetwork = AppNetworkMath.rates(previous: previous.counters, current: counters, seconds: now - previous.time)
                .map { app in
                    var app = app
                    app.display = readers.processDisplay(app.pid, app.name)
                    return app
                }
        }
        return true
    }

    /// A chip temperature worth keeping: the HID sensors can answer NaN or junk.
    nonisolated static func isPlausibleCelsius(_ value: Double) -> Bool {
        value.isFinite && (0...150).contains(value)
    }

    private func record(_ series: HistorySeries, _ value: Double) {
        guard value.isFinite else { return }
        history[series, default: RingBuffer(capacity: historyLength)].append(value)
        archive.add(series, value, at: wallClock())
        unsaved = true
    }
}

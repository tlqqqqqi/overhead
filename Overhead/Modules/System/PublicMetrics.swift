import Foundation

// Value types and the delta maths for the public metrics (CPU, memory, network, disk). Readers
// return raw counters; these turn two readings into shares and rates. Pure, so tests cover them.

// MARK: - Counters

enum CounterWidth: Sendable {
    case bits32, bits64
}

enum CounterMath {
    /// What a cumulative counter moved between two readings. A 32-bit counter that was in its
    /// top half and is now in its bottom half wrapped; any other step back is a reset and gives
    /// nothing, so a reset never shows as a spike.
    static func delta(from old: UInt64, to new: UInt64, width: CounterWidth = .bits64) -> UInt64? {
        if new >= old { return new - old }
        guard width == .bits32 else { return nil }
        let top = UInt64(UInt32.max)
        let half = top / 2
        guard old > half, new <= half else { return nil }
        return (top - old) + new + 1
    }

    /// Units per second between two readings; nil without elapsed time or after a reset.
    static func rate(from old: UInt64, to new: UInt64, seconds: Double, width: CounterWidth = .bits64) -> Double? {
        guard seconds > 0, let moved = delta(from: old, to: new, width: width) else { return nil }
        return Double(moved) / seconds
    }
}

// MARK: - CPU

/// One core's cumulative tick counters (`host_processor_info`, `PROCESSOR_CPU_LOAD_INFO`).
struct CoreTicks: Equatable, Sendable {
    var user: UInt32
    var system: UInt32
    var idle: UInt32
    var nice: UInt32
}

/// The share of time a core was busy, 0...1. Nice time counts as user.
struct CoreLoad: Equatable, Sendable {
    var user: Double
    var system: Double
    var total: Double { user + system }
}

enum CPUMath {
    /// The busy share between two readings. Tick counters are 32-bit and wrap; wrapping
    /// subtraction gives the right step either way.
    static func load(from old: CoreTicks, to new: CoreTicks) -> CoreLoad {
        let user = Double(new.user &- old.user) + Double(new.nice &- old.nice)
        let system = Double(new.system &- old.system)
        let idle = Double(new.idle &- old.idle)
        let all = user + system + idle
        guard all > 0 else { return CoreLoad(user: 0, system: 0) }
        return CoreLoad(user: user / all, system: system / all)
    }
}

enum CoreKind: Equatable, Sendable {
    case performance, efficiency, unknown
}

enum CoreLayout {
    /// Core kinds by logical CPU id, from the device tree's `cluster-type` ("P" or "E") per
    /// `cpu*` node. On an M3 the efficiency cores come first (0-3), but
    /// the order is read, not assumed.
    static func kinds(clusterTypes: [Int: String], count: Int) -> [CoreKind] {
        (0..<count).map { index in
            switch clusterTypes[index] {
            case "P": .performance
            case "E": .efficiency
            default: .unknown
            }
        }
    }
}

struct CoreUsage: Equatable, Sendable {
    var kind: CoreKind
    var load: CoreLoad
}

/// What `CPUReader` returns: tick counters per core plus slow-moving system figures.
struct CPURaw: Equatable, Sendable {
    var cores: [CoreTicks]
    var kinds: [CoreKind]
    /// 1, 5 and 15 minute load averages.
    var loadAverage: [Double]
    var uptime: TimeInterval
}

struct CPUStats: Equatable, Sendable {
    var cores: [CoreUsage]
    var loadAverage: [Double]
    var uptime: TimeInterval

    /// Average busy share over all cores, 0...1.
    var total: Double { Self.average(cores) ?? 0 }
    var user: Double { cores.isEmpty ? 0 : cores.map(\.load.user).reduce(0, +) / Double(cores.count) }
    var system: Double { cores.isEmpty ? 0 : cores.map(\.load.system).reduce(0, +) / Double(cores.count) }
    var performance: Double? { Self.average(cores.filter { $0.kind == .performance }) }
    var efficiency: Double? { Self.average(cores.filter { $0.kind == .efficiency }) }

    private static func average(_ cores: [CoreUsage]) -> Double? {
        guard !cores.isEmpty else { return nil }
        return cores.map(\.load.total).reduce(0, +) / Double(cores.count)
    }

    /// Pairs two readings core by core; nil if the core count changed.
    static func between(_ old: CPURaw, _ new: CPURaw) -> CPUStats? {
        guard old.cores.count == new.cores.count else { return nil }
        let cores = zip(old.cores, new.cores).enumerated().map { index, pair in
            CoreUsage(
                kind: index < new.kinds.count ? new.kinds[index] : .unknown,
                load: CPUMath.load(from: pair.0, to: pair.1)
            )
        }
        return CPUStats(cores: cores, loadAverage: new.loadAverage, uptime: new.uptime)
    }
}

// MARK: - Memory

enum MemoryPressure: Int, Comparable, Sendable {
    case normal, warning, critical

    /// `kern.memorystatus_vm_pressure_level`: 1 normal, 2 warning, 4 critical.
    init(kernelLevel: Int) {
        switch kernelLevel {
        case 4...: self = .critical
        case 2...: self = .warning
        default: self = .normal
        }
    }

    static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
}

/// What `MemoryReader` returns: page counts from `host_statistics64(HOST_VM_INFO64)` plus the
/// kernel pressure level and swap.
struct MemoryRaw: Equatable, Sendable {
    var totalBytes: UInt64
    var pageSize: UInt64
    var free: UInt64
    var active: UInt64
    var inactive: UInt64
    var speculative: UInt64
    var wired: UInt64
    var compressed: UInt64
    var `internal`: UInt64
    var purgeable: UInt64
    var external: UInt64
    var pressureLevel: Int
    var swapUsedBytes: UInt64
    var swapTotalBytes: UInt64
}

/// Memory in Activity Monitor's categories, in bytes.
struct MemoryStats: Equatable, Sendable {
    var total: UInt64
    var app: UInt64
    var wired: UInt64
    var compressed: UInt64
    var cached: UInt64
    var used: UInt64
    var free: UInt64
    var pressure: MemoryPressure
    var swapUsedBytes: UInt64
    var swapTotalBytes: UInt64

    var usedFraction: Double { total == 0 ? 0 : Double(used) / Double(total) }

    init(_ raw: MemoryRaw) {
        let page = raw.pageSize
        total = raw.totalBytes
        app = raw.internal > raw.purgeable ? (raw.internal - raw.purgeable) * page : 0
        wired = raw.wired * page
        compressed = raw.compressed * page
        cached = (raw.external + raw.purgeable) * page
        used = app + wired + compressed
        free = total > used + cached ? total - used - cached : 0
        pressure = MemoryPressure(kernelLevel: raw.pressureLevel)
        swapUsedBytes = raw.swapUsedBytes
        swapTotalBytes = raw.swapTotalBytes
    }
}

// MARK: - Network

/// Cumulative byte counters of one interface. From `NET_RT_IFLIST2` they are 64-bit fields that
/// macOS rounds to 1 KB and wraps at 4 GB for apps.
struct InterfaceCounters: Codable, Equatable, Sendable {
    var name: String
    var bytesIn: UInt64
    var bytesOut: UInt64
    var address: String? = nil
}

struct NetworkRaw: Equatable, Sendable {
    var interfaces: [InterfaceCounters]
    /// The interface the default route uses (`State:/Network/Global/IPv4`).
    var primary: String?
}

struct InterfaceRate: Equatable, Sendable {
    var name: String
    var inPerSecond: Double
    var outPerSecond: Double
    var address: String? = nil
}

enum NetworkMath {
    /// Bytes per second per interface, in the current reading's order. A new interface or a
    /// reset counter reads as no traffic until the next reading.
    static func rates(previous: [InterfaceCounters], current: [InterfaceCounters], seconds: Double) -> [InterfaceRate] {
        let old = Dictionary(previous.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        return current.map { now in
            let before = old[now.name]
            return InterfaceRate(
                name: now.name,
                inPerSecond: before.flatMap { CounterMath.rate(from: $0.bytesIn, to: now.bytesIn, seconds: seconds) } ?? 0,
                outPerSecond: before.flatMap { CounterMath.rate(from: $0.bytesOut, to: now.bytesOut, seconds: seconds) } ?? 0,
                address: now.address
            )
        }
    }
}

struct NetworkStats: Equatable, Sendable {
    var interfaces: [InterfaceRate]
    var primary: String?

    /// The primary interface's traffic; the sum of all when there is no primary.
    var inPerSecond: Double { counted.map(\.inPerSecond).reduce(0, +) }
    var outPerSecond: Double { counted.map(\.outPerSecond).reduce(0, +) }

    private var counted: [InterfaceRate] {
        if let primary, let match = interfaces.first(where: { $0.name == primary }) { return [match] }
        return interfaces
    }
}

// MARK: - Disk

/// What `DiskReader` returns: byte counters summed over every `IOBlockStorageDriver` and the
/// boot volume's capacity.
struct DiskRaw: Equatable, Sendable {
    var bytesRead: UInt64
    var bytesWritten: UInt64
    var freeBytes: UInt64?
    var totalBytes: UInt64?
}

struct DiskStats: Equatable, Sendable {
    var readPerSecond: Double
    var writePerSecond: Double
    var freeBytes: UInt64?
    var totalBytes: UInt64?

    var usedFraction: Double? {
        guard let freeBytes, let totalBytes, totalBytes > 0 else { return nil }
        return Double(totalBytes - min(freeBytes, totalBytes)) / Double(totalBytes)
    }

    init(readPerSecond: Double, writePerSecond: Double, freeBytes: UInt64?, totalBytes: UInt64?) {
        self.readPerSecond = readPerSecond
        self.writePerSecond = writePerSecond
        self.freeBytes = freeBytes
        self.totalBytes = totalBytes
    }

    init(previous: DiskRaw, current: DiskRaw, seconds: Double) {
        self.init(
            readPerSecond: CounterMath.rate(from: previous.bytesRead, to: current.bytesRead, seconds: seconds) ?? 0,
            writePerSecond: CounterMath.rate(from: previous.bytesWritten, to: current.bytesWritten, seconds: seconds) ?? 0,
            freeBytes: current.freeBytes,
            totalBytes: current.totalBytes
        )
    }
}

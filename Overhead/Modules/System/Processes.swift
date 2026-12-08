import Darwin
import Foundation

// Top processes by CPU and memory from libproc (public, libproc.h). Swept only while the CPU or
// memory detail is shown: about 2 ms of CPU per sweep on a MacBook Air.

struct ProcessSample: Equatable, Sendable {
    var pid: Int32
    var name: String
    /// User plus system CPU time since the process started.
    var cpuNanoseconds: UInt64
    /// Physical footprint, the figure Activity Monitor calls Memory.
    var memoryBytes: UInt64
}

struct ProcessUsage: Equatable, Sendable {
    var pid: Int32
    var name: String
    /// Share of one core: 1.5 is 150%, as Activity Monitor shows it.
    var cpu: Double
    var memoryBytes: UInt64
    /// Name and icon as the list shows them; the sampler fills it in for the ranked rows.
    var display: ProcessDisplay?
}

struct ProcessList: Equatable, Sendable {
    var byCPU: [ProcessUsage]
    var byMemory: [ProcessUsage]

    /// The rows with their display identity, each pid resolved once.
    func identified(by resolve: (Int32, String) -> ProcessDisplay) -> ProcessList {
        var known: [Int32: ProcessDisplay] = [:]
        func fill(_ rows: [ProcessUsage]) -> [ProcessUsage] {
            rows.map { row in
                var row = row
                let display = known[row.pid] ?? resolve(row.pid, row.name)
                known[row.pid] = display
                row.display = display
                return row
            }
        }
        return ProcessList(byCPU: fill(byCPU), byMemory: fill(byMemory))
    }
}

enum ProcessRanking {
    /// Ranks two sweeps. A process seen for the first time, or whose CPU time went back (a
    /// reused pid), shows no CPU until its next sweep; idle processes leave the CPU list.
    static func rank(previous: [ProcessSample], current: [ProcessSample], seconds: Double, limit: Int = 5) -> ProcessList {
        let old = Dictionary(previous.map { ($0.pid, $0) }, uniquingKeysWith: { first, _ in first })
        let usage = current.map { now -> ProcessUsage in
            var cpu = 0.0
            if seconds > 0, let before = old[now.pid], now.cpuNanoseconds >= before.cpuNanoseconds {
                cpu = Double(now.cpuNanoseconds - before.cpuNanoseconds) / 1e9 / seconds
            }
            return ProcessUsage(pid: now.pid, name: now.name, cpu: cpu, memoryBytes: now.memoryBytes)
        }
        return ProcessList(
            byCPU: Array(usage.filter { $0.cpu > 0 }.sorted { $0.cpu > $1.cpu }.prefix(limit)),
            byMemory: Array(usage.sorted { $0.memoryBytes > $1.memoryBytes }.prefix(limit))
        )
    }
}

enum MachTime {
    static func nanoseconds(_ units: UInt64, numer: UInt32, denom: UInt32) -> UInt64 {
        guard denom > 0 else { return units }
        return units.multipliedFullWidth(by: UInt64(numer)).low / UInt64(denom)
    }
}

struct LiveProcessReader: MetricReader {
    private let timebase: mach_timebase_info_data_t = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return info
    }()

    func read() throws -> [ProcessSample] {
        let estimate = proc_listallpids(nil, 0)
        guard estimate > 0 else { throw ReaderUnavailable("proc_listallpids failed") }
        var pids = [pid_t](repeating: 0, count: Int(estimate) + 64)
        let count = pids.withUnsafeMutableBytes { proc_listallpids($0.baseAddress, Int32($0.count)) }
        guard count > 0 else { throw ReaderUnavailable("proc_listallpids failed") }
        var samples: [ProcessSample] = []
        samples.reserveCapacity(Int(count))
        for pid in pids.prefix(Int(count)) where pid > 0 {
            var info = rusage_info_v4()
            let result = withUnsafeMutablePointer(to: &info) { pointer in
                pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                    proc_pid_rusage(pid, RUSAGE_INFO_V4, $0)
                }
            }
            // Other users' processes fail with EPERM: they are left out.
            guard result == 0, let name = ProcessLookup.name(of: pid) else { continue }
            let units = info.ri_user_time &+ info.ri_system_time
            samples.append(ProcessSample(
                pid: pid,
                name: name,
                cpuNanoseconds: MachTime.nanoseconds(units, numer: timebase.numer, denom: timebase.denom),
                memoryBytes: info.ri_phys_footprint
            ))
        }
        return samples
    }
}

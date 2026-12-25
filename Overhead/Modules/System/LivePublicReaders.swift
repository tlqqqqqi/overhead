import Darwin
import Foundation
import IOKit
import IOKit.ps
import SystemConfiguration

// Live readers for the public metrics. Declarations checked against the macOS 27.2 SDK headers:
// mach/host_info.h, mach/processor_info.h, mach/vm_statistics.h, net/if.h (if_msghdr2,
// if_data64), sys/sysctl.h, IOKit/ps/IOPowerSources.h and IOPSKeys.h,
// IOKit/storage/IOBlockStorageDriver.h, SystemConfiguration/SCDynamicStore.h. Each runs on the
// sampler's actor only, one call at a time.

enum Sysctl {
    static func int(_ name: String) -> Int? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0 else { return nil }
        switch size {
        case 4:
            var value: Int32 = 0
            guard sysctlbyname(name, &value, &size, nil, 0) == 0 else { return nil }
            return Int(value)
        case 8:
            var value: Int64 = 0
            guard sysctlbyname(name, &value, &size, nil, 0) == 0 else { return nil }
            return Int(value)
        default:
            return nil
        }
    }

    static func value<T>(_ name: String, as type: T.Type, initial: T) -> T? {
        var value = initial
        var size = MemoryLayout<T>.size
        guard sysctlbyname(name, &value, &size, nil, 0) == 0, size == MemoryLayout<T>.size else { return nil }
        return value
    }
}

// MARK: - CPU

struct LiveCPUReader: MetricReader {
    private let host = mach_host_self()
    private let kinds: [CoreKind]

    init() {
        let count = Sysctl.int("hw.logicalcpu") ?? 0
        kinds = CoreLayout.kinds(clusterTypes: Self.clusterTypes(), count: count)
    }

    func read() throws -> CPURaw {
        var cpuCount: natural_t = 0
        var info: processor_info_array_t?
        var infoCount: mach_msg_type_number_t = 0
        let result = host_processor_info(host, PROCESSOR_CPU_LOAD_INFO, &cpuCount, &info, &infoCount)
        guard result == KERN_SUCCESS, let info else {
            throw ReaderUnavailable("host_processor_info failed (\(result))")
        }
        defer {
            vm_deallocate(
                mach_task_self_,
                vm_address_t(UInt(bitPattern: info)),
                vm_size_t(Int(infoCount) * MemoryLayout<integer_t>.stride)
            )
        }
        let stride = Int(CPU_STATE_MAX)
        let cores = (0..<Int(cpuCount)).map { index in
            let base = index * stride
            return CoreTicks(
                user: UInt32(bitPattern: info[base + Int(CPU_STATE_USER)]),
                system: UInt32(bitPattern: info[base + Int(CPU_STATE_SYSTEM)]),
                idle: UInt32(bitPattern: info[base + Int(CPU_STATE_IDLE)]),
                nice: UInt32(bitPattern: info[base + Int(CPU_STATE_NICE)])
            )
        }
        var load = [Double](repeating: 0, count: 3)
        if getloadavg(&load, 3) != 3 { load = [] }
        return CPURaw(cores: cores, kinds: kinds, loadAverage: load, uptime: Self.uptime())
    }

    /// Wall time since boot, sleep included (`kern.boottime`).
    private static func uptime() -> TimeInterval {
        guard let boot = Sysctl.value("kern.boottime", as: timeval.self, initial: timeval()) else { return 0 }
        let booted = Double(boot.tv_sec) + Double(boot.tv_usec) / 1_000_000
        return Date().timeIntervalSince1970 - booted
    }

    /// `cluster-type` ("P"/"E") by `logical-cpu-id` from the device tree's `cpus` node.
    static func clusterTypes() -> [Int: String] {
        let cpus = IORegistryEntryFromPath(kIOMainPortDefault, "IODeviceTree:/cpus")
        guard cpus != IO_OBJECT_NULL else { return [:] }
        defer { IOObjectRelease(cpus) }
        var iterator: io_iterator_t = 0
        guard IORegistryEntryGetChildIterator(cpus, kIODeviceTreePlane, &iterator) == KERN_SUCCESS else { return [:] }
        defer { IOObjectRelease(iterator) }
        var types: [Int: String] = [:]
        while case let child = IOIteratorNext(iterator), child != IO_OBJECT_NULL {
            defer { IOObjectRelease(child) }
            let id = IORegistryEntryCreateCFProperty(child, "logical-cpu-id" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? Int
            let type = IORegistryEntryCreateCFProperty(child, "cluster-type" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? Data
            if let id, let type, let letter = type.first.map({ String(UnicodeScalar($0)) }) {
                types[id] = letter
            }
        }
        return types
    }
}

// MARK: - Memory

struct LiveMemoryReader: MetricReader {
    private let host = mach_host_self()

    func read() throws -> MemoryRaw {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(host, HOST_VM_INFO64, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { throw ReaderUnavailable("host_statistics64 failed (\(result))") }
        var pageSize: vm_size_t = 0
        guard host_page_size(host, &pageSize) == KERN_SUCCESS,
              let total = Sysctl.int("hw.memsize")
        else { throw ReaderUnavailable("page size or memory size unreadable") }
        let swap = Sysctl.value("vm.swapusage", as: xsw_usage.self, initial: xsw_usage())
        return MemoryRaw(
            totalBytes: UInt64(total),
            pageSize: UInt64(pageSize),
            free: UInt64(stats.free_count),
            active: UInt64(stats.active_count),
            inactive: UInt64(stats.inactive_count),
            speculative: UInt64(stats.speculative_count),
            wired: UInt64(stats.wire_count),
            compressed: UInt64(stats.compressor_page_count),
            internal: UInt64(stats.internal_page_count),
            purgeable: UInt64(stats.purgeable_count),
            external: UInt64(stats.external_page_count),
            pressureLevel: Sysctl.int("kern.memorystatus_vm_pressure_level") ?? 1,
            swapUsedBytes: swap.map { UInt64($0.xsu_used) } ?? 0,
            swapTotalBytes: swap.map { UInt64($0.xsu_total) } ?? 0
        )
    }
}

// MARK: - Network

final class LiveNetworkReader: MetricReader, @unchecked Sendable {
    // Used from the sampler's actor only.
    private let store = SCDynamicStoreCreate(nil, "Overhead.system" as CFString, nil, nil)

    // Addresses and the primary interface change rarely and cost most of a read: every 10 s.
    private var routing: (addresses: [String: String], primary: String?, at: Date)?

    func read() throws -> NetworkRaw {
        if routing == nil || Date().timeIntervalSince(routing!.at) >= 10 {
            routing = (Self.ipv4Addresses(), primaryInterface(), Date())
        }
        let addresses = routing?.addresses ?? [:]
        var interfaces = try Self.counters()
        for index in interfaces.indices {
            interfaces[index].address = addresses[interfaces[index].name]
        }
        return NetworkRaw(interfaces: interfaces, primary: routing?.primary)
    }

    private func primaryInterface() -> String? {
        guard let store,
              let value = SCDynamicStoreCopyValue(store, "State:/Network/Global/IPv4" as CFString) as? [String: Any]
        else { return nil }
        return value[kSCDynamicStorePropNetPrimaryInterface as String] as? String
    }

    /// Counters of every interface that is up, not loopback, and has moved bytes; good for speeds,
    /// not for totals (`InterfaceCounters`).
    static func counters() throws -> [InterfaceCounters] {
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0]
        var size = 0
        guard sysctl(&mib, UInt32(mib.count), nil, &size, nil, 0) == 0 else {
            throw ReaderUnavailable("NET_RT_IFLIST2 size failed")
        }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, UInt32(mib.count), &buffer, &size, nil, 0) == 0 else {
            throw ReaderUnavailable("NET_RT_IFLIST2 failed")
        }
        var result: [InterfaceCounters] = []
        buffer.withUnsafeBytes { raw in
            var offset = 0
            while offset + MemoryLayout<if_msghdr>.size <= size {
                let header = raw.loadUnaligned(fromByteOffset: offset, as: if_msghdr.self)
                let length = Int(header.ifm_msglen)
                guard length > 0 else { break }
                if Int32(header.ifm_type) == RTM_IFINFO2, offset + MemoryLayout<if_msghdr2>.size <= size {
                    let message = raw.loadUnaligned(fromByteOffset: offset, as: if_msghdr2.self)
                    let flags = message.ifm_flags
                    let isUp = flags & IFF_UP != 0
                    let isLoopback = flags & IFF_LOOPBACK != 0
                    var name = [CChar](repeating: 0, count: Int(IF_NAMESIZE))
                    if isUp, !isLoopback, if_indextoname(UInt32(message.ifm_index), &name) != nil {
                        let data = message.ifm_data
                        if data.ifi_ibytes + data.ifi_obytes > 0 {
                            result.append(InterfaceCounters(
                                name: String(cString: name),
                                bytesIn: data.ifi_ibytes,
                                bytesOut: data.ifi_obytes
                            ))
                        }
                    }
                }
                offset += length
            }
        }
        return result
    }

    private static func ipv4Addresses() -> [String: String] {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return [:] }
        defer { freeifaddrs(list) }
        var result: [String: String] = [:]
        for entry in sequence(first: first, next: { $0.pointee.ifa_next }) {
            guard let address = entry.pointee.ifa_addr, address.pointee.sa_family == UInt8(AF_INET) else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                result[String(cString: entry.pointee.ifa_name)] = String(cString: host)
            }
        }
        return result
    }
}

// MARK: - Disk

final class LiveDiskReader: MetricReader, @unchecked Sendable {
    // Used from the sampler's actor only. Capacity changes slowly: read it every 30 s.
    private var capacity: (free: UInt64?, total: UInt64?, at: Date)?
    /// `kIOBlockStorageDriverStatisticsKey` and its byte keys are header macros Swift does not
    /// import; the literals are from IOBlockStorageDriver.h.
    private static let statisticsKey = "Statistics"

    func read() throws -> DiskRaw {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOBlockStorageDriver"), &iterator) == KERN_SUCCESS else {
            throw ReaderUnavailable("no IOBlockStorageDriver")
        }
        defer { IOObjectRelease(iterator) }
        var read: UInt64 = 0
        var written: UInt64 = 0
        var found = false
        while case let driver = IOIteratorNext(iterator), driver != IO_OBJECT_NULL {
            defer { IOObjectRelease(driver) }
            guard let stats = IORegistryEntryCreateCFProperty(driver, Self.statisticsKey as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? [String: Any]
            else { continue }
            found = true
            read &+= (stats["Bytes (Read)"] as? NSNumber)?.uint64Value ?? 0
            written &+= (stats["Bytes (Write)"] as? NSNumber)?.uint64Value ?? 0
        }
        guard found else { throw ReaderUnavailable("no disk statistics") }
        let space = volumeSpace()
        return DiskRaw(bytesRead: read, bytesWritten: written, freeBytes: space.free, totalBytes: space.total)
    }

    private func volumeSpace() -> (free: UInt64?, total: UInt64?) {
        if let capacity, Date().timeIntervalSince(capacity.at) < 30 { return (capacity.free, capacity.total) }
        let values = try? URL(fileURLWithPath: "/").resourceValues(forKeys: [
            .volumeAvailableCapacityForImportantUsageKey, .volumeTotalCapacityKey,
        ])
        let free = values?.volumeAvailableCapacityForImportantUsage.map { UInt64(max(0, $0)) }
        let total = values?.volumeTotalCapacity.map { UInt64(max(0, $0)) }
        capacity = (free, total, Date())
        return (free, total)
    }
}

// MARK: - Battery

struct LiveBatteryReader: MetricReader {
    func read() throws -> BatteryRaw {
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef]
        else { throw ReaderUnavailable("power sources unreadable") }
        for source in list {
            if let description = IOPSGetPowerSourceDescription(blob, source)?.takeUnretainedValue() as? [String: Any],
               let battery = BatteryRaw(description: description) {
                return battery
            }
        }
        throw ReaderUnavailable("no internal battery")
    }
}

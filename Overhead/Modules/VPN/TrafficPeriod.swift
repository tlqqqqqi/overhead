import Darwin
import Foundation

/// What the Mac's traffic goes through: one connection of one VPN, or no VPN.
struct TunnelIdentity: Codable, Equatable {
    /// The connected service; nil while the VPN is off.
    var service: String?
    /// When that connection was made, or when the last one ended; seconds since 1970.
    var since: TimeInterval?
    var interface: String?

    /// Nil while a service is on its way up or down: the old period runs on until it settles.
    init?(_ state: VPNState) {
        guard state.loaded, !state.stale, !state.listFailed else { return nil }
        if let active = state.active, let reading = state.activeReading {
            guard reading.status == .connected else { return nil }
            service = active.id
            since = reading.since?.timeIntervalSince1970
            interface = reading.interface
        } else {
            since = state.readings.values.compactMap(\.since).max()?.timeIntervalSince1970
        }
    }

    /// The interface may be missing from a read, which is no change of tunnel.
    func isSame(as other: TunnelIdentity) -> Bool {
        service == other.service && since == other.since
            && (interface == other.interface || interface == nil || other.interface == nil)
    }
}

/// The Mac's traffic on its physical interfaces since the VPN last turned on or off or changed
/// its tunnel: the chart's Sent and Received. Fed with exact counters (`ExactCounters`).
struct TrafficPeriod: Codable, Equatable {
    private(set) var tunnel: TunnelIdentity
    /// The startup the counters belong to: they begin at zero in the next one.
    let bootSession: String
    private(set) var sent: UInt64
    private(set) var received: UInt64
    /// Each interface as last read.
    private var last: [String: InterfaceCounters]

    /// Starts at `counters`. `carried` is what the tunnel moved before Overhead first saw it.
    init(tunnel: TunnelIdentity, bootSession: String, counters: [InterfaceCounters], carried: InterfaceCounters? = nil) {
        self.tunnel = tunnel
        self.bootSession = bootSession
        sent = carried?.bytesOut ?? 0
        received = carried?.bytesIn ?? 0
        last = [:]
        for now in counters where TrafficReading.isPhysical(now.name) { last[now.name] = now }
    }

    /// Adds what moved since the last read. An interface that appeared, or whose counter began
    /// again (an adapter plugged back in), counts from zero; one that is gone keeps its share.
    mutating func add(_ counters: [InterfaceCounters]) {
        for now in counters where TrafficReading.isPhysical(now.name) {
            let old = last[now.name]
            let restarted = old.map { now.bytesIn < $0.bytesIn || now.bytesOut < $0.bytesOut } ?? true
            received += now.bytesIn - (restarted ? 0 : old?.bytesIn ?? 0)
            sent += now.bytesOut - (restarted ? 0 : old?.bytesOut ?? 0)
            last[now.name] = now
        }
    }

    /// The same tunnel, with its interface if that was not known yet.
    mutating func confirm(_ tunnel: TunnelIdentity) {
        if self.tunnel.interface == nil { self.tunnel.interface = tunnel.interface }
    }

    /// Changes with every startup, and with nothing else.
    static func currentBootSession() -> String {
        var size = 0
        guard sysctlbyname("kern.bootsessionuuid", nil, &size, nil, 0) == 0, size > 1 else { return "" }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname("kern.bootsessionuuid", &buffer, &size, nil, 0) == 0 else { return "" }
        return String(cString: buffer)
    }
}

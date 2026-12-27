import Foundation

/// A VPN service macOS lists (System Settings > VPN), whatever client made it.
struct VPNService: Equatable, Hashable, Sendable, Identifiable {
    /// The SystemConfiguration service id: stable while the service exists.
    var id: String
    /// The name the client gave it ("incy", "Happ").
    var name: String
    /// The client's bundle id, from the VPN interface's inner interface type; nil when unknown.
    var provider: String?
    var enabled: Bool
    /// macOS's own VPN (IPSec): no client app runs it, only protected system code.
    var isBuiltIn = false

    /// INCY, the default On target when nothing was used before.
    static let incyProvider = "llc.itdev.incy"
}

/// A connection's state, as `SCNetworkConnectionStatus` gives it.
enum VPNStatus: Equatable, Sendable {
    case invalid, disconnected, connecting, connected, disconnecting

    init(raw: Int32) {
        switch raw {
        case 0: self = .disconnected
        case 1: self = .connecting
        case 2: self = .connected
        case 3: self = .disconnecting
        default: self = .invalid
        }
    }

    /// Connected or on its way to or from it: such a service is the active one.
    var isLive: Bool { self == .connected || self == .connecting || self == .disconnecting }
}

/// One service's state at one moment. Built from the dictionaries SystemConfiguration returns;
/// anything missing or of an unexpected type is nil, never a crash.
struct VPNReading: Equatable, Sendable {
    var status: VPNStatus
    /// When the status last changed: the moment it connected, for a connected service.
    var since: Date? = nil
    /// Session traffic of the tunnel, only when statistics were read.
    var bytesIn: UInt64? = nil
    var bytesOut: UInt64? = nil
    /// The tunnel's interface ("utun4").
    var interface: String? = nil

    /// `extended` is `SCNetworkConnectionCopyExtendedStatus`, `statistics`
    /// `SCNetworkConnectionCopyStatistics`.
    init(extended: [String: Any]?, statistics: [String: Any]?) {
        let extended = extended ?? [:]
        status = Self.int32(extended["Status"]).map(VPNStatus.init(raw:)) ?? .invalid
        since = extended["LastStatusChangeTime"] as? Date
        interface = (extended["IPv4"] as? [String: Any])?["InterfaceName"] as? String
        let vpn = statistics?["VPN"] as? [String: Any]
        bytesIn = Self.counter(vpn?["BytesIn"])
        bytesOut = Self.counter(vpn?["BytesOut"])
    }

    init(status: VPNStatus, since: Date? = nil, bytesIn: UInt64? = nil, bytesOut: UInt64? = nil, interface: String? = nil) {
        self.status = status
        self.since = since
        self.bytesIn = bytesIn
        self.bytesOut = bytesOut
        self.interface = interface
    }

    private static func number(_ value: Any?) -> NSNumber? {
        // A Bool also bridges to NSNumber; it is never a status or a counter.
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        return number
    }

    private static func int32(_ value: Any?) -> Int32? {
        guard let number = number(value) else { return nil }
        let double = number.doubleValue
        guard double.rounded() == double, double >= Double(Int32.min), double <= Double(Int32.max) else { return nil }
        return Int32(double)
    }

    private static func counter(_ value: Any?) -> UInt64? {
        guard let number = number(value) else { return nil }
        // Signed values below zero are not a counter; unsigned 64-bit values keep every bit.
        if number.int64Value < 0, String(cString: number.objCType) != "Q" { return nil }
        return number.uint64Value
    }
}

/// What reading one service gave.
enum VPNReadResult: Equatable, Sendable {
    case reading(VPNReading)
    /// The service no longer exists (removed in System Settings or by its client).
    case notFound
    /// The API failed: keep the last good state and show it as stale; never a drop.
    case failed

    var reading: VPNReading? {
        if case .reading(let reading) = self { return reading }
        return nil
    }
}

/// What listing the services gave.
enum VPNServicesResult: Equatable, Sendable {
    case services([VPNService])
    case failed
}

/// Where the module reads and drives VPN services: SystemConfiguration live (`SCVPNSource`),
/// a fake in tests. Calls are made off the main actor.
protocol VPNSource: Sendable {
    func services() async -> VPNServicesResult
    /// The service's state; with `statistics`, also its session traffic.
    func reading(_ id: String, statistics: Bool) async -> VPNReadResult
    /// True when the request was accepted, not that the service connected: later reads tell.
    func start(_ id: String) async -> Bool
    func stop(_ id: String) async -> Bool
    /// One element each time the Mac wakes from sleep.
    func wakes() -> AsyncStream<Void>
}

import AppKit
import Foundation
import SystemConfiguration

/// The live source: public SystemConfiguration calls, on this actor so they never run on the
/// main actor. The app is not sandboxed.
actor SCVPNSource: VPNSource {
    /// Interface types macOS gives VPN services: Network Extension clients ("VPN") and the
    /// built-in IPSec ones.
    private static let vpnTypes: Set<String> = ["VPN", kSCNetworkInterfaceTypeIPSec as String]

    private var connections: [String: SCNetworkConnection] = [:]

    func services() -> VPNServicesResult {
        guard let prefs = SCPreferencesCreate(nil, "Overhead" as CFString, nil),
              let all = SCNetworkServiceCopyAll(prefs) as? [SCNetworkService] else { return .failed }
        let services = all.compactMap { service -> VPNService? in
            guard let interface = SCNetworkServiceGetInterface(service),
                  let type = SCNetworkInterfaceGetInterfaceType(interface) as String?,
                  Self.vpnTypes.contains(type),
                  let id = SCNetworkServiceGetServiceID(service) as String? else { return nil }
            // A Network Extension service's inner interface carries the client's bundle id.
            // A built-in IPSec one carries "IPv4": macOS runs it, there is no client.
            let isBuiltIn = type == kSCNetworkInterfaceTypeIPSec as String
            let provider = isBuiltIn ? nil
                : SCNetworkInterfaceGetInterface(interface).flatMap { SCNetworkInterfaceGetInterfaceType($0) as String? }
            let name = (SCNetworkServiceGetName(service) as String?) ?? provider ?? "VPN"
            return VPNService(id: id, name: name, provider: provider, enabled: SCNetworkServiceGetEnabled(service),
                              isBuiltIn: isBuiltIn)
        }
        let ids = Set(services.map(\.id))
        connections = connections.filter { ids.contains($0.key) }
        return .services(services)
    }

    func reading(_ id: String, statistics: Bool) -> VPNReadResult {
        guard let connection = connection(id) else { return .failed }
        let raw = SCNetworkConnectionGetStatus(connection)
        let extended = SCNetworkConnectionCopyExtendedStatus(connection) as? [String: Any]
        if raw == .invalid, extended == nil {
            connections[id] = nil
            return .notFound
        }
        let stats = statistics ? SCNetworkConnectionCopyStatistics(connection) as? [String: Any] : nil
        var reading = VPNReading(extended: extended, statistics: stats)
        // GetStatus is the authority; the dictionary's copy may lag or be missing.
        reading.status = VPNStatus(raw: raw.rawValue)
        return .reading(reading)
    }

    func start(_ id: String) -> Bool {
        // A request whose task was cancelled (the module stopped) never reaches macOS.
        guard !Task.isCancelled, let connection = connection(id) else { return false }
        // linger: the connection stays up when Overhead quits or releases it.
        return SCNetworkConnectionStart(connection, nil, true)
    }

    func stop(_ id: String) -> Bool {
        // A request whose task was cancelled (the module stopped) never reaches macOS.
        guard !Task.isCancelled, let connection = connection(id) else { return false }
        // Forced: the client app also holds interest in the connection; Off must turn it off.
        return SCNetworkConnectionStop(connection, true)
    }

    nonisolated func wakes() -> AsyncStream<Void> {
        AsyncStream { continuation in
            let center = NSWorkspace.shared.notificationCenter
            let token = center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: nil) { _ in
                continuation.yield()
            }
            let box = ObserverBox(center: center, token: token)
            continuation.onTermination = { _ in box.remove() }
        }
    }

    private func connection(_ id: String) -> SCNetworkConnection? {
        if let cached = connections[id] { return cached }
        guard let created = SCNetworkConnectionCreateWithServiceID(nil, id as CFString, nil, nil) else { return nil }
        connections[id] = created
        return created
    }
}

/// Holds a notification observer until the stream that owns it ends.
private final class ObserverBox: @unchecked Sendable {
    private let center: NotificationCenter
    private let token: NSObjectProtocol

    init(center: NotificationCenter, token: NSObjectProtocol) {
        self.center = center
        self.token = token
    }

    func remove() { center.removeObserver(token) }
}

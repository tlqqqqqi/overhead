import Darwin
import Foundation

/// Why a process is never dropped: it is listed, gets no Drop button, is never in Drop all, and
/// is refused again at cut time on its fresh identity.
enum ProtectionReason: Equatable, Hashable, Sendable {
    /// Inside an `.appex` or a `.systemextension`: a VPN tunnel or other system extension.
    case tunnel
    /// Apple's own code (`/System/`, `/usr/`, ...) or a root process.
    case system
    /// The app of a VPN service macOS lists.
    case vpnClient
    /// A known tunnel or proxy core (xray, sing-box, wireguard-go, ...).
    case vpnCore
    /// Overhead itself.
    case own

    /// The row's hover caption in place of Drop.
    var caption: String {
        switch self {
        case .tunnel: "VPN tunnel"
        case .system: "System"
        case .vpnClient: "VPN client"
        case .vpnCore: "VPN core"
        case .own: "Overhead"
        }
    }
}

/// The rules that make a process protected. Pure but for `bundleID`, which reads an app's
/// `CFBundleIdentifier` (cached by `BundleIdentifiers`; a fake in tests).
struct ProtectionRules: Sendable {
    static let systemPrefixes = ["/System/", "/usr/", "/bin/", "/sbin/", "/Library/Apple/", "/Library/SystemExtensions/"]
    /// Under the system prefixes but the user's to drop: Apple's own apps (Mail, Safari from its
    /// cryptex, Terminal) and locally installed tools.
    static let userPrefixes = [
        "/System/Applications/", "/System/Volumes/Preboot/Cryptexes/App/System/Applications/", "/usr/local/",
    ]

    /// Apple's background code: daemons, agents, frameworks' helpers, CoreServices.
    static func isSystemCode(_ path: String) -> Bool {
        systemPrefixes.contains(where: path.hasPrefix) && !userPrefixes.contains(where: path.hasPrefix)
    }
    static let tunnelCores: Set<String> = [
        "xray", "v2ray", "sing-box", "mihomo", "clash", "clash-meta", "hysteria", "hysteria2", "tun2socks",
        "wireguard-go", "openvpn", "tailscaled", "cloudflared", "naive", "trojan-go", "ss-local", "sslocal",
    ]

    var ownPID: Int32
    /// Overhead's own bundle (`Bundle.main.bundlePath`).
    var ownBundlePath: String?
    /// The bundle ids of the listed VPN services' clients (`VPNService.provider`).
    var providers: [String]
    var bundleID: @Sendable (String) -> String?

    init(ownPID: Int32, ownBundlePath: String?, providers: [String] = [],
         bundleID: @escaping @Sendable (String) -> String?) {
        self.ownPID = ownPID
        self.ownBundlePath = ownBundlePath
        self.providers = providers
        self.bundleID = bundleID
    }

    /// Why this process is protected; nil when Drop may cut it. `uid` nil is not judged here
    /// (an unknown owner is never a candidate anyway).
    func reason(pid: Int32, uid: uid_t?, path: String) -> ProtectionReason? {
        if pid == ownPID { return .own }
        if let own = ownBundlePath, !own.isEmpty, path == own || path.hasPrefix(own.hasSuffix("/") ? own : own + "/") {
            return .own
        }
        if uid == 0 { return .system }
        if Self.extensionBundle(in: path) != nil { return .tunnel }
        if Self.isSystemCode(path) { return .system }
        if Self.tunnelCores.contains((path as NSString).lastPathComponent.lowercased()) { return .vpnCore }
        if let app = ProcessNaming.outerApp(in: path), let id = bundleID(app), providers.contains(where: { Self.related(id, $0) }) {
            return .vpnClient
        }
        return nil
    }

    /// The `.appex` or `.systemextension` the path runs inside.
    static func extensionBundle(in path: String) -> String? {
        ProcessNaming.appex(in: path) ?? {
            let tail = path.hasSuffix(".systemextension") ? path + "/" : path
            guard let range = tail.range(of: ".systemextension/") else { return nil }
            return String(tail[..<range.lowerBound]) + ".systemextension"
        }()
    }

    /// The same id, or one a dot-prefix of the other ("llc.itdev.incy" and "llc.itdev.incy.tunnel").
    static func related(_ a: String, _ b: String) -> Bool {
        guard !a.isEmpty, !b.isEmpty else { return false }
        return a == b || a.hasPrefix(b + ".") || b.hasPrefix(a + ".")
    }
}

/// Reads an `.app`'s `CFBundleIdentifier` from its `Contents/Info.plist`, once per app path.
/// An unreadable one is not cached, so an app installed later is read then.
final class BundleIdentifiers: @unchecked Sendable {
    static let shared = BundleIdentifiers()

    private let lock = NSLock()
    private var cache: [String: String] = [:]

    func identifier(ofApp path: String) -> String? {
        lock.lock()
        if let cached = cache[path] {
            lock.unlock()
            return cached
        }
        lock.unlock()
        let plist = URL(fileURLWithPath: path).appendingPathComponent("Contents/Info.plist")
        guard let info = NSDictionary(contentsOf: plist), let id = info["CFBundleIdentifier"] as? String, !id.isEmpty else {
            return nil
        }
        lock.lock()
        cache[path] = id
        lock.unlock()
        return id
    }
}

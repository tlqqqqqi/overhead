import AppKit
import Darwin
import Foundation
import Security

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

/// The rules that make a process protected, or leave it out of Drop all. Pure but for
/// `bundleID`, which reads an app's `CFBundleIdentifier` (cached by `BundleIdentifiers`), and
/// `signingTeam`, which reads its signature (cached by `SigningTeams`); fakes in tests.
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

    /// A core by its own name, or with a client's or a version's part around it ("verge-mihomo",
    /// "sing-box-1.11").
    static func isTunnelCore(_ executable: String) -> Bool {
        let name = executable.lowercased()
        if tunnelCores.contains(name) { return true }
        return ["-", "_", "."].contains { separator in
            tunnelCores.contains {
                name.hasPrefix($0 + separator) || name.hasSuffix(separator + $0) || name.contains(separator + $0 + separator)
            }
        }
    }

    var ownPID: Int32
    /// Overhead's own bundle (`Bundle.main.bundlePath`).
    var ownBundlePath: String?
    /// The bundle ids of the listed VPN services' clients (`VPNService.provider`).
    var providers: [String]
    /// The developer teams that signed those clients.
    var clientTeams: Set<String>
    /// A client's team could not be read (not installed, not signed): its helpers cannot be told.
    var clientTeamUnknown: Bool
    var bundleID: @Sendable (String) -> String?
    /// The developer team that signed an executable or app; nil for none.
    var signingTeam: @Sendable (String) -> String?

    init(ownPID: Int32, ownBundlePath: String?, providers: [String] = [],
         clientTeams: Set<String> = [], clientTeamUnknown: Bool = false,
         bundleID: @escaping @Sendable (String) -> String?,
         signingTeam: @escaping @Sendable (String) -> String? = { _ in nil }) {
        self.ownPID = ownPID
        self.ownBundlePath = ownBundlePath
        self.providers = providers
        self.clientTeams = clientTeams
        self.clientTeamUnknown = clientTeamUnknown
        self.bundleID = bundleID
        self.signingTeam = signingTeam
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
        if Self.isTunnelCore((path as NSString).lastPathComponent) { return .vpnCore }
        if let app = ProcessNaming.outerApp(in: path) {
            if let id = bundleID(app), providers.contains(where: { Self.related(id, $0) }) { return .vpnClient }
        } else if let team = signingTeam(path), clientTeams.contains(team) {
            // A client's helper installed outside its app.
            return .vpnClient
        }
        return nil
    }

    /// For a process with no `reason`: it may still belong to a VPN client, so Drop all leaves
    /// it out; its own Drop works. An app whose bundle id cannot be read, another app of a
    /// client's developer, and anything in a Library folder (where apps install helpers) that is
    /// not signed by a team known to be someone else's.
    func isUnidentified(path: String) -> Bool {
        if let app = ProcessNaming.outerApp(in: path) {
            guard bundleID(app) != nil else { return true }
            if let team = signingTeam(app) { return clientTeams.contains(team) }
            return app.contains("/Library/")
        }
        guard path.contains("/Library/") else { return false }
        return clientTeamUnknown || signingTeam(path) == nil
    }

    /// What `signingTeam` is asked about for a process: its app, else the executable itself.
    static func signedCode(of path: String) -> String { ProcessNaming.outerApp(in: path) ?? path }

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

/// Reads an `.app`'s `CFBundleIdentifier` from its Info.plist, once per app path: in `Contents`,
/// or beside the executable in an iPhone or iPad app (INCY runs from ".../Wrapper/incy.app/incy").
/// An unreadable one is not cached, so an app installed later is read then.
final class BundleIdentifiers: @unchecked Sendable {
    static let shared = BundleIdentifiers()

    private let lock = NSLock()
    private var cache: [String: String] = [:]

    static func plists(ofApp path: String) -> [String] { [path + "/Contents/Info.plist", path + "/Info.plist"] }

    func identifier(ofApp path: String) -> String? {
        lock.lock()
        if let cached = cache[path] {
            lock.unlock()
            return cached
        }
        lock.unlock()
        guard let info = Self.plists(ofApp: path).lazy.compactMap({ NSDictionary(contentsOfFile: $0) }).first,
              let id = info["CFBundleIdentifier"] as? String, !id.isEmpty else { return nil }
        lock.lock()
        cache[path] = id
        lock.unlock()
        return id
    }
}

/// Reads the developer team of a signed app or executable, once per version of the file. The
/// signature is read, not verified: the team only ever adds protection.
final class SigningTeams: @unchecked Sendable {
    static let shared = SigningTeams()

    /// A signature that was read; no team when the file is not signed, or signed without one.
    struct Answer: Sendable {
        var team: String?
    }

    /// Tells one version of a file from the next.
    private struct Version: Equatable {
        var inode: UInt64
        var size: Int64
        var seconds: Int
        var nanoseconds: Int

        init?(of path: String) {
            var info = stat()
            guard stat(path, &info) == 0 else { return nil }
            inode = info.st_ino
            size = info.st_size
            seconds = info.st_mtimespec.tv_sec
            nanoseconds = info.st_mtimespec.tv_nsec
        }
    }

    private let read: @Sendable (String) -> Answer?

    init(read: @escaping @Sendable (String) -> Answer? = { SigningTeams.read($0) }) {
        self.read = read
    }

    private let lock = NSLock()
    private var cache: [String: (version: Version, team: String?)] = [:]

    func team(of path: String) -> String? {
        let cached = lock.withLock { cache[path] }
        // An app's folder keeps its date when its content is replaced; its Info.plist does not.
        // An installed iPhone app (INCY) is a folder around the real one and has none of its own.
        let files = path.hasSuffix(".app")
            ? BundleIdentifiers.plists(ofApp: path) + [path + "/WrappedBundle/Info.plist", path] : [path]
        // The file is gone while its process may still run (an update): what it was.
        guard let version = files.lazy.compactMap(Version.init(of:)).first else { return cached?.team }
        if let cached, cached.version == version { return cached.team }
        guard let answer = read(path) else { return nil }
        lock.withLock { cache[path] = (version, answer.team) }
        return answer.team
    }

    /// The team of the installed app with this bundle id.
    func team(ofClient bundleID: String) -> String? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID).flatMap { team(of: $0.path) }
    }

    /// Nil when the signature could not be read: asked again next time.
    static func read(_ path: String) -> Answer? {
        var code: SecStaticCode?
        var info: CFDictionary?
        guard SecStaticCodeCreateWithPath(URL(fileURLWithPath: path) as CFURL, [], &code) == errSecSuccess, let code,
              SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess
        else { return nil }
        let team = (info as? [String: Any])?[kSecCodeInfoTeamIdentifier as String] as? String
        return Answer(team: team.flatMap { $0.isEmpty ? nil : $0 })
    }
}

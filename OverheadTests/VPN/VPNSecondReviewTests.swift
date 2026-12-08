import Darwin
import Foundation
import Testing
@testable import Overhead

/// Safety rules: which processes a Drop may never touch, Drop
/// acting only on what was clicked or confirmed, nettop names with commas, our own Off, a
/// stale Reconnect, control after stop and the last identity read.
enum ProtectionFixture {
    static let ownBundle = "/Applications/Overhead.app"
    static let incyApp = "/Applications/INCY.app"

    static func rules(providers: [String] = [VPNService.incyProvider],
                      bundleIDs: [String: String] = [incyApp: "llc.itdev.incy"]) -> ProtectionRules {
        ProtectionRules(ownPID: NettopFixture.ownPID, ownBundlePath: ownBundle, providers: providers,
                        bundleID: { bundleIDs[$0] })
    }
}

struct ProcessProtectionTests {
    let rules = ProtectionFixture.rules()

    func reason(_ path: String, pid: Int32 = 4242, uid: uid_t? = NettopFixture.me) -> ProtectionReason? {
        rules.reason(pid: pid, uid: uid, path: path)
    }

    @Test func applesOwnAppsAndHomebrewToolsCanBeDroppedButItsDaemonsCannot() {
        #expect(reason("/System/Applications/Mail.app/Contents/MacOS/Mail") == nil)
        #expect(reason("/System/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal") == nil)
        #expect(reason("/System/Volumes/Preboot/Cryptexes/App/System/Applications/Safari.app/Contents/MacOS/Safari") == nil)
        #expect(reason("/usr/local/bin/aria2c") == nil)
        #expect(reason("/usr/libexec/nsurlsessiond") == .system)
        #expect(reason("/System/Library/PrivateFrameworks/IDS.framework/identityservicesd.app/Contents/MacOS/identityservicesd") == .system)
        #expect(reason("/System/Library/CoreServices/Finder.app/Contents/MacOS/Finder") == .system)
    }

    @Test func extensionsAreProtected() {
        #expect(reason("/Applications/Tunnel.app/Contents/PlugIns/T.appex/Contents/MacOS/T") == .tunnel)
        #expect(reason("/Library/SystemExtensions/ABC/com.example.vpn.systemextension/Contents/MacOS/x") == .tunnel)
        #expect(reason("/Applications/V.app/Contents/Library/SystemExtensions/v.systemextension/Contents/MacOS/v") == .tunnel)
    }

    @Test(arguments: ["/System/Library/PrivateFrameworks/CloudKitDaemon.framework/Support/cloudd",
                      "/usr/libexec/nsurlsessiond", "/bin/sh", "/sbin/ping",
                      "/Library/Apple/System/Library/x", "/Library/SystemExtensions/x/y"])
    func appleAndSystemPathsAreProtected(path: String) {
        #expect(reason(path) != nil)
    }

    @Test func aSystemPathReadsSystem() {
        #expect(reason("/usr/libexec/nsurlsessiond") == .system)
        #expect(reason("/System/Library/CoreServices/Dock.app/Contents/MacOS/Dock") == .system)
    }

    @Test func rootIsProtected() {
        #expect(reason("/opt/homebrew/bin/tool", uid: 0) == .system)
    }

    @Test func theVPNClientAppIsProtectedByItsBundleIdentifier() {
        #expect(reason("\(ProtectionFixture.incyApp)/Contents/MacOS/INCY") == .vpnClient)
        // A helper inside the client: the outermost .app decides.
        #expect(reason("\(ProtectionFixture.incyApp)/Contents/Helpers/Core.app/Contents/MacOS/Core") == .vpnClient)
        // A provider that extends the app's id, and an app id that extends the provider.
        let longer = ProtectionFixture.rules(providers: ["llc.itdev.incy.tunnel"])
        #expect(longer.reason(pid: 4242, uid: NettopFixture.me, path: "\(ProtectionFixture.incyApp)/Contents/MacOS/INCY") == .vpnClient)
        let shorter = ProtectionFixture.rules(providers: ["com.example"], bundleIDs: ["/Applications/E.app": "com.example.vpn"])
        #expect(shorter.reason(pid: 4242, uid: NettopFixture.me, path: "/Applications/E.app/Contents/MacOS/E") == .vpnClient)
        // Not a dot-prefix: another app.
        let other = ProtectionFixture.rules(providers: ["llc.itdev.inc"])
        #expect(other.reason(pid: 4242, uid: NettopFixture.me, path: "\(ProtectionFixture.incyApp)/Contents/MacOS/INCY") == nil)
        #expect(reason("/Applications/Browsy.app/Contents/MacOS/Browsy") == nil)
    }

    @Test(arguments: ["xray", "v2ray", "sing-box", "mihomo", "clash", "clash-meta", "hysteria", "hysteria2", "tun2socks",
                      "wireguard-go", "openvpn", "tailscaled", "cloudflared", "naive", "trojan-go", "ss-local", "sslocal",
                      "Xray", "SING-BOX"])
    func tunnelCoresAreProtectedWherever(name: String) {
        #expect(reason("/opt/homebrew/bin/\(name)") == .vpnCore)
        #expect(reason("/Applications/Some.app/Contents/Resources/\(name)") == .vpnCore)
    }

    @Test func overheadIsProtectedByPidAndByBundle() {
        #expect(reason("/opt/homebrew/bin/tool", pid: NettopFixture.ownPID) == .own)
        #expect(reason("\(ProtectionFixture.ownBundle)/Contents/MacOS/Overhead") == .own)
        #expect(reason("\(ProtectionFixture.ownBundle)/Contents/Helpers/Helper.app/Contents/MacOS/Helper") == .own)
        #expect(reason("/Applications/Overhead.application/x") == nil)
    }

    @Test func ordinaryProcessesAreNot() {
        #expect(reason("/opt/homebrew/bin/curl") == nil)
        #expect(reason("/Users/x/.local/share/claude/versions/2.1.337") == nil)
    }

    @Test func eachReasonHasAShortCaption() {
        #expect(ProtectionReason.tunnel.caption == "VPN tunnel")
        #expect(ProtectionReason.vpnClient.caption == "VPN client")
        #expect(ProtectionReason.vpnCore.caption == "VPN core")
        #expect(ProtectionReason.system.caption == "System")
        #expect(ProtectionReason.own.caption == "Overhead")
    }

    /// The real reader against a bundle on disk.
    @Test func theBundleIdentifierIsReadFromInfoPlistAndCached() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("overhead-bundle-\(UUID().uuidString)")
        let app = root.appendingPathComponent("Fake.app")
        let contents = app.appendingPathComponent("Contents")
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let plist: NSDictionary = ["CFBundleIdentifier": "com.example.fake"]
        #expect(plist.write(to: contents.appendingPathComponent("Info.plist"), atomically: true))
        let reader = BundleIdentifiers()
        #expect(reader.identifier(ofApp: app.path) == "com.example.fake")
        try FileManager.default.removeItem(at: contents.appendingPathComponent("Info.plist"))
        #expect(reader.identifier(ofApp: app.path) == "com.example.fake")
        #expect(reader.identifier(ofApp: root.appendingPathComponent("Missing.app").path) == nil)
    }
}

struct ProtectedRowsTests {
    static func sample(_ extra: [(name: String, pid: Int32, path: String)], uid: uid_t = NettopFixture.me) -> ConnectionsState {
        var text = NettopFixture.text
        var identities = NettopFixture.identities
        for (index, process) in extra.enumerated() {
            text += "\(process.name).\(process.pid),,10,10,\ntcp4 192.0.2.10:\(51_000 + index)<->198.51.100.40:443,Established,10,10,\n"
            identities[process.pid] = ProcessIdentity(uid: uid, path: process.path, start: NettopFixture.started(process.pid))
        }
        var state = ConnectionsState(ownUID: NettopFixture.me, rules: ProtectionFixture.rules())
        state.apply(.sample(ConnectionsParser.parse(text), identities), at: 100)
        return state
    }

    @Test func protectedProcessesAreListedButNeverTargets() throws {
        let state = Self.sample([
            ("INCY", 610, "\(ProtectionFixture.incyApp)/Contents/MacOS/INCY"),
            ("xray", 611, "/opt/homebrew/bin/xray"),
            ("nsurlsessiond", 612, "/usr/libexec/nsurlsessiond"),
            ("Helper", 613, "\(ProtectionFixture.ownBundle)/Contents/Helpers/Helper.app/Contents/MacOS/Helper"),
        ])
        let rows = try #require(state.rows)
        func row(_ pid: Int32) -> ConnectionRow? { rows.first { $0.pids.contains(pid) } }
        #expect(row(610)?.protection == .vpnClient)
        #expect(row(611)?.protection == .vpnCore)
        #expect(row(612)?.protection == .system)
        #expect(row(613)?.protection == .own)
        #expect(row(700)?.protection == .tunnel)
        #expect(row(501)?.protection == nil)
        for pid: Int32 in [610, 611, 612, 613, 700] {
            #expect(row(pid)?.instances.isEmpty == true)
        }
        #expect(Set(DropPlan.targets(rows, ownPID: NettopFixture.ownPID).map(\.pid)) == [501, 502, 800])
    }

    @Test func anAppShippingATunnelCoreIsProtectedWhole() throws {
        var text = NettopFixture.text
        var identities = NettopFixture.identities
        text += "Shipper.620,,10,10,\ntcp4 192.0.2.10:51100<->198.51.100.40:443,Established,10,10,\n"
        text += "mihomo.621,,10,10,\ntcp4 192.0.2.10:51101<->198.51.100.40:443,Established,10,10,\n"
        identities[620] = ProcessIdentity(uid: NettopFixture.me, path: "/Applications/Shipper.app/Contents/MacOS/Shipper",
                                          start: NettopFixture.started(620))
        identities[621] = ProcessIdentity(uid: NettopFixture.me, path: "/Applications/Shipper.app/Contents/Resources/mihomo",
                                          start: NettopFixture.started(621))
        var state = ConnectionsState(ownUID: NettopFixture.me, rules: ProtectionFixture.rules())
        state.apply(.sample(ConnectionsParser.parse(text), identities), at: 100)
        let row = try #require(state.rows?.first { $0.pids.contains(620) })
        #expect(row.protection == .vpnCore)
        #expect(DropPlan.targets([row], ownPID: NettopFixture.ownPID).isEmpty)
    }

    @Test func theCutTimeCheckAppliesTheSameRulesToTheFreshIdentity() {
        let rules = ProtectionFixture.rules()
        let sampled = ProcessInstance(pid: 4242, start: NettopFixture.started(4242), path: "/opt/homebrew/bin/tool")
        let same = ProcessIdentity(uid: NettopFixture.me, path: sampled.path, start: sampled.start)
        #expect(DropPlan.stillSame(sampled, now: same, ownUID: NettopFixture.me, rules: rules))
        for path in ["/opt/homebrew/bin/xray", "/usr/bin/tool", "\(ProtectionFixture.incyApp)/Contents/MacOS/INCY",
                     "\(ProtectionFixture.ownBundle)/Contents/MacOS/Overhead"] {
            let instance = ProcessInstance(pid: 4242, start: sampled.start, path: path)
            let now = ProcessIdentity(uid: NettopFixture.me, path: path, start: sampled.start)
            #expect(!DropPlan.stillSame(instance, now: now, ownUID: NettopFixture.me, rules: rules))
        }
        // A provider listed only since the sample still protects at cut time.
        let app = "/Applications/Happ.app/Contents/MacOS/Happ"
        let happ = ProcessInstance(pid: 4242, start: sampled.start, path: app)
        let now = ProcessIdentity(uid: NettopFixture.me, path: app, start: sampled.start)
        let later = ProtectionFixture.rules(providers: ["com.example.happ"], bundleIDs: ["/Applications/Happ.app": "com.example.happ"])
        #expect(!DropPlan.stillSame(happ, now: now, ownUID: NettopFixture.me, rules: later))
        // uid 0 never, even when we are root.
        let root = ProcessIdentity(uid: 0, path: sampled.path, start: sampled.start)
        #expect(!DropPlan.stillSame(sampled, now: root, ownUID: 0, rules: rules))
    }
}

@MainActor
struct VPNProtectionModuleTests {
    @Test func aVPNClientRowGetsNoDropAndStaysOutOfDropAll() async throws {
        var identities = NettopFixture.identities
        identities[610] = ProcessIdentity(uid: NettopFixture.me, path: "/Applications/Happ.app/Contents/MacOS/Happ",
                                          start: NettopFixture.started(610))
        let text = NettopFixture.text + "Happ.610,,10,10,\ntcp4 192.0.2.10:51200<->198.51.100.40:443,Established,10,10,\n"
        let rig = VPNModuleRig(bundleIDs: ["/Applications/Happ.app": "com.example.happ"])
        rig.processes.identities = identities
        let all = identities
        await rig.connections.update { $0.result = .sample(ConnectionsParser.parse(text), all) }
        // The services list (and so the providers) comes from a poll.
        await rig.poll()
        rig.module.visibilityChanged(.full)
        await rig.sampleConnections()
        let happ = try #require(rig.module.connections.rows?.first { $0.pids == [610] })
        #expect(happ.protection == .vpnClient)
        #expect(!rig.module.canDrop(happ))
        rig.module.drop(happ)
        rig.module.askDropAll()
        rig.module.confirmDropAll()
        #expect(Set(rig.cutter.cuts) == [501, 502, 800])
    }

    @Test func overheadRunningAsRootCutsNothing() async throws {
        let rig = VPNModuleRig(ownUID: 0)
        var identities = NettopFixture.identities
        for (pid, identity) in identities { identities[pid]?.uid = identity.uid.map { _ in 0 } }
        rig.processes.identities = identities
        let all = identities
        await rig.connections.update { $0.result = .sample(ConnectionsParser.parse(NettopFixture.text), all) }
        rig.module.visibilityChanged(.full)
        await rig.sampleConnections()
        let rows = try #require(rig.module.connections.rows)
        #expect(!rows.isEmpty)
        #expect(!rig.module.dropAvailable)
        for row in rows {
            #expect(!rig.module.canDrop(row))
            rig.module.drop(row)
        }
        rig.module.askDropAll()
        rig.module.confirmDropAll()
        #expect(rig.cutter.cuts.isEmpty)
    }
}

/// B and C: Drop cuts what was clicked, Drop all what was confirmed.
@MainActor
struct VPNDropSelectionTests {
    static let mailerPath = NettopFixture.identities[800]!.path!

    /// Pid 800 now runs another program, already sampled: same row id would be `pid:800`.
    static func replaced(_ rig: VPNModuleRig, path: String = mailerPath) async {
        var identities = NettopFixture.identities
        identities[800] = ProcessIdentity(uid: NettopFixture.me, path: path, start: NettopFixture.started(800, generation: 1))
        rig.processes.identities = identities
        let all = identities
        await rig.connections.update { $0.result = .sample(ConnectionsParser.parse(NettopFixture.text), all) }
        await rig.sampleConnections()
    }

    @Test func aDropOfARowWhosePidWasReusedSinceTheClickCutsNothing() async {
        let rig = await VPNConnectionDropTests.shown()
        let clicked = VPNConnectionDropTests.row(rig, "mailer")
        await Self.replaced(rig)
        // The replacement is the same row id and passes its own live check.
        #expect(VPNConnectionDropTests.row(rig, "mailer").id == clicked.id)
        rig.module.drop(clicked)
        #expect(rig.cutter.cuts.isEmpty)
        #expect(rig.module.dropFailure(for: clicked) == "Could not drop mailer")
    }

    @Test func aHelperThatAppearedAfterTheClickIsNotCut() async {
        let rig = await VPNConnectionDropTests.shown()
        var clicked = VPNConnectionDropTests.row(rig, "Browsy")
        clicked.instances.removeAll { $0.pid == 502 }
        rig.module.drop(clicked)
        #expect(rig.cutter.cuts == [501])
    }

    @Test func dropAllCutsOnlyTheAppsItAskedAbout() async {
        let rig = await VPNConnectionDropTests.shown()
        rig.module.askDropAll()
        #expect(rig.module.dropAllCount == 2)
        // mailer leaves; a new app appears, keeping the count at 2.
        var identities = NettopFixture.identities
        identities[800] = nil
        identities[810] = ProcessIdentity(uid: NettopFixture.me, path: "/opt/homebrew/bin/newcomer", start: NettopFixture.started(810))
        let text = NettopFixture.text + "newcomer.810,,10,10,\ntcp4 192.0.2.10:51300<->198.51.100.40:443,Established,10,10,\n"
        let all = identities
        await rig.connections.update { $0.result = .sample(ConnectionsParser.parse(text), all) }
        await rig.sampleConnections()
        rig.processes.identities = identities
        #expect(rig.module.dropAllCount == 2)
        rig.module.confirmDropAll()
        #expect(Set(rig.cutter.cuts) == [501, 502])
    }

    @Test func dropAllSkipsASnapshottedPidReusedBeforeTheConfirm() async {
        let rig = await VPNConnectionDropTests.shown()
        rig.module.askDropAll()
        await Self.replaced(rig)
        rig.module.confirmDropAll()
        #expect(Set(rig.cutter.cuts) == [501, 502])
    }

    @Test func dropAllSkipsAProcessThatBecameProtectedBeforeTheConfirm() async {
        let rig = await VPNConnectionDropTests.shown()
        rig.module.askDropAll()
        // Same pid and start, but it now reads as a tunnel core (exec into xray keeps the pid).
        rig.processes.identities[800]?.path = "/opt/homebrew/bin/xray"
        rig.module.confirmDropAll()
        #expect(Set(rig.cutter.cuts) == [501, 502])
    }
}

/// D: nettop names may contain commas.
struct ConnectionsParserCommaTests {
    @Test func aNameWithACommaKeepsItsOwnSockets() {
        let processes = ConnectionsParser.parse("""
        Browsy.501,,9000,700,
        tcp4 192.0.2.10:50001<->203.0.113.5:443,Established,6000,500,
        Acme, Inc.777,,100,10,
        tcp4 192.0.2.10:50002<->203.0.113.6:443,Established,100,10,
        """)
        #expect(processes.map(\.pid) == [501, 777])
        #expect(processes[0].sockets.count == 1)
        #expect(processes[1].name == "Acme, Inc")
        #expect(processes[1].sockets.count == 1)
    }

    @Test func socketsUnderAnUnparsableHeaderAreDiscarded() {
        let processes = ConnectionsParser.parse("""
        Browsy.501,,9000,700,
        tcp4 192.0.2.10:50001<->203.0.113.5:443,Established,6000,500,
        broken, header without pid,,1,1,
        tcp4 192.0.2.10:50002<->203.0.113.6:443,Established,100,10,
        mailer.800,,100,50,
        tcp4 192.0.2.10:50030<->198.51.100.20:993,Established,100,50,
        """)
        #expect(processes.map(\.pid) == [501, 800])
        #expect(processes[0].sockets.count == 1)
        #expect(processes[1].sockets.count == 1)
    }
}

/// E: our Off lasts until that service is off, however long it takes.
struct VPNOwnOffTests {
    @Test func aSlowOffIsNeverADrop() {
        var rig = VPNStateRig.incyConnected()
        rig.state.turningOff(VPNFixture.incy.id, at: rig.now)
        rig.hold([VPNFixture.incy.id: VPNFixture.connected()], for: 40)
        rig.hold([:], for: 15)
        #expect(rig.state.dropped == nil)
    }

    @Test func ourOffEndsWhenTheServiceIsGone() {
        var rig = VPNStateRig.incyConnected()
        rig.state.turningOff(VPNFixture.incy.id, at: rig.now)
        rig.advance(1)
        rig.poll([VPNFixture.incy.id: .notFound])
        // It comes back, connects, then drops: that alerts.
        rig.hold([VPNFixture.incy.id: VPNFixture.connected()], for: 2)
        rig.hold([:], for: 11)
        #expect(rig.state.dropped?.serviceID == VPNFixture.incy.id)
    }
}

/// F and G.
@MainActor
struct VPNControlSafetyTests {
    @Test func aStaleReconnectNeverStartsTheServiceDroppedLater() async throws {
        let rig = VPNModuleRig()
        await rig.set(VPNFixture.incy.id, VPNFixture.connected())
        await rig.poll(times: 2)
        await rig.set(VPNFixture.incy.id, VPNFixture.off)
        await rig.poll(times: 11)
        let old = try #require(rig.module.liveItems.first?.action)
        await rig.set(VPNFixture.happ.id, VPNFixture.connected())
        await rig.poll(times: 2)
        await rig.set(VPNFixture.happ.id, VPNFixture.off)
        await rig.poll(times: 11)
        #expect(rig.module.state.dropped?.serviceID == VPNFixture.happ.id)
        old.perform()
        await rig.module.settle()
        #expect(await rig.source.started.isEmpty)
        // The current alert's own action still works.
        try #require(rig.module.liveItems.first?.action).perform()
        await rig.module.settle()
        #expect(await rig.source.started == [VPNFixture.happ.id])
    }

    @Test func anOnQueuedAtStopNeverReachesTheSource() async {
        let rig = VPNModuleRig()
        await rig.poll()
        rig.module.turnOn(VPNFixture.incy)
        rig.module.stop()
        for _ in 0..<200 { await Task.yield() }
        #expect(await rig.source.started.isEmpty)
    }

    @Test func anOffQueuedAtStopNeverReachesTheSource() async {
        let rig = VPNModuleRig()
        await rig.set(VPNFixture.incy.id, VPNFixture.connected())
        await rig.poll()
        rig.module.turnOff()
        rig.module.stop()
        for _ in 0..<200 { await Task.yield() }
        #expect(await rig.source.stopped.isEmpty)
    }
}

/// H: the read just before a cut.
struct FinalIdentityReadTests {
    @Test func theStartTimeIsReadLastAndNoWorkingFolder() {
        final class Log: @unchecked Sendable { var calls: [String] = [] }
        let log = Log()
        let start = NettopFixture.started(4242)
        let identity = ProcessInspector.finalIdentity(of: 4242,
            bsd: { _ in log.calls.append("bsd"); return (NettopFixture.me, start) },
            path: { _ in log.calls.append("path"); return "/opt/homebrew/bin/tool" })
        #expect(log.calls == ["bsd", "path", "bsd"])
        #expect(identity == ProcessIdentity(uid: NettopFixture.me, path: "/opt/homebrew/bin/tool", start: start))
        #expect(identity.cwd == nil)
    }

    @Test func aChangeBetweenTheReadsGivesNoStart() {
        final class Turn: @unchecked Sendable { var reads = 0 }
        let turn = Turn()
        let identity = ProcessInspector.finalIdentity(of: 4242,
            bsd: { _ in
                turn.reads += 1
                return (NettopFixture.me, NettopFixture.started(4242, generation: UInt64(turn.reads)))
            },
            path: { _ in "/opt/homebrew/bin/tool" })
        #expect(identity.start == nil)
    }

    @Test func theLiveReadMatchesThisProcess() throws {
        let identity = ProcessInspector.finalIdentity(of: getpid())
        let sampled = ProcessInspector.identity(of: getpid())
        #expect(identity.uid == getuid())
        #expect(identity.cwd == nil)
        #expect(identity.path == sampled.path)
        #expect(try #require(identity.start) == sampled.start)
        #expect(ProcessInspector.finalIdentity(of: 99_999_999) == ProcessIdentity(uid: nil, path: nil))
    }
}

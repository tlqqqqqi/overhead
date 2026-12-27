import Foundation
import Testing
@testable import Overhead

/// Synthetic nettop output: invented process names, documentation address ranges
/// (192.0.2.0/24, 198.51.100.0/24, 203.0.113.0/24), the shape `nettop -L 1 -m tcp -n -x
/// -J bytes_in,bytes_out,state` prints.
enum NettopFixture {
    static let text = """
    ,state,bytes_in,bytes_out,
    Browsy.501,,9000,700,
    tcp4 192.0.2.10:50001<->203.0.113.5:443,Established,6000,500,
    tcp4 192.0.2.10:50002<->203.0.113.6:443,Established,3000,200,
    tcp4 192.0.2.10:50003<->203.0.113.7:443,TimeWait,100,10,
    Browsy Helper.502,,4000,400,
    tcp6 2001:db8::1.50010<->2001:db8::2.443,Established,4000,400,
    listener.d.88,,0,0,
    tcp4 *:5000<->*:*,Listen,,,
    rootd.90,,800,80,
    tcp4 192.0.2.10:50020<->198.51.100.9:443,Established,800,80,
    PacketTunnelPro.700,,5000,5000,
    tcp4 127.0.0.1:10808<->127.0.0.1:49490,Established,2500,2500,
    tcp4 127.0.0.1:49490<->127.0.0.1:10808,Established,2500,2500,
    mailer.800,,100,50,
    tcp4 192.0.2.10:50030<->198.51.100.20:993,Established,100,50,

    """

    static let me: uid_t = 501
    static let ownPID: Int32 = 900
    static let bundleIDs = ["/Applications/Browsy.app": "com.example.browsy"]

    static let identities: [Int32: ProcessIdentity] = [
        501: ProcessIdentity(uid: me, path: "/Applications/Browsy.app/Contents/MacOS/Browsy", start: started(501)),
        502: ProcessIdentity(uid: me, path: "/Applications/Browsy.app/Contents/Frameworks/Browsy Helper.app/Contents/MacOS/Browsy Helper",
                             start: started(502)),
        88: ProcessIdentity(uid: me, path: "/usr/libexec/listener.d", start: started(88)),
        90: ProcessIdentity(uid: 0, path: "/usr/libexec/rootd", start: started(90)),
        700: ProcessIdentity(uid: me, path: "/Applications/Tunnel.app/Contents/PlugIns/PacketTunnelProvider.appex/Contents/MacOS/PacketTunnelProvider",
                             start: started(700)),
        800: ProcessIdentity(uid: me, path: "/opt/homebrew/bin/mailer", start: started(800)),
    ]

    /// A start time per fixture pid; a reused pid gets another one.
    static func started(_ pid: Int32, generation: UInt64 = 0) -> ProcessStart {
        ProcessStart(seconds: 1_700_000_000 + UInt64(pid) + generation * 1_000_000, microseconds: 250)
    }

    /// The same sockets with every established counter moved by `scale` (bytes in) and a
    /// tenth of it (bytes out).
    static func grown(by delta: UInt64) -> [NettopProcess] {
        ConnectionsParser.parse(text).map { process in
            var process = process
            process.sockets = process.sockets.map { socket in
                var socket = socket
                if socket.state == "Established" {
                    socket.bytesIn += delta
                    socket.bytesOut += delta / 10
                }
                return socket
            }
            return process
        }
    }
}

struct ConnectionsParserTests {
    @Test func processRowsCarryTheirSockets() {
        let processes = ConnectionsParser.parse(NettopFixture.text)
        #expect(processes.map(\.pid) == [501, 502, 88, 90, 700, 800])
        #expect(processes[1].name == "Browsy Helper")
        #expect(processes[2].name == "listener.d")
        let browsy = processes[0]
        #expect(browsy.name == "Browsy")
        #expect(browsy.sockets.count == 3)
        #expect(browsy.sockets[0] == NettopSocket(endpoint: "tcp4 192.0.2.10:50001<->203.0.113.5:443", state: "Established",
                                                  bytesIn: 6000, bytesOut: 500))
        #expect(browsy.sockets[2].state == "TimeWait")
    }

    @Test func emptyCountersReadZeroAndJunkIsSkipped() {
        let processes = ConnectionsParser.parse("""
        garbage line
        ,state,bytes_in,bytes_out,
        tcp4 192.0.2.1:1<->192.0.2.2:2,Established,5,5,
        idle.42,,0,0,
        tcp4 *:5000<->*:*,Listen,,,
        nopid,,1,1,
        """)
        // A socket before any process row has no owner; a row without a pid is not a process.
        #expect(processes.count == 1)
        #expect(processes[0].pid == 42)
        #expect(processes[0].sockets == [NettopSocket(endpoint: "tcp4 *:5000<->*:*", state: "Listen", bytesIn: 0, bytesOut: 0)])
        #expect(ConnectionsParser.parse("").isEmpty)
    }
}

struct ConnectionsGroupingTests {
    @Test func helpersJoinTheirOutermostAppAndExtensionsStandAlone() {
        let browsy = ConnectionGroup(pid: 501, nettopName: "Browsy", path: NettopFixture.identities[501]?.path, ownPID: 1)
        let helper = ConnectionGroup(pid: 502, nettopName: "Browsy Helper", path: NettopFixture.identities[502]?.path, ownPID: 1)
        #expect(browsy.key == helper.key)
        #expect(helper.name == "Browsy")
        #expect(helper.bundlePath == "/Applications/Browsy.app")
        #expect(!helper.isTunnel)

        let tunnel = ConnectionGroup(pid: 700, nettopName: "PacketTunnelPro", path: NettopFixture.identities[700]?.path, ownPID: 1)
        #expect(tunnel.isTunnel)
        #expect(tunnel.name == "Tunnel extension")
        #expect(tunnel.bundlePath == "/Applications/Tunnel.app/Contents/PlugIns/PacketTunnelProvider.appex")

        let tool = ConnectionGroup(pid: 800, nettopName: "mailer", path: "/opt/homebrew/bin/mailer", ownPID: 1)
        #expect(tool.name == "mailer")
        #expect(tool.bundlePath == nil)
        let unknown = ConnectionGroup(pid: 801, nettopName: "mailer", path: nil, ownPID: 1)
        #expect(unknown.key != tool.key)

        let own = ConnectionGroup(pid: 1, nettopName: "Overhead", path: "/Users/x/Applications/Overhead.app/Contents/MacOS/Overhead", ownPID: 1)
        #expect(own.isOwn)
    }

    @Test func groupsCarryTheSharedDisplayNameAndIcon() {
        let helper = ConnectionGroup(pid: 502, nettopName: "Browsy Helper", path: NettopFixture.identities[502]?.path, ownPID: 1)
        #expect(helper.icon == .bundle("/Applications/Browsy.app"))
        let tunnel = ConnectionGroup(pid: 700, nettopName: "PacketTunnelPro", path: NettopFixture.identities[700]?.path, ownPID: 1)
        #expect(tunnel.icon == .bundle("/Applications/Tunnel.app"))
        #expect(ConnectionGroup(pid: 800, nettopName: "mailer", path: "/opt/homebrew/bin/mailer", ownPID: 1).icon == .terminal)
    }

    @Test func eachClaudeCodeSessionIsItsOwnRowNamedAfterItsFolder() {
        let path = "/Users/x/.local/share/claude/versions/2.1.337"
        let one = ConnectionGroup(pid: 610, nettopName: "2.1.337", path: path, cwd: "/Users/x/Projects/Overhead", ownPID: 1)
        let two = ConnectionGroup(pid: 611, nettopName: "2.1.337", path: path, cwd: "/Users/x/Projects/Atlas", ownPID: 1)
        #expect(one.name == "Claude Code \u{00B7} Overhead")
        #expect(two.name == "Claude Code \u{00B7} Atlas")
        #expect(one.key != two.key)
        #expect(one.icon == .logo(ProviderLogo(.claude).assetName, template: false))
        #expect(one.bundlePath == nil && !one.isTunnel)
    }
}

/// Drives `ConnectionsState` with a manual clock, the way the module does.
struct ConnectionsRig {
    var state = ConnectionsState(ownUID: NettopFixture.me, rules: ProtectionFixture.rules())
    var now: TimeInterval = 100

    mutating func apply(_ processes: [NettopProcess], after seconds: TimeInterval = 2,
                        identities: [Int32: ProcessIdentity] = NettopFixture.identities) {
        now += seconds
        state.apply(.sample(processes, identities), at: now)
    }

    func row(_ name: String) -> ConnectionRow? { state.rows?.first { $0.name == name } }
}

struct ConnectionsStateTests {
    @Test func loadingUntilTheFirstSample() {
        let rig = ConnectionsRig()
        #expect(rig.state.rows == nil)
        #expect(!rig.state.failed)
    }

    @Test func ownEstablishedSocketsOnlyGroupedPerApp() throws {
        var rig = ConnectionsRig()
        rig.apply(ConnectionsParser.parse(NettopFixture.text))
        let rows = try #require(rig.state.rows)
        // rootd is another user's; listener.d has no established socket.
        #expect(Set(rows.map(\.name)) == ["Browsy", "Tunnel extension", "mailer"])
        let browsy = try #require(rig.row("Browsy"))
        #expect(browsy.connections == 3)
        #expect(browsy.pids == [501, 502])
        // One sample: no speed yet.
        #expect(browsy.down == nil && browsy.up == nil)
        #expect(rig.row("Tunnel extension")?.isTunnel == true)
        #expect(browsy.icon == .bundle("/Applications/Browsy.app"))
        #expect(rig.row("mailer")?.icon == .terminal)
    }

    @Test func theWorkingFolderNamesACommandLineAgent() throws {
        var rig = ConnectionsRig()
        var identities = NettopFixture.identities
        identities[800] = ProcessIdentity(uid: NettopFixture.me, path: "/Users/x/.local/share/claude/versions/2.1.337",
                                          cwd: "/Users/x/Projects/Overhead")
        rig.apply(ConnectionsParser.parse(NettopFixture.text), identities: identities)
        let claude = try #require(rig.row("Claude Code \u{00B7} Overhead"))
        #expect(claude.icon == .logo(ProviderLogo(.claude).assetName, template: false))
    }

    @Test func processesWithoutAKnownOwnerAreLeftOut() {
        var rig = ConnectionsRig()
        var identities = NettopFixture.identities
        identities[800] = nil
        identities[700] = ProcessIdentity(uid: nil, path: nil)
        rig.apply(ConnectionsParser.parse(NettopFixture.text), identities: identities)
        #expect(rig.state.rows?.map(\.name) == ["Browsy"])
    }

    @Test func eachDroppableProcessCarriesItsSampledInstance() throws {
        var rig = ConnectionsRig()
        rig.apply(ConnectionsParser.parse(NettopFixture.text))
        let browsy = try #require(rig.row("Browsy"))
        #expect(browsy.instances.map(\.pid) == [501, 502])
        #expect(browsy.instances.first?.start == NettopFixture.started(501))
        #expect(browsy.instances.first?.path == NettopFixture.identities[501]?.path)
        // A tunnel extension is never a cut candidate.
        #expect(rig.row("Tunnel extension")?.instances.isEmpty == true)
    }

    @Test func anUnreadablePathKeepsTheRowButNoCutCandidate() throws {
        var rig = ConnectionsRig()
        var identities = NettopFixture.identities
        identities[800] = ProcessIdentity(uid: NettopFixture.me, path: nil, start: NettopFixture.started(800))
        rig.apply(ConnectionsParser.parse(NettopFixture.text), identities: identities)
        let row = try #require(rig.state.rows?.first { $0.pids == [800] })
        #expect(row.instances.isEmpty)
        #expect(DropPlan.targets([row], ownPID: NettopFixture.ownPID).isEmpty)
    }

    @Test func anUnreadableStartTimeLeavesNoCutCandidate() throws {
        var rig = ConnectionsRig()
        var identities = NettopFixture.identities
        identities[800]?.start = nil
        rig.apply(ConnectionsParser.parse(NettopFixture.text), identities: identities)
        #expect(rig.row("mailer")?.instances.isEmpty == true)
    }

    @Test func speedFromTwoSamplesPerApp() throws {
        var rig = ConnectionsRig()
        rig.apply(ConnectionsParser.parse(NettopFixture.text))
        rig.apply(NettopFixture.grown(by: 1_000), after: 2)
        let browsy = try #require(rig.row("Browsy"))
        // Three established sockets, each 1000 in and 100 out over 2 s.
        #expect(browsy.down == 1_500)
        #expect(browsy.up == 150)
        #expect(rig.row("mailer")?.down == 500)
    }

    @Test func aCounterGoingDownCountsNothingForThatSocket() throws {
        var rig = ConnectionsRig()
        rig.apply(ConnectionsParser.parse(NettopFixture.text))
        var next = NettopFixture.grown(by: 1_000)
        next[0].sockets[0].bytesIn = 10
        next[0].sockets[0].bytesOut = 10
        rig.apply(next, after: 2)
        let browsy = try #require(rig.row("Browsy"))
        #expect(browsy.down == 1_000)
        #expect(browsy.up == 100)
    }

    @Test func aNewSocketCountsItsWholeTraffic() throws {
        var rig = ConnectionsRig()
        rig.apply(ConnectionsParser.parse(NettopFixture.text))
        var next = ConnectionsParser.parse(NettopFixture.text)
        next[5].sockets.append(NettopSocket(endpoint: "tcp4 192.0.2.10:50031<->198.51.100.21:443", state: "Established",
                                            bytesIn: 4_000, bytesOut: 400))
        rig.apply(next, after: 2)
        let mailer = try #require(rig.row("mailer"))
        #expect(mailer.connections == 2)
        #expect(mailer.down == 2_000)
        #expect(mailer.up == 200)
    }

    @Test func aGapOrNoElapsedTimeGivesNoSpeed() {
        var rig = ConnectionsRig()
        rig.apply(ConnectionsParser.parse(NettopFixture.text))
        rig.apply(NettopFixture.grown(by: 1_000), after: 6)
        #expect(rig.row("Browsy")?.down == nil)
        rig.apply(NettopFixture.grown(by: 2_000), after: 0)
        #expect(rig.row("Browsy")?.down == nil)
        rig.apply(NettopFixture.grown(by: 3_000), after: 2)
        #expect(rig.row("Browsy")?.down == 1_500)
    }

    @Test func aFailedReadKeepsTheRowsAndBreaksTheSpeedChain() {
        var rig = ConnectionsRig()
        rig.apply(ConnectionsParser.parse(NettopFixture.text))
        rig.now += 2
        rig.state.apply(.failed, at: rig.now)
        #expect(rig.state.failed)
        #expect(rig.state.rows?.count == 3)
        rig.apply(NettopFixture.grown(by: 1_000), after: 2)
        #expect(!rig.state.failed)
        #expect(rig.row("Browsy")?.down == nil)
    }

    @Test func sortedByTrafficThenConnectionsThenName() throws {
        var rig = ConnectionsRig()
        rig.apply(ConnectionsParser.parse(NettopFixture.text))
        // Without speeds: by connection count (Browsy 3, tunnel 2, mailer 1).
        #expect(rig.state.rows?.map(\.name) == ["Browsy", "Tunnel extension", "mailer"])
        var next = ConnectionsParser.parse(NettopFixture.text)
        next[5].sockets[0].bytesIn += 50_000
        rig.apply(next, after: 2)
        #expect(rig.state.rows?.map(\.name) == ["mailer", "Browsy", "Tunnel extension"])
    }

    @Test func theOwnProcessIsMarked() throws {
        var rig = ConnectionsRig()
        var identities = NettopFixture.identities
        identities[NettopFixture.ownPID] = ProcessIdentity(uid: NettopFixture.me, path: "/Applications/Overhead.app/Contents/MacOS/Overhead")
        let processes = ConnectionsParser.parse(NettopFixture.text + """
        Overhead.900,,10,10,
        tcp4 192.0.2.10:50040<->198.51.100.30:443,Established,10,10,

        """)
        rig.apply(processes, identities: identities)
        #expect(rig.row("Overhead")?.protection == .own)
        #expect(rig.row("Browsy")?.protection == nil)
    }
}

/// The list shows every app, scrolling like the CPU detail's Top processes; no
/// "+N more" line.
@MainActor
struct ConnectionsListTests {
    @Test func everyAppIsListedEvenPastTheVisibleHeight() async {
        let rig = await VPNRenderStates.onWithTraffic()
        let rows = rig.module.connections.rows ?? []
        // More rows than the tab's height holds.
        #expect(CGFloat(rows.count) * VPNConnectionsList.rowHeight > VPNLayout.content().height)
        #expect(VPNConnectionsList(module: rig.module).listedRows == rows)
    }
}

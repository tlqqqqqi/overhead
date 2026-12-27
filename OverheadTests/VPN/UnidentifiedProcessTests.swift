import Foundation
import Testing
@testable import Overhead

/// Drop all leaves out what Overhead cannot identify; the row's own Drop still works.
struct UnidentifiedRulesTests {
    static let helper = "/Users/x/Library/Application Support/Client/helper"

    static func rules(teams: [String: String] = [:], clientTeams: Set<String> = ["TEAMVPN"],
                      unknownTeam: Bool = false) -> ProtectionRules {
        ProtectionRules(ownPID: 900, ownBundlePath: nil, providers: ["com.example.vpn"],
                        clientTeams: clientTeams, clientTeamUnknown: unknownTeam,
                        bundleID: { ["/Applications/Known.app": "com.example.known"][$0] }, signingTeam: { teams[$0] })
    }

    static func reason(_ rules: ProtectionRules, _ path: String) -> ProtectionReason? {
        rules.reason(pid: 4242, uid: 501, path: path)
    }

    @Test func aLooseHelperSignedByAClientsTeamIsTheClient() {
        let rules = Self.rules(teams: [Self.helper: "TEAMVPN", "/opt/tools/other": "TEAMX"])
        #expect(Self.reason(rules, Self.helper) == .vpnClient)
        #expect(Self.reason(rules, "/opt/tools/other") == nil)
        #expect(!rules.isUnidentified(path: "/opt/tools/other"))
    }

    @Test func anAppWithoutAReadableIdentifierIsUnidentified() {
        let rules = Self.rules()
        #expect(rules.isUnidentified(path: "/Applications/Broken.app/Contents/MacOS/Broken"))
        #expect(!rules.isUnidentified(path: "/Applications/Known.app/Contents/MacOS/Known"))
        // Not protected: its own Drop stays.
        #expect(Self.reason(rules, "/Applications/Broken.app/Contents/MacOS/Broken") == nil)
    }

    @Test func anotherAppOfAClientsTeamIsLeftOutButNotProtected() {
        let rules = Self.rules(teams: ["/Applications/Known.app": "TEAMVPN"])
        #expect(rules.isUnidentified(path: "/Applications/Known.app/Contents/MacOS/Known"))
        #expect(Self.reason(rules, "/Applications/Known.app/Contents/MacOS/Known") == nil)
    }

    @Test func anUnsignedProcessInALibraryFolderIsUnidentifiedACommandLineToolIsNot() {
        let rules = Self.rules()
        #expect(rules.isUnidentified(path: Self.helper))
        #expect(rules.isUnidentified(path: "/Library/PrivilegedHelperTools/com.example.helper"))
        #expect(!rules.isUnidentified(path: "/opt/homebrew/bin/mailer"))
    }

    @Test func aSignedHelperIsUnidentifiedWhileAClientsTeamIsUnknown() {
        let teams = [Self.helper: "TEAMX"]
        #expect(!Self.rules(teams: teams).isUnidentified(path: Self.helper))
        #expect(Self.rules(teams: teams, unknownTeam: true).isUnidentified(path: Self.helper))
    }

    @Test func anUnsignedAppInALibraryFolderIsUnidentified() {
        let app = "/Users/x/Library/Application Support/Client/Part.app"
        let rules = ProtectionRules(ownPID: 900, ownBundlePath: nil, bundleID: { _ in "com.example.part" })
        #expect(rules.isUnidentified(path: app + "/Contents/MacOS/Part"))
        #expect(!rules.isUnidentified(path: "/Applications/Part.app/Contents/MacOS/Part"))
    }

    @Test(arguments: ["verge-mihomo", "sing-box-1.11", "xray-darwin-arm64", "clash_core", "verge-mihomo-alpha"])
    func aRenamedCoreIsStillACore(name: String) {
        #expect(Self.reason(Self.rules(), "/opt/tools/\(name)") == .vpnCore)
    }

    @Test func aNameThatOnlyContainsACoresNameIsNot() {
        #expect(Self.reason(Self.rules(), "/opt/tools/clasher") == nil)
        #expect(Self.reason(Self.rules(), "/opt/tools/natively") == nil)
    }

    /// INCY's own layout: an iPhone app has a flat bundle.
    @Test func anIPhoneAppsIdentifierIsReadFromItsFlatBundle() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("overhead-flat-\(UUID().uuidString)")
        let app = root.appendingPathComponent("Wrapper/incy.app")
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        #expect((["CFBundleIdentifier": "llc.itdev.incy"] as NSDictionary)
            .write(to: app.appendingPathComponent("Info.plist"), atomically: true))
        let reader = BundleIdentifiers()
        let rules = ProtectionRules(ownPID: 900, ownBundlePath: nil, providers: [VPNService.incyProvider],
                                    bundleID: { reader.identifier(ofApp: $0) })
        #expect(Self.reason(rules, app.path + "/incy") == .vpnClient)
    }

    /// INCY as installed: a folder with only a link to the real app inside. Its team was missed
    /// once, which turned Drop all off whenever it was connected.
    @Test func anInstalledIPhoneAppsTeamIsRead() throws {
        let app = FileManager.default.temporaryDirectory.appendingPathComponent("overhead-wrap-\(UUID().uuidString).app")
        try FileManager.default.createDirectory(at: app.appendingPathComponent("Wrapper"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: app) }
        let teams = SigningTeams(read: { _ in .init(team: "TEAMVPN") })
        #expect(teams.team(of: app.path) == "TEAMVPN")
    }

    static let hasINCY = FileManager.default.fileExists(atPath: "/Applications/INCY.app")

    @Test(.enabled(if: hasINCY)) func theRealINCYHasATeam() {
        #expect(SigningTeams().team(ofClient: VPNService.incyProvider) != nil)
    }

    @Test func aTeamIsReadAgainAfterAFailureAndKeptWhenTheFileGoes() throws {
        final class Script: @unchecked Sendable { var answers: [SigningTeams.Answer?] = [nil, .init(team: "TEAMVPN")] }
        let script = Script()
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("overhead-team-\(UUID().uuidString)")
        try Data("x".utf8).write(to: file)
        let teams = SigningTeams(read: { _ in script.answers.removeFirst() })
        #expect(teams.team(of: file.path) == nil)
        #expect(teams.team(of: file.path) == "TEAMVPN")
        try FileManager.default.removeItem(at: file)
        #expect(teams.team(of: file.path) == "TEAMVPN")
    }

    /// The real reader: Apple's tools carry no team, an ad-hoc or missing file neither.
    @Test func theSigningTeamOfAnUnsignedOrMissingFileIsNil() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("overhead-unsigned-\(UUID().uuidString)")
        try Data("x".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let teams = SigningTeams()
        #expect(teams.team(of: file.path) == nil)
        #expect(teams.team(of: file.path + "-missing") == nil)
    }
}

@MainActor
struct UnidentifiedDropAllTests {
    static let helper = UnidentifiedRulesTests.helper

    /// The fixture's apps and a loose, unsigned helper (pid 820), the services listed.
    static func shown(clientTeams: [String: String] = [:], provider: String? = "com.example.happ",
                      builtIn: Bool = false, connected: Bool = false, polled: Bool = true) async -> VPNModuleRig {
        var identities = NettopFixture.identities
        identities[820] = ProcessIdentity(uid: NettopFixture.me, path: helper, start: NettopFixture.started(820))
        let rig = VPNModuleRig(clientTeams: clientTeams)
        rig.processes.identities = identities
        let all = identities
        let text = NettopFixture.text + "helper.820,,10,10,\ntcp4 192.0.2.10:51400<->198.51.100.40:443,Established,10,10,\n"
        await rig.connections.update { $0.result = .sample(ConnectionsParser.parse(text), all) }
        let service = VPNService(id: "S", name: "Some VPN", provider: provider, enabled: true, isBuiltIn: builtIn)
        await rig.source.update { $0.list = .services([service]) }
        await rig.set("S", connected ? VPNFixture.connected() : VPNFixture.off)
        if polled { await rig.poll() }
        rig.module.visibilityChanged(.full)
        await rig.sampleConnections()
        return rig
    }

    @Test func dropAllLeavesTheUnidentifiedOutAndItsOwnDropCutsIt() async throws {
        let rig = await Self.shown()
        let row = try #require(rig.module.connections.rows?.first { $0.pids == [820] })
        #expect(row.isUnidentified)
        #expect(rig.module.canDrop(row))
        #expect(rig.module.dropAllCount == 2)
        rig.module.askDropAll()
        rig.module.confirmDropAll()
        #expect(Set(rig.cutter.cuts) == [501, 502, 800])
        rig.module.drop(row)
        #expect(rig.cutter.cuts.last == 820)
    }

    @Test func aProcessThatBecameUnidentifiedBeforeTheConfirmIsNotCut() async {
        let rig = await Self.shown()
        rig.module.askDropAll()
        rig.processes.identities[800]?.path = Self.helper
        rig.module.confirmDropAll()
        #expect(Set(rig.cutter.cuts) == [501, 502])
    }

    @Test func aConnectedVPNWithoutAClientTurnsDropAllOff() async throws {
        let rig = await Self.shown(provider: nil, connected: true)
        #expect(rig.module.dropAllBlocked)
        rig.module.askDropAll()
        #expect(!rig.module.dropAllConfirm)
        let mailer = try #require(rig.module.connections.rows?.first { $0.pids == [800] })
        rig.module.drop(mailer)
        #expect(rig.cutter.cuts == [800])
    }

    @Test func aClientlessVPNThatConnectsDuringTheConfirmStopsTheCut() async {
        let rig = await Self.shown(provider: nil)
        #expect(!rig.module.dropAllBlocked)
        rig.module.askDropAll()
        #expect(rig.module.dropAllConfirm)
        await rig.set("S", VPNFixture.connected())
        await rig.poll()
        rig.module.confirmDropAll()
        #expect(rig.cutter.cuts.isEmpty)
    }

    @Test func aConnectedVPNWhoseAppCannotBeFoundTurnsDropAllOff() async {
        let unknown = await Self.shown(connected: true)
        #expect(unknown.module.dropAllBlocked)
        let known = await Self.shown(clientTeams: ["com.example.happ": "TEAMVPN"], connected: true)
        #expect(!known.module.dropAllBlocked)
        known.module.askDropAll()
        #expect(known.module.dropAllConfirm)
    }

    @Test func aStatusThatCannotBeReadStopsTheCut() async {
        let rig = await Self.shown(clientTeams: ["com.example.happ": "TEAMVPN"])
        rig.module.askDropAll()
        await rig.set("S", .failed)
        await rig.poll()
        #expect(!rig.module.dropAllConfirm)
        rig.module.confirmDropAll()
        #expect(rig.cutter.cuts.isEmpty)
    }

    @Test func askingReadsTheVPNListAgain() async {
        let rig = await Self.shown()
        let before = await rig.source.listCalls
        rig.module.askDropAll()
        await rig.module.settle()
        #expect(await rig.source.listCalls == before + 1)
    }

    @Test func aBuiltInVPNNeedsNoClient() async {
        let rig = await Self.shown(provider: nil, builtIn: true, connected: true)
        #expect(!rig.module.dropAllBlocked)
    }

    @Test func dropAllWaitsUntilTheVPNServicesWereRead() async {
        let rig = await Self.shown(polled: false)
        #expect(rig.module.dropAllCount == 0)
        rig.module.askDropAll()
        #expect(!rig.module.dropAllConfirm)
    }
}

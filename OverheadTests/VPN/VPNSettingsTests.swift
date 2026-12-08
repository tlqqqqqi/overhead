import Foundation
import Testing
@testable import Overhead

/// Connection (VPN) in Settings: the drop alert's shoulder and its peek are notices;
/// not in use, nothing is polled; resuming takes a new baseline, so a drop that happened while
/// paused never alerts. The last used service stays session data outside the document.
@MainActor
struct VPNSettingsTests {
    private let incy = VPNFixture.incy

    @Test func itDeclaresTheDropShoulderAndItsPeek() {
        let notices = VPNModuleRig().module.notices
        #expect(notices.map(\.id) == ["vpn.dropped", "vpn.dropped.peek"])
        #expect(notices.map(\.kind) == [.live, .peek])
        #expect(notices.allSatisfy { $0.defaultOn })
    }

    @Test func theDropItemCarriesBothNotices() async throws {
        let rig = VPNModuleRig()
        await rig.set(incy.id, VPNFixture.connected())
        await rig.poll(times: 2)
        await rig.set(incy.id, VPNFixture.off)
        await rig.poll(times: 11)
        let item = try #require(rig.module.liveItems.first)
        #expect(item.notice == "vpn.dropped")
        #expect(item.peek?.notice == "vpn.dropped.peek")
    }

    @Test func notInUseReadsNothing() async {
        let rig = VPNModuleRig()
        await rig.set(incy.id, VPNFixture.connected())
        await rig.poll()
        rig.module.usageChanged(false)
        await rig.source.clearLog()
        await rig.poll(times: 3)
        #expect(await rig.source.reads.isEmpty)
        #expect(await rig.source.listCalls == 0)
    }

    @Test func aDropWhilePausedDoesNotAlertOnResume() async {
        let rig = VPNModuleRig()
        await rig.set(incy.id, VPNFixture.connected())
        await rig.poll(times: 2)
        rig.module.usageChanged(false)
        await rig.set(incy.id, VPNFixture.off)
        rig.module.usageChanged(true)
        rig.module.usageChanged(true)
        await rig.poll(times: 15)
        #expect(rig.module.liveItems.isEmpty)
        #expect(rig.shell.peeks.isEmpty)
    }

    @Test func aDropAfterResumingStillAlerts() async {
        let rig = VPNModuleRig()
        rig.module.usageChanged(false)
        rig.module.usageChanged(true)
        await rig.set(incy.id, VPNFixture.connected())
        await rig.poll(times: 2)
        await rig.set(incy.id, VPNFixture.off)
        await rig.poll(times: 11)
        #expect(rig.module.liveItems.count == 1)
    }

    @Test func theLastServiceStaysOutOfTheSettingsDocument() async {
        let rig = VPNModuleRig()
        let shell = SettingsRecorder()
        rig.module.attach(shell.context)
        await rig.poll()
        rig.module.choose(VPNFixture.happ)
        #expect(shell.settings.document.values.isEmpty)
        #expect(rig.defaults.string(forKey: VPNModule.Keys.lastService) == VPNFixture.happ.id)
    }

    @Test func itHasASettingsPage() {
        #expect(VPNModuleRig().module.settingsContent != nil)
    }
}

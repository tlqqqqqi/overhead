import Foundation
import Testing
@testable import Overhead

/// The Overall speed chart keeps its two-minute window across a relaunch. Samples are
/// stored on the wall clock (the module's clock is uptime, which restarts on a reboot) and
/// laid back on the module's clock at load, joined to the live line with no gap.
struct SpeedHistoryArchiveTests {
    private let wall = Date(timeIntervalSince1970: 1_800_000_000)

    private func history(times: ClosedRange<Int>) -> VPNSpeedHistory {
        var history = VPNSpeedHistory()
        for time in times {
            let tunnel = time.isMultiple(of: 2) ? VPNSpeed(down: 50, up: 5) : nil
            history.record(total: VPNSpeed(down: Double(time) * 10, up: Double(time)), tunnel: tunnel, at: TimeInterval(time))
        }
        return history
    }

    @Test func samplesAreStoredOnTheWallClock() {
        let archive = SpeedHistoryArchive(history(times: 100...110), now: 110, wallNow: wall)
        #expect(archive.samples.count == 11)
        #expect(archive.samples.last?.wall == wall.timeIntervalSince1970)
        #expect(archive.samples.first?.wall == wall.timeIntervalSince1970 - 10)
        #expect(archive.samples.first?.tunnelDown == 50)
        #expect(archive.samples[1].tunnelDown == nil)
    }

    @Test func aRelaunchAfterARebootLaysThemOnTheNewClock() {
        let archive = SpeedHistoryArchive(history(times: 100...110), now: 110, wallNow: wall)
        // Rebooted: uptime is 5 s, 30 s of wall time passed since the save.
        let restored = archive.restored(now: 5, wallNow: wall.addingTimeInterval(30))
        #expect(restored.count == 11)
        #expect(restored.last == VPNSpeedHistory.Sample(time: 5, down: 1_100, up: 110, tunnelDown: 50, tunnelUp: 5))
        #expect(restored.first?.time == -5)
    }

    @Test func samplesOlderThanTheWindowAreDropped() {
        let archive = SpeedHistoryArchive(history(times: 100...110), now: 110, wallNow: wall)
        let restored = archive.restored(now: 500, wallNow: wall.addingTimeInterval(115))
        // Ages 115...120 stay; 121 and older are gone; the newest lands just before now.
        #expect(restored.map(\.time) == [495, 496, 497, 498, 499, 500])
        #expect(archive.restored(now: 500, wallNow: wall.addingTimeInterval(500)).isEmpty)
    }

    @Test func samplesFromTheFutureAreDropped() {
        // The wall clock went back since the save: nothing claims to be newer than now.
        let archive = SpeedHistoryArchive(history(times: 100...110), now: 110, wallNow: wall)
        let restored = archive.restored(now: 10, wallNow: wall.addingTimeInterval(-5))
        #expect(restored.map(\.time) == [5, 6, 7, 8, 9, 10])
    }

    @Test func theTimeTheAppWasClosedLeavesNoGapInTheChart() {
        let archive = SpeedHistoryArchive(history(times: 100...110), now: 110, wallNow: wall)
        var chart = VPNSpeedHistory()
        chart.restore(archive.restored(now: 1_000, wallNow: wall.addingTimeInterval(20)))
        chart.record(VPNSpeed(down: 1, up: 1), at: 1_002)
        chart.record(VPNSpeed(down: 2, up: 2), at: 1_003)
        let lines = SpeedGraphGeometry.lines(chart, now: 1_003, size: CGSize(width: 120, height: 50),
                                             maxValue: 2_000, value: \.down)
        #expect(lines.map(\.count) == [13])
    }

    @Test func restoredSamplesGoUnderLiveOnesRecordedFirst() {
        var chart = VPNSpeedHistory()
        chart.record(VPNSpeed(down: 7, up: 7), at: 50)
        chart.restore([VPNSpeedHistory.Sample(time: 30, down: 1, up: 1),
                       VPNSpeedHistory.Sample(time: 50, down: 2, up: 2),
                       VPNSpeedHistory.Sample(time: 60, down: 3, up: 3)])
        #expect(chart.samples.map(\.time) == [19, 39, 49, 50])
        #expect(chart.samples.last?.down == 7)
    }
}

struct SpeedHistoryStoreTests {
    private func temporaryURL() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("overhead-speed-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent("speed-history.json")
    }

    @Test func savesAndLoads() async {
        let url = temporaryURL()
        let store = SpeedHistoryStore(url: url)
        let archive = SpeedHistoryArchive(samples: [
            .init(wall: 10, down: 1, up: 2),
            .init(wall: 11, down: 3, up: 4, tunnelDown: 1, tunnelUp: 1),
        ])
        #expect(await store.save(archive))
        #expect(await store.load() == archive)
        try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
    }

    @Test func aMissingFileLoadsEmpty() async {
        #expect(await SpeedHistoryStore(url: temporaryURL()).load().samples.isEmpty)
    }

    @Test func aBadFileLoadsEmptyAndIsRemoved() async throws {
        let url = temporaryURL()
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: url)
        #expect(await SpeedHistoryStore(url: url).load().samples.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: url.path))
        try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
    }

    @Test func anOversizedFileLoadsEmpty() async throws {
        let url = temporaryURL()
        let store = SpeedHistoryStore(url: url, maxBytes: 64)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 32, count: 65).write(to: url)
        #expect(await store.load().samples.isEmpty)
        try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
    }

    @Test func theDefaultFileSitsBesideTheSystemHistory() {
        #expect(SpeedHistoryStore.defaultURL().deletingLastPathComponent() == HistoryStore.defaultURL().deletingLastPathComponent())
        #expect(SpeedHistoryStore.defaultURL().lastPathComponent == "speed-history.json")
    }
}

@MainActor
struct SpeedHistoryModuleTests {
    private func temporaryURL() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("overhead-speed-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent("speed-history.json")
    }

    @Test func attachJoinsTheStoredWindowToTheLiveLine() async {
        let url = temporaryURL()
        let wall = VPNModuleRig.wallNow.timeIntervalSince1970
        let stored = SpeedHistoryArchive(samples: (0..<5).map {
            .init(wall: wall - 40 + Double($0), down: 1_000, up: 100)
        })
        #expect(await SpeedHistoryStore(url: url).save(stored))
        let rig = VPNModuleRig(speedStore: SpeedHistoryStore(url: url))
        await rig.module.restoreSpeedHistory()
        // The shell clock reads 100: the newest stored second lands on it, the closed time gone.
        #expect(rig.module.history.samples.map(\.time) == [96, 97, 98, 99, 100])
        for step in 0..<3 {
            rig.traffic.set(en0: (UInt64(step) * 2_000, UInt64(step) * 200))
            await rig.sampleTraffic()
        }
        #expect(rig.module.history.samples.map(\.time) == [96, 97, 98, 99, 100, 102, 103])
        try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
    }

    @Test func theWindowIsSavedEveryMinuteAndOnDemand() async {
        let url = temporaryURL()
        let store = SpeedHistoryStore(url: url)
        let rig = VPNModuleRig(speedStore: store)
        await rig.module.restoreSpeedHistory()
        for step in 0..<3 {
            rig.traffic.set(en0: (UInt64(step) * 2_000, UInt64(step) * 200))
            await rig.sampleTraffic()
        }
        #expect(await store.load().samples.isEmpty)
        rig.traffic.set(en0: (8_000, 800))
        await rig.sampleTraffic(after: VPNModule.speedSaveInterval)
        // A minute later the meter's gap reads as a new baseline, but the save is due.
        #expect(await store.load().samples.count == 2)
        rig.traffic.set(en0: (10_000, 1_000))
        await rig.sampleTraffic()
        await rig.module.persistSpeedHistory()
        let saved = await store.load()
        #expect(saved.samples.count == 3)
        #expect(saved.samples.last?.wall == VPNModuleRig.wallNow.timeIntervalSince1970)
        try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
    }

    @Test func theTabAndWidgetAreCalledConnection() {
        let rig = VPNModuleRig()
        #expect(rig.module.section?.title == "Connection")
        #expect(rig.module.widgets.map(\.title) == ["Connection"])
        #expect(rig.module.section?.id == .vpn)
        #expect(rig.module.widgets.map(\.id) == ["vpn"])
    }
}

import Foundation
import SwiftUI
import Testing
@testable import Overhead

/// History survives a quit and a relaunch (or a reinstall over the app), and the graphs
/// draw the stored part like live samples, joined to the live line with no gap.
struct HistoryRelaunchTests {
    final class WallClock: @unchecked Sendable {
        var now: TimeInterval = 50_000
    }

    private func temporaryURL() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("overhead-relaunch-\(UUID().uuidString)")
            .appendingPathComponent("system-history.json")
    }

    /// The old app wrote only once per batch interval and never on quit: a relaunch within the
    /// interval lost everything sampled since the last write.
    @Test func aQuitWritesWhatWasNotSavedYet() async {
        let url = temporaryURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let wall = WallClock()
        let sampler = StatsSampler(readers: FakeReaders.make(log: ReadLog()), store: HistoryStore(url: url), wallClock: { wall.now })
        await sampler.restoreHistory(visibility: .full)
        await sampler.show(.full, detail: nil)
        for second in 0..<40 {
            wall.now = 50_000 + TimeInterval(second)
            _ = await sampler.tick(at: TimeInterval(second))
            await sampler.persistIfDue()
        }
        #expect(!FileManager.default.fileExists(atPath: url.path))

        await sampler.persistNow()

        let restarted = StatsSampler(readers: FakeReaders.make(log: ReadLog()), store: HistoryStore(url: url), wallClock: { wall.now })
        await restarted.restoreHistory(visibility: .hidden)
        let cpu = await restarted.columns(.hour)[.cpu]?.compactMap { $0 } ?? []
        #expect(cpu.count == 4, "every 10 s bucket of the 40 s run, the newest included")
    }

    /// A crash or a kill skips the quit write: the batch interval bounds what is lost.
    @Test func theBatchIntervalIsAMinuteAtMost() {
        #expect(StatsSampler.saveInterval <= 60)
    }

    /// A reinstall replaces the app bundle, not its data: the file is keyed by bundle id only.
    @Test func theFileDoesNotDependOnWhereTheAppIs() {
        let url = HistoryStore.defaultURL()
        #expect(!url.path.contains(".app/"))
        #expect(url.deletingLastPathComponent().lastPathComponent == (Bundle.main.bundleIdentifier ?? "Overhead"))
    }

    /// The seed is laid out on the live window's own clock, one slot per sample interval, and
    /// joins across the time the app was closed: no NaN hole ("we had
    /// them built right already"). The closed time is left out and older stored slots fill the
    /// window instead, each at the live time scale.
    @Test func theSeedJoinsAcrossTheTimeTheAppWasClosed() {
        let now: TimeInterval = 100_000
        var archive = HistoryArchive()
        // Ten minutes of 10 s buckets ending five minutes ago, and ten minutes before that
        // ending half an hour ago.
        for index in 0..<60 { archive.add(.cpu, 0.1, at: now - 2_400 + Double(index) * 10) }
        for index in 0..<60 { archive.add(.cpu, 0.3, at: now - 900 + Double(index) * 10) }
        let seed = archive.liveSeed(.cpu, now: now, spacing: 10, slots: 119)
        #expect(seed.allSatisfy { $0.isFinite })
        #expect(seed.count == 119)
        #expect(seed.suffix(60).allSatisfy { $0 == 0.3 })
        #expect(seed.prefix(59).allSatisfy { $0 == 0.1 })
    }

    /// The reported case: a quick relaunch in the middle of a 10 s bucket, the System tab
    /// open (1 s slots). The bucket the app was closed in and the one it opened in used to be
    /// a hole of 10 to 20 slots; now the stored line runs to the newest slot.
    @Test func aQuickRelaunchLeavesNoHoleAtOneSecondSlots() {
        let now: TimeInterval = 100_005
        var archive = HistoryArchive()
        for second in 0..<300 { archive.add(.memory, 0.5, at: now - 308 + Double(second)) }
        let seed = archive.liveSeed(.memory, now: now, spacing: 1, slots: 119)
        #expect(seed.count == 119)
        #expect(seed.allSatisfy { $0 == 0.5 })
    }

    /// A series recorded more slowly than the slots (temperature every 30 s while hidden,
    /// shown at 5 s) holds each value until the next instead of breaking between them, so
    /// its time scale stays the live one.
    @Test func aSparseSeriesHoldsItsValueBetweenReadings() {
        let now: TimeInterval = 100_000
        var archive = HistoryArchive()
        for index in 0..<40 { archive.add(.temperature, Double(40 + index), at: now - 1_200 + Double(index) * 30) }
        let seed = archive.liveSeed(.temperature, now: now, spacing: 5, slots: 119)
        #expect(seed.count == 119)
        #expect(seed.allSatisfy { $0.isFinite })
        #expect(seed.last == 79)
        // Six 5 s slots per 30 s reading.
        #expect(seed.filter { $0 == 78 }.count == 6)
    }

    @Test func aSeedThatIsAllGapIsEmpty() {
        var archive = HistoryArchive()
        archive.add(.cpu, 0.3, at: 0)
        #expect(archive.liveSeed(.cpu, now: 100_000, spacing: 2, slots: 119).isEmpty)
        #expect(archive.liveSeed(.memory, now: 10, spacing: 2, slots: 119).isEmpty)
    }

    @Test func aFasterCadenceRepeatsEachStoredBucketAcrossItsSlots() {
        let now: TimeInterval = 100_000
        var archive = HistoryArchive()
        archive.add(.memory, 0.4, at: now - 20)
        archive.add(.memory, 0.6, at: now - 10)
        let seed = archive.liveSeed(.memory, now: now, spacing: 2, slots: 10)
        #expect(seed.filter { $0 == 0.4 }.count == 5)
        #expect(seed.filter { $0 == 0.6 }.count == 5)
    }

    @Test func aSlowerCadenceAveragesTheBucketsOfItsSlot() {
        let now: TimeInterval = 100_000
        var archive = HistoryArchive()
        for (offset, value) in [(30.0, 40.0), (20, 50), (10, 60)] { archive.add(.temperature, value, at: now - offset) }
        let seed = archive.liveSeed(.temperature, now: now, spacing: 30, slots: 2)
        #expect(seed == [50])
    }

    @Test func theSamplerSeedsAtTheCadenceOfWhatIsOnScreen() async {
        let now: TimeInterval = 100_000
        var archive = HistoryArchive()
        for index in 0..<30 { archive.add(.cpu, 0.2, at: now - 300 + Double(index) * 10) }
        let url = temporaryURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let store = HistoryStore(url: url)
        #expect(await store.save(archive))
        let sampler = StatsSampler(readers: FakeReaders.make(log: ReadLog()), store: store, wallClock: { now })
        await sampler.restoreHistory(visibility: .glance)
        await sampler.show(.glance, detail: nil)
        let snapshot = await sampler.tick(at: 0)
        let cpu = snapshot.history[.cpu] ?? []
        // Two-second slots over the last four minutes, all covered by the stored buckets.
        #expect(cpu.count == 119)
        #expect(cpu.allSatisfy { $0 == 0.2 })
    }
}

/// A NaN in the live window is a gap: the line and its fill break there.
struct GraphGapTests {
    @Test func segmentsBreakAtGaps() {
        let size = CGSize(width: 100, height: 10)
        let segments = GraphGeometry.segments([0.1, 0.2, .nan, .nan, 0.3, 0.4, 0.5], maxValue: 1, capacity: 7, size: size)
        #expect(segments.map(\.count) == [2, 3])
        #expect(segments[1].first!.x > segments[0].last!.x)
    }

    @Test func aWindowWithoutGapsIsOneSegment() {
        let size = CGSize(width: 100, height: 10)
        let values = [0.1, 0.2, 0.3]
        let segments = GraphGeometry.segments(values, maxValue: 1, capacity: 120, size: size)
        #expect(segments == [GraphGeometry.points(values, maxValue: 1, capacity: 120, size: size)])
    }

    @Test func liveBarsLeaveAGapEmpty() {
        var snapshot = StatsSnapshot()
        snapshot.history[.cpuUser] = [0.1, .nan, 0.2]
        #expect(GraphData.live(snapshot).values(.cpuUser) == [0.1, nil, 0.2])
    }
}

/// Not in use used to stop sampling outright, which left a hole in the stored ranges
/// for every paused minute. History keeps recording at the hidden cadence; nothing is shown.
@MainActor
struct HistoryWhilePausedTests {
    @Test func notInUseKeepsRecordingHistoryWithoutPublishing() {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("overhead-paused-\(UUID().uuidString)")
            .appendingPathComponent("system-history.json")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let module = SystemModule(readers: FakeReaders.make(log: ReadLog()), runsSampler: true, store: HistoryStore(url: url))
        module.attach(SettingsRecorder().context)
        module.usageChanged(false)
        #expect(!module.isSampling)
        #expect(module.isRecordingHistory)
        module.usageChanged(true)
        #expect(module.isSampling)
        #expect(!module.isRecordingHistory)
        module.usageChanged(false)
        module.stopLoops()
    }
}

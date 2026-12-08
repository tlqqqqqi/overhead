import Foundation
import Testing
@testable import Overhead

/// Stored history: fixed buckets per range (1 h at 10 s, 24 h at 5 min), aggregates only,
/// nothing older than the range.
struct HistoryArchiveTests {
    @Test func rangesHaveFixedBuckets() {
        #expect(HistoryRange.hour.bucketSeconds == 10)
        #expect(HistoryRange.hour.bucketCount == 360)
        #expect(HistoryRange.day.bucketSeconds == 300)
        #expect(HistoryRange.day.bucketCount == 288)
    }

    @Test func samplesInOneBucketKeepOnlyTheirAggregates() {
        var archive = HistoryArchive()
        archive.add(.cpu, 0.2, at: 1_000)
        archive.add(.cpu, 0.4, at: 1_004)
        archive.add(.cpu, 0.9, at: 1_009)
        let buckets = archive.buckets(.cpu, .hour)
        #expect(buckets.count == 1)
        #expect(buckets[0].count == 3)
        #expect(abs(buckets[0].mean - 0.5) < 0.000_1)
        #expect(buckets[0].max == 0.9)
        // The same samples land in one 5-minute bucket of the day range.
        #expect(archive.buckets(.cpu, .day).count == 1)
    }

    @Test func columnsAreOnePerBucketOldestFirstWithGapsAsNil() {
        var archive = HistoryArchive()
        archive.add(.memory, 0.5, at: 3_600)
        archive.add(.memory, 0.7, at: 3_620)
        let columns = archive.columns(.memory, .hour, now: 3_625)
        #expect(columns.count == 360)
        #expect(columns.last! == 0.7)
        #expect(columns[columns.count - 2] == nil)
        #expect(columns[columns.count - 3] == 0.5)
    }

    @Test func dataOlderThanTheRangeIsDropped() {
        var archive = HistoryArchive()
        archive.add(.cpu, 0.3, at: 0)
        archive.add(.cpu, 0.6, at: 3_600)
        let hour = archive.buckets(.cpu, .hour)
        #expect(hour.count == 1)
        #expect(hour[0].mean == 0.6)
        // Still within the day.
        #expect(archive.buckets(.cpu, .day).count == 2)
        archive.prune(now: 90_000)
        #expect(archive.buckets(.cpu, .day).isEmpty)
        #expect(archive.isEmpty)
    }

    @Test func bucketCountNeverExceedsTheRange() {
        var archive = HistoryArchive()
        for second in stride(from: 0.0, to: 7_200, by: 1) { archive.add(.gpu, 0.1, at: second) }
        #expect(archive.buckets(.gpu, .hour).count <= 360)
        #expect(archive.buckets(.gpu, .day).count <= 288)
    }

    @Test func nonFiniteValuesAreIgnoredSoTheFileStaysEncodable() {
        var archive = HistoryArchive()
        archive.add(.cpu, .nan, at: 10)
        archive.add(.cpu, .infinity, at: 10)
        #expect(archive.isEmpty)
    }

    @Test func aClockThatJumpsBackDoesNotCorruptTheOrder() {
        var archive = HistoryArchive()
        archive.add(.cpu, 0.1, at: 1_000)
        archive.add(.cpu, 0.2, at: 1_100)
        archive.add(.cpu, 0.3, at: 1_050)
        let indices = archive.buckets(.cpu, .hour).map(\.index)
        #expect(indices == indices.sorted())
        #expect(indices.count == 3)
    }

    @Test func mergingAddsAggregatesOfTheSameBucket() {
        var stored = HistoryArchive()
        stored.add(.cpu, 0.2, at: 1_000)
        var live = HistoryArchive()
        live.add(.cpu, 0.4, at: 1_001)
        live.add(.cpu, 0.6, at: 1_030)
        let merged = stored.merging(live)
        let buckets = merged.buckets(.cpu, .hour)
        #expect(buckets.count == 2)
        #expect(buckets[0].count == 2)
        #expect(abs(buckets[0].mean - 0.3) < 0.000_1)
    }
}

/// The file under Application Support; tests use a temporary directory only.
struct HistoryStoreTests {
    private func temporaryURL() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("overhead-history-tests-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent("system-history.json")
    }

    private func sample(at start: TimeInterval = 10_000) -> HistoryArchive {
        var archive = HistoryArchive()
        for offset in stride(from: 0.0, to: 600, by: 5) {
            archive.add(.cpu, offset / 600, at: start + offset)
            archive.add(.networkIn, 1_000 + offset, at: start + offset)
        }
        return archive
    }

    @Test func aSavedArchiveLoadsBackTheSame() async throws {
        let url = temporaryURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let store = HistoryStore(url: url)
        let archive = sample()
        #expect(await store.save(archive))
        let loaded = await store.load(now: 10_600)
        #expect(loaded == archive)
    }

    @Test func aMissingFileLoadsAsEmpty() async {
        let store = HistoryStore(url: temporaryURL())
        #expect(await store.load(now: 0).isEmpty)
    }

    @Test func aCorruptedFileIsDiscardedAndTheNextSaveWorks() async throws {
        let url = temporaryURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("{ not json".utf8).write(to: url)
        let store = HistoryStore(url: url)
        #expect(await store.load(now: 0).isEmpty)
        #expect(!FileManager.default.fileExists(atPath: url.path))
        #expect(await store.save(sample()))
        #expect(await store.load(now: 10_600) == sample())
    }

    @Test func aFileFromAnotherVersionIsDiscarded() async throws {
        let url = temporaryURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(#"{"version": 999, "series": {}}"#.utf8).write(to: url)
        #expect(await HistoryStore(url: url).load(now: 0).isEmpty)
    }

    @Test func loadingDropsWhatAgedOutWhileTheAppWasClosed() async throws {
        let url = temporaryURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let store = HistoryStore(url: url)
        #expect(await store.save(sample()))
        let later = await store.load(now: 10_600 + 3_600 * 2)
        #expect(later.buckets(.cpu, .hour).isEmpty)
        #expect(!later.buckets(.cpu, .day).isEmpty)
    }

    @Test func theFileNeverGrowsPastItsCap() async throws {
        let url = temporaryURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let store = HistoryStore(url: url, maxBytes: 4_000)
        #expect(await store.save(sample()))
        let size = try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int ?? .max
        #expect(size <= 4_000)
        // The newest buckets are the ones kept.
        let loaded = await store.load(now: 10_600)
        #expect(loaded.buckets(.cpu, .hour).last == sample().buckets(.cpu, .hour).last)
    }

    @Test func anOversizedFileIsNotReadButDiscarded() async throws {
        let url = temporaryURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        #expect(await HistoryStore(url: url).save(sample()))
        #expect(await HistoryStore(url: url, maxBytes: 100).load(now: 10_600).isEmpty)
    }

    @Test func theLiveFileLivesInApplicationSupport() {
        let url = HistoryStore.defaultURL()
        #expect(url.path.contains("/Application Support/"))
        #expect(url.lastPathComponent == "system-history.json")
    }
}

/// The sampler feeds the archive on the wall clock and writes it rarely, never per sample.
struct HistoryPersistenceTests {
    final class WallClock: @unchecked Sendable {
        var now: TimeInterval = 50_000
    }

    @Test func samplesFeedTheStoredRangesAndWritesAreBatched() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("overhead-history-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("system-history.json")
        let wall = WallClock()
        let sampler = StatsSampler(readers: FakeReaders.make(log: ReadLog()), store: HistoryStore(url: url), wallClock: { wall.now })
        await sampler.show(.full, detail: nil)
        for second in 0..<30 {
            wall.now = 50_000 + TimeInterval(second)
            _ = await sampler.tick(at: TimeInterval(second))
            await sampler.persistIfDue()
        }
        // Thirty samples, no write yet: the first write waits for the batch interval.
        #expect(!FileManager.default.fileExists(atPath: url.path))
        let columns = await sampler.columns(.hour)
        #expect(columns[.cpu]?.compactMap { $0 }.isEmpty == false)

        wall.now += StatsSampler.saveInterval
        _ = await sampler.tick(at: 31)
        await sampler.persistIfDue()
        #expect(FileManager.default.fileExists(atPath: url.path))

        // A new sampler over the same file starts with the stored history.
        let restarted = StatsSampler(readers: FakeReaders.make(log: ReadLog()), store: HistoryStore(url: url), wallClock: { wall.now })
        await restarted.restoreHistory()
        #expect(await restarted.columns(.hour)[.cpu]?.compactMap { $0 }.isEmpty == false)
    }
}

/// On launch the live window starts from the stored last hour, so the Home and overview graphs
/// span their width at once instead of hugging the right edge for minutes.
struct LiveWindowSeedTests {
    private func store(with archive: HistoryArchive) async -> (HistoryStore, URL) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("overhead-seed-\(UUID().uuidString)")
        let url = directory.appendingPathComponent("system-history.json")
        let store = HistoryStore(url: url)
        #expect(await store.save(archive))
        return (store, directory)
    }

    @Test func theLiveWindowStartsFullFromTheStoredHour() async {
        let now: TimeInterval = 100_000
        var archive = HistoryArchive()
        // 200 ten-second buckets up to a minute ago, one value each: 1...200.
        for index in 0..<200 {
            archive.add(.networkIn, Double(index + 1), at: now - 60 - Double(199 - index) * 10)
        }
        let (store, directory) = await store(with: archive)
        defer { try? FileManager.default.removeItem(at: directory) }
        let sampler = StatsSampler(readers: FakeReaders.make(log: ReadLog()), store: store, wallClock: { now })
        await sampler.restoreHistory()

        let snapshot = await sampler.tick(at: 0)
        let seeded = snapshot.history[.networkIn] ?? []
        // Hidden: one slot per 10 s; the minute since the last stored bucket is left out, so
        // the stored line joins the live one.
        #expect(seeded.count == 119)
        #expect(seeded.first == 82)
        #expect(seeded.last == 200)
        #expect(seeded.allSatisfy { $0.isFinite })
        // The seed is not sampled again into the stored ranges.
        let stored = await sampler.columns(.hour)[.networkIn]?.compactMap { $0 } ?? []
        #expect(stored.count == 200)
    }

    @Test func newSamplesFollowTheSeedWithNoGap() async {
        let now: TimeInterval = 100_000
        var archive = HistoryArchive()
        // Two stretches with the app closed between them.
        for index in 0..<10 { archive.add(.cpu, 0.1, at: now - 3_000 + Double(index) * 10) }
        for index in 0..<10 { archive.add(.cpu, 0.2, at: now - 600 + Double(index) * 10) }
        let (store, directory) = await store(with: archive)
        defer { try? FileManager.default.removeItem(at: directory) }
        let sampler = StatsSampler(readers: FakeReaders.make(log: ReadLog()), store: store, wallClock: { now })
        await sampler.restoreHistory()

        _ = await sampler.tick(at: 0)               // CPU baseline
        let snapshot = await sampler.tick(at: 10)   // first CPU share: 50%
        let cpu = snapshot.history[.cpu] ?? []
        // 10 s slots: both stretches joined with the closed time left out, then the live
        // sample right after them.
        #expect(cpu.count == 21)
        #expect(cpu.prefix(10).allSatisfy { $0 == 0.1 })
        #expect(cpu.dropFirst(10).prefix(10).allSatisfy { $0 == 0.2 })
        #expect(cpu.last == 0.5)
        // A series with nothing stored starts empty.
        #expect(snapshot.history[.diskRead]?.count == 1)
    }

    /// Opening the System tab samples every second; the graphs keep their history and slide
    /// on instead of starting over ("stats now start over every time I open
    /// them"; the review fix that cleared them was reverted).
    @Test func openingTheFullTabKeepsTheSeededHistory() async {
        let now: TimeInterval = 100_000
        var archive = HistoryArchive()
        for index in 0..<200 {
            archive.add(.memory, 0.01, at: now - 60 - Double(199 - index) * 10)
        }
        let (store, directory) = await store(with: archive)
        defer { try? FileManager.default.removeItem(at: directory) }
        let sampler = StatsSampler(readers: FakeReaders.make(log: ReadLog()), store: store, wallClock: { now })
        await sampler.restoreHistory()

        await sampler.show(.hidden, detail: nil)
        let hidden = await sampler.tick(at: 0)
        #expect(hidden.history[.memory]?.count == 120)

        await sampler.show(.full, detail: nil)
        var snapshot = hidden
        for second in 1...5 { snapshot = await sampler.tick(at: TimeInterval(10 + second)) }
        let memory = snapshot.history[.memory] ?? []
        #expect(memory.count == 120)
        #expect(memory.contains(0.01))
    }
}

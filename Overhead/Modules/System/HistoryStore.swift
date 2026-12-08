import Foundation

// History on disk for two ranges, 1 hour and 24 hours. Samples are folded
// into fixed buckets as they arrive (1 h at 10 s, 24 h at 5 min); only each bucket's sum,
// count and peak are kept, nothing older than its range, so the file has a fixed upper size.
// The sampler writes it in batches from its own actor through `HistoryStore`, never from the
// main actor and never per sample. Metrics only: no names, paths or other personal data.

enum HistoryRange: String, CaseIterable, Codable, Sendable {
    case hour, day

    var bucketSeconds: TimeInterval {
        switch self {
        case .hour: 10
        case .day: 300
        }
    }

    var bucketCount: Int {
        switch self {
        case .hour: 360
        case .day: 288
        }
    }

    var title: String {
        switch self {
        case .hour: "1 h"
        case .day: "24 h"
        }
    }

    var caption: String {
        switch self {
        case .hour: "Last hour"
        case .day: "Last 24 hours"
        }
    }

    func index(_ time: TimeInterval) -> Int64 { Int64((time / bucketSeconds).rounded(.down)) }
}

/// One bucket's aggregates.
struct HistoryBucket: Codable, Equatable, Sendable {
    /// Bucket start divided by the bucket length, on the wall clock.
    var index: Int64
    var sum: Double
    var count: Int
    var max: Double

    var mean: Double { count > 0 ? sum / Double(count) : 0 }

    enum CodingKeys: String, CodingKey {
        case index = "i", sum = "s", count = "c", max = "m"
    }

    mutating func absorb(_ other: HistoryBucket) {
        sum += other.sum
        count += other.count
        max = Swift.max(max, other.max)
    }
}

/// Every series in both ranges.
struct HistoryArchive: Codable, Equatable, Sendable {
    static let currentVersion = 1

    var version = HistoryArchive.currentVersion
    /// Series raw value -> range raw value -> buckets, oldest first.
    var series: [String: [String: [HistoryBucket]]] = [:]

    var isEmpty: Bool { series.values.allSatisfy { $0.values.allSatisfy(\.isEmpty) } }

    func buckets(_ name: HistorySeries, _ range: HistoryRange) -> [HistoryBucket] {
        series[name.rawValue]?[range.rawValue] ?? []
    }

    mutating func add(_ name: HistorySeries, _ value: Double, at time: TimeInterval) {
        guard value.isFinite, time.isFinite else { return }
        for range in HistoryRange.allCases {
            let bucket = HistoryBucket(index: range.index(time), sum: value, count: 1, max: value)
            var list = buckets(name, range)
            Self.insert(bucket, into: &list)
            Self.prune(&list, newest: Swift.max(bucket.index, list.last?.index ?? bucket.index), range: range)
            series[name.rawValue, default: [:]][range.rawValue] = list
        }
    }

    /// Drops every bucket that has left its range at `now`.
    mutating func prune(now: TimeInterval) {
        for (name, ranges) in series {
            var kept: [String: [HistoryBucket]] = [:]
            for (rangeName, list) in ranges {
                guard let range = HistoryRange(rawValue: rangeName) else { continue }
                var list = list
                Self.prune(&list, newest: range.index(now), range: range)
                if !list.isEmpty { kept[rangeName] = list }
            }
            series[name] = kept.isEmpty ? nil : kept
        }
    }

    /// One column per bucket of the range ending at `now`, oldest first; nil where nothing was
    /// sampled (the app was closed, or the module did not read that group then).
    func columns(_ name: HistorySeries, _ range: HistoryRange, now: TimeInterval) -> [Double?] {
        let last = range.index(now)
        let first = last - Int64(range.bucketCount) + 1
        var columns = [Double?](repeating: nil, count: range.bucketCount)
        for bucket in buckets(name, range) where bucket.index >= first && bucket.index <= last {
            columns[Int(bucket.index - first)] = bucket.mean
        }
        return columns
    }

    /// The stored hour laid out on a live window's clock: at most `slots` values, one per
    /// `spacing` seconds, oldest first, the newest the last stored one (the next live sample
    /// follows it). Each slot is the mean of the 10 s buckets it covers, or the bucket it falls
    /// in when the spacing is shorter, so the stored part runs at the live time scale.
    ///
    /// The seed has no gaps (the NaN gaps an earlier version drew for the closed
    /// time were rejected). An empty stretch up to `holdSeconds` long is a series recorded
    /// more slowly than the slots (temperature every 30 s while hidden): the value before it
    /// holds. A longer one is time the app was not running, and the empty slots after the last
    /// stored bucket are the moments around the relaunch: both are left out, the stored line
    /// joins across them, and older slots fill the window instead.
    func liveSeed(_ name: HistorySeries, now: TimeInterval, spacing: TimeInterval, slots: Int,
                  holdSeconds: TimeInterval = HistoryArchive.seedHoldSeconds) -> [Double] {
        let range = HistoryRange.hour
        let stored = buckets(name, range)
        guard slots > 0, spacing > 0, !stored.isEmpty else { return [] }
        var means: [Int64: Double] = [:]
        for bucket in stored where bucket.count > 0 { means[bucket.index] = bucket.mean }
        let total = Int((Double(range.bucketCount) * range.bucketSeconds / spacing).rounded(.down))
        let holdSlots = Int((holdSeconds / spacing).rounded(.down))
        var seed: [Double] = []
        var missing = 0
        for slot in 0..<total {
            let start = now - Double(total - slot) * spacing
            let first = range.index(start)
            let last = Swift.max(first, Int64(((start + spacing) / range.bucketSeconds).rounded(.up)) - 1)
            let values = (first...last).compactMap { means[$0] }
            if values.isEmpty {
                missing += 1
                continue
            }
            if let previous = seed.last, missing > 0, missing <= holdSlots {
                seed.append(contentsOf: repeatElement(previous, count: missing))
            }
            missing = 0
            seed.append(values.reduce(0, +) / Double(values.count))
        }
        return Array(seed.suffix(slots))
    }

    /// The longest empty stretch the seed bridges with the value before it: the slowest
    /// recording cadence (30 s, the sensors while hidden) with room for timer leeway.
    static let seedHoldSeconds: TimeInterval = 60

    /// Both archives' buckets, aggregates of the same bucket added.
    func merging(_ other: HistoryArchive) -> HistoryArchive {
        var merged = self
        for (name, ranges) in other.series {
            for (rangeName, list) in ranges {
                var target = merged.series[name]?[rangeName] ?? []
                for bucket in list { Self.insert(bucket, into: &target) }
                merged.series[name, default: [:]][rangeName] = target
            }
        }
        return merged
    }

    /// Halves every list, oldest buckets first: the size cap's last resort.
    mutating func dropOldestHalf() {
        for (name, ranges) in series {
            for (rangeName, list) in ranges where !list.isEmpty {
                series[name]?[rangeName] = Array(list.dropFirst(Swift.max(1, list.count / 2)))
            }
        }
    }

    private static func insert(_ bucket: HistoryBucket, into list: inout [HistoryBucket]) {
        if let last = list.last, last.index < bucket.index {
            list.append(bucket)
        } else if let at = list.lastIndex(where: { $0.index <= bucket.index }) {
            if list[at].index == bucket.index {
                list[at].absorb(bucket)
            } else {
                list.insert(bucket, at: at + 1)
            }
        } else {
            list.insert(bucket, at: 0)
        }
    }

    private static func prune(_ list: inout [HistoryBucket], newest: Int64, range: HistoryRange) {
        let oldest = newest - Int64(range.bucketCount) + 1
        if let keep = list.firstIndex(where: { $0.index >= oldest }) {
            if keep > 0 { list.removeFirst(keep) }
        } else {
            list.removeAll()
        }
    }
}

/// Reads and writes the archive file. An actor, so encoding and the write run off the main
/// actor; the caller decides when (batched).
actor HistoryStore {
    /// Two ranges of nine series fit in about 250 KB of JSON; the cap leaves room and guards
    /// against a file that is not ours.
    static let defaultMaxBytes = 512 * 1024

    let url: URL
    let maxBytes: Int

    init(url: URL, maxBytes: Int = HistoryStore.defaultMaxBytes) {
        self.url = url
        self.maxBytes = maxBytes
    }

    /// `~/Library/Application Support/<bundle id>/system-history.json`.
    static func defaultURL() -> URL {
        URL.applicationSupportDirectory
            .appendingPathComponent(Bundle.main.bundleIdentifier ?? "Overhead", isDirectory: true)
            .appendingPathComponent("system-history.json")
    }

    /// The stored archive without what aged out by `now`. A missing, oversized, unreadable or
    /// foreign file loads as empty; a bad one is removed so the next save starts clean.
    func load(now: TimeInterval) -> HistoryArchive {
        guard FileManager.default.fileExists(atPath: url.path) else { return HistoryArchive() }
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? Int.max
        guard size <= maxBytes,
              let data = try? Data(contentsOf: url),
              var archive = try? JSONDecoder().decode(HistoryArchive.self, from: data),
              archive.version == HistoryArchive.currentVersion
        else {
            try? FileManager.default.removeItem(at: url)
            return HistoryArchive()
        }
        archive.prune(now: now)
        return archive
    }

    /// Writes the archive atomically, dropping its oldest buckets until it fits the cap.
    /// False when it could not be written.
    @discardableResult
    func save(_ archive: HistoryArchive) -> Bool {
        var archive = archive
        let encoder = JSONEncoder()
        do {
            var data = try encoder.encode(archive)
            while data.count > maxBytes {
                guard !archive.isEmpty else { return false }
                archive.dropOldestHalf()
                data = try encoder.encode(archive)
            }
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
            return true
        } catch {
            return false
        }
    }
}

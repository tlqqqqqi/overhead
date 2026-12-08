import Foundation

/// The Mac's speed over the last two minutes, one sample per second from the interface
/// counters, recorded all the time the module is in use, with the VPN tunnel's share
/// while it is up. Stamped with the shell clock.
struct VPNSpeedHistory: Equatable {
    static let window: TimeInterval = 120

    struct Sample: Equatable {
        var time: TimeInterval
        var down: Double
        var up: Double
        /// The tunnel's share, while the VPN was up.
        var tunnelDown: Double? = nil
        var tunnelUp: Double? = nil
    }

    private(set) var samples: [Sample] = []

    /// Adds a sample with both directions and drops those older than the window; a sample
    /// missing a direction (a counter reset) adds nothing.
    mutating func record(_ speed: VPNSpeed, at time: TimeInterval) {
        record(total: speed, tunnel: nil, at: time)
    }

    /// The whole Mac's speed and the tunnel's share of it; a tunnel missing a direction adds
    /// no share.
    mutating func record(total: VPNSpeed, tunnel: VPNSpeed?, at time: TimeInterval) {
        guard let down = total.down, let up = total.up else { return }
        var sample = Sample(time: time, down: down, up: up)
        if let tunnelDown = tunnel?.down, let tunnelUp = tunnel?.up {
            sample.tunnelDown = tunnelDown
            sample.tunnelUp = tunnelUp
        }
        samples.append(sample)
        prune(now: time)
    }

    /// Any sample in the window carries a tunnel share.
    var hasTunnel: Bool { samples.contains { $0.tunnelDown != nil } }

    mutating func prune(now: TimeInterval) {
        samples.removeAll { now - $0.time > Self.window }
    }

    /// The highest speed in either direction.
    var peak: Double? { samples.map { max($0.down, $0.up, $0.tunnelDown ?? 0, $0.tunnelUp ?? 0) }.max() }
    var averageDown: Double? { average(\.down) }
    var averageUp: Double? { average(\.up) }

    private func average(_ value: KeyPath<Sample, Double>) -> Double? {
        samples.isEmpty ? nil : samples.reduce(0) { $0 + $1[keyPath: value] } / Double(samples.count)
    }
}

extension VPNSpeedHistory {
    /// Puts samples loaded from disk under the live ones: only those older than the first live
    /// sample are kept, so a load that finishes after recording started never duplicates a
    /// second. The window is not pruned here; the next live sample does that.
    mutating func restore(_ stored: [Sample]) {
        guard let firstLive = samples.first?.time, let newest = stored.last?.time, newest >= firstLive else {
            samples = stored + samples
            return
        }
        // Live recording started before the load finished: the stored block moves back so its
        // newest second sits just before the first live one, with no gap and no overlap.
        let shift = firstLive - 1 - newest
        samples = stored.map { var sample = $0; sample.time += shift; return sample } + samples
    }
}

// The Overall speed window on disk: two minutes of byte rates, one sample per second,
// stamped on the wall clock. The module's clock is uptime, which restarts on a reboot, so
// samples are converted on save and on load. Rates only: no interface names or addresses.

struct SpeedHistoryArchive: Codable, Equatable, Sendable {
    static let currentVersion = 1

    struct Sample: Codable, Equatable, Sendable {
        /// Seconds since 1970.
        var wall: TimeInterval
        var down: Double
        var up: Double
        var tunnelDown: Double? = nil
        var tunnelUp: Double? = nil

        enum CodingKeys: String, CodingKey {
            case wall = "t", down = "d", up = "u", tunnelDown = "td", tunnelUp = "tu"
        }
    }

    var version = SpeedHistoryArchive.currentVersion
    var samples: [Sample] = []

    init(samples: [Sample] = []) {
        self.samples = samples
    }

    /// The history's samples on the wall clock; `now` is the history's clock at `wallNow`.
    init(_ history: VPNSpeedHistory, now: TimeInterval, wallNow: Date) {
        let offset = wallNow.timeIntervalSince1970 - now
        samples = history.samples.map {
            Sample(wall: $0.time + offset, down: $0.down, up: $0.up, tunnelDown: $0.tunnelDown, tunnelUp: $0.tunnelUp)
        }
    }

    /// The stored samples on the module's clock (`now` at `wallNow`), oldest first, without
    /// those older than the chart's window or newer than now (the wall clock went back). The
    /// time the app was closed is squeezed out (no holes after a relaunch):
    /// the newest stored sample lands on `now`, so the first live rate (a second or two later) continues it.
    func restored(now: TimeInterval, wallNow: Date) -> [VPNSpeedHistory.Sample] {
        let wallNow = wallNow.timeIntervalSince1970
        let kept = samples
            .filter { $0.wall <= wallNow && wallNow - $0.wall <= VPNSpeedHistory.window && $0.down.isFinite && $0.up.isFinite }
            .sorted { $0.wall < $1.wall }
        guard let newest = kept.last?.wall else { return [] }
        return kept.map { VPNSpeedHistory.Sample(time: now - (newest - $0.wall), down: $0.down, up: $0.up,
                                                 tunnelDown: $0.tunnelDown, tunnelUp: $0.tunnelUp) }
    }
}

/// Reads and writes the speed window, off the main actor, beside the System history.
actor SpeedHistoryStore {
    /// 120 samples take about 10 KB of JSON; the cap guards against a file that is not ours.
    static let defaultMaxBytes = 64 * 1024

    let url: URL
    let maxBytes: Int

    init(url: URL, maxBytes: Int = SpeedHistoryStore.defaultMaxBytes) {
        self.url = url
        self.maxBytes = maxBytes
    }

    /// `~/Library/Application Support/<bundle id>/speed-history.json`.
    static func defaultURL() -> URL {
        HistoryStore.defaultURL().deletingLastPathComponent().appendingPathComponent("speed-history.json")
    }

    /// The stored window. A missing, oversized, unreadable or foreign file loads as empty; a
    /// bad one is removed so the next save starts clean.
    func load() -> SpeedHistoryArchive {
        guard FileManager.default.fileExists(atPath: url.path) else { return SpeedHistoryArchive() }
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? Int.max
        guard size <= maxBytes,
              let data = try? Data(contentsOf: url),
              let archive = try? JSONDecoder().decode(SpeedHistoryArchive.self, from: data),
              archive.version == SpeedHistoryArchive.currentVersion
        else {
            try? FileManager.default.removeItem(at: url)
            return SpeedHistoryArchive()
        }
        return archive
    }

    /// Writes the window atomically. False when it could not be written or does not fit.
    @discardableResult
    func save(_ archive: SpeedHistoryArchive) -> Bool {
        do {
            let data = try JSONEncoder().encode(archive)
            guard data.count <= maxBytes else { return false }
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
            return true
        } catch {
            return false
        }
    }
}

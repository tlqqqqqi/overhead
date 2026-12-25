import Foundation

// The Overall speed chart's source: the Mac's whole traffic, read every
// second from the interface byte counters (the NET_RT_IFLIST2 table System already reads; no
// process is spawned, nettop is not used), VPN on or off, so the chart is full when the tab
// opens. While the VPN is up its tunnel interface gives the share drawn on top.
//
// macOS masks that table for apps: the fields are 64-bit, but the values are rounded down to
// 1 KB and start over at 4 GB. Speeds survive that; totals do not, so the footer's Sent and
// Received come from `netstat`, which Apple entitles to the exact counters, while the tab shows.

/// One read of the counters, split into the physical interfaces and the VPN's tunnel.
struct TrafficReading: Equatable, Sendable {
    /// Wi-Fi, Ethernet and USB or Thunderbolt adapters (`en*`): what actually leaves the Mac.
    /// The tunnel's traffic crosses one of them encrypted, so `utun*` is not added; bridges
    /// (`bridge*` over `en*`), AirDrop's `awdl*` and `llw*` are left out too.
    var physical: [InterfaceCounters]
    /// The VPN's own interface ("utun4"), when one was named and found.
    var tunnel: InterfaceCounters?

    static func isPhysical(_ name: String) -> Bool { name.hasPrefix("en") }

    init(_ interfaces: [InterfaceCounters], tunnel: String?) {
        physical = interfaces.filter { Self.isPhysical($0.name) }
        self.tunnel = tunnel.flatMap { name in interfaces.first { $0.name == name } }
    }

    var totalIn: UInt64 { physical.reduce(0) { $0 &+ $1.bytesIn } }
    var totalOut: UInt64 { physical.reduce(0) { $0 &+ $1.bytesOut } }
    var tunnelIn: UInt64? { tunnel?.bytesIn }
    var tunnelOut: UInt64? { tunnel?.bytesOut }
}

/// Turns consecutive readings into speeds.
struct TrafficMeter {
    /// The longest gap between two readings that still gives a speed (a sleep, a pause).
    static let maxGap: TimeInterval = VPNState.speedGap

    struct Rates: Equatable {
        var total: VPNSpeed
        var tunnel: VPNSpeed?
    }

    private var previous: (reading: TrafficReading, time: TimeInterval)?

    /// The speeds since the previous reading, nil for the first one, after a long gap or when
    /// a counter went back (an interface reset). Interfaces that came or went since the last
    /// reading are left out of that step, so Wi-Fi coming back never shows as a spike.
    mutating func sample(_ reading: TrafficReading, at time: TimeInterval) -> Rates? {
        defer { previous = (reading, time) }
        guard let previous else { return nil }
        let seconds = time - previous.time
        guard seconds > 0, seconds <= Self.maxGap else { return nil }
        var down = 0.0
        var up = 0.0
        let before = Dictionary(previous.reading.physical.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        for now in reading.physical {
            guard let old = before[now.name] else { continue }
            guard let moved = Self.rates(old, now, seconds) else { return nil }
            down += moved.down
            up += moved.up
        }
        var tunnel: VPNSpeed?
        if let now = reading.tunnel, let old = previous.reading.tunnel, old.name == now.name,
           let moved = Self.rates(old, now, seconds) {
            tunnel = VPNSpeed(down: moved.down, up: moved.up)
        }
        return Rates(total: VPNSpeed(down: down, up: up), tunnel: tunnel)
    }

    /// Forgets the last reading: the next one is a baseline.
    mutating func reset() { previous = nil }

    private static func rates(_ old: InterfaceCounters, _ new: InterfaceCounters, _ seconds: Double) -> (down: Double, up: Double)? {
        guard let down = rate(old.bytesIn, new.bytesIn, seconds), let up = rate(old.bytesOut, new.bytesOut, seconds)
        else { return nil }
        return (down, up)
    }

    /// The fastest an interface may seem to go over a wrap, 10 Gbit/s: beyond it the counter was
    /// reset instead.
    private static let fastest = 1.25e9

    private static func rate(_ old: UInt64, _ new: UInt64, _ seconds: Double) -> Double? {
        if new >= old { return Double(new - old) / seconds }
        guard let wrapped = CounterMath.rate(from: old, to: new, seconds: seconds, width: .bits32), wrapped <= fastest
        else { return nil }
        return wrapped
    }
}

/// Every interface's exact byte counters, from one run of `/usr/sbin/netstat -ibn` (about 2 ms).
enum ExactCounters {
    static func read() -> [InterfaceCounters]? {
        guard let data = try? ToolRunner.run("/usr/sbin/netstat", arguments: ["-ibn"], deadline: 1) else { return nil }
        let counters = parse(String(decoding: data, as: UTF8.self))
        return counters.isEmpty ? nil : counters
    }

    /// One `<Link#n>` row per interface; its rows per address repeat the same bytes. The
    /// hardware address may be missing, so the columns are counted from the end: Ibytes, Opkts,
    /// Oerrs, Obytes, Coll. A "*" after the name marks an interface that is down.
    static func parse(_ text: String) -> [InterfaceCounters] {
        text.split(whereSeparator: \.isNewline).compactMap { line in
            let fields = line.split(separator: " ")
            guard fields.count >= 10, fields[2].hasPrefix("<Link"),
                  let bytesIn = UInt64(fields[fields.count - 5]), let bytesOut = UInt64(fields[fields.count - 2])
            else { return nil }
            return InterfaceCounters(name: fields[0].replacingOccurrences(of: "*", with: ""), bytesIn: bytesIn, bytesOut: bytesOut)
        }
    }
}

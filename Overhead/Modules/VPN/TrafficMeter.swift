import Foundation

// The Overall speed chart's source: the Mac's whole traffic, read every
// second from the interface byte counters (the 64-bit NET_RT_IFLIST2 table System already
// reads; no process is spawned, nettop is not used), VPN on or off, so the chart is full when
// the tab opens. While the VPN is up its tunnel interface gives the share drawn on top.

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
        guard let down = CounterMath.rate(from: old.bytesIn, to: new.bytesIn, seconds: seconds),
              let up = CounterMath.rate(from: old.bytesOut, to: new.bytesOut, seconds: seconds)
        else { return nil }
        return (down, up)
    }
}

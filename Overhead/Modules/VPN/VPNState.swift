import Foundation

/// One poll of every service, stamped with the shell clock when it started.
struct VPNPoll: Sendable {
    /// Increases with every poll the module starts; an older one finishing late is dropped.
    var serial: Int
    var time: TimeInterval
    /// The service listing this poll read, if it read one.
    var services: VPNServicesResult? = nil
    var results: [String: VPNReadResult]
}

/// Bytes per second of the active service; nil per direction when that sample gave none.
struct VPNSpeed: Equatable {
    var down: Double?
    var up: Double?
}

/// A connected service that turned off without our Off: the red alert.
struct VPNDrop: Equatable {
    var serviceID: String
    var name: String
}

/// The VPN rules as a plain value with a manual clock: which service is
/// active, what On connects, the live speed, and the debounced "VPN dropped" alert.
struct VPNState {
    /// Seconds a drop waits for something to reconnect before it alerts.
    static let confirmation: TimeInterval = 10
    /// Seconds after a wake before a reading becomes the new baseline.
    static let wakeSettle: TimeInterval = 20
    /// The longest gap between two traffic samples that still gives a speed.
    static let speedGap: TimeInterval = 5

    private(set) var services: [VPNService] = []
    /// The last good reading of each service.
    private(set) var readings: [String: VPNReading] = [:]
    /// True once a poll returned a good reading.
    private(set) var loaded = false
    /// The last poll could not read a service: what shows is the last good state.
    private(set) var stale = false
    /// The last listing failed: the services shown are the last good list.
    private(set) var listFailed = false
    private(set) var speed: VPNSpeed?
    private(set) var dropped: VPNDrop?

    private var lastSerial = Int.min
    private var lastSample: (id: String, time: TimeInterval, bytesIn: UInt64, bytesOut: UInt64)?
    /// Services seen connected since the baseline: only these can drop.
    private var seenConnected: Set<String> = []
    private var baselineTaken = false
    private var wokeAt: TimeInterval?
    private var pendingDrop: (id: String, since: TimeInterval)?
    /// Our Off for this service: its disconnect is not a drop. It lasts until the service reads
    /// disconnected, invalid or not found, or the next On or Off; never cleared by time alone.
    private var ownOff: (id: String, at: TimeInterval)?

    // MARK: Derived

    /// The connected service, else one connecting or disconnecting; among several, the most
    /// recent `since`.
    var active: VPNService? {
        Self.activeID(in: readings, services: services).flatMap(service)
    }

    /// The active service's id among these readings (listed services only).
    static func activeID(in readings: [String: VPNReading], services: [VPNService]) -> String? {
        let live = services.compactMap { service -> (String, VPNReading)? in
            guard let reading = readings[service.id], reading.status.isLive else { return nil }
            return (service.id, reading)
        }
        let connected = live.filter { $0.1.status == .connected }
        let pool = connected.isEmpty ? live : connected
        return pool.max { ($0.1.since ?? .distantPast) < ($1.1.since ?? .distantPast) }?.0
    }

    var activeReading: VPNReading? { active.flatMap { readings[$0.id] } }

    /// The services On may connect, in list order: the enabled ones (the client menu).
    var choices: [VPNService] { services.filter(\.enabled) }

    /// What On connects: the last used service if it is still an enabled one, else INCY, else
    /// the first enabled.
    func target(lastUsed: String?) -> VPNService? {
        if let lastUsed, let service = choices.first(where: { $0.id == lastUsed }) { return service }
        return choices.first { $0.provider == VPNService.incyProvider } ?? choices.first
    }

    func service(_ id: String) -> VPNService? { services.first { $0.id == id } }

    // MARK: Input

    mutating func setServices(_ result: VPNServicesResult) {
        guard case .services(let list) = result else {
            listFailed = true
            return
        }
        listFailed = false
        services = list
        // Nothing to read: an empty list is a complete answer.
        if list.isEmpty { loaded = true }
        let ids = Set(list.map(\.id))
        readings = readings.filter { ids.contains($0.key) }
        seenConnected.formIntersection(ids)
    }

    /// Takes one poll; false when it is older than the last one taken (then nothing changes).
    @discardableResult
    mutating func apply(_ poll: VPNPoll) -> Bool {
        guard poll.serial > lastSerial else { return false }
        lastSerial = poll.serial
        // The listing commits with the readings taken for it, under the same serial.
        if let listing = poll.services { setServices(listing) }
        let listingFailed = poll.services == .failed
        let now = poll.time

        var fresh: [String: VPNReading] = [:]
        stale = false
        for (id, result) in poll.results {
            switch result {
            case .reading(let reading):
                readings[id] = reading
                fresh[id] = reading
            case .notFound:
                readings[id] = nil
                seenConnected.remove(id)
                if ownOff?.id == id { ownOff = nil }
            case .failed:
                stale = true
            }
        }
        if !fresh.isEmpty { loaded = true }
        updateSpeed(now: now, fresh: fresh)

        let anyConnected = readings.values.contains { $0.status == .connected }
        let anyConnecting = readings.values.contains { $0.status == .connecting }
        if anyConnected {
            dropped = nil
            pendingDrop = nil
        }
        let connectedIDs = Set(readings.filter { $0.value.status == .connected }.keys)

        if !baselineTaken {
            guard !fresh.isEmpty else { return true }
            baselineTaken = true
            seenConnected = connectedIDs
            return true
        }
        if let woke = wokeAt {
            guard now - woke >= Self.wakeSettle, !fresh.isEmpty else { return true }
            wokeAt = nil
            seenConnected = connectedIDs
            return true
        }

        for (id, reading) in fresh {
            switch reading.status {
            case .connected:
                seenConnected.insert(id)
            case .disconnected, .invalid:
                if ownOff?.id == id {
                    ownOff = nil
                    seenConnected.remove(id)
                } else if seenConnected.remove(id) != nil, pendingDrop == nil {
                    pendingDrop = (id, now)
                }
            case .connecting, .disconnecting:
                break
            }
        }

        // A service still connecting when the window ends gets its chance; a failed reconnect
        // then alerts. Only a poll that read everything confirms: a failed read or listing
        // leaves cached readings that may be out of date, so the drop stays pending.
        if let pending = pendingDrop, now - pending.since >= Self.confirmation, !stale, !listingFailed,
           !anyConnected, !anyConnecting {
            pendingDrop = nil
            if dropped == nil {
                dropped = VPNDrop(serviceID: pending.id, name: service(pending.id)?.name ?? "VPN")
            }
        }
        return true
    }

    /// Our On was pressed: the alert and any pending Off are over.
    mutating func turnedOn(at time: TimeInterval) {
        dropped = nil
        pendingDrop = nil
        ownOff = nil
    }

    /// Our Off was pressed for this service: its disconnect is not a drop.
    mutating func turningOff(_ id: String, at time: TimeInterval) {
        ownOff = (id, time)
    }

    /// Our Off for this service was refused: the service stays as it was, so a later
    /// disconnect is a real drop again.
    mutating func offRefused(_ id: String) {
        if ownOff?.id == id { ownOff = nil }
    }

    /// The VPN tab is on screen: the user has seen it.
    mutating func tabShown() {
        dropped = nil
        pendingDrop = nil
    }

    /// Polling resumes after a pause: the next good reading is a new baseline, and nothing from
    /// before the pause alerts.
    mutating func resume() {
        baselineTaken = false
        seenConnected = []
        pendingDrop = nil
        dropped = nil
        wokeAt = nil
    }

    /// The Mac woke: the first reading `wakeSettle` later is taken as is.
    mutating func wake(at time: TimeInterval) {
        wokeAt = time
        pendingDrop = nil
    }

    // MARK: Speed

    /// Only a reading from this poll counts: a failed read leaves no sample.
    private mutating func updateSpeed(now: TimeInterval, fresh: [String: VPNReading]) {
        guard let active, let reading = fresh[active.id], reading.status == .connected,
              let bytesIn = reading.bytesIn, let bytesOut = reading.bytesOut else {
            speed = nil
            lastSample = nil
            return
        }
        defer { lastSample = (active.id, now, bytesIn, bytesOut) }
        guard let last = lastSample, last.id == active.id else {
            speed = nil
            return
        }
        let elapsed = now - last.time
        guard elapsed > 0, elapsed <= Self.speedGap else {
            speed = nil
            return
        }
        func rate(_ now: UInt64, _ before: UInt64) -> Double? {
            now >= before ? Double(now - before) / elapsed : nil
        }
        speed = VPNSpeed(down: rate(bytesIn, last.bytesIn), up: rate(bytesOut, last.bytesOut))
    }
}

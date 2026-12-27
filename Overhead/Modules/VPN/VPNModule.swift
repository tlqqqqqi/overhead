import Foundation
import Observation
import SwiftUI

/// The VPN module (minimal): which client is connected, for how long, its live speed and
/// session traffic; On and Off; a red alert when the VPN drops. Every VPN service macOS lists,
/// through SystemConfiguration.
@MainActor
@Observable
final class VPNModule: NotchModule {
    let id = "vpn"

    enum Keys {
        /// Session data, not a setting: recorded on every connect and by the tab's client menu,
        /// so it stays in UserDefaults outside the settings document.
        static let lastService = "module.vpn.lastService"
        /// The running `TrafficPeriod`, so a relaunch goes on counting.
        static let trafficPeriod = "module.vpn.trafficPeriod"
    }

    static let droppedPeekNotice = Notice(id: "vpn.dropped.peek", title: "Peek when the connection drops",
                                          defaultOn: true, kind: .peek)
    var notices: [Notice] { [Self.droppedPeekNotice] }

    /// Seconds between polls while a widget or the tab shows, and while nothing does.
    static let visibleInterval: TimeInterval = 1
    static let hiddenInterval: TimeInterval = 3
    /// Seconds between service listings.
    static let listInterval: TimeInterval = 10
    /// Seconds between connection samples while the tab shows.
    static let connectionsInterval: TimeInterval = 2
    /// Seconds between reads of the interface counters for the Overall speed chart, hidden or
    /// shown: one sysctl, no process.
    static let trafficInterval: TimeInterval = 1
    /// Seconds between writes of the Overall speed window; a quit writes at once.
    static let speedSaveInterval: TimeInterval = 60
    /// Seconds an On or Off may take before the tab says it failed.
    static let operationTimeout: TimeInterval = 15
    static let sectionSize = CGSize(width: 900, height: 320)
    static let widgetWidth: CGFloat = 200

    typealias Sleeper = @Sendable (TimeInterval) async throws -> Void

    /// An On or Off in flight, for the service captured when it was pressed.
    enum Operation: Equatable {
        case starting(VPNService, at: TimeInterval)
        case stopping(VPNService, at: TimeInterval)
    }

    enum Failure: Equatable {
        case startTimedOut(String)
        case startRefused(String)
        case stopTimedOut(String)
        case stopRefused(String)

        var text: String {
            switch self {
            case .startTimedOut(let name): "Could not turn on \(name)"
            case .startRefused(let name): "macOS refused to start \(name)"
            case .stopTimedOut(let name): "Could not turn off \(name)"
            case .stopRefused(let name): "macOS refused to stop \(name)"
            }
        }
    }

    private(set) var state = VPNState()
    private(set) var visibility: ModuleVisibility = .hidden
    private(set) var operation: Operation?
    private(set) var failure: Failure?
    private(set) var lastUsedID: String?
    /// Shell-clock time of the last poll that read everything; for "updated ... ago".
    private(set) var lastGoodPoll: TimeInterval?
    /// Wakes seen from the source.
    private(set) var wakeCount = 0
    /// The apps with TCP connections; sampled only while the tab shows.
    private(set) var connections: ConnectionsState
    /// The Mac's speed over the last two minutes with the tunnel's share, recorded every
    /// second while the module is in use, shown or not.
    private(set) var history = VPNSpeedHistory()
    /// "Drop all N apps?" is showing.
    private(set) var dropAllConfirm = false
    /// What Drop all asked about: each app's process instances when the confirm opened. Only
    /// these are cut on confirm.
    @ObservationIgnored private var dropAllSnapshot: [DropAllEntry] = []
    /// Rows whose last Drop failed, by row id, with the app's name.
    private(set) var dropFailures: [String: String] = [:]

    @ObservationIgnored private let source: any VPNSource
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let runsLoop: Bool
    @ObservationIgnored let wallClock: () -> Date
    @ObservationIgnored private let sleeper: Sleeper
    @ObservationIgnored private var context: ModuleContext?
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var wakeTask: Task<Void, Never>?
    /// On, Off, refresh and resample tasks by number; each removes itself when done.
    @ObservationIgnored private var actions: [Int: Task<Void, Never>] = [:]
    @ObservationIgnored private var nextAction = 0
    /// Set by `stop()`: work still in flight publishes nothing.
    @ObservationIgnored private var stopped = false
    /// Not in use (no tab, no widget, both notices off): nothing is polled. An On or Off in
    /// flight still finishes.
    @ObservationIgnored private var paused = false
    /// Bumped on every pause and resume: a poll that started before one is dropped.
    @ObservationIgnored private var usageEpoch = 0
    @ObservationIgnored private var serial = 0
    /// When the last committed listing was read.
    @ObservationIgnored private var listedAt: TimeInterval?
    /// Listing requests made, and the last one a committed listing covers: a listing counts
    /// only once its poll commits, so a poll never skips one still in flight.
    @ObservationIgnored private var listRequests = 1
    @ObservationIgnored private var listCovered = 0
    /// Connection samples started, and the newest one committed.
    @ObservationIgnored private var sampleSerial = 0
    @ObservationIgnored private var sampleCommitted = 0
    /// Bumped each time the tab opens or closes: a sample from another session is dropped.
    @ObservationIgnored private var tabSession = 0
    @ObservationIgnored private let connectionsSource: any ConnectionsSource
    @ObservationIgnored let cutter: any SocketCutter
    /// Reads a pid's identity now, just before a cut.
    @ObservationIgnored private let inspector: (Int32) -> ProcessIdentity
    @ObservationIgnored private let ownBundlePath: String?
    @ObservationIgnored private let bundleID: @Sendable (String) -> String?
    @ObservationIgnored private let signingTeam: @Sendable (String) -> String?
    /// The team of the installed VPN client with a bundle id; slow, asked off the main actor.
    @ObservationIgnored private let clientTeam: @Sendable (String) -> String?
    /// The listed clients' teams as of the last connections sample; a client without one here is
    /// unknown.
    @ObservationIgnored private var clientTeams: [String: String] = [:]
    @ObservationIgnored private var connectionsLoop: Task<Void, Never>?
    /// The connected service at the last poll.
    @ObservationIgnored private var connectedID: String?
    @ObservationIgnored private var trafficLoop: Task<Void, Never>?
    @ObservationIgnored private var trafficMeter = TrafficMeter()
    /// The Mac's bytes sent and received on its physical interfaces since the VPN last turned on
    /// or off or changed its tunnel; the chart's footer shows them (overall terms). Nil until
    /// the VPN's state is known.
    var trafficTotals: (sent: UInt64, received: UInt64)? { trafficPeriod.map { ($0.sent, $0.received) } }
    @ObservationIgnored private var trafficPeriod: TrafficPeriod?
    /// When the tunnel was last looked at: after a long gap, a new one may have started earlier.
    @ObservationIgnored private var tunnelSeenAt: TimeInterval?
    /// The longest time between two looks that still catches a change as it happens.
    private static let tunnelGap: TimeInterval = 10
    @ObservationIgnored private let bootSession: String
    /// Exact reads begun. One counts only if no other began before it finished: applied out of
    /// order, an older one would look like counters that began again.
    @ObservationIgnored private var exactSerial = 0
    /// Reads every interface's byte counters; nil when the read failed.
    @ObservationIgnored private let trafficCounters: @Sendable () -> [InterfaceCounters]?
    /// The same without macOS's rounding and 4 GB wrap, at the cost of a process (`ExactCounters`).
    @ObservationIgnored private let exactCounters: @Sendable () -> [InterfaceCounters]?
    /// Where the Overall speed window survives a relaunch; nil keeps it in memory.
    @ObservationIgnored private let speedStore: SpeedHistoryStore?
    /// The stored window was loaded: saves wait for it, so a save never wipes it first.
    @ObservationIgnored private var speedRestored = false
    @ObservationIgnored private var speedRestore: Task<Void, Never>?
    /// Shell-clock time of the last write.
    @ObservationIgnored private var speedSavedAt: TimeInterval?
    @ObservationIgnored private var terminationObserver: NSObjectProtocol?

    convenience init() {
        self.init(source: SCVPNSource(), speedStore: SpeedHistoryStore(url: SpeedHistoryStore.defaultURL()))
    }

    /// `runsLoop: false` leaves the timing to the caller (tests call `poll()`).
    init(source: any VPNSource, defaults: UserDefaults = .standard, runsLoop: Bool = true,
         wallClock: @escaping () -> Date = Date.init, sleeper: Sleeper? = nil,
         connections: any ConnectionsSource = LiveConnectionsSource(), cutter: any SocketCutter = LiveSocketCutter(),
         inspector: @escaping (Int32) -> ProcessIdentity = { ProcessInspector.finalIdentity(of: $0) },
         ownUID: uid_t = getuid(), ownPID: Int32 = getpid(), ownBundlePath: String? = Bundle.main.bundlePath,
         bundleID: @escaping @Sendable (String) -> String? = { BundleIdentifiers.shared.identifier(ofApp: $0) },
         signingTeam: @escaping @Sendable (String) -> String? = { SigningTeams.shared.team(of: $0) },
         clientTeam: @escaping @Sendable (String) -> String? = { SigningTeams.shared.team(ofClient: $0) },
         trafficCounters: @escaping @Sendable () -> [InterfaceCounters]? = { try? LiveNetworkReader.counters() },
         exactCounters: @escaping @Sendable () -> [InterfaceCounters]? = { ExactCounters.read() },
         bootSession: String = TrafficPeriod.currentBootSession(), speedStore: SpeedHistoryStore? = nil) {
        self.bootSession = bootSession
        self.trafficCounters = trafficCounters
        self.exactCounters = exactCounters
        self.speedStore = speedStore
        self.connectionsSource = connections
        self.cutter = cutter
        self.inspector = inspector
        self.ownBundlePath = ownBundlePath
        self.bundleID = bundleID
        self.signingTeam = signingTeam
        self.clientTeam = clientTeam
        self.connections = ConnectionsState(ownUID: ownUID, rules: ProtectionRules(
            ownPID: ownPID, ownBundlePath: ownBundlePath, bundleID: bundleID))
        self.source = source
        self.defaults = defaults
        self.runsLoop = runsLoop
        self.wallClock = wallClock
        self.sleeper = sleeper ?? { seconds in
            try await Task.sleep(for: .seconds(seconds), tolerance: .seconds(seconds * 0.1))
        }
        lastUsedID = defaults.string(forKey: Keys.lastService)
    }

    func attach(_ context: ModuleContext) {
        self.context = context
        stopped = false
        let wakes = source.wakes()
        wakeTask = Task { [weak self] in
            for await _ in wakes {
                guard let self else { return }
                self.systemDidWake()
            }
        }
        if speedRestore == nil, speedStore != nil {
            speedRestore = Task { [weak self] in await self?.restoreSpeedHistory() }
        }
        if runsLoop, speedStore != nil, terminationObserver == nil {
            // A quit writes the window at once (as System's history does).
            terminationObserver = NotificationCenter.default.addObserver(
                forName: NSApplication.willTerminateNotification, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.flushSpeedHistory() }
            }
        }
        restartLoop()
        restartTrafficLoop()
    }

    func visibilityChanged(_ visibility: ModuleVisibility) {
        if (visibility == .full) != (self.visibility == .full) { tabSession += 1 }
        self.visibility = visibility
        if visibility == .full {
            let had = state.dropped
            state.tabShown()
            published(droppedBefore: had)
        } else {
            dropAllConfirm = false
            dropAllSnapshot = []
        }
        restartLoop()
        restartConnectionsLoop()
    }

    /// Not in use: the polls stop. Resuming takes a new baseline, so a drop that happened
    /// meanwhile never alerts.
    func usageChanged(_ inUse: Bool) {
        guard inUse == paused else { return }
        paused = !inUse
        usageEpoch += 1
        trafficMeter.reset()
        if !paused {
            let had = state.dropped
            state.resume()
            published(droppedBefore: had)
        }
        restartLoop()
        restartConnectionsLoop()
        restartTrafficLoop()
    }

    var settingsContent: AnyView? { AnyView(VPNSettingsView(module: self)) }

    /// Ends the loop, the wake watch and every action in flight; a result still on its way
    /// publishes nothing.
    func stop() {
        stopped = true
        loop?.cancel()
        wakeTask?.cancel()
        connectionsLoop?.cancel()
        trafficLoop?.cancel()
        for task in actions.values { task.cancel() }
        actions = [:]
        loop = nil
        wakeTask = nil
        connectionsLoop = nil
        trafficLoop = nil
    }

    // MARK: Traffic

    /// Whether the counters are read in the background.
    var isRecordingTraffic: Bool { trafficLoop != nil }

    /// Every second while the module is in use, whatever shows: the Overall speed chart is full
    /// when the tab opens. Not in use stops it; the chart refills over two minutes on resume.
    private func restartTrafficLoop() {
        trafficLoop?.cancel()
        trafficLoop = nil
        guard runsLoop, context != nil, !paused, !stopped else { return }
        let sleeper = sleeper
        trafficLoop = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.sampleTraffic()
                do { try await sleeper(Self.trafficInterval) } catch { return }
            }
        }
    }

    /// Reads the counters off the main actor and records the speeds since the last read: the
    /// physical interfaces' total, and the tunnel's share while the VPN is connected.
    func sampleTraffic() async {
        guard let context, !stopped, !paused else { return }
        let read = trafficCounters
        let readExact = visibility == .full ? exactCounters : nil
        if readExact != nil { exactSerial += 1 }
        let exactSerial = exactSerial
        let (interfaces, exact) = await Task.detached { (read(), readExact?()) }.value
        guard !stopped, !paused else { return }
        guard let interfaces else {
            trafficMeter.reset()
            return
        }
        let now = context.now()
        var tunnel: String?
        if let reading = state.activeReading, reading.status == .connected { tunnel = reading.interface }
        let traffic = TrafficReading(interfaces, tunnel: tunnel)
        // Without an exact read the last one stands: a masked total could be 4 GB short.
        if let exact, exactSerial == self.exactSerial { trafficPeriod?.add(exact) }
        let rates = trafficMeter.sample(traffic, at: now)
        if let rates { history.record(total: rates.total, tunnel: rates.tunnel, at: now) }
        if speedRestored, speedStore != nil, now - (speedSavedAt ?? now) >= Self.speedSaveInterval {
            await persistSpeedHistory()
        }
    }

    /// Starts Sent and Received over when the VPN turned on or off or changed its tunnel. The
    /// counters are read exactly at that moment, whatever shows; a failed read is tried again
    /// at the next poll.
    private func followTunnel(serial: Int) async {
        guard let context, let tunnel = TunnelIdentity(state) else { return }
        let now = context.now()
        if trafficPeriod == nil { trafficPeriod = storedPeriod(tunnel) }
        if let period = trafficPeriod, period.tunnel.isSame(as: tunnel) {
            trafficPeriod?.confirm(tunnel)
            tunnelSeenAt = now
            return
        }
        let read = exactCounters
        exactSerial += 1
        let exactSerial = exactSerial
        guard let counters = await Task.detached(operation: { read() }).value,
              !stopped, !paused, serial == self.serial, exactSerial == self.exactSerial else { return }
        // Connected before Overhead looked: the tunnel's own counter tells what it moved so far.
        let caught = tunnelSeenAt.map { now - $0 <= Self.tunnelGap } ?? false
        let carried = caught ? nil : tunnel.interface.flatMap { name in counters.first { $0.name == name } }
        trafficPeriod = TrafficPeriod(tunnel: tunnel, bootSession: bootSession, counters: counters, carried: carried)
        tunnelSeenAt = now
        storePeriod()
    }

    /// The period a previous run left, when it is of this startup and still the same tunnel.
    private func storedPeriod(_ tunnel: TunnelIdentity) -> TrafficPeriod? {
        guard let data = defaults.data(forKey: Keys.trafficPeriod),
              let period = try? JSONDecoder().decode(TrafficPeriod.self, from: data),
              period.bootSession == bootSession, period.tunnel.isSame(as: tunnel) else { return nil }
        return period
    }

    private func storePeriod() {
        guard let trafficPeriod, let data = try? JSONEncoder().encode(trafficPeriod) else { return }
        defaults.set(data, forKey: Keys.trafficPeriod)
    }

    // MARK: Speed window on disk

    /// Loads the stored window once, laid on the shell clock under anything recorded since,
    /// joined to the live line with the closed time squeezed out (no break in the chart).
    func restoreSpeedHistory() async {
        guard !speedRestored, let speedStore, let context else { return }
        let archive = await speedStore.load()
        guard !speedRestored else { return }
        speedRestored = true
        let now = context.now()
        speedSavedAt = now
        history.restore(archive.restored(now: now, wallNow: wallClock()))
        history.prune(now: now)
    }

    /// The window on the wall clock, now.
    private func speedArchive() -> SpeedHistoryArchive? {
        guard speedRestored, let context else { return nil }
        let now = context.now()
        history.prune(now: now)
        speedSavedAt = now
        return SpeedHistoryArchive(history, now: now, wallNow: wallClock())
    }

    /// Writes the window; skipped until the stored one was loaded.
    func persistSpeedHistory() async {
        storePeriod()
        guard let speedStore, let archive = speedArchive() else { return }
        await speedStore.save(archive)
    }

    /// The quit notification is the last chance and returns before the process ends, so it
    /// waits up to two seconds for the write, which runs on the store's actor.
    private func flushSpeedHistory() {
        storePeriod()
        guard let speedStore, let archive = speedArchive() else { return }
        let done = DispatchSemaphore(value: 0)
        Task.detached {
            await speedStore.save(archive)
            done.signal()
        }
        _ = done.wait(timeout: .now() + 2)
    }

    // MARK: Polling

    var pollInterval: TimeInterval { visibility == .hidden ? Self.hiddenInterval : Self.visibleInterval }

    /// One loop at the current cadence, restarted on every visibility change so a faster one
    /// starts at once.
    private func restartLoop() {
        loop?.cancel()
        loop = nil
        guard runsLoop, context != nil, !paused else { return }
        let sleeper = sleeper
        loop = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.poll()
                let interval = self.pollInterval
                do { try await sleeper(interval) } catch { return }
            }
        }
    }

    /// Reads the service list when due, every service's status, and the active one's traffic
    /// while visible, then commits all of it together unless a newer poll already committed.
    func poll() async {
        guard let context, !stopped, !paused else { return }
        serial += 1
        let serial = serial
        let epoch = usageEpoch
        let now = context.now()
        let visible = visibility != .hidden
        let request = listRequests
        var listing: VPNServicesResult?
        if request > listCovered || listedAt.map({ now - $0 >= Self.listInterval }) ?? true {
            listing = await source.services()
        }
        let services: [VPNService]
        if case .services(let listed)? = listing { services = listed } else { services = state.services }
        var results: [String: VPNReadResult] = [:]
        for service in services {
            results[service.id] = await source.reading(service.id, statistics: false)
        }
        if visible, let active = VPNState.activeID(in: results.compactMapValues(\.reading), services: services) {
            results[active] = await source.reading(active, statistics: true)
        }
        guard !stopped, epoch == usageEpoch else { return }
        if results.values.contains(.notFound) { listRequests += 1 }
        let had = state.dropped
        guard state.apply(VPNPoll(serial: serial, time: now, services: listing, results: results)) else { return }
        if listing != nil {
            listedAt = now
            listCovered = max(listCovered, request)
        }
        if !state.stale, !state.listFailed { lastGoodPoll = now }
        settleOperation(now: now)
        // Remembered once per connection: a choice made while it is on stays.
        let connected = state.active.flatMap { state.readings[$0.id]?.status == .connected ? $0.id : nil }
        if let connected, connected != connectedID, lastUsedID != connected { remember(connected) }
        connectedID = connected
        closeStaleConfirm()
        published(droppedBefore: had)
        await followTunnel(serial: serial)
    }

    private func settleOperation(now: TimeInterval) {
        guard let operation else { return }
        switch operation {
        case .starting(let service, let at):
            if state.readings[service.id]?.status == .connected {
                self.operation = nil
            } else if now - at >= Self.operationTimeout {
                self.operation = nil
                failure = .startTimedOut(service.name)
            }
        case .stopping(let service, let at):
            let status = state.readings[service.id]?.status
            if status == .disconnected || status == .invalid || status == nil {
                self.operation = nil
            } else if now - at >= Self.operationTimeout {
                self.operation = nil
                failure = .stopTimedOut(service.name)
            }
        }
    }

    // MARK: Connections

    /// Samples every 2 s while the tab shows, from the moment it opens; nothing otherwise.
    private func restartConnectionsLoop() {
        connectionsLoop?.cancel()
        connectionsLoop = nil
        guard runsLoop, context != nil, visibility == .full, !paused else { return }
        let sleeper = sleeper
        connectionsLoop = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.sampleConnections()
                do { try await sleeper(Self.connectionsInterval) } catch { return }
            }
        }
    }

    /// Runs nettop (off the main actor) once, only while the tab shows. A sample commits only
    /// if it is newer than the last one committed and the tab has stayed open since it started.
    func sampleConnections() async {
        guard visibility == .full, let context, !stopped else { return }
        sampleSerial += 1
        let serial = sampleSerial
        let session = tabSession
        let result = await connectionsSource.read()
        let readAt = context.now()
        let teams = await readTeams(for: result)
        guard !stopped, visibility == .full, session == tabSession, serial > sampleCommitted else { return }
        sampleCommitted = serial
        clientTeams = teams
        connections.rules = protectionRules
        connections.apply(result, at: readAt)
        closeStaleConfirm()
        if let rows = connections.rows {
            let ids = Set(rows.map(\.id))
            dropFailures = dropFailures.filter { ids.contains($0.key) }
        }
    }

    /// Signatures take milliseconds each, so the clients' and the sampled apps' are read here,
    /// off the main actor; the rules then find the apps' in the cache.
    private func readTeams(for result: ConnectionsReadResult) async -> [String: String] {
        let providers = state.services.compactMap(\.provider)
        let ownUID = connections.ownUID
        let (clientTeam, signingTeam) = (clientTeam, signingTeam)
        return await Task.detached(priority: .utility) {
            if case .sample(_, let identities) = result {
                let paths = identities.values.filter { $0.uid == ownUID }.compactMap(\.path)
                for code in Set(paths.map(ProtectionRules.signedCode)) { _ = signingTeam(code) }
            }
            return Dictionary(providers.compactMap { id in clientTeam(id).map { (id, $0) } }, uniquingKeysWith: { a, _ in a })
        }.value
    }

    /// What protects a process now: Overhead, and the clients of the services listed now.
    var protectionRules: ProtectionRules {
        let providers = state.services.compactMap(\.provider)
        let teams = providers.map { clientTeams[$0] }
        return ProtectionRules(ownPID: connections.ownPID, ownBundlePath: ownBundlePath, providers: providers,
                               clientTeams: Set(teams.compactMap { $0 }), clientTeamUnknown: teams.contains(nil),
                               bundleID: bundleID, signingTeam: signingTeam)
    }

    /// A VPN is on, or may be, whose app cannot be told (no client named, or that app's
    /// signature is unknown): any app listed may be part of it, so Drop all is off. Each row's
    /// own Drop still works.
    var dropAllBlocked: Bool {
        state.services.contains { service in
            guard !service.isBuiltIn, service.provider.flatMap({ clientTeams[$0] }) == nil else { return false }
            let status = state.readings[service.id]?.status
            return status != .disconnected && status != .invalid
        }
    }

    /// The VPN services and their status are known now.
    private var servicesKnown: Bool { state.loaded && !state.stale && !state.listFailed }

    private var dropAllAllowed: Bool {
        dropAvailable && !connections.failed && servicesKnown && !dropAllBlocked
    }

    /// The call exists and Overhead is not running as root.
    var dropAvailable: Bool { cutter.isAvailable && LiveSocketCutter.callerMayCut(uid: connections.ownUID) }

    /// A row gets a Drop button: the call exists, the last sample was good, and the row has a
    /// verified process and no protection.
    func canDrop(_ row: ConnectionRow) -> Bool {
        dropAvailable && !connections.failed && !DropPlan.targets([row], ownPID: connections.ownPID).isEmpty
    }

    /// "Could not drop <app>" after a failed Drop of that row.
    func dropFailure(for row: ConnectionRow) -> String? {
        dropFailures[row.id].map { "Could not drop \($0)" }
    }

    /// Drops every internet socket of the clicked row's processes; the app keeps running.
    /// Only the processes both the clicked row and the last sample hold are cut: a pid reused
    /// since the click, or a helper that appeared after it, is not.
    func drop(_ row: ConnectionRow) {
        guard let current = connections.rows?.first(where: { $0.id == row.id }), canDrop(current) else { return }
        let live = Set(DropPlan.targets([current], ownPID: connections.ownPID))
        let clicked = DropPlan.targets([row], ownPID: connections.ownPID)
        guard !clicked.isEmpty else { return }
        cut([DropAllEntry(rowID: row.id, name: current.name, instances: clicked.filter(live.contains),
                          missing: clicked.contains { !live.contains($0) })])
        resampleSoon()
    }

    /// The apps Drop all would cut; while its confirm shows, the apps it asked about. None
    /// after a failed sample.
    var dropAllCount: Int {
        if connections.failed || !servicesKnown { return 0 }
        if dropAllConfirm { return dropAllSnapshot.count }
        return DropPlan.apps(connections.rows ?? [], ownPID: connections.ownPID)
    }

    /// The first click of Drop all: ask inline, and freeze what is asked about.
    func askDropAll() {
        guard dropAllAllowed else { return }
        let snapshot = (connections.rows ?? []).compactMap { row -> DropAllEntry? in
            let targets = DropPlan.allTargets([row], ownPID: connections.ownPID)
            return targets.isEmpty ? nil : DropAllEntry(rowID: row.id, name: row.name, instances: targets)
        }
        guard !snapshot.isEmpty else { return }
        dropAllSnapshot = snapshot
        dropAllConfirm = true
        // The list may be 10 s old: a VPN set up since then is known before the confirm.
        refresh()
    }

    /// A confirm whose Drop would do nothing any more goes away.
    private func closeStaleConfirm() {
        if dropAllConfirm, !dropAllAllowed { cancelDropAll() }
    }

    func cancelDropAll() {
        dropAllConfirm = false
        dropAllSnapshot = []
    }

    /// The confirm's Drop: only the process instances the confirm asked about, each checked
    /// live again (still the same process, still not protected).
    func confirmDropAll() {
        guard dropAllConfirm else { return }
        let snapshot = dropAllSnapshot
        dropAllConfirm = false
        dropAllSnapshot = []
        guard dropAllAllowed else { return }
        cut(snapshot, inAll: true)
        resampleSoon()
    }

    /// Each process is checked again just before its cut; one that exited, was replaced by
    /// another process on the same pid, changed owner or executable, or became protected is
    /// skipped, and its row says it could not be dropped.
    private func cut(_ entries: [DropAllEntry], inAll: Bool = false) {
        guard !connections.failed, dropAvailable else { return }
        let rules = protectionRules
        for entry in entries {
            var ok = !entry.missing
            for target in entry.instances {
                guard DropPlan.stillSame(target, now: inspector(target.pid), ownUID: connections.ownUID, rules: rules,
                                         inAll: inAll) else {
                    ok = false
                    continue
                }
                if !cutter.cut(pid: target.pid) { ok = false }
            }
            dropFailures[entry.rowID] = ok ? nil : entry.name
        }
    }

    private func resampleSoon() {
        run { [weak self] in await self?.sampleConnections() }
    }

    /// Runs an action and forgets its handle when it ends.
    private func run(_ work: @escaping @MainActor () async -> Void) {
        guard !stopped else { return }
        nextAction += 1
        let number = nextAction
        actions[number] = Task { [weak self] in
            // A task cancelled by stop() before it began runs nothing.
            if !Task.isCancelled, self?.stopped == false { await work() }
            self?.actions[number] = nil
        }
    }

    private func systemDidWake() {
        wakeCount += 1
        trafficMeter.reset()
        state.wake(at: context?.now() ?? 0)
    }

    /// Action tasks not finished yet (tests).
    var pendingActions: Int { actions.count }

    /// Waits for the On or Off requests in flight and the polls they started (tests, render).
    func settle() async {
        while let (number, task) = actions.min(by: { $0.key < $1.key }) {
            await task.value
            actions[number] = nil
        }
    }

    // MARK: Actions

    /// The service On connects now.
    var target: VPNService? { state.target(lastUsed: lastUsedID) }

    /// On: starts `service`, else the target, captured now.
    func turnOn(_ service: VPNService? = nil) {
        guard operation == nil, let service = service ?? target, let context else { return }
        let had = state.dropped
        let now = context.now()
        state.turnedOn(at: now)
        operation = .starting(service, at: now)
        failure = nil
        listRequests += 1
        published(droppedBefore: had)
        let source = source
        run { [weak self] in
            guard let live = self, !live.stopped, !Task.isCancelled else { return }
            let accepted = await source.start(service.id)
            guard let self, !self.stopped else { return }
            if !accepted, self.operation == .starting(service, at: now) {
                self.operation = nil
                self.failure = .startRefused(service.name)
            }
            await self.poll()
        }
    }

    /// Off: stops the active service, captured now.
    func turnOff() {
        guard operation == nil, let service = state.active, let context else { return }
        let now = context.now()
        state.turningOff(service.id, at: now)
        operation = .stopping(service, at: now)
        failure = nil
        let source = source
        run { [weak self] in
            guard let live = self, !live.stopped, !Task.isCancelled else { return }
            let accepted = await source.stop(service.id)
            guard let self, !self.stopped else { return }
            if !accepted { self.state.offRefused(service.id) }
            if !accepted, self.operation == .stopping(service, at: now) {
                self.operation = nil
                self.failure = .stopRefused(service.name)
            }
            await self.poll()
        }
    }

    /// The error state's one action: list the services and read them again now.
    func refresh() {
        listRequests += 1
        run { [weak self] in await self?.poll() }
    }

    /// The client menu: the service On connects next.
    func choose(_ service: VPNService) {
        remember(service.id)
    }

    private func remember(_ id: String) {
        lastUsedID = id
        defaults.set(id, forKey: Keys.lastService)
    }

    /// The service Reconnect starts: the one that dropped, while it is still listed and
    /// enabled; nil otherwise, never another service.
    var reconnectService: VPNService? {
        guard let drop = state.dropped, let service = state.service(drop.serviceID), service.enabled else { return nil }
        return service
    }

    /// Reconnect from the tab: On for the service that dropped, or nothing.
    func reconnect() {
        guard let service = reconnectService else { return }
        turnOn(service)
    }

    // MARK: What the views read

    var pendingLabel: String? {
        switch operation {
        case .starting: "Connecting…"
        case .stopping: "Disconnecting…"
        case nil: nil
        }
    }

    var errorText: String? { failure?.text }

    /// The shell clock now, for the graph's right edge.
    var clockNow: TimeInterval? { context?.now() }

    /// Seconds since the last complete poll when the last one was not; nil when current.
    var staleAge: TimeInterval? {
        guard state.stale || state.listFailed, let context else { return nil }
        return context.now() - (lastGoodPoll ?? context.now())
    }

    // MARK: Shell

    static let peekKey = "vpn.dropped"

    /// A new drop is announced once, with a peek; it takes no shoulder. A cleared one withdraws
    /// its queued peek.
    private func published(droppedBefore: VPNDrop?) {
        guard state.dropped != droppedBefore else { return }
        if let drop = state.dropped {
            context?.peek(PeekItem(key: Self.peekKey, text: "VPN dropped - \(drop.name)", symbol: "lock.open.fill",
                                   tint: .red, section: .vpn, notice: Self.droppedPeekNotice.id))
        } else {
            context?.withdrawPeek(Self.peekKey)
        }
        context?.changed()
    }

    var section: ModuleSection? {
        ModuleSection(id: .vpn, title: "Connection", symbol: "lock.shield", size: Self.sectionSize) {
            AnyView(VPNTab(module: self))
        }
    }

    var widgets: [ModuleWidget] {
        [ModuleWidget(id: "vpn", title: "Connection", width: Self.widgetWidth) {
            AnyView(VPNWidget(module: self))
        }]
    }
}

/// What one Drop or Drop all cuts for one row: its process instances, frozen at the click or
/// when the confirm opened. `missing`: a clicked process the last sample no longer holds.
struct DropAllEntry: Equatable {
    var rowID: String
    var name: String
    var instances: [ProcessInstance]
    var missing = false
}

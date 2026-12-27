import Foundation
import Testing
@testable import Overhead

/// The VPN source in tests: scripted services and readings, a log of every call, and wakes
/// on demand. It never touches a real connection.
actor FakeVPNSource: VPNSource {
    var list: VPNServicesResult = .services(VPNFixture.all)
    /// Each service's status read; absent ones read disconnected.
    var statuses: [String: VPNReadResult] = [:]
    /// Traffic returned when statistics are asked for.
    var traffic: [String: (UInt64, UInt64)] = [:]
    var startAccepted = true
    var stopAccepted = true
    /// The next listing waits for `releaseList()`, answering what the list was when asked.
    var holdsNextList = false
    private var listGate: CheckedContinuation<Void, Never>?

    private(set) var listCalls = 0
    private(set) var reads: [(id: String, statistics: Bool)] = []
    private(set) var started: [String] = []
    private(set) var stopped: [String] = []

    private let wakeStream: AsyncStream<Void>
    private let wakeContinuation: AsyncStream<Void>.Continuation

    init() {
        (wakeStream, wakeContinuation) = AsyncStream<Void>.makeStream()
    }

    func update(_ change: @Sendable (isolated FakeVPNSource) -> Void) { change(self) }

    func clearLog() {
        listCalls = 0
        reads = []
    }

    func services() async -> VPNServicesResult {
        listCalls += 1
        let answer = list
        if holdsNextList {
            holdsNextList = false
            await withCheckedContinuation { listGate = $0 }
        }
        return answer
    }

    var holdingList: Bool { listGate != nil }

    func releaseList() {
        listGate?.resume()
        listGate = nil
    }

    func reading(_ id: String, statistics: Bool) -> VPNReadResult {
        reads.append((id, statistics))
        let result = statuses[id] ?? VPNFixture.off
        guard statistics, case .reading(var reading) = result, let (down, up) = traffic[id] else { return result }
        reading.bytesIn = down
        reading.bytesOut = up
        return .reading(reading)
    }

    func start(_ id: String) -> Bool {
        started.append(id)
        return startAccepted
    }

    func stop(_ id: String) -> Bool {
        stopped.append(id)
        return stopAccepted
    }

    nonisolated func wakes() -> AsyncStream<Void> { wakeStream }

    nonisolated func wake() { wakeContinuation.yield() }
}

/// Connections in tests: a scripted nettop result and a count of reads. While `holds` is set,
/// each read waits until `release(_:with:)` answers it, in any order.
actor FakeConnectionsSource: ConnectionsSource {
    var result: ConnectionsReadResult = .sample(ConnectionsParser.parse(NettopFixture.text), NettopFixture.identities)
    var holds = false
    private(set) var reads = 0
    private var waiting: [Int: CheckedContinuation<ConnectionsReadResult, Never>] = [:]

    func update(_ change: @Sendable (isolated FakeConnectionsSource) -> Void) { change(self) }

    func read() async -> ConnectionsReadResult {
        reads += 1
        guard holds else { return result }
        let number = reads
        return await withCheckedContinuation { waiting[number] = $0 }
    }

    /// The numbers (1-based, in call order) of the reads waiting for an answer.
    var held: [Int] { waiting.keys.sorted() }

    func release(_ number: Int, with result: ConnectionsReadResult) {
        waiting.removeValue(forKey: number)?.resume(returning: result)
    }
}

/// The process table a Drop checks just before cutting: what each pid is now. Starts as the
/// fixture's identities; tests replace a pid to stand for an exit and a reused pid.
final class FakeProcessTable: @unchecked Sendable {
    var identities: [Int32: ProcessIdentity]

    init(_ identities: [Int32: ProcessIdentity] = NettopFixture.identities) {
        self.identities = identities
    }

    func identity(of pid: Int32) -> ProcessIdentity {
        identities[pid] ?? ProcessIdentity(uid: nil, path: nil)
    }
}

/// A module context that records what the module asks of the shell.
@MainActor
final class VPNShellRecorder {
    var now: TimeInterval = 100
    private(set) var changes = 0
    private(set) var peeks: [PeekItem] = []
    private(set) var withdrawn: [String] = []

    lazy var context = ModuleContext(
        now: { [weak self] in self?.now ?? 0 },
        changed: { [weak self] in self?.changes += 1 },
        peek: { [weak self] in self?.peeks.append($0) },
        showSection: { _ in },
        holdOpen: { _, _ in },
        withdraw: { [weak self] in self?.withdrawn.append($0) }
    )
}

/// A module on a fake source with its own defaults, attached to a recorder, not polling by
/// itself: tests call `poll()` after moving the clock.
/// Interface byte counters in tests: `en0` for the Mac, `utun4` for the tunnel.
final class FakeTrafficCounters: @unchecked Sendable {
    private let lock = NSLock()
    private var interfaces: [InterfaceCounters] = []
    private var exact: [InterfaceCounters]? = []
    private var exactReads = 0
    private var gate: DispatchSemaphore?
    private var held = false

    func set(en0: (UInt64, UInt64), utun4: (UInt64, UInt64)? = nil) {
        var list = [InterfaceCounters(name: "en0", bytesIn: en0.0, bytesOut: en0.1)]
        if let utun4 { list.append(InterfaceCounters(name: "utun4", bytesIn: utun4.0, bytesOut: utun4.1)) }
        lock.withLock {
            interfaces = list
            exact = list
        }
    }

    func read() -> [InterfaceCounters]? { lock.withLock { interfaces } }

    func setExact(_ counters: [InterfaceCounters]?) { lock.withLock { exact = counters } }

    func readExact() -> [InterfaceCounters]? {
        let (counters, gate) = lock.withLock {
            exactReads += 1
            defer { gate = nil }
            if gate != nil { held = true }
            return (exact, gate)
        }
        _ = gate?.wait(timeout: .now() + 5)
        return counters
    }

    /// The next exact read takes its counters, then finishes only when the gate is signalled.
    func holdNextExactRead() -> DispatchSemaphore {
        let new = DispatchSemaphore(value: 0)
        lock.withLock {
            gate = new
            held = false
        }
        return new
    }

    var isHolding: Bool { lock.withLock { held } }

    var exactReadCount: Int { lock.withLock { exactReads } }
}

@MainActor
struct VPNModuleRig {
    let module: VPNModule
    let traffic: FakeTrafficCounters
    let source: FakeVPNSource
    let shell: VPNShellRecorder
    let defaults: UserDefaults
    let connections: FakeConnectionsSource
    let cutter: FakeSocketCutter
    let processes: FakeProcessTable

    static let wallNow = Date(timeIntervalSince1970: 1_000 + 2 * 3_600 + 14 * 60)

    init(lastUsed: String? = nil, sleeper: VPNModule.Sleeper? = nil, cutterAvailable: Bool = true,
         ownUID: uid_t = NettopFixture.me, bundleIDs: [String: String] = [:],
         teams: [String: String] = [:], clientTeams: [String: String] = VPNFixture.clientTeams, speedStore: SpeedHistoryStore? = nil,
         defaults given: UserDefaults? = nil, bootSession: String = "boot-1") {
        source = FakeVPNSource()
        connections = FakeConnectionsSource()
        cutter = FakeSocketCutter(available: cutterAvailable)
        let processes = FakeProcessTable()
        self.processes = processes
        let traffic = FakeTrafficCounters()
        self.traffic = traffic
        defaults = given ?? UserDefaults(suiteName: "overhead.tests.vpn.\(UUID().uuidString)")!
        if let lastUsed { defaults.set(lastUsed, forKey: VPNModule.Keys.lastService) }
        module = VPNModule(source: source, defaults: defaults, runsLoop: sleeper != nil,
                           wallClock: { VPNModuleRig.wallNow }, sleeper: sleeper, connections: connections,
                           cutter: cutter, inspector: { processes.identity(of: $0) }, ownUID: ownUID,
                           ownPID: NettopFixture.ownPID, ownBundlePath: ProtectionFixture.ownBundle,
                           bundleID: { bundleIDs[$0] ?? NettopFixture.bundleIDs[$0] },
                           signingTeam: { teams[$0] }, clientTeam: { clientTeams[$0] }, trafficCounters: { traffic.read() }, exactCounters: { traffic.readExact() },
                           bootSession: bootSession, speedStore: speedStore)
        shell = VPNShellRecorder()
        module.attach(shell.context)
    }

    func set(_ id: String, _ result: VPNReadResult, traffic: (UInt64, UInt64)? = nil) async {
        await source.update {
            $0.statuses[id] = result
            if let traffic { $0.traffic[id] = traffic }
        }
        // The tunnel's bytes cross en0 too: the Mac's counters mirror the tunnel's.
        if let traffic { self.traffic.set(en0: traffic, utun4: traffic) }
    }

    /// Moves the clock and polls once.
    func poll(after seconds: TimeInterval = 1) async {
        shell.now += seconds
        await module.poll()
        await module.sampleTraffic()
    }

    /// Moves the clock and reads the interface counters once.
    func sampleTraffic(after seconds: TimeInterval = 1) async {
        shell.now += seconds
        await module.sampleTraffic()
    }

    /// Moves the clock and samples the connections once.
    func sampleConnections(after seconds: TimeInterval = 2) async {
        shell.now += seconds
        await module.sampleConnections()
    }

    func poll(times: Int, every seconds: TimeInterval = 1) async {
        for _ in 0..<times { await poll(after: seconds) }
    }
}

@MainActor
/// Waits on the clock, not a count of yields (#28): under the full suite's load 2,000 yields
/// passed before a loop sleeping 5 ms between polls had moved on. The clock alone is not
/// enough either (#48): when other tests hold the main actor past the deadline, the awaited
/// work has had no turn yet, so the wait also takes at least `minimumSteps` turns of its own.
func spinVPN(minimumSteps: Int = 500, until condition: () async -> Bool) async {
    let deadline = Date().addingTimeInterval(30)
    var steps = 0
    while Date() < deadline || steps < minimumSteps {
        if await condition() { return }
        steps += 1
        await Task.yield()
        try? await Task.sleep(for: .milliseconds(1))
    }
}

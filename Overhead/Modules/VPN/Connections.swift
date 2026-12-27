import Foundation

// The VPN tab's "Connections" list: the user's own apps with established TCP
// sockets, one row per app, from `nettop -L 1 -m tcp -n -x -J bytes_in,bytes_out,state`
//. Parsing and the rules are pure; the live source runs nettop.

/// One TCP socket row of nettop: `tcp4 a:port<->b:port,State,bytes_in,bytes_out,`.
struct NettopSocket: Equatable, Sendable {
    var endpoint: String
    var state: String
    var bytesIn: UInt64
    var bytesOut: UInt64

    var isEstablished: Bool { state == "Established" }
}

/// A process row (`name.pid,,in,out,`) and the socket rows under it.
struct NettopProcess: Equatable, Sendable {
    var name: String
    var pid: Int32
    var sockets: [NettopSocket]
}

enum ConnectionsParser {
    /// Process rows start a block; socket rows (`tcp4 ` / `tcp6 `) belong to the block above.
    /// nettop cuts names to 15 characters and a name may hold commas: the pid is the digits
    /// after the last dot before a `,,`. Any other line (the header, junk, a process row whose
    /// pid cannot be read) ends the block, and the sockets under it are skipped until the next
    /// process row: they never join the process above.
    static func parse(_ text: String) -> [NettopProcess] {
        var processes: [NettopProcess] = []
        var inBlock = false
        for line in text.split(whereSeparator: \.isNewline) {
            if line.hasPrefix("tcp4 ") || line.hasPrefix("tcp6 ") {
                let fields = line.split(separator: ",", omittingEmptySubsequences: false)
                guard inBlock, fields.count >= 4 else { continue }
                processes[processes.count - 1].sockets.append(NettopSocket(
                    endpoint: String(fields[0]),
                    state: String(fields[1]),
                    bytesIn: counter(fields[2]),
                    bytesOut: counter(fields[3])
                ))
            } else if let (name, pid) = header(line) {
                processes.append(NettopProcess(name: name, pid: pid, sockets: []))
                inBlock = true
            } else {
                inBlock = false
            }
        }
        return processes
    }

    /// `name.pid,,in,out,`: the first `,,` preceded by `.digits`.
    private static func header(_ line: Substring) -> (String, Int32)? {
        var searchStart = line.startIndex
        while let range = line.range(of: ",,", range: searchStart..<line.endIndex) {
            let head = line[..<range.lowerBound]
            if let dot = head.lastIndex(of: "."), dot > head.startIndex {
                let digits = head[head.index(after: dot)...]
                if !digits.isEmpty, digits.allSatisfy(\.isASCII), digits.allSatisfy(\.isNumber), let pid = Int32(digits) {
                    return (String(head[..<dot]), pid)
                }
            }
            searchStart = line.index(after: range.lowerBound)
        }
        return nil
    }

    private static func counter(_ field: Substring) -> UInt64 {
        UInt64(field.trimmingCharacters(in: .whitespaces)) ?? 0
    }
}

/// When a process started (`pbi_start_tvsec` / `pbi_start_tvusec`): with its pid, it names one
/// process instance, so a pid reused by a later process reads as another one.
struct ProcessStart: Equatable, Hashable, Sendable {
    var seconds: UInt64
    var microseconds: UInt64
}

/// Who a process belongs to, where its executable is, the folder it works in and when it
/// started; nil fields when they could not be read.
struct ProcessIdentity: Equatable, Sendable {
    var uid: uid_t?
    var path: String?
    /// Names a command-line agent's row ("Claude Code · Overhead").
    var cwd: String?
    var start: ProcessStart?

    init(uid: uid_t?, path: String?, cwd: String? = nil, start: ProcessStart? = nil) {
        self.uid = uid
        self.path = path
        self.cwd = cwd
        self.start = start
    }
}

/// One process as sampled, for a Drop to check just before it cuts that it is still the same
/// process (`DropPlan.stillSame`).
struct ProcessInstance: Equatable, Hashable, Sendable {
    var pid: Int32
    var start: ProcessStart
    var path: String
}

/// What a source read: nettop's processes with the identities of their pids, or a failure.
enum ConnectionsReadResult: Sendable {
    case sample([NettopProcess], [Int32: ProcessIdentity])
    case failed
}

/// The app a process counts under: the outermost `.app` bundle of its executable (helpers join
/// their app), its own `.appex` when it runs inside one (a VPN tunnel stays its own row), else
/// the process itself. Name and icon follow the shared rules (`ProcessNaming`, app scope).
struct ConnectionGroup: Equatable {
    var key: String
    var name: String
    var icon: ProcessDisplay.Icon
    var bundlePath: String?
    var isTunnel: Bool
    var isOwn: Bool

    init(pid: Int32, nettopName: String, path: String?, cwd: String? = nil, ownPID: Int32) {
        isOwn = pid == ownPID
        let display = ProcessNaming.display(path: path, processName: nettopName, cwd: cwd, scope: .app)
        name = display.name
        icon = display.icon
        if let path, let appex = ProtectionRules.extensionBundle(in: path) {
            key = appex
            bundlePath = appex
            isTunnel = true
        } else if let path, let app = ProcessNaming.outerApp(in: path), case .bundle = display.icon {
            key = app
            bundlePath = app
            isTunnel = false
        } else {
            // A command-line tool or agent: one row per process.
            key = "pid:\(pid)"
            bundlePath = nil
            isTunnel = false
        }
    }
}

/// One app in the list.
struct ConnectionRow: Identifiable, Equatable, Sendable {
    var id: String
    var name: String
    var pids: [Int32]
    var bundlePath: String?
    /// Established TCP sockets.
    var connections: Int
    /// Bytes per second; nil before a second sample or after a gap.
    var down: Double?
    var up: Double?
    var icon: ProcessDisplay.Icon = .terminal
    /// Why the row is never dropped (`ProtectionRules`): any of its processes protected
    /// protects the whole app.
    var protection: ProtectionReason?
    /// The processes Drop may cut, as sampled: those with a readable executable path, a known
    /// start time and no protection. A process whose path could not be read may be the
    /// tunnel: it stays listed but is never a candidate.
    var instances: [ProcessInstance] = []
    /// One of its processes may belong to a VPN client (`ProtectionRules.isUnidentified`): Drop
    /// all leaves the app out, its own Drop still works.
    var isUnidentified = false

    var traffic: Double { (down ?? 0) + (up ?? 0) }
    /// Rows Drop all skips and that get no Drop button.
    var isProtected: Bool { protection != nil }
    var isTunnel: Bool { protection == .tunnel }
    var isOwn: Bool { protection == .own }
}

/// The list's rules as a plain value with a manual clock: own-uid established sockets grouped
/// per app, per-app speed from two samples, protection and sorting.
struct ConnectionsState {
    /// The longest gap between two samples that still gives a speed.
    static let speedGap: TimeInterval = 5

    let ownUID: uid_t
    /// What protects a process; the module refreshes the providers before each sample.
    var rules: ProtectionRules
    var ownPID: Int32 { rules.ownPID }
    /// nil until the first good sample.
    private(set) var rows: [ConnectionRow]?
    /// The last read failed: the rows shown are the last good ones.
    private(set) var failed = false

    private var lastCounters: [String: (bytesIn: UInt64, bytesOut: UInt64)] = [:]
    private var lastTime: TimeInterval?

    init(ownUID: uid_t, rules: ProtectionRules) {
        self.ownUID = ownUID
        self.rules = rules
    }

    mutating func apply(_ result: ConnectionsReadResult, at time: TimeInterval) {
        guard case .sample(let processes, let identities) = result else {
            failed = true
            lastCounters = [:]
            lastTime = nil
            return
        }
        failed = false
        let elapsed = lastTime.map { time - $0 }
        let measurable = elapsed.map { $0 > 0 && $0 <= Self.speedGap } ?? false

        var grouped: [String: ConnectionRow] = [:]
        var order: [String] = []
        var counters: [String: (bytesIn: UInt64, bytesOut: UInt64)] = [:]
        for process in processes {
            guard let identity = identities[process.pid], identity.uid == ownUID else { continue }
            let established = process.sockets.filter(\.isEstablished)
            guard !established.isEmpty else { continue }
            let group = ConnectionGroup(pid: process.pid, nettopName: process.name, path: identity.path, cwd: identity.cwd,
                                        ownPID: ownPID)
            var row = grouped[group.key] ?? ConnectionRow(
                id: group.key, name: group.name, pids: [], bundlePath: group.bundlePath, connections: 0,
                down: measurable ? 0 : nil, up: measurable ? 0 : nil, icon: group.icon)
            if grouped[group.key] == nil { order.append(group.key) }
            row.pids.append(process.pid)
            let reason: ProtectionReason? = if let path = identity.path {
                rules.reason(pid: process.pid, uid: identity.uid, path: path)
            } else {
                group.isOwn ? .own : nil
            }
            if let reason {
                row.protection = row.protection ?? reason
            } else if let path = identity.path, let start = identity.start {
                row.instances.append(ProcessInstance(pid: process.pid, start: start, path: path))
                if rules.isUnidentified(path: path) { row.isUnidentified = true }
            }
            row.connections += established.count
            for socket in established {
                let key = "\(process.pid) \(socket.endpoint)"
                counters[key] = (socket.bytesIn, socket.bytesOut)
                guard measurable, let elapsed else { continue }
                let before = lastCounters[key] ?? (0, 0)
                // A counter going down is a new socket on a reused address: nothing counted.
                guard socket.bytesIn >= before.bytesIn, socket.bytesOut >= before.bytesOut else { continue }
                row.down = (row.down ?? 0) + Double(socket.bytesIn - before.bytesIn) / elapsed
                row.up = (row.up ?? 0) + Double(socket.bytesOut - before.bytesOut) / elapsed
            }
            grouped[group.key] = row
        }
        lastCounters = counters
        lastTime = time
        rows = order.compactMap { grouped[$0] }.map { row in
            var row = row
            row.pids.sort()
            row.instances.sort { $0.pid < $1.pid }
            if row.protection != nil { row.instances = [] }
            return row
        }
        .sorted(by: Self.ranks)
    }

    /// Busiest first, then most connections, then by name.
    static func ranks(_ a: ConnectionRow, _ b: ConnectionRow) -> Bool {
        if a.traffic != b.traffic { return a.traffic > b.traffic }
        if a.connections != b.connections { return a.connections > b.connections }
        return a.name.localizedStandardCompare(b.name) == .orderedAscending
    }
}

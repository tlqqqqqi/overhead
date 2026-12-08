import Darwin
import Foundation

// Per-app network and per-component power: reliability class 3.

// MARK: - Per-app network

/// Cumulative bytes of one process since it opened its sockets.
struct AppNetworkCounters: Equatable, Sendable {
    var pid: Int32
    var name: String
    var bytesIn: UInt64
    var bytesOut: UInt64
}

struct AppNetworkUsage: Equatable, Sendable {
    var pid: Int32
    var name: String
    var inPerSecond: Double
    var outPerSecond: Double
    /// Name and icon as lists show them; the sampler fills it in.
    var display: ProcessDisplay?
}

enum NettopParser {
    /// Parses `nettop -P -L 1 -x -J bytes_in,bytes_out -n`: a header line, then
    /// `name.pid,bytes_in,bytes_out,` per process. Names are cut to 15 characters by nettop.
    static func parse(_ text: String) -> [AppNetworkCounters] {
        text.split(whereSeparator: \.isNewline).compactMap { line in
            let fields = line.split(separator: ",", omittingEmptySubsequences: false)
            guard fields.count >= 3,
                  let dot = fields[0].lastIndex(of: "."),
                  let pid = Int32(fields[0][fields[0].index(after: dot)...]),
                  let bytesIn = UInt64(fields[1].trimmingCharacters(in: .whitespaces)),
                  let bytesOut = UInt64(fields[2].trimmingCharacters(in: .whitespaces))
            else { return nil }
            let name = String(fields[0][..<dot]).trimmingCharacters(in: .whitespaces)
            return AppNetworkCounters(pid: pid, name: name, bytesIn: bytesIn, bytesOut: bytesOut)
        }
    }
}

enum AppNetworkMath {
    /// Bytes per second per process, busiest first, idle ones and newcomers left out.
    static func rates(previous: [AppNetworkCounters], current: [AppNetworkCounters], seconds: Double) -> [AppNetworkUsage] {
        let old = Dictionary(previous.map { ($0.pid, $0) }, uniquingKeysWith: { first, _ in first })
        return current.compactMap { now -> AppNetworkUsage? in
            guard let before = old[now.pid] else { return nil }
            let input = CounterMath.rate(from: before.bytesIn, to: now.bytesIn, seconds: seconds) ?? 0
            let output = CounterMath.rate(from: before.bytesOut, to: now.bytesOut, seconds: seconds) ?? 0
            guard input + output > 0 else { return nil }
            return AppNetworkUsage(pid: now.pid, name: now.name, inPerSecond: input, outPerSecond: output)
        }
        .sorted { $0.inPerSecond + $0.outPerSecond > $1.inPerSecond + $1.outPerSecond }
    }
}

/// Runs `/usr/bin/nettop` once per read (about 10 ms of CPU, no root). NetworkStatistics, the
/// private framework behind it, is not linked. Only read while the network detail is shown.
struct LiveAppNetworkReader: MetricReader {
    private static let tool = "/usr/bin/nettop"

    func read() throws -> [AppNetworkCounters] {
        guard FileManager.default.isExecutableFile(atPath: Self.tool) else {
            throw ReaderUnavailable("nettop not found")
        }
        let data = try ToolRunner.run(Self.tool, arguments: ["-P", "-L", "1", "-x", "-n", "-J", "bytes_in,bytes_out"])
        let rows = NettopParser.parse(String(decoding: data, as: UTF8.self))
        guard !rows.isEmpty else { throw ReaderUnavailable("nettop gave no rows") }
        return rows.map { row in
            var row = row
            if let full = ProcessLookup.name(of: row.pid) { row.name = full }
            return row
        }
    }
}

/// Runs a helper tool with a deadline. The sampler's tick is synchronous on its actor, so a
/// stalled tool must not block it: past the deadline the tool is killed and the read fails.
enum ToolRunner {
    static func run(_ path: String, arguments: [String], deadline: TimeInterval = 2) throws -> Data {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        do {
            try process.run()
        } catch {
            throw ReaderUnavailable("\(path) did not start: \(error.localizedDescription)")
        }
        // Drain stdout on another thread so a full pipe cannot stall the tool.
        let collected = Collected()
        let reader = output.fileHandleForReading
        // A dedicated thread, not a global queue: a starved utility queue under load left
        // finished output unread past the wait below.
        let drain = Thread { collected.finish(reader.readDataToEndOfFile()) }
        drain.qualityOfService = .userInitiated
        drain.start()
        guard exited.wait(timeout: .now() + deadline) == .success else {
            process.terminate()
            if exited.wait(timeout: .now() + 0.2) != .success {
                kill(process.processIdentifier, SIGKILL)
                _ = exited.wait(timeout: .now() + 0.2)
            }
            throw ReaderUnavailable("\(path) passed its \(deadline) s deadline")
        }
        guard process.terminationStatus == 0 else {
            throw ReaderUnavailable("\(path) exited with \(process.terminationStatus)")
        }
        // The tool has exited; its stdout closes with it unless a child it left holds it. The
        // reader thread may still be catching up under load, so the wait is generous: only a
        // leftover child that really holds stdout open reaches the limit.
        guard let data = collected.wait(timeout: 5) else {
            throw ReaderUnavailable("\(path) left its output open")
        }
        return data
    }

    private final class Collected: @unchecked Sendable {
        private let done = DispatchSemaphore(value: 0)
        private var data = Data()
        func finish(_ value: Data) { data = value; done.signal() }
        func wait(timeout: TimeInterval) -> Data? {
            done.wait(timeout: .now() + timeout) == .success ? data : nil
        }
    }
}

// MARK: - Component power

struct ComponentPower: Equatable, Sendable {
    var cpuWatts: Double
    var gpuWatts: Double
    var aneWatts: Double
    var dramWatts: Double
}

/// Ships unavailable. The spike found that on macOS 27 the
/// IOReport "Energy Model" channels for CPU, ANE and DRAM do not move for an unprivileged
/// process; only GPU energy does. Whole-Mac power comes from the battery registry instead.
struct ComponentPowerReader: MetricReader {
    func read() throws -> ComponentPower {
        throw ReaderUnavailable("IOReport CPU, ANE and DRAM energy channels are frozen without root on macOS 27")
    }
}

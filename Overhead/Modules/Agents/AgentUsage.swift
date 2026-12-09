import Foundation

/// One rate-limit window of a subscription: how much is used and when it resets.
struct UsageWindow: Equatable, Sendable {
    /// "5 hours", "7 days".
    var label: String
    /// 0 ... 100 (Claude's spend limit can pass 100).
    var usedPercent: Double
    var resetsAt: Date?

    var leftPercent: Double { max(0, 100 - usedPercent) }
}

/// What one agent's subscription has left, as last read.
struct AgentUsage: Equatable, Sendable {
    var agent: AgentKind
    var windows: [UsageWindow]
    var updatedAt: Date
}

/// Reads an agent's usage now; nil when it cannot be read.
protocol AgentUsageSource: Sendable {
    /// `codexPath`: an executable chosen in Settings, tried before the usual places.
    func read(_ agent: AgentKind, codexPath: String?) async -> AgentUsage?
}

/// The last reading per agent and what of it may be shown. Never a guess: no reading, or only
/// windows past their reset, is "Unavailable"; an old reading is shown dimmed as stale.
struct UsageStore: Equatable {
    static let staleAfter: TimeInterval = 600

    enum State: Equatable {
        case unavailable
        case current(AgentUsage)
        case stale(AgentUsage)

        var usage: AgentUsage? {
            switch self {
            case .unavailable: nil
            case .current(let usage), .stale(let usage): usage
            }
        }

        var isStale: Bool {
            if case .stale = self { true } else { false }
        }
    }

    struct Lowest: Equatable {
        var agent: AgentKind
        var window: UsageWindow
        var isStale: Bool
    }

    private var readings: [AgentKind: AgentUsage] = [:]

    /// A failed read (nil) keeps the last reading; staleness then says how old it is.
    mutating func record(_ agent: AgentKind, _ usage: AgentUsage?) {
        guard let usage else { return }
        readings[agent] = usage
    }

    func state(_ agent: AgentKind, now: Date) -> State {
        guard var usage = readings[agent] else { return .unavailable }
        usage.windows.removeAll { window in window.resetsAt.map { $0 <= now } ?? false }
        guard !usage.windows.isEmpty else { return .unavailable }
        return now.timeIntervalSince(usage.updatedAt) > Self.staleAfter ? .stale(usage) : .current(usage)
    }

    /// The window with the least left across agents: the Home widget's ring.
    func lowest(now: Date) -> Lowest? {
        AgentKind.allCases.compactMap { agent -> Lowest? in
            let state = state(agent, now: now)
            guard let window = state.usage?.windows.min(by: { $0.leftPercent < $1.leftPercent }) else { return nil }
            return Lowest(agent: agent, window: window, isStale: state.isStale)
        }
        .min { $0.window.leftPercent < $1.window.leftPercent }
    }
}

/// Claude Code's status line input (code.claude.com/docs/en/statusline): `rate_limits` with
/// `five_hour` and `seven_day`, each `used_percentage` (0-100) and `resets_at` (epoch seconds).
/// Present only for subscribers and after the first response; each window may be absent.
enum ClaudeStatusLine {
    /// Written by `overhead-statusline.sh` into the support folder.
    static let dropFileName = "claude-statusline.json"

    static func parse(_ data: Data, updatedAt: Date) -> AgentUsage? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let limits = root["rate_limits"] as? [String: Any]
        else { return nil }
        let windows = [("five_hour", "5 hours"), ("seven_day", "7 days")].compactMap { key, label -> UsageWindow? in
            guard let window = limits[key] as? [String: Any],
                  let used = (window["used_percentage"] as? NSNumber)?.doubleValue
            else { return nil }
            let resets = (window["resets_at"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue) }
            return UsageWindow(label: label, usedPercent: used, resetsAt: resets)
        }
        return windows.isEmpty ? nil : AgentUsage(agent: .claude, windows: windows, updatedAt: updatedAt)
    }

    /// The drop file, dated by its modification time.
    static func read(directory: URL = AgentSocketServer.supportDirectory) -> AgentUsage? {
        let url = directory.appendingPathComponent(dropFileName)
        guard let data = try? Data(contentsOf: url),
              let modified = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
        else { return nil }
        return parse(data, updatedAt: modified)
    }
}

/// The Codex app-server's `account/rateLimits/read` response (codex-rs app-server-protocol v2):
/// `result.rateLimits.primary` and `.secondary`, each `usedPercent`, `windowDurationMins`,
/// `resetsAt` (epoch seconds).
enum CodexRateLimits {
    static func parse(_ line: Data, updatedAt: Date) -> AgentUsage? {
        guard let root = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              let result = root["result"] as? [String: Any],
              let limits = result["rateLimits"] as? [String: Any]
        else { return nil }
        let windows = ["primary", "secondary"].compactMap { key -> UsageWindow? in
            guard let window = limits[key] as? [String: Any],
                  let used = (window["usedPercent"] as? NSNumber)?.doubleValue
            else { return nil }
            let minutes = (window["windowDurationMins"] as? NSNumber)?.intValue
            let resets = (window["resetsAt"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue) }
            return UsageWindow(label: label(minutes: minutes), usedPercent: used, resetsAt: resets)
        }
        return windows.isEmpty ? nil : AgentUsage(agent: .codex, windows: windows, updatedAt: updatedAt)
    }

    static func label(minutes: Int?) -> String {
        guard let minutes, minutes > 0 else { return "Window" }
        if minutes % 1440 == 0 { return minutes == 1440 ? "1 day" : "\(minutes / 1440) days" }
        if minutes % 60 == 0 { return minutes == 60 ? "1 hour" : "\(minutes / 60) hours" }
        return "\(minutes) min"
    }
}

/// Runs `codex app-server` for one read: `initialize`, `initialized`, then
/// `account/rateLimits/read`, newline-delimited JSON over stdio; the child is ended after the
/// answer or the timeout.
struct CodexAppServerReader: Sendable {
    var executable: String
    var timeout: TimeInterval = 10

    /// Where a Codex install usually lives; an app has no shell PATH. A path set in Settings
    /// (`AgentsModule.codexPathKey`) comes first.
    static func locate(custom: String?) -> String? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let candidates = [custom, "/opt/homebrew/bin/codex", "/usr/local/bin/codex", "\(home)/.local/bin/codex", "\(home)/.npm-global/bin/codex"]
        return candidates.compactMap { $0 }.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    func read() async -> AgentUsage? {
        let executable = executable
        let timeout = timeout
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(returning: Self.exchange(executable: executable, timeout: timeout))
            }
        }
    }

    private static func exchange(executable: String, timeout: TimeInterval) -> AgentUsage? {
        guard FileManager.default.isExecutableFile(atPath: executable) else { return nil }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = ["app-server"]
        var environment = ProcessInfo.processInfo.environment
        let directory = (executable as NSString).deletingLastPathComponent
        environment["PATH"] = [directory, "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", environment["PATH"] ?? ""]
            .joined(separator: ":")
        process.environment = environment
        let input = Pipe(), output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        defer {
            try? input.fileHandleForWriting.close()
            if process.isRunning { process.terminate() }
        }

        let requests = [
            #"{"id":1,"method":"initialize","params":{"clientInfo":{"name":"overhead","title":"Overhead","version":"0.1"}}}"#,
            #"{"method":"initialized"}"#,
            #"{"id":2,"method":"account/rateLimits/read"}"#,
        ]
        let lines = LineReader(output.fileHandleForReading)
        do {
            try input.fileHandleForWriting.write(contentsOf: Data((requests[0] + "\n").utf8))
            guard lines.next(containing: #""id":1"#, until: Date().addingTimeInterval(timeout)) != nil else { return nil }
            try input.fileHandleForWriting.write(contentsOf: Data((requests[1] + "\n" + requests[2] + "\n").utf8))
        } catch {
            return nil
        }
        guard let answer = lines.next(containing: #""id":2"#, until: Date().addingTimeInterval(timeout)) else { return nil }
        return CodexRateLimits.parse(answer, updatedAt: Date())
    }
}

/// Reads newline-delimited output with a deadline, off the main actor.
private final class LineReader: @unchecked Sendable {
    private let handle: FileHandle
    private var buffer = Data()
    private let lock = NSCondition()
    private var isClosed = false

    init(_ handle: FileHandle) {
        self.handle = handle
        handle.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard let self else { return }
            lock.lock()
            if data.isEmpty {
                isClosed = true
                handle.readabilityHandler = nil
            } else {
                buffer.append(data)
            }
            lock.broadcast()
            lock.unlock()
        }
    }

    deinit { handle.readabilityHandler = nil }

    /// The next line that contains `marker`, or nil at the deadline or end of output.
    func next(containing marker: String, until deadline: Date) -> Data? {
        lock.lock()
        defer { lock.unlock() }
        while true {
            while let newline = buffer.firstIndex(of: 10) {
                let line = buffer[buffer.startIndex..<newline]
                buffer.removeSubrange(buffer.startIndex...newline)
                if String(decoding: line, as: UTF8.self).contains(marker) { return Data(line) }
            }
            if isClosed || !lock.wait(until: deadline) { return nil }
        }
    }
}

/// The real readers: Claude's status line drop file and Codex's app-server.
struct LiveUsageSource: AgentUsageSource {
    func read(_ agent: AgentKind, codexPath: String?) async -> AgentUsage? {
        switch agent {
        case .claude:
            return ClaudeStatusLine.read()
        case .codex:
            guard let codex = CodexAppServerReader.locate(custom: codexPath) else { return nil }
            return await CodexAppServerReader(executable: codex).read()
        case .omp, .opencode, .devin, .antigravity, .copilot:
            return nil  // usage for the other harnesses is out of scope
        }
    }
}

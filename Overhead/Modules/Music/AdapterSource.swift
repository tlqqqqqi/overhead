import AppKit
import Foundation
import os

/// How a child process ended.
enum ProcessExit: Equatable, Sendable {
    case exited(Int32)
    case signalled(Int32)
}

/// A child process whose stdout is read line by line. `Process` in the app, a fake in tests.
@MainActor
protocol LineProcess: AnyObject {
    /// Lines and the exit arrive on the main actor, in order.
    func launch(
        executable: URL,
        arguments: [String],
        onLine: @escaping @MainActor (String) -> Void,
        onExit: @escaping @MainActor (ProcessExit) -> Void
    ) throws
    /// SIGTERM.
    func terminate()
    /// The running child's pid, once launched.
    var processIdentifier: Int32? { get }
    /// The last few lines the child wrote to stderr, complete by the time the exit arrives.
    var errorOutput: String { get }
}

/// Now-playing data from mediaremote-adapter (BSD-3-Clause): the
/// Apple-signed `/usr/bin/perl` runs the adapter's script, which loads its framework and streams
/// JSON lines.
///
/// The stream is event-driven: silence is normal, even while a track plays. Its info is fetched
/// 100 ms after the player's last change notice (`--debounce`), so a player that updates its
/// track in steps is read once it is done. It can still be behind: upstream v0.9.1 keeps a play
/// state it once read until the stream is reset, and an info fetch can catch the previous
/// track. So every burst of lines is followed 0.3 s later by one quick `get`; a stream that sends
/// no first line is stalled; and after a silence (10 s while playing, 30 s otherwise, 2 s while
/// the widget is on screen) a `get` probes the player. A fresh read that disagrees with the
/// stream (another track, another play state, nothing playing) is reported and the stream
/// restarted. A read that started before a newer stream line is stale and dropped, so an older
/// title never replaces a newer one. A stream that ends is restarted with backoff; only repeated
/// non-zero exits without any data in between are fatal. A `get --no-artwork` costs about 70 ms
/// of CPU. Diagnostics go to the unified log (subsystem Overhead, category Music).
@MainActor
final class AdapterSource: NowPlayingSource {
    static let perl = URL(filePath: "/usr/bin/perl")
    static let firstBackoff: TimeInterval = 1
    static let maxBackoff: TimeInterval = 30
    /// The stream sends its first line at once (measured: under a second); without one by then
    /// it is stalled.
    static let baselineTimeout: TimeInterval = 10
    /// How long the stream may be silent before the player is probed: often while the last
    /// report says playing, less often otherwise (a stream stalled while paused would never
    /// show the next play). One probe costs about 70 ms of CPU (measured).
    /// Shorter than first chosen (10 s, 30 s): browsers and Spotify often send no change notice
    /// at all, so the probe is what catches it (updates late).
    static let probeInterval: TimeInterval = 5
    static let idleProbeInterval: TimeInterval = 15
    /// While the widget is on screen the player is probed this often, playing or not.
    static let closeProbeInterval: TimeInterval = 2
    /// The stream's info fetch waits this long after the player's last change notice.
    static let debounceMillis = 100
    static let streamArguments = ["stream", "--micros", "--debounce=\(debounceMillis)"]
    /// How long after a burst of stream lines the player is read once to confirm it.
    static let followUpDelay: TimeInterval = 0.3
    /// A probe that has not ended by then hangs.
    static let probeTimeout: TimeInterval = 5
    /// What the adapter prints when the player does not offer a command.
    static let unsupportedMessage = "is not supported by the current now playing application"
    /// Non-zero exits in a row, with no data in between, before the source gives up.
    static let maxFailedExits = 5
    static let log = Logger(subsystem: "Overhead", category: "Music")

    private let script: URL
    private let framework: URL
    private let fileExists: (URL) -> Bool
    private let makeProcess: () -> LineProcess
    private let scheduler: ShellScheduling
    private let clock: () -> TimeInterval
    private let reaper: StaleStreamReaper?
    private var terminationObserver: NSObjectProtocol?

    private var handler: (@MainActor (SourceEvent) -> Void)?
    private var stream: LineProcess?
    private var commands: [ObjectIdentifier: LineProcess] = [:]
    private var parser = AdapterStreamParser()
    private var backoff = AdapterSource.firstBackoff
    private var failedExits = 0
    private var restart: ShellCancellable?
    private var baselineCheck: ShellCancellable?
    private var probeTimer: ShellCancellable?
    private var probeDeadline: ShellCancellable?
    private var probe: LineProcess?
    /// What was last reported, to compare a probe with.
    private var reported: NowPlaying?
    /// Bumped by every stream line and every stream restart: a read that started before the
    /// last bump may be older than what was reported since, so it is dropped.
    private var epoch = 0
    private var followUpTimer: ShellCancellable?
    private var followUp: LineProcess?
    /// A line arrived while the follow-up read ran: read once more after it.
    private var followUpAgain = false
    private var watchedClosely = false
    /// Counts starts and stops, so a one-shot read that ends after a stop reports nothing.
    private var session = 0
    /// The last diagnostic messages, newest last (also in the unified log).
    private(set) var diagnostics: [String] = []

    init(
        script: URL,
        framework: URL,
        fileExists: @escaping (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) },
        makeProcess: @escaping () -> LineProcess = { FoundationLineProcess(endsWithParent: true) },
        scheduler: ShellScheduling = MainActorScheduler(),
        clock: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        reaper: StaleStreamReaper? = nil
    ) {
        self.reaper = reaper
        self.script = script
        self.framework = framework
        self.fileExists = fileExists
        self.makeProcess = makeProcess
        self.scheduler = scheduler
        self.clock = clock
    }

    /// The adapter the app carries: the script as a resource, the library installed from its
    /// encoded resource by `AdapterInstaller`. Missing pieces leave the source unavailable.
    static func bundled(_ bundle: Bundle = .main) -> AdapterSource {
        let missing = URL(fileURLWithPath: "/nonexistent/mediaremote-adapter")
        let framework = AdapterInstaller.install(
            encodedLibrary: bundle.url(forResource: AdapterInstaller.libraryResource, withExtension: "b64"),
            into: AdapterInstaller.applicationSupport()
        )
        let script = bundle.url(forResource: "mediaremote-adapter", withExtension: "pl") ?? missing
        let source = AdapterSource(script: script, framework: framework ?? missing, reaper: .standard(script: script))
        // A normal quit ends the child at once; a crash or kill ends it through ParentWatch, and the
        // reaper at next launch is the last resort.
        source.terminationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { [weak source] _ in
            MainActor.assumeIsolated { source?.stop() }
        }
        return source
    }

    private var isAvailable: Bool { fileExists(script) && fileExists(framework) }

    func start(_ handler: @escaping @MainActor (SourceEvent) -> Void) {
        stop()
        session += 1
        self.handler = handler
        backoff = Self.firstBackoff
        failedExits = 0
        guard isAvailable else {
            note("adapter files missing")
            handler(.failed(.unavailable))
            return
        }
        reaper?.reapStale()
        launchStream()
    }

    func stop() {
        session += 1
        handler = nil
        reported = nil
        restart?.cancel()
        restart = nil
        endProbe()
        endStream()
    }

    func send(_ command: NowPlayingCommand) {
        guard isAvailable else { return }
        runOnce(command.adapterArguments, onExit: { [weak self] exit, process in
            guard exit != .exited(0), let self else { return }
            self.note("command \(command.adapterArguments.joined(separator: " ")) failed: \(exit) \(process.errorOutput)")
            if process.errorOutput.contains(Self.unsupportedMessage) {
                self.handler?(.unsupported(command))
            }
        })
    }

    func refresh() {
        guard isAvailable, handler != nil else { return }
        let session = session
        let epoch = epoch
        var lines: [String] = []
        runOnce(["get", "--micros"], onLine: { lines.append($0) }) { [weak self] exit, process in
            guard let self, self.session == session else { return }
            guard self.epoch == epoch else {
                self.note("get overtaken by a newer stream line: dropped")
                return
            }
            guard let truth = Self.answer(exit, lines) else {
                self.note("get failed: \(exit) \(process.errorOutput)")
                return
            }
            if self.stream != nil, Self.differs(truth, from: self.reported) {
                self.restartStream(reporting: truth, because: "get")
            } else {
                self.report(truth)
            }
        }
    }

    func watchClosely(_ on: Bool) {
        guard watchedClosely != on else { return }
        watchedClosely = on
        updateProbe()
    }

    /// The first state in a `get`'s output, or nil when the read failed.
    private static func answer(_ exit: ProcessExit, _ lines: [String]) -> NowPlaying?? {
        guard exit == .exited(0) else { return nil }
        var reader = AdapterStreamParser()
        for line in lines {
            if case .nowPlaying(let track) = reader.consumeSnapshot(line) { return .some(track) }
        }
        return nil
    }

    /// Runs the adapter once with `arguments`, kept alive until it exits.
    @discardableResult
    private func runOnce(
        _ arguments: [String],
        onLine: @escaping @MainActor (String) -> Void = { _ in },
        timesOut: Bool = true,
        onExit: @escaping @MainActor (ProcessExit, LineProcess) -> Void = { _, _ in }
    ) -> LineProcess? {
        let process = makeProcess()
        let key = ObjectIdentifier(process)
        commands[key] = process
        // A hung run is killed at the probe's deadline and ends as failed; its late exit and
        // lines are dropped. The probe keeps its own deadline, which restarts the stream.
        final class Run { var ended = false; var deadline: ShellCancellable? }
        let run = Run()
        do {
            try process.launch(
                executable: Self.perl,
                arguments: [script.path, framework.path] + arguments,
                onLine: { line in if !run.ended { onLine(line) } },
                onExit: { [weak self, process] exit in
                    guard !run.ended else { return }
                    run.ended = true
                    run.deadline?.cancel()
                    self?.commands[key] = nil
                    onExit(exit, process)
                }
            )
        } catch {
            commands[key] = nil
            note("could not run \(arguments.first ?? ""): \(error)")
            return nil
        }
        if timesOut {
            run.deadline = scheduler.schedule(at: clock() + Self.probeTimeout) { [weak self, process] in
                guard !run.ended else { return }
                run.ended = true
                self?.note("\(arguments.first ?? "") hung for \(Int(Self.probeTimeout)) s: ended")
                self?.commands[key] = nil
                process.terminate()
                onExit(.signalled(SIGTERM), process)
            }
        }
        return process
    }

    // MARK: Stream

    private func launchStream() {
        parser.reset()
        let process = makeProcess()
        stream = process
        do {
            try process.launch(
                executable: Self.perl,
                arguments: [script.path, framework.path] + Self.streamArguments,
                onLine: { [weak self, weak process] line in
                    guard let self, let process, self.stream === process else { return }
                    self.received(line)
                },
                onExit: { [weak self, weak process] exit in
                    guard let self, let process, self.stream === process else { return }
                    self.streamEnded(exit, errors: process.errorOutput)
                }
            )
            if let pid = process.processIdentifier { reaper?.record(pid) }
        } catch {
            stream = nil
            note("could not launch the stream: \(error)")
            handler?(.failed(.couldNotLaunch))
            return
        }
        baselineCheck = scheduler.schedule(at: clock() + Self.baselineTimeout) { [weak self] in
            guard let self else { return }
            self.baselineCheck = nil
            self.note("stream sent nothing in \(Int(Self.baselineTimeout)) s: stalled, restarting")
            self.report(nil)
            self.endStream()
            self.scheduleRestart()
        }
    }

    /// Ends the current stream; its exit is then not a death.
    private func endStream() {
        baselineCheck?.cancel()
        baselineCheck = nil
        probeTimer?.cancel()
        probeTimer = nil
        endFollowUp()
        let old = stream
        stream = nil
        old?.terminate()
        if old != nil { reaper?.clear() }
    }

    private func received(_ line: String) {
        guard case .nowPlaying(let track) = parser.consume(line) else { return }
        epoch += 1
        baselineCheck?.cancel()
        baselineCheck = nil
        backoff = Self.firstBackoff
        failedExits = 0
        report(track)
        requestFollowUp()
    }

    /// The stream was behind: what a fresh read found is reported and the stream starts over,
    /// so its stale state cannot come back in a later diff.
    private func restartStream(reporting truth: NowPlaying?, because reader: String) {
        note("stream behind (\(reader): \(truth.map { $0.isPlaying ? "playing" : "paused" } ?? "nothing")): restarting")
        endStream()
        report(truth)
        launchStream()
    }

    // MARK: Follow-up read

    /// One quick read after a burst of lines; a line during the read asks for another after it.
    private func requestFollowUp() {
        guard stream != nil else { return }
        if followUp != nil {
            followUpAgain = true
            return
        }
        guard followUpTimer == nil else { return }
        followUpTimer = scheduler.schedule(at: clock() + Self.followUpDelay) { [weak self] in
            guard let self else { return }
            self.followUpTimer = nil
            self.runFollowUp()
        }
    }

    private func runFollowUp() {
        let session = session
        let epoch = epoch
        var lines: [String] = []
        followUpAgain = false
        followUp = runOnce(["get", "--micros", "--no-artwork"], onLine: { lines.append($0) }) { [weak self] exit, ended in
            guard let self, self.session == session, self.followUp === ended else { return }
            self.followUp = nil
            if self.followUpAgain || self.epoch != epoch {
                self.followUpAgain = false
                self.requestFollowUp()
                return
            }
            guard let truth = Self.answer(exit, lines) else {
                self.note("follow-up get failed: \(exit) \(ended.errorOutput)")
                return
            }
            if Self.differs(truth, from: self.reported) {
                self.restartStream(reporting: truth, because: "follow-up get")
            }
        }
    }

    private func endFollowUp() {
        epoch += 1
        followUpTimer?.cancel()
        followUpTimer = nil
        followUp = nil
        followUpAgain = false
    }

    private func streamEnded(_ exit: ProcessExit, errors: String) {
        stream = nil
        reaper?.clear()
        baselineCheck?.cancel()
        baselineCheck = nil
        probeTimer?.cancel()
        probeTimer = nil
        endFollowUp()
        note("stream ended: \(exit) \(errors)")
        if case .exited(let status) = exit, status != 0 {
            failedExits += 1
            if failedExits >= Self.maxFailedExits {
                note("stream failed \(failedExits) times in a row: giving up")
                endProbe()
                handler?(.failed(.stopped(status: status)))
                return
            }
        }
        scheduleRestart()
    }

    private func scheduleRestart() {
        restart?.cancel()
        let delay = backoff
        backoff = min(backoff * 2, Self.maxBackoff)
        restart = scheduler.schedule(at: clock() + delay) { [weak self] in
            guard let self else { return }
            self.restart = nil
            self.launchStream()
        }
    }

    private func report(_ track: NowPlaying?, via caller: String = #function) {
        // Trace (info level): which reader set the state, for "stale" reports.
        let state = track.map { "\($0.bundleIdentifier) \($0.isPlaying ? "playing" : "paused")" } ?? "nothing"
        Self.log.info("report \(state, privacy: .public) via \(caller, privacy: .public)")
        reported = track
        handler?(.update(track))
        updateProbe()
    }

    // MARK: Probe

    /// The next probe comes after this much stream silence; every report restarts the wait.
    private func updateProbe() {
        probeTimer?.cancel()
        probeTimer = nil
        guard stream != nil, probe == nil else { return }
        let interval = watchedClosely ? Self.closeProbeInterval
            : reported?.isPlaying == true ? Self.probeInterval : Self.idleProbeInterval
        probeTimer = scheduler.schedule(at: clock() + interval) { [weak self] in
            guard let self else { return }
            self.probeTimer = nil
            self.runProbe()
        }
    }

    private func runProbe() {
        let session = session
        let epoch = epoch
        var lines: [String] = []
        var process: LineProcess?
        process = runOnce(["get", "--micros", "--no-artwork"], onLine: { lines.append($0) }, timesOut: false) { [weak self] exit, ended in
            guard let self, self.session == session, self.probe === ended else { return }
            self.endProbe()
            guard self.epoch == epoch else {
                // A newer line came in meanwhile; its own follow-up read checks it.
                self.updateProbe()
                return
            }
            self.probeEnded(exit, lines: lines, errors: ended.errorOutput)
        }
        guard let process else {
            updateProbe()
            return
        }
        probe = process
        probeDeadline = scheduler.schedule(at: clock() + Self.probeTimeout) { [weak self, weak process] in
            guard let self, let process, self.probe === process else { return }
            self.note("probe hung for \(Int(Self.probeTimeout)) s: restarting the stream")
            self.endProbe()
            process.terminate()
            self.endStream()
            self.launchStream()
        }
    }

    private func endProbe() {
        probeDeadline?.cancel()
        probeDeadline = nil
        probe = nil
    }

    private func probeEnded(_ exit: ProcessExit, lines: [String], errors: String) {
        guard let truth = Self.answer(exit, lines) else {
            note("probe failed: \(exit) \(errors)")
            updateProbe()
            return
        }
        guard Self.differs(truth, from: reported) else {
            updateProbe()
            return
        }
        restartStream(reporting: truth, because: "probe")
    }

    /// Another track, another play state, or nothing playing.
    private static func differs(_ a: NowPlaying?, from b: NowPlaying?) -> Bool {
        a?.trackKey != b?.trackKey || a?.isPlaying != b?.isPlaying
    }

    // MARK: Diagnostics

    private func note(_ message: String) {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        Self.log.notice("\(trimmed, privacy: .public)")
        diagnostics.append(trimmed)
        if diagnostics.count > 20 { diagnostics.removeFirst(diagnostics.count - 20) }
    }
}

/// `Process` with its stdout split into lines off the main actor and handed back to it. Lines
/// and the exit go through one ordered path: the exit is delivered only after stdout and stderr
/// reached their end (or a second after the process ended, if a pipe stays open), so no line
/// is lost behind it. The tail of stderr is kept for diagnosis.
///
/// Once the exit is delivered (or the launch failed) the readers stop, the lifeline is closed
/// and both handlers are dropped: callers keep the process in their exit handler
/// (`AdapterSource.runOnce`), and a handler kept here made a cycle that leaked three pipe ends
/// per run until launches failed with EBADF. The pipes close when they are freed, never by
/// hand, so a read already under way never meets a closed descriptor.
@MainActor
final class FoundationLineProcess: LineProcess {
    private var process: Process?
    private let delivery = Delivery()
    private let endsWithParent: Bool
    /// The write end of the watched child's stdin; never written, closed by the kernel at exit.
    private var lifeline: FileHandle?

    /// `endsWithParent` runs the child under `ParentWatch`, so it cannot outlive Overhead.
    init(endsWithParent: Bool = false) {
        self.endsWithParent = endsWithParent
    }

    func launch(
        executable: URL,
        arguments: [String],
        onLine: @escaping @MainActor (String) -> Void,
        onExit: @escaping @MainActor (ProcessExit) -> Void
    ) throws {
        let process = Process()
        let output = Pipe()
        let errors = Pipe()
        process.standardOutput = output
        process.standardError = errors
        let lifeline: Pipe?
        if endsWithParent {
            let pipe = Pipe()
            lifeline = pipe
            process.executableURL = ParentWatch.perl
            process.arguments = ParentWatch.arguments(executable: executable, arguments: arguments)
            process.standardInput = pipe
        } else {
            lifeline = nil
            process.executableURL = executable
            process.arguments = arguments
            process.standardInput = FileHandle.nullDevice
        }

        let delivery = delivery
        delivery.onLine = onLine
        delivery.onExit = onExit
        let lifelineWrite = lifeline?.fileHandleForWriting
        delivery.cleanup = {
            output.fileHandleForReading.readabilityHandler = nil
            errors.fileHandleForReading.readabilityHandler = nil
            try? lifelineWrite?.close()
        }
        output.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            if chunk.isEmpty {
                handle.readabilityHandler = nil
                delivery.outputEnded()
            } else {
                delivery.output(chunk)
            }
        }
        errors.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            if chunk.isEmpty {
                handle.readabilityHandler = nil
                delivery.errorsEnded()
            } else {
                delivery.errors(chunk)
            }
        }
        process.terminationHandler = { finished in
            let exit: ProcessExit = finished.terminationReason == .uncaughtSignal
                ? .signalled(finished.terminationStatus)
                : .exited(finished.terminationStatus)
            delivery.ended(exit)
            DispatchQueue.global().asyncAfter(deadline: .now() + 1) { delivery.giveUpWaiting() }
        }
        do {
            try process.run()
        } catch {
            delivery.abandon()
            throw error
        }
        if let lifeline {
            try? lifeline.fileHandleForReading.close()
            self.lifeline = lifeline.fileHandleForWriting
        }
        self.process = process
    }

    func terminate() {
        guard let process, process.isRunning else { return }
        process.terminate()
    }

    var processIdentifier: Int32? { process.map(\.processIdentifier) }

    var errorOutput: String { delivery.errorTail }
}

/// The ordered path from the pipes and the termination handler to the main actor. Every hand-off
/// to the main queue happens under the lock, so the main queue sees them in order.
private final class Delivery: @unchecked Sendable {
    static let errorLimit = 2048

    private let lock = NSLock()
    private var splitter = LineSplitter()
    private var errorBytes = Data()
    private var outputDone = false
    private var errorsDone = false
    private var exit: ProcessExit?
    private var delivered = false
    nonisolated(unsafe) var onLine: (@MainActor (String) -> Void)?
    nonisolated(unsafe) var onExit: (@MainActor (ProcessExit) -> Void)?
    /// Closes the pipes and the lifeline; run once, after the exit is delivered.
    nonisolated(unsafe) var cleanup: (@Sendable () -> Void)?

    var errorTail: String {
        lock.withLock { String(decoding: errorBytes, as: UTF8.self) }
    }

    func output(_ chunk: Data) {
        lock.withLock {
            let lines = splitter.append(chunk)
            guard !lines.isEmpty, !delivered, let onLine else { return }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    for line in lines { onLine(line) }
                }
            }
        }
    }

    func errors(_ chunk: Data) {
        lock.withLock {
            errorBytes.append(chunk)
            if errorBytes.count > Self.errorLimit {
                errorBytes = Data(errorBytes.suffix(Self.errorLimit))
            }
        }
    }

    func outputEnded() { lock.withLock { outputDone = true; deliverIfDone(force: false) } }
    func errorsEnded() { lock.withLock { errorsDone = true; deliverIfDone(force: false) } }
    func ended(_ exit: ProcessExit) { lock.withLock { self.exit = exit; deliverIfDone(force: false) } }
    func giveUpWaiting() { lock.withLock { deliverIfDone(force: true) } }

    /// The launch failed: nothing will be delivered, and nothing held here may keep the
    /// process or its pipes alive.
    func abandon() {
        let cleanup = lock.withLock {
            delivered = true
            let cleanup = self.cleanup
            onLine = nil
            onExit = nil
            self.cleanup = nil
            return cleanup
        }
        cleanup?()
    }

    /// Called under the lock.
    private func deliverIfDone(force: Bool) {
        guard !delivered, let exit, force || (outputDone && errorsDone), let onExit else { return }
        delivered = true
        // Dropped here, so nothing the handlers hold (the process, its pipes) outlives the run.
        let cleanup = cleanup
        self.onLine = nil
        self.onExit = nil
        self.cleanup = nil
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                cleanup?()
                onExit(exit)
            }
        }
    }
}

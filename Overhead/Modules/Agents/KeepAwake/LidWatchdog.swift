import Foundation

/// The watchdog's rules: the lid switch outlives the app that set it, so a second process clears
/// it when Overhead dies or hangs. `now` is awake time: a sleeping Mac is not a hung app.
struct LidWatchdog: Equatable, Sendable {
    enum Event: Equatable, Sendable {
        case beat
        /// Overhead released the hold itself.
        case done
        /// The pipe closed: Overhead is gone.
        case closed
        /// Nothing arrived.
        case quiet
    }

    enum Action: Equatable, Sendable {
        case none, clear, clearAndExit, exit
    }

    static let beatByte: UInt8 = 1
    static let doneByte: UInt8 = 2
    /// The watchdog's one answer: it runs and listens.
    static let readyByte: UInt8 = 3
    /// Silence that means Overhead hangs.
    static let patience: TimeInterval = 60

    private var lastBeat: TimeInterval
    private var isCleared = false

    init(now: TimeInterval) {
        lastBeat = now
    }

    mutating func handle(_ event: Event, now: TimeInterval) -> Action {
        switch event {
        case .beat:
            lastBeat = now
            isCleared = false
            return .none
        case .done:
            return .exit
        case .closed:
            return isCleared ? .exit : .clearAndExit
        case .quiet:
            return !isCleared && now - lastBeat >= Self.patience ? .clear : .none
        }
    }

    /// The kernel took the clear; until then every quiet moment asks again.
    mutating func cleared() {
        isCleared = true
    }

    /// The watchdog's whole life: reads `input` until Overhead is done or gone.
    /// `clear` is false when the kernel refused: nobody else is left to do it, so it goes on
    /// trying, `pause` apart, until the switch is clear or the Mac restarts.
    static func run(input: Int32, pause: TimeInterval = 5, clear: () -> Bool) {
        var dog = LidWatchdog(now: PowerClock.awake())
        while true {
            switch dog.handle(next(input), now: PowerClock.awake()) {
            case .none: continue
            case .clear: if clear() { dog.cleared() }
            case .clearAndExit:
                while !clear() { Thread.sleep(forTimeInterval: pause) }
                return
            case .exit: return
            }
        }
    }

    private static func next(_ input: Int32) -> Event {
        var poller = pollfd(fd: input, events: Int16(POLLIN), revents: 0)
        guard poll(&poller, 1, 5000) > 0 else { return .quiet }
        var byte: UInt8 = 0
        let count = read(input, &byte, 1)
        if count == 1 { return byte == doneByte ? .done : .beat }
        return count < 0 && errno == EINTR ? .quiet : .closed
    }
}

/// Overhead's own binary, started a second time as the watchdog and fed by a pipe.
@MainActor
final class WatchdogProcess {
    /// The argument that makes the binary a watchdog instead of the app.
    nonisolated static let argument = "--lid-watchdog"

    private let pid: pid_t
    /// The pipe's writing end; -1 once ended.
    private var output: Int32
    private var exitSource: (any DispatchSourceProcess)?
    private(set) var isRunning = true
    /// How it ended, as `waitpid` tells it; nil while it runs.
    private(set) var exitStatus: Int32?
    /// The longest wait for the answer, in milliseconds; it takes far less.
    private static let startLimit: Int32 = 2000

    private init(pid: pid_t, output: Int32) {
        self.pid = pid
        self.output = output
        let source = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .main)
        // Holds itself until the process is gone, so that it is always reaped.
        source.setEventHandler { MainActor.assumeIsolated { self.reap() } }
        exitSource = source
        source.activate()
    }

    /// Nil unless the watchdog answers: only then may the switch be set.
    static func start(path: String? = Bundle.main.executablePath) -> WatchdogProcess? {
        guard let path else { return nil }
        var ends: [Int32] = [0, 0], answer: [Int32] = [0, 0]
        guard pipe(&ends) == 0 else { return nil }
        defer { close(ends[0]) }
        guard pipe(&answer) == 0 else { close(ends[1]); return nil }
        defer { close(answer[0]) }
        for end in answer { _ = fcntl(end, F_SETFD, FD_CLOEXEC) }
        // No other child may hold the writing end: the pipe must close when Overhead dies.
        guard fcntl(ends[1], F_SETFD, FD_CLOEXEC) == 0, fcntl(ends[1], F_SETNOSIGPIPE, 1) == 0,
              fcntl(ends[1], F_SETFL, O_NONBLOCK) == 0
        else { close(ends[1]); close(answer[1]); return nil }

        var attributes: posix_spawnattr_t?
        var files: posix_spawn_file_actions_t?
        posix_spawnattr_init(&attributes)
        posix_spawn_file_actions_init(&files)
        defer {
            posix_spawnattr_destroy(&attributes)
            posix_spawn_file_actions_destroy(&files)
        }
        // A session of its own: what ends Overhead's does not end the watchdog.
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT))
        posix_spawn_file_actions_adddup2(&files, ends[0], STDIN_FILENO)
        posix_spawn_file_actions_adddup2(&files, answer[1], STDOUT_FILENO)
        posix_spawn_file_actions_addopen(&files, STDERR_FILENO, "/dev/null", O_RDWR, 0)
        var words = [path, argument].map { strdup($0) } + [nil]
        defer { words.forEach { free($0) } }
        var environment: [UnsafeMutablePointer<CChar>?] = [nil]
        var pid: pid_t = 0
        let spawned = posix_spawn(&pid, path, &files, &attributes, &words, &environment)
        // Only the child holds this end now: one that dies closes it.
        close(answer[1])
        guard spawned == 0 else {
            close(ends[1])
            return nil
        }
        let process = WatchdogProcess(pid: pid, output: ends[1])
        var poller = pollfd(fd: answer[0], events: Int16(POLLIN), revents: 0)
        var byte: UInt8 = 0
        guard poll(&poller, 1, startLimit) > 0, read(answer[0], &byte, 1) == 1, byte == LidWatchdog.readyByte else {
            kill(pid, SIGKILL)
            process.end(isClear: true)
            return nil
        }
        return process
    }

    /// False when the watchdog is gone.
    func beat() -> Bool {
        isRunning && send(LidWatchdog.beatByte)
    }

    /// Lets the watchdog go. With the switch clear it does nothing more, and one that no longer
    /// listens is killed: it could clear the switch under its successor. Otherwise the closed
    /// pipe tells it to clear the switch.
    func end(isClear: Bool) {
        guard output >= 0 else { return }
        if isClear, !send(LidWatchdog.doneByte), isRunning { kill(pid, SIGKILL) }
        close(output)
        output = -1
    }

    private func send(_ byte: UInt8) -> Bool {
        var byte = byte
        return output >= 0 && write(output, &byte, 1) == 1
    }

    private func reap() {
        var status: Int32 = 0
        waitpid(pid, &status, 0)
        exitStatus = status
        isRunning = false
        exitSource?.cancel()
        exitSource = nil
    }

    /// The watchdog's side, in the second process.
    nonisolated static func serve() {
        for number in [SIGINT, SIGTERM, SIGHUP] { signal(number, SIG_IGN) }
        guard LidSwitch().isConnected else { return }
        var ready = LidWatchdog.readyByte
        guard write(STDOUT_FILENO, &ready, 1) == 1 else { return }
        // A new connection for every try: a dead one would refuse for ever.
        LidWatchdog.run(input: STDIN_FILENO) { LidSwitch().set(false) }
    }
}

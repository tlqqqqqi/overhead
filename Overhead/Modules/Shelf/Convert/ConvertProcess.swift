import Foundation

/// One child process (ffmpeg, ffprobe, ditto, zipinfo, osascript) awaited from async code
/// through the Shelf's streaming runner: stdout lines go to `line`, stderr is kept (its last
/// lines name a failure), and cancelling the task terminates the process.
enum ConvertProcess {
    struct Ended: Sendable {
        var status: Int32
        var stdout: [String]
        var stderr: [String]
    }

    static let keptLines = 2000

    static func run(
        _ runner: any ProcessRunning,
        _ executable: URL,
        _ arguments: [String],
        line: @escaping @Sendable (String) -> Void = { _ in }
    ) async throws -> Ended {
        let state = State()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Ended, Error>) in
                do {
                    let process = try runner.run(
                        executable, arguments: arguments, environment: ProcessInfo.processInfo.environment,
                        stdout: { text in
                            state.out(text)
                            line(text)
                        },
                        stderr: { state.err($0) },
                        exit: { status in continuation.resume(returning: state.ended(status)) }
                    )
                    if state.started(process) { process.terminate() }
                } catch {
                    continuation.resume(throwing: ConversionError("Couldn't start \(executable.lastPathComponent)"))
                }
            }
        } onCancel: {
            state.cancel()
        }
    }

    /// Output and the running process, shared between the runner's queues and cancellation.
    private final class State: @unchecked Sendable {
        private let lock = NSLock()
        private var stdout: [String] = []
        private var stderr: [String] = []
        private var process: (any RunningProcess)?
        private var cancelled = false

        func out(_ text: String) { lock.withLock { Self.keep(text, in: &stdout) } }
        func err(_ text: String) { lock.withLock { Self.keep(text, in: &stderr) } }

        /// True when the task was cancelled before the process was known: stop it at once.
        func started(_ running: any RunningProcess) -> Bool {
            lock.withLock {
                process = running
                return cancelled
            }
        }

        func cancel() {
            let running = lock.withLock { () -> (any RunningProcess)? in
                cancelled = true
                return process
            }
            running?.terminate()
        }

        func ended(_ status: Int32) -> Ended {
            lock.withLock { Ended(status: status, stdout: stdout, stderr: stderr) }
        }

        private static func keep(_ text: String, in lines: inout [String]) {
            lines.append(text)
            if lines.count > ConvertProcess.keptLines { lines.removeFirst(lines.count - ConvertProcess.keptLines) }
        }
    }
}

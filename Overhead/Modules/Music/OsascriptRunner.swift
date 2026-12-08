import Foundation

/// Runs one AppleScript in `/usr/bin/osascript`, never in this process: in-process AppleScript off the
/// main thread spins the main run loop's timers on its own thread and crashed the app.
/// Blocks the calling thread; a run still going after `limit` seconds is terminated and answers nil.
struct OsascriptRunner: Sendable {
    var executable = "/usr/bin/osascript"
    var arguments: @Sendable (String) -> [String] = { ["-e", $0] }
    var limit: TimeInterval = 2
    /// Told whether Automation was allowed, when a run shows it (Settings, Permissions, Last
    /// seen): an answer means allowed, error -1743 means denied, anything else says nothing.
    var onAutomation: (@Sendable (Bool) -> Void)?

    /// The script's printed result without the trailing newline, or nil on failure or timeout.
    func run(_ script: String) -> String? {
        let process = Process()
        process.executableURL = URL(filePath: executable)
        process.arguments = arguments(script)
        let output = Pipe()
        process.standardOutput = output
        let errors = Pipe()
        process.standardError = errors
        process.standardInput = FileHandle.nullDevice
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        do { try process.run() } catch { return nil }
        if exited.wait(timeout: .now() + limit) == .timedOut {
            process.terminate()
            return nil
        }
        guard process.terminationReason == .exit else { return nil }
        var text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        if text.hasSuffix("\n") { text.removeLast() }
        if let onAutomation {
            let error = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            if let allowed = Self.automation(status: process.terminationStatus, output: text, error: error) {
                onAutomation(allowed)
            }
        }
        guard process.terminationStatus == 0 else { return nil }
        return text
    }

    /// What a finished run says about Automation: a script that printed an answer reached the
    /// app (allowed), error -1743 is "Not authorized to send Apple events" (denied), and an
    /// empty answer (the app was not running) or any other error says nothing.
    static func automation(status: Int32, output: String, error: String) -> Bool? {
        if status == 0 { return output.isEmpty ? nil : true }
        return error.contains("(-1743)") ? false : nil
    }
}

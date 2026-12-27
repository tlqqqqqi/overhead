import Darwin
import Foundation

/// One child of an agent's process: its pid and its arguments joined by spaces, nil when they
/// could not be read.
struct ChildProcess: Equatable, Sendable {
    var pid: Int32
    var command: String?
}

/// Lists a process's direct children. Read-only: nothing is ever signalled. A fake in tests.
protocol ChildProcessListing {
    func children(of pid: Int32) -> [ChildProcess]
}

/// Telling that the user answered a Claude Code Bash request in the terminal.
///
/// Claude Code runs the PermissionRequest hook and its terminal dialog side by side and, when
/// the dialog is answered, neither stops the hook nor sends an event until the tool finishes.
/// What it does at once is start the command as a child of the agent:
/// `/bin/zsh -c source <snapshot> ... && eval '<command>' < /dev/null && pwd -P >| <cwd file>`
///. Such a child is the answer.
enum TerminalAnswer {
    /// True when `processCommand` evaluates exactly `command`, single-quoted shell-style, a quote
    /// inside written `'\''` or `'"'"'`. A longer command that only begins with it does not count.
    /// Only a shell child counts (zsh, bash or sh), and the quoted word must end at whitespace or
    /// the end: `eval 'foo'bar` evaluates `foobar`.
    static func matches(command: String, processCommand: String) -> Bool {
        guard !command.isEmpty, isShell(processCommand) else { return false }
        for escapedQuote in ["'\\''", "'\"'\"'"] {
            let needle = "eval '" + command.replacingOccurrences(of: "'", with: escapedQuote) + "'"
            var searchRange = processCommand.startIndex..<processCommand.endIndex
            while let found = processCommand.range(of: needle, options: .literal, range: searchRange) {
                // The quoted word ends here unless a quote or an escape continues it.
                if found.upperBound == processCommand.endIndex
                    || processCommand[found.upperBound].isWhitespace {
                    return true
                }
                searchRange = processCommand.index(after: found.lowerBound)..<processCommand.endIndex
            }
        }
        return false
    }

    static let shells: Set<String> = ["zsh", "bash", "sh"]

    /// A shell Claude Code started to run a command, whatever the command.
    static func isCommandShell(_ processCommand: String) -> Bool {
        isShell(processCommand) && processCommand.contains("eval ")
    }

    private static func isShell(_ processCommand: String) -> Bool {
        let executable = processCommand.prefix { !$0.isWhitespace }
        let name = executable.split(separator: "/").last.map(String.init) ?? ""
        return shells.contains(name)
    }
}

/// The live lister: `proc_listpids(PROC_PPID_ONLY)` for the children, `sysctl(KERN_PROCARGS2)`
/// for their arguments. A child gone or not ours to read is left out.
struct LiveChildProcesses: ChildProcessListing {
    func children(of pid: Int32) -> [ChildProcess] {
        guard pid > 1 else { return [] }
        let estimate = proc_listpids(UInt32(PROC_PPID_ONLY), UInt32(pid), nil, 0)
        guard estimate >= 0 else { return [] }
        // Room for more children than the estimate; unused slots stay 0 and are skipped,
        // whether the result counts bytes or pids. A full buffer may have cut the list short:
        // grow it and ask again, a bounded number of times.
        var slots = Int(estimate) / MemoryLayout<pid_t>.size + 32
        var pids: [pid_t] = []
        for _ in 0..<3 {
            pids = [pid_t](repeating: 0, count: slots)
            let result = pids.withUnsafeMutableBytes {
                proc_listpids(UInt32(PROC_PPID_ONLY), UInt32(pid), $0.baseAddress, Int32($0.count))
            }
            guard result > 0 else { return [] }
            if pids.last == 0 { break }
            slots *= 2
        }
        return pids.filter { $0 > 0 }.map { child in
            ChildProcess(pid: child, command: ProcessArguments.of(child)?.joined(separator: " "))
        }
    }
}

/// Lists no children: the module inside the hosted test app.
struct NoChildProcesses: ChildProcessListing {
    func children(of pid: Int32) -> [ChildProcess] { [] }
}

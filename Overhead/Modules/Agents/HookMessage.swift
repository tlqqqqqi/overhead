import Foundation
import SwiftUI

/// The coding agents Overhead serves. The raw value is the wire's `agent`.
enum AgentKind: String, CaseIterable, Sendable {
    case claude, codex, omp, opencode, devin, antigravity, copilot

    var name: String {
        switch self {
        case .claude: "Claude"
        case .codex: "Codex"
        case .omp: "omp"
        case .opencode: "OpenCode"
        case .devin: "Devin"
        case .antigravity: "Antigravity"
        case .copilot: "Copilot"
        }
    }

    /// The agent's hue (DESIGN.md, Feature hues): its name, symbol, ring and step accents.
    var hue: Color {
        switch self {
        case .claude: Palette.claude
        case .codex: Palette.codex
        case .omp: Palette.omp
        case .opencode: Palette.opencode
        case .devin: Palette.devin
        case .antigravity: Palette.antigravity
        case .copilot: Palette.copilot
        }
    }

    /// The kinds whose usage windows Overhead can read: the Usage page and its refresh show only these.
    static let withUsage: [AgentKind] = [.claude, .codex]

    /// SF Symbol for the agent in the shoulders, peeks and the tab.
    var symbol: String {
        switch self {
        case .claude: "sparkle"
        case .codex: "terminal.fill"
        case .omp: "puzzlepiece.extension.fill"
        case .opencode: "chevron.left.forwardslash.chevron.right"
        case .devin: "hexagon.fill"
        case .antigravity: "arrow.up.circle.fill"
        case .copilot: "airplane"
        }
    }
}

/// One hook event as the bridge script delivers it, reduced to what the module shows.
/// The wire format (one line, written by `overhead-bridge.sh` or our omp/OpenCode plugins):
/// `{"v":1,"mode":"permission"|"event","agent":"<AgentKind>","id":"<32 hex>","pid":N,"cwd":"<optional>","event":{...native JSON...}}`
/// The envelope is checked first; the harness's adapter (HarnessAdapters.swift) reads `event`.
struct HookMessage: Equatable, Sendable {
    enum Mode: String, Sendable {
        /// A `PermissionRequest`: the bridge waits for `<id> allow` or `<id> deny`.
        case permission
        /// Anything else: fire and forget.
        case event
    }

    var mode: Mode
    var agent: AgentKind
    /// Random, chosen by the bridge; the reply must carry it.
    var requestId: String
    /// The agent's process (the bridge's parent, past a wrapping shell), for liveness.
    var pid: Int32
    /// The event in Claude's vocabulary: PreToolUse, Stop ...
    var event: String
    var sessionId: String
    var cwd: String
    var toolName: String?
    /// One line about the tool's input: a command, a file name, a URL.
    var toolSummary: String?
    var toolUseId: String?
    var prompt: String?
    var subagentId: String?
    var subagentType: String?
    /// `last_assistant_message` of a Stop: the agent's final reply, one line.
    var lastReply: String? = nil
    /// The tool's input in full, for the approval card: the whole command, newlines kept.
    var toolDetail: String? = nil
    /// Bash's `description`, or the harness's reason for asking: what the command is for.
    var toolDescription: String? = nil
    /// The Agent tool's `subagent_type`: which subagent the call starts.
    var toolSubagentType: String? = nil
    /// Tasks still running at a Stop or SubagentStop, counted only; nil when the agent does not say.
    var backgroundTasks: Int? = nil
    /// The session's next scheduled wake-up within a day.
    var wakeUp: ScheduledWakeUp? = nil
    /// Claude's `prompt_id`: which of the user's prompts the event belongs to.
    var promptId: String? = nil
    /// The tool runs a shell command.
    var runsCommand = false
}

/// When a session continues by itself.
struct ScheduledWakeUp: Equatable, Sendable {
    var due: Date
    /// It may come this much later.
    var delay: TimeInterval
}

extension HookMessage {
    /// The longest line accepted from the bridge; a bigger one is dropped unread.
    static let maxLineBytes = 1 << 20

    /// Decodes one wire line: the envelope first, then the harness's own event through its
    /// adapter. Anything malformed or out of shape is nil: no decision.
    static func decode(_ line: Data, date: Date = Date()) -> HookMessage? {
        guard line.count <= maxLineBytes,
              let root = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              (root["v"] as? NSNumber)?.intValue == 1,
              let mode = (root["mode"] as? String).flatMap(Mode.init(rawValue:)),
              let agent = (root["agent"] as? String).flatMap(AgentKind.init(rawValue:)),
              let id = root["id"] as? String, isRequestId(id),
              let pidNumber = root["pid"] as? NSNumber, pidNumber.int32Value > 1,
              let native = root["event"] as? [String: Any],
              let event = HarnessAdapter.adapt(native, agent: agent, mode: mode)
        else { return nil }
        let toolName = event.toolName
        let input = event.toolInput
        let reason = event.reason.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : clip($0, 300) }
        return HookMessage(
            mode: mode,
            agent: agent,
            requestId: id,
            pid: pidNumber.int32Value,
            event: event.name,
            sessionId: event.sessionId,
            cwd: event.cwd ?? root["cwd"] as? String ?? "",
            toolName: toolName,
            toolSummary: toolName.map { summary(tool: $0, input: input) },
            toolUseId: event.toolUseId,
            prompt: event.prompt.map { clip($0, 500) },
            subagentId: event.subagentId,
            subagentType: event.subagentType,
            lastReply: event.lastReply.map { clip($0, 600) },
            toolDetail: toolName.flatMap { detail(tool: $0, input: input) },
            toolDescription: reason ?? toolName.flatMap { description(tool: $0, input: input) },
            toolSubagentType: (input as? [String: Any])?["subagent_type"] as? String,
            backgroundTasks: runningTasks(event.backgroundTasks),
            wakeUp: wakeUp(event.sessionCrons, after: date),
            promptId: event.promptId,
            runsCommand: runsCommand(tool: toolName, input: input)
        )
    }

    /// By the tool's name, or by a command in its input: the harnesses name their shells
    /// differently. An editor's `command` ("create") is not one.
    static func runsCommand(tool: String?, input: Any?) -> Bool {
        guard let tool else { return false }
        if ["bash", "shell", "exec", "exec_command", "local_shell", "run_command", "run_shell_command", "terminal"].contains(tool.lowercased()) {
            return true
        }
        guard !["Edit", "Write", "Read", "apply_patch"].contains(tool), let input = input as? [String: Any] else { return false }
        return ["command", "cmd", "CommandLine"].contains { input[$0] is String || input[$0] is [String] }
    }

    /// The array lists tasks in flight; one it says has ended does not count.
    static func runningTasks(_ value: Any?) -> Int? {
        (value as? [[String: Any]])?.count { !["completed", "failed", "killed"].contains($0["status"] as? String ?? "") }
    }

    /// Looked for this far ahead.
    static let wakeUpHorizon: TimeInterval = 86_400

    /// The first of `session_crons`. Claude Code starts a recurring task late by up to half the
    /// gap to its next run, 30 min at most, and one that runs every five minutes on time
    /// (code.claude.com/docs/en/scheduled-tasks, Jitter).
    static func wakeUp(_ value: Any?, after date: Date) -> ScheduledWakeUp? {
        (value as? [[String: Any]])?.compactMap { cron -> ScheduledWakeUp? in
            guard let schedule = (cron["schedule"] as? String).flatMap(CronSchedule.init),
                  let due = schedule.next(after: date, within: wakeUpHorizon) else { return nil }
            guard cron["recurring"] as? Bool ?? true else { return ScheduledWakeUp(due: due, delay: 0) }
            let gap = schedule.next(after: due, within: 3600)?.timeIntervalSince(due) ?? 3600
            return ScheduledWakeUp(due: due, delay: gap == 300 ? 0 : gap / 2)
        }
        .min { $0.due < $1.due }
    }

    /// A plugin's `mode: cancel` line: which harness withdraws which waiting request.
    /// `{"v":1,"mode":"cancel","agent":"<kind>","id":"<32 hex>","pid":N,"event":{}}`
    static func decodeCancel(_ line: Data) -> (agent: AgentKind, requestId: String)? {
        guard line.count <= maxLineBytes,
              let root = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              (root["v"] as? NSNumber)?.intValue == 1,
              root["mode"] as? String == "cancel",
              let agent = (root["agent"] as? String).flatMap(AgentKind.init(rawValue:)),
              let id = root["id"] as? String, isRequestId(id)
        else { return nil }
        return (agent, id)
    }

    /// 32 lowercase hex characters, as `od -tx1` prints 16 random bytes.
    static func isRequestId(_ id: String) -> Bool {
        id.utf8.count == 32 && id.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    /// What a tool call is about, in one line: Bash's command, a file's name, a URL, a pattern.
    static func summary(tool: String, input: Any?) -> String {
        guard let input = input as? [String: Any] else { return tool }
        if let command = input["command"] as? String { return clip(command, 300) }
        if let command = input["command"] as? [String] { return clip(shellLine(command), 300) }
        for key in ["file_path", "notebook_path", "path"] {
            if let path = input[key] as? String { return (path as NSString).lastPathComponent }
        }
        for key in ["url", "pattern", "query", "description", "prompt"] {
            if let text = input[key] as? String { return clip(text, 200) }
        }
        return tool
    }

    /// An argument list as the shell line that runs it: an argument the shell would split or
    /// expand is quoted, so the card shows where each one ends.
    static func shellLine(_ arguments: [String]) -> String {
        arguments.map { argument in
            let plain = !argument.isEmpty && argument.unicodeScalars.allSatisfy {
                $0.isASCII && ($0.properties.isAlphabetic || (48...57).contains($0.value) || "_-./:=@%+,".unicodeScalars.contains($0))
            }
            return plain ? argument : "'" + argument.replacingOccurrences(of: "'", with: "'\\''") + "'"
        }
        .joined(separator: " ")
    }

    /// The longest detail kept; a bigger input is cut there.
    static let detailLimit = 8000

    /// The tool's input in full: a command with its newlines, a whole path or URL.
    static func detail(tool: String, input: Any?) -> String? {
        guard let input = input as? [String: Any] else { return nil }
        let text: String? = if let command = input["command"] as? String { command }
            else if let command = input["command"] as? [String] { shellLine(command) }
            else { ["file_path", "notebook_path", "path", "url", "pattern", "query", "prompt"].lazy.compactMap { input[$0] as? String }.first }
        return text.map { $0.count > detailLimit ? String($0.prefix(detailLimit)) + "..." : $0 }
    }

    /// Bash's own description of the command, when it gave one.
    static func description(tool: String, input: Any?) -> String? {
        guard tool == "Bash", let text = (input as? [String: Any])?["description"] as? String else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : clip(trimmed, 300)
    }

    static func clip(_ text: String, _ limit: Int) -> String {
        let flat = text.split(whereSeparator: \.isNewline).joined(separator: " ")
        return flat.count > limit ? String(flat.prefix(limit)) + "..." : flat
    }
}

import Foundation
import SwiftUI

/// The coding agents Overhead serves.
enum AgentKind: String, CaseIterable, Sendable {
    case claude, codex

    var name: String {
        switch self {
        case .claude: "Claude"
        case .codex: "Codex"
        }
    }

    /// The agent's hue (DESIGN.md, Feature hues): its name, symbol, ring and step accents.
    var hue: Color {
        switch self {
        case .claude: Palette.claude
        case .codex: Palette.codex
        }
    }

    /// SF Symbol for the agent in the shoulders, peeks and the tab.
    var symbol: String {
        switch self {
        case .claude: "sparkle"
        case .codex: "terminal.fill"
        }
    }
}

/// One hook event as the bridge script delivers it, reduced to what the module shows.
/// The wire format (one line, written by `overhead-bridge.sh`):
/// `{"v":1,"mode":"permission"|"event","agent":"claude"|"codex","id":"<32 hex>","pid":N,"event":{...hook JSON...}}`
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
    /// `hook_event_name`: PreToolUse, Stop ...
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
    /// Bash's `description`: what the command is for, in the agent's words.
    var toolDescription: String? = nil
    /// The Agent tool's `subagent_type`: which subagent the call starts.
    var toolSubagentType: String? = nil
}

extension HookMessage {
    /// The longest line accepted from the bridge; a bigger one is dropped unread.
    static let maxLineBytes = 1 << 20

    /// Decodes one wire line. Anything malformed or out of shape is nil: no decision.
    static func decode(_ line: Data) -> HookMessage? {
        guard line.count <= maxLineBytes,
              let root = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              (root["v"] as? NSNumber)?.intValue == 1,
              let mode = (root["mode"] as? String).flatMap(Mode.init(rawValue:)),
              let agent = (root["agent"] as? String).flatMap(AgentKind.init(rawValue:)),
              let id = root["id"] as? String, isRequestId(id),
              let pidNumber = root["pid"] as? NSNumber, pidNumber.int32Value > 1,
              let event = root["event"] as? [String: Any],
              let name = event["hook_event_name"] as? String, !name.isEmpty,
              let session = event["session_id"] as? String, !session.isEmpty
        else { return nil }
        if mode == .permission, name != "PermissionRequest" { return nil }
        let toolName = event["tool_name"] as? String
        let input = event["tool_input"]
        return HookMessage(
            mode: mode,
            agent: agent,
            requestId: id,
            pid: pidNumber.int32Value,
            event: name,
            sessionId: session,
            cwd: event["cwd"] as? String ?? "",
            toolName: toolName,
            toolSummary: toolName.map { summary(tool: $0, input: input) },
            toolUseId: event["tool_use_id"] as? String,
            prompt: (event["prompt"] as? String).map { clip($0, 500) },
            subagentId: event["agent_id"] as? String,
            subagentType: event["agent_type"] as? String,
            lastReply: (event["last_assistant_message"] as? String).map { clip($0, 600) },
            toolDetail: toolName.flatMap { detail(tool: $0, input: input) },
            toolDescription: toolName.flatMap { description(tool: $0, input: input) },
            toolSubagentType: (input as? [String: Any])?["subagent_type"] as? String
        )
    }

    /// 32 lowercase hex characters, as `od -tx1` prints 16 random bytes.
    static func isRequestId(_ id: String) -> Bool {
        id.utf8.count == 32 && id.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    /// What a tool call is about, in one line: Bash's command, a file's name, a URL, a pattern.
    static func summary(tool: String, input: Any?) -> String {
        guard let input = input as? [String: Any] else { return tool }
        if let command = input["command"] as? String { return clip(command, 300) }
        if let command = input["command"] as? [String] { return clip(command.joined(separator: " "), 300) }
        for key in ["file_path", "notebook_path", "path"] {
            if let path = input[key] as? String { return (path as NSString).lastPathComponent }
        }
        for key in ["url", "pattern", "query", "description", "prompt"] {
            if let text = input[key] as? String { return clip(text, 200) }
        }
        return tool
    }

    /// The longest detail kept; a bigger input is cut there.
    static let detailLimit = 8000

    /// The tool's input in full: a command with its newlines, a whole path or URL.
    static func detail(tool: String, input: Any?) -> String? {
        guard let input = input as? [String: Any] else { return nil }
        let text: String? = if let command = input["command"] as? String { command }
            else if let command = input["command"] as? [String] { command.joined(separator: " ") }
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

import Foundation

/// A harness's native hook event, mapped onto the vocabulary the sessions take
/// (SessionStart, UserPromptSubmit, PreToolUse, PostToolUse, Stop, SessionEnd, PermissionRequest).
struct HarnessEvent {
    var name: String
    var sessionId: String
    var cwd: String?
    var toolName: String?
    var toolInput: Any?
    var toolUseId: String?
    var prompt: String?
    var subagentId: String?
    var subagentType: String?
    var lastReply: String?
    /// Why the harness asks (omp guard's text); shown where Bash's description would be.
    var reason: String?
    /// Claude's `background_tasks` and `session_crons`: what still runs and what is scheduled.
    var backgroundTasks: Any?
    var sessionCrons: Any?
    /// Which of the user's prompts the event belongs to.
    var promptId: String?
}

/// One adapter per harness: reads its native `event` object from the wire envelope and decides
/// which lines may ask for permission.
enum HarnessAdapter {
    /// The shared vocabulary; the new harnesses' other events are dropped.
    static let vocabulary: Set<String> = [
        "SessionStart", "UserPromptSubmit", "PreToolUse", "PostToolUse", "Stop", "SessionEnd", "PermissionRequest",
    ]

    /// Whether the harness has a prompt signal Overhead answers (its allowlisted
    /// `PermissionRequest`). Copilot and Antigravity have none until the spike finds one.
    static func asksPermission(_ agent: AgentKind) -> Bool {
        switch agent {
        case .claude, .codex, .devin, .omp, .opencode: true
        case .copilot, .antigravity: false
        }
    }

    /// The native event as the shared vocabulary, or nil when it is out of shape, unknown, or
    /// a permission line the harness may not send.
    static func adapt(_ event: [String: Any], agent: AgentKind, mode: HookMessage.Mode) -> HarnessEvent? {
        let adapted: HarnessEvent? = switch agent {
        case .claude, .codex, .devin: claudeShape(event)
        case .omp: overheadShape(event, toolName: ompToolName)
        case .opencode: overheadShape(event, toolName: { $0 })
        case .copilot: copilot(event)
        case .antigravity: antigravity(event)
        }
        guard let adapted else { return nil }
        let asks = adapted.name == "PermissionRequest"
        switch mode {
        case .permission:
            guard asks, asksPermission(agent) else { return nil }
        case .event:
            // A request never enters the approval queue without a bridge waiting for its answer.
            guard !asks else { return nil }
        }
        return adapted
    }

    // MARK: Shapes

    /// Claude Code's hook JSON, which Codex and Devin share. Any event name passes, as today.
    private static func claudeShape(_ event: [String: Any]) -> HarnessEvent? {
        guard let name = nonEmpty(event["hook_event_name"]), let session = nonEmpty(event["session_id"]) else { return nil }
        return HarnessEvent(
            name: name,
            sessionId: session,
            cwd: event["cwd"] as? String,
            toolName: event["tool_name"] as? String,
            toolInput: event["tool_input"],
            toolUseId: event["tool_use_id"] as? String,
            prompt: event["prompt"] as? String,
            subagentId: event["agent_id"] as? String,
            subagentType: event["agent_type"] as? String,
            lastReply: event["last_assistant_message"] as? String,
            backgroundTasks: event["background_tasks"],
            sessionCrons: event["session_crons"],
            promptId: event["prompt_id"] as? String
        )
    }

    /// What our own plugins (omp extension, OpenCode plugin) send: Claude's vocabulary.
    private static func overheadShape(_ event: [String: Any], toolName: (String) -> String) -> HarnessEvent? {
        guard let name = nonEmpty(event["hook_event_name"]), vocabulary.union(["SubagentStop", "TurnStart"]).contains(name),
              let session = nonEmpty(event["session_id"]) else { return nil }
        return HarnessEvent(
            name: name,
            sessionId: session,
            cwd: event["cwd"] as? String,
            toolName: (event["tool_name"] as? String).map(toolName),
            toolInput: event["tool_input"],
            toolUseId: event["tool_use_id"] as? String,
            prompt: event["prompt"] as? String,
            lastReply: event["last_assistant_message"] as? String,
            reason: event["reason"] as? String,
            backgroundTasks: event["background_tasks"]
        )
    }

    /// Copilot's snake_case payload (PascalCase registration), camelCase fields accepted too.
    private static func copilot(_ event: [String: Any]) -> HarnessEvent? {
        guard let native = nonEmpty(event["hook_event_name"]),
              let name = copilotEvents[native] ?? (vocabulary.contains(native) ? native : nil),
              let session = nonEmpty(event["session_id"]) ?? nonEmpty(event["sessionId"]) else { return nil }
        let tool = (event["tool_name"] as? String) ?? (event["toolName"] as? String)
        return HarnessEvent(
            name: name,
            sessionId: session,
            cwd: event["cwd"] as? String,
            toolName: tool.map { copilotTools[$0] ?? $0 },
            toolInput: parsedArguments(event["tool_input"] ?? event["toolArgs"]),
            prompt: event["prompt"] as? String
        )
    }

    /// Antigravity's camelCase hook input.
    private static func antigravity(_ event: [String: Any]) -> HarnessEvent? {
        guard let name = nonEmpty(event["hookEventName"]), vocabulary.contains(name),
              let session = nonEmpty(event["conversationId"]) else { return nil }
        let call = event["toolCall"] as? [String: Any]
        return HarnessEvent(
            name: name,
            sessionId: session,
            cwd: event["cwd"] as? String,
            toolName: call?["name"] as? String,
            toolInput: parsedArguments(call?["args"]),
            toolUseId: call?["id"] as? String,
            prompt: event["lastUserInput"] as? String
        )
    }

    // MARK: Names

    /// omp's tool names as Claude's, so the summary, detail and description rules apply.
    static func ompToolName(_ name: String) -> String {
        switch name {
        case "bash": "Bash"
        case "edit", "ast_edit": "Edit"
        case "write": "Write"
        case "read": "Read"
        default: name
        }
    }

    /// Copilot's camelCase event names, should a payload carry them.
    private static let copilotEvents: [String: String] = [
        "sessionStart": "SessionStart", "userPromptSubmitted": "UserPromptSubmit",
        "preToolUse": "PreToolUse", "postToolUse": "PostToolUse", "agentStop": "Stop",
        "sessionEnd": "SessionEnd", "permissionRequest": "PermissionRequest",
    ]

    /// Copilot's runtime tool names as Claude's (docs.github.com/en/copilot/reference/hooks-reference).
    private static let copilotTools: [String: String] = [
        "bash": "Bash", "powershell": "Bash", "view": "Read", "create": "Write",
        "edit": "Edit", "str_replace_editor": "Edit", "apply_patch": "Edit",
        "grep": "Grep", "rg": "Grep", "glob": "Glob", "web_fetch": "WebFetch", "web_search": "WebSearch",
    ]

    // MARK: Helpers

    private static func nonEmpty(_ value: Any?) -> String? {
        guard let text = value as? String, !text.isEmpty else { return nil }
        return text
    }

    /// Tool arguments as an object; a JSON string (Copilot's `toolArgs`) is parsed.
    private static func parsedArguments(_ value: Any?) -> Any? {
        guard let text = value as? String else { return value }
        return text.data(using: .utf8).flatMap { try? JSONSerialization.jsonObject(with: $0) } ?? value
    }
}

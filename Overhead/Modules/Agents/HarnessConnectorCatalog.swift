import Foundation

/// The harnesses Overhead connects, each keyed by its `AgentKind` raw value.
///
/// Claude Code and Codex get exactly the hooks of docs/install.md step 7 (the ones
/// scripts/install.sh merges and removes; keep the three in step). The others follow the spec's
/// Wire contract: Devin under `hooks` in its config (nothing when it already runs Claude Code's),
/// Antigravity a named group, Copilot its own file, omp and OpenCode a plugin file.
enum HarnessCatalog {
    /// Every command Overhead writes runs this script; a hook containing it is Overhead's.
    static let bridgeMarker = "/Overhead/bin/overhead-bridge.sh"

    static let bin = "Library/Application Support/Overhead/bin"

    /// `$HOME` stays literal: the harness's shell expands it.
    static func command(_ mode: String, _ agent: String) -> String {
        "/bin/sh \"$HOME/Library/Application Support/Overhead/bin/overhead-bridge.sh\" \(mode) \(agent)"
    }

    static func connectors(_ environment: HarnessEnvironment) -> [HarnessConnector] {
        let claude = connector("claude", "Claude Code", found: [".claude"], targets: [
            .hooks(claudeStyle(path: ".claude/settings.json", agent: "claude", extra: claudeOnly(environment))),
        ] + scripts, environment: environment)
        return [
            claude,
            connector("codex", "Codex", hint: "In the Codex app, trust the hook in Settings > Hooks",
                      found: [".codex"], apps: ["Codex.app"], targets: [
                          .hooks(claudeStyle(path: ".codex/hooks.json", agent: "codex")),
                      ] + scripts, environment: environment),
            connector("omp", "omp", found: [".omp"], targets: [
                .copy(.init(resource: "overhead-omp.js", path: ".omp/agent/extensions/overhead.js", mode: 0o644, isPlugin: true,
                            formerHashes: ["80269e62b8f91af1cde3d7d9b2ece61541551cb9c1ca66aad80e3b02a49be3c3"])), // 1.2.2
            ], environment: environment),
            connector("opencode", "OpenCode", notTested: true, found: [".config/opencode"], apps: ["OpenCode.app"], targets: [
                .copy(.init(resource: "overhead-opencode.js", path: ".config/opencode/plugins/overhead.js", mode: 0o644, isPlugin: true)),
            ], environment: environment),
            connector("devin", "Devin", notTested: true, found: [".config/devin"], apps: ["Devin.app"], targets: [
                .hooks(devin),
            ] + scripts, coveredBy: { env in devinRunsClaudeHooks(env) }, environment: environment),
            connector("antigravity", "Antigravity", notTested: true, found: [".gemini"], apps: ["Antigravity.app"], targets: [
                .hooks(antigravity),
            ] + scripts, environment: environment),
            connector("copilot", "GitHub Copilot", notTested: true, found: [".copilot"], targets: [
                .hooks(copilot),
            ] + scripts, environment: environment),
        ]
    }

    // MARK: Pieces

    private static func connector(_ id: String, _ name: String, notTested: Bool = false, hint: String? = nil,
                                  found: [String], apps: [String] = [], targets: [HarnessTarget],
                                  coveredBy: ((HarnessEnvironment) -> HarnessConnector.Cover?)? = nil,
                                  environment: HarnessEnvironment) -> HarnessConnector {
        HarnessConnector(id: id, name: name, notTested: notTested, hint: hint, foundPaths: found, appNames: apps,
                         targets: targets, coveredBy: coveredBy, environment: environment)
    }

    /// The bridge and status line scripts, copied out of the app as install.md step 7 does.
    private static let scripts: [HarnessTarget] = ["overhead-bridge.sh", "overhead-statusline.sh"].map {
        .copy(.init(resource: $0, path: "\(bin)/\($0)", mode: 0o755, isPlugin: false))
    }

    private typealias V = HarnessJSONValue

    private static func hook(_ command: String, async: Bool = false, timeout: Int? = nil) -> V {
        var members: [V.Member] = [.init(key: "type", value: .string("command"))]
        if async { members.append(.init(key: "async", value: .bool(true))) }
        if let timeout { members.append(.init(key: "timeout", value: .number(String(timeout)))) }
        members.append(.init(key: "command", value: .string(command)))
        return .object(members)
    }

    private static func group(_ hooks: V, matcher: String? = nil) -> V {
        guard let matcher else { return .obj(["hooks": .array([hooks])]) }
        return .obj(["matcher": .string(matcher), "hooks": .array([hooks])])
    }

    /// How a turn ends without a Stop, which only Claude Code tells. An `Interrupt` hook is never
    /// async there, and a version that does not know it opens every session with a warning. Before
    /// 2.1.101 one unknown hook made Claude Code ignore the whole settings file, so no hook goes to
    /// a version that may not know it.
    private static func claudeOnly(_ environment: HarnessEnvironment) -> [(key: String, value: V)] {
        let event = command("event", "claude")
        let version = claudeVersion(environment)
        guard isVersion(version, atLeast: [2, 1, 78]) else { return [] }
        var entries = [
            (key: "PostToolUseFailure", value: group(hook(event, async: true), matcher: "*")),
            (key: "StopFailure", value: group(hook(event, async: true))),
        ]
        if isVersion(version, atLeast: [2, 1, 335]) { entries.append((key: "Interrupt", value: group(hook(event)))) }
        return entries
    }

    /// The newest Claude Code that ran here, from its own state file; nil when it does not say.
    private static func claudeVersion(_ environment: HarnessEnvironment) -> String? {
        guard let data = FileManager.default.contents(atPath: environment.url(".claude.json").path),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return root["lastReleaseNotesSeen"] as? String
    }

    /// `StopFailure` came with 2.1.78, `Interrupt` with 2.1.335. False when the version is unknown.
    private static func isVersion(_ version: String?, atLeast least: [Int]) -> Bool {
        let parts = (version ?? "").split(separator: ".").map { Int($0) ?? 0 }
        return parts.count == 3 && !parts.lexicographicallyPrecedes(least)
    }

    /// docs/install.md step 7, in install.sh's order and key order.
    private static func claudeStyle(path: String, agent: String, extra: [(key: String, value: V)] = []) -> HarnessHooksTarget {
        let event = command("event", agent)
        return HarnessHooksTarget(path: path, skeleton: .object([]), container: ["hooks"], style: .list, entries: [
            ("PermissionRequest", group(hook(command("permission", agent), timeout: 120), matcher: "*")),
            ("PreToolUse", group(hook(event, async: true), matcher: "*")),
            ("PostToolUse", group(hook(event, async: true), matcher: "*")),
            ("UserPromptSubmit", group(hook(event, async: true))),
            ("SubagentStart", group(hook(event, async: true))),
            ("SubagentStop", group(hook(event, async: true))),
            ("Stop", group(hook(event, async: true))),
            ("SessionEnd", group(hook(event, async: true))),
        ] + extra)
    }

    /// Devin's own hooks: Claude's format without `async` (Devin does not document it) and
    /// without a matcher (Devin's matcher is a regex; omitted matches every tool).
    private static let devin: HarnessHooksTarget = {
        let event = command("event", "devin")
        return HarnessHooksTarget(path: ".config/devin/config.json", skeleton: .object([]), container: ["hooks"], style: .list, entries: [
            ("PermissionRequest", group(hook(command("permission", "devin"), timeout: 120))),
            ("SessionStart", group(hook(event))),
            ("UserPromptSubmit", group(hook(event))),
            ("PreToolUse", group(hook(event))),
            ("PostToolUse", group(hook(event))),
            ("Stop", group(hook(event))),
            ("SessionEnd", group(hook(event))),
        ])
    }()

    /// One group named "overhead": tool events nest their handlers under a matcher, the others
    /// take handlers directly (Antigravity's hooks.json). No permission hook until the spike.
    private static let antigravity: HarnessHooksTarget = {
        let event = command("event", "antigravity")
        let group: V = .obj([
            "SessionStart": .array([hook(event)]),
            "PreToolUse": .array([Self.group(hook(event), matcher: "*")]),
            "PostToolUse": .array([Self.group(hook(event), matcher: "*")]),
            "Stop": .array([hook(event)]),
        ])
        return HarnessHooksTarget(path: ".gemini/config/hooks.json", skeleton: .object([]), container: [], style: .named,
                                  entries: [("overhead", group)])
    }()

    /// Copilot's own file, PascalCase events (snake_case payloads). No permission hook until the spike.
    private static let copilot: HarnessHooksTarget = {
        let handler: V = .obj(["type": .string("command"), "bash": .string(command("event", "copilot"))])
        let events = ["SessionStart", "SessionEnd", "UserPromptSubmit", "PreToolUse", "PostToolUse", "Stop"]
        return HarnessHooksTarget(path: ".copilot/hooks/overhead.json",
                                  skeleton: .obj(["version": .number("1"), "hooks": .object([])]),
                                  container: ["hooks"], style: .list,
                                  entries: events.map { (key: $0, value: handler) })
    }()

    /// Devin reads ~/.claude/settings.json unless `read_config_from.claude` is false in its config.
    private static func devinRunsClaudeHooks(_ environment: HarnessEnvironment) -> HarnessConnector.Cover? {
        let config = environment.url(".config/devin/config.json")
        if let data = try? HarnessFileState.read(config).data,
           let root = try? HarnessJSON.parse(data),
           root.value(at: ["read_config_from", "claude"]) == .bool(false) {
            return nil
        }
        let claude = connectors(environment).first { $0.id == "claude" }
        // Hooks an older version wrote still run.
        if claude?.isConnected == true || claude?.isOutdated == true {
            return .init(note: "Devin runs Claude Code's hooks, which are connected; nothing to write.", isConnected: true)
        }
        return .init(note: "Devin runs Claude Code's hooks: connect Claude Code and Devin's prompts show in the notch.",
                     isConnected: false)
    }
}

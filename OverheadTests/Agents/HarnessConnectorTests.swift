import Foundation
import Testing
@testable import Overhead

/// A temporary HOME with fixture resources; never the real home.
final class HarnessSandbox {
    let home: URL
    let resources: URL
    var failOnWrite: ((URL) -> Bool)?

    init(resources names: [String] = ["overhead-bridge.sh", "overhead-statusline.sh", "overhead-omp.js", "overhead-opencode.js"]) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("overhead-harness-\(UUID().uuidString)")
        home = root.appendingPathComponent("home")
        resources = root.appendingPathComponent("resources")
        try! FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try! FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
        for name in names {
            try! Data("// fixture \(name)\n".utf8).write(to: resources.appendingPathComponent(name))
        }
    }

    struct InjectedFailure: Error {}

    var environment: HarnessEnvironment {
        let resources = resources
        return HarnessEnvironment(
            home: home,
            resource: { name in
                let url = resources.appendingPathComponent(name)
                return FileManager.default.fileExists(atPath: url.path) ? url : nil
            },
            applicationDirs: [],
            afterWrite: { [weak self] url in
                if self?.failOnWrite?(url) == true { throw InjectedFailure() }
            }
        )
    }

    func connector(_ id: String) -> HarnessConnector {
        HarnessCatalog.connectors(environment).first { $0.id == id }!
    }

    func url(_ relative: String) -> URL { home.appendingPathComponent(relative) }

    func write(_ relative: String, _ text: String) {
        let url = url(relative)
        try! FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try! Data(text.utf8).write(to: url)
    }

    func mkdir(_ relative: String) {
        try! FileManager.default.createDirectory(at: url(relative), withIntermediateDirectories: true)
    }

    func read(_ relative: String) -> String? {
        (try? Data(contentsOf: url(relative))).map { String(decoding: $0, as: UTF8.self) }
    }

    func exists(_ relative: String) -> Bool {
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: url(relative).path, isDirectory: &isDir)
    }

    func json(_ relative: String) -> [String: Any] {
        let data = try! Data(contentsOf: url(relative))
        return try! JSONSerialization.jsonObject(with: data) as! [String: Any]
    }

    func mode(_ relative: String) -> Int {
        let attributes = try! FileManager.default.attributesOfItem(atPath: url(relative).path)
        return (attributes[.posixPermissions] as! NSNumber).intValue
    }
}

private let bin = "Library/Application Support/Overhead/bin"

private func command(_ mode: String, _ agent: String) -> String {
    "/bin/sh \"$HOME/Library/Application Support/Overhead/bin/overhead-bridge.sh\" \(mode) \(agent)"
}

/// Every string anywhere inside a decoded JSON value.
private func strings(in value: Any) -> [String] {
    switch value {
    case let s as String: [s]
    case let a as [Any]: a.flatMap { strings(in: $0) }
    case let d as [String: Any]: d.values.flatMap { strings(in: $0) }
    default: []
    }
}

/// A settings file the user already has, written the way Claude Code writes it.
private let claudeSettings = """
{
  "model": "opus",
  "hooks": {
    "PreToolUse": [
      {
        "matcher": "Bash",
        "hooks": [
          {
            "type": "command",
            "command": "echo mine"
          }
        ]
      }
    ]
  },
  "zeta": 1.50
}

"""

struct HarnessConnectorTests {
    // MARK: Claude Code

    @Test func claudeConnectMergesIntoExistingSettingsKeepingOtherKeysAndOrder() throws {
        let box = HarnessSandbox()
        box.write(".claude/settings.json", claudeSettings)
        let claude = box.connector("claude")
        #expect(claude.isFound)
        #expect(!claude.isConnected)

        let result = try claude.connect()
        #expect(result.userEdited.isEmpty)
        #expect(claude.isConnected)

        let text = try #require(box.read(".claude/settings.json"))
        let parsed = try HarnessJSON.parse(Data(text.utf8))
        #expect(parsed.objectKeys == ["model", "hooks", "zeta"])
        #expect(text.contains("\"zeta\": 1.50"))
        let settings = box.json(".claude/settings.json")
        let hooks = try #require(settings["hooks"] as? [String: Any])
        #expect(Set(hooks.keys) == ["PermissionRequest", "PreToolUse", "PostToolUse", "UserPromptSubmit",
                                    "SubagentStart", "SubagentStop", "Stop", "SessionEnd"])
        let pre = try #require(hooks["PreToolUse"] as? [[String: Any]])
        #expect(pre.count == 2)
        #expect(strings(in: pre[0]).contains("echo mine"))
        #expect(pre[1]["matcher"] as? String == "*")
        let preHook = try #require((pre[1]["hooks"] as? [[String: Any]])?.first)
        #expect(preHook["command"] as? String == command("event", "claude"))
        #expect(preHook["async"] as? Bool == true)
        let permission = try #require((hooks["PermissionRequest"] as? [[String: Any]])?.first)
        let permissionHook = try #require((permission["hooks"] as? [[String: Any]])?.first)
        #expect(permissionHook["command"] as? String == command("permission", "claude"))
        #expect(permissionHook["timeout"] as? Int == 120)
        let stop = try #require((hooks["Stop"] as? [[String: Any]])?.first)
        #expect(stop["matcher"] == nil)

        // The scripts are copied out of the app, as install.md step 7 does.
        #expect(box.read("\(bin)/overhead-bridge.sh") == "// fixture overhead-bridge.sh\n")
        #expect(box.read("\(bin)/overhead-statusline.sh") == "// fixture overhead-statusline.sh\n")
    }

    /// Claude Code before 2.1.335 opens every session with a warning about a hook it does not know.
    @Test(arguments: [("2.1.334", false), ("2.1.335", true), ("2.2.0", true), ("3.0.1", true), ("2.0.400", false), ("odd", false)])
    func theInterruptHookIsAddedForVersionsThatKnowIt(_ version: String, _ isAdded: Bool) throws {
        let box = HarnessSandbox()
        box.mkdir(".claude")
        box.write(".claude.json", #"{"lastReleaseNotesSeen":"\#(version)"}"#)
        try box.connector("claude").connect()
        let hooks = try #require(box.json(".claude/settings.json")["hooks"] as? [String: Any])
        #expect((hooks["Interrupt"] != nil) == isAdded)
        #expect(box.connector("claude").isConnected)
        try box.connector("claude").disconnect()
        #expect(!box.exists(".claude/settings.json"))
    }

    /// Claude Code before 2.1.101 ignores the whole settings file for a hook it does not know, and
    /// `StopFailure` came with 2.1.78.
    @Test(arguments: [("2.1.77", false), ("2.1.78", true), ("2.1.335", true), ("odd", false)])
    func theFailureHooksAreAddedForVersionsThatKnowThem(_ version: String, _ isAdded: Bool) throws {
        let box = HarnessSandbox()
        box.mkdir(".claude")
        box.write(".claude.json", #"{"lastReleaseNotesSeen":"\#(version)"}"#)
        try box.connector("claude").connect()
        let hooks = try #require(box.json(".claude/settings.json")["hooks"] as? [String: Any])
        #expect((hooks["StopFailure"] != nil) == isAdded)
        #expect((hooks["PostToolUseFailure"] != nil) == isAdded)
        #expect(hooks["Stop"] != nil)
        #expect(box.connector("claude").isConnected)
    }

    /// Connected by an older Overhead: Connect adds what is missing, and nothing twice.
    @Test func connectAddsTheHooksAnOlderOverheadLeftOut() throws {
        let box = HarnessSandbox()
        box.write(".claude/settings.json", claudeSettings)
        try box.connector("claude").connect()
        box.write(".claude.json", #"{"lastReleaseNotesSeen":"2.1.358"}"#)
        #expect(!box.connector("claude").isConnected)
        try box.connector("claude").connect()
        let hooks = try #require(box.json(".claude/settings.json")["hooks"] as? [String: [Any]])
        #expect(hooks["Interrupt"]?.count == 1)
        #expect(hooks["Stop"]?.count == 1)
    }

    @Test func claudeDisconnectRestoresTheFileByteForByte() throws {
        let box = HarnessSandbox()
        box.write(".claude/settings.json", claudeSettings)
        let claude = box.connector("claude")
        try claude.connect()
        let result = try claude.disconnect()
        #expect(result.userEdited.isEmpty)
        #expect(box.read(".claude/settings.json") == claudeSettings)
        #expect(!claude.isConnected)
    }

    @Test func aSecondConnectIsANoOp() throws {
        let box = HarnessSandbox()
        box.write(".claude/settings.json", claudeSettings)
        let claude = box.connector("claude")
        try claude.connect()
        let after = box.read(".claude/settings.json")
        let plan = try claude.plan()
        #expect(plan.changes.isEmpty)
        try claude.connect()
        #expect(box.read(".claude/settings.json") == after)
    }

    @Test func connectRecognisesHooksTheInstallerAlreadyAdded() throws {
        let box = HarnessSandbox()
        box.write(".claude/settings.json", claudeSettings)
        try box.connector("claude").connect()
        // A second app run with no record of its own (the record file is gone).
        try FileManager.default.removeItem(at: box.url("Library/Application Support/Overhead/connectors"))
        let claude = box.connector("claude")
        #expect(claude.isConnected)
        #expect(try claude.plan().changes.isEmpty)
        try claude.disconnect()
        let hooks = box.json(".claude/settings.json")["hooks"] as? [String: Any]
        #expect(!strings(in: hooks ?? [:]).contains { $0.contains("overhead-bridge.sh") })
        #expect(strings(in: hooks ?? [:]).contains("echo mine"))
    }

    /// An older installer wrote the bridge with the home folder spelled out instead of `$HOME`:
    /// Connect counts those hooks as there and adds no second copy (each event would reach the
    /// notch twice, and a request answered in the terminal would leave its twin behind).
    @Test func connectRecognisesHooksWrittenWithTheHomePathSpelledOut() throws {
        let box = HarnessSandbox()
        box.write(".claude/settings.json", claudeSettings)
        try box.connector("claude").connect()
        let spelledOut = box.read(".claude/settings.json")!
            .replacingOccurrences(of: "$HOME", with: box.home.path)
        box.write(".claude/settings.json", spelledOut)
        try FileManager.default.removeItem(at: box.url("Library/Application Support/Overhead/connectors"))
        let claude = box.connector("claude")
        #expect(claude.isConnected)
        #expect(try claude.plan().changes.isEmpty)
        // Disconnect takes those hooks out too.
        try claude.disconnect()
        let hooks = box.json(".claude/settings.json")["hooks"] as? [String: Any]
        #expect(!strings(in: hooks ?? [:]).contains { $0.contains("overhead-bridge.sh") })
        #expect(strings(in: hooks ?? [:]).contains("echo mine"))
        #expect(!box.connector("claude").isConnected)
    }

    /// Only the bridge as Overhead writes it counts: a command that merely names the script, one
    /// under another home or one for another mode is not Overhead's hook.
    @Test(arguments: [
        "echo \"/tmp/Overhead/bin/overhead-bridge.sh\" permission claude",
        "/bin/sh \"/Users/someone/Library/Application Support/Overhead/bin/overhead-bridge.sh\" permission claude",
        "/bin/sh \"$HOME/Library/Application Support/Overhead/bin/overhead-bridge.sh\" event claude",
    ])
    func aLookalikeCommandDoesNotCountAsTheHook(lookalike: String) throws {
        let box = HarnessSandbox()
        let escaped = lookalike.replacingOccurrences(of: "\"", with: "\\\"")
        box.write(".claude/settings.json", """
            {"hooks": {"PermissionRequest": [{"matcher": "*", "hooks": [{"type": "command", "command": "\(escaped)"}]}]}}
            """)
        let claude = box.connector("claude")
        #expect(!claude.isConnected)
        try claude.connect()
        let hooks = box.json(".claude/settings.json")["hooks"] as? [String: Any]
        let permission = strings(in: hooks?["PermissionRequest"] ?? [])
        #expect(permission.contains(command("permission", "claude")))
        #expect(permission.contains(lookalike))
    }

    /// The file before Connect already ran some of Overhead's hooks (an older installer, one
    /// event deleted by hand): Disconnect takes them out too instead of restoring them.
    @Test func disconnectNeverRestoresABackupThatRunsOverheadsHooks() throws {
        let box = HarnessSandbox()
        let partial = "{\n  \"hooks\": {\n    \"PermissionRequest\": [\n      {\n        \"matcher\": \"*\",\n        \"hooks\": [\n          {\n            \"type\": \"command\",\n            \"timeout\": 120,\n            \"command\": \"\(command("permission", "claude").replacingOccurrences(of: "\"", with: "\\\""))\"\n          }\n        ]\n      }\n    ]\n  }\n}\n"
        box.write(".claude/settings.json", partial)
        let claude = box.connector("claude")
        try claude.connect()
        #expect(claude.isConnected)
        try claude.disconnect()
        let text = box.read(".claude/settings.json") ?? ""
        #expect(!text.contains("overhead-bridge.sh"))
        #expect(!claude.isConnected)
    }

    @Test func disconnectAfterOtherEditsRemovesOnlyOverheadEntries() throws {
        let box = HarnessSandbox()
        box.write(".claude/settings.json", claudeSettings)
        let claude = box.connector("claude")
        try claude.connect()
        // The user changes something else in the meantime.
        let edited = try #require(box.read(".claude/settings.json")).replacingOccurrences(of: "\"opus\"", with: "\"sonnet\"")
        box.write(".claude/settings.json", edited)

        try claude.disconnect()
        let parsed = try HarnessJSON.parse(Data(try #require(box.read(".claude/settings.json")).utf8))
        #expect(parsed.objectKeys == ["model", "hooks", "zeta"])
        let settings = box.json(".claude/settings.json")
        #expect(settings["model"] as? String == "sonnet")
        let hooks = try #require(settings["hooks"] as? [String: Any])
        #expect(Set(hooks.keys) == ["PreToolUse"])
        #expect(!strings(in: hooks).contains { $0.contains("overhead-bridge.sh") })
    }

    @Test func aUserEditedOverheadEntryIsReportedNotRemoved() throws {
        let box = HarnessSandbox()
        box.write(".claude/settings.json", claudeSettings)
        let claude = box.connector("claude")
        try claude.connect()
        let edited = try #require(box.read(".claude/settings.json")).replacingOccurrences(of: "\"timeout\": 120", with: "\"timeout\": 60")
        box.write(".claude/settings.json", edited)

        let result = try claude.disconnect()
        #expect(result.userEdited.count == 1)
        #expect(result.userEdited.first?.contains("PermissionRequest") == true)
        let hooks = try #require(box.json(".claude/settings.json")["hooks"] as? [String: Any])
        #expect(Set(hooks.keys) == ["PreToolUse", "PermissionRequest"])
        #expect(strings(in: hooks).contains(command("permission", "claude")))
        #expect(!strings(in: hooks).contains(command("event", "claude")))
    }

    // MARK: Refusals

    @Test func aSymlinkIsRefusedUntouched() throws {
        let box = HarnessSandbox()
        box.write("elsewhere.json", "{}\n")
        box.mkdir(".claude")
        try FileManager.default.createSymbolicLink(at: box.url(".claude/settings.json"), withDestinationURL: box.url("elsewhere.json"))
        let claude = box.connector("claude")
        #expect(throws: HarnessConnectError.self) { try claude.connect() }
        #expect(box.read("elsewhere.json") == "{}\n")
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: box.url(".claude/settings.json").path) == box.url("elsewhere.json").path)
        #expect(!box.exists(bin))
    }

    @Test func aDirectoryInPlaceOfTheFileIsRefused() throws {
        let box = HarnessSandbox()
        box.mkdir(".claude/settings.json")
        #expect(throws: HarnessConnectError.self) { try box.connector("claude").connect() }
    }

    @Test(arguments: ["{\"hooks\": {}, \"hooks\": {\"Stop\": []}}", "{ \"model\": ", "{\n  // a comment\n  \"model\": \"opus\"\n}\n", "[1, 2]", "{\"hooks\": []}"])
    func unparseableContentIsRefusedUntouched(text: String) throws {
        let box = HarnessSandbox()
        box.write(".claude/settings.json", text)
        #expect(throws: HarnessConnectError.self) { try box.connector("claude").connect() }
        #expect(box.read(".claude/settings.json") == text)
        #expect(!box.exists(bin))
    }

    @Test func aFileChangedBetweenPlanAndCommitIsRefusedUntouched() throws {
        let box = HarnessSandbox()
        box.write(".claude/settings.json", claudeSettings)
        let claude = box.connector("claude")
        let plan = try claude.plan()
        box.write(".claude/settings.json", "{\"changed\": true}\n")
        #expect(throws: HarnessConnectError.self) { try claude.commit(plan) }
        #expect(box.read(".claude/settings.json") == "{\"changed\": true}\n")
        #expect(!box.exists(bin))
    }

    @Test func theFileModeIsKept() throws {
        let box = HarnessSandbox()
        box.write(".claude/settings.json", claudeSettings)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: box.url(".claude/settings.json").path)
        try box.connector("claude").connect()
        #expect(box.mode(".claude/settings.json") == 0o600)
    }

    @Test func aFailedWriteRollsEverythingBack() throws {
        let box = HarnessSandbox()
        box.write(".claude/settings.json", claudeSettings)
        box.failOnWrite = { $0.lastPathComponent == "settings.json" }
        let claude = box.connector("claude")
        #expect(throws: HarnessConnectError.self) { try claude.connect() }
        #expect(box.read(".claude/settings.json") == claudeSettings)
        #expect(!box.exists("\(bin)/overhead-bridge.sh"))
        #expect(!claude.isConnected)
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: box.url(".claude").path)
        #expect(leftovers == ["settings.json"])
    }

    @Test func connectKeepsATimestampedBackup() throws {
        let box = HarnessSandbox()
        box.write(".claude/settings.json", claudeSettings)
        try box.connector("claude").connect()
        let folder = box.url("Library/Application Support/Overhead/backups/claude")
        let backups = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        #expect(backups.count == 1)
        #expect(backups.first?.hasPrefix("settings.json.") == true)
        let backup = try String(contentsOf: folder.appendingPathComponent(try #require(backups.first)), encoding: .utf8)
        #expect(backup == claudeSettings)
    }

    @Test func thePlanShowsAReadableBeforeAndAfter() throws {
        let box = HarnessSandbox()
        box.write(".claude/settings.json", claudeSettings)
        let plan = try box.connector("claude").plan()
        let settings = try #require(plan.changes.first { $0.path.lastPathComponent == "settings.json" })
        #expect(settings.beforeText == claudeSettings)
        // As written in the file: JSON escapes the quotes around the script path.
        #expect(settings.afterText?.contains("overhead-bridge.sh\\\" permission claude") == true)
        #expect(settings.diff.contains { $0.kind == .added && $0.text.contains("overhead-bridge.sh") })
        #expect(!settings.diff.contains { $0.kind == .removed })
        #expect(plan.changes.contains { $0.path.lastPathComponent == "overhead-bridge.sh" })
    }

    @Test func foundFollowsTheConfigFolder() {
        let box = HarnessSandbox()
        #expect(!box.connector("claude").isFound)
        box.mkdir(".claude")
        #expect(box.connector("claude").isFound)
    }

    // MARK: Codex

    @Test func codexCreatesHooksJsonAndDisconnectRemovesIt() throws {
        let box = HarnessSandbox()
        box.mkdir(".codex")
        let codex = box.connector("codex")
        try codex.connect()
        let hooks = try #require(box.json(".codex/hooks.json")["hooks"] as? [String: Any])
        #expect(hooks.count == 8)
        #expect(strings(in: hooks).contains(command("permission", "codex")))
        #expect(codex.hint != nil)
        try codex.disconnect()
        #expect(!box.exists(".codex/hooks.json"))
    }

    // MARK: Devin

    @Test func devinWritesNothingWhenClaudeIsConnected() throws {
        let box = HarnessSandbox()
        box.mkdir(".claude")
        box.mkdir(".config/devin")
        try box.connector("claude").connect()
        let devin = box.connector("devin")
        #expect(devin.isConnected)
        let plan = try devin.plan()
        #expect(plan.changes.isEmpty)
        #expect(!plan.notes.isEmpty)
        try devin.connect()
        #expect(!box.exists(".config/devin/config.json"))
    }

    /// Devin reads Claude Code's settings by default: Connect is a check pointing at Claude
    /// Code, never a second set of hooks (two cards per prompt once Claude is connected).
    @Test func devinThatReadsClaudesSettingsWritesNothingWhileClaudeIsNotConnected() throws {
        let box = HarnessSandbox()
        box.mkdir(".claude")
        box.mkdir(".config/devin")
        let devin = box.connector("devin")
        #expect(!devin.isConnected)
        let plan = try devin.plan()
        #expect(plan.changes.isEmpty)
        #expect(plan.notes.contains { $0.contains("Claude Code") })
        try devin.connect()
        #expect(!box.exists(".config/devin/config.json"))
        #expect(!devin.isConnected)
        try box.connector("claude").connect()
        #expect(devin.isConnected)
    }

    @Test func devinWritesItsOwnHooksWhenItDoesNotReadClaudesSettings() throws {
        let box = HarnessSandbox()
        box.mkdir(".claude")
        try box.connector("claude").connect()
        let config = "{\n  \"read_config_from\": {\n    \"claude\": false\n  }\n}\n"
        box.write(".config/devin/config.json", config)
        let devin = box.connector("devin")
        #expect(!devin.isConnected)
        try devin.connect()
        let json = box.json(".config/devin/config.json")
        #expect((json["read_config_from"] as? [String: Any])?["claude"] as? Bool == false)
        let hooks = try #require(json["hooks"] as? [String: Any])
        #expect(strings(in: hooks).contains(command("permission", "devin")))
        #expect(strings(in: hooks).contains(command("event", "devin")))
        #expect(devin.isConnected)
        try devin.disconnect()
        #expect(box.read(".config/devin/config.json") == config)
    }

    // MARK: Antigravity

    @Test func antigravityAddsANamedGroupBesideTheUsersGroups() throws {
        let box = HarnessSandbox()
        let original = "{\n  \"lint\": {\n    \"PostToolUse\": []\n  }\n}\n"
        box.write(".gemini/config/hooks.json", original)
        let antigravity = box.connector("antigravity")
        #expect(antigravity.notTested)
        try antigravity.connect()

        let parsed = try HarnessJSON.parse(Data(try #require(box.read(".gemini/config/hooks.json")).utf8))
        #expect(parsed.objectKeys == ["lint", "overhead"])
        let group = try #require(box.json(".gemini/config/hooks.json")["overhead"] as? [String: Any])
        #expect(Set(group.keys) == ["SessionStart", "PreToolUse", "PostToolUse", "Stop"])
        let start = try #require((group["SessionStart"] as? [[String: Any]])?.first)
        #expect(start["command"] as? String == command("event", "antigravity"))
        let pre = try #require((group["PreToolUse"] as? [[String: Any]])?.first)
        #expect(pre["matcher"] as? String == "*")
        #expect(((pre["hooks"] as? [[String: Any]])?.first)?["command"] as? String == command("event", "antigravity"))
        #expect(!strings(in: group).contains { $0.contains("permission") })

        try antigravity.disconnect()
        #expect(box.read(".gemini/config/hooks.json") == original)
    }

    @Test func aUsersOwnOverheadGroupIsNotOverheadsConnection() throws {
        let box = HarnessSandbox()
        let original = "{\n  \"overhead\": {\n    \"Stop\": []\n  }\n}\n"
        box.write(".gemini/config/hooks.json", original)
        let antigravity = box.connector("antigravity")
        #expect(!antigravity.isConnected)
        try antigravity.connect()
        #expect(box.read(".gemini/config/hooks.json") == original)
        #expect(!antigravity.isConnected)
    }

    // MARK: Copilot

    @Test func copilotWritesItsOwnHooksFile() throws {
        let box = HarnessSandbox()
        box.mkdir(".copilot")
        let copilot = box.connector("copilot")
        try copilot.connect()
        let json = box.json(".copilot/hooks/overhead.json")
        #expect(json["version"] as? Int == 1)
        let hooks = try #require(json["hooks"] as? [String: Any])
        #expect(Set(hooks.keys) == ["SessionStart", "SessionEnd", "UserPromptSubmit", "PreToolUse", "PostToolUse", "Stop"])
        #expect(Set(strings(in: hooks).filter { $0.contains("overhead-bridge.sh") }) == [command("event", "copilot")])
        try copilot.disconnect()
        #expect(!box.exists(".copilot/hooks/overhead.json"))
    }

    // MARK: Plugins

    @Test(arguments: [("omp", ".omp/agent/extensions/overhead.js", "overhead-omp.js"),
                      ("opencode", ".config/opencode/plugins/overhead.js", "overhead-opencode.js")])
    func pluginsAreCopiedAndRemoved(id: String, path: String, resource: String) throws {
        let box = HarnessSandbox()
        let connector = box.connector(id)
        try connector.connect()
        #expect(box.read(path) == "// fixture \(resource)\n")
        #expect(connector.isConnected)
        #expect(try connector.plan().changes.isEmpty)
        try connector.disconnect()
        #expect(!box.exists(path))
        #expect(!box.exists(bin))
    }

    /// A new Overhead ships a new plugin: the old one still runs, but Settings must say so.
    @Test func anOldPluginIsOutdatedUntilConnectedAgain() throws {
        let box = HarnessSandbox()
        let omp = box.connector("omp")
        #expect(!omp.isOutdated)
        try omp.connect()
        #expect(!omp.isOutdated)
        try Data("// newer\n".utf8).write(to: box.resources.appendingPathComponent("overhead-omp.js"))
        #expect(omp.isOutdated)
        try omp.connect()
        #expect(!omp.isOutdated)
        #expect(omp.isConnected)
        #expect(box.read(".omp/agent/extensions/overhead.js") == "// newer\n")
    }

    /// The bridge every hook runs is shared: an old one is told too.
    @Test func anOldBridgeIsOutdatedUntilConnectedAgain() throws {
        let box = HarnessSandbox()
        let claude = box.connector("claude")
        try claude.connect()
        try Data("# newer\n".utf8).write(to: box.resources.appendingPathComponent("overhead-bridge.sh"))
        #expect(claude.isOutdated)
        try claude.connect()
        #expect(!claude.isOutdated)
    }

    /// An older Overhead wrote fewer hooks than this one.
    @Test func hooksOfAnOlderVersionAreOutdatedNotGone() throws {
        let box = HarnessSandbox()
        box.write(".claude/settings.json", claudeSettings)
        let claude = box.connector("claude")
        #expect(!claude.isOutdated)
        try claude.connect()
        box.write(".claude.json", #"{"lastReleaseNotesSeen":"2.1.358"}"#)
        let newer = box.connector("claude")
        #expect(newer.isOutdated)
        try newer.connect()
        #expect(!newer.isOutdated)
        try newer.disconnect()
        #expect(!newer.isOutdated)
    }

    /// The user's own change to a hook is no older version, and no second hook goes beside it.
    @Test func anEditedHookStaysConnectedAndAlone() throws {
        let box = HarnessSandbox()
        let claude = box.connector("claude")
        try claude.connect()
        let text = try #require(box.read(".claude/settings.json"))
        let edited = text.replacingOccurrences(of: "permission claude", with: "permission claude 2>/dev/null")
        #expect(edited != text)
        box.write(".claude/settings.json", edited)
        #expect(claude.isConnected)
        #expect(!claude.isOutdated)
        // A real update adds the new hooks only.
        box.write(".claude.json", #"{"lastReleaseNotesSeen":"2.1.358"}"#)
        let newer = box.connector("claude")
        #expect(newer.isOutdated)
        try newer.connect()
        #expect(newer.isConnected)
        #expect(!newer.isOutdated)
        let hooks = try #require(box.json(".claude/settings.json")["hooks"] as? [String: [Any]])
        #expect(hooks["PermissionRequest"]?.count == 1)
        #expect(hooks["Interrupt"]?.count == 1)
        let result = try newer.disconnect()
        #expect(result.userEdited.contains { $0.contains("PermissionRequest") })
        #expect(!newer.isOutdated)
    }

    @Test func aHookTheUserTookOutIsNoOlderVersion() throws {
        let box = HarnessSandbox()
        let claude = box.connector("claude")
        try claude.connect()
        let text = try #require(box.read(".claude/settings.json"))
        box.write(".claude/settings.json", text.replacingOccurrences(of: "\"SubagentStop\"", with: "\"Unused\""))
        #expect(!claude.isOutdated)
    }

    /// What Connect would refuse is not offered.
    @Test func anUpdateThatCannotSucceedIsNotOffered() throws {
        let box = HarnessSandbox()
        try box.connector("claude").connect()
        let bridge = box.url(bin + "/overhead-bridge.sh")
        try FileManager.default.moveItem(at: bridge, to: box.url("elsewhere.sh"))
        try FileManager.default.createSymbolicLink(at: bridge, withDestinationURL: box.url("elsewhere.sh"))
        #expect(!box.connector("claude").isOutdated)
    }

    /// The record is gone, but the file is the plugin 1.2.2 shipped: still Overhead's own.
    @Test func thePluginOfAnEarlierReleaseIsKnownWithoutARecord() throws {
        let old = Data("// 1.2.2\n".utf8)
        let box = HarnessSandbox()
        let plugin = HarnessCopyTarget(
            resource: "overhead-omp.js", path: ".omp/agent/extensions/overhead.js", mode: 0o644, isPlugin: true,
            formerHashes: [HarnessHash.of(old)])
        let omp = HarnessConnector(
            id: "omp", name: "omp", notTested: false, hint: nil, foundPaths: [".omp"], appNames: [],
            targets: [.copy(plugin)], coveredBy: nil, environment: box.environment)
        box.write(plugin.path, "// 1.2.2\n")
        #expect(omp.isConnected)
        #expect(omp.isOutdated)
        try omp.connect()
        #expect(box.read(plugin.path) == "// fixture overhead-omp.js\n")
        box.write(plugin.path, "// 1.2.2\n")
        try omp.disconnect()
        #expect(!box.exists(plugin.path))
    }

    /// Claude Code's older hooks still run for Devin.
    @Test func devinStaysConnectedWhileClaudesHooksAreOutdated() throws {
        let box = HarnessSandbox()
        box.mkdir(".config/devin")
        try box.connector("claude").connect()
        box.write(".claude.json", #"{"lastReleaseNotesSeen":"2.1.358"}"#)
        #expect(box.connector("claude").isOutdated)
        #expect(box.connector("devin").isConnected)
    }

    @Test func anEditedPluginIsReportedNotRemoved() throws {
        let box = HarnessSandbox()
        let omp = box.connector("omp")
        try omp.connect()
        box.write(".omp/agent/extensions/overhead.js", "// mine now\n")
        let result = try omp.disconnect()
        #expect(result.userEdited.count == 1)
        #expect(box.read(".omp/agent/extensions/overhead.js") == "// mine now\n")
    }

    @Test func aPluginMissingFromTheAppIsReported() {
        let box = HarnessSandbox(resources: ["overhead-bridge.sh", "overhead-statusline.sh"])
        let omp = box.connector("omp")
        #expect(!omp.isAvailable)
        #expect(throws: HarnessConnectError.self) { try omp.plan() }
    }

    // MARK: Catalogue

    @Test func theCatalogueListsTheSevenHarnessesWithTheirKindIds() {
        let box = HarnessSandbox()
        let connectors = HarnessCatalog.connectors(box.environment)
        #expect(connectors.map(\.id) == ["claude", "codex", "omp", "opencode", "devin", "antigravity", "copilot"])
        #expect(connectors.filter(\.notTested).map(\.id) == ["opencode", "devin", "antigravity", "copilot"])
        #expect(connectors.filter { $0.hint != nil }.map(\.id) == ["codex"])
    }

    // MARK: JSON

    @Test func theJSONPrinterRoundTripsStringifyOutput() throws {
        let text = "{\n  \"a\": [],\n  \"b\": {},\n  \"c\": \"x\\\"y\\n\\u0001/é\",\n  \"d\": [\n    1e3,\n    -0.5,\n    true,\n    null\n  ]\n}\n"
        let value = try HarnessJSON.parse(Data(text.utf8))
        #expect(HarnessJSON.print(value, indent: "  ") == text)
    }
}

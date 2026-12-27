import Foundation
import Testing
@testable import Overhead

/// Each harness's native event, wrapped in the wire envelope, decodes onto the vocabulary the
/// sessions take.
struct HarnessAdapterTests {
    private let id = "0123456789abcdef0123456789abcdef"

    private func decode(_ agent: String, _ event: String, mode: String = "event", cwd: String? = nil) -> HookMessage? {
        let envelopeCwd = cwd.map { #","cwd":"\#($0)""# } ?? ""
        let line = #"{"v":1,"mode":"\#(mode)","agent":"\#(agent)","id":"\#(id)","pid":42\#(envelopeCwd),"event":\#(event)}"#
        return HookMessage.decode(Data(line.utf8))
    }

    // MARK: Claude and Codex, unchanged

    @Test func claudeEventsDecodeAsBefore() throws {
        let event = #"{"session_id":"s","cwd":"/a/b","hook_event_name":"SubagentStart","agent_id":"x1","agent_type":"Explore"}"#
        let message = try #require(decode("claude", event))
        #expect(message.agent == .claude)
        #expect(message.event == "SubagentStart")
        #expect(message.subagentId == "x1")
        #expect(message.subagentType == "Explore")
        #expect(message.cwd == "/a/b")
    }

    @Test func claudeStillTakesItsPermissionRequestAndRefusesOtherPermissionLines() throws {
        let ask = #"{"session_id":"s","hook_event_name":"PermissionRequest","tool_name":"Bash","tool_input":{"command":"ls","description":"List"}}"#
        let message = try #require(decode("claude", ask, mode: "permission"))
        #expect(message.mode == .permission)
        #expect(message.toolSummary == "ls")
        #expect(message.toolDescription == "List")
        #expect(decode("codex", #"{"session_id":"s","hook_event_name":"PreToolUse","tool_name":"Bash"}"#, mode: "permission") == nil)
    }

    @Test func codexStopKeepsItsLastReply() throws {
        let event = #"{"session_id":"s","cwd":"/a","hook_event_name":"Stop","last_assistant_message":"Done.\nAll green."}"#
        let message = try #require(decode("codex", event))
        #expect(message.event == "Stop")
        #expect(message.lastReply == "Done. All green.")
    }

    @Test func claudeWithoutASessionIsStillRejected() {
        #expect(decode("claude", #"{"hook_event_name":"Stop"}"#) == nil)
    }

    // MARK: Devin

    @Test func devinTakesItsCwdFromTheEnvelope() throws {
        let event = #"{"hook_event_name":"PreToolUse","session_id":"d1","tool_name":"Bash","tool_input":{"command":"make"},"prompt_id":"p"}"#
        let message = try #require(decode("devin", event, cwd: "/work/repo"))
        #expect(message.agent == .devin)
        #expect(message.event == "PreToolUse")
        #expect(message.sessionId == "d1")
        #expect(message.cwd == "/work/repo")
        #expect(message.toolName == "Bash")
        #expect(message.toolSummary == "make")
    }

    @Test func devinAsksThroughPermissionRequest() throws {
        let event = #"{"hook_event_name":"PermissionRequest","session_id":"d1","tool_name":"Bash","tool_input":{"command":"rm -rf build"}}"#
        let message = try #require(decode("devin", event, mode: "permission", cwd: "/w"))
        #expect(message.mode == .permission)
        #expect(message.toolDetail == "rm -rf build")
        #expect(decode("devin", #"{"hook_event_name":"Stop","session_id":"d1"}"#, mode: "permission") == nil)
    }

    @Test func anEventsOwnCwdWinsOverTheEnvelope() throws {
        let message = try #require(decode("claude", #"{"session_id":"s","cwd":"/own","hook_event_name":"Stop"}"#, cwd: "/envelope"))
        #expect(message.cwd == "/own")
    }

    // MARK: Copilot

    @Test func copilotSnakeCaseEventsDecodeWithClaudeToolNames() throws {
        let event = #"{"hook_event_name":"PreToolUse","session_id":"c1","timestamp":"2026-12-09T10:00:00Z","cwd":"/r","tool_name":"bash","tool_input":{"command":"npm test","description":"Run tests"}}"#
        let message = try #require(decode("copilot", event))
        #expect(message.agent == .copilot)
        #expect(message.event == "PreToolUse")
        #expect(message.sessionId == "c1")
        #expect(message.cwd == "/r")
        #expect(message.toolName == "Bash")
        #expect(message.toolSummary == "npm test")
        #expect(message.toolDescription == "Run tests")
    }

    @Test func copilotCamelCaseFieldsAndStringArgsDecode() throws {
        let event = #"{"hook_event_name":"postToolUse","sessionId":"c2","cwd":"/r","toolName":"view","toolArgs":"{\"path\":\"/r/src/App.swift\"}"}"#
        let message = try #require(decode("copilot", event))
        #expect(message.event == "PostToolUse")
        #expect(message.sessionId == "c2")
        #expect(message.toolName == "Read")
        #expect(message.toolSummary == "App.swift")
    }

    @Test func copilotPromptAndStopDecode() throws {
        let prompt = try #require(decode("copilot", #"{"hook_event_name":"UserPromptSubmit","session_id":"c1","cwd":"/r","prompt":"Fix the build"}"#))
        #expect(prompt.event == "UserPromptSubmit")
        #expect(prompt.prompt == "Fix the build")
        let stop = try #require(decode("copilot", #"{"hook_event_name":"agentStop","sessionId":"c1","cwd":"/r","stop_reason":"end_turn"}"#))
        #expect(stop.event == "Stop")
    }

    @Test func copilotNeverReachesTheApprovalQueue() {
        let ask = #"{"hook_event_name":"PermissionRequest","session_id":"c1","cwd":"/r","tool_name":"bash","tool_input":{"command":"ls"}}"#
        #expect(decode("copilot", ask, mode: "permission") == nil)
        #expect(decode("copilot", ask) == nil)
    }

    // MARK: Antigravity

    @Test func antigravityCamelCaseEventsDecode() throws {
        let event = #"{"hookEventName":"PreToolUse","conversationId":"g1","cwd":"/g","modelName":"gemini","lastUserInput":"Refactor","toolCall":{"id":"t9","name":"run_command","args":{"command":"swift build"}}}"#
        let message = try #require(decode("antigravity", event))
        #expect(message.agent == .antigravity)
        #expect(message.event == "PreToolUse")
        #expect(message.sessionId == "g1")
        #expect(message.cwd == "/g")
        #expect(message.toolName == "run_command")
        #expect(message.toolUseId == "t9")
        #expect(message.toolSummary == "swift build")
    }

    @Test func antigravityStopAndSessionStartDecode() throws {
        let stop = try #require(decode("antigravity", #"{"hookEventName":"Stop","conversationId":"g1","cwd":"/g","terminationReason":"done"}"#))
        #expect(stop.event == "Stop")
        #expect(decode("antigravity", #"{"hookEventName":"SessionStart","conversationId":"g1","cwd":"/g"}"#)?.event == "SessionStart")
    }

    @Test func antigravityHasNoPermissionEventYet() {
        let ask = #"{"hookEventName":"PreToolUse","conversationId":"g1","cwd":"/g","toolCall":{"id":"t","name":"run_command","args":{}}}"#
        #expect(decode("antigravity", ask, mode: "permission") == nil)
    }

    @Test func antigravityWithoutAConversationIsRejected() {
        #expect(decode("antigravity", #"{"hookEventName":"Stop","cwd":"/g"}"#) == nil)
    }

    // MARK: omp and OpenCode (Overhead shape)

    @Test func ompToolNamesMapToClaudesSoSummariesWork() throws {
        let bash = try #require(decode("omp", #"{"hook_event_name":"PreToolUse","session_id":"o1","cwd":"/o","tool_name":"bash","tool_input":{"command":"git status"},"tool_use_id":"u1"}"#))
        #expect(bash.agent == .omp)
        #expect(bash.toolName == "Bash")
        #expect(bash.toolSummary == "git status")
        #expect(bash.toolUseId == "u1")
        for (native, mapped) in [("edit", "Edit"), ("ast_edit", "Edit"), ("write", "Write"), ("read", "Read"), ("grep", "grep")] {
            let message = decode("omp", #"{"hook_event_name":"PostToolUse","session_id":"o1","cwd":"/o","tool_name":"\#(native)","tool_input":{"path":"/o/a/Main.swift"}}"#)
            #expect(message?.toolName == mapped, "\(native)")
        }
        let edit = try #require(decode("omp", #"{"hook_event_name":"PostToolUse","session_id":"o1","cwd":"/o","tool_name":"edit","tool_input":{"path":"/o/a/Main.swift"}}"#))
        #expect(edit.toolSummary == "Main.swift")
    }

    @Test func ompGuardAskCarriesItsReason() throws {
        let event = #"{"hook_event_name":"PermissionRequest","session_id":"o1","cwd":"/o","tool_name":"bash","tool_input":{"command":"git push --force"},"reason":"Force push rewrites history"}"#
        let message = try #require(decode("omp", event, mode: "permission"))
        #expect(message.mode == .permission)
        #expect(message.toolName == "Bash")
        #expect(message.toolDetail == "git push --force")
        #expect(message.toolDescription == "Force push rewrites history")
    }

    @Test func opencodeEventsWithoutClaudeExtrasDecode() throws {
        let start = try #require(decode("opencode", #"{"hook_event_name":"SessionStart","session_id":"oc1","cwd":"/p"}"#))
        #expect(start.agent == .opencode)
        #expect(start.event == "SessionStart")
        #expect(start.cwd == "/p")
        let stop = try #require(decode("opencode", #"{"hook_event_name":"Stop","session_id":"oc1","cwd":"/p","last_assistant_message":"Done","model":"x"}"#))
        #expect(stop.lastReply == "Done")
    }

    @Test func opencodeAsksThroughItsPermissionRequest() throws {
        let event = #"{"hook_event_name":"PermissionRequest","session_id":"oc1","cwd":"/p","tool_name":"bash","tool_input":{"command":"rm x"}}"#
        #expect(try #require(decode("opencode", event, mode: "permission")).mode == .permission)
    }

    @Test func pluginHarnessesTakePermissionOnlyFromThePermissionLine() {
        // A PermissionRequest sent as progress would reach the approval queue without a waiting reply.
        let ask = #"{"hook_event_name":"PermissionRequest","session_id":"o1","cwd":"/o","tool_name":"bash"}"#
        #expect(decode("omp", ask) == nil)
        #expect(decode("opencode", ask) == nil)
        #expect(decode("omp", #"{"hook_event_name":"PreToolUse","session_id":"o1","cwd":"/o","tool_name":"bash"}"#, mode: "permission") == nil)
    }

    @Test func unknownEventsOfTheNewHarnessesAreDropped() {
        #expect(decode("omp", #"{"hook_event_name":"turn_start","session_id":"o1","cwd":"/o"}"#) == nil)
        #expect(decode("opencode", #"{"hook_event_name":"session.idle","session_id":"o1","cwd":"/o"}"#) == nil)
        #expect(decode("copilot", #"{"hook_event_name":"errorOccurred","session_id":"c","cwd":"/c"}"#) == nil)
        #expect(decode("antigravity", #"{"hookEventName":"Mystery","conversationId":"g","cwd":"/g"}"#) == nil)
    }

    @Test func theEnvelopeIsCheckedBeforeAnyAdapter() {
        let event = #"{"hook_event_name":"SessionStart","session_id":"oc1","cwd":"/p"}"#
        #expect(HookMessage.decode(Data(#"{"v":1,"mode":"event","agent":"opencode","id":"short","pid":42,"event":\#(event)}"#.utf8)) == nil)
        #expect(HookMessage.decode(Data(#"{"v":1,"mode":"event","agent":"opencode","id":"\#(id)","pid":42,"event":"text"}"#.utf8)) == nil)
    }

    /// Nobody waits for an answer on an event line, so it must not raise Allow / Deny.
    @Test(arguments: ["claude", "codex", "devin"])
    func aPermissionRequestSentAsAnEventIsRefused(_ agent: String) {
        #expect(decode(agent, #"{"session_id":"s","hook_event_name":"PermissionRequest","tool_name":"Bash"}"#) == nil)
    }

    @Test func anArrayCommandKeepsItsArgumentBoundaries() {
        let input: [String: Any] = ["command": ["bash", "-lc", "rm -rf 'my dir'", "", "a=b"]]
        let shown = #"bash -lc 'rm -rf '\''my dir'\''' '' a=b"#
        #expect(HookMessage.summary(tool: "shell", input: input) == shown)
        #expect(HookMessage.detail(tool: "shell", input: input) == shown)
    }
}

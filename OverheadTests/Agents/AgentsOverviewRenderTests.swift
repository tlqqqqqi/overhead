import AppKit
import Foundation
import SwiftUI
import Testing
@testable import Overhead

/// Renders the overview of 30 sessions and a detail with nested subagents. PNGs are written only
/// when `OVERHEAD_RENDER_DIR` is set (`TEST_RUNNER_OVERHEAD_RENDER_DIR=<dir>` on xcodebuild).
@MainActor
struct AgentsOverviewRenderTests {
    nonisolated static let folder = ProcessInfo.processInfo.environment["OVERHEAD_RENDER_DIR"]

    private static func repo(_ project: String, worktrees: [String]) -> String {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("overhead-overview-render/\(project)")
        let fm = FileManager.default
        try? fm.createDirectory(at: root.appendingPathComponent(".git"), withIntermediateDirectories: true)
        try? "ref: refs/heads/main\n".write(to: root.appendingPathComponent(".git/HEAD"), atomically: true, encoding: .utf8)
        for name in worktrees {
            let gitdir = root.appendingPathComponent(".git/worktrees/\(name)")
            let folder = root.appendingPathComponent(".worktrees/\(name)")
            try? fm.createDirectory(at: gitdir, withIntermediateDirectories: true)
            try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
            try? "ref: refs/heads/\(name)\n".write(to: gitdir.appendingPathComponent("HEAD"), atomically: true, encoding: .utf8)
            try? "gitdir: \(gitdir.path)\n".write(to: folder.appendingPathComponent(".git"), atomically: true, encoding: .utf8)
        }
        return root.path
    }

    private func make() -> (AgentsModule, AgentFakeServer) {
        let server = AgentFakeServer()
        let module = AgentsModule(server: server, isAlive: { _ in true }, usage: AgentFakeUsageSource())
        module.attach(ModuleContext(now: { 1000 }, changed: {}, peek: { _ in }, showSection: { _ in }, holdOpen: { _, _ in }))
        return (module, server)
    }

    /// 30 sessions in three projects, a third in worktrees, every state, some with subagents.
    private func fill(_ server: AgentFakeServer, approvals: Bool = false) {
        let branches = ["FEAT-11-settings", "FEAT-18-shelf-rework", "FEAT-20-agents-all-sessions-with-a-very-long-branch-name", "FEAT-21-timer"]
            + (1...8).map { "wt-\($0)" }
        let overhead = Self.repo("Overhead", worktrees: branches)
        let edge = Self.repo("Atlas", worktrees: ["tasks-ui", "calendar-sync"])
        let other = Self.repo("sandbox-tool", worktrees: ["feature-quiz"])
        let places = branches.map { overhead + "/.worktrees/\($0)" } + [overhead, edge, edge + "/.worktrees/tasks-ui", edge + "/.worktrees/calendar-sync", other, other + "/.worktrees/feature-quiz"]
        let steps = ["xcodebuild -scheme Overhead test", "rg -n Timezone", "Edit  ConversionBoard.swift", "git diff --stat", "swift format"]
        for index in 0..<30 {
            let session = "s\(index)"
            let cwd = places[index % places.count]
            let agent: AgentKind = index % 4 == 1 ? .codex : .claude
            server.send(agentHook("UserPromptSubmit", agent: agent, session: session, cwd: cwd, prompt: "Task number \(index): make the thing work"))
            if index % 5 == 0 {
                server.send(agentHook("SubagentStart", agent: agent, session: session, cwd: cwd, subagentId: "\(session)-x", subagentType: "Explore"))
            }
            server.send(agentHook("PreToolUse", agent: agent, session: session, cwd: cwd, tool: "Bash", summary: steps[index % steps.count], toolUseId: "\(session)-u"))
            switch index % 4 {
            case 2: server.send(agentHook("Stop", agent: agent, session: session, cwd: cwd, lastReply: "Done."))
            case 3 where approvals && index % 8 == 3: server.send(agentHook("PermissionRequest", mode: .permission, agent: agent, id: "r\(index)", session: session, cwd: cwd, tool: "Bash", summary: "npm test"))
            default: break
            }
        }
    }

    @discardableResult
    private func render(_ module: AgentsModule, _ name: String, eager: Bool = true) throws -> CGImage {
        let view = AgentsSectionView(module: module)
            .environment(\.agentsOverviewEager, eager)
            .padding(.horizontal, 28)
            .padding(.vertical, 16)
            .frame(width: module.sectionSize.width, height: module.sectionSize.height)
            .background(.black)
            .environment(\.colorScheme, .dark)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        let image = try #require(renderer.cgImage)
        if let folder = Self.folder {
            let url = URL(fileURLWithPath: folder).appendingPathComponent("\(name).png")
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = try #require(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
            try data.write(to: url)
        }
        return image
    }

    @Test func renderTheGridOfThirtySessions() throws {
        let (module, server) = make()
        fill(server)
        #expect(module.offersOverview)
        try render(module, "overview-0-switcher")
        module.toggleOverview()
        let image = try render(module, "overview-1-grid-30")
        #expect(CGFloat(image.height) <= ShellLook.openMaxSize.height * 2)
        // The approvals on top, the grid below them.
        server.send(agentHook("PermissionRequest", mode: .permission, id: "late", session: "s0", tool: "Bash", summary: "xcodebuild test"))
        try render(module, "overview-2-grid-approval")
    }

    @Test func renderADetailWithNestedSubagents() throws {
        let (module, server) = make()
        fill(server)
        let cwd = Self.repo("Overhead", worktrees: [])
        var spawn = agentHook("PreToolUse", session: "lead", cwd: cwd, tool: "Agent", summary: "FEAT-18: Convert picker, Zip, Unzip", toolUseId: "a1")
        spawn.toolSubagentType = "general-purpose"
        server.send(agentHook("UserPromptSubmit", session: "lead", cwd: cwd, prompt: "Plan FEAT-18 and FEAT-19"))
        server.send(spawn)
        var second = spawn
        second.toolSummary = "FEAT-19: subtitles transcript"
        second.toolUseId = "a2"
        server.send(second)
        var explore = spawn
        explore.toolSummary = "Find the conversion board"
        explore.toolSubagentType = "Explore"
        explore.toolUseId = "a3"
        server.send(explore)
        server.send(agentHook("SubagentStart", session: "lead", cwd: cwd, subagentId: "g1", subagentType: "general-purpose"))
        server.send(agentHook("SubagentStart", session: "lead", cwd: cwd, subagentId: "g2", subagentType: "general-purpose"))
        server.send(agentHook("SubagentStart", session: "lead", cwd: cwd, subagentId: "g3", subagentType: "Explore"))
        server.send(agentHook("PreToolUse", session: "lead", cwd: cwd, tool: "Bash", summary: "xcodebuild -scheme Overhead test -only-testing:OverheadTests/Shelf", toolUseId: "b1", subagentId: "g1"))
        server.send(agentHook("SubagentStop", session: "lead", cwd: cwd, subagentId: "g3", subagentType: "Explore"))
        module.toggleOverview()
        module.openDetail(AgentSessions.SessionID(agent: .claude, sessionId: "lead"))
        #expect(module.overviewDetail?.subagents.count == 3)
        try render(module, "overview-3-detail-subagents")
        server.send(agentHook("PermissionRequest", mode: .permission, id: "late", session: "s0", tool: "Bash", summary: "xcodebuild test"))
        try render(module, "overview-4-detail-subagents-approval")
        server.send(agentHook("Stop", session: "lead", cwd: cwd, lastReply: "Both branches are ready for review; the Explore pass found the board in ConversionBoard.swift."))
        try render(module, "overview-5-detail-subagents-done")
    }
}

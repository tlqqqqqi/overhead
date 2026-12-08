import AppKit
import Foundation
import SwiftUI
import Testing
@testable import Overhead

/// Renders the Progress page for one, two and three sessions into a temporary folder
/// (`overhead-agents-renders`), so the layout can be looked at without the notch.
@MainActor
struct AgentsRenderTests {
    static let folder = FileManager.default.temporaryDirectory.appendingPathComponent("overhead-agents-renders")

    private func make() -> (AgentsModule, AgentFakeServer) {
        let server = AgentFakeServer()
        let module = AgentsModule(server: server, isAlive: { _ in true }, usage: AgentFakeUsageSource())
        module.attach(ModuleContext(now: { 100 }, changed: {}, peek: { _ in }, showSection: { _ in }, holdOpen: { _, _ in }))
        return (module, server)
    }

    /// A fake repository on branch `feature-branch`, for the titles.
    static let repo: String = {
        let repo = FileManager.default.temporaryDirectory.appendingPathComponent("overhead-render-repo/Overhead")
        try? FileManager.default.createDirectory(at: repo.appendingPathComponent(".git"), withIntermediateDirectories: true)
        try? "ref: refs/heads/feature-branch\n".write(to: repo.appendingPathComponent(".git/HEAD"), atomically: true, encoding: .utf8)
        return repo.path
    }()

    private func work(_ server: AgentFakeServer, session: String, agent: AgentKind = .claude, prompt: String, steps: [String]) {
        server.send(agentHook("UserPromptSubmit", agent: agent, session: session, cwd: Self.repo, prompt: prompt))
        for (index, step) in steps.enumerated() {
            server.send(agentHook("PreToolUse", agent: agent, session: session, cwd: Self.repo, tool: "Bash", summary: step, toolUseId: "\(session)-\(index)"))
            server.send(agentHook("PostToolUse", agent: agent, session: session, cwd: Self.repo, tool: "Bash", summary: step, toolUseId: "\(session)-\(index)"))
        }
    }

    @discardableResult
    private func render(_ module: AgentsModule, _ name: String) throws -> URL {
        let view = AgentsSectionView(module: module)
            .padding(.horizontal, 28)
            .padding(.vertical, 16)
            .frame(width: module.sectionSize.width, height: module.sectionSize.height)
            .background(.black)
            .environment(\.colorScheme, .dark)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        let image = try #require(renderer.cgImage)
        try FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
        let url = Self.folder.appendingPathComponent("\(name).png")
        let data = try #require(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
        try data.write(to: url)
        return url
    }

    @Test func renderTheProgressPage() throws {
        let (module, server) = make()
        work(server, session: "a", prompt: "Add the session switcher to the Progress page", steps: [
            "rg -n 'ProgressRing' Overhead", "sed -n 1,60p AgentsViews.swift", "xcodebuild -scheme Overhead build",
        ])
        try render(module, "progress-1-working")

        work(server, session: "b", agent: .codex, prompt: "Stay within the repository and fix the failing editor test", steps: ["cat -n Editor.tsx"])
        try render(module, "progress-2-single")
        module.isSplit = true
        try render(module, "progress-2-split")

        module.isSplit = false
        work(server, session: "c", prompt: "some ci has failed", steps: ["gh run list --limit 8"])
        server.send(agentHook("Stop", session: "c", cwd: Self.repo, lastReply: "The CI failure was a flaky snapshot test. I re-ran it and pinned the font so it renders the same on every runner; all checks are green now."))
        module.select(AgentSessions.SessionID(agent: .claude, sessionId: "c"))
        try render(module, "progress-3-done")

        server.send(agentHook(
            "PermissionRequest", mode: .permission, id: "r1", session: "a", cwd: Self.repo,
            tool: "Bash", summary: "xcodebuild -scheme Overhead test"
        ))
        try render(module, "progress-3-approval")

        module.isSplit = true
        work(server, session: "d", agent: .codex, prompt: "Rename the shelf module", steps: ["rg -n Shelf", "git mv Shelf.swift FileShelf.swift"])
        work(server, session: "e", prompt: "Write the timer tests", steps: ["sed -n 1,40p TimerModule.swift", "xcodebuild test", "git diff --stat", "swift format"])
        #expect(module.shownSessions.count == 5)
        try render(module, "progress-5-split")
        #expect(FileManager.default.fileExists(atPath: Self.folder.appendingPathComponent("progress-3-approval.png").path))
    }

    /// Two split sessions with full step lists were cut at the
    /// bottom (the page scrolled instead of the cards dropping older steps).
    @Test func renderTwoFullSplitSessions() throws {
        let (module, server) = make()
        let steps = (1...8).map { "cd /Users/me/Projects/Overhead && xcodebuild -scheme Overhead test \($0)" }
        work(server, session: "a", prompt: "Fix the shelf playlists", steps: steps)
        work(server, session: "b", prompt: "also subtitles are duplicated as a strange file now", steps: steps)
        module.isSplit = true
        try render(module, "progress-2-split-full")
        server.send(agentHook(
            "PermissionRequest", mode: .permission, id: "r1", session: "a", cwd: Self.repo,
            tool: "Bash", summary: "xcodebuild -scheme Overhead test"
        ))
        try render(module, "progress-2-split-full-approval")
    }

    @Test func renderAnExpandedFourLineCommand() throws {
        let (module, server) = make()
        work(server, session: "a", prompt: "Run the tests", steps: ["rg -n Agents", "xcodebuild build"])
        let command = "cd Overhead\nxcodebuild -scheme Overhead build\nxcodebuild -scheme Overhead test\ngit status --short"
        server.send(agentHook(
            "PermissionRequest", mode: .permission, id: "r1", session: "a", cwd: Self.repo,
            tool: "Bash", summary: "cd Overhead", detail: command
        ))
        module.toggleExpanded("r1")
        let approval = try #require(module.sessions.approvals.first)
        let height = AgentsModule.expandedCommandHeight(approval, width: module.sectionSize.width)
        #expect(height >= 4 * AgentsModule.commandLineHeight)
        #expect(height < AgentsModule.commandMaxHeight)
        let url = try render(module, "progress-expanded-4-lines")
        #expect(FileManager.default.fileExists(atPath: url.path))
    }
}


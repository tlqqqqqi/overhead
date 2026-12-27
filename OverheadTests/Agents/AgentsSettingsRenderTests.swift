import AppKit
import SwiftUI
import Testing
@testable import Overhead

/// Settings > Agents as drawn, on a temporary home: one row per harness with its status, the
/// Not tested line and the Codex hint; the preview sheet of a plan. PNGs go to
/// `OVERHEAD_RENDER_DIR` when set.
@MainActor
struct AgentsSettingsRenderTests {
    private func module() -> AgentsModule {
        AgentsModule(server: AgentFakeServer(), isAlive: { _ in true }, usage: AgentFakeUsageSource())
    }

    /// Claude connected, Codex and Copilot found, the rest absent.
    private func sandbox() throws -> HarnessSandbox {
        let box = HarnessSandbox()
        box.mkdir(".claude")
        box.mkdir(".codex")
        box.mkdir(".copilot")
        try box.connector("claude").connect()
        return box
    }

    private func render(_ view: some View, size: CGSize, name: String) throws -> NSBitmapImageRep {
        let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height).environment(\.colorScheme, .dark))
        host.appearance = NSAppearance(named: .darkAqua)
        host.frame = CGRect(origin: .zero, size: size)
        // Lists draw their rows only inside a window; an offscreen one is never ordered in.
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        host.displayIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        host.layoutSubtreeIfNeeded()
        let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        if let folder = ProcessInfo.processInfo.environment["OVERHEAD_RENDER_DIR"] {
            let dir = URL(fileURLWithPath: folder, isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try #require(rep.representation(using: .png, properties: [:])).write(to: dir.appendingPathComponent(name))
        }
        return rep
    }

    /// Pixels clearly brighter than the dark page: text and controls.
    private func brightPixels(_ rep: NSBitmapImageRep) -> Int {
        var count = 0
        for y in stride(from: 0, to: rep.pixelsHigh, by: 2) {
            for x in stride(from: 0, to: rep.pixelsWide, by: 2) {
                guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                if 0.2126 * c.redComponent + 0.7152 * c.greenComponent + 0.0722 * c.blueComponent > 0.5 { count += 1 }
            }
        }
        return count
    }

    @Test func theRowsCarryStatusNotTestedAndTheCodexHint() throws {
        let box = try sandbox()
        let store = HarnessConnectorStore(environment: box.environment)
        let rows = Dictionary(uniqueKeysWithValues: store.rows.map { ($0.id, $0) })
        #expect(store.rows.map(\.id) == ["claude", "codex", "omp", "opencode", "devin", "antigravity", "copilot"])
        #expect(rows["claude"]?.status == "Connected")
        #expect(rows["claude"]?.actionTitle == "Disconnect")
        #expect(rows["codex"]?.status == "Found")
        #expect(rows["codex"]?.hint == "In the Codex app, trust the hook in Settings > Hooks")
        #expect(rows["omp"]?.status == "Not found")
        #expect(rows["omp"]?.canAct == false)
        #expect(store.rows.filter(\.notTested).map(\.id) == ["opencode", "devin", "antigravity", "copilot"])
        #expect(rows["copilot"]?.canAct == true)
    }

    @Test func connectShowsThePreviewFirstAndConfirmConnects() throws {
        let box = try sandbox()
        let store = HarnessConnectorStore(environment: box.environment)
        store.requestConnect("codex")
        let plan = try #require(store.preview)
        #expect(plan.visibleChanges.map(\.path.lastPathComponent) == ["hooks.json"])
        #expect(!box.exists(".codex/hooks.json"))
        store.confirmPreview()
        #expect(store.preview == nil)
        #expect(store.rows.first { $0.id == "codex" }?.isConnected == true)
        #expect(box.exists(".codex/hooks.json"))
    }

    @Test func anOldPluginOffersItsUpdateAndSaysToRestartTheAgent() throws {
        let box = try sandbox()
        try box.connector("omp").connect()
        try Data("// newer\n".utf8).write(to: box.resources.appendingPathComponent("overhead-omp.js"))
        let store = HarnessConnectorStore(environment: box.environment)
        func omp() -> HarnessRow? { store.rows.first { $0.id == "omp" } }
        #expect(omp()?.status == "Update available")
        #expect(omp()?.actionTitle == "Update\u{2026}")
        #expect(omp()?.canAct == true)
        let page = SettingsPageForm(title: "Agents") { AgentsSettingsView(module: module(), harnesses: store) }
        _ = try render(page, size: CGSize(width: 620, height: 900), name: "agents-settings-update.png")
        store.requestConnect("omp")
        store.confirmPreview()
        #expect(omp()?.status == "Connected")
        #expect(omp()?.message == "Updated. Restart omp to load it.")
    }

    @Test func aRefusalShowsUnderTheRow() throws {
        let box = try sandbox()
        box.write(".copilot/hooks/overhead.json", "{ broken")
        let store = HarnessConnectorStore(environment: box.environment)
        store.requestConnect("copilot")
        #expect(store.preview == nil)
        #expect(store.rows.first { $0.id == "copilot" }?.message?.contains("plain JSON") == true)
    }

    @Test func theAgentsPageAndThePreviewRender() throws {
        let box = try sandbox()
        let store = HarnessConnectorStore(environment: box.environment)
        store.requestConnect("codex")
        let page = SettingsPageForm(title: "Agents") { AgentsSettingsView(module: module(), harnesses: store) }
        let rep = try render(page, size: CGSize(width: 620, height: 900), name: "agents-settings.png")
        #expect(brightPixels(rep) > 1_000)

        let plan = try #require(store.preview)
        let sheet = try render(HarnessPreviewSheet(plan: plan, confirm: {}, cancel: {}),
                               size: CGSize(width: 620, height: 520), name: "agents-settings-preview.png")
        #expect(brightPixels(sheet) > 500)
    }
}

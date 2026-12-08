import AppKit
import SwiftUI
import Testing
import UniformTypeIdentifiers
@testable import Overhead

/// Writes a rendered view as a PNG into `OVERHEAD_RENDER_DIR` when it is set
/// (`TEST_RUNNER_OVERHEAD_RENDER_DIR=<dir>` on xcodebuild).
@MainActor
enum VPNRenderOutput {
    nonisolated static let folder = ProcessInfo.processInfo.environment["OVERHEAD_RENDER_DIR"]

    static func sRGB(_ image: CGImage) -> CGImage? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return context.makeImage()
    }

    static func render(_ view: some View, width: CGFloat, height: CGFloat, name: String) throws {
        let framed = view
            .frame(width: width, height: height)
            .padding(16)
            .background(Color.black)
            .environment(\.colorScheme, .dark)
            .environment(\.staticListRender, true)
        let renderer = ImageRenderer(content: framed)
        renderer.scale = 2
        // An app icon switches the renderer's output to HDR (BT.2100 PQ, 16 bit), which reads
        // dim in a PNG viewer: redraw it into 8-bit sRGB.
        let rendered = try #require(renderer.cgImage)
        let image = try #require(sRGB(rendered))
        #expect(image.width == Int(width + 32) * 2)
        #expect(image.height == Int(height + 32) * 2)
        guard let folder else { return }
        let dir = URL(fileURLWithPath: folder, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(name)
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
    }
}

/// Modules in each state the views draw, on a fake source.
@MainActor
enum VPNRenderStates {
    static let since = VPNModuleRig.wallNow.timeIntervalSince1970 - (2 * 3_600 + 14 * 60)

    static func on(_ visibility: ModuleVisibility) async -> VPNModuleRig {
        let rig = VPNModuleRig()
        rig.module.visibilityChanged(visibility)
        await rig.set(VPNFixture.incy.id, VPNFixture.connected(since: since), traffic: (1_200_000_000, 376_000_000))
        await rig.poll()
        await rig.set(VPNFixture.incy.id, VPNFixture.connected(since: since), traffic: (1_202_400_000, 376_180_000))
        await rig.poll()
        return rig
    }

    static func off(_ visibility: ModuleVisibility) async -> VPNModuleRig {
        let rig = VPNModuleRig()
        rig.module.visibilityChanged(visibility)
        await rig.poll()
        return rig
    }

    static func connecting(_ visibility: ModuleVisibility) async -> VPNModuleRig {
        let rig = await off(visibility)
        rig.module.turnOn()
        await rig.module.settle()
        return rig
    }

    static func dropped(_ visibility: ModuleVisibility) async -> VPNModuleRig {
        let rig = VPNModuleRig()
        await rig.set(VPNFixture.incy.id, VPNFixture.connected(since: since))
        await rig.poll(times: 2)
        await rig.set(VPNFixture.incy.id, VPNFixture.off)
        await rig.poll(times: 11)
        // Shown after the drop (a widget, or the tab already open when it dropped).
        if visibility != .full { rig.module.visibilityChanged(visibility) }
        return rig
    }

    static func noServices(_ visibility: ModuleVisibility) async -> VPNModuleRig {
        let rig = VPNModuleRig()
        await rig.source.update { $0.list = .services([]) }
        rig.module.visibilityChanged(visibility)
        await rig.poll()
        return rig
    }

    static func loading(_ visibility: ModuleVisibility) -> VPNModuleRig {
        let rig = VPNModuleRig()
        rig.module.visibilityChanged(visibility)
        return rig
    }

    static func stale(_ visibility: ModuleVisibility) async -> VPNModuleRig {
        let rig = await on(visibility)
        await rig.set(VPNFixture.incy.id, .failed)
        await rig.poll(after: 12)
        return rig
    }

    static func error(_ visibility: ModuleVisibility) async -> VPNModuleRig {
        let rig = await off(visibility)
        await rig.source.update { $0.startAccepted = false }
        rig.module.turnOn()
        await rig.module.settle()
        return rig
    }

    static func unavailable(_ visibility: ModuleVisibility) async -> VPNModuleRig {
        let rig = VPNModuleRig()
        await rig.source.update { $0.list = .failed }
        rig.module.visibilityChanged(visibility)
        await rig.poll()
        return rig
    }
}

/// Many apps for the list renders: long names (a browser, a Claude Code session, an Apple
/// agent), Apple's own apps (their icons draw; protected as System), a command-line tool and
/// a VPN tunnel extension; documentation addresses only.
enum VPNRenderConnections {
    static let claudeCwd = "/Users/x/Projects/sample-proj"
    static let apps: [(name: String, path: String, sockets: Int, rate: UInt64)] = [
        ("Brave Browser", "/Applications/Brave Browser.app/Contents/MacOS/Brave Browser", 14, 1_800_000),
        ("2.1.337", "/Users/x/.local/share/claude/versions/2.1.337", 3, 320_000),
        ("Safari", "/Applications/Safari.app/Contents/MacOS/Safari", 6, 42_000),
        ("AMPLibraryAgent", "/System/Library/PrivateFrameworks/AMPLibrary.framework/Versions/A/Support/AMPLibraryAgent", 2, 9_000),
        ("PacketTunnelProvider", "/Applications/Tunnel.app/Contents/PlugIns/PacketTunnelProvider.appex/Contents/MacOS/PacketTunnelProvider", 8, 600_000),
        ("Mail", "/System/Applications/Mail.app/Contents/MacOS/Mail", 2, 3_100),
        ("curl", "/usr/bin/curl", 1, 900),
        ("Maps", "/System/Applications/Maps.app/Contents/MacOS/Maps", 2, 0),
        ("News", "/System/Applications/News.app/Contents/MacOS/News", 2, 0),
        ("FaceTime", "/System/Applications/FaceTime.app/Contents/MacOS/FaceTime", 1, 0),
        ("Weather", "/System/Applications/Weather.app/Contents/MacOS/Weather", 1, 0),
        ("Notes", "/System/Applications/Notes.app/Contents/MacOS/Notes", 1, 0),
        ("Podcasts", "/System/Applications/Podcasts.app/Contents/MacOS/Podcasts", 1, 0),
    ]

    static func pid(_ index: Int) -> Int32 { Int32(20_000 + index) }

    /// The sample at `step` (2 s apart): every app's sockets grown by its rate.
    static func sample(step: UInt64) -> ConnectionsReadResult {
        var processes: [NettopProcess] = []
        var identities: [Int32: ProcessIdentity] = [:]
        for (index, app) in apps.enumerated() {
            let sockets = (0..<app.sockets).map { socket in
                let bytes = 10_000 + step * 2 * app.rate / UInt64(app.sockets)
                return NettopSocket(endpoint: "tcp4 192.0.2.10:\(40_000 + index * 100 + socket)<->203.0.113.\(index + 1):443",
                                    state: "Established", bytesIn: bytes, bytesOut: bytes / 12)
            }
            processes.append(NettopProcess(name: String(app.name.prefix(15)), pid: pid(index), sockets: sockets))
            identities[pid(index)] = ProcessIdentity(uid: NettopFixture.me, path: app.path,
                                                     cwd: app.path.contains("/claude/") ? claudeCwd : nil,
                                                     start: NettopFixture.started(pid(index)))
        }
        return .sample(processes, identities)
    }
}

extension VPNRenderStates {
    /// INCY on for two minutes with a download that swells and settles, and the list sampled
    /// twice.
    static func onWithTraffic(cutter: Bool = true) async -> VPNModuleRig {
        let rig = VPNModuleRig(cutterAvailable: cutter)
        rig.module.visibilityChanged(.full)
        var down: UInt64 = 1_200_000_000
        var up: UInt64 = 376_000_000
        var outside: UInt64 = 0
        for second in 0..<121 {
            let t = Double(second)
            let wave = 0.5 + 0.5 * sin(t / 9) * cos(t / 23)
            let burst = second > 70 && second < 95 ? 2.2 : 1
            down += UInt64(900_000 * wave * burst + 60_000)
            up += UInt64(120_000 * (0.6 + 0.4 * sin(t / 6)) + 20_000)
            await rig.set(VPNFixture.incy.id, VPNFixture.connected(since: since), traffic: (down, up))
            // The Mac moves more than the tunnel: traffic outside it and the tunnel's overhead.
            outside += UInt64(250_000 * (0.5 + 0.5 * cos(t / 7)))
            rig.traffic.set(en0: (down + down / 20 + outside, up + up / 20 + outside / 8), utun4: (down, up))
            await rig.poll()
        }
        await rig.connections.update { $0.result = VPNRenderConnections.sample(step: 0) }
        await rig.sampleConnections(after: 0)
        await rig.connections.update { $0.result = VPNRenderConnections.sample(step: 1) }
        await rig.sampleConnections(after: 2)
        if case .sample(_, let identities) = VPNRenderConnections.sample(step: 1) { rig.processes.identities = identities }
        return rig
    }
}

/// The VPN tab at its content size: 900 x 320 less the shell's insets (868 x 268).
@MainActor
struct VPNTabRenderTests {
    static let content = VPNLayout.content()

    private func render(_ rig: VPNModuleRig, _ name: String, hoveredRow: String? = nil) throws {
        try VPNRenderOutput.render(VPNTab(module: rig.module, revealDelay: .zero, staticMenu: true, hoveredRowID: hoveredRow),
                                   width: Self.content.width, height: Self.content.height, name: "tab-\(name)")
    }

    private func withConnections(_ rig: VPNModuleRig) async -> VPNModuleRig {
        await rig.connections.update { $0.result = VPNRenderConnections.sample(step: 0) }
        await rig.sampleConnections(after: 0)
        await rig.connections.update { $0.result = VPNRenderConnections.sample(step: 1) }
        await rig.sampleConnections(after: 2)
        return rig
    }

    @Test func everyTabStateRendersAtItsSize() async throws {
        let on = await VPNRenderStates.onWithTraffic()
        #expect(on.module.history.samples.count >= 100)
        #expect((on.module.connections.rows?.count ?? 0) == VPNRenderConnections.apps.count)
        try render(on, "01-on-connections.png")
        try render(await withConnections(await VPNRenderStates.off(.full)), "02-off.png")
        try render(await VPNRenderStates.connecting(.full), "03-connecting.png")
        // The tab open when the VPN drops: the list keeps sampling.
        let dropped = VPNModuleRig()
        dropped.module.visibilityChanged(.full)
        await dropped.set(VPNFixture.incy.id, VPNFixture.connected(since: VPNRenderStates.since))
        await dropped.poll(times: 2)
        await dropped.set(VPNFixture.incy.id, VPNFixture.off)
        await dropped.poll(times: 11)
        #expect(VPNPresentation(dropped.module).phase == .dropped)
        try render(await withConnections(dropped), "04-dropped.png")
        try render(await VPNRenderStates.noServices(.full), "05-no-services.png")
        try render(VPNRenderStates.loading(.full), "06-loading.png")
        try render(await VPNRenderStates.stale(.full), "07-stale.png")
        try render(await VPNRenderStates.error(.full), "08-error.png")
        try render(await VPNRenderStates.unavailable(.full), "09-unavailable.png")
    }

    @Test func connectionStatesRender() async throws {
        // Loading: the VPN is on, the list not sampled yet.
        let loading = await VPNRenderStates.on(.full)
        #expect(loading.module.connections.rows == nil)
        try render(loading, "10-connections-loading.png")

        let empty = await VPNRenderStates.on(.full)
        await empty.connections.update { $0.result = .sample([], [:]) }
        await empty.sampleConnections()
        #expect(empty.module.connections.rows == [])
        try render(empty, "11-connections-empty.png")

        let unavailable = await VPNRenderStates.onWithTraffic(cutter: false)
        #expect(!unavailable.module.dropAvailable)
        try render(unavailable, "12-drop-unavailable.png", hoveredRow: "/Applications/Brave Browser.app")

        let confirm = await VPNRenderStates.onWithTraffic()
        confirm.module.askDropAll()
        #expect(confirm.module.dropAllConfirm)
        try render(confirm, "13-drop-all-confirm.png")

        let hover = await VPNRenderStates.onWithTraffic()
        try render(hover, "14-row-hover-drop.png", hoveredRow: "/Applications/Brave Browser.app")
        let claude = try #require(hover.module.connections.rows?.first { $0.pids == [VPNRenderConnections.pid(1)] })
        #expect(claude.name == "Claude Code \u{00B7} sample-proj")
        #expect(hover.module.canDrop(claude))
        try render(hover, "14b-claude-hover-drop.png", hoveredRow: claude.id)

        let failed = await VPNRenderStates.onWithTraffic()
        failed.cutter.failing = [VPNRenderConnections.pid(2)]
        let safari = try #require(failed.module.connections.rows?.first { $0.name == "Safari" })
        failed.module.drop(safari)
        #expect(failed.module.dropFailure(for: safari) == "Could not drop Safari")
        try render(failed, "15-drop-failed.png")

        try render(hover, "16-tunnel-hover.png", hoveredRow: "/Applications/Tunnel.app/Contents/PlugIns/PacketTunnelProvider.appex")
        let agent = try #require(hover.module.connections.rows?.first { $0.name == "AMPLibraryAgent" })
        #expect(agent.protection == .system)
        #expect(!hover.module.canDrop(agent))
        try render(hover, "17-system-hover.png", hoveredRow: agent.id)
    }

    @Test func thePowerToggleInEveryState() throws {
        let looks: [VPNPowerToggle.Look] = [.on, .off, .busy, .dropped]
        let sheet = VStack(alignment: .leading, spacing: 18) {
            ForEach([CGFloat(30), 26], id: \.self) { diameter in
                HStack(spacing: 22) {
                    ForEach(looks, id: \.self) { look in
                        VPNPowerToggle(look: look, diameter: diameter, enabled: look != .busy, label: "") {}
                    }
                    VPNPowerToggle(look: .on, diameter: diameter, enabled: true, label: "", forcedHover: true) {}
                    VPNPowerToggle(look: .off, diameter: diameter, enabled: true, label: "", forcedHover: true) {}
                    VPNPowerToggle(look: .on, diameter: diameter, enabled: true, label: "", forcedPress: true) {}
                }
            }
        }
        try VPNRenderOutput.render(sheet, width: 320, height: 90, name: "toggle-states.png")
    }
}

/// The Home widget at its real size: 200 wide, Home's body less the camera strip, gap and
/// bottom padding (114 pt).
@MainActor
struct VPNWidgetRenderTests {
    static let height = HomeLayout.bodyHeight - 32 - 8 - 16

    private func render(_ rig: VPNModuleRig, _ name: String) throws {
        try VPNRenderOutput.render(VPNWidget(module: rig.module, revealDelay: .zero), width: VPNModule.widgetWidth,
                                   height: Self.height, name: "widget-\(name)")
    }

    @Test func everyWidgetStateRendersAtItsSize() async throws {
        try render(await VPNRenderStates.on(.glance), "1-on.png")
        try render(await VPNRenderStates.off(.glance), "2-off.png")
        try render(await VPNRenderStates.connecting(.glance), "3-connecting.png")
        try render(await VPNRenderStates.dropped(.glance), "4-dropped.png")
        try render(await VPNRenderStates.noServices(.glance), "5-no-services.png")
        try render(VPNRenderStates.loading(.glance), "6-loading.png")
        try render(await VPNRenderStates.error(.glance), "7-error.png")
        try render(await VPNRenderStates.stale(.glance), "8-stale.png")
    }
}

/// What each state says, independent of drawing.
@MainActor
struct VPNPresentationTests {
    @Test func onNamesTheClientUptimeSpeedAndSession() async {
        let p = VPNPresentation((await VPNRenderStates.on(.full)).module)
        #expect(p.phase == .on)
        #expect(p.title == "incy")
        #expect(p.subtitle == "Up 2 h 14 min")
        #expect(p.down == 2_400_000 && p.up == 180_000)
        #expect(p.session == "1.2 GB down, 376 MB up")
        #expect(p.button == "Turn Off")
        #expect(p.tint == Palette.vpn)
    }

    @Test func offOffersOnForTheTarget() async {
        let p = VPNPresentation((await VPNRenderStates.off(.full)).module)
        #expect(p.phase == .off)
        #expect(p.title == "VPN off")
        #expect(p.subtitle == "incy")
        #expect(p.button == "Turn On")
        #expect(p.down == nil)
    }

    @Test func connectingShowsThePendingLabelDisabled() async {
        let p = VPNPresentation((await VPNRenderStates.connecting(.full)).module)
        #expect(p.phase == .connecting)
        #expect(p.button == "Connecting…")
        #expect(!p.buttonEnabled)
    }

    @Test func droppedIsRedWithReconnect() async {
        let p = VPNPresentation((await VPNRenderStates.dropped(.glance)).module)
        #expect(p.phase == .dropped)
        #expect(p.tint == Palette.critical)
        #expect(p.button == "Reconnect")
        #expect(p.subtitle == "incy")
    }

    @Test func emptyLoadingStaleAndUnavailableStates() async {
        #expect(VPNPresentation((await VPNRenderStates.noServices(.full)).module).phase == .noServices)
        #expect(VPNPresentation(VPNRenderStates.loading(.full).module).phase == .loading)
        let stale = await VPNRenderStates.stale(.full)
        #expect(stale.module.state.stale)
        #expect(stale.module.lastGoodPoll == 102)
        #expect(stale.module.staleAge == 12)
        #expect(VPNPresentation(stale.module).staleLine == "updated 12 s ago")
        #expect(VPNPresentation((await VPNRenderStates.unavailable(.full)).module).phase == .unavailable)
        #expect(VPNPresentation((await VPNRenderStates.error(.full)).module).error == "macOS refused to start incy")
    }
}

struct VPNFormatTests {
    @Test func bytesAndRatesUseShortDecimalUnits() {
        #expect(VPNFormat.bytes(UInt64(0)) == "0 B")
        #expect(VPNFormat.bytes(UInt64(1_200_000_000)) == "1.2 GB")
        #expect(VPNFormat.bytes(UInt64(376_000_000)) == "376 MB")
        #expect(VPNFormat.rate(2_400_000) == "2.4 MB/s")
        #expect(VPNFormat.rate(nil) == "\u{2013}")
    }

    @Test func uptimeReadsInMinutesHoursAndDays() {
        #expect(VPNFormat.uptime(30) == "Up <1 min")
        #expect(VPNFormat.uptime(5 * 60) == "Up 5 min")
        #expect(VPNFormat.uptime(2 * 3_600 + 14 * 60) == "Up 2 h 14 min")
        #expect(VPNFormat.uptime(3 * 3_600) == "Up 3 h")
        #expect(VPNFormat.uptime(26 * 3_600) == "Up 1 d 2 h")
        #expect(VPNFormat.uptime(-5) == "Up <1 min")
    }
}

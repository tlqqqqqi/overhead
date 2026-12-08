import AppKit
import SwiftUI
import Testing
@testable import Overhead

/// The Settings window's pages as drawn, written as PNGs into `OVERHEAD_RENDER_DIR` when set
/// (`TEST_RUNNER_OVERHEAD_RENDER_DIR=<dir>`).
@MainActor
struct SettingsRenderTests {
    private struct Bitmap {
        let rep: NSBitmapImageRep

        /// The share of pixels in the top band that are clearly violet or orange (the glow).
        func glowShare(top: CGFloat) -> Double {
            let rows = Int(top * CGFloat(rep.pixelsHigh) / rep.size.height)
            var glow = 0, total = 0
            for y in stride(from: 0, to: rows, by: 2) {
                for x in stride(from: 0, to: rep.pixelsWide, by: 2) {
                    guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                    total += 1
                    let r = c.redComponent, g = c.greenComponent, b = c.blueComponent
                    let violet = b > 0.35 && r > 0.2 && g < 0.6 * b
                    let orange = r > 0.55 && g > 0.25 && b < 0.4 * r
                    if violet || orange { glow += 1 }
                }
            }
            return total == 0 ? 0 : Double(glow) / Double(total)
        }

        /// Pixels clearly brighter than the 0.11 gray page that lie outside the shape (given in
        /// the view's unscaled coordinates, drawn scaled by `scale`), with a 1.5 pt margin for
        /// antialiasing.
        func brightPixels(outside shape: Path, scale: CGFloat) -> Int {
            let perPoint = CGFloat(rep.pixelsWide) / rep.size.width
            let margin: CGFloat = 1.5 / scale
            var count = 0
            for y in 0..<rep.pixelsHigh {
                for x in 0..<rep.pixelsWide {
                    guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                    let luminance = 0.2126 * c.redComponent + 0.7152 * c.greenComponent + 0.0722 * c.blueComponent
                    guard luminance > 0.25 else { continue }
                    let point = CGPoint(x: (CGFloat(x) + 0.5) / perPoint / scale, y: (CGFloat(y) + 0.5) / perPoint / scale)
                    let near = [CGPoint.zero, CGPoint(x: margin, y: 0), CGPoint(x: -margin, y: 0),
                                CGPoint(x: 0, y: margin), CGPoint(x: 0, y: -margin)]
                    if !near.contains(where: { shape.contains(CGPoint(x: point.x + $0.x, y: point.y + $0.y)) }) {
                        count += 1
                    }
                }
            }
            return count
        }

        /// The brightest pixel's luminance.
        var peak: Double {
            var best = 0.0
            for y in stride(from: 0, to: rep.pixelsHigh, by: 1) {
                for x in stride(from: 0, to: rep.pixelsWide, by: 1) {
                    guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                    best = max(best, 0.2126 * c.redComponent + 0.7152 * c.greenComponent + 0.0722 * c.blueComponent)
                }
            }
            return best
        }
    }

    private func render(_ view: some View, size: CGSize, name: String) throws -> Bitmap {
        let framed = view
            .frame(width: size.width, height: size.height)
            .environment(\.colorScheme, .dark)
        let host = NSHostingView(rootView: framed)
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
        return Bitmap(rep: rep)
    }

    private func model(page: SettingsPage) -> SettingsModel {
        let settings = SettingsStore(backend: InMemorySettingsBackend())
        settings.homeCatalogue = [
            HomeWidgetInfo(id: "music", owner: "music", title: "Music", defaultIncluded: true, width: 275),
            HomeWidgetInfo(id: "system", owner: "system", title: "CPU and Memory", defaultIncluded: true, width: 160),
            HomeWidgetInfo(id: "timer", owner: "timer", title: "Timer", defaultIncluded: true, width: 700),
        ]
        settings.setTab(.vpn, hidden: true)
        let catalogue = FakeSettingsCatalogue.standard()
        catalogue.notInUse = ["focus"]
        let model = SettingsModel(store: settings, catalogue: catalogue,
                                  launchAtLogin: LaunchAtLogin(service: FakeLoginItemService(status: .requiresApproval)),
                                  permissions: PermissionsModel(probes: [.calendars: FakePermissionProbe(.granted)]))
        model.page = page
        return model
    }

    private static let window = CGSize(width: 820, height: 600)

    @Test func generalCarriesTheGlowHeaderAndOtherPagesDoNot() throws {
        let general = try render(SettingsView(model: model(page: .general)), size: Self.window, name: "settings-1-general.png")
        let tabs = try render(SettingsView(model: model(page: .homeTabs)), size: Self.window, name: "settings-2-home-tabs.png")
        #expect(general.glowShare(top: 120) > 0.05)
        #expect(tabs.glowShare(top: 120) < general.glowShare(top: 120) / 4)
    }

    @Test func noticesModuleAndPermissionsPagesRender() throws {
        _ = try render(SettingsView(model: model(page: .notices)), size: Self.window, name: "settings-3-notices.png")
        // Tall, so the notice rows and their demos show; and at the window's minimum width.
        _ = try render(SettingsView(model: model(page: .notices)), size: CGSize(width: 820, height: 2_600),
                       name: "settings-3-notices-tall.png")
        _ = try render(SettingsView(model: model(page: .notices)), size: CGSize(width: 700, height: 2_600),
                       name: "settings-3-notices-narrow.png")
        _ = try render(SettingsView(model: model(page: .module("timer"))), size: Self.window, name: "settings-4-module.png")
        _ = try render(SettingsView(model: model(page: .module("focus"))), size: Self.window, name: "settings-5-module-not-in-use.png")
        _ = try render(SettingsView(model: model(page: .permissions)), size: Self.window, name: "settings-6-permissions.png")
    }

    @Test func thePermissionsPageDrawsEveryState() async throws {
        let now = Date()
        let states: [PermissionID: PermissionState] = [
            .calendars: .granted,
            .reminders: .notDetermined,
            .fullDiskAccess: .lastSeen(allowed: true, at: now.addingTimeInterval(-3 * 3_600)),
            .accessibility: .denied,
            .pasteFromOtherApps: .limited("Asks each time"),
            .automationSpotify: .failed("The system gave no answer"),
            .automationQuickTime: .lastSeen(allowed: false, at: now.addingTimeInterval(-120)),
            .browserCookies: .unknown,
            .loginItems: .waitingForApproval,
        ]
        let permissions = PermissionsModel(probes: states.mapValues { FakePermissionProbe($0) as any PermissionProbe })
        await permissions.refresh()
        #expect(permissions.rows.allSatisfy { $0.state != nil })
        let image = try render(PermissionsPage(model: permissions, refreshesOnAppear: false).background(SettingsLook.page),
                               size: CGSize(width: 600, height: 1_100), name: "settings-7-permissions-states.png")
        #expect(image.peak > 0.8)
    }

    @Test func theSidebarListsPagesAndModulesOnBlack() throws {
        let image = try render(SettingsSidebar(model: model(page: .notices)), size: CGSize(width: 232, height: 600),
                               name: "settings-0-sidebar.png")
        #expect(image.peak > 0.8)
    }

    @Test func aNoticeDemoIsDimmedWhenItsSwitchIsOff() throws {
        let peek = NoticeDemo.peek(PeekItem(key: "demo", text: "Timer finished", symbol: "timer", tint: .orange))
        let on = try render(NoticeDemoView(demo: peek, isOn: true, animates: false).background(Color(white: 0.11)),
                            size: CGSize(width: NoticeDemoView.size.width, height: NoticeDemoView.size.height),
                            name: "settings-demo-on.png")
        let off = try render(NoticeDemoView(demo: peek, isOn: false, animates: false).background(Color(white: 0.11)),
                             size: CGSize(width: NoticeDemoView.size.width, height: NoticeDemoView.size.height),
                             name: "settings-demo-off.png")
        #expect(on.peak > 0.5)
        #expect(off.peak < on.peak * 0.6)
    }

    @Test func everyKindOfDemoDraws() throws {
        let demos: [(String, NoticeDemo)] = [
            ("shoulder", .shoulder(ShoulderContent(lead: .ring(progress: 0.6), trail: .value("24:59"), tint: .orange))),
            ("level", .level(LevelItem(kind: .volume, value: 0.62))),
            ("peek", NoticeDemo.demo(for: Notice.catchAll(for: "vpn"), moduleID: "vpn")),
        ]
        for (name, demo) in demos {
            let image = try render(NoticeDemoView(demo: demo, isOn: true, animates: false).background(Color(white: 0.11)),
                                   size: NoticeDemoView.size, name: "settings-demo-\(name).png")
            #expect(image.peak > 0.4, "\(name)")
        }
    }

    /// Every demo kind, still in each phase of its loop (and in the phase the loop never shows:
    /// content over a closed shape), keeps its content inside the black shape.
    @Test func aDemosContentStaysInsideItsShapeInEveryPhase() throws {
        let demos: [(String, NoticeDemo)] = [
            ("shoulder", NoticeDemo.demo(for: Notice(id: "music.nowPlaying", title: "Now playing", defaultOn: true, kind: .live), moduleID: "music")),
            ("shoulder-timer", .shoulder(ShoulderContent(lead: .ring(progress: 0.6), trail: .value("24:59"), tint: .orange))),
            ("shoulder-one-sided", NoticeDemo.demo(for: Notice(id: "system.alert", title: "Alert", defaultOn: true, kind: .live), moduleID: "system")),
            ("peek", NoticeDemo.demo(for: Notice(id: "music.trackChanged", title: "Track", defaultOn: true, kind: .peek), moduleID: "music")),
            ("peek-long", NoticeDemo.demo(for: Notice(id: "system.alert.peek", title: "Alert", defaultOn: true, kind: .peek), moduleID: "system")),
            ("level", .level(LevelItem(kind: .volume, value: 0.62))),
        ]
        let phases: [(String, NoticeDemoView.Phase)] = [
            ("shown", .shown),
            ("grown", NoticeDemoView.Phase(shapeOpen: true, contentShown: false)),
            ("hidden", .hidden),
            ("forced", NoticeDemoView.Phase(shapeOpen: false, contentShown: true)),
        ]
        for (name, demo) in demos {
            for (phaseName, phase) in phases {
                let image = try render(NoticeDemoView(demo: demo, isOn: true, animates: false, still: phase)
                    .background(Color(white: 0.11)),
                                       size: NoticeDemoView.size, name: "settings-demo-\(name)-\(phaseName).png")
                let shape = NoticeDemoView.shape(for: demo, open: phase.shapeOpen)
                let stray = image.brightPixels(outside: shape, scale: NoticeDemoView.scale)
                #expect(stray == 0, "\(name) \(phaseName): \(stray) bright pixels outside the shape")
                if phase == .shown { #expect(image.peak > 0.4, "\(name) draws its content") }
            }
        }
    }
}

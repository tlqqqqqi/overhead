import AppKit
import SwiftUI
import Testing
@testable import Overhead

@MainActor
private final class StillTicker: TimerTicking {
    func start(_ action: @escaping @MainActor () -> Void) {}
    func stop() {}
}

@MainActor
private final class SilentAlarm: TimerSoundPlaying {
    func startAlarm() {}
    func stopAlarm() {}
}

@MainActor
private final class NoFocus: FocusWatching {
    func read() -> (assertions: Data, configurations: Data)? { nil }
    func start(_ onChange: @escaping @MainActor () -> Void) {}
    func stop() {}
}

/// Every module's own Settings page: its values read and write through the
/// store, and each page draws. Renders go to `OVERHEAD_RENDER_DIR` when set.
@MainActor
struct ModulePagesTests {
    private static var kept: [AnyObject] = []

    private func attached<M: NotchModule>(_ module: M, _ shell: SettingsRecorder = SettingsRecorder()) -> M {
        module.attach(shell.context)
        Self.kept += [module, shell]
        return module
    }

    private func timer(_ shell: SettingsRecorder) -> TimerModule {
        attached(TimerModule(defaults: scratchDefaults(), wallClock: Date.init, ticker: StillTicker(), sound: SilentAlarm()), shell)
    }

    private func agents(_ shell: SettingsRecorder) -> AgentsModule {
        attached(AgentsModule(server: AgentFakeServer(), isAlive: { _ in true }, usage: AgentFakeUsageSource()), shell)
    }

    @Test func theTimerSoundReadsAndWritesThroughTheStore() {
        let shell = SettingsRecorder()
        let module = timer(shell)
        module.soundOn = false
        #expect(shell.settings.bool(TimerModule.soundKey) == false)
        shell.settings.set(TimerModule.soundKey, .bool(true))
        #expect(module.soundOn)
    }

    @Test func theCodexLocationReadsAndWritesThroughTheStore() {
        let shell = SettingsRecorder()
        let module = agents(shell)
        #expect(module.codexPath == nil)
        module.codexPath = "/opt/tools/codex"
        #expect(shell.settings.string(AgentsModule.codexPathKey) == "/opt/tools/codex")
        module.codexPath = nil
        #expect(shell.settings.value(AgentsModule.codexPathKey) == nil, "Automatic removes the value")
    }

    private func render(_ content: AnyView, name: String) throws -> Double {
        let size = CGSize(width: 560, height: 200)
        let view = Form { content }
            .formStyle(.grouped)
            .frame(width: size.width, height: size.height)
            .environment(\.colorScheme, .dark)
        let host = NSHostingView(rootView: view)
        host.appearance = NSAppearance(named: .darkAqua)
        host.frame = CGRect(origin: .zero, size: size)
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
        var peak = 0.0
        for y in stride(from: 0, to: rep.pixelsHigh, by: 2) {
            for x in stride(from: 0, to: rep.pixelsWide, by: 2) {
                guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                peak = max(peak, 0.2126 * c.redComponent + 0.7152 * c.greenComponent + 0.0722 * c.blueComponent)
            }
        }
        return peak
    }

    @Test func everyModulePageDraws() async throws {
        let shell = SettingsRecorder()
        let calendar = await ReminderFixture.rig(await CalendarFixture.source(), at: CalendarFixture.now).module
        let pages: [(String, AnyView?)] = [
            ("bluetooth", attached(BluetoothModule(watcher: FakeConnectWatcher(), reader: FakeBatteryReader(),
                                                   scheduler: SchedulerSpy())).settingsContent),
            ("level", attached(LevelModule(volume: CoreAudioVolumeSource(hardware: FakeAudioHardware()),
                                           brightness: FakeBrightnessSource(), keys: FakeKeyWatcher(),
                                           access: FakeKeyAccess(), notifications: NotificationCenter(),
                                           scheduler: SchedulerSpy(), defaults: scratchDefaults())).settingsContent),
            ("connection", VPNModuleRig().module.settingsContent),
            ("music", attached(MusicModule(source: FakeNowPlayingSource(), outputs: FakeAudioOutputs())).settingsContent),
            ("system", attached(SystemModule(readers: FakeReaders.make(log: ReadLog()), runsSampler: false)).settingsContent),
            ("calendar", calendar.settingsContent),
            ("timer", timer(shell).settingsContent),
            ("agents", agents(shell).settingsContent),
            ("focus", attached(FocusModule(watcher: NoFocus())).settingsContent),
            ("shelf", attached(ShelfModule(
                store: ShelfStore(root: FileManager.default.temporaryDirectory
                    .appendingPathComponent("ModulePages-\(UUID().uuidString)/Shelf", isDirectory: true)),
                drags: FakeDragWatcher(), sharing: FakeSharing(), previewer: FakePreviewer(),
                makeDownloader: FakeDownloaders().make, makeProber: FakeProbers().make, links: FakeLinks()
            )).settingsContent),
        ]
        for (name, page) in pages {
            let content = try #require(page, "\(name) has a page")
            let peak = try render(content, name: "module-page-\(name).png")
            #expect(peak > 0.6, "\(name) draws its rows")
        }
    }
}

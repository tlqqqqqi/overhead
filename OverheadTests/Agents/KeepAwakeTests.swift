import AppKit
import SwiftUI
import Testing
@testable import Overhead

@MainActor
private final class AwakeBench {
    var now: TimeInterval = 1000
    var agents = 0
    var battery = 80
    var clearWorks = true
    var holds = true
    var watchdogStarts = true
    var isSwitchSet = false
    var isLidClosed = false
    var hasExternalDisplay = false
    var isPowered = false
    var said: [String] = []
    let settings = SettingsStore(backend: InMemorySettingsBackend())

    func make() -> KeepAwake {
        KeepAwake(
            services: KeepAwake.Services(
                now: { [self] in now }, work: { [self] in (agents, []) }, battery: { [self] in (battery, isPowered) },
                thermal: { .nominal }, announce: { [self] in said.append($0) }, turnScreenOff: {}),
            holder: SleepHolder(services: SleepHolder.Services(
                holdIdleSleep: { [self] in holds }, renewIdleSleep: { [self] in holds }, releaseIdleSleep: {},
                setLidSwitch: { [self] in
                    guard $0 || clearWorks else { return false }
                    isSwitchSet = $0
                    return true
                },
                startWatchdog: { [self] in watchdogStarts }, beat: { false },
                endWatchdog: { _ in }, isLidClosed: { [self] in isLidClosed }, hasExternalDisplay: { [self] in hasExternalDisplay }, isBuiltInScreenOn: { true },
                turnScreenOff: {}, timeAsleep: { 0 }, lastSleepReason: { nil }, timeWithoutInput: { 0 },
                isDisplayHeld: { false }, now: { 0 }, owesClear: false)),
            settings: settings)
    }
}

@MainActor
struct KeepAwakeTests {
    private let bench = AwakeBench()

    @Test func itIsOffUntilSwitchedOn() {
        bench.agents = 2
        let awake = bench.make()
        awake.refresh()
        #expect(awake.choice == .off)
        #expect(!bench.isSwitchSet)
    }

    @Test func whileAgentsWorkFollowsThem() {
        let awake = bench.make()
        awake.choose(.auto)
        #expect(!bench.isSwitchSet)
        bench.agents = 2
        awake.refresh()
        #expect(bench.isSwitchSet)
        #expect(awake.status == "Awake: 2 agents working")
        bench.agents = 0
        bench.now += 5
        awake.refresh()
        bench.now += 90
        awake.refresh()
        #expect(!bench.isSwitchSet)
        #expect(awake.choice == .auto)
    }

    @Test func aChosenTimeEndsAndSwitchesItselfOff() {
        let awake = bench.make()
        awake.choose(.oneHour)
        bench.now += 3599
        awake.refresh()
        #expect(bench.isSwitchSet)
        bench.now += 1
        awake.refresh()
        #expect(!bench.isSwitchSet)
        #expect(awake.choice == .off)
    }

    @Test func untilTurnedOffStillEndsAfterTwelveHoursAndSaysSo() {
        let awake = bench.make()
        awake.choose(.untilOff)
        bench.now += KeepAwakePolicy.longestHold
        awake.refresh(); awake.refresh()
        #expect(!bench.isSwitchSet)
        #expect(awake.choice == .off)
        #expect(bench.said.count == 1)
    }

    @Test func offReleasesAtOnce() {
        let awake = bench.make()
        awake.choose(.untilOff)
        awake.choose(.off)
        #expect(!bench.isSwitchSet)
        #expect(awake.lid == .off)
    }

    @Test func aLowBatteryPausesItAndWarns() {
        let awake = bench.make()
        awake.choose(.untilOff)
        #expect(!awake.isWarning)
        bench.battery = 5
        awake.refresh()
        #expect(!bench.isSwitchSet)
        #expect(awake.isWarning)
    }

    @Test func onlyWhileAgentsWorkSurvivesARelaunch() {
        bench.make().choose(.auto)
        #expect(bench.make().choice == .auto)
        bench.make().choose(.untilOff)
        #expect(bench.make().choice == .off)
    }

    /// An update restarts Overhead: a time chosen by hand goes on, but only right after it.
    @Test func aTimeChosenByHandOutlivesAnUpdate() {
        let awake = bench.make()
        awake.choose(.oneHour)
        awake.keepForUpdate()
        awake.stop()
        bench.now += 20
        let updated = bench.make()
        #expect(updated.choice == .oneHour)
        updated.refresh()
        #expect(bench.isSwitchSet)
        bench.now += 3580
        updated.refresh()
        #expect(updated.choice == .off)
        #expect(bench.make().choice == .off)
    }

    @Test(arguments: [601.0, -500])
    func aChoiceKeptTooLongAgoOrBeforeARestartOfTheMacIsForgotten(later: TimeInterval) {
        let awake = bench.make()
        awake.choose(.untilOff)
        awake.keepForUpdate()
        bench.now += later
        #expect(bench.make().choice == .off)
    }

    @Test func turnedOffAfterAnUpdateThatDidNotHappenItStaysOff() {
        let awake = bench.make()
        awake.choose(.untilOff)
        awake.keepForUpdate()
        awake.choose(.off)
        #expect(bench.make().choice == .off)
    }

    /// The restart would let a closed Mac go to sleep in the middle of the agents' work.
    @Test func anUpdateWaitsWhileAClosedLidIsHeld() {
        let awake = bench.make()
        awake.choose(.untilOff)
        #expect(Updater.busy(modules: [], keepAwake: awake) == nil)
        bench.isLidClosed = true
        #expect(Updater.busy(modules: [], keepAwake: awake) == "Updates when you open the lid")
        // Closed on the desk, macOS itself keeps a Mac with a display and power awake.
        bench.hasExternalDisplay = true
        #expect(Updater.busy(modules: [], keepAwake: awake) != nil)
        bench.isPowered = true
        #expect(Updater.busy(modules: [], keepAwake: awake) == nil)
        bench.hasExternalDisplay = false
        awake.choose(.off)
        #expect(Updater.busy(modules: [], keepAwake: awake) == nil)
    }

    @Test func quittingReleases() {
        let awake = bench.make()
        awake.choose(.untilOff)
        awake.stop()
        #expect(!bench.isSwitchSet)
    }

    @Test func quittingTriesARefusedClearOnceMore() {
        let awake = bench.make()
        awake.choose(.untilOff)
        bench.clearWorks = false
        awake.choose(.off)
        #expect(bench.isSwitchSet)
        bench.clearWorks = true
        awake.stop()
        #expect(!bench.isSwitchSet)
    }

    /// The pause after 12 hours lasts until the work ends, or until the user chooses anew.
    @Test func choosingAutoAgainEndsTheLongPause() {
        let awake = bench.make()
        bench.agents = 1
        awake.choose(.auto)
        bench.now += KeepAwakePolicy.longestHold
        awake.refresh()
        #expect(awake.verdict == .tooLong)
        #expect(!bench.isSwitchSet)
        awake.choose(.auto)
        #expect(awake.verdict == .working(agents: 1))
        #expect(bench.isSwitchSet)
    }

    @Test func aHoldThatOnlyWorksWithTheLidOpenWarnsAndSaysSo() {
        bench.watchdogStarts = false
        let awake = bench.make()
        awake.choose(.untilOff)
        #expect(awake.lid == .openOnly)
        #expect(awake.isWarning)
        #expect(awake.status == "Awake until you turn it off, but only with the lid open")
    }

    @Test func aHoldMacOSRefusesWarnsAndSaysSo() {
        bench.holds = false
        let awake = bench.make()
        awake.choose(.untilOff)
        #expect(awake.lid == .failed)
        #expect(awake.isWarning)
        #expect(awake.status == "macOS does not let Overhead keep the Mac awake")
    }

    @Test func turningTheScreenOffPromisesNothingWhileNothingIsHeld() {
        let awake = bench.make()
        let unheld = KeepAwakeMenu.Hint.screenOff.text(holds: awake.verdict.holds)
        awake.choose(.auto)
        #expect(!awake.verdict.holds)
        #expect(!unheld.contains("everything keeps running"))
        awake.choose(.untilOff)
        #expect(KeepAwakeMenu.Hint.screenOff.text(holds: awake.verdict.holds).contains("everything keeps running"))
    }
}

@MainActor
struct LidMarkerTests {
    private let backend = InMemorySettingsBackend()

    /// What the next launch does to the switch.
    private func recovered(boot: String) -> [Bool] {
        var changes: [Bool] = []
        #expect(LidMarker(backend: backend, boot: boot).recover { changes.append($0); return true })
        return changes
    }

    @Test func aSwitchLeftBehindIsClearedOnce() {
        _ = LidMarker(backend: backend, boot: "A").set(true) { _ in true }
        #expect(recovered(boot: "A") == [false])
        #expect(recovered(boot: "A") == [])
    }

    @Test func aReleasedSwitchIsLeftAlone() {
        let marker = LidMarker(backend: backend, boot: "A")
        _ = marker.set(true) { _ in true }
        _ = marker.set(false) { _ in true }
        #expect(recovered(boot: "A") == [])
    }

    @Test func aRefusedClearIsRemembered() {
        let marker = LidMarker(backend: backend, boot: "A")
        _ = marker.set(true) { _ in true }
        _ = marker.set(false) { _ in false }
        #expect(!marker.recover { _ in false })
        #expect(recovered(boot: "A") == [false])
    }

    @Test func aRestartOfTheMacClearedItAlready() {
        _ = LidMarker(backend: backend, boot: "A").set(true) { _ in true }
        #expect(recovered(boot: "B") == [])
        #expect(recovered(boot: "A") == [])
    }

    @Test func thisMacNamesItsStart() {
        #expect(LidMarker.currentBoot?.isEmpty == false)
    }
}

/// Home's corner as drawn, written as PNGs into `OVERHEAD_RENDER_DIR` when set.
@MainActor
struct KeepAwakeRenderTests {
    private static var keep: [AnyObject] = []

    private func draw(width: CGFloat, choice: KeepAwake.Choice, menu: NotchRootView.OpenMenu? = nil, updater: Updater? = nil, section: SectionID = .home, name: String) throws -> Data {
        let screen = ScreenSnapshot(
            frame: CGRect(x: 0, y: 0, width: 1470, height: 956), safeAreaTop: 32,
            auxiliaryTopLeft: CGRect(x: 0, y: 924, width: 645.5, height: 32),
            auxiliaryTopRight: CGRect(x: 824.5, y: 924, width: 645.5, height: 32))
        let monitor = EditMonitorSpy(), scheduler = SchedulerSpy()
        var now: TimeInterval = 0
        let controller = PanelController(
            panelHeight: 500, screens: { [screen] }, clock: { now }, mouseLocation: { CGPoint(x: 735, y: 940) },
            scheduler: scheduler, makePanel: { PanelSpy() }, editMonitor: monitor)
        Self.keep += [monitor, scheduler, controller]
        controller.screensChanged()
        controller.setSections([ModuleSection(id: section, title: "Home", symbol: "square.grid.2x2",
                                              size: CGSize(width: width, height: HomeLayout.bodyHeight)) { AnyView(EmptyView()) }])
        let awake = AwakeBench().make()
        awake.choose(choice)
        controller.keepAwake = awake
        controller.updater = updater
        controller.pointerMoved(to: CGPoint(x: 735, y: 16))
        now = 0.12
        scheduler.fire(until: now)

        let size = CGSize(width: 1470, height: 260)
        let host = NSHostingView(rootView: NotchRootView(controller: controller, openMenu: menu).background(.gray)
            .frame(width: size.width, height: size.height).environment(\.colorScheme, .dark))
        host.frame = CGRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        let png = try #require(rep.representation(using: .png, properties: [:]))
        if let folder = ProcessInfo.processInfo.environment["OVERHEAD_RENDER_DIR"] {
            let dir = URL(fileURLWithPath: folder, isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try png.write(to: dir.appendingPathComponent(name))
        }
        return png
    }

    @Test func theBoltShowsItsStateOnHomeOnly() async throws {
        let off = try draw(width: 1040, choice: .off, name: "awake-off.png")
        let on = try draw(width: 1040, choice: .untilOff, name: "awake-on.png")
        #expect(off != on)
        let shelfOff = try draw(width: 1040, choice: .off, section: .shelf, name: "awake-other-off.png")
        let shelfOn = try draw(width: 1040, choice: .untilOff, section: .shelf, name: "awake-other-on.png")
        #expect(shelfOff == shelfOn)
    }

    @Test(arguments: [360.0, 1040.0])
    func theMenuAndTheUpdateButtonHaveRoom(width: Double) async throws {
        let bench = Bench()
        let updater = bench.updater()
        let without = try draw(width: width, choice: .untilOff, updater: updater, name: "awake-\(Int(width))-no-update.png")
        await updater.check()
        let with = try draw(width: width, choice: .untilOff, updater: updater, name: "awake-\(Int(width))-update.png")
        #expect(without != with)
        let menu = try draw(width: width, choice: .oneHour, menu: .keepAwake, updater: updater, name: "awake-\(Int(width))-menu.png")
        #expect(menu != with)
        // The menu stays within the body, 735 being the notch's middle.
        let left = 735 - width / 2
        for outside in [CGRect(x: 0, y: 0, width: left, height: 260),
                        CGRect(x: 735 + width / 2, y: 0, width: left, height: 260),
                        CGRect(x: 0, y: 32 + HomeLayout.bodyHeight, width: 1470, height: 260 - 32 - HomeLayout.bodyHeight)] {
            #expect(try part(menu, outside) == part(with, outside))
        }
    }

    /// The times open beside the menu, which stays exactly where it was.
    @Test func manualOpensTheTimesBesideAStillMenu() throws {
        let closed = try draw(width: 1040, choice: .threeHours, menu: .keepAwake, name: "awake-menu.png")
        let open = try draw(width: 1040, choice: .threeHours, menu: .keepAwakeTimes, name: "awake-times.png")
        // The body ends at 1255; the bolt's right edge, and so the menu's, is 42 before that.
        let menu = CGRect(x: 1213 - KeepAwakeMenu.width, y: 32, width: KeepAwakeMenu.width, height: 135)
        #expect(try part(closed, menu) == part(open, menu))
        let beside = menu.offsetBy(dx: -(KeepAwakeMenu.width + 6), dy: 0)
        #expect(try part(closed, beside) != part(open, beside))
    }

    /// Each (i) explains its row beside the menu, within the body.
    @Test(arguments: [KeepAwakeMenu.Hint.auto, .screenOff])
    func anExplanationFitsBesideTheMenu(_ hint: KeepAwakeMenu.Hint) throws {
        let awake = AwakeBench().make()
        awake.choose(.untilOff)
        func image(_ hint: KeepAwakeMenu.Hint?) throws -> CGImage {
            let menu = KeepAwakeMenu(keepAwake: awake, hasRoomForTwo: true, showsTimes: .constant(false), close: {}, hint: hint)
                .padding(.leading, KeepAwakeMenu.width + 6).padding(10)
                .frame(height: HomeLayout.bodyHeight - 32, alignment: .top)
                .background(.black).environment(\.colorScheme, .dark)
            let renderer = ImageRenderer(content: menu)
            renderer.scale = 2
            return try #require(renderer.cgImage)
        }
        let png = { (image: CGImage) in try #require(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])) }
        let shown = try image(hint)
        #expect(try png(shown) != png(image(nil)))
        // Nothing reaches the edges, so nothing is cut off.
        let pixels = NSBitmapImageRep(cgImage: shown)
        func isBlack(_ x: Int, _ y: Int) -> Bool { (pixels.colorAt(x: x, y: y)?.brightnessComponent ?? 1) < 0.01 }
        #expect((0..<pixels.pixelsWide).allSatisfy { isBlack($0, pixels.pixelsHigh - 1) && isBlack($0, 0) })
        #expect((0..<pixels.pixelsHigh).allSatisfy { isBlack(0, $0) && isBlack(pixels.pixelsWide - 1, $0) })
        if let folder = ProcessInfo.processInfo.environment["OVERHEAD_RENDER_DIR"] {
            try png(shown).write(to: URL(fileURLWithPath: folder).appendingPathComponent("awake-hint-\(hint).png"))
        }
    }

    @Test func thePanelShowsTooltipsThoughOverheadIsNeverActive() {
        #expect(NotchPanel(rootView: EmptyView()).allowsToolTipsWhenApplicationIsInactive)
    }

    private func part(_ png: Data, _ rect: CGRect) throws -> Data {
        let image = try #require(NSBitmapImageRep(data: png)?.cgImage)
        let scale = CGFloat(image.width) / 1470
        let cut = try #require(image.cropping(to: rect.applying(CGAffineTransform(scaleX: scale, y: scale))))
        return try #require(NSBitmapImageRep(cgImage: cut).representation(using: .png, properties: [:]))
    }
}

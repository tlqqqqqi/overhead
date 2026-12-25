import CoreGraphics
import Foundation
import SwiftUI
import Testing
@testable import Overhead

/// Which Space counts as playing a full-screen video, and for how long.
@MainActor
struct FullScreenVideoWatcherTests {
    @MainActor private final class Rig {
        var space: DisplaySpace? = DisplaySpace(id: 1, isFullScreen: false)
        var holders: [DisplayAwakeHolder] = []
        var owners: Set<pid_t> = []
        var reported: [Bool] = []
        let scheduler = SchedulerSpy()
        var now: TimeInterval = 0
        lazy var watcher = FullScreenVideoWatcher(
            space: { [unowned self] in self.space },
            holders: { [unowned self] in self.holders },
            windowOwners: { [unowned self] in self.owners },
            clock: { [unowned self] in self.now },
            scheduler: scheduler
        ) { [unowned self] in self.reported.append($0) }

        func advance(to t: TimeInterval) {
            now = t
            scheduler.fire(until: t)
        }
    }

    private let player = DisplayAwakeHolder(pids: [50], processName: "IINA")

    @Test func aVideoInItsOwnFullScreenSpaceIsReportedAtOnce() {
        let rig = Rig()
        rig.watcher.check()
        rig.space = DisplaySpace(id: 2, isFullScreen: true)
        rig.owners = [50]
        rig.holders = [player]
        rig.watcher.check()
        #expect(rig.reported == [true])
    }

    @Test func aWindowedVideoIsNot() {
        let rig = Rig()
        rig.owners = [50]
        rig.holders = [player]
        rig.watcher.check()
        #expect(rig.reported.isEmpty)
        #expect(rig.scheduler.live.isEmpty)
    }

    @Test func aFullScreenAppWithAVideoPlayingInAnotherAppIsNot() {
        let rig = Rig()
        rig.space = DisplaySpace(id: 2, isFullScreen: true)
        rig.owners = [70]
        rig.holders = [player]
        rig.watcher.check()
        #expect(rig.reported.isEmpty)
    }

    /// A helper process plays for the app: the app's own pid is among the holder's.
    @Test func aHelperProcessCountsForItsApp() {
        let rig = Rig()
        rig.space = DisplaySpace(id: 2, isFullScreen: true)
        rig.owners = [70]
        rig.holders = [DisplayAwakeHolder(pids: [51, 70], processName: "com.apple.WebKit.GPU")]
        rig.watcher.check()
        #expect(rig.reported == [true])
    }

    @Test func caffeinateInAFullScreenTerminalIsNotAVideo() {
        let rig = Rig()
        rig.space = DisplaySpace(id: 2, isFullScreen: true)
        rig.owners = [70]
        rig.holders = [DisplayAwakeHolder(pids: [51, 70], processName: "caffeinate")]
        rig.watcher.check()
        #expect(rig.reported.isEmpty)
    }

    @Test func aVideoStartedLaterInFullScreenIsNoticed() {
        let rig = Rig()
        rig.space = DisplaySpace(id: 2, isFullScreen: true)
        rig.owners = [50]
        rig.watcher.check()
        #expect(rig.reported.isEmpty)
        rig.holders = [player]
        rig.advance(to: FullScreenVideoWatcher.interval)
        #expect(rig.reported == [true])
    }

    @Test func aPauseKeepsItUntilFullScreenEnds() {
        let rig = Rig()
        rig.space = DisplaySpace(id: 2, isFullScreen: true)
        rig.owners = [50]
        rig.holders = [player]
        rig.watcher.check()
        rig.holders = []
        rig.watcher.check()
        #expect(rig.reported == [true])
        rig.space = DisplaySpace(id: 1, isFullScreen: false)
        rig.watcher.check()
        #expect(rig.reported == [true, false])
    }

    @Test func swipingAwayFromAPausedVideoAndBackHidesAgain() {
        let rig = Rig()
        let video = DisplaySpace(id: 2, isFullScreen: true)
        rig.space = video
        rig.owners = [50]
        rig.holders = [player]
        rig.watcher.check()
        rig.holders = []
        rig.space = DisplaySpace(id: 1, isFullScreen: false)
        rig.watcher.check()
        rig.space = video
        rig.watcher.check()
        #expect(rig.reported == [true, false, true])
    }

    @Test func noNotchScreenReportsTheEnd() {
        let rig = Rig()
        rig.space = DisplaySpace(id: 2, isFullScreen: true)
        rig.owners = [50]
        rig.holders = [player]
        rig.watcher.check()
        rig.space = nil
        rig.watcher.check()
        #expect(rig.reported == [true, false])
    }
}

/// The shell while a full-screen video plays.
@MainActor
struct FullScreenVideoShellTests {
    @MainActor private final class Rig {
        var now: TimeInterval = 0
        let scheduler = SchedulerSpy()
        lazy var controller = PanelController(
            panelHeight: 500,
            screens: { [ScreenSnapshot(
                frame: CGRect(x: 0, y: 0, width: 1470, height: 956), safeAreaTop: 32,
                auxiliaryTopLeft: CGRect(x: 0, y: 924, width: 645.5, height: 32),
                auxiliaryTopRight: CGRect(x: 824.5, y: 924, width: 645.5, height: 32)
            )] },
            clock: { [unowned self] in self.now },
            mouseLocation: { CGPoint(x: 10, y: 10) },
            scheduler: scheduler,
            makePanel: { PanelSpy() }
        )

        init() { controller.screensChanged() }

        func advance(to t: TimeInterval) {
            now = t
            scheduler.fire(until: t)
        }
    }

    private func peek(_ key: String) -> PeekItem { PeekItem(key: key, text: key) }

    @Test func liveFeaturesHideAndComeBack() {
        let rig = Rig()
        rig.controller.setLive([LiveFeature(kind: .nowPlaying), LiveFeature(kind: .timer)])
        let before = rig.controller.live
        #expect(before != .empty)
        rig.controller.setVideoPlaying(true)
        #expect(rig.controller.live == .empty)
        rig.controller.setVideoPlaying(false)
        #expect(rig.controller.live == before)
    }

    @Test func aFeatureStartingDuringTheVideoShowsAfterIt() {
        let rig = Rig()
        rig.controller.setVideoPlaying(true)
        rig.controller.setLive([LiveFeature(kind: .timer)])
        #expect(rig.controller.live == .empty)
        rig.controller.setVideoPlaying(false)
        #expect(rig.controller.live.shoulders == .single(.timer))
    }

    @Test func hoveringTheNotchStillOpensThePanel() {
        let rig = Rig()
        rig.controller.setVideoPlaying(true)
        rig.controller.pointerMoved(to: CGPoint(x: 735, y: 10))
        rig.advance(to: 2)
        #expect(rig.controller.shell.state == .open)
    }

    @Test(arguments: [
        (VideoNotices.urgent, "agents.approval", true), (.urgent, "vpn.dropped.peek", true),
        (.urgent, "calendar.meetingSoon", true), (.urgent, "calendar.meetingNow", true),
        (.urgent, "music.trackChanged", false), (.urgent, "agents.finished", false),
        (.approvals, "agents.approval", true), (.approvals, "calendar.meetingNow", false),
        (.nothing, "agents.approval", false),
    ])
    func onlyChosenNoticesPeekOverAVideo(_ choice: VideoNotices, _ notice: String, _ shows: Bool) {
        let rig = Rig()
        rig.controller.setVideoNotices(choice)
        rig.controller.setVideoPlaying(true)
        rig.controller.requestPeek(peek("p"), notice: notice)
        #expect(rig.controller.shell.state == (shows ? .peek(peek("p")) : .closed))
        // A refused one does not wait for the end either.
        rig.controller.setVideoPlaying(false)
        #expect(rig.controller.shell.state == (shows ? .peek(peek("p")) : .closed))
    }

    @Test func anOrdinaryPeekOnScreenGoesWhenTheVideoStarts() {
        let rig = Rig()
        rig.controller.requestPeek(peek("song"), notice: "music.trackChanged")
        rig.controller.setVideoPlaying(true)
        #expect(rig.controller.shell.state == .closed)
    }

    /// The volume keys' only feedback while Overhead replaces the macOS pop-up.
    @Test func theLevelStripStillShows() {
        let rig = Rig()
        rig.controller.setVideoPlaying(true)
        let item = LevelItem(kind: .volume, value: 0.5)
        rig.controller.showLevel(item, notice: "level.volume")
        #expect(rig.controller.shell.state == .level(item))
    }

    @Test func theChoiceIsStoredAndDefaultsToUrgent() {
        let backend = InMemorySettingsBackend()
        let store = SettingsStore(backend: backend)
        #expect(store.videoNotices == .urgent)
        store.setVideoNotices(.nothing)
        #expect(SettingsStore(backend: backend).videoNotices == .nothing)
    }
}

/// The shapes WindowServer and IOKit answer with (synthetic values).
@MainActor
struct SystemFullScreenReaderTests {
    private func display(_ id: String, space: Int, type: Int) -> [String: Any] {
        ["Display Identifier": id, "Current Space": ["ManagedSpaceID": space, "type": type] as [String: Any]]
    }

    @Test func theNotchDisplaysOwnSpaceIsRead() {
        let displays = [display("EXTERNAL", space: 9, type: 4), display("BUILT-IN", space: 4, type: 0)]
        #expect(SystemFullScreenReader.space(in: displays, displayUUID: "BUILT-IN") == DisplaySpace(id: 4, isFullScreen: false))
        #expect(SystemFullScreenReader.space(in: displays, displayUUID: "EXTERNAL") == DisplaySpace(id: 9, isFullScreen: true))
        #expect(SystemFullScreenReader.space(in: displays, displayUUID: "GONE") == nil)
    }

    @Test func sharedSpacesAnswerUnderMain() {
        let displays = [display("Main", space: 7, type: 4)]
        #expect(SystemFullScreenReader.space(in: displays, displayUUID: "BUILT-IN") == DisplaySpace(id: 7, isFullScreen: true))
    }

    /// A Chromium web app (YouTube installed from Brave) owns its window, while the browser
    /// plays the video and keeps the display awake.
    @Test func aWebAppsWindowCountsForItsBrowserToo() {
        let browsers: [pid_t: String] = [93: "com.brave.Browser"]
        let running: [String: [pid_t]] = ["com.brave.Browser": [48], "com.google.Chrome": [60]]
        let owners = SystemFullScreenReader.withBrowsers([93], browserOf: { browsers[$0] }, running: { running[$0] ?? [] })
        #expect(owners == [93, 48])
        #expect(SystemFullScreenReader.withBrowsers([17], browserOf: { browsers[$0] }, running: { running[$0] ?? [] }) == [17])
    }

    @Test func onlyAHeldDisplayAssertionCounts() {
        let make = { (type: String, level: Int) -> [String: Any] in ["AssertType": type, "AssertLevel": level] }
        #expect(SystemFullScreenReader.keepsDisplayAwake(make("PreventUserIdleDisplaySleep", 255)))
        #expect(SystemFullScreenReader.keepsDisplayAwake(make("NoDisplaySleepAssertion", 255)))
        #expect(!SystemFullScreenReader.keepsDisplayAwake(make("PreventUserIdleDisplaySleep", 0)))
        #expect(!SystemFullScreenReader.keepsDisplayAwake(make("PreventUserIdleSystemSleep", 255)))
    }
}

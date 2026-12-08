import CoreGraphics
import Foundation
import Testing
@testable import Overhead

/// The closed notch learns of every live change of the music module at once: one `changed()`
/// per transition (play, pause, track, cover, nothing playing), including the state a tap holds
/// and the reconciled state after it, and the reports that follow a stream restart. With a timer
/// already live, music that starts playing takes the other shoulder.
@MainActor
struct MusicLiveSyncTests {
    private static var keep: [AnyObject] = []

    /// A live timer, standing in for the timer module.
    @MainActor
    private final class TimerStandIn: NotchModule {
        let id = "timer.standin"
        var liveItems: [LiveItem] {
            [LiveItem(feature: LiveFeature(kind: .timer), shoulder: ShoulderContent(lead: .symbol("timer"), trail: .value("24:59")))]
        }
    }

    private func cover(_ track: NowPlaying) -> NowPlaying {
        var track = track
        track.artwork = pngData(red: 0.9, green: 0.1, blue: 0.1)
        return track
    }

    @Test func everyLiveTransitionTellsTheShellOnce() {
        let source = FakeNowPlayingSource()
        let module = MusicModule(source: source, outputs: FakeAudioOutputs())
        Self.keep.append(module)
        let spy = ContextSpy()
        var timers: [@MainActor () -> Void] = []
        module.attach(spy.context)
        module.model.after = { _, fire in timers.append(fire) }

        source.emit(.update(cover(track(playing: true))))
        #expect(spy.changes == 1)
        source.emit(.update(cover(track(playing: true, elapsed: 3))))
        #expect(spy.changes == 1)

        // A tap: shown paused at once, with its paused time, so the 2-minute rule starts now.
        spy.now = 1010
        module.model.togglePlayPause()
        #expect(spy.changes == 2)
        #expect(module.liveItems.first?.feature.pausedSince == 1010)
        // The stream confirms: nothing new to show.
        source.emit(.update(cover(track(playing: false))))
        #expect(spy.changes == 2)
        timers.forEach { $0() }
        #expect(spy.changes == 2)
        #expect(source.refreshes == 1)

        // Playing again from the player itself.
        source.emit(.update(cover(track(playing: true))))
        #expect(spy.changes == 3)

        // A stream restart after a stall: cleared, then the fresh report.
        source.emit(.update(nil))
        #expect(spy.changes == 4)
        source.emit(.update(cover(track(playing: true))))
        #expect(spy.changes == 5)
        #expect(module.liveItems.first?.feature.pausedSince == nil)
    }

    @Test func anUnconfirmedTapThatFallsBackTellsTheShell() {
        let source = FakeNowPlayingSource()
        let module = MusicModule(source: source, outputs: FakeAudioOutputs())
        Self.keep.append(module)
        let spy = ContextSpy()
        var timers: [@MainActor () -> Void] = []
        module.attach(spy.context)
        module.model.after = { _, fire in timers.append(fire) }
        source.emit(.update(cover(track(playing: true))))
        module.model.togglePlayPause()
        #expect(spy.changes == 2)
        // The reads find nothing; the read after the hold times out and the tap gives way.
        while !timers.isEmpty {
            let due = timers
            timers.removeAll()
            due.forEach { $0() }
        }
        #expect(spy.changes == 3)
        #expect(module.liveItems.first?.feature.pausedSince == nil)
    }

    private func shell() -> (PanelController, FakeNowPlayingSource) {
        let air = ScreenSnapshot(
            frame: CGRect(x: 0, y: 0, width: 1470, height: 956), safeAreaTop: 32,
            auxiliaryTopLeft: CGRect(x: 0, y: 924, width: 645.5, height: 32),
            auxiliaryTopRight: CGRect(x: 824.5, y: 924, width: 645.5, height: 32)
        )
        let controller = PanelController(
            panelHeight: 500, screens: { [air] }, clock: { 0 },
            mouseLocation: { CGPoint(x: 10, y: 10) }, scheduler: SchedulerSpy(), makePanel: { PanelSpy() }
        )
        controller.screensChanged()
        let source = FakeNowPlayingSource()
        let music = MusicModule(source: source, outputs: FakeAudioOutputs())
        let timer = TimerStandIn()
        Self.keep.append(ModuleHost([timer, music], controller: controller, clock: { 0 }))
        return (controller, source)
    }

    /// Music never shares the shoulders: beside the timer it takes the island.
    @Test func withATimerRunningMusicThatStartsTakesTheIsland() {
        let (controller, source) = shell()
        #expect(controller.live.shoulders == .single(.timer))
        source.emit(.update(track(playing: true)))
        #expect(controller.live.shoulders == .single(.timer))
        #expect(controller.live.island == .nowPlaying)
    }

    @Test func withATimerRunningMusicThatResumesTakesTheIsland() {
        let (controller, source) = shell()
        source.emit(.update(nil))
        source.emit(.update(track(playing: true)))
        source.emit(.update(nil))
        #expect(controller.live.shoulders == .single(.timer))
        source.emit(.update(track(playing: true)))
        #expect(controller.live.shoulders == .single(.timer))
        #expect(controller.live.island == .nowPlaying)
    }
}

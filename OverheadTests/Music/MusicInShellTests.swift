import CoreGraphics
import Foundation
import Testing
@testable import Overhead

/// The music module through the real `ModuleHost` and `PanelController`: what the shell shows.
@MainActor
struct MusicInShellTests {
    private final class Clock { var now: TimeInterval = 0 }
    private static var hosts: [ModuleHost] = []
    private let camera = CGPoint(x: 735, y: 16)

    private func make() -> (PanelController, MusicModule, FakeNowPlayingSource, SchedulerSpy, Clock) {
        let clock = Clock()
        let scheduler = SchedulerSpy()
        let air = ScreenSnapshot(
            frame: CGRect(x: 0, y: 0, width: 1470, height: 956), safeAreaTop: 32,
            auxiliaryTopLeft: CGRect(x: 0, y: 924, width: 645.5, height: 32),
            auxiliaryTopRight: CGRect(x: 824.5, y: 924, width: 645.5, height: 32)
        )
        let controller = PanelController(
            panelHeight: 500, screens: { [air] }, clock: { clock.now },
            mouseLocation: { CGPoint(x: 10, y: 10) }, scheduler: scheduler, makePanel: { PanelSpy() }
        )
        controller.screensChanged()
        let source = FakeNowPlayingSource()
        let music = MusicModule(source: source, outputs: FakeAudioOutputs())
        Self.hosts.append(ModuleHost([music], controller: controller, clock: { clock.now }))
        return (controller, music, source, scheduler, clock)
    }

    /// The bars are generated only: no system audio is captured.
    @Test func playingMusicOwnsBothShouldersAndItsHoverActionToggles() {
        let (controller, _, source, _, _) = make()
        source.emit(.update(track()))
        #expect(controller.live.shoulders == .single(.nowPlaying))
        if case .waveform(let levels)? = controller.shoulderContent[.nowPlaying]?.trail {
            #expect(levels == nil)
        } else {
            Issue.record("expected the sound bars")
        }
        controller.pointerMoved(to: CGPoint(x: 824.5 + 20, y: 16))
        controller.performHoverAction()
        #expect(source.commands == [.pause])
    }

    @Test func musicPausedForTwoMinutesLeavesTheNotch() {
        let (controller, _, source, scheduler, clock) = make()
        source.emit(.update(track()))
        clock.now = 10
        source.emit(.update(track(playing: false)))
        #expect(controller.live.shoulders == .single(.nowPlaying))
        clock.now = 10 + LiveLayout.pausedMusicLimit
        scheduler.fire(until: clock.now)
        #expect(controller.live == .empty)
    }

    @Test func aTrackChangeReachesTheNotchAsAPeek() {
        let (controller, _, source, _, _) = make()
        source.emit(.update(track("Song A")))
        source.emit(.update(track("Song B")))
        #expect(controller.shell.state == .peek(PeekItem(key: "music.track", text: "Song B - Band", symbol: "music.note", notice: "music.trackChanged")))
    }

    @Test func theWidgetSitsOnHomeAndOpeningRetriesAFailedSource() {
        let (controller, _, source, scheduler, clock) = make()
        source.emit(.failed(.couldNotLaunch))
        #expect(controller.live == .empty)
        controller.pointerMoved(to: camera)
        clock.now += 0.12
        scheduler.fire(until: clock.now)
        #expect(controller.shell.state == .open)
        #expect(source.starts == 2)
    }
}

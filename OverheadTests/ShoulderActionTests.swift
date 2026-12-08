import CoreGraphics
import Foundation
import Testing
@testable import Overhead

private let notch = CGRect(x: 645.5, y: 0, width: 179, height: 32)
private let leftShoulder = CGPoint(x: 645.5 - 20, y: 16)
private let rightShoulder = CGPoint(x: 824.5 + 20, y: 16)
private let camera = CGPoint(x: 735, y: 16)

/// Which live slot a point is over, and which feature sits there.
struct LiveSlotTests {
    private let full = LiveLayout(shoulders: .split(left: .timer, right: .nowPlaying), island: .systemAlert)

    @Test func aPointMapsToTheSlotUnderIt() throws {
        let island = try #require(ShellLook.islandFrame(notch: notch, live: full))
        #expect(ShellLook.liveSlot(at: leftShoulder, notch: notch, live: full) == .left)
        #expect(ShellLook.liveSlot(at: rightShoulder, notch: notch, live: full) == .right)
        #expect(ShellLook.liveSlot(at: CGPoint(x: island.midX, y: island.midY), notch: notch, live: full) == .island)
        #expect(ShellLook.liveSlot(at: camera, notch: notch, live: full) == nil)
        #expect(ShellLook.liveSlot(at: CGPoint(x: 300, y: 16), notch: notch, live: full) == nil)
    }

    @Test func noSlotsWithoutLiveFeatures() {
        #expect(ShellLook.liveSlot(at: leftShoulder, notch: notch, live: .empty) == nil)
    }

    @Test func theLayoutNamesTheFeatureInEachSlot() {
        #expect(full.kind(in: .left) == .timer)
        #expect(full.kind(in: .right) == .nowPlaying)
        #expect(full.kind(in: .island) == .systemAlert)
        let single = LiveLayout(shoulders: .single(.nowPlaying))
        #expect(single.kind(in: .left) == .nowPlaying)
        #expect(single.kind(in: .right) == .nowPlaying)
        #expect(single.kind(in: .island) == nil)
        #expect(LiveLayout.empty.kind(in: .left) == nil)
    }
}

/// Hovering a live slot reveals its feature's action in place, without opening the shell.
@MainActor
struct ShoulderActionControllerTests {
    private final class Clock { var now: TimeInterval = 0 }
    private final class Counter { var count = 0 }

    private func make() -> (PanelController, SchedulerSpy, Counter) {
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
        let counter = Counter()
        controller.shoulderActions = [.nowPlaying: ShoulderAction(symbol: "pause.fill", label: "Pause") { counter.count += 1 }]
        return (controller, scheduler, counter)
    }

    @Test func nothingIsRevealedUntilTheShoulderIsHovered() {
        let (controller, _, _) = make()
        controller.setLive([LiveFeature(kind: .nowPlaying)])
        #expect(controller.hoverAction == nil)
        controller.pointerMoved(to: camera)
        #expect(controller.hoverAction == nil)
    }

    @Test func aLoneFeatureRevealsItsActionOnTheTrailSideOnly() {
        let (controller, _, _) = make()
        controller.setLive([LiveFeature(kind: .nowPlaying)])
        controller.pointerMoved(to: rightShoulder)
        #expect(controller.hoverAction?.slot == .right)
        #expect(controller.hoverAction?.action.symbol == "pause.fill")
        controller.pointerMoved(to: leftShoulder)
        #expect(controller.hoverAction == nil)
    }

    @Test func aLoneFeatureWithoutATrailRevealsItsActionOverItsLead() {
        let (controller, _, _) = make()
        controller.shoulderContent[.nowPlaying] = ShoulderContent(lead: .symbol("sparkles"))
        controller.setLive([LiveFeature(kind: .nowPlaying)])
        controller.pointerMoved(to: leftShoulder)
        #expect(controller.hoverAction?.slot == .left)
        controller.pointerMoved(to: rightShoulder)
        #expect(controller.hoverAction == nil)
    }

    @Test func aSharedShoulderRevealsItsOwnFeaturesAction() {
        let (controller, _, _) = make()
        // Music no longer shares the shoulders; a download does.
        controller.shoulderActions = [.download: ShoulderAction(symbol: "xmark", label: "Cancel") {}]
        controller.setLive([LiveFeature(kind: .download)])
        controller.setLive([LiveFeature(kind: .download), LiveFeature(kind: .timer)])
        #expect(controller.live.shoulders == .split(left: .download, right: .timer))
        controller.pointerMoved(to: leftShoulder)
        #expect(controller.hoverAction?.slot == .left)
        // The timer has no action.
        controller.pointerMoved(to: rightShoulder)
        #expect(controller.hoverAction == nil)
    }

    @Test func theIslandRevealsItsFeaturesAction() throws {
        let (controller, _, _) = make()
        controller.setLive([LiveFeature(kind: .timer), LiveFeature(kind: .download)])
        controller.setLive([LiveFeature(kind: .timer), LiveFeature(kind: .download), LiveFeature(kind: .nowPlaying)])
        #expect(controller.live.island == .nowPlaying)
        let island = try #require(ShellLook.islandFrame(notch: notch, live: controller.live))
        controller.pointerMoved(to: CGPoint(x: island.midX, y: island.midY))
        #expect(controller.hoverAction?.slot == .island)
    }

    /// music in the island beside the timer could not be paused - the island
    /// lost its action whenever one feature owned both shoulders.
    @Test func musicInTheIslandBesideTheTimerRevealsItsAction() throws {
        let (controller, _, _) = make()
        controller.shoulderContent[.timer] = ShoulderContent(lead: .ring(progress: 0.5), trail: .value("1:03:04"))
        controller.setLive([LiveFeature(kind: .timer)])
        controller.setLive([LiveFeature(kind: .timer), LiveFeature(kind: .nowPlaying)])
        #expect(controller.live.shoulders == .single(.timer))
        let island = try #require(ShellLook.islandFrame(notch: notch, live: controller.live))
        controller.pointerMoved(to: CGPoint(x: island.midX, y: island.midY))
        #expect(controller.hoverAction?.slot == .island)
        #expect(controller.hoverAction?.action.symbol == "pause.fill")
    }

    @Test func leavingHidesTheAction() {
        let (controller, _, _) = make()
        controller.setLive([LiveFeature(kind: .nowPlaying)])
        controller.pointerMoved(to: rightShoulder)
        controller.pointerMoved(to: nil)
        #expect(controller.hoverAction == nil)
    }

    @Test func oneClickFiresOnceAndThePanelStaysClosed() {
        let (controller, scheduler, counter) = make()
        controller.setLive([LiveFeature(kind: .nowPlaying)])
        controller.pointerMoved(to: rightShoulder)
        controller.performHoverAction()
        #expect(counter.count == 1)
        #expect(controller.shell.state == .closed)
        // No open is pending either.
        scheduler.fire(until: 10)
        #expect(controller.shell.state == .closed)
    }

    @Test func aClickWithNothingRevealedDoesNothing() {
        let (controller, _, counter) = make()
        controller.setLive([LiveFeature(kind: .nowPlaying)])
        controller.pointerMoved(to: leftShoulder)
        controller.performHoverAction()
        #expect(counter.count == 0)
    }

    @Test func theActionGoesWhenItsFeatureGoes() {
        let (controller, _, _) = make()
        controller.setLive([LiveFeature(kind: .nowPlaying)])
        controller.pointerMoved(to: rightShoulder)
        controller.setLive([])
        #expect(controller.hoverAction == nil)
    }
}

/// The placeholder music module offers play/pause; the others offer nothing.
@MainActor
struct PlaceholderActionTests {
    private func make() -> (PanelController, Placeholders) {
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
        return (controller, Placeholders(controller: controller, clock: { 0 }))
    }

    @Test func onlyMusicOffersAnAction() {
        let (controller, placeholders) = make()
        placeholders.music.isOn = true
        placeholders.timer.isOn = true
        #expect(Set(controller.shoulderActions.keys) == [.nowPlaying])
    }

    @Test func clickingTogglesPlayAndPauseUnderTheSamePauseSymbol() {
        let (controller, placeholders) = make()
        placeholders.music.isOn = true
        controller.pointerMoved(to: rightShoulder)
        #expect(controller.hoverAction?.action.symbol == "pause.fill")
        controller.performHoverAction()
        #expect(placeholders.music.isPaused)
        #expect(controller.hoverAction?.action.symbol == "pause.fill")
        // Still in its shoulder, still closed.
        #expect(controller.live.shoulders == .single(.nowPlaying))
        #expect(controller.shell.state == .closed)
        controller.performHoverAction()
        #expect(!placeholders.music.isPaused)
    }
}

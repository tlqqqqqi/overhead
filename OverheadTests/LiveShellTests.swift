import CoreGraphics
import Foundation
import Testing
@testable import Overhead

private let notch = CGRect(x: 645.5, y: 0, width: 179, height: 32)
private let oneLive = LiveLayout(shoulders: .single(.nowPlaying))
private let withIsland = LiveLayout(shoulders: .split(left: .timer, right: .nowPlaying), island: .systemAlert)

/// The closed shape with live features: shoulders, island and their hover regions.
struct LiveShapeTests {
    @Test func liveShouldersWidenTheClosedShapeOnBothSides() {
        let m = ShellLook.metrics(for: .closed, notch: notch, live: oneLive)
        #expect(m.bodyFrame.width == notch.width + 2 * ShellLook.shoulderWidth)
        #expect(m.bodyFrame.midX == notch.midX)
        #expect(m.bodyFrame.height == notch.height)
        #expect(m.earRadius > 0)
    }

    @Test func noIslandWithoutAThirdFeature() {
        #expect(ShellLook.islandFrame(notch: notch, live: oneLive) == nil)
    }

    @Test func theIslandSitsRightOfTheWidenedNotch() throws {
        let body = ShellLook.metrics(for: .closed, notch: notch, live: withIsland).bodyFrame
        let island = try #require(ShellLook.islandFrame(notch: notch, live: withIsland))
        #expect(island.minX > body.maxX + ShellLook.earRadius)
        #expect(island.midY == notch.midY)
        #expect(island.height < notch.height)
        #expect(island.width <= 96)
    }

    @Test func shouldersAndIslandAreLiveItemsAndTheCameraIsTheTrigger() throws {
        let body = ShellLook.metrics(for: .closed, notch: notch, live: withIsland).bodyFrame
        let island = try #require(ShellLook.islandFrame(notch: notch, live: withIsland))
        func regions(_ x: CGFloat) -> Set<HoverRegion> {
            ShellLook.regions(at: CGPoint(x: x, y: 16), state: .closed, notch: notch, live: withIsland, pillWidth: 140)
        }
        #expect(regions(notch.midX) == [.trigger])
        #expect(regions(body.minX + 10) == [.liveItem])
        #expect(regions(body.maxX - 10) == [.liveItem])
        #expect(regions(island.midX) == [.liveItem])
        #expect(regions(island.maxX + 20).isEmpty)
    }

    @Test func theOpenShapeIgnoresTheLiveLayout() {
        let plain = ShellLook.metrics(for: .open, notch: notch)
        let live = ShellLook.metrics(for: .open, notch: notch, live: withIsland)
        #expect(plain == live)
    }
}

/// The controller feeds live features through `LiveLayout` and announces urgent newcomers.
@MainActor
struct LiveControllerTests {
    private final class Clock { var now: TimeInterval = 0 }

    private func make() -> (PanelController, SchedulerSpy, Clock) {
        let clock = Clock()
        let scheduler = SchedulerSpy()
        let air = ScreenSnapshot(
            frame: CGRect(x: 0, y: 0, width: 1470, height: 956), safeAreaTop: 32,
            auxiliaryTopLeft: CGRect(x: 0, y: 924, width: 645.5, height: 32),
            auxiliaryTopRight: CGRect(x: 824.5, y: 924, width: 645.5, height: 32)
        )
        let controller = PanelController(
            panelHeight: 500,
            screens: { [air] },
            clock: { clock.now },
            mouseLocation: { CGPoint(x: 10, y: 10) },
            scheduler: scheduler,
            makePanel: { PanelSpy() }
        )
        controller.screensChanged()
        return (controller, scheduler, clock)
    }

    @Test func liveFeaturesArePlaced() {
        let (controller, _, _) = make()
        controller.setLive([LiveFeature(kind: .timer), LiveFeature(kind: .nowPlaying)])
        // Music never shares the shoulders.
        #expect(controller.live.shoulders == .single(.timer))
        #expect(controller.live.island == .nowPlaying)
    }

    @Test func anUrgentNewcomerPeeksWithItsMessage() {
        let (controller, _, _) = make()
        controller.setLive(
            [LiveFeature(kind: .systemAlert)],
            peekText: [.systemAlert: "CPU at 95% for 2 minutes"]
        )
        #expect(controller.shell.state == .peek(PeekItem(key: "live.systemAlert", text: "CPU at 95% for 2 minutes")))
    }

    /// The first peek of a live item carries its whole look: logo and section, not only a symbol.
    @Test func anUrgentNewcomerPeeksWithItsLogoAndSection() {
        let (controller, _, _) = make()
        let logo = PeekItem.Logo(name: "AgentLogoClaude", template: false)
        controller.setLive(
            [LiveFeature(kind: .agentApproval)],
            peeks: [.agentApproval: PeekItem(key: "x", text: "Claude: run ls", symbol: "s", tint: .blue, logo: logo, section: .agents)]
        )
        #expect(controller.shell.state == .peek(PeekItem(
            key: "live.agentApproval", text: "Claude: run ls", symbol: "s", tint: .blue, logo: logo, section: .agents
        )))
    }

    @Test func hoveringTheShouldersFreezesThePlacement() {
        let (controller, _, _) = make()
        controller.setLive([LiveFeature(kind: .nowPlaying)])
        // The pointer rests on the left shoulder.
        controller.pointerMoved(to: CGPoint(x: 645.5 - 20, y: 16))
        controller.setLive([LiveFeature(kind: .nowPlaying), LiveFeature(kind: .timer)])
        #expect(controller.live.shoulders == .single(.nowPlaying))
        #expect(controller.live.island == .timer)
        // Once the pointer leaves, the layout settles.
        controller.pointerMoved(to: nil)
        #expect(controller.live.shoulders == .single(.timer))
        #expect(controller.live.island == .nowPlaying)
    }

    @Test func pausedMusicLeavesAfterTwoMinutesWithoutAnotherUpdate() {
        let (controller, scheduler, clock) = make()
        controller.setLive([LiveFeature(kind: .nowPlaying, pausedSince: 0)])
        #expect(controller.live.shoulders == .single(.nowPlaying))
        clock.now = 120
        scheduler.fire(until: 120)
        #expect(controller.live == .empty)
    }

    @Test func hidingClearsTheLiveLayoutTimer() {
        let (controller, scheduler, _) = make()
        controller.setLive([LiveFeature(kind: .nowPlaying, pausedSince: 0)])
        #expect(!scheduler.live.isEmpty)
        controller.setLive([])
        #expect(scheduler.live.isEmpty)
    }
}

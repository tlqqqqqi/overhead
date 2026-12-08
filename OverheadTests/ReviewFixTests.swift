import CoreGraphics
import Foundation
import Testing
@testable import Overhead

private let notch = CGRect(x: 645.5, y: 0, width: 179, height: 32)

/// Hover regions follow the drawn shape, not its bounding box.
struct RoundedHoverRegionTests {
    private func regions(_ point: CGPoint, _ state: ShellMachine.State) -> Set<HoverRegion> {
        ShellLook.regions(at: point, state: state, notch: notch, pillWidth: 140)
    }

    @Test func theClearCornerUnderTheOpenBodyKeepsNothingOpen() {
        let body = ShellLook.metrics(for: .open, notch: notch).bodyFrame
        #expect(regions(CGPoint(x: body.minX + 2, y: body.maxY - 2), .open).isEmpty)
        #expect(regions(CGPoint(x: body.maxX - 2, y: body.maxY - 2), .open).isEmpty)
        #expect(regions(CGPoint(x: body.midX, y: body.maxY - 2), .open) == [.keepOpen])
    }

    @Test func theDrawnEarsBelongToTheOpenShape() {
        let body = ShellLook.metrics(for: .open, notch: notch).bodyFrame
        #expect(regions(CGPoint(x: body.minX - 3, y: body.minY + 1), .open) == [.keepOpen])
        // Below the ear's curve the panel is clear.
        #expect(regions(CGPoint(x: body.minX - 10, y: body.minY + 12), .open).isEmpty)
    }

    @Test func thePeekShapeHasRoundedCornersToo() {
        let body = ShellLook.metrics(for: .peek(PeekItem(key: "k", text: "t")), notch: notch).bodyFrame
        let state = ShellMachine.State.peek(PeekItem(key: "k", text: "t"))
        #expect(regions(CGPoint(x: body.minX + 1, y: body.maxY - 1), state).isEmpty)
        #expect(regions(CGPoint(x: body.midX, y: body.maxY - 1), state) == [.trigger])
    }

    @Test func thePillIsACapsule() {
        let body = ShellLook.metrics(for: .open, notch: notch).bodyFrame
        let pill = ShellLook.pillFrame(under: body, width: 140)
        #expect(regions(CGPoint(x: pill.minX + 1, y: pill.minY + 1), .open).isEmpty)
        #expect(regions(CGPoint(x: pill.midX, y: pill.midY), .open) == [.keepOpen])
    }
}

/// While hovered, the island item keeps its place too.
struct HoveredIslandTests {
    private let shown = LiveLayout(shoulders: .split(left: .timer, right: .download), island: .nowPlaying)
    private let live = [FeatureKind.timer, .download, .nowPlaying, .agentApproval].map { LiveFeature(kind: $0) }

    @Test func aHigherRankedNewcomerWaitsWhileTheIslandIsHovered() {
        let update = LiveLayout.resolve(previous: shown, live: live, order: FeatureKind.defaultOrder, hovered: true, now: 0)
        #expect(update.layout.island == .nowPlaying)
        #expect(update.layout.waiting == [.agentApproval])
        #expect(update.peeks == [.agentApproval])
    }

    @Test func itTakesTheIslandOnceTheHoverEnds() {
        let held = LiveLayout.resolve(previous: shown, live: live, order: FeatureKind.defaultOrder, hovered: true, now: 0).layout
        let settled = LiveLayout.resolve(previous: held, live: live, order: FeatureKind.defaultOrder, hovered: false, now: 1).layout
        #expect(settled.island == .agentApproval)
        #expect(settled.waiting == [.nowPlaying])
        #expect(settled.shoulders == shown.shoulders)
    }
}

@MainActor
struct LiveExpiryClockTests {
    private final class Clock {
        var now: TimeInterval = 0
        var step: TimeInterval = 0
        func read() -> TimeInterval { defer { now += step }; return now }
    }

    /// The deadline falls between two reads of a moving clock: the expiry must still be scheduled.
    @Test func pausedMusicStillExpiresWhenTheClockMovesDuringTheResolve() {
        let clock = Clock()
        let scheduler = SchedulerSpy()
        let air = ScreenSnapshot(
            frame: CGRect(x: 0, y: 0, width: 1470, height: 956), safeAreaTop: 32,
            auxiliaryTopLeft: CGRect(x: 0, y: 924, width: 645.5, height: 32),
            auxiliaryTopRight: CGRect(x: 824.5, y: 924, width: 645.5, height: 32)
        )
        let controller = PanelController(
            panelHeight: 500, screens: { [air] }, clock: { clock.read() },
            mouseLocation: { CGPoint(x: 10, y: 10) }, scheduler: scheduler, makePanel: { PanelSpy() }
        )
        controller.screensChanged()
        clock.now = 119.95
        clock.step = 0.1
        controller.setLive([LiveFeature(kind: .nowPlaying, pausedSince: 0)])
        #expect(controller.live.shoulders == .single(.nowPlaying))
        #expect(!scheduler.live.isEmpty)
    }
}

import CoreGraphics
import Foundation
import Testing
@testable import Overhead

@MainActor
struct LiveModulesTests {
    private final class Clock { var now: TimeInterval = 0 }

    private func make() -> (PanelController, Placeholders, Clock, SchedulerSpy) {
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
        return (controller, Placeholders(controller: controller, clock: { clock.now }), clock, scheduler)
    }

    @Test func switchingAPlaceholderOnPlacesItAndPublishesItsContent() {
        let (controller, placeholders, _, _) = make()
        placeholders.timer.isOn = true
        #expect(controller.live.shoulders == .single(.timer))
        #expect(controller.shoulderContent[.timer]?.trail == .value("24:59"))
    }

    @Test func anUrgentPlaceholderPeeksWithItsText() {
        let (controller, placeholders, _, _) = make()
        placeholders.agent.isOn = true
        #expect(controller.shell.state == .peek(PeekItem(
            key: "live.agentApproval", text: "Claude wants to run a command", symbol: "terminal.fill", tint: .blue
        )))
    }

    @Test func switchingOffRemovesIt() {
        let (controller, placeholders, _, _) = make()
        placeholders.timer.isOn = true
        placeholders.music.isOn = true
        placeholders.timer.isOn = false
        #expect(controller.live.shoulders == .single(.nowPlaying))
    }

    @Test func pausedMusicShowsThePauseSymbolAndLeavesAfterTwoMinutes() {
        let (controller, placeholders, clock, scheduler) = make()
        placeholders.music.isOn = true
        clock.now = 10
        placeholders.music.isPaused = true
        #expect(controller.shoulderContent[.nowPlaying]?.trail == .symbol("pause.fill"))
        clock.now = 130
        scheduler.fire(until: 130)
        #expect(controller.live == .empty)
    }

    @Test func allFourFillShouldersIslandAndTheWaitingList() {
        let (controller, placeholders, _, _) = make()
        placeholders.music.isOn = true
        placeholders.timer.isOn = true
        placeholders.alert.isOn = true
        placeholders.agent.isOn = true
        // Music gives the shoulders up and then waits behind the higher-ranked agent.
        #expect(controller.live.shoulders == .split(left: .timer, right: .systemAlert))
        #expect(controller.live.island == .agentApproval)
        #expect(controller.live.waiting == [.nowPlaying])
    }

    @Test func turningTheTimerOffMovesTheIslandAgentIntoTheShoulderAndTheAlertIntoTheIsland() {
        let (controller, placeholders, _, _) = make()
        placeholders.music.isOn = true
        placeholders.timer.isOn = true
        placeholders.agent.isOn = true
        placeholders.alert.isOn = true
        placeholders.timer.isOn = false
        #expect(controller.live.shoulders == .split(left: .systemAlert, right: .agentApproval))
        #expect(controller.live.island == .nowPlaying)
    }

    @Test func anAgentArrivingAfterTheAlertTakesTheFreedShoulderFirst() {
        let (controller, placeholders, _, _) = make()
        placeholders.music.isOn = true
        placeholders.timer.isOn = true
        placeholders.alert.isOn = true      // takes the island
        placeholders.agent.isOn = true      // outranks it: takes the island, the alert waits
        placeholders.timer.isOn = false     // the agent moves into the freed shoulder, music back to the island
        #expect(controller.live.shoulders == .split(left: .agentApproval, right: .systemAlert))
        #expect(controller.live.island == .nowPlaying)
    }
}

import CoreGraphics
import Foundation
import SwiftUI
import Testing
@testable import Overhead

@MainActor
private final class LiveModule: NotchModule {
    let id = "live"
    var liveItems: [LiveItem] = []
    private(set) var context: ModuleContext?
    func attach(_ context: ModuleContext) { self.context = context }

    func show(_ features: [LiveFeature]) {
        liveItems = features.map {
            LiveItem(feature: $0, shoulder: ShoulderContent(lead: .symbol("circle")),
                     peek: PeekItem(key: "p.\($0.kind)", text: "\($0.kind)"))
        }
        context?.changed()
    }
}

/// The shell reads the live ranking and the motion preset from Settings:
/// a new order rearranges the current occupants once the pointer leaves, and never
/// peeks.
@MainActor
struct PriorityMotionTests {
    private final class Clock { var now: TimeInterval = 1000 }
    private static var hosts: [ModuleHost] = []
    private let camera = CGPoint(x: 735, y: 16)
    private let away = CGPoint(x: 100, y: 400)

    private func make(_ settings: SettingsStore) -> (PanelController, LiveModule, SchedulerSpy, Clock) {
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
        let module = LiveModule()
        Self.hosts.append(ModuleHost([module], controller: controller, settings: settings, clock: { clock.now }))
        return (controller, module, scheduler, clock)
    }

    /// Tier 3-4 kinds only: they never peek on appearing, so the queue stays out of the way.
    private let calm: [LiveFeature] = [
        LiveFeature(kind: .timer), LiveFeature(kind: .agentWorking),
        LiveFeature(kind: .download), LiveFeature(kind: .agentFinished),
    ]

    private func order(first kinds: [FeatureKind]) -> [FeatureKind] {
        kinds + FeatureKind.defaultOrder.filter { !kinds.contains($0) }
    }

    @Test func aStoredOrderIsUsedFromLaunch() {
        let settings = SettingsStore(backend: InMemorySettingsBackend())
        settings.setPriorityOrder(order(first: [.download]))
        let (controller, module, _, _) = make(settings)
        module.show(calm)
        #expect(controller.priorityOrder.first == .download)
        #expect(controller.live.kind(in: .left) == .download)
    }

    @Test func aReorderRearrangesOccupiedShouldersIslandAndWaitingWithoutAPeek() {
        let settings = SettingsStore(backend: InMemorySettingsBackend())
        let (controller, module, _, _) = make(settings)
        module.show(calm)
        #expect(controller.live.shoulders == .split(left: .timer, right: .agentWorking))
        #expect(controller.live.island == .agentFinished)
        settings.setPriorityOrder(order(first: [.download, .agentFinished, .agentWorking, .timer]))
        #expect(controller.live.shoulders == .split(left: .download, right: .agentFinished))
        #expect(controller.live.island == .agentWorking)
        #expect(controller.live.waiting == [.timer])
        #expect(controller.shell.state == .closed)
    }

    @Test func anUrgentOccupantDoesNotPeekAgainOnReorder() {
        let settings = SettingsStore(backend: InMemorySettingsBackend())
        let (controller, module, scheduler, clock) = make(settings)
        module.show([LiveFeature(kind: .agentApproval), LiveFeature(kind: .timer)])
        clock.now += 3.1
        scheduler.fire(until: clock.now)
        #expect(controller.shell.state == .closed)
        settings.setPriorityOrder(order(first: [.timer]))
        #expect(controller.live.shoulders == .split(left: .timer, right: .agentApproval))
        #expect(controller.shell.state == .closed)
    }

    @Test func aHoverDefersTheReorderUntilThePointerLeaves() {
        let settings = SettingsStore(backend: InMemorySettingsBackend())
        let (controller, module, _, _) = make(settings)
        module.show(Array(calm.prefix(2)))
        controller.pointerMoved(to: camera)
        settings.setPriorityOrder(order(first: [.agentWorking]))
        #expect(controller.live.shoulders == .split(left: .timer, right: .agentWorking))
        controller.pointerMoved(to: nil)
        #expect(controller.live.shoulders == .split(left: .agentWorking, right: .timer))
    }

    @Test func resetRestoresTheDefaultRanking() {
        let settings = SettingsStore(backend: InMemorySettingsBackend())
        settings.setPriorityOrder(order(first: [.agentWorking]))
        let (controller, module, _, _) = make(settings)
        module.show(Array(calm.prefix(2)))
        #expect(controller.live.shoulders == .split(left: .agentWorking, right: .timer))
        settings.resetPriorityOrder()
        #expect(controller.priorityOrder == FeatureKind.defaultOrder)
        #expect(controller.live.shoulders == .split(left: .timer, right: .agentWorking))
    }

    @Test func pausedMusicPastItsLimitStaysGoneAfterAReorder() {
        let settings = SettingsStore(backend: InMemorySettingsBackend())
        let (controller, module, _, clock) = make(settings)
        module.show([LiveFeature(kind: .nowPlaying, pausedSince: clock.now - LiveLayout.pausedMusicLimit - 1),
                     LiveFeature(kind: .timer)])
        settings.setPriorityOrder(order(first: [.nowPlaying]))
        #expect(controller.live.shoulders == .single(.timer))
    }

    @Test func theMotionPresetReachesTheShell() {
        let settings = SettingsStore(backend: InMemorySettingsBackend())
        settings.setMotion(.calm)
        let (controller, _, _, _) = make(settings)
        #expect(controller.motion == .calm)
        settings.setMotion(.bouncy)
        #expect(controller.motion == .bouncy)
        #expect(NotchRootView(controller: controller).motion == .bouncy)
    }
}

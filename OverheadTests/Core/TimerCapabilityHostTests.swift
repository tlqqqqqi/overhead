import CoreGraphics
import Foundation
import SwiftUI
import Testing
@testable import Overhead

/// A module that asks for the Timer and hears back when it finishes.
@MainActor
private final class AskingModule: NotchModule, TimerFinishReceiving {
    let id: String
    var section: ModuleSection?
    private(set) var context: ModuleContext?
    private(set) var finished: [String] = []

    init(_ id: String, section: SectionID?) {
        self.id = id
        self.section = section.map { ModuleSection(id: $0, title: id, symbol: "circle") { AnyView(EmptyView()) } }
    }

    func attach(_ context: ModuleContext) { self.context = context }
    func timerFinished(originID: String) { finished.append(originID) }
}

/// A stand-in Timer that records requests and answers with `result`.
@MainActor
private final class FakeTimerProvider: NotchModule, TimerProviding {
    let id = "timer"
    var result: TimerStartResult = .started
    private(set) var requests: [(minutes: Int, label: String, origin: TimerOrigin)] = []
    private(set) var context: ModuleContext?

    func attach(_ context: ModuleContext) { self.context = context }
    func startTimer(minutes: Int, label: String, origin: TimerOrigin) -> TimerStartResult {
        requests.append((minutes, label, origin))
        return result
    }
}

@MainActor
struct TimerCapabilityHostTests {
    private static var hosts: [ModuleHost] = []

    private func host(_ modules: [any NotchModule]) -> PanelController {
        let air = ScreenSnapshot(
            frame: CGRect(x: 0, y: 0, width: 1470, height: 956), safeAreaTop: 32,
            auxiliaryTopLeft: CGRect(x: 0, y: 924, width: 645.5, height: 32),
            auxiliaryTopRight: CGRect(x: 824.5, y: 924, width: 645.5, height: 32)
        )
        let controller = PanelController(
            panelHeight: 500, screens: { [air] }, clock: { 0 }, mouseLocation: { CGPoint(x: 10, y: 10) },
            scheduler: SchedulerSpy(), makePanel: { PanelSpy() }
        )
        controller.screensChanged()
        Self.hosts.append(ModuleHost(modules, controller: controller, clock: { 0 }))
        return controller
    }

    @Test func aStartRequestReachesTheTimerWithTheAskersOrigin() throws {
        let calendar = AskingModule("calendar", section: .calendar)
        let timer = FakeTimerProvider()
        _ = host([calendar, timer])
        let result = calendar.context?.startTimer(minutes: 15, label: "Send notes", originID: "task-1")
        #expect(result == .started)
        let request = try #require(timer.requests.first)
        #expect(request.minutes == 15)
        #expect(request.label == "Send notes")
        #expect(request.origin == TimerOrigin(moduleID: "calendar", sectionID: "calendar", id: "task-1"))
    }

    @Test func aBusyTimerAnswersBusy() {
        let calendar = AskingModule("calendar", section: .calendar)
        let timer = FakeTimerProvider()
        timer.result = .busy
        _ = host([calendar, timer])
        #expect(calendar.context?.startTimer(minutes: 25, label: "A", originID: "t") == .busy)
    }

    @Test func withoutATimerTheAnswerIsBusy() {
        let calendar = AskingModule("calendar", section: .calendar)
        _ = host([calendar])
        #expect(calendar.context?.startTimer(minutes: 25, label: "A", originID: "t") == .busy)
    }

    @Test func aFinishIsToldOnlyToTheModuleThatStartedIt() {
        let calendar = AskingModule("calendar", section: .calendar)
        let other = AskingModule("shelf", section: .shelf)
        let timer = FakeTimerProvider()
        _ = host([calendar, other, timer])
        timer.context?.timerFinished(TimerOrigin(moduleID: "calendar", sectionID: "calendar", id: "task-1"))
        #expect(calendar.finished == ["task-1"])
        #expect(other.finished.isEmpty)
    }
}

import AppKit
import Foundation
import Testing
@testable import Overhead

@MainActor
private final class WindowSpy: SettingsWindowShowing {
    private(set) var shows = 0
    func show() { shows += 1 }
}

@MainActor
private final class ActivationSpy: AppActivating {
    private(set) var activations = 0
    func activate() { activations += 1 }
}

@MainActor
struct SettingsPresenterTests {
    private func make() -> (SettingsPresenter, ActivationSpy, () -> [WindowSpy]) {
        let activation = ActivationSpy()
        var made: [WindowSpy] = []
        let presenter = SettingsPresenter(activation: activation) {
            let window = WindowSpy()
            made.append(window)
            return window
        }
        return (presenter, activation, { made })
    }

    @Test func nothingOpensUntilAsked() {
        let (presenter, activation, made) = make()
        #expect(made().isEmpty)
        #expect(activation.activations == 0)
        #expect(!presenter.hasWindow)
    }

    @Test func presentingBuildsTheWindowOnceAndFrontsItEachTime() {
        let (presenter, activation, made) = make()
        presenter.present()
        presenter.present()
        presenter.present()
        #expect(made().count == 1)
        #expect(made().first?.shows == 3)
        #expect(activation.activations == 3)
        #expect(presenter.hasWindow)
    }

    @Test func aColdOrLoginLaunchNeverOpensTheWindow() {
        let (presenter, _, made) = make()
        let delegate = AppDelegate(presenter: { presenter })
        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
        #expect(made().isEmpty)
    }

    @Test func reopeningPresentsAndTellsAppKitNotToDoItsOwnThing() {
        let (presenter, _, made) = make()
        let delegate = AppDelegate(presenter: { presenter })
        let handled = delegate.applicationShouldHandleReopen(NSApplication.shared, hasVisibleWindows: false)
        #expect(handled == false)
        #expect(made().count == 1)
        // A minimized or hidden window counts as visible to AppKit: it still comes to the front.
        _ = delegate.applicationShouldHandleReopen(NSApplication.shared, hasVisibleWindows: true)
        #expect(made().count == 1)
        #expect(made().first?.shows == 2)
    }

    @Test func thePanelsGearOpensSettingsThroughThePresenter() {
        let (presenter, _, made) = make()
        let controller = PanelController(
            panelHeight: 500, screens: { [] }, clock: { 0 }, mouseLocation: { .zero },
            scheduler: SchedulerSpy(), makePanel: { PanelSpy() }
        )
        presenter.connect(controller)
        controller.openSettings?()
        #expect(made().first?.shows == 1)
    }

    @Test func commandWClosesTheWindowAndNothingElseDoes() {
        let cases: [(String, NSEvent.ModifierFlags, SettingsWindow.KeyAction)] = [
            ("w", .command, .close),
            ("W", [.command, .capsLock], .close),
            (",", .command, .none),
            ("w", [], .none),
            ("w", [.command, .shift], .none),
            ("q", .command, .none),
        ]
        for (key, modifiers, expected) in cases {
            #expect(SettingsWindow.action(for: key, modifiers: modifiers) == expected, "\(key)")
        }
    }
}

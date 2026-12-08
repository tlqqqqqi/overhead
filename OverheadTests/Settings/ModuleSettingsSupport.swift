import CoreGraphics
import Foundation
import SwiftUI
@testable import Overhead

/// A module's context with a real settings store: records what the module peeks and shows,
/// ungated (the host gates; see `HostRig`).
@MainActor
final class SettingsRecorder {
    var now: TimeInterval = 0
    let settings: SettingsStore
    private(set) var peeks: [PeekItem] = []
    private(set) var levels: [LevelItem] = []
    private(set) var withdrawn: [String] = []
    private(set) var changes = 0

    init(backend: SettingsBackend = InMemorySettingsBackend()) {
        settings = SettingsStore(backend: backend)
    }

    lazy var context = ModuleContext(
        now: { [weak self] in self?.now ?? 0 },
        settings: settings,
        changed: { [weak self] in self?.changes += 1 },
        peek: { [weak self] in self?.peeks.append($0) },
        showSection: { _ in },
        holdOpen: { _, _ in },
        level: { [weak self] in self?.levels.append($0) },
        withdraw: { [weak self] in self?.withdrawn.append($0) }
    )
}

/// A fresh UserDefaults suite for legacy keys, emptied.
func scratchDefaults() -> UserDefaults {
    let suite = "overhead.tests.settings.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defaults.removePersistentDomain(forName: suite)
    return defaults
}

/// Real modules behind a real ModuleHost and PanelController: what the gate lets through.
@MainActor
final class HostRig {
    private static var kept: [HostRig] = []
    private final class Clock { var now: TimeInterval = 0 }
    private let clock: Clock
    /// The shell clock the modules read.
    var now: TimeInterval {
        get { clock.now }
        set { clock.now = newValue }
    }
    let controller: PanelController
    let host: ModuleHost
    let settings: SettingsStore

    init(_ modules: [any NotchModule], settings: SettingsStore = SettingsStore(backend: InMemorySettingsBackend())) {
        self.settings = settings
        let air = ScreenSnapshot(
            frame: CGRect(x: 0, y: 0, width: 1470, height: 956), safeAreaTop: 32,
            auxiliaryTopLeft: CGRect(x: 0, y: 924, width: 645.5, height: 32),
            auxiliaryTopRight: CGRect(x: 824.5, y: 924, width: 645.5, height: 32)
        )
        let clock = Clock()
        self.clock = clock
        let controller = PanelController(
            panelHeight: 500, screens: { [air] }, clock: { clock.now },
            mouseLocation: { CGPoint(x: 10, y: 10) }, scheduler: SchedulerSpy(), makePanel: { PanelSpy() }
        )
        controller.screensChanged()
        self.controller = controller
        host = ModuleHost(modules, controller: controller, settings: settings, clock: { clock.now })
        Self.kept.append(self)
    }

    /// The peek showing now, if any.
    var peek: PeekItem? {
        if case .peek(let item) = controller.shell.state { item } else { nil }
    }

    /// The level strip showing now, if any.
    var level: LevelItem? {
        if case .level(let item) = controller.shell.state { item } else { nil }
    }
}

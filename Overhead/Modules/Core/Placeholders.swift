import Foundation
import Observation
import SwiftUI

/// Stand-ins for the real modules until they exist, switched from the temporary menu. They
/// drive shoulders, island and peeks with fake data.
@MainActor
@Observable
final class PlaceholderModule: NotchModule {
    let kind: FeatureKind
    var id: String { "placeholder.\(kind)" }
    let peekText: String
    let peekSymbol: String
    let peekTint: Color
    private let content: ShoulderContent
    private let clock: () -> TimeInterval

    var isOn = false { didSet { context?.changed() } }
    /// Music only: paused keeps the slot for two minutes.
    var isPaused = false {
        didSet {
            pausedSince = isPaused ? clock() : nil
            context?.changed()
        }
    }
    @ObservationIgnored private var context: ModuleContext?
    private var pausedSince: TimeInterval?

    init(
        kind: FeatureKind,
        content: ShoulderContent,
        peekText: String,
        peekSymbol: String,
        peekTint: Color = .secondary,
        clock: @escaping () -> TimeInterval
    ) {
        self.kind = kind
        self.content = content
        self.peekText = peekText
        self.peekSymbol = peekSymbol
        self.peekTint = peekTint
        self.clock = clock
    }

    func attach(_ context: ModuleContext) { self.context = context }

    var liveItems: [LiveItem] {
        guard isOn else { return [] }
        return [LiveItem(
            feature: LiveFeature(kind: kind, pausedSince: pausedSince),
            shoulder: shoulder,
            peek: PeekItem(key: "live.\(kind)", text: peekText, symbol: peekSymbol, tint: peekTint),
            action: shoulderAction
        )]
    }

    var shoulder: ShoulderContent {
        var content = self.content
        if kind == .nowPlaying, isPaused { content.trail = .symbol("pause.fill") }
        return content
    }

    /// Music only: play/pause, revealed on hover. Always the pause symbol, never a play
    /// triangle.
    var shoulderAction: ShoulderAction? {
        guard kind == .nowPlaying else { return nil }
        return ShoulderAction(symbol: "pause.fill", label: isPaused ? "Play" : "Pause") { [weak self] in
            self?.isPaused.toggle()
        }
    }
}

@MainActor
final class Placeholders {
    let agent: PlaceholderModule
    let alert: PlaceholderModule
    let timer: PlaceholderModule
    let music: PlaceholderModule
    let host: ModuleHost

    /// `modules` are the real ones (the registry); the placeholders join them in one host.
    init(
        controller: PanelController, clock: @escaping () -> TimeInterval, modules: [any NotchModule] = [],
        settings: SettingsStore = SettingsStore(backend: InMemorySettingsBackend())
    ) {
        agent = PlaceholderModule(
            kind: .agentApproval,
            content: ShoulderContent(lead: .symbol("terminal.fill"), trail: nil, tint: .blue),
            peekText: "Claude wants to run a command",
            peekSymbol: "terminal.fill",
            peekTint: .blue,
            clock: clock
        )
        alert = PlaceholderModule(
            kind: .systemAlert,
            content: ShoulderContent(lead: .symbol("cpu"), trail: .value("95%"), tint: .orange, alertDot: true),
            peekText: "CPU at 95% for 2 minutes",
            peekSymbol: "exclamationmark.triangle.fill",
            peekTint: .orange,
            clock: clock
        )
        timer = PlaceholderModule(
            kind: .timer,
            content: ShoulderContent(lead: .symbol("timer"), trail: .value("24:59")),
            peekText: "Timer started",
            peekSymbol: "timer",
            clock: clock
        )
        music = PlaceholderModule(
            kind: .nowPlaying,
            content: ShoulderContent(lead: .artwork(), trail: .waveform(), compactShowsValue: false),
            peekText: "Now playing",
            peekSymbol: "music.note",
            clock: clock
        )
        host = ModuleHost(modules + [agent, alert, timer, music], controller: controller, settings: settings, clock: clock)
    }
}

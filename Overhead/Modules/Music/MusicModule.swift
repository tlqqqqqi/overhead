import AppKit
import SwiftUI

/// Music: whatever the Mac is playing, in any app. Its Home widget shows the track with
/// controls and an output-device switch; the closed notch shows artwork and sound bars, with
/// play/pause on hover. No tab.
@MainActor
final class MusicModule: NotchModule {
    let id = "music"
    static let widgetWidth: CGFloat = 275
    /// Nothing playing: the player icons sit under the text, leaving Home room for more.
    static let emptyWidth: CGFloat = 170

    let model: MusicModel
    /// The players the empty widget offers to open.
    let shortcuts: PlayerShortcutsModel
    private var context: ModuleContext?
    private var isRunning = false
    private var settingsObservation: SettingsObservation?

    static let nowPlayingNotice = Notice(id: "music.nowPlaying", title: "Now playing in the shoulders",
                                         defaultOn: true, kind: .live)
    static let trackChangedNotice = Notice(id: "music.trackChanged", title: "Peek when the track changes",
                                           defaultOn: true, kind: .peek)
    var notices: [Notice] { [Self.nowPlayingNotice, Self.trackChangedNotice] }

    /// Whether the notch tints the sound bars and pause symbol with the album's colour; in
    /// Settings, on by default.
    static let artworkTintKey = "music.artworkTint"
    var usesArtworkTint: Bool {
        get { context?.settings.bool(Self.artworkTintKey) ?? true }
        set { context?.settings.set(Self.artworkTintKey, .bool(newValue)) }
    }

    convenience init() {
        self.init(
            // Spotify's own notices correct the system's stale record of it.
            // QuickTime Player never reports to the system record, so its scripting adds it.
            source: QuickTimeAwareSource(
                inner: SpotifyAwareSource(inner: AdapterSource.bundled(), notices: DistributedSpotifyNotices())
            ),
            outputs: CoreAudioOutputs(),
            artwork: ArtworkResolver(),
            shortcuts: PlayerShortcutsModel()
        )
    }

    /// Tests pass fakes; no cover lookup unless one is given, and shortcuts over a workspace
    /// with no players unless given.
    init(
        source: NowPlayingSource,
        outputs: AudioOutputs,
        artwork: ArtworkResolving? = nil,
        shortcuts: PlayerShortcutsModel? = nil
    ) {
        model = MusicModel(source: source, outputs: outputs, artwork: artwork)
        self.shortcuts = shortcuts ?? PlayerShortcutsModel(
            workspace: NoPlayersWorkspace(), home: URL(filePath: "/nonexistent")
        )
    }

    func attach(_ context: ModuleContext) {
        self.context = context
        model.now = context.now
        model.onLiveChange = { [weak context] in context?.changed() }
        model.onPeek = { [weak context] in context?.peek($0) }
        start()
        var tinted = usesArtworkTint
        settingsObservation = context.settings.observe { [weak self] _ in
            guard let self, self.usesArtworkTint != tinted else { return }
            tinted = self.usesArtworkTint
            self.context?.changed()
        }
    }

    /// Not in use (no Home widget, both notices off): the now-playing source stops. Resuming
    /// starts it again; its first report is a silent baseline.
    func usageChanged(_ inUse: Bool) {
        if inUse { start() } else { stop() }
    }

    private func start() {
        guard !isRunning else { return }
        isRunning = true
        model.start()
    }

    private func stop() {
        guard isRunning else { return }
        isRunning = false
        model.stop()
    }

    var settingsContent: AnyView? { AnyView(MusicSettingsView(module: self)) }

    func visibilityChanged(_ visibility: ModuleVisibility) {
        model.visibilityChanged(visibility)
    }

    var widgets: [ModuleWidget] {
        let width = model.live == nil ? Self.emptyWidth : Self.widgetWidth
        return [ModuleWidget(id: id, title: "Music", width: width) { [model, shortcuts] in
            AnyView(MusicWidget(model: model, shortcuts: shortcuts))
        }]
    }

    var liveItems: [LiveItem] {
        guard let live = model.live else { return [] }
        return [LiveItem(
            feature: LiveFeature(kind: .nowPlaying, pausedSince: live.isPlaying ? nil : live.pausedSince),
            shoulder: ShoulderContent(
                lead: .artwork(model.artwork.map(ArtworkImage.init)),
                // Generated bars only, no audio capture. They stop when
                // playback pauses.
                trail: live.isPlaying ? .waveform() : .symbol("pause.fill"),
                tint: usesArtworkTint ? model.tint : Palette.music,
                compactShowsValue: false
            ),
            // Play when paused, pause when playing, like the timer.
            action: ShoulderAction(
                symbol: live.isPlaying ? "pause.fill" : "play.fill",
                label: live.isPlaying ? "Pause" : "Play"
            ) { [weak model] in
                model?.togglePlayPause()
            },
            notice: Self.nowPlayingNotice.id
        )]
    }
}

/// A workspace with nothing installed, for modules built without real shortcuts.
@MainActor
private final class NoPlayersWorkspace: PlayerWorkspace {
    func fileExists(_ url: URL) -> Bool { false }
    func contents(of directory: URL) -> [URL] { [] }
    func icon(forFile path: String) -> NSImage { NSImage() }
    func openApplication(at url: URL) {}
    func open(_ url: URL) {}
}

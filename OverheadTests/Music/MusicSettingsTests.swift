import Foundation
import SwiftUI
import Testing
@testable import Overhead

/// Music in Settings: the shoulders and the track-change peek are notices; not in use
/// stops the now-playing source, and resuming takes the first report as a silent baseline; the
/// artwork tint in the notch is a value in Settings.
@MainActor
struct MusicSettingsTests {
    private static var modules: [MusicModule] = []

    private func make(_ shell: SettingsRecorder = SettingsRecorder()) -> (MusicModule, FakeNowPlayingSource, SettingsRecorder) {
        let source = FakeNowPlayingSource()
        let module = MusicModule(source: source, outputs: FakeAudioOutputs())
        Self.modules.append(module)
        module.attach(shell.context)
        module.usageChanged(true)
        return (module, source, shell)
    }

    @Test func itDeclaresTheShouldersAndTheTrackPeek() {
        let (module, _, _) = make()
        #expect(module.notices.map(\.id) == ["music.nowPlaying", "music.trackChanged"])
        #expect(module.notices.map(\.kind) == [.live, .peek])
        #expect(module.notices.allSatisfy { $0.defaultOn })
    }

    @Test func theLiveItemAndThePeekCarryTheirNotices() {
        let (module, source, shell) = make()
        source.emit(.update(track("One")))
        source.emit(.update(track("Two")))
        #expect(module.liveItems.first?.notice == "music.nowPlaying")
        #expect(shell.peeks.map(\.notice) == ["music.trackChanged"])
    }

    @Test func notInUseStopsTheSourceAndClearsTheTrack() {
        let (module, source, _) = make()
        source.emit(.update(track("One")))
        module.usageChanged(false)
        module.usageChanged(false)
        #expect(source.stops == 1)
        #expect(module.liveItems.isEmpty)
    }

    @Test func resumingDoesNotPeekTheTrackAlreadyPlaying() {
        let (module, source, shell) = make()
        source.emit(.update(track("One")))
        module.usageChanged(false)
        module.usageChanged(true)
        module.usageChanged(true)
        #expect(source.starts == 2)
        source.emit(.update(track("Two")))
        #expect(shell.peeks.isEmpty, "the first report after resuming is the baseline")
        source.emit(.update(track("Three")))
        #expect(shell.peeks.map(\.text) == ["Three - Band"])
    }

    @Test func theArtworkTintReadsAndWritesThroughTheStore() {
        let (module, source, shell) = make()
        #expect(module.usesArtworkTint)
        module.usesArtworkTint = false
        #expect(shell.settings.bool(MusicModule.artworkTintKey) == false)
        source.emit(.update(track("One")))
        #expect(module.liveItems.first?.shoulder.tint == Palette.music)
        let before = shell.changes
        shell.settings.set(MusicModule.artworkTintKey, nil)
        #expect(module.usesArtworkTint)
        #expect(shell.changes > before, "the shoulders are read again")
    }

    @Test func itHasASettingsPage() {
        #expect(make().0.settingsContent != nil)
    }
}

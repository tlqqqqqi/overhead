import Foundation
import SwiftUI
import Testing
@testable import Overhead

@MainActor
final class FakeNowPlayingSource: NowPlayingSource {
    private(set) var starts = 0
    private(set) var stops = 0
    private(set) var commands: [NowPlayingCommand] = []
    private var handler: (@MainActor (SourceEvent) -> Void)?

    func start(_ handler: @escaping @MainActor (SourceEvent) -> Void) {
        starts += 1
        self.handler = handler
    }

    func stop() {
        stops += 1
        handler = nil
    }

    func send(_ command: NowPlayingCommand) { commands.append(command) }

    private(set) var refreshes = 0
    func refresh() { refreshes += 1 }

    private(set) var watchedClosely = false
    func watchClosely(_ on: Bool) { watchedClosely = on }

    func emit(_ event: SourceEvent) { handler?(event) }
}

/// What the module asked of the shell.
@MainActor
final class ContextSpy {
    var now: TimeInterval = 1000
    private(set) var changes = 0
    private(set) var peeks: [PeekItem] = []

    lazy var context = ModuleContext(
        now: { self.now },
        changed: { self.changes += 1 },
        peek: { self.peeks.append($0) },
        showSection: { _ in },
        holdOpen: { _, _ in }
    )
}

func track(
    _ title: String = "Song A",
    artist: String? = "Band",
    playing: Bool = true,
    shuffle: NowPlaying.Shuffle = .off,
    elapsed: TimeInterval? = nil
) -> NowPlaying {
    NowPlaying(
        title: title, artist: artist, album: "Record", bundleIdentifier: "com.example.player",
        elapsed: elapsed, isPlaying: playing, shuffle: shuffle
    )
}

@MainActor
struct MusicModuleTests {
    /// The source holds the model weakly, as the registry holds the module in the app; tests
    /// that drop the module keep it alive here.
    private static var modules: [MusicModule] = []

    private func make() -> (MusicModule, FakeNowPlayingSource, ContextSpy) {
        let source = FakeNowPlayingSource()
        let module = MusicModule(source: source, outputs: FakeAudioOutputs())
        Self.modules.append(module)
        let spy = ContextSpy()
        module.attach(spy.context)
        return (module, source, spy)
    }

    @Test func keepsItsIdAndHasNoTab() {
        let module = MusicModule(source: FakeNowPlayingSource(), outputs: FakeAudioOutputs())
        #expect(module.id == "music")
        #expect(module.section == nil)
    }

    @Test func attachStartsTheSource() {
        let (_, source, _) = make()
        #expect(source.starts == 1)
    }

    @Test func theWidgetIsOnHomeInEveryState() {
        let (module, source, _) = make()
        #expect(module.widgets.map(\.id) == ["music"])
        source.emit(.update(nil))
        #expect(module.widgets.map(\.id) == ["music"])
        source.emit(.update(track()))
        #expect(module.widgets.map(\.id) == ["music"])
        source.emit(.failed(.stopped(status: 1)))
        #expect(module.widgets.map(\.id) == ["music"])
    }

    /// with nothing playing the icons sit under the text, so the widget takes
    /// less of Home and leaves room for tasks or the calendar.
    @Test func nothingPlayingNarrowsTheWidget() {
        let (module, source, _) = make()
        source.emit(.update(nil))
        #expect(module.widgets.first?.width == MusicModule.emptyWidth)
        #expect(MusicModule.emptyWidth < MusicModule.widgetWidth)
        source.emit(.update(track()))
        #expect(module.widgets.first?.width == MusicModule.widgetWidth)
    }

    /// a player that refuses next or previous gets those buttons greyed, for
    /// as long as it is the player.
    @Test func aRefusedCommandIsGreyedUntilAnotherPlayerTakesOver() {
        let (module, source, _) = make()
        source.emit(.update(track()))
        #expect(module.model.supports(.next))
        source.emit(.unsupported(.next))
        #expect(!module.model.supports(.next))
        #expect(module.model.supports(.previous))
        // The next video in the same player keeps it greyed.
        var other = track()
        other.title = "Another video"
        source.emit(.update(other))
        #expect(!module.model.supports(.next))
        // Another app takes over.
        var spotify = track()
        spotify.bundleIdentifier = "com.spotify.client"
        source.emit(.update(spotify))
        #expect(module.model.supports(.next))
    }

    @Test func aPlayerThatListsItsCommandsGreysTheOthersAtOnce() {
        let (module, source, _) = make()
        var youtube = track()
        youtube.supportedCommands = [0, 1, 2]
        source.emit(.update(youtube))
        #expect(module.model.supports(.play))
        #expect(!module.model.supports(.next))
        #expect(!module.model.supports(.previous))
        #expect(!module.model.supports(.setShuffle(true)))
        var spotify = track()
        spotify.bundleIdentifier = "com.spotify.client"
        spotify.supportedCommands = [0, 1, 4, 5]
        source.emit(.update(spotify))
        #expect(module.model.supports(.next))
        #expect(!module.model.supports(.setShuffle(true)))
        // No list: everything is offered until refused.
        source.emit(.update(track()))
        #expect(module.model.supports(.next))
        #expect(module.model.supports(.setShuffle(false)))
    }

    @Test func nothingPlayingHasNoLiveItem() {
        let (module, source, _) = make()
        #expect(module.liveItems.isEmpty)
        source.emit(.update(nil))
        #expect(module.liveItems.isEmpty)
        #expect(module.model.status == .ready)
    }

    @Test func playingShowsArtworkAndBarsWithAPauseAction() throws {
        let (module, source, spy) = make()
        source.emit(.update(track()))
        let item = try #require(module.liveItems.first)
        #expect(module.liveItems.count == 1)
        #expect(item.feature == LiveFeature(kind: .nowPlaying, pausedSince: nil))
        #expect(item.shoulder == ShoulderContent(
            lead: .artwork(nil), trail: .waveform(), tint: Palette.music, compactShowsValue: false
        ))
        #expect(item.peek == nil)
        #expect(item.action?.symbol == "pause.fill")
        #expect(item.action?.label == "Pause")
        #expect(spy.changes == 1)
    }

    @Test func pausedCarriesTheMomentItPausedAndStopsTheBars() throws {
        let (module, source, spy) = make()
        source.emit(.update(track()))
        spy.now = 1010
        source.emit(.update(track(playing: false)))
        let item = try #require(module.liveItems.first)
        #expect(item.feature.pausedSince == 1010)
        #expect(item.shoulder.trail == .symbol("pause.fill"))
        // Play when paused, pause when playing, like the timer.
        #expect(item.action?.symbol == "play.fill")
        #expect(item.action?.label == "Play")

        spy.now = 1050
        source.emit(.update(track(playing: false, elapsed: 3)))
        #expect(module.liveItems.first?.feature.pausedSince == 1010)

        source.emit(.update(track(playing: true)))
        #expect(module.liveItems.first?.feature.pausedSince == nil)
    }

    @Test func pausedOnFirstSightIsPausedFromThen() {
        let (module, source, spy) = make()
        spy.now = 1200
        source.emit(.update(track(playing: false)))
        #expect(module.liveItems.first?.feature.pausedSince == 1200)
    }

    @Test func theHoverActionTogglesPlayback() throws {
        let (module, source, _) = make()
        source.emit(.update(track()))
        let action = try #require(module.liveItems.first?.action)
        action.perform()
        #expect(source.commands == [.pause])
    }

    @Test func quittingThePlayerClearsTheLiveItem() {
        let (module, source, spy) = make()
        source.emit(.update(track()))
        source.emit(.update(nil))
        #expect(module.liveItems.isEmpty)
        #expect(spy.changes == 2)
    }

    @Test func anUpdateThatChangesNothingLiveDoesNotDisturbTheShell() {
        let (_, source, spy) = make()
        source.emit(.update(track(elapsed: 1)))
        source.emit(.update(track(elapsed: 2)))
        #expect(spy.changes == 1)
    }

    @Test func aTrackChangeWhilePlayingPeeksTitleAndArtistUnderOneKey() {
        let (_, source, spy) = make()
        source.emit(.update(track("Song A")))
        #expect(spy.peeks.isEmpty)
        source.emit(.update(track("Song B")))
        source.emit(.update(track("Song C", artist: nil)))
        #expect(spy.peeks == [
            PeekItem(key: "music.track", text: "Song B - Band", symbol: "music.note", notice: "music.trackChanged"),
            PeekItem(key: "music.track", text: "Song C", symbol: "music.note", notice: "music.trackChanged"),
        ])
    }

    @Test func aSkipWhileTheWidgetIsShownDoesNotPeek() {
        // Open wins over peek in the shell: a peek asked for while Home is open would wait for
        // the close and arrive late; the widget already shows the new track.
        let (module, source, spy) = make()
        source.emit(.update(track("Song A")))
        module.visibilityChanged(.glance)
        source.emit(.update(track("Song B")))
        #expect(spy.peeks.isEmpty)
        module.visibilityChanged(.hidden)
        source.emit(.update(track("Song C")))
        #expect(spy.peeks.map(\.text) == ["Song C - Band"])
    }

    @Test func pauseAndResumeOfTheSameTrackDoNotPeek() {
        let (_, source, spy) = make()
        source.emit(.update(track()))
        source.emit(.update(track(playing: false)))
        source.emit(.update(track(playing: true)))
        #expect(spy.peeks.isEmpty)
    }

    @Test func musicStartingFromNothingPeeks() {
        let (_, source, spy) = make()
        source.emit(.update(nil))
        source.emit(.update(track()))
        #expect(spy.peeks.map(\.text) == ["Song A - Band"])
    }

    @Test func aSkipPeeksAtOnceEvenIfThePlayerBrieflyReportsPaused() {
        // Players can report the new track before they report playing again; waiting for the
        // second update made the peek late.
        let (_, source, spy) = make()
        source.emit(.update(track("Song A")))
        source.emit(.update(track("Song B", playing: false)))
        #expect(spy.peeks.map(\.text) == ["Song B - Band"])
        source.emit(.update(track("Song B", playing: true)))
        #expect(spy.peeks.count == 1)
    }

    @Test func aTrackChosenWhilePausedWaitsUntilItPlays() {
        let (_, source, spy) = make()
        source.emit(.update(track("Song A", playing: false)))
        source.emit(.update(track("Song B", playing: false)))
        #expect(spy.peeks.isEmpty)
        source.emit(.update(track("Song B", playing: true)))
        #expect(spy.peeks.map(\.text) == ["Song B - Band"])
    }

    @Test func aFailedSourceShowsNoLiveItem() {
        let (module, source, _) = make()
        source.emit(.update(track()))
        source.emit(.failed(.stopped(status: 1)))
        #expect(module.liveItems.isEmpty)
        #expect(module.model.status == .failed(.stopped(status: 1)))
    }

    @Test func showingTheWidgetRetriesAFailedSource() {
        let (module, source, _) = make()
        source.emit(.failed(.stopped(status: 1)))
        module.visibilityChanged(.hidden)
        #expect(source.starts == 1)
        module.visibilityChanged(.glance)
        #expect(source.starts == 2)
        #expect(module.model.status == .loading)
    }

    @Test func aHealthySourceIsNotRestartedByVisibility() {
        let (module, source, _) = make()
        source.emit(.update(track()))
        module.visibilityChanged(.glance)
        module.visibilityChanged(.hidden)
        module.visibilityChanged(.glance)
        #expect(source.starts == 1)
    }

    @Test func aMissingAdapterIsNotRetried() {
        let (module, source, _) = make()
        source.emit(.failed(.unavailable))
        module.visibilityChanged(.glance)
        #expect(source.starts == 1)
    }

    @Test func retryRestartsTheSource() {
        let (module, source, _) = make()
        source.emit(.failed(.couldNotLaunch))
        module.model.retry()
        #expect(source.starts == 2)
        #expect(source.stops >= 1)
    }
}

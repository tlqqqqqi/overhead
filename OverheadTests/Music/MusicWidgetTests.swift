import Foundation
import Testing
@testable import Overhead

@MainActor
struct MusicWidgetTests {
    private static var models: [MusicModel] = []

    private func make() -> (MusicModel, FakeNowPlayingSource) {
        let source = FakeNowPlayingSource()
        let model = MusicModel(source: source, outputs: FakeAudioOutputs())
        Self.models.append(model)
        model.start()
        return (model, source)
    }

    // MARK: Controls

    @Test func transportControlsSendTheirCommands() {
        let (model, source) = make()
        source.emit(.update(track()))
        model.previous()
        model.togglePlayPause()
        model.next()
        #expect(source.commands == [.previous, .pause, .next])
    }

    @Test func shuffleTurnsOnWhenOffOrUnknownAndOffWhenOn() {
        let (model, source) = make()
        source.emit(.update(track(shuffle: .off)))
        model.toggleShuffle()
        source.emit(.update(track(shuffle: .unknown)))
        model.toggleShuffle()
        source.emit(.update(track(shuffle: .tracks)))
        model.toggleShuffle()
        source.emit(.update(track(shuffle: .albums)))
        model.toggleShuffle()
        #expect(source.commands == [.setShuffle(true), .setShuffle(true), .setShuffle(false), .setShuffle(false)])
    }

    // MARK: States

    @Test func beforeTheFirstReportItIsLoading() {
        let (model, _) = make()
        #expect(MusicWidget.State(model) == .loading)
    }

    @Test func nothingPlayingSaysSo() {
        let (model, source) = make()
        source.emit(.update(nil))
        #expect(MusicWidget.State(model) == .empty)
    }

    @Test func aTrackShowsPlayingOrPaused() {
        let (model, source) = make()
        source.emit(.update(track()))
        #expect(MusicWidget.State(model) == .track(isPlaying: true))
        source.emit(.update(track(playing: false)))
        #expect(MusicWidget.State(model) == .track(isPlaying: false))
    }

    @Test func aBrokenSourceOffersRetry() {
        let (model, source) = make()
        source.emit(.failed(.stopped(status: 1)))
        #expect(MusicWidget.State(model) == .failed(reason: "Music source stopped", canRetry: true))
        source.emit(.failed(.couldNotLaunch))
        #expect(MusicWidget.State(model) == .failed(reason: "Music source could not start", canRetry: true))
    }

    @Test func aMissingSourceCannotBeRetried() {
        let (model, source) = make()
        source.emit(.failed(.unavailable))
        #expect(MusicWidget.State(model) == .failed(reason: "Music source not installed", canRetry: false))
    }

    @Test func theDeviceListReplacesTheControls() {
        let (model, source) = make()
        source.emit(.update(track()))
        model.showDevices()
        #expect(MusicWidget.State(model) == .devices)
    }
}

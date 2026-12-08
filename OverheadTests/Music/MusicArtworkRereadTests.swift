import AppKit
import Foundation
import Testing
@testable import Overhead

/// Players often send a new track's artwork a moment after its title, or drop it from a later
/// update of the same track. A new track without a usable cover is read again a few times; the
/// cover shown for a track stays until the track changes; bytes that do not decode are no cover.
@MainActor
struct MusicArtworkRereadTests {
    @MainActor
    private final class Harness {
        let source = FakeNowPlayingSource()
        let resolver = FakeArtworkResolver()
        let model: MusicModel
        var now: TimeInterval = 0
        var timers: [(at: TimeInterval, fire: @MainActor () -> Void)] = []

        init(resolver withResolver: Bool = false) {
            model = MusicModel(
                source: source, outputs: FakeAudioOutputs(), artwork: withResolver ? resolver : nil
            )
            model.now = { [unowned self] in self.now }
            model.after = { [unowned self] delay, fire in self.timers.append((self.now + delay, fire)) }
            model.start()
        }

        var delays: [TimeInterval] { timers.map { $0.at - now } }

        func advance(to t: TimeInterval) {
            now = t
            let due = timers.filter { $0.at <= t + 1e-9 }
            timers.removeAll { $0.at <= t + 1e-9 }
            due.forEach { $0.fire() }
        }
    }

    private func withCover(_ track: NowPlaying, _ data: Data) -> NowPlaying {
        var track = track
        track.artwork = data
        return track
    }

    private let red = pngData(red: 0.9, green: 0.1, blue: 0.1)

    @Test func aNewTrackWithoutArtworkIsReadAgainFourTimes() {
        let h = Harness()
        h.source.emit(.update(track("Song A")))
        #expect(h.delays == MusicModel.artworkRereads)
        #expect(MusicModel.artworkRereads == [0.4, 0.8, 1.2, 1.6])
        h.advance(to: 2)
        #expect(h.source.refreshes == 4)
    }

    @Test func artworkFromAReadStopsTheRest() {
        let h = Harness()
        h.source.emit(.update(track("Song A")))
        h.advance(to: 0.4)
        #expect(h.source.refreshes == 1)
        h.source.emit(.update(withCover(track("Song A"), red)))
        #expect(h.model.artwork != nil)
        h.advance(to: 2)
        #expect(h.source.refreshes == 1)
    }

    @Test func aTrackChangeAbandonsTheOldTracksReads() {
        let h = Harness()
        h.source.emit(.update(track("Song A")))
        h.source.emit(.update(withCover(track("Song B"), red)))
        h.advance(to: 2)
        #expect(h.source.refreshes == 0)
    }

    @Test func aTrackWithArtworkIsNotReadAgain() {
        let h = Harness()
        h.source.emit(.update(withCover(track("Song A"), red)))
        #expect(h.timers.isEmpty)
    }

    @Test func aSameTrackUpdateWithoutArtworkKeepsTheCover() {
        let h = Harness()
        h.source.emit(.update(withCover(track("Song A"), red)))
        let shown = h.model.artwork
        h.source.emit(.update(track("Song A", playing: false)))
        #expect(h.model.artwork != nil)
        #expect(h.model.artwork === shown)
        #expect(h.timers.isEmpty)
    }

    @Test func artworkThatDoesNotDecodeIsNoCoverAndIsLookedUp() async {
        let h = Harness(resolver: true)
        h.source.emit(.update(withCover(track("Song A"), Data("not an image".utf8))))
        #expect(h.model.artwork == nil)
        #expect(h.delays == MusicModel.artworkRereads)
        await settle { !h.resolver.calls.isEmpty }
        #expect(h.resolver.calls.map(\.title) == ["Song A"])
    }

    @Test func aLookedUpCoverIsKeptAcrossSameTrackUpdates() async {
        let h = Harness(resolver: true)
        h.source.emit(.update(track("Song A")))
        await settle { !h.resolver.calls.isEmpty }
        h.resolver.finish("Song A", with: pngData(red: 0.1, green: 0.2, blue: 0.9))
        await h.model.lookupTask?.value
        #expect(h.model.artwork != nil)
        h.source.emit(.update(track("Song A", elapsed: 30)))
        #expect(h.model.artwork != nil)
        #expect(h.resolver.calls.count == 1)
    }

    @Test func thePlayersArtworkReplacesALookedUpCover() async {
        let h = Harness(resolver: true)
        h.source.emit(.update(track("Song A")))
        await settle { !h.resolver.calls.isEmpty }
        h.resolver.finish("Song A", with: pngData(red: 0.1, green: 0.2, blue: 0.9))
        await h.model.lookupTask?.value
        let looked = h.model.artwork
        h.source.emit(.update(withCover(track("Song A"), red)))
        #expect(h.model.artwork != nil)
        #expect(h.model.artwork !== looked)
    }
}

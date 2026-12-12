import AppKit
import SwiftUI
import Testing
@testable import Overhead

/// A resolver the test answers by hand, per title.
@MainActor
final class FakeArtworkResolver: ArtworkResolving {
    private(set) var calls: [(artist: String, title: String, album: String?)] = []
    private var pending: [String: CheckedContinuation<Data?, Never>] = [:]

    func cover(artist: String, title: String, album: String?) async -> Data? {
        calls.append((artist, title, album))
        return await withCheckedContinuation { pending[title] = $0 }
    }

    func finish(_ title: String, with data: Data?) {
        pending.removeValue(forKey: title)?.resume(returning: data)
    }
}

/// Lets queued main-actor tasks run until the condition holds (or gives up).
@MainActor
func settle(until condition: () -> Bool) async {
    for _ in 0..<200 where !condition() {
        await Task.yield()
    }
}

/// A solid-colour PNG.
func pngData(red: Double, green: Double, blue: Double, size: Int = 8) -> Data {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8, samplesPerPixel: 4,
        hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
    )!
    let color = NSColor(deviceRed: red, green: green, blue: blue, alpha: 1)
    for x in 0..<size { for y in 0..<size { rep.setColor(color, atX: x, y: y) } }
    return rep.representation(using: .png, properties: [:])!
}

@MainActor
struct MusicArtworkTests {
    private static var keep: [AnyObject] = []

    private func make() -> (MusicModule, FakeNowPlayingSource, FakeArtworkResolver, ContextSpy) {
        let source = FakeNowPlayingSource()
        let resolver = FakeArtworkResolver()
        let module = MusicModule(source: source, outputs: FakeAudioOutputs(), artwork: resolver)
        let spy = ContextSpy()
        Self.keep.append(module)
        module.attach(spy.context)
        return (module, source, resolver, spy)
    }

    private func withCover(_ track: NowPlaying, _ data: Data) -> NowPlaying {
        var track = track
        track.artwork = data
        return track
    }

    @Test func thePlayersOwnArtworkIsUsedWithoutALookup() throws {
        let (module, source, resolver, _) = make()
        source.emit(.update(withCover(track(), pngData(red: 0.9, green: 0.1, blue: 0.1))))
        #expect(module.model.artwork != nil)
        #expect(resolver.calls.isEmpty)
        guard case .artwork(let art?)? = module.liveItems.first?.shoulder.lead else {
            Issue.record("expected the cover in the shoulder")
            return
        }
        #expect(art.image === module.model.artwork)
    }

    /// Audit: a QuickTime video's filename went to the iTunes search as a song title. A local
    /// video is never looked up online; its frame is its cover.
    @Test func aQuickTimeVideoIsNeverLookedUpOnline() async {
        let (_, source, resolver, _) = make()
        let video = QuickTimeAwareSource.track(
            from: QuickTimeState(name: "private-meeting.mov", isPlaying: true, currentTime: 1, duration: 60, path: "/tmp/private-meeting.mov"),
            at: Date(), artwork: nil
        )
        source.emit(.update(video))
        await settle(until: { !resolver.calls.isEmpty })
        #expect(resolver.calls.isEmpty)
    }

    @Test func withoutPlayerArtworkTheCoverIsLookedUpByArtistTitleAndAlbum() async throws {
        let (module, source, resolver, spy) = make()
        source.emit(.update(track("Song A")))
        #expect(module.model.artwork == nil)
        await settle { !resolver.calls.isEmpty }
        #expect(resolver.calls.map(\.title) == ["Song A"])
        #expect(resolver.calls.first?.artist == "Band")
        #expect(resolver.calls.first?.album == "Record")
        let changesBefore = spy.changes

        resolver.finish("Song A", with: pngData(red: 0.1, green: 0.2, blue: 0.9))
        await module.model.lookupTask?.value
        #expect(module.model.artwork != nil)
        #expect(spy.changes == changesBefore + 1)
        guard case .artwork(let art?)? = module.liveItems.first?.shoulder.lead else {
            Issue.record("expected the cover in the shoulder")
            return
        }
        #expect(art.image === module.model.artwork)
    }

    @Test func updatesOfTheSameTrackDoNotLookUpAgain() async {
        let (_, source, resolver, _) = make()
        source.emit(.update(track()))
        source.emit(.update(track(playing: false)))
        source.emit(.update(track(playing: true, elapsed: 4)))
        await settle { resolver.calls.count > 1 }
        #expect(resolver.calls.count == 1)
    }

    @Test func aTrackChangeCancelsTheLookupAndIgnoresItsLateAnswer() async {
        let (module, source, resolver, _) = make()
        source.emit(.update(track("Song A")))
        let first = module.model.lookupTask
        source.emit(.update(track("Song B")))
        #expect(first?.isCancelled == true)
        resolver.finish("Song A", with: pngData(red: 1, green: 0, blue: 0))
        await first?.value
        #expect(module.model.artwork == nil)

        await settle { resolver.calls.contains { $0.title == "Song B" } }
        resolver.finish("Song B", with: pngData(red: 0, green: 1, blue: 0))
        await module.model.lookupTask?.value
        #expect(module.model.artwork != nil)
    }

    @Test func aNewTrackDropsTheOldCover() {
        let (module, source, _, _) = make()
        source.emit(.update(withCover(track("Song A"), pngData(red: 1, green: 0, blue: 0))))
        source.emit(.update(track("Song B")))
        #expect(module.model.artwork == nil)
    }

    @Test func withoutAnArtistNothingIsLookedUp() async {
        let (_, source, resolver, _) = make()
        source.emit(.update(track(artist: nil)))
        await settle { !resolver.calls.isEmpty }
        #expect(resolver.calls.isEmpty)
    }

    @Test func theTintFollowsTheCoverElseTheMusicHue() async {
        let (module, source, _, _) = make()
        source.emit(.update(track()))
        #expect(module.model.tint == Palette.music)
        source.emit(.update(withCover(track(), pngData(red: 0.1, green: 0.8, blue: 0.2))))
        #expect(module.model.tint != Palette.music)
        #expect(module.liveItems.first?.shoulder.tint == module.model.tint)
        source.emit(.update(withCover(track(), pngData(red: 0.5, green: 0.5, blue: 0.5))))
        #expect(module.model.tint == Palette.music)
    }
}

struct ArtworkTintTests {
    private typealias RGB = ArtworkTint.RGB

    @Test func theDominantColourfulHueWins() throws {
        let pixels = Array(repeating: RGB(r: 0.9, g: 0.1, b: 0.1), count: 60)
            + Array(repeating: RGB(r: 0.1, g: 0.2, b: 0.9), count: 30)
            + Array(repeating: RGB(r: 0.5, g: 0.5, b: 0.5), count: 100)
        let tint = try #require(ArtworkTint.dominant(pixels))
        #expect(tint.r > 0.7 && tint.g < 0.4 && tint.b < 0.4)
    }

    @Test func aGrayCoverHasNoTint() {
        let pixels = Array(repeating: RGB(r: 0.3, g: 0.3, b: 0.3), count: 50)
            + Array(repeating: RGB(r: 0.9, g: 0.9, b: 0.9), count: 50)
        #expect(ArtworkTint.dominant(pixels) == nil)
    }

    @Test func aDarkTintIsLiftedUntilItReadsOnBlack() {
        let navy = RGB(r: 0.05, g: 0.05, b: 0.35)
        #expect(ArtworkTint.contrastOnBlack(navy) < 4.5)
        let readable = ArtworkTint.readable(navy)
        #expect(ArtworkTint.contrastOnBlack(readable) >= 4.5)
        // Still blue.
        #expect(readable.b > readable.r && readable.b > readable.g)
    }

    @Test func aReadableTintIsKept() {
        let pink = RGB(r: 1, g: 0.4, b: 0.6)
        #expect(ArtworkTint.readable(pink) == pink)
    }

    @Test func anImageGivesATint() throws {
        let image = try #require(NSImage(data: pngData(red: 0.9, green: 0.5, blue: 0.1)))
        let tint = try #require(ArtworkTint.rgb(of: image))
        #expect(tint.r > tint.g && tint.g > tint.b)
    }
}

import Foundation
import Testing
@testable import Overhead

/// A change made in the player shows in the notch within about
/// half a second, and an older title never replaces a newer one.
@MainActor
struct MusicFreshnessTests {
    private func make() -> (MusicModel, FakeNowPlayingSource) {
        let source = FakeNowPlayingSource()
        let model = MusicModel(source: source, outputs: FakeAudioOutputs())
        model.after = { _, _ in }
        model.start()
        return (model, source)
    }

    @Test func thePlayerIsWatchedCloselyOnlyWhileTheWidgetIsOnScreen() {
        let (model, source) = make()
        #expect(!source.watchedClosely)
        model.visibilityChanged(.glance)
        #expect(source.watchedClosely)
        model.visibilityChanged(.full)
        #expect(source.watchedClosely)
        model.visibilityChanged(.hidden)
        #expect(!source.watchedClosely)
    }

    /// A tap holds its play state against stale echoes, but a skip made in the player is a new
    /// track: it shows as the player reports it.
    @Test func aNewTrackEndsAHeldTap() {
        let (model, source) = make()
        var now: TimeInterval = 10
        model.now = { now }
        source.emit(.update(track("Song A", playing: true)))
        model.togglePlayPause()
        #expect(!model.isPlaying)
        now = 10.3
        source.emit(.update(track("Song B", playing: true)))
        #expect(model.track?.title == "Song B")
        #expect(model.isPlaying)
    }

    /// The model and the real adapter source together, the processes faked: a pause tapped on
    /// the shoulder while the stream is stuck on "playing" is confirmed by the read at 0.5 s,
    /// the stuck stream is restarted, and the notch never shows playing again.
    @Test func aPauseTapOnAStuckStreamIsConfirmedEndToEnd() throws {
        var processes: [FakeLineProcess] = []
        let scheduler = SchedulerSpy()
        let source = AdapterSource(
            script: URL(filePath: "/tmp/overhead-test/adapter.pl"),
            framework: URL(filePath: "/tmp/overhead-test/Adapter.framework"),
            fileExists: { _ in true },
            makeProcess: {
                let process = FakeLineProcess()
                processes.append(process)
                return process
            },
            scheduler: scheduler,
            clock: { 0 }
        )
        let model = MusicModel(source: source, outputs: FakeAudioOutputs())
        var timers: [(delay: TimeInterval, fire: @MainActor () -> Void)] = []
        model.after = { delay, fire in timers.append((delay, fire)) }
        var shown: [Bool] = []
        model.onLiveChange = { shown.append(model.isPlaying) }
        model.start()
        let stream = processes[0]
        stream.emit(#"{"type":"data","diff":false,"payload":{"title":"Song A","bundleIdentifier":"com.example.player","playing":true,"artworkData":"x"}}"#)
        // The follow-up read agrees.
        scheduler.fire(until: AdapterSource.followUpDelay)
        processes.last?.emit(#"{"title":"Song A","bundleIdentifier":"com.example.player","playing":true}"#)
        processes.last?.exit(.exited(0))
        shown.removeAll()

        model.togglePlayPause()
        #expect(processes.last?.arguments.suffix(2) == ["send", "1"])
        // The stream never sees the pause. The read at 0.5 s does.
        let confirm = try #require(timers.first { $0.delay == MusicModel.confirmReads[0] })
        confirm.fire()
        let read = try #require(processes.last)
        #expect(read.arguments.contains("get"))
        read.emit(#"{"title":"Song A","bundleIdentifier":"com.example.player","playing":false}"#)
        read.exit(.exited(0))
        #expect(stream.isTerminated)
        #expect(!model.isPlaying)
        // The restarted stream starts from the truth.
        processes.last?.emit(#"{"type":"data","diff":false,"payload":{"title":"Song A","bundleIdentifier":"com.example.player","playing":false}}"#)
        timers.filter { $0.delay == MusicModel.reconcileDelay }.forEach { $0.fire() }
        #expect(!model.isPlaying)
        #expect(!shown.contains(true))
    }
}

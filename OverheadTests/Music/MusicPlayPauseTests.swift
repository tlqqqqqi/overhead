import Foundation
import Testing
@testable import Overhead

/// The play/pause button shows play when paused and pause when playing. A tap sends the
/// explicit command its button shows (never a toggle, so a stale state cannot invert it), shows
/// the asked state at once and holds it for a short time against stale echoes; then the state
/// is read once more from the player to reconcile.
/// A track with a cover, so no artwork re-reads mix into the counts here.
private let cover = pngData(red: 0.9, green: 0.1, blue: 0.1)
private func covered(playing: Bool, elapsed: TimeInterval? = nil) -> NowPlaying {
    var playing = track(playing: playing, elapsed: elapsed)
    playing.artwork = cover
    return playing
}

@MainActor
struct MusicPlayPauseTests {
    @MainActor
    private final class Harness {
        let source = FakeNowPlayingSource()
        let model: MusicModel
        var now: TimeInterval = 500
        var timers: [(at: TimeInterval, delay: TimeInterval, fire: @MainActor () -> Void)] = []
        var changes = 0

        init() {
            model = MusicModel(source: source, outputs: FakeAudioOutputs())
            model.now = { [unowned self] in self.now }
            model.after = { [unowned self] delay, fire in self.timers.append((self.now + delay, delay, fire)) }
            model.onLiveChange = { [unowned self] in self.changes += 1 }
            model.start()
        }

        var widgetPlaying: Bool? {
            if case .track(let isPlaying) = MusicWidget.State(model) { return isPlaying }
            return nil
        }

        /// Moves the clock and fires the timers that are due.
        func advance(to t: TimeInterval) {
            now = t
            let due = timers.filter { $0.at <= t + 1e-9 }
            timers.removeAll { $0.at <= t + 1e-9 }
            due.forEach { $0.fire() }
        }
    }

    @Test func aTapOnPlaySendsPlayAndShowsPauseAtOnce() {
        let h = Harness()
        h.source.emit(.update(covered(playing: false)))
        h.model.togglePlayPause()
        #expect(h.source.commands == [.play])
        #expect(h.widgetPlaying == true)
        #expect(h.model.live?.isPlaying == true)
    }

    @Test func aTapOnPauseSendsPause() {
        let h = Harness()
        h.source.emit(.update(covered(playing: true)))
        h.model.togglePlayPause()
        #expect(h.source.commands == [.pause])
        #expect(h.widgetPlaying == false)
    }

    @Test func withoutATrackATapSendsNothing() {
        let h = Harness()
        h.source.emit(.update(nil))
        h.model.togglePlayPause()
        #expect(h.source.commands.isEmpty)
        #expect(h.source.refreshes == 0)
    }

    @Test func aStaleEchoDuringTheHoldDoesNotUndoTheTap() {
        // Track info (elapsed, artwork) can arrive before "playing" changes.
        let h = Harness()
        h.source.emit(.update(covered(playing: false)))
        h.model.togglePlayPause()
        h.advance(to: 501)
        h.source.emit(.update(covered(playing: false, elapsed: 5)))
        #expect(h.widgetPlaying == true)
    }

    @Test func anAgreeingUpdateEndsTheHoldEarly() {
        let h = Harness()
        h.source.emit(.update(covered(playing: false)))
        h.model.togglePlayPause()
        h.source.emit(.update(covered(playing: true)))
        // The player paused again on its own: that is the truth now, hold or not.
        h.advance(to: 500.5)
        h.source.emit(.update(covered(playing: false)))
        #expect(h.widgetPlaying == false)
    }

    @Test func afterTheHoldADisagreeingUpdateWins() {
        let h = Harness()
        h.source.emit(.update(covered(playing: false)))
        h.model.togglePlayPause()
        h.now = 500 + MusicModel.playHold + 0.01
        h.source.emit(.update(covered(playing: false, elapsed: 2)))
        #expect(h.widgetPlaying == false)
    }

    @Test func aTapIsConfirmedByReadsDuringTheHoldAndOnceAfterIt() {
        let h = Harness()
        h.source.emit(.update(covered(playing: false)))
        h.model.togglePlayPause()
        #expect(h.timers.map(\.delay).sorted() == MusicModel.confirmReads + [MusicModel.reconcileDelay])
        #expect(MusicModel.confirmReads.allSatisfy { $0 < MusicModel.playHold })
        #expect(MusicModel.reconcileDelay > MusicModel.playHold)
        h.advance(to: 500 + MusicModel.confirmReads[0])
        #expect(h.source.refreshes == 1)
        #expect(MusicModel.confirmReads[0] <= 0.5)
        h.advance(to: 500 + MusicModel.reconcileDelay)
        #expect(h.source.refreshes == MusicModel.confirmReads.count + 1)
    }

    /// A pause tap on the shoulder showed paused, then playing bars again,
    /// then paused only "after a while". The stream had not seen the pause (upstream keeps a
    /// play state until it is reset) and the player still answered "playing" for a moment; when
    /// the hold ended, the model dropped the tap at once and showed the stale "playing" until the
    /// 10 s probe. Now the tap shows until the player confirms it or a read after the hold
    /// answers.
    @Test func aPauseTapOnAStuckStreamNeverFlipsBackToPlaying() {
        let h = Harness()
        h.source.emit(.update(covered(playing: true)))
        h.model.togglePlayPause()
        var shown: [Bool] = []
        h.model.onLiveChange = { shown.append(h.model.isPlaying) }
        h.advance(to: 500 + MusicModel.confirmReads[0])
        // The player still says playing for a moment.
        h.source.emit(.update(covered(playing: true, elapsed: 3)))
        h.advance(to: 500 + MusicModel.reconcileDelay)
        // The hold is over, but the read after it has not answered yet.
        #expect(h.widgetPlaying == false)
        h.source.emit(.update(covered(playing: false)))
        #expect(h.widgetPlaying == false)
        #expect(!shown.contains(true))
    }

    /// Again: with YouTube in Brave or Spotify, a pause or play from the notch
    /// could still show the old state. Those players report the change to the system seconds
    /// late, and the read at 1.6 s found the old state and won. Now the tap holds for seconds,
    /// read again along the way, until the player agrees.
    @Test func aPlayerThatReportsTheChangeSecondsLateNeverFlipsTheTapBack() {
        let h = Harness()
        h.source.emit(.update(covered(playing: true)))
        h.model.togglePlayPause()
        var shown: [Bool] = []
        h.model.onLiveChange = { shown.append(h.model.isPlaying) }
        for t in [0.5, 1.0, 1.6, 2.0, 3.0] {
            h.advance(to: 500 + t)
            h.source.emit(.update(covered(playing: true, elapsed: t)))
            #expect(h.widgetPlaying == false, "at \(t) s")
        }
        h.advance(to: 503.5)
        h.source.emit(.update(covered(playing: false)))
        #expect(h.widgetPlaying == false)
        #expect(!shown.contains(true))
        #expect(h.source.refreshes >= 4)
    }

    @Test func aReadAfterTheHoldThatDisagreesWins() {
        // The player ignored the tap: what it reports after the hold is the truth.
        let h = Harness()
        h.source.emit(.update(covered(playing: false)))
        h.model.togglePlayPause()
        h.advance(to: 500 + MusicModel.reconcileDelay)
        #expect(h.widgetPlaying == true)
        h.source.emit(.update(covered(playing: false)))
        #expect(h.widgetPlaying == false)
        #expect(h.model.live?.isPlaying == false)
    }

    @Test func aReadAfterTheHoldThatNeverAnswersFallsBackToTheReportedState() {
        let h = Harness()
        h.source.emit(.update(covered(playing: false)))
        h.changes = 0
        h.model.togglePlayPause()
        h.advance(to: 500 + MusicModel.reconcileDelay)
        #expect(h.widgetPlaying == true)
        h.advance(to: 500 + MusicModel.reconcileDelay + MusicModel.reconcileTimeout)
        #expect(h.widgetPlaying == false)
        #expect(h.changes == 2)
    }

    @Test func aConfirmedTapStillReconcilesButStaysWhenTheReadAgrees() {
        let h = Harness()
        h.source.emit(.update(covered(playing: false)))
        h.model.togglePlayPause()
        h.source.emit(.update(covered(playing: true)))
        h.advance(to: 500 + MusicModel.reconcileDelay)
        h.source.emit(.update(covered(playing: true)))
        #expect(h.widgetPlaying == true)
        h.advance(to: 500 + MusicModel.reconcileDelay + MusicModel.reconcileTimeout)
        #expect(h.widgetPlaying == true)
    }

    @Test func aDoubleTapSendsPlayThenPauseAndTheFirstTimersDoNotEndTheSecondHold() {
        let h = Harness()
        h.source.emit(.update(covered(playing: false)))
        h.model.togglePlayPause()
        h.advance(to: 501)
        let readsBefore = h.source.refreshes
        h.model.togglePlayPause()
        #expect(h.source.commands == [.play, .pause])
        #expect(h.widgetPlaying == false)

        // The first tap's last read fires while the second hold still runs.
        h.advance(to: 501 + MusicModel.playHold - 0.05)
        #expect(500 + MusicModel.reconcileDelay < 501 + MusicModel.playHold - 0.05)
        h.source.emit(.update(covered(playing: true)))
        #expect(h.widgetPlaying == false)
        #expect(h.source.refreshes == readsBefore + MusicModel.confirmReads.count)
    }

    @Test func nothingPlayingDropsThePendingTap() {
        let h = Harness()
        h.source.emit(.update(covered(playing: false)))
        h.model.togglePlayPause()
        h.source.emit(.update(nil))
        h.source.emit(.update(covered(playing: false)))
        #expect(h.widgetPlaying == false)
    }
}

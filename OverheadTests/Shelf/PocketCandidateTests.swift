import CoreGraphics
import Foundation
import Testing
@testable import Overhead

/// A fake of what the watcher polls: button, pointer, drag pasteboard count, the clock, and the
/// drag pasteboard's file URLs (counted, since reading them is the costly part).
private final class PocketWorld {
    var buttonDown = false
    var location = CGPoint(x: 500, y: 400)
    var dragCount = 7
    var time: TimeInterval = 100
    /// Answers for successive eligibility reads; the last one repeats.
    var fileURLAnswers: [Bool] = [true]
    var enabled = true
    private(set) var fileURLReads = 0
    var candidate = PocketCandidate()

    var sample: DragSample { DragSample(buttonDown: buttonDown, location: location, dragCount: dragCount) }

    func readFileURLs() -> Bool {
        defer { fileURLReads += 1 }
        return fileURLAnswers[min(fileURLReads, fileURLAnswers.count - 1)]
    }

    @discardableResult
    func tick() -> Bool {
        candidate.tick(sample, time: time, enabled: enabled, carriesFileURLs: readFileURLs)
    }

    /// Press, then Finder begins the drag session.
    func pressAndDrag() {
        buttonDown = true
        tick()
        dragCount += 1
    }

    func release() {
        buttonDown = false
        tick()
    }

    /// Replays a trace (times relative to now), one tick per sample; returns how many fired.
    @discardableResult
    func play(_ trace: [ShakeTrace.Sample]) -> Int {
        let start = time
        var fired = 0
        for sample in trace {
            time = start + sample.time
            location = sample.location
            if tick() { fired += 1 }
        }
        time += 1.0 / 60
        return fired
    }

    /// The shake cut after its second reversal; the rest starts at time 0 and holds the third.
    static var halves: (first: [ShakeTrace.Sample], rest: [ShakeTrace.Sample]) {
        let rest = Array(shake.dropFirst(20))
        return (Array(shake.prefix(20)), rest.map { ($0.time - rest[0].time, $0.location) })
    }

    static let shake = ShakeTrace.path([
        (0, 500, 400), (0.1, 580, 400), (0.2, 500, 400), (0.3, 580, 400),
        (0.4, 500, 400), (0.5, 580, 400), (0.6, 500, 400),
    ])
}

struct PocketCandidateTests {
    @Test func aFileDragShakeFiresOnce() {
        let world = PocketWorld()
        world.pressAndDrag()
        #expect(world.play(PocketWorld.shake) == 1)
        #expect(world.play(PocketWorld.shake) == 0)
    }

    @Test func itFiresAgainOnlyInANewDragSession() {
        let world = PocketWorld()
        world.pressAndDrag()
        #expect(world.play(PocketWorld.shake) == 1)
        world.release()
        // Pressed again with no new drag session (a click, a text selection): nothing.
        world.buttonDown = true
        #expect(world.play(PocketWorld.shake) == 0)
        world.release()
        world.pressAndDrag()
        #expect(world.play(PocketWorld.shake) == 1)
    }

    @Test func aTextSelectionNeverGoesLiveNorReadsThePasteboard() {
        let world = PocketWorld()
        world.buttonDown = true
        #expect(world.play(PocketWorld.shake) == 0)
        #expect(!world.candidate.isLive)
        #expect(world.fileURLReads == 0)
    }

    @Test func aDragWithoutFileURLsIsIgnoredAfterABoundedRetry() {
        let world = PocketWorld()
        world.fileURLAnswers = [false]
        world.pressAndDrag()
        #expect(world.play(PocketWorld.shake) == 0)
        #expect(!world.candidate.isLive)
        #expect(world.fileURLReads == PocketCandidate.eligibilityAttempts)
    }

    @Test func filesThatShowUpOnALaterReadStillCount() {
        let world = PocketWorld()
        world.fileURLAnswers = [false, true]
        world.pressAndDrag()
        world.tick()
        #expect(!world.candidate.isLive)
        world.tick()
        #expect(world.candidate.isLive)
        #expect(world.fileURLReads == 2)
    }

    @Test func eligibilityIsReadOncePerDragSession() {
        let world = PocketWorld()
        world.pressAndDrag()
        world.play(PocketWorld.shake + PocketWorld.shake.map { ($0.time + 0.7, $0.location) })
        #expect(world.fileURLReads == 1)
    }

    @Test func liveOnlyWhileTheFileDragIsHeld() {
        let world = PocketWorld()
        world.tick()
        #expect(!world.candidate.isLive)
        world.buttonDown = true
        world.tick()
        #expect(!world.candidate.isLive)
        world.dragCount += 1
        world.tick()
        #expect(world.candidate.isLive)
        world.release()
        #expect(!world.candidate.isLive)
    }

    @Test func aDragThatBeginsBetweenTwoTicksStillCounts() {
        let world = PocketWorld()
        world.tick()
        world.buttonDown = true
        world.dragCount += 1
        world.tick()
        #expect(world.candidate.isLive)
    }

    @Test func aNewDragSessionWhileHeldRestartsTheShakeAndRechecksFiles() {
        let world = PocketWorld()
        world.pressAndDrag()
        #expect(world.play(PocketWorld.shake) == 1)
        // The button-up was missed; the pasteboard says a new session began.
        world.dragCount += 1
        #expect(world.play(PocketWorld.shake) == 1)
        #expect(world.fileURLReads == 2)
    }

    @Test func theTwoHalvesPlayedBackToBackAreAShake() {
        let world = PocketWorld()
        world.pressAndDrag()
        let (firstHalf, rest) = PocketWorld.halves
        #expect(world.play(firstHalf) == 0)
        #expect(world.play(rest) == 1)
    }

    @Test func aGenerationChangeMidShakeDropsTheEarlierLegs() {
        let world = PocketWorld()
        world.pressAndDrag()
        let (firstHalf, rest) = PocketWorld.halves
        #expect(world.play(firstHalf) == 0)
        world.dragCount += 1
        #expect(world.play(rest) == 0)
    }

    @Test func turnedOffNothingGoesLiveNorIsRead() {
        let world = PocketWorld()
        world.enabled = false
        world.pressAndDrag()
        #expect(world.play(PocketWorld.shake) == 0)
        #expect(!world.candidate.isLive)
        #expect(world.fileURLReads == 0)
    }

    @Test func turningOffMidDragStopsAndResets() {
        let world = PocketWorld()
        world.pressAndDrag()
        let (firstHalf, rest) = PocketWorld.halves
        world.play(firstHalf)
        #expect(world.candidate.isLive)

        world.enabled = false
        world.tick()
        #expect(!world.candidate.isLive)
        #expect(world.candidate.shake == ShakeDetector())

        // Back on within the same drag: only the samples from now on count.
        world.enabled = true
        #expect(world.play(rest) == 0)
        #expect(world.candidate.isLive)
    }

    @Test func turningOnMidPressReplaysNoStaleSamples() {
        let world = PocketWorld()
        world.enabled = false
        world.pressAndDrag()
        let (firstHalf, rest) = PocketWorld.halves
        world.play(firstHalf)

        world.enabled = true
        #expect(world.play(rest) == 0)
        #expect(world.candidate.isLive)
        // A full shake now, in the same drag session, does fire.
        #expect(world.play(PocketWorld.shake) == 1)
    }

    @Test func resetForgetsEverything() {
        let world = PocketWorld()
        world.pressAndDrag()
        world.play(PocketWorld.shake)
        world.candidate.reset()
        #expect(!world.candidate.isLive)
        #expect(!world.candidate.shake.hasFired)
    }
}

/// The real watcher with a fake probe: the poll rate and the shake callback.
@MainActor
struct PocketWatcherTests {
    private let world = PocketWorld()
    private let watcher: SystemDragWatcher
    private var shakes: [CGPoint] { recorder.points }
    private let recorder = Recorder()

    private final class Recorder { var points: [CGPoint] = [] }

    init() {
        let world = world
        // Far from any notch, so the notch path never reads the (real) screens' zone match.
        world.location = CGPoint(x: -50_000, y: -50_000)
        watcher = SystemDragWatcher(probe: DragProbe(
            sample: { world.sample },
            carriesFiles: { true },
            carriesFileURLs: world.readFileURLs,
            now: { world.time }
        ))
        let recorder = recorder
        watcher.onShake = { recorder.points.append($0) }
    }

    private func play(_ trace: [ShakeTrace.Sample]) {
        let start = world.time
        for sample in trace {
            world.time = start + sample.time
            world.location = CGPoint(x: sample.location.x - 50_000, y: sample.location.y - 50_000)
            watcher.poll()
        }
        world.time += 1.0 / 60
    }

    private func pressAndDrag() {
        world.buttonDown = true
        watcher.poll()
        world.dragCount += 1
        watcher.poll()
    }

    @Test func pollsSlowlyUntilAFileDragIsLiveThenFastThenSlowAgain() {
        watcher.pocketEnabled = true
        watcher.start()
        defer { watcher.stop() }
        #expect(watcher.pollInterval == SystemDragWatcher.interval)

        world.buttonDown = true
        watcher.poll()
        #expect(watcher.pollInterval == SystemDragWatcher.interval)
        world.dragCount += 1
        watcher.poll()
        #expect(watcher.pollInterval == SystemDragWatcher.fastInterval)

        world.buttonDown = false
        watcher.poll()
        #expect(watcher.pollInterval == SystemDragWatcher.interval)
    }

    @Test func aNonFileDragKeepsTheSlowPoll() {
        world.fileURLAnswers = [false]
        watcher.pocketEnabled = true
        watcher.start()
        defer { watcher.stop() }
        pressAndDrag()
        #expect(watcher.pollInterval == SystemDragWatcher.interval)
    }

    @Test func aShakeReportsWhereThePointerIs() {
        watcher.pocketEnabled = true
        watcher.start()
        defer { watcher.stop() }
        pressAndDrag()
        play(PocketWorld.shake)
        #expect(shakes.count == 1)
        // Reported on the poll that saw the third reversal: on the way back from 580 to 500.
        let point = shakes.first ?? .zero
        #expect(point.x > 500 - 50_000 && point.x < 580 - 50_000)
        #expect(abs(point.y - (400 - 50_000)) < 0.001, "\(point)")
    }

    @Test func offByDefaultNoFastPollNoShake() {
        watcher.start()
        defer { watcher.stop() }
        pressAndDrag()
        play(PocketWorld.shake)
        #expect(watcher.pollInterval == SystemDragWatcher.interval)
        #expect(shakes.isEmpty)
        #expect(world.fileURLReads == 0)
    }

    @Test func turningOffMidDragDropsToTheSlowPollAndStopsTheShake() {
        watcher.pocketEnabled = true
        watcher.start()
        defer { watcher.stop() }
        pressAndDrag()
        #expect(watcher.pollInterval == SystemDragWatcher.fastInterval)

        watcher.pocketEnabled = false
        #expect(watcher.pollInterval == SystemDragWatcher.interval)
        play(PocketWorld.shake)
        #expect(shakes.isEmpty)
    }

    @Test func aSuppressedShakeSaysNothing() {
        watcher.pocketEnabled = true
        watcher.suppressShake = { true }
        watcher.start()
        defer { watcher.stop() }
        pressAndDrag()
        play(PocketWorld.shake)
        #expect(shakes.isEmpty)
    }

    @Test func stoppingStopsPolling() {
        watcher.pocketEnabled = true
        watcher.start()
        pressAndDrag()
        watcher.stop()
        #expect(watcher.pollInterval == nil)
    }

    @Test func thePocketNeverStartsTheNotchPath() {
        var signals: [DragSignal] = []
        watcher.onSignal = { signals.append($0) }
        watcher.pocketEnabled = true
        watcher.start()
        defer { watcher.stop() }
        pressAndDrag()
        play(PocketWorld.shake)
        #expect(shakes.count == 1)
        #expect(signals.isEmpty)
    }
}

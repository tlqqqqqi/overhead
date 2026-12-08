import Foundation
import Testing
@testable import Overhead

/// A process the test drives by hand: it records how it was launched and emits lines and exits
/// when told.
@MainActor
final class FakeLineProcess: LineProcess {
    private(set) var executable: URL?
    private(set) var arguments: [String] = []
    private(set) var isTerminated = false
    var launchError: Error?
    var errorOutput = ""
    var pid: Int32?
    var processIdentifier: Int32? { pid }
    private var onLine: (@MainActor (String) -> Void)?
    private var onExit: (@MainActor (ProcessExit) -> Void)?

    func launch(
        executable: URL,
        arguments: [String],
        onLine: @escaping @MainActor (String) -> Void,
        onExit: @escaping @MainActor (ProcessExit) -> Void
    ) throws {
        if let launchError { throw launchError }
        self.executable = executable
        self.arguments = arguments
        self.onLine = onLine
        self.onExit = onExit
    }

    func terminate() {
        isTerminated = true
    }

    func emit(_ line: String) { onLine?(line) }
    func exit(_ how: ProcessExit) { onExit?(how) }
}

@MainActor
struct AdapterSourceTests {
    private final class Clock { var now: TimeInterval = 100 }
    private struct LaunchFailure: Error {}

    private let script = URL(filePath: "/tmp/overhead-test/adapter.pl")
    private let framework = URL(filePath: "/tmp/overhead-test/Adapter.framework")
    private let playing = #"{"type":"data","diff":false,"payload":{"title":"Song A","bundleIdentifier":"com.example.player","playing":true}}"#

    private final class Harness {
        var processes: [FakeLineProcess] = []
        var events: [SourceEvent] = []
        let scheduler = SchedulerSpy()
        let clock = Clock()
        var filesExist = true
    }

    private func make() -> (AdapterSource, Harness) {
        let harness = Harness()
        let source = AdapterSource(
            script: script,
            framework: framework,
            fileExists: { [harness] _ in harness.filesExist },
            makeProcess: { [harness] in
                let process = FakeLineProcess()
                harness.processes.append(process)
                return process
            },
            scheduler: harness.scheduler,
            clock: { [harness] in harness.clock.now }
        )
        return (source, harness)
    }

    private func start(_ source: AdapterSource, _ harness: Harness) {
        source.start { [harness] in harness.events.append($0) }
    }

    @Test func startRunsTheStreamUnderSystemPerlWithArgumentsAsAnArray() {
        let (source, harness) = make()
        start(source, harness)
        #expect(harness.processes.count == 1)
        #expect(harness.processes[0].executable == URL(filePath: "/usr/bin/perl"))
        #expect(harness.processes[0].arguments == [script.path, framework.path] + AdapterSource.streamArguments)
        #expect(AdapterSource.streamArguments == ["stream", "--micros", "--debounce=100"])
    }

    @Test func linesBecomeUpdates() {
        let (source, harness) = make()
        start(source, harness)
        harness.processes[0].emit(playing)
        harness.processes[0].emit("garbage")
        harness.processes[0].emit(#"{"type":"data","diff":false,"payload":{}}"#)
        #expect(harness.events.count == 2)
        #expect(harness.events.first.flatMap { if case .update(let t) = $0 { t?.title } else { nil } } == "Song A")
        #expect(harness.events.last == .update(nil))
    }

    @Test func missingAdapterFilesReportUnavailableAndLaunchNothing() {
        let (source, harness) = make()
        harness.filesExist = false
        start(source, harness)
        #expect(harness.processes.isEmpty)
        #expect(harness.events == [.failed(.unavailable)])
        source.send(.next)
        #expect(harness.processes.isEmpty)
    }

    @Test func aLaunchErrorIsReported() {
        let harness = Harness()
        let source = AdapterSource(
            script: script, framework: framework, fileExists: { _ in true },
            makeProcess: {
                let process = FakeLineProcess()
                process.launchError = LaunchFailure()
                return process
            },
            scheduler: harness.scheduler, clock: { harness.clock.now }
        )
        source.start { harness.events.append($0) }
        #expect(harness.events == [.failed(.couldNotLaunch)])
    }

    @Test func aDeadProcessRestartsWithGrowingBackoff() {
        let (source, harness) = make()
        start(source, harness)
        harness.processes[0].exit(.signalled(11))
        #expect(harness.processes.count == 1)
        #expect(harness.scheduler.live.map(\.deadline) == [101])

        harness.clock.now = 101
        harness.scheduler.fire(until: 101)
        #expect(harness.processes.count == 2)

        harness.processes[1].exit(.exited(0))
        #expect(harness.scheduler.live.map(\.deadline) == [103])
        harness.clock.now = 103
        harness.scheduler.fire(until: 103)
        harness.processes[2].exit(.signalled(9))
        #expect(harness.scheduler.live.map(\.deadline) == [107])
        #expect(harness.events.isEmpty)
    }

    @Test func theBackoffIsCappedAndResetsOnceLinesFlow() {
        let (source, harness) = make()
        start(source, harness)
        for _ in 0..<10 {
            harness.processes.last?.exit(.signalled(11))
            let deadline = harness.scheduler.live.map(\.deadline).first ?? 0
            #expect(deadline - harness.clock.now <= AdapterSource.maxBackoff)
            harness.clock.now = deadline
            harness.scheduler.fire(until: deadline)
        }
        harness.processes.last?.emit(playing)
        harness.processes.last?.exit(.signalled(11))
        #expect(harness.scheduler.live.map(\.deadline) == [harness.clock.now + 1])
    }

    @Test func aRestartForgetsTheOldMergedState() {
        let (source, harness) = make()
        start(source, harness)
        harness.processes[0].emit(playing)
        harness.processes[0].exit(.signalled(11))
        harness.clock.now = 101
        harness.scheduler.fire(until: 101)
        harness.processes[1].emit(#"{"type":"data","diff":false,"payload":{}}"#)
        harness.processes[1].emit(#"{"type":"data","diff":true,"payload":{"playing":false}}"#)
        #expect(harness.events.last == .update(nil))
    }

    @Test func aNonZeroExitRestartsWithBackoffAndKeepsItsErrorOutput() {
        let (source, harness) = make()
        start(source, harness)
        harness.processes[0].errorOutput = "Failed to load framework\n"
        harness.processes[0].exit(.exited(1))
        #expect(harness.events.isEmpty)
        #expect(harness.scheduler.live.map(\.deadline) == [101])
        #expect(source.diagnostics.last?.contains("Failed to load framework") == true)
    }

    @Test func repeatedNonZeroExitsWithoutDataAreFatal() {
        let (source, harness) = make()
        start(source, harness)
        for attempt in 1...AdapterSource.maxFailedExits {
            harness.processes.last?.exit(.exited(2))
            if attempt < AdapterSource.maxFailedExits {
                let deadline = harness.scheduler.live.map(\.deadline).min() ?? 0
                harness.clock.now = deadline
                harness.scheduler.fire(until: deadline)
            }
        }
        #expect(harness.events == [.failed(.stopped(status: 2))])
        #expect(harness.scheduler.live.isEmpty)
        #expect(harness.processes.count == AdapterSource.maxFailedExits)
    }

    @Test func dataBetweenFailedExitsResetsTheCount() {
        let (source, harness) = make()
        start(source, harness)
        for _ in 0..<(AdapterSource.maxFailedExits * 2) {
            harness.processes.last?.emit(playing)
            harness.processes.last?.exit(.exited(2))
            let deadline = harness.scheduler.live.map(\.deadline).min() ?? 0
            harness.clock.now = deadline
            harness.scheduler.fire(until: deadline)
        }
        #expect(!harness.events.contains(.failed(.stopped(status: 2))))
    }

    @Test func stopTerminatesAndItsExitIsNotADeath() {
        let (source, harness) = make()
        start(source, harness)
        source.stop()
        #expect(harness.processes[0].isTerminated)
        harness.processes[0].exit(.signalled(15))
        #expect(harness.scheduler.live.isEmpty)
        #expect(harness.events.isEmpty)
    }

    @Test func stopCancelsAPendingRestart() {
        let (source, harness) = make()
        start(source, harness)
        harness.processes[0].exit(.signalled(11))
        source.stop()
        #expect(harness.scheduler.live.isEmpty)
    }

    @Test func linesFromAReplacedProcessAreIgnored() {
        let (source, harness) = make()
        start(source, harness)
        let old = harness.processes[0]
        source.stop()
        start(source, harness)
        old.emit(playing)
        old.exit(.exited(1))
        #expect(harness.events.isEmpty)
        #expect(harness.processes.count == 2)
    }

    @Test func aCommandRunsItsOwnShortProcess() {
        let (source, harness) = make()
        start(source, harness)
        source.send(.play)
        #expect(harness.processes.count == 2)
        #expect(harness.processes[1].executable == URL(filePath: "/usr/bin/perl"))
        #expect(harness.processes[1].arguments == [script.path, framework.path, "send", "0"])
        harness.processes[1].exit(.exited(1))
        #expect(harness.events.isEmpty)
    }

    /// YouTube in Brave refuses "next"; the adapter says so on stderr.
    @Test func aRefusedCommandIsReportedAsUnsupported() {
        let (source, harness) = make()
        start(source, harness)
        source.send(.next)
        harness.processes[1].errorOutput = "The specified command is not supported by the current now playing application: 4\n"
        harness.processes[1].exit(.exited(1))
        #expect(harness.events == [.unsupported(.next)])
    }

    // MARK: One-shot read

    /// `get` prints the bare payload (measured with Spotify), not the stream's
    /// envelope.
    private let gotPlaying = #"{"title":"Song A","bundleIdentifier":"com.example.player","playing":true,"artist":"Band","supportedCommands":[{"id":0,"name":"Play","enabled":true}]}"#

    @Test func refreshReadsTheStateOnceAndReportsIt() {
        let (source, harness) = make()
        start(source, harness)
        source.refresh()
        #expect(harness.processes.count == 2)
        #expect(harness.processes[1].arguments == [script.path, framework.path, "get", "--micros"])
        harness.processes[1].emit(gotPlaying)
        harness.processes[1].exit(.exited(0))
        let reported = harness.events.last.flatMap { if case .update(let t) = $0 { t } else { nil } }
        #expect(reported?.title == "Song A")
        #expect(reported?.artist == "Band")
        #expect(reported?.isPlaying == true)
    }

    @Test func aRefreshThatFindsNothingPlayingReportsNil() {
        let (source, harness) = make()
        start(source, harness)
        source.refresh()
        harness.processes[1].emit("null")
        harness.processes[1].exit(.exited(0))
        #expect(harness.events == [.update(nil)])
    }

    @Test func aFailedRefreshReportsNothing() {
        let (source, harness) = make()
        start(source, harness)
        source.refresh()
        harness.processes[1].emit("garbage")
        harness.processes[1].exit(.exited(1))
        #expect(harness.events.isEmpty)
    }

    @Test func aHungRefreshOrCommandIsEndedAtTheProbeDeadlineAndReportsNothing() {
        let (source, harness) = make()
        start(source, harness)
        source.refresh()
        source.send(.next)
        let read = harness.processes[1], command = harness.processes[2]
        harness.clock.now += AdapterSource.probeTimeout
        harness.scheduler.fire(until: harness.clock.now)
        #expect(read.isTerminated)
        #expect(command.isTerminated)
        #expect(!harness.processes[0].isTerminated)
        // The killed run's real exit, arriving later, changes nothing.
        read.emit(gotPlaying)
        read.exit(.signalled(15))
        command.exit(.signalled(15))
        #expect(harness.events.isEmpty)
    }

    @Test func aHungQuickReadIsEndedAtTheProbeDeadlineSoTheNextBurstGetsItsOwnRead() {
        let (source, harness) = make()
        start(source, harness)
        harness.processes[0].emit(playing)
        harness.clock.now += AdapterSource.followUpDelay
        harness.scheduler.fire(until: harness.clock.now)
        let hung = harness.processes[1]
        harness.clock.now += AdapterSource.probeTimeout
        harness.scheduler.fire(until: harness.clock.now)
        #expect(hung.isTerminated)
        let before = harness.processes.count
        harness.processes[0].emit(songB)
        harness.clock.now += AdapterSource.followUpDelay
        harness.scheduler.fire(until: harness.clock.now)
        #expect(harness.processes.count == before + 1)
        #expect(harness.processes.last?.arguments.contains("get") == true)
    }

    @Test func aRefreshAfterStopReportsNothing() {
        let (source, harness) = make()
        start(source, harness)
        source.refresh()
        source.stop()
        harness.processes[1].emit(gotPlaying)
        harness.processes[1].exit(.exited(0))
        #expect(harness.events.isEmpty)
    }

    @Test func refreshWithoutTheAdapterLaunchesNothing() {
        let (source, harness) = make()
        harness.filesExist = false
        start(source, harness)
        source.refresh()
        #expect(harness.processes.isEmpty)
    }

    // MARK: Stream health

    private let paused = #"{"type":"data","diff":false,"payload":{"title":"Song A","bundleIdentifier":"com.example.player","playing":false}}"#

    /// Fires the read that follows a stream line and answers it with `snapshot` (a `get` line).
    private func answerFollowUp(_ harness: Harness, _ snapshot: String) {
        let due = harness.clock.now + AdapterSource.followUpDelay
        let before = harness.processes.count
        harness.scheduler.fire(until: due)
        guard harness.processes.count == before + 1, let read = harness.processes.last else {
            Issue.record("expected a follow-up read")
            return
        }
        read.emit(snapshot)
        read.exit(.exited(0))
    }

    private let gotPaused = #"{"title":"Song A","bundleIdentifier":"com.example.player","playing":false}"#
    private let gotA = #"{"title":"Song A","bundleIdentifier":"com.example.player","playing":true}"#

    /// The probe deadline, ignoring a pending follow-up read.
    private func probeDeadlines(_ harness: Harness) -> [TimeInterval] {
        harness.scheduler.live.map(\.deadline).filter { $0 > harness.clock.now + AdapterSource.followUpDelay + 1e-6 }
    }

    private func reported(_ harness: Harness) -> NowPlaying?? {
        harness.events.last.flatMap { if case .update(let t) = $0 { .some(t) } else { nil } }
    }

    @Test func aStreamThatSendsNothingIsStalledClearedAndRestarted() {
        let (source, harness) = make()
        start(source, harness)
        let deadline = 100 + AdapterSource.baselineTimeout
        harness.clock.now = deadline
        harness.scheduler.fire(until: deadline)
        #expect(harness.events == [.update(nil)])
        #expect(harness.processes[0].isTerminated)
        harness.clock.now = deadline + 1
        harness.scheduler.fire(until: deadline + 1)
        #expect(harness.processes.count == 2)
        #expect(harness.processes[1].arguments.suffix(3) == AdapterSource.streamArguments[...])
    }

    @Test func aFirstLineCancelsTheStallCheck() {
        let (source, harness) = make()
        start(source, harness)
        harness.processes[0].emit(paused)
        answerFollowUp(harness, gotPaused)
        harness.clock.now = 100 + AdapterSource.baselineTimeout
        harness.scheduler.fire(until: harness.clock.now)
        #expect(!harness.processes[0].isTerminated)
    }

    @Test func whilePausedTheProbeIsSlower() {
        // A stream that stalls while paused would otherwise never show the next play.
        let (source, harness) = make()
        start(source, harness)
        harness.processes[0].emit(paused)
        #expect(probeDeadlines(harness) == [100 + AdapterSource.idleProbeInterval])
        #expect(AdapterSource.idleProbeInterval > AdapterSource.probeInterval)
    }

    @Test func aProbeWhilePausedThatFindsPlayingReportsIt() {
        let (source, harness) = make()
        start(source, harness)
        harness.processes[0].emit(paused)
        answerFollowUp(harness, gotPaused)
        let first = 100 + AdapterSource.idleProbeInterval
        harness.clock.now = first
        harness.scheduler.fire(until: first)
        harness.processes.last?.emit(gotA)
        harness.processes.last?.exit(.exited(0))
        #expect(reported(harness)??.isPlaying == true)
        #expect(harness.processes[0].isTerminated)
    }

    @Test func streamActivityPostponesTheProbe() {
        let (source, harness) = make()
        start(source, harness)
        harness.processes[0].emit(playing)
        harness.clock.now = 105
        harness.processes[0].emit(#"{"type":"data","diff":true,"payload":{"elapsedTimeMicros":5000000}}"#)
        #expect(probeDeadlines(harness) == [105 + AdapterSource.probeInterval])
    }

    @Test func whilePlayingTheStateIsProbedWithoutArtworkAndAnAgreeingProbeChangesNothing() {
        let (source, harness) = make()
        start(source, harness)
        harness.processes[0].emit(playing)
        answerFollowUp(harness, gotA)
        let first = 100 + AdapterSource.probeInterval
        #expect(harness.scheduler.live.map(\.deadline) == [first])
        harness.clock.now = first
        harness.scheduler.fire(until: first)
        let probe = try! #require(harness.processes.last)
        #expect(probe.arguments == [script.path, framework.path, "get", "--micros", "--no-artwork"])
        let events = harness.events
        probe.emit(gotA)
        probe.exit(.exited(0))
        #expect(harness.events == events)
        #expect(!harness.processes[0].isTerminated)
        #expect(harness.scheduler.live.map(\.deadline) == [first + AdapterSource.probeInterval])
    }

    @Test func aProbeThatDisagreesReportsTheTruthAndRestartsTheStream() {
        let (source, harness) = make()
        start(source, harness)
        harness.processes[0].emit(playing)
        answerFollowUp(harness, gotA)
        let first = 100 + AdapterSource.probeInterval
        harness.clock.now = first
        harness.scheduler.fire(until: first)
        let count = harness.processes.count
        harness.processes.last?.emit(gotPaused)
        harness.processes.last?.exit(.exited(0))
        #expect(reported(harness)??.isPlaying == false)
        #expect(harness.processes[0].isTerminated)
        #expect(harness.processes.count == count + 1)
        let stream = try! #require(harness.processes.last)
        #expect(stream.arguments.suffix(3) == AdapterSource.streamArguments[...])
        // The old stream's exit is not a death.
        harness.processes[0].exit(.signalled(15))
        #expect(harness.processes.count == count + 1)
        stream.emit(paused)
        #expect(reported(harness)??.isPlaying == false)
    }

    @Test func aProbeThatFindsNothingPlayingClearsTheTrack() {
        let (source, harness) = make()
        start(source, harness)
        harness.processes[0].emit(playing)
        answerFollowUp(harness, gotA)
        let first = 100 + AdapterSource.probeInterval
        harness.clock.now = first
        harness.scheduler.fire(until: first)
        harness.processes.last?.emit("null")
        harness.processes.last?.exit(.exited(0))
        #expect(harness.events.last == .update(nil))
        #expect(harness.processes[0].isTerminated)
    }

    @Test func aFailedProbeKeepsTheStreamAndProbesAgain() {
        let (source, harness) = make()
        start(source, harness)
        harness.processes[0].emit(playing)
        answerFollowUp(harness, gotA)
        let first = 100 + AdapterSource.probeInterval
        harness.clock.now = first
        harness.scheduler.fire(until: first)
        harness.processes.last?.errorOutput = "boom"
        harness.processes.last?.exit(.exited(1))
        #expect(!harness.processes[0].isTerminated)
        #expect(harness.events.count == 1)
        #expect(harness.scheduler.live.map(\.deadline) == [first + AdapterSource.probeInterval])
        #expect(source.diagnostics.last?.contains("boom") == true)
    }

    @Test func aProbeThatHangsIsEndedAndTheStreamRestarted() {
        let (source, harness) = make()
        start(source, harness)
        harness.processes[0].emit(playing)
        answerFollowUp(harness, gotA)
        let first = 100 + AdapterSource.probeInterval
        harness.clock.now = first
        harness.scheduler.fire(until: first)
        let probe = try! #require(harness.processes.last)
        let count = harness.processes.count
        let late = first + AdapterSource.probeTimeout
        harness.clock.now = late
        harness.scheduler.fire(until: late)
        #expect(probe.isTerminated)
        #expect(harness.processes[0].isTerminated)
        #expect(harness.processes.count == count + 1)
        // A late answer from the ended probe changes nothing.
        probe.emit("null")
        probe.exit(.signalled(15))
        #expect(harness.events.count == 1)
    }

    @Test func pausingSlowsTheProbes() {
        let (source, harness) = make()
        start(source, harness)
        harness.processes[0].emit(playing)
        harness.processes[0].emit(#"{"type":"data","diff":true,"payload":{"playing":false}}"#)
        #expect(probeDeadlines(harness) == [100 + AdapterSource.idleProbeInterval])
    }

    @Test func stopCancelsTheProbe() {
        let (source, harness) = make()
        start(source, harness)
        harness.processes[0].emit(playing)
        source.stop()
        #expect(harness.scheduler.live.isEmpty)
    }

    // MARK: Freshness

    private let songB = #"{"type":"data","diff":false,"payload":{"title":"Song B","bundleIdentifier":"com.example.player","playing":true}}"#
    private let gotB = #"{"title":"Song B","bundleIdentifier":"com.example.player","playing":true}"#
    private let gotC = #"{"title":"Song C","bundleIdentifier":"com.example.player","playing":true}"#

    @Test func aBurstOfLinesIsFollowedByOneQuickReadWithoutArtwork() {
        let (source, harness) = make()
        start(source, harness)
        harness.processes[0].emit(playing)
        harness.processes[0].emit(#"{"type":"data","diff":true,"payload":{"elapsedTimeMicros":1000000}}"#)
        harness.processes[0].emit(#"{"type":"data","diff":true,"payload":{"elapsedTimeMicros":2000000}}"#)
        let followUps = harness.scheduler.live.map(\.deadline).filter { $0 < 101 }
        #expect(followUps == [100 + AdapterSource.followUpDelay])
        #expect(AdapterSource.followUpDelay <= 0.3)
        harness.clock.now = 100 + AdapterSource.followUpDelay
        harness.scheduler.fire(until: harness.clock.now)
        #expect(harness.processes.count == 2)
        #expect(harness.processes[1].arguments == [script.path, framework.path, "get", "--micros", "--no-artwork"])
    }

    @Test func aQuickReadThatAgreesChangesNothing() {
        let (source, harness) = make()
        start(source, harness)
        harness.processes[0].emit(playing)
        let events = harness.events
        answerFollowUp(harness, gotA)
        #expect(harness.events == events)
        #expect(!harness.processes[0].isTerminated)
    }

    /// The stream fetched the player's info too early (a skip announced before the player
    /// finished updating), so it shows the song before; the read 0.3 s later knows better.
    @Test func aQuickReadThatFindsANewerTrackReportsItAndRestartsTheStream() {
        let (source, harness) = make()
        start(source, harness)
        harness.processes[0].emit(playing)
        answerFollowUp(harness, gotB)
        #expect(reported(harness)??.title == "Song B")
        #expect(harness.processes[0].isTerminated)
        let stream = try! #require(harness.processes.last)
        #expect(stream.arguments.suffix(3) == AdapterSource.streamArguments[...])
        // The behind stream says nothing more.
        harness.processes[0].emit(#"{"type":"data","diff":true,"payload":{"playing":false}}"#)
        #expect(reported(harness)??.title == "Song B")
        #expect(reported(harness)??.isPlaying == true)
    }

    @Test func aLineDuringTheQuickReadMakesItStaleAndAnotherReadFollows() {
        let (source, harness) = make()
        start(source, harness)
        harness.processes[0].emit(playing)
        harness.clock.now = 100 + AdapterSource.followUpDelay
        harness.scheduler.fire(until: harness.clock.now)
        let read = harness.processes[1]
        harness.processes[0].emit(songB)
        read.emit(gotA)
        read.exit(.exited(0))
        #expect(reported(harness)??.title == "Song B")
        #expect(!harness.processes[0].isTerminated)
        // The newer line gets its own read.
        harness.clock.now += AdapterSource.followUpDelay
        harness.scheduler.fire(until: harness.clock.now)
        #expect(harness.processes.count == 3)
        #expect(harness.processes[2].arguments.contains("get"))
    }

    /// Several quick skips: an artwork re-read of the previous song that ends after the next
    /// song's line must not bring the previous song back (the "song before" the user saw).
    @Test func aRefreshStartedBeforeANewerLineIsDiscardedAndDoesNotRebaseTheStream() {
        let (source, harness) = make()
        start(source, harness)
        harness.processes[0].emit(playing)
        source.refresh()
        let read = try! #require(harness.processes.last)
        harness.processes[0].emit(songB)
        read.emit(gotA)
        read.exit(.exited(0))
        #expect(reported(harness)??.title == "Song B")
        harness.processes[0].emit(#"{"type":"data","diff":true,"payload":{"playing":false}}"#)
        #expect(reported(harness)??.title == "Song B")
        #expect(reported(harness)??.isPlaying == false)
    }

    @Test func aProbeStartedBeforeANewerLineIsDiscarded() {
        let (source, harness) = make()
        start(source, harness)
        harness.processes[0].emit(playing)
        answerFollowUp(harness, gotA)
        let first = 100 + AdapterSource.probeInterval
        harness.clock.now = first
        harness.scheduler.fire(until: first)
        let probe = try! #require(harness.processes.last)
        harness.processes[0].emit(songB)
        probe.emit(gotA)
        probe.exit(.exited(0))
        #expect(reported(harness)??.title == "Song B")
        #expect(!harness.processes[0].isTerminated)
    }

    /// The stream keeps a play state it once read until it is reset (upstream v0.9.1
    /// stream.m), so a fresh read that disagrees means the stream is stuck: it is restarted.
    @Test func aRefreshThatDisagreesWithTheStreamRestartsIt() {
        let (source, harness) = make()
        start(source, harness)
        harness.processes[0].emit(playing)
        answerFollowUp(harness, gotA)
        source.refresh()
        let read = try! #require(harness.processes.last)
        read.emit(gotPaused)
        read.exit(.exited(0))
        #expect(reported(harness)??.isPlaying == false)
        #expect(harness.processes[0].isTerminated)
        #expect(harness.processes.last?.arguments.suffix(3) == AdapterSource.streamArguments[...])
    }

    @Test func aRefreshThatAgreesKeepsTheStream() {
        let (source, harness) = make()
        start(source, harness)
        harness.processes[0].emit(playing)
        answerFollowUp(harness, gotA)
        source.refresh()
        let read = try! #require(harness.processes.last)
        read.emit(gotA)
        read.exit(.exited(0))
        #expect(!harness.processes[0].isTerminated)
        #expect(reported(harness)??.title == "Song A")
    }

    @Test func whileWatchedClosely_TheProbeRunsEveryTwoSecondsPlayingOrNot() {
        let (source, harness) = make()
        start(source, harness)
        harness.processes[0].emit(paused)
        answerFollowUp(harness, gotPaused)
        source.watchClosely(true)
        #expect(AdapterSource.closeProbeInterval == 2)
        #expect(harness.scheduler.live.map(\.deadline) == [harness.clock.now + AdapterSource.closeProbeInterval])
        source.watchClosely(false)
        #expect(harness.scheduler.live.map(\.deadline) == [harness.clock.now + AdapterSource.idleProbeInterval])
    }

    @Test func rapidSkipsEndOnTheLastSong() {
        let (source, harness) = make()
        start(source, harness)
        harness.processes[0].emit(playing)
        harness.clock.now = 100.1
        harness.processes[0].emit(songB)
        harness.clock.now = 100.2
        harness.processes[0].emit(#"{"type":"data","diff":false,"payload":{"title":"Song C","bundleIdentifier":"com.example.player","playing":true}}"#)
        harness.clock.now = 100 + AdapterSource.followUpDelay
        harness.scheduler.fire(until: harness.clock.now)
        #expect(harness.processes.count == 2)
        harness.processes[1].emit(gotC)
        harness.processes[1].exit(.exited(0))
        #expect(reported(harness)??.title == "Song C")
        #expect(!harness.processes[0].isTerminated)
    }
}

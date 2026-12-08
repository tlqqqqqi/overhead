import AppKit
import CoreGraphics
import Foundation
import Synchronization
import Testing
@testable import Overhead

/// Records what the tap core hands to the main actor, from any thread.
final class DeliveryLog: Sendable {
    private let entries = Mutex<[LevelAction]>([])
    var actions: [LevelAction] { entries.withLock { $0 } }
    func append(_ action: LevelAction) { entries.withLock { $0.append(action) } }
}

/// data1 of an NX_SYSDEFINED aux-control event: key code in the high 16 bits, the key state
/// (0x0A down, 0x0B up) in bits 8-15, bit 0 set on an auto-repeat.
func mediaData1(key: Int, down: Bool, repeating: Bool = false) -> Int {
    (key << 16) | ((down ? 0x0A : 0x0B) << 8) | (repeating ? 1 : 0)
}

struct KeyTapCoreTests {
    private let all = KeyCapabilities(trusted: true, volume: true, mute: true, brightness: true)

    final class Disables: Sendable {
        let reasons = Mutex<[KeyTapStopReason]>([])
    }

    private func make(_ capabilities: KeyCapabilities? = nil, disables: Disables = Disables()) -> (KeyTapCore, DeliveryLog) {
        let log = DeliveryLog()
        let core = KeyTapCore(
            capabilities: capabilities ?? all,
            deliver: { action, _ in log.append(action) },
            onDisabled: { reason in disables.reasons.withLock { $0.append(reason) } }
        )
        return (core, log)
    }

    final class FakeClock: Sendable {
        let ns = Atomic<UInt64>(1_000_000_000)
        func advance(_ seconds: Double) { ns.add(UInt64(seconds * 1e9), ordering: .relaxed) }
    }

    @Test func whileMainIsBehindNewPressesAndTheirReleasesPassToMacOS() {
        let clock = FakeClock()
        let log = DeliveryLog()
        let core = KeyTapCore(
            capabilities: all,
            deliver: { action, _ in log.append(action) },
            onDisabled: { _ in },
            now: { clock.ns.load(ordering: .relaxed) }
        )
        let down = mediaData1(key: 0, down: true), up = mediaData1(key: 0, down: false)
        #expect(core.verdict(subtype: 8, data1: down, flags: []) == .take)
        #expect(core.verdict(subtype: 8, data1: up, flags: []) == .take)
        // Main has not run the action; within the threshold presses are still taken.
        clock.advance(0.2)
        #expect(core.verdict(subtype: 8, data1: mediaData1(key: 3, down: true), flags: []) == .take)
        #expect(core.verdict(subtype: 8, data1: mediaData1(key: 3, down: false), flags: []) == .take)
        clock.advance(0.3)
        // Main is now more than the threshold behind: presses and their releases pass.
        for _ in 0..<10 {
            #expect(core.verdict(subtype: 8, data1: down, flags: []) == .pass)
            #expect(core.verdict(subtype: 8, data1: up, flags: []) == .pass)
        }
        #expect(log.actions.count == 2)
        // A press that passed during the stall is still held when main catches up.
        let held = mediaData1(key: 1, down: true)
        #expect(core.verdict(subtype: 8, data1: held, flags: []) == .pass)
        core.finished(.soundUp)
        core.finished(.brightnessDown)
        // Its repeat and release follow its press to macOS.
        #expect(core.verdict(subtype: 8, data1: mediaData1(key: 1, down: true, repeating: true), flags: []) == .pass)
        #expect(core.verdict(subtype: 8, data1: mediaData1(key: 1, down: false), flags: []) == .pass)
        // Presses are taken again.
        #expect(core.verdict(subtype: 8, data1: down, flags: []) == .take)
        #expect(core.verdict(subtype: 8, data1: up, flags: []) == .take)
        #expect(log.actions.count == 3)
    }

    @Test func tappingOneKeyFasterThanTheThresholdStillTripsTheGate() {
        let clock = FakeClock()
        let core = KeyTapCore(
            capabilities: all, deliver: { _, _ in }, onDisabled: { _ in },
            now: { clock.ns.load(ordering: .relaxed) }
        )
        let down = mediaData1(key: 0, down: true), up = mediaData1(key: 0, down: false)
        // Main never finishes; the same key is tapped every 200 ms.
        for tap in 0..<6 {
            let expected: TapVerdict = tap * 200 > 400 ? .pass : .take
            #expect(core.verdict(subtype: 8, data1: down, flags: []) == expected, "tap \(tap)")
            #expect(core.verdict(subtype: 8, data1: up, flags: []) == expected, "tap \(tap)")
            clock.advance(0.2)
        }
        // Finishing one of three queued actions leaves older ones outstanding: still stalled.
        core.finished(.soundUp)
        #expect(core.verdict(subtype: 8, data1: down, flags: []) == .pass)
        #expect(core.verdict(subtype: 8, data1: up, flags: []) == .pass)
    }

    @Test func aPressTakenBeforeTheStallKeepsItsReleaseTaken() {
        let clock = FakeClock()
        let core = KeyTapCore(
            capabilities: all, deliver: { _, _ in }, onDisabled: { _ in },
            now: { clock.ns.load(ordering: .relaxed) }
        )
        #expect(core.verdict(subtype: 8, data1: mediaData1(key: 0, down: true), flags: []) == .take)
        clock.advance(1)
        #expect(core.verdict(subtype: 8, data1: mediaData1(key: 0, down: false), flags: []) == .take)
    }

    @Test func onlyCallbacksOver5msAreCounted() {
        let (core, _) = make()
        core.recordDuration(1_000_000)
        core.recordDuration(KeyTapCore.slowCallbackNanoseconds)
        #expect(core.slowCallbacks == 0)
        core.recordDuration(KeyTapCore.slowCallbackNanoseconds + 1)
        core.recordDuration(40_000_000)
        #expect(core.slowCallbacks == 2)
    }

    @Test func repeatsCoalesceToOnePendingActionPerKey() {
        let (core, log) = make()
        let held = mediaData1(key: 0, down: true, repeating: true)
        #expect(core.verdict(subtype: 8, data1: mediaData1(key: 0, down: true), flags: []) == .take)
        // The main actor has not run the first action yet: repeats are taken, not queued.
        #expect(core.verdict(subtype: 8, data1: held, flags: []) == .take)
        #expect(core.verdict(subtype: 8, data1: held, flags: []) == .take)
        #expect(log.actions.count == 1)
        core.finished(.soundUp)
        #expect(core.verdict(subtype: 8, data1: held, flags: []) == .take)
        #expect(log.actions.count == 2)
        // Another key has its own slot.
        #expect(core.verdict(subtype: 8, data1: mediaData1(key: 3, down: true), flags: []) == .take)
        let expected: [LevelAction] = [.volume(1.0 / 16), .volume(1.0 / 16), .brightness(-1.0 / 16)]
        #expect(log.actions == expected)
    }

    @Test func aDisabledCoreLatchesOffAndPassesEverything() throws {
        let disables = Disables()
        let (core, log) = make(disables: disables)
        _ = core.verdict(subtype: 8, data1: mediaData1(key: 0, down: true), flags: [])
        let userInfo = Unmanaged.passUnretained(core).toOpaque()
        let proxy = try #require(OpaquePointer(bitPattern: 1))
        let marker = try #require(systemDefined(subtype: 8, data1: 0))
        #expect(eventTapCallback(proxy: proxy, type: .tapDisabledByTimeout, event: marker, userInfo: userInfo) != nil)
        #expect(eventTapCallback(proxy: proxy, type: .tapDisabledByUserInput, event: marker, userInfo: userInfo) != nil)
        // Reported once; from now on even the held key's release goes to macOS.
        #expect(disables.reasons.withLock { $0 } == [.timeout])
        #expect(core.isDisabled)
        #expect(core.verdict(subtype: 8, data1: mediaData1(key: 0, down: false), flags: []) == .pass)
        #expect(core.verdict(subtype: 8, data1: mediaData1(key: 1, down: true), flags: []) == .pass)
        #expect(log.actions.count == 1)
    }

    @Test func everythingThatIsNotOneOfTheFiveKeysPassesUntouched() {
        let (core, log) = make()
        // Subtype 7 (aux mouse buttons), an unknown key (play), an unknown state.
        #expect(core.verdict(subtype: 7, data1: mediaData1(key: 0, down: true), flags: []) == .pass)
        #expect(core.verdict(subtype: 8, data1: mediaData1(key: 16, down: true), flags: []) == .pass)
        #expect(core.verdict(subtype: 8, data1: (0 << 16) | (0x05 << 8), flags: []) == .pass)
        #expect(log.actions.isEmpty)
    }

    @Test func aTakenKeyIsHandedOnAndTakenAtOnce() {
        let (core, log) = make()
        #expect(core.verdict(subtype: 8, data1: mediaData1(key: 0, down: true), flags: []) == .take)
        #expect(core.verdict(subtype: 8, data1: mediaData1(key: 0, down: false), flags: []) == .take)
        #expect(log.actions == [.volume(1.0 / 16)])
    }

    @Test func modifiersComeFromTheEventFlags() {
        let (core, log) = make()
        #expect(core.verdict(subtype: 8, data1: mediaData1(key: 2, down: true), flags: [.maskAlternate, .maskShift]) == .take)
        #expect(core.verdict(subtype: 8, data1: mediaData1(key: 2, down: true), flags: [.maskAlternate]) == .pass)
        #expect(log.actions == [.brightness(1.0 / 64)])
    }

    @Test func theDecisionUsesTheLatestCapabilitySnapshot() {
        let (core, log) = make()
        core.update(KeyCapabilities(trusted: true, volume: false, mute: true, brightness: true))
        #expect(core.verdict(subtype: 8, data1: mediaData1(key: 0, down: true), flags: []) == .pass)
        core.update(all)
        #expect(core.verdict(subtype: 8, data1: mediaData1(key: 1, down: true), flags: []) == .take)
        #expect(log.actions == [.volume(-1.0 / 16)])
    }

    @Test func theCallbackPassesEveryOtherEventTypeAndDecodesSystemDefinedOnes() throws {
        let (core, log) = make()
        let userInfo = Unmanaged.passUnretained(core).toOpaque()
        let proxy = try #require(OpaquePointer(bitPattern: 1))
        let click = try #require(CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: .zero, mouseButton: .left))
        #expect(eventTapCallback(proxy: proxy, type: .leftMouseDown, event: click, userInfo: userInfo) != nil)
        let key = try #require(systemDefined(subtype: 8, data1: mediaData1(key: 0, down: true)))
        #expect(eventTapCallback(proxy: proxy, type: CGEventType(rawValue: 14)!, event: key, userInfo: userInfo) == nil)
        let aux = try #require(systemDefined(subtype: 7, data1: mediaData1(key: 0, down: true)))
        #expect(eventTapCallback(proxy: proxy, type: CGEventType(rawValue: 14)!, event: aux, userInfo: userInfo) != nil)
        #expect(log.actions == [.volume(1.0 / 16)])
    }
}

/// A system-defined event as the window server sends it (no tap involved).
func systemDefined(subtype: Int16, data1: Int) -> CGEvent? {
    NSEvent.otherEvent(
        with: .systemDefined, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
        context: nil, subtype: subtype, data1: data1, data2: -1
    )?.cgEvent
}

struct RunLoopThreadTests {
    final class Seen: Sendable {
        let onMain = Mutex<Bool?>(nil)
        let ran = Mutex(0)
    }

    /// A plain run-loop source standing in for the tap's: no event tap is created.
    private func dummySource() -> CFRunLoopSource {
        var context = CFRunLoopSourceContext()
        return CFRunLoopSourceCreate(nil, 0, &context)
    }

    @Test func startRunsTheSourceOnItsOwnThreadAndStopEndsIt() {
        let thread = RunLoopThread()
        let seen = Seen()
        let source = UncheckedSendable(dummySource())
        let started = thread.start(name: "test.level") { runLoop in
            seen.onMain.withLock { $0 = Thread.isMainThread }
            CFRunLoopAddSource(runLoop, source.value, .commonModes)
            return true
        }
        #expect(started)
        #expect(thread.isRunning)
        #expect(seen.onMain.withLock { $0 } == false)
        thread.stop()
        #expect(!thread.isRunning)
        // Stopping twice is harmless.
        thread.stop()
    }

    @Test func aFailedInstallEndsTheThreadAndReportsFalse() {
        let thread = RunLoopThread()
        #expect(!thread.start(name: "test.level") { _ in false })
        #expect(!thread.isRunning)
    }

    @Test func stopRightAfterStartDoesNotHang() {
        for _ in 0..<20 {
            let thread = RunLoopThread()
            let source = UncheckedSendable(dummySource())
            _ = thread.start(name: "test.level") { runLoop in
                CFRunLoopAddSource(runLoop, source.value, .commonModes)
                return true
            }
            thread.stop()
            #expect(!thread.isRunning)
        }
    }
}

/// The first tap waited on the main thread for every system-defined event and
/// clicks froze. The callback must answer within a few ms while the main thread is stuck,
/// both for an unrelated event (subtype 7) and for one of the five keys, whose action is
/// handed to the main queue without waiting. No real tap is created.
struct KeyTapLatencyTests {
    /// Generous for a loaded test machine, far under the system's tap timeout and under any
    /// wait on the blocked main thread (`blockFor`).
    static let budgetNanoseconds: UInt64 = 5_000_000
    static let blockFor: TimeInterval = 0.6

    final class Handed: Sendable {
        let actions = Mutex<[LevelAction]>([])
    }

    /// Runs `body` while the main thread sleeps; returns once both are done.
    private func withMainBlocked(_ body: () -> Void) {
        let blocked = DispatchSemaphore(value: 0)
        let released = DispatchSemaphore(value: 0)
        DispatchQueue.main.async {
            blocked.signal()
            Thread.sleep(forTimeInterval: Self.blockFor)
            released.signal()
        }
        blocked.wait()
        body()
        released.wait()
    }

    private func elapsed(_ work: () -> Void) -> UInt64 {
        let start = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        work()
        return clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - start
    }

    @Test func theCallbackAnswersWithinAFewMsWhileTheMainThreadIsBlocked() throws {
        #expect(!Thread.isMainThread)
        let handed = Handed()
        // As the app's watcher delivers: to the main queue, asynchronously.
        let core = KeyTapCore(
            capabilities: KeyCapabilities(trusted: true, volume: true, mute: true, brightness: true),
            deliver: { action, _ in DispatchQueue.main.async { handed.actions.withLock { $0.append(action) } } },
            onDisabled: { _ in DispatchQueue.main.async {} }
        )
        let userInfo = Unmanaged.passUnretained(core).toOpaque()
        let proxy = try #require(OpaquePointer(bitPattern: 1))
        let type = try #require(CGEventType(rawValue: 14))
        let aux = try #require(systemDefined(subtype: 7, data1: 0x0001_0A00))
        let press = try #require(systemDefined(subtype: 8, data1: mediaData1(key: 0, down: true)))
        let release = try #require(systemDefined(subtype: 8, data1: mediaData1(key: 0, down: false)))
        var answers: [Bool] = []
        var times: [UInt64] = []
        withMainBlocked {
            for event in [aux, press, release] {
                var answer: Unmanaged<CGEvent>?
                times.append(elapsed { answer = eventTapCallback(proxy: proxy, type: type, event: event, userInfo: userInfo) })
                answers.append(answer != nil)
            }
            // The action is queued, not run: main is still blocked.
            #expect(handed.actions.withLock { $0 }.isEmpty)
        }
        #expect(answers == [true, false, false])   // subtype 7 passes, the key is taken
        #expect(times.allSatisfy { $0 < Self.budgetNanoseconds }, "callback times (ns): \(times)")
        #expect(core.slowCallbacks == 0)
    }

    @Test func aDisableNoticeAnswersWithinAFewMsWhileTheMainThreadIsBlocked() throws {
        let core = KeyTapCore(
            capabilities: KeyCapabilities(trusted: true, volume: true, mute: true, brightness: true),
            deliver: { _, _ in }, onDisabled: { _ in DispatchQueue.main.async {} }
        )
        let userInfo = Unmanaged.passUnretained(core).toOpaque()
        let proxy = try #require(OpaquePointer(bitPattern: 1))
        let event = try #require(CGEvent(source: nil))
        var time: UInt64 = 0
        var passed = false
        withMainBlocked {
            time = elapsed { passed = eventTapCallback(proxy: proxy, type: .tapDisabledByTimeout, event: event, userInfo: userInfo) != nil }
        }
        #expect(passed)
        #expect(core.isDisabled)
        #expect(time < Self.budgetNanoseconds, "callback time (ns): \(time)")
    }
}

/// The callback's `userInfo` borrows the core, so the session that owns the tap keeps the
/// core alive for as long as its source can run, and releasing a running session (a watcher
/// dropped without `stop()`) tears the tap down. A dummy source stands in for the tap's.
struct KeyTapSessionTests {
    final class Teardown: Sendable {
        let steps = Mutex<[String]>([])
    }

    private func dummySource() -> CFRunLoopSource {
        var context = CFRunLoopSourceContext()
        return CFRunLoopSourceCreate(nil, 0, &context)
    }

    private func core() -> KeyTapCore {
        KeyTapCore(
            capabilities: KeyCapabilities(trusted: true, volume: true, mute: true, brightness: true),
            deliver: { _, _ in }, onDisabled: { _ in }
        )
    }

    @Test func releasingARunningSessionWithoutStopTearsItDownAndFreesTheCoreLast() throws {
        let teardown = Teardown()
        let thread = RunLoopThread()
        weak var weakCore: KeyTapCore?
        var session: KeyTapSession?
        do {
            let core = core()
            weakCore = core
            let source = UncheckedSendable(dummySource())
            session = KeyTapSession(
                core: core, thread: thread,
                install: { loop in
                    CFRunLoopAddSource(loop, source.value, .commonModes)
                    return true
                },
                disable: { teardown.steps.withLock { $0.append("disable") } },
                invalidate: { teardown.steps.withLock { $0.append("invalidate") } }
            )
        }
        #expect(session != nil)
        #expect(thread.isRunning)
        // Only the session and its thread hold the core now.
        #expect(weakCore != nil)
        session = nil
        #expect(!thread.isRunning)
        #expect(teardown.steps.withLock { $0 } == ["disable", "invalidate"])
        #expect(weakCore == nil)
    }

    @Test func theThreadKeepsTheCoreUntilItExits() throws {
        let thread = RunLoopThread()
        weak var weakCore: KeyTapCore?
        var session: KeyTapSession?
        do {
            let core = core()
            weakCore = core
            let source = UncheckedSendable(dummySource())
            session = KeyTapSession(
                core: core, thread: thread,
                install: { loop in
                    CFRunLoopAddSource(loop, source.value, .commonModes)
                    return true
                },
                disable: {}, invalidate: {}
            )
        }
        // The thread's own reference: the session's is not the only one.
        #expect(thread.retainsOwner)
        session?.end()
        #expect(!thread.isRunning)
        #expect(!thread.retainsOwner)
        session = nil
        #expect(weakCore == nil)
    }

    @Test func aFailedInstallGivesNoSessionAndInvalidatesThePort() {
        let teardown = Teardown()
        let session = KeyTapSession(
            core: core(), thread: RunLoopThread(), install: { _ in false },
            disable: {}, invalidate: { teardown.steps.withLock { $0.append("invalidate") } }
        )
        #expect(session == nil)
        #expect(teardown.steps.withLock { $0 } == ["invalidate"])
    }
}

/// Waits until the main queue has run everything queued before this call.
@MainActor
func mainQueueDrained() async {
    await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
        DispatchQueue.main.async { done.resume() }
    }
}

/// A session on a dummy run-loop source: the watcher's lifecycle without a real tap.
@MainActor
func dummyTapSession(_ core: KeyTapCore) -> KeyTapSession? {
    var context = CFRunLoopSourceContext()
    let source = UncheckedSendable(CFRunLoopSourceCreate(nil, 0, &context)!)
    return KeyTapSession(
        core: core, thread: RunLoopThread(),
        install: { loop in
            CFRunLoopAddSource(loop, source.value, .commonModes)
            return true
        },
        disable: {}, invalidate: {}
    )
}

/// A system disable is reported exactly once, by whichever stop runs first: the notice the
/// tap thread queued for main, or a stop (a gate check) that gets there before it.
@MainActor
struct EventTapKeyWatcherTests {
    private let all = KeyCapabilities(trusted: true, volume: true, mute: true, brightness: true)

    @MainActor
    final class Stops {
        var reasons: [KeyTapStopReason] = []
    }

    private func started(_ stops: Stops) -> EventTapKeyWatcher {
        let watcher = EventTapKeyWatcher(makeSession: dummyTapSession)
        let started = watcher.start(all, onAction: { _, _ in }, onStopped: { stops.reasons.append($0) })
        #expect(started)
        return watcher
    }

    @Test func aStopBeforeTheQueuedDisableNoticeStillReportsItOnce() async {
        let stops = Stops()
        let watcher = started(stops)
        watcher.core?.disable(.timeout)     // on the tap thread: the notice is queued for main
        watcher.stop()                      // a gate check gets there first
        #expect(!watcher.isRunning)
        #expect(stops.reasons == [.timeout])
        await mainQueueDrained()
        #expect(stops.reasons == [.timeout])
    }

    @Test func theQueuedDisableNoticeAloneStopsAndReportsOnce() async {
        let stops = Stops()
        let watcher = started(stops)
        watcher.core?.disable(.userInput)
        await mainQueueDrained()
        #expect(!watcher.isRunning)
        #expect(stops.reasons == [.userInput])
        watcher.stop()
        #expect(stops.reasons == [.userInput])
    }

    @Test func staggeredActionsQueuedThroughAStallAreAllDropped() async {
        let clock = KeyTapCoreTests.FakeClock()
        let watcher = EventTapKeyWatcher(makeSession: dummyTapSession, now: { clock.ns.load(ordering: .relaxed) })
        @MainActor final class Applied { var count = 0 }
        let applied = Applied()
        let started = watcher.start(all, onAction: { _, key in applied.count += 1; watcher.finished(key) }, onStopped: { _ in })
        #expect(started)
        let core = watcher.core!
        // Main is blocked (the test holds it): vol-up at 0, vol-down at 300, brightness-up at 350 ms.
        #expect(core.verdict(subtype: 8, data1: mediaData1(key: 0, down: true), flags: []) == .take)
        clock.advance(0.3)
        #expect(core.verdict(subtype: 8, data1: mediaData1(key: 1, down: true), flags: []) == .take)
        clock.advance(0.05)
        #expect(core.verdict(subtype: 8, data1: mediaData1(key: 2, down: true), flags: []) == .take)
        // Main resumes at 450 ms: none of the queued steps apply.
        clock.advance(0.1)
        await mainQueueDrained()
        #expect(applied.count == 0)
        // A fresh press after recovery applies once.
        clock.advance(0.01)
        #expect(core.verdict(subtype: 8, data1: mediaData1(key: 0, down: true), flags: []) == .take)
        await mainQueueDrained()
        #expect(applied.count == 1)
        watcher.stop()
    }

    /// Answers one scripted uptime (ms) per read, then repeats the last.
    final class ScriptedClock: Sendable {
        private let values: Mutex<[UInt64]>
        init(ms: [UInt64]) { values = Mutex(ms.map { $0 * 1_000_000 }) }
        func read() -> UInt64 { values.withLock { $0.count > 1 ? $0.removeFirst() : $0[0] } }
    }

    @Test func anActionAlreadyUnderTheCutoffDoesNotMoveItPastAFreshPress() async {
        // Reads: per press the core's gate check, then the hand-off time; per main run, its time.
        // Hand-offs at 0, 300 and 690 ms (the gate sees 300 for the last press, so it is taken);
        // main runs them at 450, 701 and 702 ms.
        let clock = ScriptedClock(ms: [0, 0, 300, 300, 300, 690, 450, 701, 702])
        let watcher = EventTapKeyWatcher(makeSession: dummyTapSession, now: { clock.read() })
        @MainActor final class Applied { var keys: [MediaKey] = [] }
        let applied = Applied()
        let started = watcher.start(all, onAction: { _, key in applied.keys.append(key); watcher.finished(key) }, onStopped: { _ in })
        #expect(started)
        let core = watcher.core!
        #expect(core.verdict(subtype: 8, data1: mediaData1(key: 0, down: true), flags: []) == .take)
        #expect(core.verdict(subtype: 8, data1: mediaData1(key: 1, down: true), flags: []) == .take)
        #expect(core.verdict(subtype: 8, data1: mediaData1(key: 3, down: true), flags: []) == .take)
        await mainQueueDrained()
        // The 0 ms action is stale (cutoff 450); the 300 ms one is under the cutoff and dropped
        // without moving it; the fresh 690 ms press applies once.
        #expect(applied.keys == [.brightnessDown])
        watcher.stop()
    }

    @Test func aPlainStopReportsNothing() async {
        let stops = Stops()
        let watcher = started(stops)
        watcher.stop()
        await mainQueueDrained()
        #expect(stops.reasons.isEmpty)
    }
}

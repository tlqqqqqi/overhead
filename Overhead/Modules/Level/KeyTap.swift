import AppKit
import CoreGraphics
import Foundation
import os
import Synchronization

/// Privacy-safe Level diagnostics: lifecycle, disable reasons, counters. Never key contents.
enum LevelLog {
    static let log = Logger(subsystem: "Overhead", category: "Level")
}

/// What the tap callback answers for one event.
enum TapVerdict: Equatable {
    /// The original event goes on to macOS.
    case pass
    /// Deleted from the stream (the callback returns NULL).
    case take
}

/// A value the compiler cannot prove Sendable, moved across threads where the code guarantees
/// one owner at a time.
struct UncheckedSendable<Value>: @unchecked Sendable {
    let value: Value
    init(_ value: Value) { self.value = value }
}

/// The tap's whole decision, safe on any thread: decodes, routes against a lock-protected
/// capability snapshot (refreshed by the main actor, never in the callback) and hands a taken
/// key's action on through `deliver` without waiting for it. No I/O, no device or display calls.
final class KeyTapCore: Sendable {
    private struct State {
        var capabilities: KeyCapabilities
        var router = KeyRouter()
        /// Per key, the hand-off times (uptime ns) of its actions main has not finished yet,
        /// oldest first. A key with any outstanding action coalesces its repeats.
        var outstanding: [MediaKey: [UInt64]] = [:]
        var disabled = false
        /// The first disable reason, kept until the session's teardown takes it.
        var disableReason: KeyTapStopReason?
    }

    /// Callbacks slower than this are counted (not logged per event).
    static let slowCallbackNanoseconds: UInt64 = 5_000_000
    /// A handed-on action unfinished this long means main is stalled: new presses pass to
    /// macOS, and a queued action this old is dropped instead of applied.
    static let stallNanoseconds: UInt64 = 400_000_000

    static func uptime() -> UInt64 { clock_gettime_nsec_np(CLOCK_UPTIME_RAW) }

    private let state: Mutex<State>
    private let deliver: @Sendable (LevelAction, MediaKey) -> Void
    private let onDisabled: @Sendable (KeyTapStopReason) -> Void
    private let slow = Atomic<Int>(0)
    private let now: @Sendable () -> UInt64

    /// `deliver` and `onDisabled` must not block: the app's enqueue to the main queue
    /// asynchronously.
    init(
        capabilities: KeyCapabilities,
        deliver: @escaping @Sendable (LevelAction, MediaKey) -> Void,
        onDisabled: @escaping @Sendable (KeyTapStopReason) -> Void,
        now: @escaping @Sendable () -> UInt64 = KeyTapCore.uptime
    ) {
        state = Mutex(State(capabilities: capabilities))
        self.now = now
        self.deliver = deliver
        self.onDisabled = onDisabled
    }

    var isDisabled: Bool { state.withLock { $0.disabled } }

    /// The system disabled the tap: from now on everything passes. The first reason is kept
    /// for `takeDisableReason()` and announced once. Never re-enabled here.
    func disable(_ reason: KeyTapStopReason) {
        let first = state.withLock { state -> Bool in
            defer { state.disabled = true }
            state.router.reset()
            state.outstanding = [:]
            guard !state.disabled else { return false }
            state.disableReason = reason
            return true
        }
        if first { onDisabled(reason) }
    }

    /// The disable reason, once: the next call answers nil.
    func takeDisableReason() -> KeyTapStopReason? {
        state.withLock { state in
            defer { state.disableReason = nil }
            return state.disableReason
        }
    }

    func finished(_ key: MediaKey) {
        state.withLock { state in
            guard var times = state.outstanding[key], !times.isEmpty else { return }
            times.removeFirst()
            state.outstanding[key] = times.isEmpty ? nil : times
        }
    }

    func update(_ capabilities: KeyCapabilities) {
        state.withLock { $0.capabilities = capabilities }
    }

    /// Callbacks that took longer than `slowCallbackNanoseconds`.
    var slowCallbacks: Int { slow.load(ordering: .relaxed) }

    func recordDuration(_ nanoseconds: UInt64) {
        if nanoseconds > Self.slowCallbackNanoseconds { slow.add(1, ordering: .relaxed) }
    }

    /// An NX_SYSDEFINED event's subtype, data1 and flags. Anything but one of the five keys
    /// passes before any lock is taken.
    func verdict(subtype: Int, data1: Int, flags: CGEventFlags) -> TapVerdict {
        guard let event = MediaKeyEvent(subtype: subtype, data1: data1) else { return .pass }
        let modifiers = KeyModifiers(option: flags.contains(.maskAlternate), shift: flags.contains(.maskShift))
        let now = now()
        let (decision, handOn) = state.withLock { state -> (KeyDecision, Bool) in
            guard !state.disabled else { return (.pass, false) }
            // Main is stalled: a new press is routed as untaken, so it and its release pass.
            let stalled = state.outstanding.values.contains { times in
                times.first.map { now &- $0 > Self.stallNanoseconds } ?? false
            }
            var capabilities = state.capabilities
            if stalled, event.isDown, !event.isRepeat { capabilities.trusted = false }
            let decision = state.router.route(event, modifiers, capabilities)
            guard case .apply = decision else { return (decision, false) }
            // A repeat while the key's last action is still queued is taken without another.
            if event.isRepeat, state.outstanding[event.key] != nil { return (decision, false) }
            // A held key's repeats are taken while stalled, but nothing more is queued.
            if stalled { return (decision, false) }
            state.outstanding[event.key, default: []].append(now)
            return (decision, true)
        }
        switch decision {
        case .pass:
            return .pass
        case .swallow:
            return .take
        case .apply(let action):
            if handOn { deliver(action, event.key) }
            return .take
        }
    }
}

/// The tap callback. It runs on the tap's own thread (the run loop its source was added to;
/// CGEventTapCallBack docs: "invoked from the run loop to which the event tap is added as a
/// source"). Every event that is not NX_SYSDEFINED returns untouched first; only a taken key
/// returns NULL. A disable notice latches the core off (all events pass) and is reported; the
/// tap is not re-enabled.
func eventTapCallback(
    proxy: CGEventTapProxy, type: CGEventType, event: CGEvent, userInfo: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    let original = Unmanaged.passUnretained(event)
    let response = EventTapResponse(for: type)
    guard response != .ignore, let userInfo else { return original }
    let core = Unmanaged<KeyTapCore>.fromOpaque(userInfo).takeUnretainedValue()
    if case .disabled(let reason) = response {
        core.disable(reason)
        return original
    }
    let start = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
    defer { core.recordDuration(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - start) }
    guard let ns = NSEvent(cgEvent: event), ns.type == .systemDefined else { return original }
    let verdict = core.verdict(subtype: Int(ns.subtype.rawValue), data1: ns.data1, flags: event.flags)
    return verdict == .take ? nil : original
}

/// A thread that runs its own CFRunLoop for one source until stopped. `start` and `stop` are
/// synchronous: `start` returns once the source is installed (or the install failed and the
/// thread ended), `stop` returns once the thread has left its run loop. One use per instance.
final class RunLoopThread: @unchecked Sendable {
    private let lock = NSLock()
    private var runLoop: CFRunLoop?
    private var stopping = false
    private var running = false
    private let exited = DispatchSemaphore(value: 0)

    private var holding = false

    var isRunning: Bool { lock.withLock { running } }
    /// Whether the thread still holds the `owner` it was started with.
    var retainsOwner: Bool { lock.withLock { holding } }

    /// A reference the thread itself holds and drops just before it ends.
    private final class Held: @unchecked Sendable {
        var value: AnyObject?
        init(_ value: AnyObject?) { self.value = value }
    }

    /// `install` runs on the new thread with that thread's run loop; false ends the thread.
    /// The thread keeps `owner` alive until it leaves its run loop (the tap callback's
    /// unretained userInfo points at it).
    func start(name: String, retaining owner: AnyObject? = nil, install: @escaping @Sendable (CFRunLoop) -> Bool) -> Bool {
        let ready = DispatchSemaphore(value: 0)
        let held = Held(owner)
        lock.withLock { holding = owner != nil }
        let thread = Thread { [self] in
            let loop: CFRunLoop = CFRunLoopGetCurrent()
            let installed = install(loop)
            lock.withLock {
                runLoop = loop
                running = installed
            }
            ready.signal()
            while installed, !lock.withLock({ stopping }) {
                // Returns on CFRunLoopStop, after a second, or at once when no source is left.
                if CFRunLoopRunInMode(.defaultMode, 1, false) == .finished { break }
            }
            lock.withLock {
                running = false
                holding = false
                held.value = nil
            }
            exited.signal()
        }
        thread.name = name
        thread.qualityOfService = .userInteractive
        thread.start()
        ready.wait()
        guard isRunning else {
            exited.wait()
            return false
        }
        return true
    }

    func stop() {
        let loop: CFRunLoop? = lock.withLock {
            guard !stopping, runLoop != nil else { return nil }
            stopping = true
            return runLoop
        }
        guard let loop else { return }
        CFRunLoopStop(loop)
        CFRunLoopWakeUp(loop)
        exited.wait()
    }
}

/// One running tap: its core, the thread its source runs on, and the port's teardown. It is
/// the only owner of the tap; releasing it (also without `end()`) disables the tap, ends the
/// thread and invalidates the port, in that order. The thread holds the core until it exits,
/// so the callback's unretained userInfo never outlives it.
final class KeyTapSession: @unchecked Sendable {
    let core: KeyTapCore
    private let thread: RunLoopThread
    private let disable: @Sendable () -> Void
    private let invalidate: @Sendable () -> Void
    private let lock = NSLock()
    private var ended = false

    /// nil when the source could not be installed; the port is invalidated then.
    init?(
        core: KeyTapCore,
        thread: RunLoopThread,
        install: @escaping @Sendable (CFRunLoop) -> Bool,
        disable: @escaping @Sendable () -> Void,
        invalidate: @escaping @Sendable () -> Void
    ) {
        self.core = core
        self.thread = thread
        self.disable = disable
        self.invalidate = invalidate
        guard thread.start(name: "Overhead.KeyTap", retaining: core, install: install) else {
            ended = true
            invalidate()
            return nil
        }
    }

    /// Tears the tap down; the first call answers the system's disable reason, if there was
    /// one, taken only after the tap thread has exited (no callback can add one later).
    @discardableResult
    func end() -> KeyTapStopReason? {
        let first = lock.withLock { () -> Bool in
            defer { ended = true }
            return !ended
        }
        guard first else { return nil }
        disable()
        thread.stop()
        invalidate()
        return core.takeDisableReason()
    }

    deinit {
        end()
    }
}

/// The app's key watcher: an active CGEventTap for NX_SYSDEFINED events whose source lives on
/// its own thread, so a busy main thread never holds up the event stream. A taken key's action
/// reaches the main actor through `DispatchQueue.main.async`. Dropping the watcher drops its
/// session, which tears the tap down.
@MainActor
final class EventTapKeyWatcher: KeyWatcher {
    private var session: KeyTapSession?
    private var token: UUID?
    private var onStopped: (@MainActor @Sendable (KeyTapStopReason) -> Void)?
    private let makeSession: @MainActor (KeyTapCore) -> KeyTapSession?
    private let now: @Sendable () -> UInt64
    /// Set when main runs an action that waited past the stall threshold: every action handed
    /// on at or before this time was queued through the same stall and is dropped.
    private var dropBefore: UInt64?

    var isRunning: Bool { session != nil }
    /// The running tap's decision core (tests drive it as the tap thread would).
    var core: KeyTapCore? { session?.core }

    /// `makeSession` creates the tap for a core and runs it; tests pass a dummy source.
    init(
        makeSession: @escaping @MainActor (KeyTapCore) -> KeyTapSession? = EventTapKeyWatcher.tapSession,
        now: @escaping @Sendable () -> UInt64 = KeyTapCore.uptime
    ) {
        self.makeSession = makeSession
        self.now = now
    }

    /// The real active tap for NX_SYSDEFINED events, its source on its own thread.
    static func tapSession(_ core: KeyTapCore) -> KeyTapSession? {
        let mask = CGEventMask(1) << CGEventMask(EventTapResponse.systemDefinedType)
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: eventTapCallback,
            userInfo: Unmanaged.passUnretained(core).toOpaque()
        ) else {
            LevelLog.log.notice("Key tap could not be created")
            return nil
        }
        let port = UncheckedSendable(tap)
        guard let session = KeyTapSession(
            core: core,
            thread: RunLoopThread(),
            install: { loop in
                guard let source = CFMachPortCreateRunLoopSource(nil, port.value, 0) else { return false }
                CFRunLoopAddSource(loop, source, .commonModes)
                CGEvent.tapEnable(tap: port.value, enable: true)
                return true
            },
            disable: { CGEvent.tapEnable(tap: port.value, enable: false) },
            invalidate: { CFMachPortInvalidate(port.value) }
        ) else {
            LevelLog.log.notice("Key tap thread could not start")
            return nil
        }
        return session
    }

    @discardableResult
    func start(
        _ capabilities: KeyCapabilities,
        onAction: @escaping @MainActor @Sendable (LevelAction, MediaKey) -> Void,
        onStopped: @escaping @MainActor @Sendable (KeyTapStopReason) -> Void
    ) -> Bool {
        stop()
        let token = UUID()
        let now = self.now
        let core = KeyTapCore(
            capabilities: capabilities,
            deliver: { [weak self] action, key in
                let handed = now()
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard let self, self.token == token else { return }
                        // Queued through a stall: dropped, not burst-applied with the rest.
                        // Only a stale action handed after the cutoff moves it; one already
                        // under it is dropped as is, so a fresh press is never caught later.
                        let ranAt = now()
                        if let cutoff = self.dropBefore, handed <= cutoff {
                            self.finished(key)
                        } else if ranAt &- handed > KeyTapCore.stallNanoseconds {
                            self.dropBefore = ranAt
                            self.finished(key)
                        } else {
                            onAction(action, key)
                        }
                    }
                }
            },
            onDisabled: { [weak self] reason in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        // A notice from an earlier tap never stops a newer one; a stop that
                        // came first has reported the reason already.
                        guard let self, self.token == token else { return }
                        self.stop()
                    }
                }
            },
            now: now
        )
        guard let session = makeSession(core) else { return false }
        self.session = session
        self.token = token
        self.onStopped = onStopped
        LevelLog.log.notice("Key tap started")
        return true
    }

    func update(_ capabilities: KeyCapabilities) {
        session?.core.update(capabilities)
    }

    func finished(_ key: MediaKey) {
        session?.core.finished(key)
    }

    /// Every stop path ends here, so a system disable is reported exactly once, by whichever
    /// stop runs first: the queued notice or an earlier stop (a gate check).
    func stop() {
        guard let session else { return }
        let slow = session.core.slowCallbacks
        let reason = session.end()
        let onStopped = self.onStopped
        self.session = nil
        token = nil
        self.onStopped = nil
        LevelLog.log.notice("Key tap stopped; callbacks over 5 ms: \(slow, privacy: .public)")
        if let reason {
            LevelLog.log.notice("Key tap was disabled by the system (\(reason.label, privacy: .public)); it stays off")
            onStopped?(reason)
        }
    }
}

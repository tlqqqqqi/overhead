import AppKit

/// What the shelf hears about drags elsewhere on the Mac.
enum DragSignal: Equatable {
    /// A drag carrying files, links, text or a picture reached the notch.
    case started
    /// That drag ended (dropped anywhere, or cancelled).
    case ended
}

/// "A file drag reached the notch / ended", from any app. A fake in tests.
@MainActor
protocol DragWatching: AnyObject {
    var onSignal: ((DragSignal) -> Void)? { get set }
    /// What the drag under way carries: file URLs and web links, in order. Read once per drag,
    /// on `.started`, to choose the drop tiles; empty when it cannot be read.
    func payload() -> [URL]
    /// The drag pasteboard's change count: every drag session moves it, so a drop's session is
    /// known at drop time even when `.started` was missed.
    var dragSession: Int { get }
    func start()
    func stop()
}

/// One poll of the mouse button, the pointer (global AppKit coordinates, y up) and the drag
/// pasteboard's change count.
struct DragSample: Equatable {
    var buttonDown: Bool
    var location: CGPoint
    var dragCount: Int
}

/// The rule behind `SystemDragWatcher`, plain so tests can drive it tick by tick.
///
/// A drag counts when the drag pasteboard changed since the button was last seen up (a real
/// drag session began, not a text selection), the pointer is within the zone around the notch,
/// and the drag carries files or links. It lasts until the button is seen up again, wherever
/// the pointer goes.
struct DragDetector: Equatable {
    /// How far the zone reaches beside and below the notch, in points.
    static let reach = CGSize(width: 150, height: 120)

    private(set) var isActive = false
    private var wasDown = false
    /// The change count while the button was last up; a press compares against it, so a drag
    /// session that began between two ticks still counts.
    private var countWhileUp: Int?
    private var baseline: Int?
    private var zone: CGRect?

    /// The approach zone in global AppKit coordinates (y up): the notch grown sideways and
    /// downwards.
    static func zone(around notch: CGRect) -> CGRect {
        CGRect(
            x: notch.minX - reach.width,
            y: notch.minY - reach.height,
            width: notch.width + 2 * reach.width,
            height: notch.height + reach.height
        )
    }

    /// `zone` is read once per press; `carriesFiles` (the drag pasteboard's types) only when
    /// everything else already says yes.
    mutating func tick(
        _ sample: DragSample,
        zone: () -> CGRect?,
        carriesFiles: () -> Bool
    ) -> DragSignal? {
        defer { wasDown = sample.buttonDown }
        guard sample.buttonDown else {
            countWhileUp = sample.dragCount
            baseline = nil
            return wasDown ? end() : nil
        }
        if !wasDown {
            baseline = countWhileUp ?? sample.dragCount
            self.zone = zone()
            isActive = false
        }
        guard !isActive,
              let baseline, sample.dragCount != baseline,
              let area = self.zone, area.contains(sample.location),
              carriesFiles()
        else { return nil }
        isActive = true
        return .started
    }

    /// The watcher stopped: an active drag ends now.
    mutating func reset() -> DragSignal? {
        let signal = end()
        self = DragDetector()
        return signal
    }

    private mutating func end() -> DragSignal? {
        guard isActive else { return nil }
        isActive = false
        return .ended
    }
}

/// The Pocket's rule, beside `DragDetector` and sharing its samples, plain so tests can drive it
/// tick by tick.
///
/// A drag is a Pocket candidate while the button is down, the drag pasteboard changed since the
/// button was last seen up (a real drag session, not a text selection) and that session carries
/// readable file URLs. Eligibility is read once per session, retried on the next few ticks
/// (`eligibilityAttempts` in all) because the dragging app may still be writing the pasteboard,
/// then cached; it is never read at frame rate. While live, every sample feeds the
/// `ShakeDetector`. Button up, a new session (the count moves again), the setting off and
/// `reset()` all clear the shake, so it fires at most once per drag session.
///
/// It never says `.started`: the notch path stays `DragDetector`'s alone.
struct PocketCandidate: Equatable {
    /// How many reads of the file URLs one drag session gets before it counts as no files.
    static let eligibilityAttempts = 3

    /// A file drag is under way: the watcher polls fast only while this holds.
    private(set) var isLive = false
    private(set) var shake = ShakeDetector()

    private var wasDown = false
    /// The change count while the button was last up, as in `DragDetector`.
    private var countWhileUp: Int?
    private var baseline: Int?
    /// The drag session the cached eligibility belongs to.
    private var session: Int?
    /// nil while undecided.
    private var eligible: Bool?
    private var attempts = 0

    /// True exactly when this sample completes a shake. `carriesFileURLs` is called only for a
    /// drag session whose eligibility is still undecided.
    mutating func tick(
        _ sample: DragSample,
        time: TimeInterval,
        enabled: Bool,
        carriesFileURLs: () -> Bool
    ) -> Bool {
        defer { wasDown = sample.buttonDown }
        guard sample.buttonDown else {
            countWhileUp = sample.dragCount
            baseline = nil
            endSession()
            return false
        }
        if !wasDown {
            baseline = countWhileUp ?? sample.dragCount
            endSession()
        }
        guard enabled else {
            endSession()
            return false
        }
        guard let baseline, sample.dragCount != baseline else { return false }
        if session != sample.dragCount {
            endSession()
            session = sample.dragCount
        }
        if eligible == nil {
            attempts += 1
            if carriesFileURLs() {
                eligible = true
            } else if attempts >= Self.eligibilityAttempts {
                eligible = false
            }
        }
        guard eligible == true else { return false }
        isLive = true
        return shake.feed(time: time, location: sample.location)
    }

    /// Drops the drag session under way (setting off): not live, shake cleared. The button and
    /// baseline tracking stay, so turning it back on mid-drag picks the session up afresh.
    mutating func endSession() {
        isLive = false
        shake.reset()
        session = nil
        eligible = nil
        attempts = 0
    }

    /// The watcher stopped: forget everything.
    mutating func reset() {
        self = PocketCandidate()
    }
}

/// What `SystemDragWatcher` reads on each poll; a fake in tests.
struct DragProbe {
    /// The mouse button, the pointer (global AppKit coordinates) and the drag pasteboard's count.
    var sample: () -> DragSample
    /// The drag pasteboard carries files, links, text or a picture (its types only): the
    /// notch path's check.
    var carriesFiles: () -> Bool
    /// The drag pasteboard holds at least one readable file URL (web links do not count).
    var carriesFileURLs: () -> Bool
    /// Monotonic seconds.
    var now: () -> TimeInterval

    private static let payloadTypes: Set<NSPasteboard.PasteboardType> = [
        .fileURL, .URL, NSPasteboard.PasteboardType("public.url"),
        // Selected text and pictures dragged from any app land on Files Tray too.
        .string, .rtf, .html, .png, .tiff,
    ]

    /// Whether a drag with these pasteboard types is one the notch's drop tiles take.
    static func carriesPayload(_ types: [NSPasteboard.PasteboardType]) -> Bool {
        !Set(types).isDisjoint(with: payloadTypes)
    }

    @MainActor
    static func system(_ pasteboard: NSPasteboard) -> DragProbe {
        let origin = ContinuousClock.now
        return DragProbe(
            sample: {
                DragSample(
                    buttonDown: NSEvent.pressedMouseButtons & 1 != 0,
                    location: NSEvent.mouseLocation,
                    dragCount: pasteboard.changeCount
                )
            },
            carriesFiles: {
                carriesPayload(pasteboard.types ?? [])
            },
            carriesFileURLs: {
                let urls = pasteboard.readObjects(
                    forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]
                ) as? [URL] ?? []
                return urls.contains { $0.isFileURL && (try? $0.checkResourceIsReachable()) == true }
            },
            now: {
                let elapsed = origin.duration(to: .now).components
                return TimeInterval(elapsed.seconds) + TimeInterval(elapsed.attoseconds) * 1e-18
            }
        )
    }
}

/// Watches drags in other apps by polling the mouse button, the pointer and the drag
/// pasteboard's change count a few times a second. Not an event monitor: a global mouse
/// monitor (`NSEvent.addGlobalMonitorForEvents`) stopped SwiftUI hover from reaching the notch
/// panel, so the panel no longer opened.
/// Drags that start in Overhead itself change nothing here; they need no detection.
///
/// The same samples also drive the Pocket (`pocketEnabled`, `onShake`): while a file drag is
/// held the one timer is swapped for a 60 Hz one so a shake can be seen, and back to the slow
/// one as soon as it is not. Polling has limits it cannot see past:
/// - A button-up missed between two polls (release and a new press within one tick) looks like
///   one long press; a new drag session still restarts the shake because the count moves.
/// - A drag cancelled with Esc while the button stays down leaves the drag pasteboard as it was,
///   so the candidate stays live (and fast) until the button goes up, and a shake in that state
///   still fires.
@MainActor
final class SystemDragWatcher: DragWatching {
    var onSignal: ((DragSignal) -> Void)?
    /// A file drag was shaken; the pointer's location in global AppKit coordinates (y up).
    /// Fires at most once per drag session.
    var onShake: ((CGPoint) -> Void)?
    /// Pocket detection. Off: no eligibility reads, no fast polling, no shake, and a drag under
    /// way is dropped. Off until the owner turns it on from the setting.
    var pocketEnabled = false {
        didSet {
            guard pocketEnabled != oldValue else { return }
            if !pocketEnabled { candidate.endSession() }
            reschedule()
        }
    }
    /// Asked when a shake completes; true swallows it (a drag that started in Overhead's own
    /// Pocket).
    var suppressShake: () -> Bool = { false }

    /// Fast enough to open the panel before a dragged file arrives, cheap enough to run always.
    static let interval: TimeInterval = 0.12
    static let tolerance: TimeInterval = 0.03
    /// While a Pocket candidate is live: fine enough to see the legs of a shake.
    static let fastInterval: TimeInterval = 1.0 / 60
    static let fastTolerance: TimeInterval = 0.002

    /// The running timer's interval; nil when stopped.
    private(set) var pollInterval: TimeInterval?

    private var detector = DragDetector()
    private var candidate = PocketCandidate()
    private var timer: Timer?
    private let dragPasteboard: NSPasteboard
    private let probe: DragProbe

    init() {
        let pasteboard = NSPasteboard(name: .drag)
        dragPasteboard = pasteboard
        probe = .system(pasteboard)
    }

    /// Polls `probe` instead of the system; `payload()` and `dragSession` still read the real
    /// drag pasteboard.
    init(probe: DragProbe) {
        dragPasteboard = NSPasteboard(name: .drag)
        self.probe = probe
    }

    func start() {
        guard timer == nil else { return }
        schedule(Self.interval)
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        pollInterval = nil
        candidate.reset()
        if let signal = detector.reset() { onSignal?(signal) }
    }

    /// One poll; the timer calls it.
    func poll() {
        let sample = probe.sample()
        let signal = detector.tick(sample, zone: Self.currentZone, carriesFiles: probe.carriesFiles)
        let shook = candidate.tick(
            sample, time: probe.now(), enabled: pocketEnabled, carriesFileURLs: probe.carriesFileURLs
        )
        reschedule()
        if let signal { onSignal?(signal) }
        if shook, !suppressShake() { onShake?(sample.location) }
    }

    /// One timer at a time: fast while a candidate is live, slow otherwise; nothing when stopped.
    private func reschedule() {
        guard timer != nil else { return }
        let wanted = candidate.isLive ? Self.fastInterval : Self.interval
        if wanted != pollInterval { schedule(wanted) }
    }

    private func schedule(_ interval: TimeInterval) {
        timer?.invalidate()
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.poll() }
        }
        timer.tolerance = interval == Self.fastInterval ? Self.fastTolerance : Self.tolerance
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        pollInterval = interval
    }

    var dragSession: Int { dragPasteboard.changeCount }

    /// The drag pasteboard's URLs. Only the general pasteboard asks before a programmatic read
    /// (`NSPasteboard.AccessBehavior`); this one is always allowed.
    func payload() -> [URL] {
        (dragPasteboard.readObjects(forClasses: [NSURL.self], options: nil) as? [URL]) ?? []
    }

    private static func currentZone() -> CGRect? {
        let screens = NSScreen.screens.map(ScreenSnapshot.init)
        return NotchGeometry.notchScreen(in: screens).map { DragDetector.zone(around: $0.notch) }
    }
}

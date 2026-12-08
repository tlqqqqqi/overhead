import AppKit
import Observation
import SwiftUI

/// What a live feature shows in a shoulder or the island (DESIGN.md, Shoulder item). Owning
/// both shoulders, `lead` goes left and `trail` right; sharing them or in the island, the
/// compact form shows `lead`, plus the value when `compactShowsValue`.
struct ShoulderContent: Equatable {
    enum Lead: Equatable {
        case symbol(String)
        /// The album artwork tile: the image, or a placeholder tile when there is none.
        case artwork(ArtworkImage? = nil)
        /// An 18 pt progress ring in the tint (timer, download): 0...1, or nil
        /// when the amount is unknown - then a short arc travels round the ring.
        case ring(progress: Double?)
        /// An image from the app's asset catalog: `template` tints it like a symbol, otherwise
        /// it keeps its own colours (a provider logo).
        case image(name: String, template: Bool)
    }

    enum Trail: Equatable {
        case value(String)
        /// Live sound bars: generated, or following `SoundLevels` when the module measures the
        /// real audio.
        case waveform(SoundLevels? = nil)
        case symbol(String)
        /// An asset-catalog image, as `Lead.image`.
        case image(name: String, template: Bool)

        /// What kind of thing shows: a change of kind cross-fades, a new value of the same kind
        /// updates in place.
        var kind: String {
            switch self {
            case .value: "value"
            case .waveform: "waveform"
            case .symbol(let name): "symbol.\(name)"
            case .image(let name, _): "image.\(name)"
            }
        }
    }

    var lead: Lead
    var trail: Trail?
    var tint: Color = .white
    var compactShowsValue = true
    var alertDot = false
    /// Alone in the notch, show the compact form on the right shoulder only instead of
    /// splitting lead and trail across both sides (system alerts).
    var oneSided = false
    /// How many of the feature run at once (parallel downloads): a small badge beside the
    /// lead, nil for one.
    var count: Int? = nil
}

/// An image in shoulder content; equal when it is the same image object.
struct ArtworkImage: Equatable {
    let image: NSImage
    init(_ image: NSImage) { self.image = image }
    static func == (a: ArtworkImage, b: ArtworkImage) -> Bool { a.image === b.image }
}

/// Measured loudness for the sound bars: five values 0...1, low to high frequencies. The
/// module that measures audio writes `bars` (about 30 times a second); the shell's bars follow
/// without the module calling `changed()`. Empty means "no measurement": bars are generated.
@MainActor
@Observable
final class SoundLevels: Equatable {
    var bars: [Double] = []
    nonisolated static func == (a: SoundLevels, b: SoundLevels) -> Bool { a === b }
}

/// The one action a live feature reveals in place when its shoulder or island is hovered
/// (music: play/pause). Pointer only: it never takes keyboard focus or opens the panel.
struct ShoulderAction {
    var symbol: String
    /// For VoiceOver.
    var label: String
    var perform: @MainActor () -> Void
}

/// A module's own tab in the open panel.
struct ModuleSection {
    var id: SectionID
    /// Shown in the pill when selected.
    var title: String
    /// SF Symbol in the pill.
    var symbol: String
    /// The open body's size for this section, camera strip included; the shell clamps it to
    /// `ShellLook.openMinSize ... openMaxSize` and resizes with a spring on switch.
    var size: CGSize = ShellLook.openSize
    /// A count on the pill tab's icon (the Shelf's files); nil or 0 shows none.
    var badge: Int? = nil
    /// Rendered inside the body, below the camera, with the shell's side padding.
    var content: @MainActor () -> AnyView
}

/// A glance on Home: a row of widgets side by side at their natural widths. A module may
/// offer several (calendar: events, tasks); which ones show is the Home list's choice.
struct ModuleWidget {
    /// Stable and unique across modules; the key in the Home order. A module's main widget
    /// uses the module id ("music"), further ones a dotted name ("agents.usage").
    var id: String
    /// Its name in the Home editor (Settings).
    var title: String
    /// Natural width in points; Home sets the height (`HomeLayout.contentHeight`).
    var width: CGFloat
    var content: @MainActor () -> AnyView
}

/// One thing a module shows in the closed notch: a shoulder or the island, placed by
/// `LiveLayout` by its kind's priority.
struct LiveItem {
    var feature: LiveFeature
    var shoulder: ShoulderContent
    /// Shown when an urgent kind (tier 1-2) first appears; the text falls back to the kind.
    var peek: PeekItem?
    /// Revealed on hover in the closed notch.
    var action: ShoulderAction?
    /// False when the module announces the item itself: the shell then never peeks it on
    /// appearing, not even when it re-enters the layout.
    var announces = true
    /// The live-state notice it belongs to (`NotchModule.notices`); nil is the module's
    /// catch-all. Its `peek` carries its own notice, else it shares this one.
    var notice: String? = nil
}

/// How much of a module is on screen. Poll, animate and subscribe only as far as this needs.
enum ModuleVisibility: Equatable {
    /// The panel is closed, or another section is shown. Live items may still be in the notch.
    case hidden
    /// Home is shown and one of the module's widgets is on it.
    case glance
    /// The module's own section is shown.
    case full
}

/// The answer to `ModuleContext.startTimer`: the Timer took it, or it is busy (a countdown or
/// stopwatch runs or is paused, or the alarm rings) - or there is no Timer.
enum TimerStartResult: Equatable {
    case started
    case busy
}

/// Who started a countdown: the module, its section (where the finish peek opens) and the
/// module's own id for the item (a task). Saved with the countdown.
struct TimerOrigin: Codable, Equatable {
    var moduleID: String
    var sectionID: String?
    var id: String

    var section: SectionID? { sectionID.map(SectionID.init) }
}

/// The module that runs countdowns for others (the Timer). ModuleHost routes
/// `ModuleContext.startTimer` to it; no other module holds a reference to it.
@MainActor
protocol TimerProviding: AnyObject {
    func startTimer(minutes: Int, label: String, origin: TimerOrigin) -> TimerStartResult
}

/// A module told when a countdown it started finishes (`originID` is what it passed).
@MainActor
protocol TimerFinishReceiving: AnyObject {
    func timerFinished(originID: String)
}

/// What a module may ask of the shell. Handed over once, in `attach`.
@MainActor
final class ModuleContext {
    private let onChanged: () -> Void
    private let onPeek: (PeekItem) -> Void
    private let onShowSection: (SectionID) -> Void
    private let onHoldOpen: (Bool, SectionID?) -> Void
    private let onLevel: (LevelItem) -> Void
    private let onWithdraw: (String) -> Void
    private let onKeyboard: (@escaping (KeyboardSessionEnd) -> Void) -> KeyboardSession?
    private let onStartTimer: (Int, String, String) -> TimerStartResult
    private let onTimerFinished: (TimerOrigin) -> Void
    /// The shell clock, in seconds; a fake in tests. Use it instead of `Date()` for anything a
    /// test must control.
    let now: () -> TimeInterval
    /// Settings: the module's notices and small values (`settingsContent`) are read and
    /// written here. Built before any module attaches.
    let settings: SettingsStore

    init(
        now: @escaping () -> TimeInterval,
        settings: SettingsStore = SettingsStore(backend: InMemorySettingsBackend()),
        changed: @escaping () -> Void,
        peek: @escaping (PeekItem) -> Void,
        showSection: @escaping (SectionID) -> Void,
        holdOpen: @escaping (Bool, SectionID?) -> Void,
        level: @escaping (LevelItem) -> Void = { _ in },
        withdraw: @escaping (String) -> Void = { _ in },
        keyboard: @escaping (@escaping (KeyboardSessionEnd) -> Void) -> KeyboardSession? = { _ in nil },
        startTimer: @escaping (Int, String, String) -> TimerStartResult = { _, _, _ in .busy },
        timerFinished: @escaping (TimerOrigin) -> Void = { _ in }
    ) {
        self.now = now
        self.settings = settings
        onStartTimer = startTimer
        onTimerFinished = timerFinished
        onKeyboard = keyboard
        onWithdraw = withdraw
        onLevel = level
        onChanged = changed
        onPeek = peek
        onShowSection = showSection
        onHoldOpen = holdOpen
    }

    /// The module's section, widget or live items changed: the shell reads them again.
    /// SwiftUI content that observes the module's own state updates without this.
    func changed() { onChanged() }

    /// Announce a peek-only event (track changed, timer finished). Same-key peeks coalesce.
    func peek(_ item: PeekItem) { onPeek(item) }

    /// Drop a peek with this key that still waits in the queue; one already showing stays.
    func withdrawPeek(_ key: String) { onWithdraw(key) }

    /// Show the volume or brightness strip in the closed notch, or update it in place; it hides
    /// on its own shortly after the last call.
    func showLevel(_ item: LevelItem) { onLevel(item) }

    /// Switch the open panel to a section (a widget's "show more").
    func showSection(_ id: SectionID) { onShowSection(id) }

    /// Open the panel and keep it open wherever the pointer is, optionally on a section, until
    /// called again with `false`. Only for something the user is doing right now that needs
    /// the panel (a file drag heading to the notch); always release it.
    func holdPanelOpen(_ held: Bool, showing section: SectionID? = nil) { onHoldOpen(held, section) }

    /// Take the keyboard for one edit (quick add), only on an explicit click in the module's
    /// own open section: the panel becomes key and stays open until the session ends. End it
    /// with `end()` on Add, Cancel or Esc. `onEnd` runs once with the reason - also when the
    /// user switches tab, clicks outside the panel or another app, or the notch screen goes -
    /// so the module can keep its draft. Nil when the panel is not open. A second session
    /// replaces the first (`.replaced`). The panel never becomes key without one.
    func beginKeyboardSession(onEnd: @escaping (KeyboardSessionEnd) -> Void) -> KeyboardSession? {
        onKeyboard(onEnd)
    }

    /// Start Overhead's Timer for `minutes`, labelled (shoulder and finish peek), on behalf of
    /// this module. Refused (`.busy`) while a countdown or stopwatch runs or is paused, or the
    /// alarm rings: never replaces what the user is timing. When it finishes, the finish peek
    /// opens this module's section and the module, if it is a `TimerFinishReceiving`, gets
    /// `timerFinished(originID:)`.
    func startTimer(minutes: Int, label: String, originID: String) -> TimerStartResult {
        onStartTimer(minutes, label, originID)
    }

    /// For the Timer only: a countdown started through `startTimer` finished; the host tells
    /// the module that started it.
    func timerFinished(_ origin: TimerOrigin) { onTimerFinished(origin) }

    /// Open the panel on a section for a click in the closed notch; it then closes by the
    /// usual hover rules.
    func openPanel(showing section: SectionID) {
        onHoldOpen(true, section)
        onHoldOpen(false, nil)
    }
}

/// The one interface every module plugs into the shell through (docs/modules.md). Everything
/// is optional: a module offers a section, a Home widget, live items, or any mix.
@MainActor
protocol NotchModule: AnyObject {
    /// Stable, unique: "music", "timer".
    var id: String { get }
    /// The module's tab; nil leaves the pill.
    var section: ModuleSection? { get }
    /// The glances it can put on Home now; empty shows nothing there.
    var widgets: [ModuleWidget] { get }
    /// What is live in the closed notch now.
    var liveItems: [LiveItem] { get }
    /// Called once at registration, before anything is read.
    func attach(_ context: ModuleContext)
    /// Called when the module's visibility changes; starts as `.hidden`.
    func visibilityChanged(_ visibility: ModuleVisibility)
    /// Every live state, peek and level strip it can raise, each with a switch in Settings.
    /// Items name theirs by id; an item without one, or a module that declares none, uses the
    /// catch-all (`Notice.catchAll`).
    var notices: [Notice] { get }
    /// Called once after attaching with whether the module is in use, then on each change. Not
    /// in use: its tab is hidden, none of its widgets is on Home and every notice is off. It
    /// stops and starts optional work (polling, sampling, watching) idempotently and cancels
    /// stale completions; owed work goes on (a running countdown, a waiting approval). On
    /// resuming it takes a silent baseline, so resuming never peeks.
    func usageChanged(_ inUse: Bool)
    /// The module's own Settings page of small values, read and written through
    /// `context.settings`; nil when it has none.
    var settingsContent: AnyView? { get }
}

extension NotchModule {
    var section: ModuleSection? { nil }
    var widgets: [ModuleWidget] { [] }
    var liveItems: [LiveItem] { [] }
    func attach(_ context: ModuleContext) {}
    func visibilityChanged(_ visibility: ModuleVisibility) {}
    var notices: [Notice] { [] }
    func usageChanged(_ inUse: Bool) {}
    var settingsContent: AnyView? { nil }
}

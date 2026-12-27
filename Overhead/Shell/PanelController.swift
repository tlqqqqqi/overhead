import AppKit
import Observation
import SwiftUI

/// The window the controller drives; `NotchPanel` in the app, a spy in tests.
@MainActor
protocol NotchPanelHosting: AnyObject {
    var isVisible: Bool { get }
    func place(frame: CGRect)
    func orderFront()
    func orderOut()
    /// Mirrors `canBecomeKey`: false except during a keyboard session.
    var allowsKey: Bool { get set }
    var isKey: Bool { get }
    /// Makes the panel key (it is already on screen); does nothing while `allowsKey` is false.
    func takeKeyboard()
    /// Drops the first responder and resigns key, which returns the keyboard to the app that
    /// had it. The previous app is not reactivated.
    func giveKeyboardBack()
    /// Called whenever the panel stops being key, by `giveKeyboardBack` or by another window.
    var onResignKey: (() -> Void)? { get set }
}

@MainActor
protocol ShellCancellable {
    func cancel()
}

/// Runs a closure at a moment on the shell clock; the run loop in the app, a spy in tests.
@MainActor
protocol ShellScheduling {
    func schedule(at deadline: TimeInterval, _ action: @escaping () -> Void) -> ShellCancellable
}

/// Owns the notch panel's life and drives the shell rules: it places the panel on the notch
/// screen from injected screen snapshots, feeds pointer regions and peeks to `HoverIntent` and
/// `ShellMachine`, schedules their timers, and cancels all pending work when the panel hides.
@MainActor
@Observable
final class PanelController {
    /// The notch in the panel's SwiftUI coordinates, nil while hidden.
    private(set) var notchInPanel: CGRect?
    private(set) var shell = ShellMachine()
    /// Where live features sit in the closed notch; nowhere while a full-screen video plays.
    var live: LiveLayout { isVideoPlaying ? .empty : layout }
    /// The live features' places, kept up to date under a video too.
    private var layout = LiveLayout.empty
    /// A video plays full screen on the notch screen (`FullScreenVideoWatcher`).
    private(set) var isVideoPlaying = false
    /// What may still peek over it, from Settings.
    private(set) var videoNotices = VideoNotices.urgent
    /// The open panel's sections and which one the pill shows.
    private(set) var selection = SectionSelection(sections: [])
    /// The pill's sections, Home first, as the modules offer them.
    private(set) var sections: [ModuleSection] = []
    /// Called when the shell opens or closes or the shown section changes.
    @ObservationIgnored var onPresentationChange: (() -> Void)?

    /// About how long the close spring takes to settle; the selection resets after it.
    static let closeAnimationTime: TimeInterval = 0.5

    /// What each live feature shows in a shoulder or the island.
    var shoulderContent: [FeatureKind: ShoulderContent] = [:]
    /// The action each live feature reveals when its shoulder or island is hovered.
    var shoulderActions: [FeatureKind: ShoulderAction] = [:]
    /// The live slot under the pointer while closed.
    private(set) var hoveredSlot: LiveSlot?
    /// The ranking of live features, from Settings; change it with `setPriorityOrder`.
    private(set) var priorityOrder = FeatureKind.defaultOrder
    /// The springs the shell moves with, from Settings.
    var motion = MotionPreset.default
    /// Tabs hidden in Settings: out of the pill, but a drag hold may still show one.
    private(set) var hiddenSections: [ModuleSection] = []
    /// The pill's width, measured by the view once laid out; used for hover regions.
    var pillWidth: CGFloat = 140
    /// Edit mode in the panel (`EditSession`): tabs and Home widgets shake and can be removed,
    /// restored and reordered. It holds the panel open apart from the drag hold and keyboard.
    private(set) var edit = EditSession()
    /// Which + list is open while editing.
    private(set) var editChooser: EditChooser?
    /// The edit footprint beyond the pill (Done, the + buttons, the open list), measured by the
    /// view in panel coordinates: inside for clicks and keep-open.
    var editFootprint: [EditPart: CGRect] = [:]
    /// Home's widgets as shown, left to right, and the hidden ones a + brings back.
    private(set) var homeWidgets: [EditChoice] = []
    private(set) var hiddenWidgets: [EditChoice] = []
    /// Empty places a removal left in Home's row while editing; cleared when editing
    /// ends. The host re-lays Home out on each change.
    private(set) var homeSlots: [HomeSlot] = [] {
        didSet { if homeSlots != oldValue { onHomeSlotsChange?() } }
    }
    /// The slot the open widgets list fills; nil when the list came from the +.
    private(set) var chooserSlot: HomeSlot?
    /// Called when `homeSlots` changes; the host refreshes Home.
    @ObservationIgnored var onHomeSlotsChange: (() -> Void)?
    /// Receives each edit; the host writes it to Settings.
    @ObservationIgnored var onEditChange: ((EditChange) -> Void)?
    /// The gear menu's "Settings..." (the Settings window).
    @ObservationIgnored var openSettings: (() -> Void)?
    /// The Update button beside the gear; nil where there is no updater (tests).
    var updater: Updater?
    /// The bolt beside the gear on Home; nil hides it (tests).
    var keepAwake: KeepAwake?

    @ObservationIgnored private var hover = HoverIntent()
    @ObservationIgnored private let panelHeight: CGFloat
    @ObservationIgnored private let screens: () -> [ScreenSnapshot]
    @ObservationIgnored private let clock: () -> TimeInterval
    @ObservationIgnored private let mouseLocation: () -> CGPoint
    @ObservationIgnored private let scheduler: ShellScheduling
    @ObservationIgnored private let makePanel: () -> NotchPanelHosting
    @ObservationIgnored private var panel: NotchPanelHosting?
    @ObservationIgnored private var placedFrame: CGRect?
    @ObservationIgnored private var hoverTimer: (id: UInt64, handle: ShellCancellable)?
    @ObservationIgnored private var shellTimer: (id: UInt64, handle: ShellCancellable)?
    @ObservationIgnored private var liveTimer: ShellCancellable?
    @ObservationIgnored private var closeAnimationTimer: ShellCancellable?
    @ObservationIgnored private var liveFeatures: [LiveFeature] = []
    @ObservationIgnored private var peekTexts: [FeatureKind: String] = [:]
    @ObservationIgnored private var peekSymbols: [FeatureKind: (String, Color)] = [:]
    /// A whole peek per kind (logo, section included); wins over the text and symbol above.
    @ObservationIgnored private var peekItems: [FeatureKind: PeekItem] = [:]
    /// Kinds whose module announces them itself, or whose peek is switched off: no peek when
    /// they appear.
    @ObservationIgnored private var silentKinds: Set<FeatureKind> = []
    /// The notice each live kind's appearance peek belongs to.
    @ObservationIgnored private var livePeekNotices: [FeatureKind: String] = [:]
    /// The notice of each peek key requested, so switching a notice off can find its peeks.
    @ObservationIgnored private var peekNotices: [String: String] = [:]
    /// The notice of the level strip last shown.
    @ObservationIgnored private var levelNotice: String?
    /// The visible sections and a hidden one a hold shows (Shelf drop tiles).
    @ObservationIgnored private var shownSections: [ModuleSection] = []
    @ObservationIgnored private var heldHiddenSection: SectionID?
    /// The pointer rests on the notch, a shoulder or the island: the live layout holds still.
    @ObservationIgnored private var pointerOverNotch = false
    /// A new ranking arrived while the pointer rested on the notch: applied when it leaves.
    @ObservationIgnored private var reorderPending = false
    /// A module holds the panel open (a file drag is under way), wherever the pointer is.
    @ObservationIgnored private var isHeldOpen = false
    /// The open keyboard session, if any. It holds the panel open apart from the drag hold,
    /// so neither releases the other.
    @ObservationIgnored private var keyboard: KeyboardSession?
    /// True while `hide()` tears the panel down: no session may start from an `onEnd` then.
    @ObservationIgnored private var isHiding = false
    @ObservationIgnored private let editMonitor: EditEventMonitoring
    /// Shown by `holdOpenAnywhere` on a screen without a notch: hidden again once closed.
    @ObservationIgnored private var isWithoutNotch = false
    @ObservationIgnored private var longPressTimer: ShellCancellable?
    /// The section shown when the panel last closed; the toggle shortcut opens on it.
    /// Opened by a global shortcut: the panel is key (Esc and a click elsewhere close it).
    @ObservationIgnored private var isShortcutOpen = false
    /// Opened by a shortcut and the pointer has not come yet: open wherever the pointer is.
    @ObservationIgnored private var isShortcutHeld = false
    @ObservationIgnored private let shortcutMonitor: EditEventMonitoring

    init(
        panelHeight: CGFloat,
        screens: @escaping () -> [ScreenSnapshot],
        clock: @escaping () -> TimeInterval,
        mouseLocation: @escaping () -> CGPoint,
        scheduler: ShellScheduling,
        makePanel: @escaping () -> NotchPanelHosting,
        editMonitor: EditEventMonitoring? = nil,
        shortcutMonitor: EditEventMonitoring? = nil
    ) {
        self.editMonitor = editMonitor ?? AppEditMonitor()
        self.shortcutMonitor = shortcutMonitor ?? AppEditMonitor()
        self.panelHeight = panelHeight
        self.screens = screens
        self.clock = clock
        self.mouseLocation = mouseLocation
        self.scheduler = scheduler
        self.makePanel = makePanel
    }

    /// Call at launch and on every screen-parameter change; repeated calls are harmless.
    func screensChanged() {
        guard let (screen, notch) = NotchGeometry.notchScreen(in: screens()) else {
            hide()
            return
        }
        isWithoutNotch = false
        place(on: NotchGeometry.panelFrame(on: screen, height: panelHeight), notch: notch)
    }

    /// Puts the panel at `frame` around `notch` (global AppKit rects) and shows it.
    private func place(on frame: CGRect, notch: CGRect) {
        let panel = self.panel ?? makePanel()
        if self.panel == nil {
            panel.onResignKey = { [weak self] in
                self?.endKeyboard(.resignedKey)
                // Another app or window took the keyboard: a click outside.
                self?.endEditing(.outsideClick)
                if self?.isShortcutOpen == true { self?.closeByShortcut() }
            }
        }
        self.panel = panel
        if placedFrame != frame {
            panel.place(frame: frame)
            placedFrame = frame
        }
        notchInPanel = NotchGeometry.local(notch, in: frame)
        if !panel.isVisible {
            panel.orderFront()
            resolveLive()
            recheckPointer()   // the pointer may already rest on the notch
        }
    }

    /// The hover regions under the pointer now.
    func pointer(in regions: Set<HoverRegion>) {
        guard notchInPanel != nil else { return }
        // The pointer reached the panel opened by a shortcut: hover rules from now on.
        if isShortcutHeld, !regions.isDisjoint(with: [.trigger, .keepOpen]) { isShortcutHeld = false }
        let held = isHeldOpen || keyboard != nil || edit.isEditing || isShortcutHeld
        hover.pointer(in: held ? regions.union([.keepOpen]) : regions, at: clock())
        syncTimers()
        let overNotch = !regions.isDisjoint(with: [.trigger, .liveItem])
        if overNotch != pointerOverNotch {
            pointerOverNotch = overNotch
            if !overNotch {
                // Changes held during the hover settle now.
                if reorderPending { rearrangeLive() } else { resolveLive() }
            }
        }
    }

    /// The action revealed under the pointer, in place of the slot's content. A feature owning
    /// both shoulders reveals it on the right only, where its trail (the sound bars) is.
    var hoverAction: (slot: LiveSlot, action: ShoulderAction)? {
        guard shell.state == .closed, let slot = hoveredSlot, let kind = live.kind(in: slot),
              let action = shoulderActions[kind]
        else { return nil }
        if case .single = live.shoulders, slot != .island {
            // Over the trail; over the lead when there is no trail (an approval's logo).
            let content = shoulderContent[kind]
            let onLead = content != nil && content?.trail == nil && content?.oneSided == false
            if slot != (onLead ? .left : .right) { return nil }
        }
        return (slot, action)
    }

    /// A click on the revealed action. The shell stays closed and focus stays where it was.
    func performHoverAction() {
        hoverAction?.action.perform()
    }

    /// Shows a section. A hidden tab's actions (a finish peek, a widget's "show more") open
    /// Home instead.
    func select(_ section: SectionID) {
        let target = sections.contains(where: { $0.id == section }) ? section : SectionID.home
        selection.select(target)
        endKeyboardIfSectionChanged()
        onPresentationChange?()
    }

    /// Lets the panel take the keyboard for one edit in the open panel's current section: it
    /// may become key, is made key and stays open until the session ends (`KeyboardSessionEnd`).
    /// Nil while the panel is hidden or not open. One session at a time: a second request
    /// replaces the first, which ends with `.replaced` while the panel stays key.
    /// `section` is the asking module's own section: a request from any other tab is refused.
    func beginKeyboardSession(
        for section: SectionID? = nil, onEnd: @escaping (KeyboardSessionEnd) -> Void
    ) -> KeyboardSession? {
        guard !isHiding, !edit.isEditing, notchInPanel != nil, shell.state == .open, let panel else { return nil }
        if let section, section != selection.selected { return nil }
        let previous = keyboard
        let session = KeyboardSession(section: selection.selected, onEnd: onEnd) { [weak self] in
            guard self?.keyboard === $0 else { return }
            self?.endKeyboard(.ended)
        }
        keyboard = session
        previous?.finish(.replaced)
        // The replaced session's onEnd may have switched tab or hidden the panel, ending this
        // one already: then the panel must stay unable to take key.
        guard keyboard === session, self.panel === panel, shell.state == .open else { return nil }
        stopShortcutHold()
        panel.allowsKey = true
        if !panel.isKey { panel.takeKeyboard() }
        recheckPointer()
        return session
    }

    /// Releases the keyboard and its hold, then tells the module why.
    private func endKeyboard(_ reason: KeyboardSessionEnd) {
        guard let session = keyboard else { return }
        keyboard = nil   // first: resigning below reports back through onResignKey
        if let panel {
            panel.allowsKey = false
            if panel.isKey { panel.giveKeyboardBack() }
        }
        if reason != .panelHidden { recheckPointer() }
        session.finish(reason)
    }

    private func endKeyboardIfSectionChanged() {
        guard let keyboard, keyboard.section != selection.selected else { return }
        endKeyboard(.sectionChanged)
    }

    /// Opens the panel and keeps it open regardless of the pointer, optionally on a section,
    /// until released; then the usual hover rules decide (a pointer elsewhere starts the close
    /// grace). For a file drag heading to the notch.
    func holdOpen(_ held: Bool, showing section: SectionID? = nil) {
        guard notchInPanel != nil else { return }
        isHeldOpen = held
        guard held else {
            // A hidden tab the hold showed stays while the panel is open (a click that opens
            // it releases at once) and goes when the panel has closed.
            recheckPointer()
            return
        }
        // A hidden tab a hold asks for (a file drag to the Shelf) shows while held.
        if let section, hiddenSections.contains(where: { $0.id == section }), heldHiddenSection != section {
            heldHiddenSection = section
            publishSections()
        }
        if shell.state != .open {
            hover.shellDidOpen()
            shell.apply(.open, at: clock())
            followShell(wasOpen: false)
        }
        if let section { select(section) }
        syncTimers()
    }

    /// `holdOpen`, also with no notch screen (the Pocket's Convert picker). There the
    /// panel is first placed across the top of the main screen, around a notch-sized gap at its
    /// middle, and leaves again once released and closed.
    func holdOpenAnywhere(_ held: Bool, showing section: SectionID? = nil) {
        if held, notchInPanel == nil, let screen = screens().first {
            let frame = NotchGeometry.panelFrame(on: screen, height: panelHeight)
            let gap = CGRect(
                x: screen.frame.midX - Self.standInNotch.width / 2, y: screen.frame.maxY - Self.standInNotch.height,
                width: Self.standInNotch.width, height: Self.standInNotch.height
            )
            place(on: frame, notch: gap)
            isWithoutNotch = true
        }
        holdOpen(held, showing: section)
    }

    /// The gap the panel opens around on a screen without a notch.
    static let standInNotch = CGSize(width: 180, height: 24)

    /// The sections on offer changed; a vanished selection moves on (`SectionSelection`).
    func setSections(_ new: [ModuleSection], hidden: [ModuleSection] = []) {
        shownSections = new
        hiddenSections = hidden
        if let held = heldHiddenSection, !hidden.contains(where: { $0.id == held }) { heldHiddenSection = nil }
        publishSections()
    }

    private func publishSections() {
        let held = heldHiddenSection.flatMap { id in hiddenSections.first { $0.id == id } }
        let new = shownSections + (held.map { [$0] } ?? [])
        sections = new
        selection.sectionsChanged(new.map(\.id))
        endKeyboardIfSectionChanged()
        onPresentationChange?()
    }

    var selectedSection: ModuleSection? {
        sections.first { $0.id == selection.selected }
    }

    /// The open body's size: the selected section's, clamped.
    var openSize: CGSize {
        ShellLook.clampedOpenSize(selectedSection?.size ?? ShellLook.openSize)
    }

    /// The live features now, with the message each urgent one peeks with when it appears.
    func setLive(
        _ features: [LiveFeature],
        peekText: [FeatureKind: String] = [:],
        peekSymbol: [FeatureKind: (String, Color)] = [:],
        peeks: [FeatureKind: PeekItem] = [:],
        silent: Set<FeatureKind> = [],
        peekNotices: [FeatureKind: String] = [:]
    ) {
        liveFeatures = features
        silentKinds = silent
        livePeekNotices.merge(peekNotices) { _, new in new }
        peekItems.merge(peeks) { _, new in new }
        peekTexts.merge(peekText) { _, new in new }
        peekSymbols.merge(peekSymbol) { _, new in new }
        resolveLive()
    }

    /// The pointer moved over a drawn shape (panel coordinates), or left every shape (nil).
    func pointerMoved(to point: CGPoint?) {
        guard let notch = notchInPanel else { return }
        let regions = point.map {
            ShellLook.regions(
                at: $0, state: shell.state, notch: notch, live: live, pillWidth: pillWidth, openSize: openSize,
                extra: edit.isEditing ? Array(editFootprint.values) : []
            )
        } ?? []
        let slot = point.flatMap { ShellLook.liveSlot(at: $0, notch: notch, live: live) }
        if slot != hoveredSlot { hoveredSlot = slot }
        pointer(in: regions)
    }

    /// Reads the pointer again without a move: call when the panel shows or the shape changes
    /// under a still pointer, since no hover event arrives then.
    func recheckPointer() {
        guard let frame = placedFrame, notchInPanel != nil else { return }
        let local = NotchGeometry.local(mouseLocation(), in: frame)
        let inside = CGRect(origin: .zero, size: frame.size).contains(local)
        pointerMoved(to: inside ? local : nil)
    }

    /// `notice` is the notice it belongs to, already found on by the host.
    func requestPeek(_ item: PeekItem, notice: String? = nil) {
        guard notchInPanel != nil, !isVideoPlaying || videoNotices.allows(notice) else { return }
        peekNotices[item.key] = notice
        shell.requestPeek(item, at: clock())
        syncTimers()
    }

    /// Drops a waiting peek with this key.
    func withdrawPeek(_ key: String) {
        shell.withdrawPeek(key)
    }

    /// Shows the volume or brightness strip, or updates it in place (`ShellMachine.showLevel`).
    func showLevel(_ item: LevelItem, notice: String? = nil) {
        guard notchInPanel != nil else { return }
        levelNotice = notice
        shell.showLevel(item, at: clock())
        syncTimers()
    }

    /// Notices just switched off (`isOff`): their peeks leave the queue and the screen, and so
    /// does the level strip.
    func withdrawNotices(_ isOff: (String) -> Bool) {
        let keys = Set(peekNotices.filter { isOff($0.value) }.keys)
        let level = levelNotice.map(isOff) ?? false
        guard !keys.isEmpty || level else { return }
        shell.drop(keys: keys, level: level, at: clock())
        syncTimers()
    }

    /// A full-screen video started or ended. While it plays the live features and every peek
    /// `videoNotices` does not allow stay hidden; hovering the notch still opens the panel, and
    /// the level strip still answers its keys.
    func setVideoPlaying(_ playing: Bool) {
        guard playing != isVideoPlaying else { return }
        isVideoPlaying = playing
        dropPeeksOverVideo()
    }

    func setVideoNotices(_ choice: VideoNotices) {
        guard choice != videoNotices else { return }
        videoNotices = choice
        dropPeeksOverVideo()
    }

    private func dropPeeksOverVideo() {
        guard isVideoPlaying else { return }
        let keys = Set(peekNotices.filter { !videoNotices.allows($0.value) }.keys)
        shell.drop(keys: keys, level: false, at: clock())
        syncTimers()
    }

    private func hide() {
        isHiding = true
        defer { isHiding = false }
        endEditing(.screenGone)
        endKeyboard(.panelHidden)
        endShortcutOpen()
        closeAnimationTimer?.cancel()
        closeAnimationTimer = nil
        selection = SectionSelection(sections: selection.sections)
        liveTimer?.cancel()
        liveTimer = nil
        layout = .empty
        isHeldOpen = false
        if heldHiddenSection != nil {
            heldHiddenSection = nil
            publishSections()
        }
        hoveredSlot = nil
        pointerOverNotch = false
        reorderPending = false
        hoverTimer?.handle.cancel()
        shellTimer?.handle.cancel()
        hoverTimer = nil
        shellTimer = nil
        hover.shellDidClose()
        shell = ShellMachine(
            peekDuration: shell.peekDuration, queueCapacity: shell.queueCapacity, levelDuration: shell.levelDuration
        )
        notchInPanel = nil
        isWithoutNotch = false
        onPresentationChange?()
        if let panel, panel.isVisible {
            panel.orderOut()
        }
    }

    /// A new ranking (Settings): the current occupants are placed again by it once the pointer
    /// is off the notch. Nothing already live counts as new, so a reorder never peeks.
    func setPriorityOrder(_ order: [FeatureKind]) {
        guard order != priorityOrder else { return }
        priorityOrder = order
        if pointerOverNotch {
            reorderPending = true
        } else {
            rearrangeLive()
        }
    }

    private func rearrangeLive() {
        reorderPending = false
        guard notchInPanel != nil else { return }
        let now = clock()
        layout = LiveLayout.resolve(previous: .empty, live: liveFeatures, order: priorityOrder, hovered: false, now: now).layout
        scheduleLiveExpiry(resolvedAt: now)
    }

    private func resolveLive() {
        guard notchInPanel != nil else { return }
        let now = clock()
        let update = LiveLayout.resolve(
            previous: layout, live: liveFeatures, order: priorityOrder, hovered: pointerOverNotch, now: now
        )
        layout = update.layout
        for kind in update.peeks where !silentKinds.contains(kind) {
            var item = PeekItem(key: "live.\(kind)", text: peekTexts[kind] ?? "\(kind)")
            if var whole = peekItems[kind] {
                whole.key = item.key
                item = whole
            } else if let (symbol, tint) = peekSymbols[kind] {
                item.symbol = symbol
                item.tint = tint
            }
            requestPeek(item, notice: livePeekNotices[kind])
        }
        scheduleLiveExpiry(resolvedAt: now)
    }

    /// Paused music leaves on its own after its limit; re-resolve at that moment.
    /// Judged at the same moment as the layout, so a deadline cannot slip between two reads.
    private func scheduleLiveExpiry(resolvedAt now: TimeInterval) {
        liveTimer?.cancel()
        liveTimer = nil
        let expiries = liveFeatures.compactMap { feature -> TimeInterval? in
            guard feature.kind == .nowPlaying, let paused = feature.pausedSince else { return nil }
            let deadline = paused + LiveLayout.pausedMusicLimit
            return now.hasReached(deadline) ? nil : deadline
        }
        guard let next = expiries.min() else { return }
        liveTimer = scheduler.schedule(at: next) { [weak self] in
            self?.liveTimer = nil
            self?.resolveLive()
        }
    }

    /// Keeps exactly one scheduled run-loop timer per machine, matching its pending timer.
    private func syncTimers() {
        if hoverTimer?.id != hover.pendingTimer?.id {
            hoverTimer?.handle.cancel()
            hoverTimer = hover.pendingTimer.map { pending in
                (pending.id, scheduler.schedule(at: pending.deadline) { [weak self] in
                    self?.hoverTimerFired(id: pending.id)
                })
            }
        }
        if shellTimer?.id != shell.pendingTimer?.id {
            shellTimer?.handle.cancel()
            shellTimer = shell.pendingTimer.map { pending in
                (pending.id, scheduler.schedule(at: pending.deadline) { [weak self] in
                    self?.shellTimerFired(id: pending.id)
                })
            }
        }
    }

    private func hoverTimerFired(id: UInt64) {
        hoverTimer = nil
        if let intent = hover.timerFired(id: id, at: clock()) {
            let wasOpen = shell.state == .open
            let peeked: PeekItem? = if case .peek(let item) = shell.state { item } else { nil }
            shell.apply(intent, at: clock())
            followShell(wasOpen: wasOpen)
            // Opened from a peek: show what it was about.
            if !wasOpen, shell.state == .open, let section = peeked?.section, sections.contains(where: { $0.id == section }) {
                select(section)
            }
        }
        syncTimers()
    }

    /// Tells the section selection about opens and closes, so every open starts on the first
    /// section; the reset waits for the close animation so it is never seen.
    private func followShell(wasOpen: Bool) {
        let isOpen = shell.state == .open
        if isOpen, !wasOpen {
            closeAnimationTimer?.cancel()
            closeAnimationTimer = nil
            selection.shellOpened()
        } else if wasOpen, !isOpen {
            endEditing(.panelClosed)
            endShortcutOpen()
            selection.shellClosed()
            closeAnimationTimer = scheduler.schedule(at: clock() + Self.closeAnimationTime) { [weak self] in
                self?.closeAnimationTimer = nil
                if self?.isWithoutNotch == true, self?.shell.state != .open {
                    self?.hide()
                    return
                }
                var transaction = Transaction()
                transaction.disablesAnimations = true
                withTransaction(transaction) { self?.selection.closeAnimationFinished() }
                if let self, self.heldHiddenSection != nil, !self.isHeldOpen {
                    self.heldHiddenSection = nil
                    self.publishSections()
                }
            }
        }
        if isOpen != wasOpen { onPresentationChange?() }
    }

    private func shellTimerFired(id: UInt64) {
        shellTimer = nil
        shell.timerFired(id: id, at: clock())
        syncTimers()
    }

    // MARK: Global shortcuts

    /// A global shortcut (`GlobalShortcuts`). The toggle opens on Home (like a hover open), or
    /// closes; a tab's shortcut opens on its tab, switches to it, or closes when it already
    /// shows. Nothing happens without a notch screen or for a tab not in the pill.
    func shortcutPressed(_ action: ShortcutAction) {
        guard !isHiding, notchInPanel != nil, !isWithoutNotch else { return }
        switch action {
        case .toggle:
            if shell.state == .open {
                closeByShortcut()
            } else {
                openByShortcut(on: nil)
            }
        case .tab(let id):
            guard sections.contains(where: { $0.id == id }) else { return }
            if shell.state != .open {
                openByShortcut(on: id)
            } else if selection.selected == id {
                closeByShortcut()
            } else {
                select(id)
            }
        }
    }

    /// Opens wherever the pointer is and takes the keyboard, so Esc and a click elsewhere close
    /// it; once the pointer has come to the panel, hover rules decide as usual.
    private func openByShortcut(on section: SectionID?) {
        guard let panel else { return }
        hover.shellDidOpen()
        shell.apply(.open, at: clock())
        followShell(wasOpen: false)
        if let section, sections.contains(where: { $0.id == section }) { select(section) }
        isShortcutOpen = true
        isShortcutHeld = true
        if keyboard == nil, !edit.isEditing {
            panel.allowsKey = true
            if !panel.isKey { panel.takeKeyboard() }
        }
        shortcutMonitor.start(
            escape: { [weak self] in self?.closeByShortcut() },
            mouseDown: { _ in },
            appResigned: {}
        )
        syncTimers()
        recheckPointer()
    }

    /// Closes at once, ending a keyboard session or edit mode. A file drag's hold wins.
    private func closeByShortcut() {
        guard shell.state == .open, !isHeldOpen else { return }
        endKeyboard(.resignedKey)
        hover.shellDidClose()
        shell.apply(.close, at: clock())
        followShell(wasOpen: true)
        syncTimers()
    }

    /// A keyboard session or edit mode took over: the panel stays key for it, the hold goes.
    private func stopShortcutHold() {
        guard isShortcutOpen else { return }
        isShortcutOpen = false
        isShortcutHeld = false
        shortcutMonitor.stop()
    }

    /// The shortcut-opened panel closed: the keyboard goes back to the app that had it.
    private func endShortcutOpen() {
        guard isShortcutOpen else { return }
        stopShortcutHold()
        if let panel, keyboard == nil, !edit.isEditing {
            panel.allowsKey = false
            if panel.isKey { panel.giveKeyboardBack() }
        }
    }

    // MARK: Edit mode

    var isEditing: Bool { edit.isEditing }

    /// Starts edit mode without a press (the gear menu's "Edit Tabs and Home...").
    func beginEditing() {
        guard !isHiding, notchInPanel != nil, shell.state == .open, !edit.isEditing else { return }
        edit.begin()
        didEnterEditing()
    }

    /// Ends edit mode (Done, Esc, a click outside, the panel closing, the app resigning, the
    /// screen going). The keyboard goes back and the usual hover rules decide again.
    func endEditing(_ reason: EditSession.EndReason) {
        longPressTimer?.cancel()
        longPressTimer = nil
        guard edit.state != .idle else { return }
        let wasEditing = edit.isEditing
        edit.end(reason)
        editChooser = nil
        chooserSlot = nil
        homeSlots = []
        guard wasEditing else { return }
        editMonitor.stop()
        if let panel, keyboard == nil {
            panel.allowsKey = false
            if panel.isKey { panel.giveKeyboardBack() }
        }
        if reason != .screenGone, reason != .panelClosed { recheckPointer() }
    }

    /// The panel takes the keyboard (Esc reaches only a key window's app), a keyboard session
    /// gives way, and the monitors start.
    private func didEnterEditing() {
        longPressTimer?.cancel()
        longPressTimer = nil
        stopShortcutHold()
        if let session = keyboard {
            keyboard = nil
            session.finish(.replaced)
        }
        if let panel {
            panel.allowsKey = true
            if !panel.isKey { panel.takeKeyboard() }
        }
        editMonitor.start(
            escape: { [weak self] in self?.endEditing(.escape) },
            mouseDown: { [weak self] in self?.editMouseDown(atGlobal: $0) },
            appResigned: { [weak self] in self?.endEditing(.appResigned) }
        )
        recheckPointer()
    }

    /// A press on a tab or, while editing, a Home widget. `index` is its place in its list;
    /// nil for Home's pinned tab. `point` is in any space the moves use too.
    func editPress(_ item: EditSession.Item, index: Int?, at point: CGPoint) {
        guard shell.state == .open else { return }
        edit.pressDown(on: item, index: index, at: point, time: clock())
        guard let deadline = edit.longPressDeadline else { return }
        longPressTimer?.cancel()
        longPressTimer = scheduler.schedule(at: deadline) { [weak self] in
            guard let self else { return }
            self.longPressTimer = nil
            if self.edit.longPressElapsed(at: self.clock()) { self.didEnterEditing() }
        }
    }

    func editMove(to point: CGPoint) {
        edit.pointerMoved(to: point)
        if edit.longPressDeadline == nil {
            longPressTimer?.cancel()
            longPressTimer = nil
        }
    }

    /// Where the dragged item would drop now; Home keeps the first tab.
    func editDragMoved(to index: Int) {
        guard let drag = edit.dragging else { return }
        let count = switch drag.item {
        case .tab: sections.count
        case .widget: homeWidgets.count
        }
        let first = if case .tab = drag.item { 1 } else { 0 }
        edit.dragMoved(to: min(max(index, first), max(count - 1, first)))
    }

    /// The press ended: a click selects its tab, a drop writes the new order, and the release
    /// that ended a long press does nothing.
    func editRelease() {
        if edit.longPressDeadline != nil {
            longPressTimer?.cancel()
            longPressTimer = nil
        }
        switch edit.release() {
        case .click(.tab(let id)):
            select(id)
        case .dropped(.tab, let from, let to) where from != to:
            writeTabOrder(EditSession.moving(sections.map(\.id), from: from, to: to))
        case .dropped(.widget, let from, let to) where from != to:
            onEditChange?(.homeOrder(EditSession.moving(homeWidgets.map(\.id), from: from, to: to)))
        default:
            break
        }
    }

    /// The pill's tabs as they would sit if the dragged one dropped now.
    var editPreviewTabs: [ModuleSection] {
        guard let drag = edit.dragging, case .tab = drag.item else { return sections }
        return EditSession.moving(sections, from: drag.from, to: drag.to)
    }

    /// Home's widget ids as they would sit if the dragged one dropped now.
    var editPreviewWidgets: [String] {
        let ids = homeWidgets.map(\.id)
        guard let drag = edit.dragging, case .widget = drag.item else { return ids }
        return EditSession.moving(ids, from: drag.from, to: drag.to)
    }

    /// The (x) on a tab. Home is pinned; hiding the selected tab selects Home.
    func removeTab(_ id: SectionID) {
        guard id != .home, sections.contains(where: { $0.id == id }) else { return }
        if selection.selected == id { select(.home) }
        onEditChange?(.tabHidden(id, true))
    }

    func restoreTab(_ id: SectionID) {
        editChooser = nil
        onEditChange?(.tabHidden(id, false))
    }

    /// The (x) on a Home widget. Widgets that had no room stay off Home; while editing, the
    /// widget's place stays as an empty slot.
    func removeWidget(_ id: String) {
        let ids = homeWidgets.map(\.id)
        let position = HomeLayout.row(widgets: ids, slots: homeSlots).firstIndex(of: .widget(id))
        onEditChange?(.widgetRemoved(id, keeping: ids.filter { $0 != id }))
        if edit.isEditing, let position {
            homeSlots.append(HomeSlot(position: position, widgetID: id))
        }
    }

    /// A click on an empty slot: the widgets list opens to fill it.
    func openChooser(for slot: HomeSlot) {
        guard edit.isEditing, homeSlots.contains(slot) else { return }
        chooserSlot = slot
        editChooser = .widgets
    }

    /// Adds a widget from the + list, or into the slot the list was opened for. One with no
    /// room changes nothing (the list says why), so an add never vanishes past Home's width.
    /// A widget coming back takes back the slot it left.
    func restoreWidget(_ id: String) {
        guard hiddenWidgets.first(where: { $0.id == id })?.fits == true else { return }
        editChooser = nil
        let shown = homeWidgets.map(\.id)
        if let slot = chooserSlot, homeSlots.contains(slot) {
            let index = HomeLayout.row(widgets: shown, slots: homeSlots)
                .prefix(while: { $0 != .slot(slot) })
                .filter { if case .widget = $0 { true } else { false } }
                .count
            onEditChange?(.widgetInserted(id, at: index, shown: shown))
            homeSlots.removeAll { $0 == slot || $0.widgetID == id }
        } else {
            onEditChange?(.widgetAdded(id, after: shown))
            homeSlots.removeAll { $0.widgetID == id }
        }
        chooserSlot = nil
    }

    /// Move Earlier (-1) or Later (+1), for the keyboard and VoiceOver.
    func moveTab(_ id: SectionID, by offset: Int) {
        let ids = sections.map(\.id)
        guard id != .home, let index = ids.firstIndex(of: id) else { return }
        let target = min(max(index + offset, 1), ids.count - 1)
        guard target != index else { return }
        writeTabOrder(EditSession.moving(ids, from: index, to: target))
    }

    func moveWidget(_ id: String, by offset: Int) {
        let ids = homeWidgets.map(\.id)
        guard let index = ids.firstIndex(of: id) else { return }
        let target = min(max(index + offset, 0), ids.count - 1)
        guard target != index else { return }
        onEditChange?(.homeOrder(EditSession.moving(ids, from: index, to: target)))
    }

    func toggleChooser(_ chooser: EditChooser) {
        editChooser = editChooser == chooser ? nil : chooser
        chooserSlot = nil
    }

    /// Home's widgets now (the host, after fitting) and the hidden ones.
    func setHomeWidgets(shown: [EditChoice], hidden: [EditChoice]) {
        if homeWidgets != shown { homeWidgets = shown }
        if hiddenWidgets != hidden { hiddenWidgets = hidden }
    }

    private func writeTabOrder(_ ids: [SectionID]) {
        onEditChange?(.tabOrder(ids.filter { $0 != .home && $0 != heldHiddenSection }))
    }

    /// A click in one of Overhead's windows while editing: outside the open list closes it;
    /// outside the pill, the edit footprint and Home's widgets ends edit mode.
    private func editMouseDown(atGlobal global: CGPoint) {
        guard edit.isEditing, let frame = placedFrame, let notch = notchInPanel else { return }
        let point = NotchGeometry.local(global, in: frame)
        let hits = { (parts: [EditPart]) in
            parts.contains { self.editFootprint[$0]?.insetBy(dx: -2, dy: -2).contains(point) == true }
        }
        if editChooser != nil, !hits([.chooser, .tabPlus, .widgetPlus]) {
            editChooser = nil
            chooserSlot = nil
        }
        let body = ShellLook.metrics(for: .open, notch: notch, openSize: openSize).bodyFrame
        // The (x) targets reach a little above the pill.
        let pill = ShellLook.pillFrame(under: body, width: pillWidth).insetBy(dx: -4, dy: -8)
        let onHome = selection.selected == .home && body.contains(point)
        if !(pill.contains(point) || onHome || hits([.done, .tabPlus, .widgetPlus, .chooser])) {
            endEditing(.outsideClick)
        }
    }
}

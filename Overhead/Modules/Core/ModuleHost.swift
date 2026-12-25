import SwiftUI

/// Owns the registered modules and keeps the shell in step with them: the pill's sections
/// (Home first), the closed notch's live items with their peeks and hover actions, and each
/// module's visibility. It reads Settings (`SettingsStore`): tab order and hidden tabs go to
/// the pill, Home's configured widgets to Home, and every notice is checked at delivery - live
/// items, peeks, the fallback peek of an urgent item and the level strip. It
/// tells each module whether it is in use (`usageChanged`).
@MainActor
final class ModuleHost {
    /// Widget ids Home shows while Settings is untouched, left to right. A widget not named
    /// here stays off Home until the user adds it.
    static let defaultHomeOrder = ["music", "system", "timer", "calendar", "tasks", "agents.usage", "vpn"]
    /// An empty slot's width when its widget's width is no longer known.
    static let fallbackSlotWidth: CGFloat = 120

    let settings: SettingsStore
    private let modules: [any NotchModule]
    private let controller: PanelController
    private var visibility: [String: ModuleVisibility] = [:]
    private var onHome: Set<String> = []
    private var inUse: [String: Bool] = [:]
    private var isRefreshing = false
    private var needsRefresh = false
    private var observation: SettingsObservation?

    init(
        _ modules: [any NotchModule],
        controller: PanelController,
        settings: SettingsStore = SettingsStore(backend: InMemorySettingsBackend()),
        clock: @escaping () -> TimeInterval
    ) {
        self.settings = settings
        self.modules = modules
        self.controller = controller
        for module in modules {
            module.attach(ModuleContext(
                now: clock,
                settings: settings,
                changed: { [weak self] in self?.refresh() },
                peek: { [weak self, weak module] item in
                    guard let self, let module else { return }
                    self.deliverPeek(item, from: module)
                },
                showSection: { [weak controller] in controller?.select($0) },
                holdOpen: { [weak controller] in controller?.holdOpen($0, showing: $1) },
                level: { [weak self, weak module] item in
                    guard let self, let module else { return }
                    self.deliverLevel(item, from: module)
                },
                withdraw: { [weak controller] in controller?.withdrawPeek($0) },
                keyboard: { [weak controller, weak module] in
                    guard let module else { return nil }
                    return controller?.beginKeyboardSession(for: module.section?.id, onEnd: $0)
                },
                startTimer: { [weak self, weak module] minutes, label, originID in
                    guard let self, let module else { return .busy }
                    return self.startTimer(minutes: minutes, label: label,
                                           origin: TimerOrigin(moduleID: module.id, sectionID: module.section?.id.rawValue,
                                                               id: originID))
                },
                timerFinished: { [weak self] in self?.timerFinished($0) }
            ))
        }
        controller.onPresentationChange = { [weak self] in self?.updateVisibility() }
        controller.onEditChange = { [weak self] in self?.applyEdit($0) }
        controller.onHomeSlotsChange = { [weak self] in self?.refresh() }
        controller.setPriorityOrder(settings.priorityOrder)
        controller.motion = settings.motion
        controller.setVideoNotices(settings.videoNotices)
        observation = settings.observe { [weak self] _ in self?.settingsChanged() }
        refresh()
    }

    // MARK: Notices

    /// The notices a module declares; one that declares none has its catch-all.
    func notices(of module: any NotchModule) -> [Notice] {
        module.notices.isEmpty ? [Notice.catchAll(for: module.id)] : module.notices
    }

    /// A notice id as delivered: an item without one belongs to its module's catch-all.
    private func resolve(_ id: String?, for module: any NotchModule) -> String {
        id ?? Notice.catchAll(for: module.id).id
    }

    /// Whether a delivered notice may show. An id no module declares (a catch-all, or one a
    /// module forgot to list) follows its override, else shows.
    func isOn(noticeID id: String) -> Bool {
        for module in modules {
            if let notice = notices(of: module).first(where: { $0.id == id }) { return settings.isOn(notice) }
        }
        return settings.document.noticeOverrides[id] ?? true
    }

    private func deliverPeek(_ item: PeekItem, from module: any NotchModule) {
        let notice = resolve(item.notice, for: module)
        guard isOn(noticeID: notice) else { return }
        controller.requestPeek(item, notice: notice)
    }

    private func deliverLevel(_ item: LevelItem, from module: any NotchModule) {
        let notice = resolve(item.notice, for: module)
        guard isOn(noticeID: notice) else { return }
        controller.showLevel(item, notice: notice)
    }

    private func settingsChanged() {
        controller.setPriorityOrder(settings.priorityOrder)
        if controller.motion != settings.motion { controller.motion = settings.motion }
        controller.setVideoNotices(settings.videoNotices)
        refresh()
        // Off now: also out of the queue and off the screen, with the appearance peeks of live
        // items switched off.
        var goneWithLive: Set<String> = []
        for module in modules {
            for item in module.liveItems where !isOn(noticeID: resolve(item.notice, for: module)) {
                goneWithLive.insert(resolve(item.peek?.notice ?? item.notice, for: module))
            }
        }
        controller.withdrawNotices { [weak self] in
            goneWithLive.contains($0) || !(self?.isOn(noticeID: $0) ?? true)
        }
    }

    /// Edit mode in the panel writes to Settings; the store's change refreshes the pill and Home.
    private func applyEdit(_ change: EditChange) {
        switch change {
        case .tabOrder(let ids): settings.setTabOrder(ids)
        case .tabHidden(let id, let hidden): settings.setTab(id, hidden: hidden)
        case .homeOrder(let ids): settings.setHomeOrder(ids)
        case .widgetRemoved(let id, let keeping): settings.hideWidget(id, keeping: keeping)
        case .widgetInserted(let id, let index, let shown): settings.insertWidget(id, at: index, among: shown)
        case .widgetAdded(let id, let shown): settings.showWidget(id, after: shown)
        }
    }

    /// The narrow timer capability: the request goes to the module that provides the Timer.
    private func startTimer(minutes: Int, label: String, origin: TimerOrigin) -> TimerStartResult {
        guard let timer = modules.lazy.compactMap({ $0 as? TimerProviding }).first else { return .busy }
        return timer.startTimer(minutes: minutes, label: label, origin: origin)
    }

    /// A countdown finished: the module that started it hears its own id back.
    private func timerFinished(_ origin: TimerOrigin) {
        guard let module = modules.first(where: { $0.id == origin.moduleID }) as? TimerFinishReceiving else { return }
        module.timerFinished(originID: origin.id)
    }

    /// Reads every module again. A module calling `changed()` while this runs is read once more
    /// afterwards, not recursively.
    func refresh() {
        guard !isRefreshing else {
            needsRefresh = true
            return
        }
        isRefreshing = true
        defer { isRefreshing = false }
        repeat {
            needsRefresh = false
            publishSections()
            publishLive()
            updateVisibility()
            updateUsage()
        } while needsRefresh
    }

    /// Every Home widget seen so far: today's defaults first in their order, then the rest in
    /// module order. A widget joins Home only if `defaultHomeOrder` names it.
    private var catalogue: [HomeWidgetInfo] = []

    private func updateCatalogue() {
        var known = catalogue
        for module in modules {
            for widget in module.widgets where !known.contains(where: { $0.id == widget.id }) {
                known.append(HomeWidgetInfo(
                    id: widget.id, owner: module.id, title: widget.title,
                    defaultIncluded: Self.defaultHomeOrder.contains(widget.id),
                    width: widget.width
                ))
            }
        }
        let rank = { (id: String) in Self.defaultHomeOrder.firstIndex(of: id) ?? Int.max }
        known = known.enumerated().sorted { a, b in
            (rank(a.element.id), a.offset) < (rank(b.element.id), b.offset)
        }.map(\.element)
        if known != catalogue {
            catalogue = known
            settings.homeCatalogue = known
        }
    }

    private func publishSections() {
        updateCatalogue()
        let configured = settings.home().shown
        let offers = modules.flatMap { module in module.widgets.map { (module, $0) } }
            .filter { configured.contains($0.1.id) }
        let placed = HomeLayout.place(
            offers: offers.map { (id: $0.1.id, width: $0.1.width) },
            order: configured,
            maxWidth: HomeLayout.maxWidth
        )
        let shown = placed.ids.compactMap { id in offers.first { $0.1.id == id } }
        onHome = Set(shown.map(\.0.id))
        let items = shown.map { HomeSection.Item(id: $0.1.id, widget: $0.1, section: $0.0.section?.id) }
        let symbol = { (owner: String) in
            self.modules.first { $0.id == owner }?.section?.symbol ?? "square.grid.2x2"
        }
        // Off Home: every widget not shown, the hidden ones and those with no room alike, so
        // the + lists them all; each says whether it would fit if added now.
        let shownOffers = shown.map { (id: $0.1.id, width: $0.1.width) }
        let offHome = catalogue.filter { !placed.ids.contains($0.id) }
        controller.setHomeWidgets(
            shown: shown.map { EditChoice(id: $0.1.id, title: $0.1.title, symbol: symbol($0.0.id)) },
            hidden: offHome.map { info in
                let width = modules.lazy.flatMap(\.widgets).first { $0.id == info.id }?.width ?? info.width
                let fits = width.map { width in
                    HomeLayout.place(
                        offers: shownOffers + [(id: info.id, width: width)],
                        order: placed.ids + [info.id],
                        maxWidth: HomeLayout.maxWidth
                    ).ids.contains(info.id)
                } ?? false
                return EditChoice(id: info.id, title: info.title, symbol: symbol(info.owner), fits: fits)
            }
        )
        // Edit mode's empty slots, each as wide as the widget that left it.
        let slotWidths = controller.homeSlots.map { slot in
            (slot: slot, width: modules.lazy.flatMap(\.widgets).first { $0.id == slot.widgetID }?.width
                ?? catalogue.first { $0.id == slot.widgetID }?.width ?? Self.fallbackSlotWidth)
        }
        let edited = HomeLayout.withSlots(placed, slots: slotWidths, maxWidth: HomeLayout.maxWidth)
        let slots = slotWidths.filter { edited.slots.contains($0.slot) }
            .map { HomeSection.Slot(slot: $0.slot, width: $0.width) }
        let home = ModuleSection(
            id: .home,
            title: "Home",
            symbol: "square.grid.2x2",
            size: CGSize(width: edited.width, height: HomeLayout.bodyHeight)
        ) { [weak controller] in
            AnyView(HomeSection(items: items, slots: slots, controller: controller))
        }
        let offered = modules.compactMap(\.section)
        let tabs = settings.tabs(available: offered.map(\.id))
        let byID = Dictionary(offered.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        controller.setSections(
            [home] + tabs.shown.compactMap { byID[$0] },
            hidden: tabs.hidden.compactMap { byID[$0] }
        )
    }

    private func publishLive() {
        var features: [LiveFeature] = []
        var content: [FeatureKind: ShoulderContent] = [:]
        var texts: [FeatureKind: String] = [:]
        var symbols: [FeatureKind: (String, Color)] = [:]
        var peeks: [FeatureKind: PeekItem] = [:]
        var peekNotices: [FeatureKind: String] = [:]
        var actions: [FeatureKind: ShoulderAction] = [:]
        var silent: Set<FeatureKind> = []
        for module in modules {
            for item in module.liveItems {
                let live = resolve(item.notice, for: module)
                guard isOn(noticeID: live) else { continue }
                let kind = item.feature.kind
                features.append(item.feature)
                content[kind] = item.shoulder
                actions[kind] = item.action
                // The appearance peek has its own switch; without its own peek, the fallback
                // text peek belongs to the live notice.
                let peekNotice = item.peek.map { resolve($0.notice ?? item.notice, for: module) } ?? live
                peekNotices[kind] = peekNotice
                if !item.announces || !isOn(noticeID: peekNotice) { silent.insert(kind) }
                if let peek = item.peek {
                    texts[kind] = peek.text
                    peeks[kind] = peek
                    if let symbol = peek.symbol { symbols[kind] = (symbol, peek.tint) }
                }
            }
        }
        // Content of a feature that just left stays while its shoulder fades out.
        controller.shoulderContent.merge(content) { _, new in new }
        controller.shoulderActions = actions
        controller.setLive(
            features, peekText: texts, peekSymbol: symbols, peeks: peeks, silent: silent, peekNotices: peekNotices
        )
    }

    /// A module is in use unless its tab is hidden (or it has none), none of its widgets is on
    /// Home as configured (fitting aside) and every notice it declares is off.
    func isInUse(_ module: any NotchModule) -> Bool {
        if let section = module.section, !settings.isTabHidden(section.id) { return true }
        let home = Set(settings.home().shown)
        if catalogue.contains(where: { $0.owner == module.id && home.contains($0.id) }) { return true }
        return notices(of: module).contains { settings.isOn($0) }
    }

    /// Whether the module with this id is in use; false for an unknown id.
    func isInUse(moduleID: String) -> Bool {
        modules.first { $0.id == moduleID }.map(isInUse) ?? false
    }

    /// The real modules as Settings lists them (the placeholders stay out), with their notices
    /// and pages.
    var settingsModules: [SettingsModule] {
        modules.filter { !$0.id.hasPrefix("placeholder.") }.map { module in
            let look = ModuleAppearance.of(module.id)
            return SettingsModule(
                id: module.id, name: look.name, symbol: look.symbol, hue: look.hue,
                tab: module.section?.id, notices: notices(of: module), content: module.settingsContent
            )
        }
    }

    /// Tells each module once after attaching, then on every change.
    private func updateUsage() {
        for module in modules {
            let now = isInUse(module)
            guard inUse[module.id] != now else { continue }
            inUse[module.id] = now
            module.usageChanged(now)
        }
    }

    private func updateVisibility() {
        let isOpen = controller.shell.state == .open
        let selected = controller.selection.selected
        for module in modules {
            let new: ModuleVisibility
            if !isOpen {
                new = .hidden
            } else if let section = module.section, section.id == selected {
                new = .full
            } else if selected == .home, onHome.contains(module.id) {
                new = .glance
            } else {
                new = .hidden
            }
            if visibility[module.id] != new {
                visibility[module.id] = new
                module.visibilityChanged(new)
            }
        }
    }
}

extension ModuleHost: SettingsCatalogue {}

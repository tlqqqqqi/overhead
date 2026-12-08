import Foundation

/// A section (tab) of the open panel. Open, so a module names its own; title, symbol and size
/// come from the module's `ModuleSection`.
struct SectionID: Hashable, Sendable {
    let rawValue: String

    init(_ rawValue: String) { self.rawValue = rawValue }

    /// The shell's own first section: the modules' widgets in a row.
    static let home = SectionID("home")
    static let music = SectionID("music")
    static let agents = SectionID("agents")
    static let system = SectionID("system")
    static let vpn = SectionID("vpn")
    static let calendar = SectionID("calendar")
    static let shelf = SectionID("shelf")
    static let timer = SectionID("timer")
}

/// Which section the pill shows, and which way the content slides. Every open starts on the
/// first section with the detail layer closed: the reset happens after the
/// close animation, unanimated, or at once if the shell reopens before that.
struct SectionSelection: Equatable {
    enum Direction: Equatable { case none, forward, backward }

    private(set) var sections: [SectionID]
    private(set) var selected: SectionID?
    private(set) var direction: Direction = .none
    private(set) var isDetailOpen = false
    private var resetPending = false

    init(sections: [SectionID]) {
        self.sections = sections
        self.selected = sections.first
    }

    mutating func select(_ section: SectionID) {
        guard let new = sections.firstIndex(of: section), section != selected else { return }
        let old = selected.flatMap { sections.firstIndex(of: $0) } ?? 0
        direction = new > old ? .forward : .backward
        selected = section
        isDetailOpen = false
    }

    mutating func openDetail() { isDetailOpen = true }
    mutating func closeDetail() { isDetailOpen = false }

    /// The live sections changed. A vanished selection moves to the section that took its
    /// place, else the new last one.
    mutating func sectionsChanged(_ new: [SectionID]) {
        defer { sections = new }
        guard let current = selected else {
            selected = new.first
            return
        }
        if new.contains(current) { return }
        let oldIndex = sections.firstIndex(of: current) ?? 0
        selected = new.indices.contains(oldIndex) ? new[oldIndex] : new.last
        isDetailOpen = false
        direction = .none
    }

    mutating func shellClosed() { resetPending = true }

    mutating func closeAnimationFinished() {
        guard resetPending else { return }
        reset()
    }

    mutating func shellOpened() {
        guard resetPending else { return }
        reset()
    }

    private mutating func reset() {
        resetPending = false
        selected = sections.first
        isDetailOpen = false
        direction = .none
    }
}

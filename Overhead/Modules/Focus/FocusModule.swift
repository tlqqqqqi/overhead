import Foundation
import SwiftUI
import os

/// Focus peeks: turning a Focus on or off peeks its symbol in its colour with the name
/// and On / Off. Peek only: no section, widget or live item.
@MainActor
final class FocusModule: NotchModule {
    let id = "focus"

    private let watcher: FocusWatching
    private var context: ModuleContext?
    /// The last mode seen on; nil when no Focus is on.
    private var current: FocusMode?

    /// Off by default: the macOS Focus pill cannot be hidden, and two
    /// notices for one switch is one too many. Settings turns it on.
    static let changedNotice = Notice(id: "focus.changed", title: "Focus turned on or off", defaultOn: false, kind: .peek)
    var notices: [Notice] { [Self.changedNotice] }

    var settingsContent: AnyView? { AnyView(FocusSettingsView()) }
    private var isWatching = false

    convenience init() { self.init(watcher: FocusWatcher()) }

    init(watcher: FocusWatching) {
        self.watcher = watcher
    }

    func attach(_ context: ModuleContext) {
        self.context = context
    }

    /// With the notice off the module is not in use, and the Focus store is not read or
    /// watched at all. Resuming reads the current state silently.
    func usageChanged(_ inUse: Bool) {
        guard inUse != isWatching else { return }
        isWatching = inUse
        if inUse {
            current = watcher.read().flatMap(Self.mode)
            watcher.start { [weak self] in self?.storeChanged() }
        } else {
            watcher.stop()
            current = nil
        }
    }

    private static func mode(_ files: (assertions: Data, configurations: Data)) -> FocusMode? {
        FocusStore.activeMode(assertions: files.assertions, configurations: files.configurations)
    }

    private func storeChanged() {
        // Unreadable is not "off": keep the last state.
        guard isWatching, let files = watcher.read() else { return }
        let next = Self.mode(files)
        guard next?.id != current?.id else { return }
        let previous = current
        current = next
        FocusWatcher.log.debug("Focus changed to \(next?.name ?? "off", privacy: .private)")
        if let next {
            context?.peek(PeekItem(key: "focus", text: "\(next.name) On", symbol: next.symbol, tint: next.colour,
                                   notice: Self.changedNotice.id))
        } else if let previous {
            context?.peek(PeekItem(key: "focus", text: "\(previous.name) Off", symbol: previous.symbol,
                                   tint: previous.colour, notice: Self.changedNotice.id))
        }
    }
}

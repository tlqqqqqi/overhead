import Foundation
import SwiftUI

/// A short announcement shown in the closed notch. Peeks with the same `key` coalesce: a newer
/// one replaces an older one that is showing or waiting (track changes, a repeated alert).
struct PeekItem: Equatable {
    var key: String
    var text: String
    /// A 15 pt symbol before the text, in its colour (orange for an alert, blue for an agent).
    var symbol: String? = nil
    var tint: Color = .secondary
    /// An image before the symbol: an agent's logo, in its own colours or as a template.
    var logo: Logo? = nil
    /// The section the panel opens on when the user hovers the peek open; nil keeps the first.
    var section: SectionID? = nil
    /// A battery level (0-1) drawn as a ring at the peek's right; nil draws none.
    var ring: Double? = nil
    /// The notice it belongs to (`NotchModule.notices`); nil is the module's catch-all.
    var notice: String? = nil

    /// The ring's colour: green, orange at 20% and below.
    static func ringTint(for level: Double) -> Color {
        level <= 0.2 + 1e-9 ? .orange : .green
    }

    struct Logo: Equatable {
        var name: String
        var template: Bool
    }
}

/// The only owner of what the shell presents. Hover intents, peek requests and its own timers
/// go in; `state` comes out and the views render it.
///
/// Rules: open wins over peek; peeks arriving while open wait and show after
/// the close; the waiting queue is bounded and drops the oldest; a stale timer is ignored.
/// The level strip (volume, brightness) updates in place, hides `levelDuration` after the last
/// change, takes over from a showing peek (which waits and shows after) and gives way to open.
struct ShellMachine {
    enum State: Equatable {
        case closed
        case peek(PeekItem)
        case level(LevelItem)
        case open
    }

    let peekDuration: TimeInterval
    let queueCapacity: Int
    let levelDuration: TimeInterval

    private(set) var state: State = .closed
    private(set) var pendingTimer: PendingTimer?
    private var waiting: [PeekItem] = []
    private var ids = TimerIDs()

    init(peekDuration: TimeInterval = 3.0, queueCapacity: Int = 4, levelDuration: TimeInterval = 1.5) {
        self.peekDuration = peekDuration
        self.queueCapacity = queueCapacity
        self.levelDuration = levelDuration
    }

    mutating func apply(_ intent: HoverIntent.Intent, at now: TimeInterval) {
        switch intent {
        case .open:
            // The showing peek ends; the open panel carries the same information.
            pendingTimer = nil
            state = .open
        case .close:
            guard state == .open else { return }
            state = .closed
            showNextPeek(at: now)
        }
    }

    mutating func requestPeek(_ item: PeekItem, at now: TimeInterval) {
        switch state {
        case .closed:
            show(item, at: now)
        case .peek(let showing) where showing.key == item.key:
            show(item, at: now)
        case .peek, .level, .open:
            enqueue(item)
        }
    }

    /// Shows the strip, or updates it in place, and restarts its time. While open it is dropped:
    /// the change already happened and is not worth a strip after the close.
    mutating func showLevel(_ item: LevelItem, at now: TimeInterval) {
        switch state {
        case .open:
            return
        case .peek(let showing):
            // The peek steps aside and shows again, in full, after the strip.
            waiting.removeAll { $0.key == showing.key }
            waiting.insert(showing, at: 0)
        case .closed, .level:
            break
        }
        state = .level(item)
        pendingTimer = PendingTimer(id: ids.next(), deadline: now + levelDuration)
    }

    mutating func timerFired(id: UInt64, at now: TimeInterval) {
        guard let pending = pendingTimer, pending.id == id, now.hasReached(pending.deadline) else { return }
        switch state {
        case .peek, .level: break
        case .closed, .open: return
        }
        pendingTimer = nil
        state = .closed
        showNextPeek(at: now)
    }

    private mutating func show(_ item: PeekItem, at now: TimeInterval) {
        state = .peek(item)
        pendingTimer = PendingTimer(id: ids.next(), deadline: now + peekDuration)
    }

    /// Notices switched off: peeks with these keys leave the queue, and the showing one, or
    /// the level strip when `level` is true, goes at once.
    mutating func drop(keys: Set<String>, level: Bool, at now: TimeInterval) {
        waiting.removeAll { keys.contains($0.key) }
        let showingGoes: Bool = switch state {
        case .peek(let item): keys.contains(item.key)
        case .level: level
        case .closed, .open: false
        }
        guard showingGoes else { return }
        pendingTimer = nil
        state = .closed
        showNextPeek(at: now)
    }

    /// Drops a waiting peek with this key; one already showing stays.
    mutating func withdrawPeek(_ key: String) {
        waiting.removeAll { $0.key == key }
    }

    private mutating func enqueue(_ item: PeekItem) {
        if let index = waiting.firstIndex(where: { $0.key == item.key }) {
            waiting[index] = item
            return
        }
        waiting.append(item)
        if waiting.count > queueCapacity {
            waiting.removeFirst(waiting.count - queueCapacity)
        }
    }

    private mutating func showNextPeek(at now: TimeInterval) {
        guard !waiting.isEmpty else { return }
        show(waiting.removeFirst(), at: now)
    }
}

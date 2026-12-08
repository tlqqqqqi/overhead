import Foundation

/// Every kind of live feature that can claim a place in the closed notch.
enum FeatureKind: CaseIterable, Hashable {
    case agentApproval, vpnDropped
    case meetingSoon, systemAlert
    case timer, nowPlaying
    case agentWorking, agentFinished, download, conversion

    /// "Act now > time-critical > ambient > background". Fixed per kind: it decides who peeks.
    var tier: Int {
        switch self {
        case .agentApproval, .vpnDropped: 1
        case .meetingSoon, .systemAlert: 2
        case .timer, .nowPlaying: 3
        case .agentWorking, .agentFinished, .download, .conversion: 4
        }
    }

    /// Tiers 1-2 announce themselves with a peek when they first appear.
    var isUrgent: Bool { tier <= 2 }

    /// The default ranking. Settings (module 9) lets the user reorder it.
    static let defaultOrder: [FeatureKind] = allCases

    /// Its stable id in the settings document; never renamed with the case.
    var wireID: String {
        switch self {
        case .agentApproval: "agentApproval"
        case .vpnDropped: "vpnDropped"
        case .meetingSoon: "meetingSoon"
        case .systemAlert: "systemAlert"
        case .timer: "timer"
        case .nowPlaying: "nowPlaying"
        case .agentWorking: "agentWorking"
        case .agentFinished: "agentFinished"
        case .download: "download"
        case .conversion: "conversion"
        }
    }

    init?(wireID: String) {
        guard let kind = Self.allCases.first(where: { $0.wireID == wireID }) else { return nil }
        self = kind
    }
}

/// A place a live feature can sit in the closed notch.
enum LiveSlot: Hashable {
    case left, right, island
}

/// A feature that is live now. Music that is paused carries the moment it paused.
struct LiveFeature: Equatable {
    var kind: FeatureKind
    var pausedSince: TimeInterval?
}

/// Where live features sit in the closed notch: the two shoulders beside the camera, one island
/// to the right of the notch, and the rest waiting.
struct LiveLayout: Equatable {
    enum Shoulders: Equatable {
        case empty
        /// One feature owns both shoulders.
        case single(FeatureKind)
        case split(left: FeatureKind, right: FeatureKind)
    }

    /// The result of one resolve: the new layout and the newcomers that should peek.
    struct Update: Equatable {
        var layout: LiveLayout
        var peeks: [FeatureKind]
    }

    var shoulders: Shoulders = .empty
    var island: FeatureKind?
    var waiting: [FeatureKind] = []

    static let empty = LiveLayout()

    /// How long paused music keeps its slot - the user's choice.
    static let pausedMusicLimit: TimeInterval = 120

    /// Places the live features, keeping what is shown where it is:
    /// up to two split the shoulders (one alone owns both), a third takes the island, more wait.
    /// A newcomer never displaces a shoulder; when the island is taken, the lower-ranked of the
    /// island item and the newcomer waits. A freed shoulder takes the island item, else the best
    /// waiting one. While the pointer hovers the notch, nothing shown moves: newcomers go to
    /// an empty island or wait, and freed shoulders are refilled once the hover ends.
    static func resolve(
        previous: LiveLayout,
        live: [LiveFeature],
        order: [FeatureKind],
        hovered: Bool,
        now: TimeInterval
    ) -> Update {
        let rank = Ranking(order: order)
        let active = Set(live.filter { !isExpired($0, now: now) }.map(\.kind))

        // What stays where it was.
        var (left, right) = previous.shoulderSlots
        if let kind = left, !active.contains(kind) { left = nil }
        if let kind = right, !active.contains(kind) { right = nil }
        var island = previous.island.flatMap { active.contains($0) ? $0 : nil }
        var waiting = previous.waiting.filter(active.contains)

        let placed = Set([left, right, island].compactMap { $0 } + waiting)
        let newcomers = active.subtracting(placed).sorted(by: rank.isHigher)

        // A freed shoulder takes the island item, else the best waiting one.
        if !hovered {
            while left == nil || right == nil {
                let next: FeatureKind
                if let item = island {
                    next = item
                    island = nil
                } else if let best = waiting.sorted(by: rank.isHigher).first {
                    next = best
                    waiting.removeAll { $0 == best }
                } else {
                    break
                }
                // Fill the freed side; a lone feature counts as left, so a joiner goes right.
                if left == nil { left = next } else { right = next }
            }
        }

        // Newcomers, best first.
        for kind in newcomers {
            if !hovered, left == nil {
                left = kind
            } else if !hovered, right == nil {
                right = kind
            } else if island == nil {
                island = kind
            } else if !hovered, let current = island, rank.isHigher(kind, than: current) {
                waiting.append(current)
                island = kind
            } else {
                waiting.append(kind)
            }
        }

        // A better one that had to wait during a hover takes the island once the hover ends.
        if !hovered, let current = island, let best = waiting.sorted(by: rank.isHigher).first,
           rank.isHigher(best, than: current) {
            waiting.removeAll { $0 == best }
            waiting.append(current)
            island = best
        }

        // An empty island takes the best waiting one.
        if island == nil, !hovered, let best = waiting.sorted(by: rank.isHigher).first {
            island = best
            waiting.removeAll { $0 == best }
        }

        // Music never shares the shoulders: beside another feature it takes the island and the
        // other gets both shoulders; whatever held the island joins the shoulders instead.
        // A freed shoulder pulls it back next time, and this sends it out again
        // while someone else is there, so it settles.
        if !hovered, left == .nowPlaying || right == .nowPlaying, left != nil, right != nil {
            let other = left == .nowPlaying ? right : left
            let displaced = island
            island = .nowPlaying
            left = other
            right = displaced
        }

        let layout = LiveLayout(
            shoulders: Shoulders(left: left, right: right),
            island: island,
            waiting: waiting.sorted(by: rank.isHigher)
        )
        return Update(layout: layout, peeks: newcomers.filter(\.isUrgent))
    }

    private static func isExpired(_ feature: LiveFeature, now: TimeInterval) -> Bool {
        guard feature.kind == .nowPlaying, let paused = feature.pausedSince else { return false }
        return now.hasReached(paused + pausedMusicLimit)
    }

    /// The feature shown in a slot; one owning both shoulders is in both.
    func kind(in slot: LiveSlot) -> FeatureKind? {
        switch (slot, shoulders) {
        case (.island, _): island
        case (_, .empty): nil
        case (_, .single(let kind)): kind
        case (.left, .split(let left, _)): left
        case (.right, .split(_, let right)): right
        }
    }

    /// The shoulders as two positions; a feature owning both counts as the left one.
    private var shoulderSlots: (FeatureKind?, FeatureKind?) {
        switch shoulders {
        case .empty: (nil, nil)
        case .single(let kind): (kind, nil)
        case .split(let left, let right): (left, right)
        }
    }
}

private extension LiveLayout.Shoulders {
    init(left: FeatureKind?, right: FeatureKind?) {
        switch (left, right) {
        case (nil, nil): self = .empty
        case (let kind?, nil), (nil, let kind?): self = .single(kind)
        case (let left?, let right?): self = .split(left: left, right: right)
        }
    }
}

/// Orders kinds by a custom list; kinds missing from it rank after it, in the default order.
private struct Ranking {
    private let position: [FeatureKind: Int]

    init(order: [FeatureKind]) {
        var position: [FeatureKind: Int] = [:]
        for (index, kind) in order.enumerated() where position[kind] == nil {
            position[kind] = index
        }
        for (index, kind) in FeatureKind.defaultOrder.enumerated() where position[kind] == nil {
            position[kind] = order.count + index
        }
        self.position = position
    }

    func isHigher(_ a: FeatureKind, than b: FeatureKind) -> Bool {
        position[a, default: .max] < position[b, default: .max]
    }
}

/// Which part of a feature's shoulder content goes into which slot. A lone feature splits its
/// content across both shoulders (lead left, trail right) unless it is one-sided: then its
/// compact form sits on the right shoulder only. Two features take one
/// shoulder each, compact.
enum ShoulderPlacement {
    struct Placed: Equatable {
        var kind: FeatureKind
        var part: ShoulderItem.Part
        var slot: LiveSlot
    }

    static func parts(for shoulders: LiveLayout.Shoulders, oneSided: (FeatureKind) -> Bool) -> [Placed] {
        switch shoulders {
        case .empty:
            []
        case .single(let kind) where oneSided(kind):
            [Placed(kind: kind, part: .compact, slot: .right)]
        case .single(let kind):
            [Placed(kind: kind, part: .lead, slot: .left), Placed(kind: kind, part: .trail, slot: .right)]
        case .split(let left, let right):
            [Placed(kind: left, part: .compact, slot: .left), Placed(kind: right, part: .compact, slot: .right)]
        }
    }
}

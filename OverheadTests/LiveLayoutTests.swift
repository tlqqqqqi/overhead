import Foundation
import Testing
@testable import Overhead

typealias K = FeatureKind

private func live(_ kinds: K...) -> [LiveFeature] {
    kinds.map { LiveFeature(kind: $0) }
}

/// Resolves from `previous` with the default priority order, not hovered.
private func resolve(
    _ features: [LiveFeature],
    after previous: LiveLayout = .empty,
    order: [FeatureKind] = FeatureKind.defaultOrder,
    hovered: Bool = false,
    now: TimeInterval = 0
) -> LiveLayout.Update {
    LiveLayout.resolve(previous: previous, live: features, order: order, hovered: hovered, now: now)
}

struct LiveLayoutTests {
    // MARK: Every on/off combination of agent, alert, timer and music, arriving together.

    @Test(arguments: [
        // (agent, alert, timer, music) -> shoulders, island, waiting
        ([] as [K], LiveLayout.Shoulders.empty, nil as K?, [] as [K]),
        ([.agentApproval], .single(.agentApproval), nil, []),
        ([.systemAlert], .single(.systemAlert), nil, []),
        ([.timer], .single(.timer), nil, []),
        ([.nowPlaying], .single(.nowPlaying), nil, []),
        ([.agentApproval, .systemAlert], .split(left: .agentApproval, right: .systemAlert), nil, []),
        ([.agentApproval, .timer], .split(left: .agentApproval, right: .timer), nil, []),
        // Music never shares the shoulders: it takes the island.
        ([.agentApproval, .nowPlaying], .single(.agentApproval), .nowPlaying, []),
        ([.systemAlert, .timer], .split(left: .systemAlert, right: .timer), nil, []),
        ([.systemAlert, .nowPlaying], .single(.systemAlert), .nowPlaying, []),
        ([.timer, .nowPlaying], .single(.timer), .nowPlaying, []),
        ([.agentApproval, .systemAlert, .timer], .split(left: .agentApproval, right: .systemAlert), .timer, []),
        ([.agentApproval, .systemAlert, .nowPlaying], .split(left: .agentApproval, right: .systemAlert), .nowPlaying, []),
        ([.agentApproval, .timer, .nowPlaying], .split(left: .agentApproval, right: .timer), .nowPlaying, []),
        ([.systemAlert, .timer, .nowPlaying], .split(left: .systemAlert, right: .timer), .nowPlaying, []),
        ([.agentApproval, .systemAlert, .timer, .nowPlaying],
         .split(left: .agentApproval, right: .systemAlert), .timer, [.nowPlaying]),
    ])
    func everyCombinationArrivingTogether(kinds: [K], shoulders: LiveLayout.Shoulders, island: K?, waiting: [K]) {
        let layout = resolve(kinds.map { LiveFeature(kind: $0) }).layout
        #expect(layout.shoulders == shoulders)
        #expect(layout.island == island)
        #expect(layout.waiting == waiting)
    }

    // MARK: Stable placement

    @Test func aSecondFeatureSplitsTheShouldersAndTheFirstKeepsTheLeft() {
        let first = resolve(live(.timer)).layout
        let second = resolve(live(.timer, .agentApproval), after: first).layout
        #expect(second.shoulders == .split(left: .timer, right: .agentApproval))
    }

    @Test func anUrgentNewcomerTakesTheIslandAndPeeks() {
        let shown = resolve(live(.timer, .agentWorking)).layout
        let update = resolve(live(.timer, .agentWorking, .agentApproval), after: shown)
        #expect(update.layout.shoulders == .split(left: .timer, right: .agentWorking))
        #expect(update.layout.island == .agentApproval)
        #expect(update.peeks == [.agentApproval])
    }

    @Test func aCalmNewcomerDoesNotPeek() {
        let update = resolve(live(.nowPlaying))
        #expect(update.peeks == [])
    }

    @Test func urgentNewcomersPeekWhereverTheyLand() {
        #expect(resolve(live(.systemAlert)).peeks == [.systemAlert])
    }

    @Test func stillLiveFeaturesDoNotPeekAgain() {
        let shown = resolve(live(.systemAlert)).layout
        #expect(resolve(live(.systemAlert), after: shown).peeks == [])
    }

    // MARK: Island conflict

    @Test func aHigherRankedNewcomerTakesTheIslandAndTheIslandItemWaits() {
        let shown = resolve(live(.timer, .systemAlert, .agentWorking)).layout
        #expect(shown.island == .agentWorking)
        let update = resolve(live(.timer, .systemAlert, .agentWorking, .agentApproval), after: shown).layout
        #expect(update.island == .agentApproval)
        #expect(update.waiting == [.agentWorking])
    }

    @Test func aLowerRankedNewcomerWaitsAndTheIslandItemStays() {
        let before = resolve(live(.timer, .agentWorking)).layout
        let shown = resolve(live(.timer, .agentWorking, .systemAlert), after: before).layout
        #expect(shown.island == .systemAlert)
        let update = resolve(live(.timer, .agentWorking, .systemAlert, .download), after: shown).layout
        #expect(update.island == .systemAlert)
        #expect(update.waiting == [.download])
    }

    // MARK: Promotion into a freed shoulder

    @Test func theIslandItemMorphsIntoAFreedShoulder() {
        let shown = resolve(live(.timer, .systemAlert, .agentWorking, .download)).layout
        let update = resolve(live(.systemAlert, .agentWorking, .download), after: shown).layout
        #expect(update.shoulders == .split(left: .systemAlert, right: .agentWorking))
        #expect(update.island == .download)
        #expect(update.waiting == [])
    }

    @Test func withNoIslandItemTheBestWaitingOneTakesTheFreedShoulder() {
        // Island empty but a feature waits: only possible after the island item left too.
        let shown = resolve(live(.timer, .systemAlert, .agentWorking, .download)).layout
        let update = resolve(live(.systemAlert, .download), after: shown).layout
        #expect(update.shoulders == .split(left: .systemAlert, right: .download))
        #expect(update.island == nil)
    }

    @Test func aLoneRemainingFeatureOwnsBothShoulders() {
        let shown = resolve(live(.timer, .nowPlaying)).layout
        let update = resolve(live(.nowPlaying), after: shown).layout
        #expect(update.shoulders == .single(.nowPlaying))
    }

    @Test func everythingGoneLeavesTheIdleNotch() {
        let shown = resolve(live(.timer, .nowPlaying, .agentWorking)).layout
        #expect(resolve([], after: shown).layout == .empty)
    }

    // MARK: Custom priority order

    @Test func aCustomOrderChangesTheResult() {
        var order = FeatureKind.defaultOrder
        order.removeAll { $0 == .download }
        order.insert(.download, at: 0)
        let layout = resolve(live(.agentApproval, .systemAlert, .download), order: order).layout
        #expect(layout.shoulders == .split(left: .download, right: .agentApproval))
        #expect(layout.island == .systemAlert)
    }

    @Test func kindsMissingFromACustomOrderRankLast() {
        let layout = resolve(live(.download, .timer, .agentWorking), order: [.download]).layout
        #expect(layout.shoulders == .split(left: .download, right: .timer))
        #expect(layout.island == .agentWorking)
    }

    // MARK: Paused music

    @Test func pausedMusicKeepsItsSlotForTwoMinutesThenLeaves() {
        let music = [LiveFeature(kind: .nowPlaying, pausedSince: 100)]
        let shown = resolve(music, now: 100).layout
        #expect(resolve(music, after: shown, now: 219).layout.shoulders == .single(.nowPlaying))
        #expect(resolve(music, after: shown, now: 220).layout == .empty)
    }

    // MARK: Changes while hovered

    @Test func whileHoveredNothingShownMovesAndNewcomersDoNotSplitTheShoulders() {
        let shown = resolve(live(.nowPlaying)).layout
        let update = resolve(live(.nowPlaying, .timer), after: shown, hovered: true).layout
        #expect(update.shoulders == .single(.nowPlaying))
        #expect(update.island == .timer)
    }

    @Test func whileHoveredAFreedShoulderIsNotRefilledUntilHoverEnds() {
        let shown = resolve(live(.timer, .systemAlert, .agentWorking)).layout
        let hovered = resolve(live(.systemAlert, .agentWorking), after: shown, hovered: true).layout
        #expect(hovered.island == .agentWorking)
        #expect(hovered.shoulders == .single(.systemAlert))
        let after = resolve(live(.systemAlert, .agentWorking), after: hovered).layout
        #expect(after.shoulders == .split(left: .systemAlert, right: .agentWorking))
        #expect(after.island == nil)
    }
}

/// music beside the timer squeezed both onto one shoulder each ("1:03:..."). Music
/// gives the shoulders to anyone else and takes the island; it comes back when they go.
struct MusicIslandTests {
    @Test func musicJoiningTheTimerTakesTheIsland() {
        let timer = resolve(live(.timer)).layout
        let both = resolve(live(.timer, .nowPlaying), after: timer).layout
        #expect(both.shoulders == .single(.timer))
        #expect(both.island == .nowPlaying)
    }

    @Test func theTimerJoiningMusicTakesTheShouldersFromIt() {
        let music = resolve(live(.nowPlaying)).layout
        #expect(music.shoulders == .single(.nowPlaying))
        let both = resolve(live(.nowPlaying, .timer), after: music).layout
        #expect(both.shoulders == .single(.timer))
        #expect(both.island == .nowPlaying)
        // Stable on the next resolve.
        #expect(resolve(live(.nowPlaying, .timer), after: both).layout == both)
    }

    @Test func musicReturnsToTheShouldersWhenTheOtherGoes() {
        let both = resolve(live(.nowPlaying, .timer), after: resolve(live(.nowPlaying)).layout).layout
        let alone = resolve(live(.nowPlaying), after: both).layout
        #expect(alone.shoulders == .single(.nowPlaying))
        #expect(alone.island == nil)
    }

    @Test func withThreeTheOthersSplitTheShouldersAndMusicKeepsTheIsland() {
        let both = resolve(live(.nowPlaying, .timer), after: resolve(live(.nowPlaying)).layout).layout
        let three = resolve(live(.nowPlaying, .timer, .download), after: both).layout
        #expect(three.shoulders == .split(left: .timer, right: .download))
        #expect(three.island == .nowPlaying)
    }

    @Test func nothingMovesWhileHovered() {
        let music = resolve(live(.nowPlaying)).layout
        let hovered = resolve(live(.nowPlaying, .timer), after: music, hovered: true).layout
        #expect(hovered.shoulders == .single(.nowPlaying))
        #expect(hovered.island == .timer)
    }
}

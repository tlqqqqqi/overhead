import Foundation
import Testing
@testable import Overhead

/// Drives a `HoverIntent` the way the app will: pointer samples and timer firings on a clock
/// the test moves by hand. Timers fire only when the test advances past their deadline.
private struct Harness {
    var hover = HoverIntent(timing: HoverTiming(openDelay: 0.12, closeDelay: 0.6))
    var now: TimeInterval = 0
    var intents: [HoverIntent.Intent] = []

    mutating func pointer(_ regions: Set<HoverRegion>, at t: TimeInterval) {
        advance(to: t)
        hover.pointer(in: regions, at: t)
    }

    /// Fires every timer due at or before `t`, in order, then moves the clock to `t`.
    mutating func advance(to t: TimeInterval) {
        while let pending = hover.pendingTimer, pending.deadline < t - 1e-9 {
            now = pending.deadline
            if let intent = hover.timerFired(id: pending.id, at: now) { intents.append(intent) }
        }
        now = t
    }

    /// Like `advance(to:)` but also fires a timer whose deadline is exactly `t`.
    mutating func settle(at t: TimeInterval) {
        advance(to: t)
        if let pending = hover.pendingTimer, pending.deadline <= t + 1e-9,
           let intent = hover.timerFired(id: pending.id, at: t) {
            intents.append(intent)
        }
    }
}

struct HoverIntentTests {
    @Test func opensOnlyAfterTheOpenDelay() {
        var h = Harness()
        h.pointer([.trigger], at: 1.0)
        h.settle(at: 1.11)
        #expect(h.intents.isEmpty)
        h.settle(at: 1.12)
        #expect(h.intents == [.open])
    }

    @Test func leavingTheTriggerBeforeTheDelayCancelsTheOpen() {
        var h = Harness()
        h.pointer([.trigger], at: 1.0)
        h.pointer([], at: 1.05)
        h.settle(at: 2.0)
        #expect(h.intents.isEmpty)
    }

    @Test func movingFromTheCentreToALiveShoulderBeforeTheDelayCancelsTheOpen() {
        var h = Harness()
        h.pointer([.trigger], at: 1.0)
        h.pointer([.liveItem], at: 1.08)
        h.settle(at: 2.0)
        #expect(h.intents.isEmpty)
    }

    @Test func aLiveShoulderNeverOpensThePanel() {
        var h = Harness()
        h.pointer([.liveItem], at: 1.0)
        h.settle(at: 5.0)
        #expect(h.intents.isEmpty)
    }

    @Test func bodyToGapToPillWithinTheGraceStaysOpen() {
        var h = Harness()
        h.pointer([.trigger], at: 0)
        h.settle(at: 0.12)
        h.pointer([.keepOpen], at: 0.5)   // body
        h.pointer([], at: 1.0)            // the gap between body and pill
        h.pointer([.keepOpen], at: 1.4)   // pill
        h.settle(at: 3.0)
        #expect(h.intents == [.open])
    }

    @Test func leavingForLongerThanTheGraceCloses() {
        var h = Harness()
        h.pointer([.trigger], at: 0)
        h.settle(at: 0.12)
        h.pointer([], at: 1.0)
        h.settle(at: 1.59)
        #expect(h.intents == [.open])
        h.settle(at: 1.6)
        #expect(h.intents == [.open, .close])
    }

    @Test func reEntryExactlyAtExpiryStaysOpen() {
        var h = Harness()
        h.pointer([.trigger], at: 0)
        h.settle(at: 0.12)
        h.pointer([], at: 1.0)
        // The pointer sample at the deadline is applied before the timer due at that moment.
        h.pointer([.keepOpen], at: 1.6)
        h.settle(at: 1.6)
        h.settle(at: 5.0)
        #expect(h.intents == [.open])
    }

    @Test func aStaleTimerIsIgnored() throws {
        var hover = HoverIntent(timing: HoverTiming(openDelay: 0.12, closeDelay: 0.6))
        hover.pointer(in: [.trigger], at: 0)
        let first = try #require(hover.pendingTimer)
        hover.pointer(in: [], at: 0.05)           // cancels the first open
        hover.pointer(in: [.trigger], at: 0.1)    // a new open with a new id
        let second = try #require(hover.pendingTimer)
        #expect(first.id != second.id)
        // The first timer was not cancelled in time by the run loop and fires late.
        #expect(hover.timerFired(id: first.id, at: 0.2) == nil)
        #expect(hover.timerFired(id: second.id, at: 0.22) == .open)
    }

    @Test func aTimerFiringEarlyIsIgnored() throws {
        var hover = HoverIntent(timing: HoverTiming(openDelay: 0.12, closeDelay: 0.6))
        hover.pointer(in: [.trigger], at: 0)
        let pending = try #require(hover.pendingTimer)
        #expect(hover.timerFired(id: pending.id, at: 0.05) == nil)
        #expect(hover.timerFired(id: pending.id, at: 0.12) == .open)
    }

    @Test func losingTheShoulderUnderAStillPointerOverEmptySpaceDoesNothing() {
        var h = Harness()
        h.pointer([.liveItem], at: 1.0)
        // The shoulder goes away; the re-check finds nothing under the pointer.
        h.pointer([], at: 2.0)
        h.settle(at: 5.0)
        #expect(h.intents.isEmpty)
    }

    @Test func losingTheShoulderUnderAStillPointerOverTheNotchOpensAfterTheDelay() {
        var h = Harness()
        h.pointer([.liveItem], at: 1.0)
        // The layout changes and the camera-centred trigger is now under the pointer.
        h.pointer([.trigger], at: 2.0)
        h.settle(at: 2.12)
        #expect(h.intents == [.open])
    }

    @Test func afterTheShellClosesByOtherMeansHoverCanOpenAgain() {
        var h = Harness()
        h.pointer([.trigger], at: 0)
        h.settle(at: 0.12)
        h.hover.shellDidClose()
        h.pointer([], at: 1.0)
        h.pointer([.trigger], at: 2.0)
        h.settle(at: 2.12)
        #expect(h.intents == [.open, .open])
    }
}

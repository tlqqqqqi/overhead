import Foundation
import Testing
@testable import Overhead

/// Holds a running async step until the test opens it.
@MainActor
private final class Gate {
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var open = false
    var hasWaiter: Bool { !waiters.isEmpty }
    func wait() async {
        if open { return }
        await withCheckedContinuation { waiters.append($0) }
    }
    func release() {
        open = true
        waiters.forEach { $0.resume() }
        waiters = []
    }
}

@MainActor
private func spinCalendar(until condition: () -> Bool) async {
    for _ in 0..<1_000 where !condition() { await Task.yield() }
}

@MainActor
struct RefreshCoalescerTests {
    @Test func aBurstDuringARefreshGivesOneMoreRefreshNotOnePerChange() async {
        let gate = Gate()
        var runs = 0
        let coalescer = RefreshCoalescer {
            runs += 1
            if runs == 1 { await gate.wait() }
        }
        let loop = coalescer.invalidate()
        await spinCalendar { runs == 1 }
        #expect(runs == 1)
        for _ in 0..<5 { #expect(coalescer.invalidate() == nil) }
        gate.release()
        await loop?.value
        #expect(runs == 2)
        #expect(coalescer.isIdle)
    }

    @Test func aChangeAfterTheLoopEndedStartsANewRefresh() async {
        var runs = 0
        let coalescer = RefreshCoalescer { runs += 1 }
        await coalescer.invalidate()?.value
        await coalescer.invalidate()?.value
        #expect(runs == 2)
    }

    @Test func storeChangesFromTheSourceDriveTheCoalescer() async {
        let store = FakeEventStore()
        let source = EventKitCalendarSource(backend: store, calendar: .current)
        var runs = 0
        let coalescer = RefreshCoalescer { runs += 1 }
        let watch = Task { @MainActor in
            for await _ in source.changes { _ = coalescer.invalidate() }
        }
        store.postChange()
        await spinCalendar { runs == 1 }
        #expect(runs == 1)
        watch.cancel()
    }
}

@MainActor
struct LatestRequestTests {
    @Test func aSupersededRequestsLateResultIsDropped() async {
        let gate = Gate()
        let latest = LatestRequest()
        let first = Task { @MainActor in
            await latest.run { @MainActor in
                await gate.wait()
                return "stale"
            }
        }
        await spinCalendar { gate.hasWaiter }
        let second = await latest.run { "fresh" }
        gate.release()
        #expect(second == "fresh")
        #expect(await first.value == nil)
    }

    @Test func aRequestAloneKeepsItsResult() async {
        let latest = LatestRequest()
        #expect(await latest.run { 42 } == 42)
    }

    @Test func invalidatingDropsTheResultInFlight() async {
        let gate = Gate()
        let latest = LatestRequest()
        let pending = Task { @MainActor in
            await latest.run { @MainActor in
                await gate.wait()
                return 1
            }
        }
        await spinCalendar { gate.hasWaiter }
        latest.invalidate()
        gate.release()
        #expect(await pending.value == nil)
    }
}

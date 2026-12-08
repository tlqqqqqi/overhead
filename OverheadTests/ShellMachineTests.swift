import Foundation
import Testing
@testable import Overhead

private func track(_ title: String) -> PeekItem { PeekItem(key: "track", text: title) }
private func alert(_ text: String) -> PeekItem { PeekItem(key: "alert.cpu", text: text) }
private func agent(_ text: String) -> PeekItem { PeekItem(key: "agent.done", text: text) }

private func machine() -> ShellMachine {
    ShellMachine(peekDuration: 2.5, queueCapacity: 3)
}

/// Fires the machine's peek timer if it is due at `t`.
private func settle(_ shell: inout ShellMachine, at t: TimeInterval) {
    while let pending = shell.pendingTimer, pending.deadline <= t + 1e-9 {
        shell.timerFired(id: pending.id, at: pending.deadline)
    }
}

struct ShellMachineTests {
    @Test func startsClosed() {
        #expect(machine().state == .closed)
    }

    @Test func hoverIntentsOpenAndClose() {
        var shell = machine()
        shell.apply(.open, at: 0)
        #expect(shell.state == .open)
        shell.apply(.close, at: 1)
        #expect(shell.state == .closed)
    }

    @Test func aPeekShowsForItsDurationThenCloses() {
        var shell = machine()
        shell.requestPeek(alert("CPU 95%"), at: 0)
        #expect(shell.state == .peek(alert("CPU 95%")))
        settle(&shell, at: 2.4)
        #expect(shell.state == .peek(alert("CPU 95%")))
        settle(&shell, at: 2.5)
        #expect(shell.state == .closed)
    }

    @Test func peeksQueueAndShowOneAfterAnother() {
        var shell = machine()
        shell.requestPeek(alert("CPU 95%"), at: 0)
        shell.requestPeek(agent("Claude finished"), at: 1)
        settle(&shell, at: 2.5)
        #expect(shell.state == .peek(agent("Claude finished")))
        settle(&shell, at: 5.0)
        #expect(shell.state == .closed)
    }

    @Test func aWithdrawnPeekNeverShowsButTheOneShowingStays() {
        var shell = machine()
        shell.requestPeek(alert("CPU 95%"), at: 0)
        shell.requestPeek(agent("Claude finished"), at: 1)
        shell.withdrawPeek("agent.done")
        shell.withdrawPeek("alert.cpu")
        #expect(shell.state == .peek(alert("CPU 95%")))
        settle(&shell, at: 2.5)
        #expect(shell.state == .closed)
    }

    @Test func openWinsOverAPeek() {
        var shell = machine()
        shell.requestPeek(alert("CPU 95%"), at: 0)
        shell.apply(.open, at: 1)
        #expect(shell.state == .open)
        // The ended peek's timer does not close the open panel.
        settle(&shell, at: 10)
        #expect(shell.state == .open)
    }

    @Test func peeksArrivingWhileOpenWaitAndShowAfterClose() {
        var shell = machine()
        shell.apply(.open, at: 0)
        shell.requestPeek(agent("Claude finished"), at: 1)
        #expect(shell.state == .open)
        shell.apply(.close, at: 2)
        #expect(shell.state == .peek(agent("Claude finished")))
    }

    @Test func repeatedTrackPeeksCoalesceToTheLatest() {
        var shell = machine()
        shell.requestPeek(alert("CPU 95%"), at: 0)
        shell.requestPeek(track("Song A"), at: 0.5)
        shell.requestPeek(track("Song B"), at: 0.7)
        shell.requestPeek(track("Song C"), at: 0.9)
        settle(&shell, at: 2.5)
        #expect(shell.state == .peek(track("Song C")))
        settle(&shell, at: 5.0)
        #expect(shell.state == .closed)
    }

    @Test func aTrackPeekReplacesTheShowingOneAndRestartsItsTime() {
        var shell = machine()
        shell.requestPeek(track("Song A"), at: 0)
        shell.requestPeek(track("Song B"), at: 2.0)
        #expect(shell.state == .peek(track("Song B")))
        settle(&shell, at: 4.4)
        #expect(shell.state == .peek(track("Song B")))
        settle(&shell, at: 4.5)
        #expect(shell.state == .closed)
    }

    @Test func theQueueIsBoundedAndDropsTheOldestWaiting() {
        var shell = machine()   // capacity 3 waiting peeks
        shell.apply(.open, at: 0)
        shell.requestPeek(PeekItem(key: "a", text: "1"), at: 0)
        shell.requestPeek(PeekItem(key: "b", text: "2"), at: 0)
        shell.requestPeek(PeekItem(key: "c", text: "3"), at: 0)
        shell.requestPeek(PeekItem(key: "d", text: "4"), at: 0)
        shell.apply(.close, at: 1)
        #expect(shell.state == .peek(PeekItem(key: "b", text: "2")))
    }

    @Test func aStalePeekTimerIsIgnored() throws {
        var shell = machine()
        shell.requestPeek(track("Song A"), at: 0)
        let first = try #require(shell.pendingTimer)
        shell.requestPeek(track("Song B"), at: 2.0)   // restarts with a new id
        shell.timerFired(id: first.id, at: 2.5)
        #expect(shell.state == .peek(track("Song B")))
    }

    @Test func closeWhileClosedChangesNothing() {
        var shell = machine()
        shell.apply(.close, at: 0)
        #expect(shell.state == .closed)
        #expect(shell.pendingTimer == nil)
    }
}

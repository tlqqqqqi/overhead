import Foundation
import Testing
@testable import Overhead

struct DownloadHistoryTests {
    private func makeStore(_ temp: TempDir, _ clock: StoreClock) -> ShelfStore {
        ShelfStore(
            root: temp.url.appendingPathComponent("Shelf", isDirectory: true),
            now: { clock.now }, bootTime: { clock.bootTime }
        )
    }

    @Test func aRecordKeepsTitleSiteResultAndTimeNewestFirst() throws {
        let temp = try TempDir()
        let clock = StoreClock()
        let store = makeStore(temp, clock)
        store.record(title: "A talk", site: "YouTube", result: .finished)
        clock.now += 60
        store.record(title: "Xy12AbCd-34", site: "YouTube", result: .failed)
        #expect(store.history.map(\.title) == ["Xy12AbCd-34", "A talk"])
        #expect(store.history.first?.result == .failed)
        #expect(store.history.first?.date == clock.now)
        #expect(store.history.last?.site == "YouTube")
    }

    @Test func historySurvivesARelaunchAndAPrune() throws {
        let temp = try TempDir()
        let clock = StoreClock()
        makeStore(temp, clock).record(title: "A talk", site: "Vimeo", result: .cancelled)
        let again = makeStore(temp, clock)
        again.prune()
        #expect(again.history.map(\.title) == ["A talk"])
        #expect(again.history.first?.result == .cancelled)
    }

    @Test func historyFollowsTheShelfLifetimeADayOrARestart() throws {
        let temp = try TempDir()
        let clock = StoreClock()
        let store = makeStore(temp, clock)
        store.record(title: "old", site: "X", result: .finished)
        clock.now += 3600
        store.record(title: "new", site: "X", result: .finished)
        clock.now += 23 * 3600
        store.prune()
        #expect(store.history.map(\.title) == ["new"])
        clock.bootTime = clock.now
        clock.now += 1
        store.prune()
        #expect(store.history.isEmpty)
        #expect(makeStore(temp, clock).history.isEmpty)
    }

    @Test func historyIsCapped() throws {
        let temp = try TempDir()
        let store = makeStore(temp, StoreClock())
        for index in 0..<(ShelfStore.historyLimit + 5) {
            store.record(title: "\(index)", site: "X", result: .finished)
        }
        #expect(store.history.count == ShelfStore.historyLimit)
        #expect(store.history.first?.title == "\(ShelfStore.historyLimit + 4)")
    }

    @Test func clearingTheShelfKeepsTheHistory() throws {
        let temp = try TempDir()
        let store = makeStore(temp, StoreClock())
        store.record(title: "A", site: "X", result: .finished)
        store.clear()
        #expect(store.history.count == 1)
    }
}

import Foundation
import Testing
@testable import Overhead

/// The closed-notch download indicator: bytes done over total bytes, and a count past one.
@MainActor
struct DownloadAggregateTests {
    private func card(_ phase: DownloadCard.Phase) -> DownloadCard {
        DownloadCard(id: UUID(), link: URL(string: "https://youtu.be/x")!, site: "YouTube", phase: phase)
    }

    @Test func knownSizesWeighByBytes() {
        // 10% of 100 MB and 50% of 300 MB: 160 of 400 MB = 40%, not the plain 30%.
        let total = ShelfModule.downloadTotals([
            card(.running(0.1, size: 100)), card(.running(0.5, size: 300)),
        ])
        #expect(abs((total.progress ?? -1) - 0.4) < 1e-9)
        #expect(total.running == 2)
    }

    @Test func anUnknownSizeWeighsAsTheAverageKnownSize() {
        // Known: 100 at 0.2, 300 at 0.6 (average size 200). Unknown at 0.9 weighs 200:
        // (20 + 180 + 180) / 600.
        let total = ShelfModule.downloadTotals([
            card(.running(0.2, size: 100)), card(.running(0.6, size: 300)), card(.running(0.9, size: nil)),
        ])
        #expect(abs((total.progress ?? -1) - 380.0 / 600.0) < 1e-9)
        #expect(total.running == 3)
    }

    @Test func noSizeKnownAveragesTheFractions() {
        let total = ShelfModule.downloadTotals([card(.running(0.2, size: nil)), card(.running(0.4, size: nil))])
        #expect(abs((total.progress ?? -1) - 0.3) < 1e-9)
    }

    @Test func aCardWithoutAFractionIsLeftOutButCounted() {
        let total = ShelfModule.downloadTotals([card(.running(nil, size: nil)), card(.running(0.5, size: 100))])
        #expect(total.progress == 0.5)
        #expect(total.running == 2)
    }

    @Test func nothingKnownIsIndeterminate() {
        let total = ShelfModule.downloadTotals([card(.running(nil, size: nil))])
        #expect(total.progress == nil)
        #expect(total.running == 1)
    }

    @Test func queuedAndEndedCardsDoNotCount() {
        let total = ShelfModule.downloadTotals([
            card(.running(0.25, size: 100)), card(.queued), card(.choosing),
            card(.finished(URL(fileURLWithPath: "/tmp/a"))),
        ])
        #expect(total.progress == 0.25)
        #expect(total.running == 1)
    }

    @Test func theShoulderCountsOnlyPastOneRunningDownload() {
        #expect(ShelfModule.downloadShoulder(progress: 0.5, running: 1).count == nil)
        #expect(ShelfModule.downloadShoulder(progress: 0.5, running: 2).count == 2)
        #expect(ShelfModule.downloadShoulder(progress: nil, running: 3).count == 3)
        #expect(ShelfModule.downloadShoulder(progress: 0.4, running: 2).trail == .value("40%"))
        #expect(ShelfModule.downloadShoulder(progress: nil, running: 2).lead == .ring(progress: nil))
    }
}

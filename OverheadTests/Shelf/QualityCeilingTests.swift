import Foundation
import Testing
@testable import Overhead

/// A playlist's quality is a ceiling: each video takes its own highest height at or below it.
struct QualityCeilingTests {
    private func heights(_ values: [Int]) -> [HeightChoice] {
        values.map { HeightChoice(height: $0, codec: .avc1) }
    }

    @Test func theHighestHeightAtOrBelowTheCeilingIsTaken() {
        #expect(DownloadOptions.Quality.height(1440).capped(to: heights([2160, 1440, 1080])) == .height(1440))
        #expect(DownloadOptions.Quality.height(1440).capped(to: heights([1080, 720])) == .height(1080))
        #expect(DownloadOptions.Quality.height(2160).capped(to: heights([2160, 1440])) == .height(2160))
        #expect(DownloadOptions.Quality.height(1080).capped(to: heights([1440, 1088, 720])) == .height(720))
    }

    @Test func aCeilingBelowEveryHeightTakesTheLowest() {
        #expect(DownloadOptions.Quality.height(720).capped(to: heights([2160, 1080])) == .height(1080))
    }

    @Test func autoStaysAutoAndNoFormatsMeanAuto() {
        #expect(DownloadOptions.Quality.auto.capped(to: heights([2160, 1080])) == .auto)
        #expect(DownloadOptions.Quality.height(1080).capped(to: []) == .auto)
    }

    @Test func thePlaylistPickerOffersTheFixedCeilings() {
        #expect(DownloadOptions.Quality.ceilings == [.auto, .height(2160), .height(1440), .height(1080), .height(720)])
    }
}

import Testing
@testable import Overhead

/// A choosing card's options row must fit the shelf's width: when the full labels do not fit,
/// the quality menu drops " · MP4" first, then the HD/4K badge (bug #46).
struct DownloadOptionsFitTests {
    @Test(arguments: [
        (0, "Up to 1080p HD \u{00B7} MP4"),
        (1, "Up to 1080p HD"),
        (2, "Up to 1080p"),
    ])
    func aCeilingLabelShortensStepByStep(compact: Int, expected: String) {
        #expect(DownloadOptionsRow.label(.height(1080), formats: nil, isCeiling: true, compact: compact) == expected)
    }

    @Test func autoAndTheReadyMadeFileNeverChange() {
        for compact in 0...2 {
            #expect(DownloadOptionsRow.label(.auto, formats: nil, isCeiling: true, compact: compact) == "Auto")
            #expect(DownloadOptionsRow.label(.readyMP4, formats: nil, compact: compact) == "MP4")
        }
    }
}

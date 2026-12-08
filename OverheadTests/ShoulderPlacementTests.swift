import Testing
@testable import Overhead

/// Which part of a feature's shoulder content goes into which slot.
struct ShoulderPlacementTests {
    @Test func aLoneFeatureSplitsAcrossBothShoulders() {
        let placed = ShoulderPlacement.parts(for: .single(.nowPlaying), oneSided: { _ in false })
        #expect(placed == [.init(kind: .nowPlaying, part: .lead, slot: .left),
                           .init(kind: .nowPlaying, part: .trail, slot: .right)])
    }

    @Test func aOneSidedLoneFeatureSitsCompactOnTheRightOnly() {
        let placed = ShoulderPlacement.parts(for: .single(.systemAlert), oneSided: { $0 == .systemAlert })
        #expect(placed == [.init(kind: .systemAlert, part: .compact, slot: .right)])
    }

    @Test func twoFeaturesEachTakeOneShoulderCompact() {
        let placed = ShoulderPlacement.parts(for: .split(left: .timer, right: .systemAlert), oneSided: { _ in true })
        #expect(placed == [.init(kind: .timer, part: .compact, slot: .left),
                           .init(kind: .systemAlert, part: .compact, slot: .right)])
    }

    @Test func noFeatureNoParts() {
        #expect(ShoulderPlacement.parts(for: .empty, oneSided: { _ in true }).isEmpty)
    }
}

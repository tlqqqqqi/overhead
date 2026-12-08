import Testing
@testable import Overhead

/// pausing a video swapped the sound bars for the pause symbol in one frame.
/// A change of kind now cross-fades; a change within a kind (a new value) does not re-insert.
struct ShoulderTrailKindTests {
    @Test func barsAndThePauseSymbolAreDifferentKinds() {
        #expect(ShoulderContent.Trail.waveform().kind != ShoulderContent.Trail.symbol("pause.fill").kind)
        #expect(ShoulderContent.Trail.symbol("pause.fill").kind != ShoulderContent.Trail.symbol("play.fill").kind)
    }

    @Test func aNewValueIsTheSameKind() {
        #expect(ShoulderContent.Trail.value("1").kind == ShoulderContent.Trail.value("2").kind)
        #expect(ShoulderContent.Trail.waveform().kind == ShoulderContent.Trail.waveform(SoundLevels?.none).kind)
    }
}

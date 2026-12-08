import Foundation
import Testing
@testable import Overhead

struct LevelStepTests {
    @Test func stepsLandOnTheGridAndClamp() {
        #expect(LevelStep.next(from: 0.5, by: 1.0 / 16) == 0.5625)
        #expect(LevelStep.next(from: 0.5, by: -1.0 / 16) == 0.4375)
        // Off the grid (the slider left it there): the next grid point in the key's direction.
        #expect(LevelStep.next(from: 0.52, by: 1.0 / 16) == 0.5625)
        #expect(LevelStep.next(from: 0.52, by: -1.0 / 16) == 0.5)
        #expect(LevelStep.next(from: 0.5, by: 1.0 / 64) == 0.515625)
        #expect(LevelStep.next(from: 0.97, by: 1.0 / 16) == 1.0)
        #expect(LevelStep.next(from: 1.0, by: 1.0 / 16) == 1.0)
        #expect(LevelStep.next(from: 0.02, by: -1.0 / 16) == 0.0)
        #expect(LevelStep.next(from: 0.0, by: -1.0 / 16) == 0.0)
    }

    /// A device that keeps 0.0624 for 0.0625 made every press ask for 6% again.
    @Test func aLevelWithinToleranceOfAGridPointStepsFromThatPoint() {
        #expect(LevelStep.next(from: 0.0624, by: 1.0 / 16) == 0.125)
        #expect(LevelStep.next(from: 0.0626, by: -1.0 / 16) == 0.0)
        #expect(LevelStep.next(from: 0.4999, by: 1.0 / 64) == 0.515625)
        #expect(LevelStep.next(from: 0.9999, by: 1.0 / 16) == 1.0)
        #expect(LevelStep.next(from: 0.0001, by: -1.0 / 16) == 0.0)
    }
}

@MainActor
struct LevelApplierTests {
    private func make() -> (FakeAudioHardware, FakeBrightnessSource, LevelApplier) {
        let hardware = FakeAudioHardware()
        let brightness = FakeBrightnessSource()
        let applier = LevelApplier(volume: CoreAudioVolumeSource(hardware: hardware), brightness: brightness)
        return (hardware, brightness, applier)
    }

    @Test func aVolumeStepSetsTheDeviceAndShowsTheNewLevel() {
        let (hardware, _, applier) = make()
        #expect(applier.apply(.volume(1.0 / 16)) == LevelItem(kind: .volume, value: 0.5625, muted: false))
        #expect(hardware.volumes[40] == 0.5625)
    }

    private func volumeSets(_ hardware: FakeAudioHardware) -> [Float32] {
        hardware.sets.filter { $0.0 == "volume" }.map(\.1)
    }

    /// A device that keeps 0.0624 for 0.0625 made every press ask for 6% again.
    /// Every press reads the device afresh; the grid tolerance makes 0.0624 count as 0.0625.
    @Test func aDeviceThatSettlesJustBelowTheGridStillClimbs() {
        let (hardware, _, applier) = make()
        hardware.volumes[40] = 0
        hardware.settle = { $0 == 0.0625 ? 0.0624 : $0 }
        _ = applier.apply(.volume(1.0 / 16))
        #expect(applier.apply(.volume(1.0 / 16)) == LevelItem(kind: .volume, value: 0.125, muted: false))
        #expect(applier.apply(.volume(1.0 / 16)) == LevelItem(kind: .volume, value: 0.1875, muted: false))
        #expect(volumeSets(hardware) == [0.0625, 0.125, 0.1875])
    }

    /// A device that still reads its old 0 steps from 0 again: the press repeats 0.0625 rather
    /// than trusting a remembered target over the hardware (accepted in review).
    @Test func aStaleZeroReadTwiceStepsFromZero() {
        let (hardware, _, applier) = make()
        hardware.volumes[40] = 0
        _ = applier.apply(.volume(1.0 / 16))
        hardware.staleReads = [0, 0]
        // One read per press: both stale presses repeat 0.0625, the next one climbs.
        #expect(applier.apply(.volume(1.0 / 16)) == LevelItem(kind: .volume, value: 0.0625, muted: false))
        #expect(applier.apply(.volume(1.0 / 16)) == LevelItem(kind: .volume, value: 0.0625, muted: false))
        #expect(applier.apply(.volume(1.0 / 16)) == LevelItem(kind: .volume, value: 0.125, muted: false))
        #expect(volumeSets(hardware) == [0.0625, 0.0625, 0.0625, 0.125])
    }

    /// The slider lowered the level and the read already sees it before the listener fires:
    /// Volume Down steps from the low level, never from an older, higher one.
    @Test func aSliderDropVisibleToTheReadIsWhereVolumeDownStarts() {
        let (hardware, _, applier) = make()
        hardware.volumes[40] = 0.875
        _ = applier.apply(.volume(1.0 / 16))
        hardware.volumes[40] = 0.125
        #expect(applier.apply(.volume(-1.0 / 16)) == LevelItem(kind: .volume, value: 0.0625, muted: false))
        #expect(volumeSets(hardware) == [0.9375, 0.0625])
    }

    /// Another controller drops the level from 1.0 to 0.1 while a
    /// Volume Down press is under way, before the write's own read. The step is taken from
    /// the read right before the write: 0.0625, never 0.9375.
    @Test func anOutsideDropDuringAPressIsWhereTheStepStarts() {
        let (hardware, _, applier) = make()
        hardware.volumes[40] = 1.0
        hardware.afterLookup = { if $0 == 2 { hardware.volumes[40] = 0.1 } }
        let shown = applier.apply(.volume(-1.0 / 16))
        #expect(volumeSets(hardware) == [0.0625])
        #expect(shown == LevelItem(kind: .volume, value: 0.0625, muted: false))
    }

    @Test func aPressReadsTheLevelOnceRightBeforeItsWrite() {
        let (hardware, _, applier) = make()
        _ = applier.apply(.volume(1.0 / 16))
        #expect(hardware.volumeReads == 1)
    }

    @Test func aRouteChangeBetweenReadAndWriteAbandonsTheStep() {
        let (hardware, _, applier) = make()
        hardware.volumes[77] = 0.75
        hardware.mutes[77] = false
        hardware.settableVolume = [40, 77]
        hardware.afterRead = { hardware.defaultDevice = 77 }
        #expect(applier.apply(.volume(1.0 / 16)) == nil)
        #expect(hardware.sets.isEmpty)
        // The next press works on the new output from its own level.
        hardware.afterRead = {}
        #expect(applier.apply(.volume(1.0 / 16)) == LevelItem(kind: .volume, value: 0.8125, muted: false))
        #expect(hardware.volumes[77] == 0.8125)
        #expect(hardware.volumes[40] == 0.5)
    }

    /// Mute and unmute write only the mute property, whatever was stepped before and whatever
    /// the device reads now.
    @Test func bothMuteTransitionsWriteNoVolume() {
        let (hardware, _, applier) = make()
        _ = applier.apply(.volume(1.0 / 16))
        hardware.volumes[40] = 0.125
        hardware.staleReads = [0.9]
        #expect(applier.apply(.toggleMute) == LevelItem(kind: .volume, value: Double(Float32(0.9)), muted: true))
        #expect(applier.apply(.toggleMute) == LevelItem(kind: .volume, value: 0.125, muted: false))
        #expect(hardware.sets.map(\.0) == ["volume", "mute", "mute"])
        #expect(hardware.volumes[40] == 0.125)
    }

    @Test func aRouteChangeBetweenReadAndMuteWritesNothing() {
        let (hardware, _, applier) = make()
        hardware.volumes[77] = 0.75
        hardware.mutes[77] = false
        hardware.settableMute = [40, 77]
        hardware.afterRead = { hardware.defaultDevice = 77 }
        #expect(applier.apply(.toggleMute) == nil)
        #expect(hardware.sets.isEmpty)
    }

    @Test func aVolumeKeyWhileMutedUnmutesAndSteps() {
        let (hardware, _, applier) = make()
        hardware.mutes[40] = true
        #expect(applier.apply(.volume(-1.0 / 16)) == LevelItem(kind: .volume, value: 0.4375, muted: false))
        #expect(hardware.mutes[40] == false)
        #expect(hardware.volumes[40] == 0.4375)
        // The level is set before the sound comes back.
        #expect(hardware.sets.map(\.0) == ["volume", "mute"])
    }

    @Test func muteToggles() {
        let (hardware, _, applier) = make()
        #expect(applier.apply(.toggleMute) == LevelItem(kind: .volume, value: 0.5, muted: true))
        #expect(hardware.mutes[40] == true)
        #expect(applier.apply(.toggleMute) == LevelItem(kind: .volume, value: 0.5, muted: false))
        #expect(hardware.mutes[40] == false)
    }

    @Test func theEndOfTheRangeStillShows() {
        let (hardware, brightness, applier) = make()
        hardware.volumes[40] = 1.0
        #expect(applier.apply(.volume(1.0 / 16)) == LevelItem(kind: .volume, value: 1.0, muted: false))
        brightness.value = 0
        #expect(applier.apply(.brightness(-1.0 / 16)) == LevelItem(kind: .brightness, value: 0, muted: false))
    }

    @Test func aBrightnessStepSetsTheDisplay() {
        let (_, brightness, applier) = make()
        #expect(applier.apply(.brightness(1.0 / 64)) == LevelItem(kind: .brightness, value: 0.515625, muted: false))
        #expect(brightness.sets == [0.515625])
    }

    @Test func aFailedChangeShowsNothing() {
        let (hardware, brightness, applier) = make()
        hardware.settableVolume = []
        #expect(applier.apply(.volume(1.0 / 16)) == nil)
        brightness.canSet = false
        #expect(applier.apply(.brightness(1.0 / 16)) == nil)
    }

    @Test func capabilitiesFollowTheDefaultOutputAndTheDisplay() {
        let (hardware, brightness, applier) = make()
        #expect(applier.capabilities(trusted: true) == KeyCapabilities(trusted: true, volume: true, mute: true, brightness: true))
        hardware.settableVolume = []
        brightness.canSet = false
        #expect(applier.capabilities(trusted: true) == KeyCapabilities(trusted: true, volume: false, mute: true, brightness: false))
        hardware.defaultDevice = nil
        #expect(applier.capabilities(trusted: false) == KeyCapabilities(trusted: false, volume: false, mute: false, brightness: false))
    }
}

struct OwnChangeFilterTests {
    @Test func listenerEventsRightAfterOurOwnChangeAreOurs() {
        var filter = OwnChangeFilter(window: 0.5)
        filter.applied(at: 10)
        #expect(filter.isOwn(at: 10.1))
        #expect(filter.isOwn(at: 10.5))
        #expect(!filter.isOwn(at: 10.6))
    }

    @Test func aHeldKeyKeepsTheWindowOpen() {
        var filter = OwnChangeFilter(window: 0.5)
        filter.applied(at: 10)
        filter.applied(at: 10.4)
        #expect(filter.isOwn(at: 10.8))
    }

    @Test func withNoChangeOfOursEverythingIsOutside() {
        #expect(!OwnChangeFilter(window: 0.5).isOwn(at: 0))
    }
}

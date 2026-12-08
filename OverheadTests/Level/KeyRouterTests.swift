import CoreGraphics
import Foundation
import Testing
@testable import Overhead

struct MediaKeyEventTests {
    /// data1 of an NX_SYSDEFINED aux-control event: key code in the high 16 bits, the key state
    /// (0x0A down, 0x0B up) in bits 8-15, bit 0 set on an auto-repeat.
    private func data1(key: Int, down: Bool, repeating: Bool = false) -> Int {
        (key << 16) | ((down ? 0x0A : 0x0B) << 8) | (repeating ? 1 : 0)
    }

    @Test func keyDownsAndUpsDecodeToTheirKeys() {
        #expect(MediaKeyEvent(subtype: 8, data1: data1(key: 0, down: true)) == MediaKeyEvent(key: .soundUp, isDown: true))
        #expect(MediaKeyEvent(subtype: 8, data1: data1(key: 1, down: false)) == MediaKeyEvent(key: .soundDown, isDown: false))
        #expect(MediaKeyEvent(subtype: 8, data1: data1(key: 2, down: true, repeating: true)) == MediaKeyEvent(key: .brightnessUp, isDown: true, isRepeat: true))
        #expect(MediaKeyEvent(subtype: 8, data1: data1(key: 2, down: true))?.isRepeat == false)
        #expect(MediaKeyEvent(subtype: 8, data1: data1(key: 3, down: true)) == MediaKeyEvent(key: .brightnessDown, isDown: true))
        #expect(MediaKeyEvent(subtype: 8, data1: data1(key: 7, down: true)) == MediaKeyEvent(key: .mute, isDown: true))
    }

    @Test func otherSubtypesKeysAndStatesAreIgnored() {
        #expect(MediaKeyEvent(subtype: 7, data1: data1(key: 2, down: true)) == nil)
        #expect(MediaKeyEvent(subtype: 8, data1: data1(key: 16, down: true)) == nil)   // play
        #expect(MediaKeyEvent(subtype: 8, data1: (2 << 16) | (0x05 << 8)) == nil)
    }

    /// A disabled tap is never turned back on by the callback; it latches off.
    @Test func aDisabledTapReportsWhyAndIsNotReEnabled() {
        #expect(EventTapResponse(for: .tapDisabledByTimeout) == .disabled(.timeout))
        #expect(EventTapResponse(for: .tapDisabledByUserInput) == .disabled(.userInput))
        #expect(EventTapResponse(for: CGEventType(rawValue: 14)!) == .decode)
        #expect(EventTapResponse(for: .keyDown) == .ignore)
    }
}

struct KeyRouterTests {
    private let all = KeyCapabilities(trusted: true, volume: true, mute: true, brightness: true)
    private let plain = KeyModifiers(option: false, shift: false)

    private func down(_ key: MediaKey) -> MediaKeyEvent { MediaKeyEvent(key: key, isDown: true) }
    private func held(_ key: MediaKey) -> MediaKeyEvent { MediaKeyEvent(key: key, isDown: true, isRepeat: true) }
    private func up(_ key: MediaKey) -> MediaKeyEvent { MediaKeyEvent(key: key, isDown: false) }

    @Test func eachKeyAppliesItsActionAndItsKeyUpIsSwallowedToo() {
        var router = KeyRouter()
        #expect(router.route(down(.soundUp), plain, all) == .apply(.volume(1.0 / 16)))
        #expect(router.route(up(.soundUp), plain, all) == .swallow)
        #expect(router.route(down(.soundDown), plain, all) == .apply(.volume(-1.0 / 16)))
        #expect(router.route(down(.mute), plain, all) == .apply(.toggleMute))
        #expect(router.route(down(.brightnessUp), plain, all) == .apply(.brightness(1.0 / 16)))
        #expect(router.route(down(.brightnessDown), plain, all) == .apply(.brightness(-1.0 / 16)))
    }

    @Test func optionAndShiftMakeFineSteps() {
        var router = KeyRouter()
        let fine = KeyModifiers(option: true, shift: true)
        #expect(router.route(down(.soundUp), fine, all) == .apply(.volume(1.0 / 64)))
        #expect(router.route(down(.brightnessDown), fine, all) == .apply(.brightness(-1.0 / 64)))
    }

    @Test func shiftAloneKeepsTheNormalStep() {
        var router = KeyRouter()
        #expect(router.route(down(.soundUp), KeyModifiers(option: false, shift: true), all) == .apply(.volume(1.0 / 16)))
    }

    @Test func optionAlonePassesThroughDownAndUp() {
        var router = KeyRouter()
        let option = KeyModifiers(option: true, shift: false)
        #expect(router.route(down(.soundUp), option, all) == .pass)
        #expect(router.route(up(.soundUp), option, all) == .pass)
        #expect(router.route(down(.brightnessUp), option, all) == .pass)
    }

    @Test func aKeyWhoseActionCannotBeAppliedPassesThrough() {
        var router = KeyRouter()
        let noVolume = KeyCapabilities(trusted: true, volume: false, mute: true, brightness: true)
        #expect(router.route(down(.soundUp), plain, noVolume) == .pass)
        #expect(router.route(up(.soundUp), plain, noVolume) == .pass)
        #expect(router.route(down(.mute), plain, noVolume) == .apply(.toggleMute))
        let noBrightness = KeyCapabilities(trusted: true, volume: true, mute: true, brightness: false)
        #expect(router.route(down(.brightnessUp), plain, noBrightness) == .pass)
        let noMute = KeyCapabilities(trusted: true, volume: true, mute: false, brightness: true)
        #expect(router.route(down(.mute), plain, noMute) == .pass)
    }

    @Test func withoutAccessibilityEveryKeyPasses() {
        var router = KeyRouter()
        let untrusted = KeyCapabilities(trusted: false, volume: true, mute: true, brightness: true)
        #expect(router.route(down(.soundUp), plain, untrusted) == .pass)
        #expect(router.route(down(.brightnessUp), plain, untrusted) == .pass)
    }

    @Test func aKeyUpFollowsItsKeyDownWhateverHappenedBetween() {
        var router = KeyRouter()
        // Swallowed down: its up is swallowed even with Option pressed meanwhile.
        _ = router.route(down(.soundUp), plain, all)
        #expect(router.route(up(.soundUp), KeyModifiers(option: true, shift: false), all) == .swallow)
        // Passed down: its up passes even though the key could now be applied.
        _ = router.route(down(.brightnessUp), KeyModifiers(option: true, shift: false), all)
        #expect(router.route(up(.brightnessUp), plain, all) == .pass)
        // An up with no down seen passes.
        #expect(router.route(up(.mute), plain, all) == .pass)
    }

    @Test func heldKeyRepeatsKeepApplyingTheActionChosenOnKeyDown() {
        var router = KeyRouter()
        let fine = KeyModifiers(option: true, shift: true)
        #expect(router.route(down(.soundDown), fine, all) == .apply(.volume(-1.0 / 64)))
        // Modifiers and capabilities changing mid-hold do not change who owns the gesture.
        #expect(router.route(held(.soundDown), plain, all) == .apply(.volume(-1.0 / 64)))
        let none = KeyCapabilities(trusted: true, volume: false, mute: false, brightness: false)
        #expect(router.route(held(.soundDown), KeyModifiers(option: true, shift: false), none) == .apply(.volume(-1.0 / 64)))
        #expect(router.route(up(.soundDown), plain, none) == .swallow)
    }

    @Test func aPassedPressKeepsPassingItsRepeats() {
        var router = KeyRouter()
        let option = KeyModifiers(option: true, shift: false)
        #expect(router.route(down(.brightnessUp), option, all) == .pass)
        #expect(router.route(held(.brightnessUp), plain, all) == .pass)
        #expect(router.route(up(.brightnessUp), plain, all) == .pass)
        // A repeat whose press was never seen (the tap started mid-hold) passes too.
        #expect(router.route(held(.soundUp), plain, all) == .pass)
        #expect(router.route(up(.soundUp), plain, all) == .pass)
    }

    @Test func muteAppliesOncePerPhysicalPress() {
        var router = KeyRouter()
        #expect(router.route(down(.mute), plain, all) == .apply(.toggleMute))
        #expect(router.route(held(.mute), plain, all) == .swallow)
        #expect(router.route(held(.mute), plain, all) == .swallow)
        #expect(router.route(up(.mute), plain, all) == .swallow)
        #expect(router.route(down(.mute), plain, all) == .apply(.toggleMute))
    }

    @Test func resetForgetsEveryGesture() {
        var router = KeyRouter()
        _ = router.route(down(.soundUp), plain, all)
        router.reset()
        #expect(router.route(up(.soundUp), plain, all) == .pass)
    }
}

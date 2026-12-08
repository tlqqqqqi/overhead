import CoreGraphics
import Foundation
import Testing
@testable import Overhead

@MainActor
final class FakeBrightnessSource: BrightnessSource {
    var isAvailable = true
    var canSet = true
    var value: Double? = 0.5
    private(set) var sets: [Double] = []
    func read() -> Double? { value }
    func set(_ value: Double) -> Bool {
        guard canSet else { return false }
        self.value = value
        sets.append(value)
        return true
    }
}

@MainActor
struct BrightnessSourceTests {
    @Test func aMissingSymbolReportsUnavailable() {
        let source = DisplayServicesBrightness(display: { 1 }, isBuiltIn: { _ in true }, lookup: { _ in nil })
        #expect(!source.isAvailable)
        #expect(!source.canSet)
        #expect(source.read() == nil)
        #expect(!source.set(0.5))
    }

    @Test func aMissingSetterLeavesReadingButCannotSet() {
        let real = DisplayServicesBrightness.dlsymLookup
        let source = DisplayServicesBrightness(
            display: { 1 }, isBuiltIn: { _ in true },
            lookup: { $0 == DisplayServicesBrightness.setSymbolName ? nil : real($0) }
        )
        #expect(source.isAvailable)
        #expect(!source.canSet)
    }

    @Test func anExternalMainDisplayIsNotRead() {
        let source = DisplayServicesBrightness(display: { 7 }, isBuiltIn: { _ in false })
        #expect(source.read() == nil)
        #expect(!source.canSet)
    }

    /// The private symbols on this Mac: both resolve and, on the built-in display, the level
    /// reads 0...1. Nothing is set.
    @Test func theRealSymbolsResolveAndReadALevel() throws {
        let source = DisplayServicesBrightness()
        #expect(source.isAvailable)
        #expect(DisplayServicesBrightness.dlsymLookup(DisplayServicesBrightness.setSymbolName) != nil)
        guard CGDisplayIsBuiltin(CGMainDisplayID()) != 0 else { return }
        let value = try #require(source.read())
        #expect((0...1).contains(value))
    }
}

import CoreGraphics
import Darwin
import Foundation

/// The built-in display's brightness, 0...1.
@MainActor
protocol BrightnessSource: AnyObject {
    /// False when the private reader is missing on this macOS: brightness then shows the macOS
    /// overlay and never the strip.
    var isAvailable: Bool { get }
    /// nil when unavailable, the main display is not the built-in one, or the read fails.
    func read() -> Double?
    /// Whether `set` can work now: both symbols present and the main display built in.
    var canSet: Bool { get }
    /// Sets the built-in display's brightness, 0...1; false when it could not.
    func set(_ value: Double) -> Bool
}

/// Reads and sets brightness through the private DisplayServices framework
/// (`DisplayServicesGetBrightness` / `DisplayServicesSetBrightness`, found with `dlsym`), the
/// built-in display only.
@MainActor
final class DisplayServicesBrightness: BrightnessSource {
    private typealias GetBrightness = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
    private typealias SetBrightness = @convention(c) (CGDirectDisplayID, Float) -> Int32

    nonisolated static let frameworkPath = "/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices"
    nonisolated static let symbolName = "DisplayServicesGetBrightness"
    nonisolated static let setSymbolName = "DisplayServicesSetBrightness"

    private let display: () -> CGDirectDisplayID
    private let isBuiltIn: (CGDirectDisplayID) -> Bool
    private let getBrightness: GetBrightness?
    private let setBrightness: SetBrightness?

    init(
        display: @escaping () -> CGDirectDisplayID = { CGMainDisplayID() },
        isBuiltIn: @escaping (CGDirectDisplayID) -> Bool = { CGDisplayIsBuiltin($0) != 0 },
        lookup: (String) -> UnsafeMutableRawPointer? = DisplayServicesBrightness.dlsymLookup
    ) {
        self.display = display
        self.isBuiltIn = isBuiltIn
        getBrightness = lookup(Self.symbolName).map { unsafeBitCast($0, to: GetBrightness.self) }
        setBrightness = lookup(Self.setSymbolName).map { unsafeBitCast($0, to: SetBrightness.self) }
    }

    var canSet: Bool {
        getBrightness != nil && setBrightness != nil && isBuiltIn(display())
    }

    func set(_ value: Double) -> Bool {
        guard canSet, let setBrightness else { return false }
        return setBrightness(display(), Float(min(max(value, 0), 1))) == 0
    }

    var isAvailable: Bool { getBrightness != nil }

    func read() -> Double? {
        guard let getBrightness else { return nil }
        let id = display()
        guard isBuiltIn(id) else { return nil }
        var value: Float = 0
        guard getBrightness(id, &value) == 0 else { return nil }
        return Double(min(max(value, 0), 1))
    }

    /// Opens the framework once (it stays loaded for the process) and looks the symbol up.
    nonisolated static func dlsymLookup(_ name: String) -> UnsafeMutableRawPointer? {
        guard let handle = dlopen(frameworkPath, RTLD_LAZY) else { return nil }
        return dlsym(handle, name)
    }
}

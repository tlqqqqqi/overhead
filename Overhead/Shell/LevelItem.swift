import Foundation

/// What the volume and brightness strip shows: a level 0...1, and for volume whether it is muted.
struct LevelItem: Equatable {
    enum Kind: Equatable {
        case volume
        case brightness
    }

    var kind: Kind
    /// 0...1; values outside are clamped by `percent`.
    var value: Double
    var muted: Bool = false
    /// The notice it belongs to; nil is the module's catch-all.
    var notice: String? = nil

    /// The number the strip shows: 0...100, 0 when muted.
    var percent: Int {
        muted ? 0 : Int((min(max(value, 0), 1) * 100).rounded())
    }
}

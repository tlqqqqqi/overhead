import CoreGraphics
import Foundation
import SwiftUI

/// A spring as data: response in seconds and damping fraction (1 = no overshoot).
struct SpringSpec: Equatable {
    var response: Double
    var damping: Double

    var animation: Animation { .spring(response: response, dampingFraction: damping) }

    /// The fraction of the travel a step response overshoots: exp(-zeta*pi / sqrt(1 - zeta^2)).
    var overshoot: Double {
        guard damping < 1 else { return 0 }
        return exp(-damping * .pi / (1 - damping * damping).squareRoot())
    }
}

/// The motion presets from DESIGN.md: opening and resizing bounce slightly (at most 3% of the
/// travel), closing and content never do.
/// Data, so Settings (module 9) can switch them.
struct MotionPreset: Equatable {
    var name: String
    var shapeOpen: SpringSpec
    var shapeChange: SpringSpec
    var shapeClose: SpringSpec
    var content: SpringSpec

    static let lively = MotionPreset(
        name: "Lively",
        shapeOpen: SpringSpec(response: 0.45, damping: 0.75),
        shapeChange: SpringSpec(response: 0.45, damping: 0.8),
        shapeClose: SpringSpec(response: 0.35, damping: 1.0),
        content: SpringSpec(response: 0.25, damping: 1.0)
    )
    static let calm = MotionPreset(
        name: "Calm",
        shapeOpen: SpringSpec(response: 0.5, damping: 0.85),
        shapeChange: SpringSpec(response: 0.5, damping: 0.9),
        shapeClose: SpringSpec(response: 0.45, damping: 1.0),
        content: SpringSpec(response: 0.3, damping: 1.0)
    )
    static let snappy = MotionPreset(
        name: "Snappy",
        shapeOpen: SpringSpec(response: 0.32, damping: 0.78),
        shapeChange: SpringSpec(response: 0.32, damping: 0.82),
        shapeClose: SpringSpec(response: 0.28, damping: 1.0),
        content: SpringSpec(response: 0.2, damping: 1.0)
    )

    /// NotchNook's full bounce on opening and resizing, opt-in in Settings.
    /// Closing and content still never bounce.
    static let bouncy = MotionPreset(
        name: "Bouncy",
        shapeOpen: SpringSpec(response: 0.5, damping: 0.6),
        shapeChange: SpringSpec(response: 0.5, damping: 0.65),
        shapeClose: SpringSpec(response: 0.4, damping: 1.0),
        content: SpringSpec(response: 0.28, damping: 1.0)
    )

    static let all = [lively, calm, snappy, bouncy]
    static let `default` = lively

    /// Its stable id in the settings document.
    var id: String { name.lowercased() }

    static func preset(id: String) -> MotionPreset? {
        all.first { $0.id == id }
    }
}

/// The notch shape's size and corners for a state.
struct ShapeMetrics: Equatable {
    /// The body in panel coordinates (origin top-left), not counting the ears.
    var bodyFrame: CGRect
    var bottomRadius: CGFloat
    /// The concave top ears reach this far outside the body on each side.
    var earRadius: CGFloat
}

/// Sizes, positions and hover regions of the shell, from DESIGN.md (Size, Radius). Pure, so the
/// views only render it and the rules are tested.
enum ShellLook {
    /// The fixed panel's height.
    static let panelHeight: CGFloat = 500

    static let openSize = CGSize(width: 600, height: 200)
    /// A section's body may be anything between these (NotchNook's tabs range from about
    /// 420 x 290 to 1020 x 165).
    static let openMinSize = CGSize(width: 360, height: 140)
    static let openMaxSize = CGSize(width: 1040, height: 380)
    static let peekWidth: CGFloat = 360
    static let peekExtraHeight: CGFloat = 44
    static let pillHeight: CGFloat = 36
    static let pillGap: CGFloat = 8
    static let closedRadius: CGFloat = 11
    static let peekRadius: CGFloat = 20
    static let openRadius: CGFloat = 32
    static let earRadius: CGFloat = 14
    static let shoulderWidth: CGFloat = 64
    /// How far the level strip reaches past each side of the notch: just room for the bar
    /// side (4 pt off the camera, a 44 pt bar, 5 pt, "100" at 13 pt about 25.4 pt, 7 pt inset);
    /// the symbol side mirrors it so the strip stays centred on the camera.
    static let levelSideWidth: CGFloat = 86
    /// A small capsule holding one symbol, centred in the menu bar height - the user found a
    /// notch-tall island too massive.
    static let islandSize = CGSize(width: 36, height: 24)
    static let islandGap: CGFloat = 6

    static func clampedOpenSize(_ size: CGSize) -> CGSize {
        CGSize(
            width: min(max(size.width, openMinSize.width), openMaxSize.width),
            height: min(max(size.height, openMinSize.height), openMaxSize.height)
        )
    }

    static func metrics(
        for state: ShellMachine.State,
        notch: CGRect,
        live: LiveLayout = .empty,
        openSize: CGSize = ShellLook.openSize
    ) -> ShapeMetrics {
        switch state {
        case .closed where live.shoulders == .empty:
            ShapeMetrics(bodyFrame: notch, bottomRadius: closedRadius, earRadius: 0)
        case .closed:
            ShapeMetrics(
                bodyFrame: centred(on: notch, size: CGSize(width: notch.width + 2 * shoulderWidth, height: notch.height)),
                bottomRadius: closedRadius,
                earRadius: earRadius
            )
        case .level:
            ShapeMetrics(
                bodyFrame: centred(on: notch, size: CGSize(width: notch.width + 2 * levelSideWidth, height: notch.height)),
                bottomRadius: closedRadius,
                earRadius: earRadius
            )
        case .peek:
            ShapeMetrics(
                bodyFrame: centred(on: notch, size: CGSize(width: peekWidth, height: notch.height + peekExtraHeight)),
                bottomRadius: peekRadius,
                earRadius: earRadius
            )
        case .open:
            ShapeMetrics(bodyFrame: centred(on: notch, size: clampedOpenSize(openSize)), bottomRadius: openRadius, earRadius: earRadius)
        }
    }

    /// The island: a black capsule at notch height right of the closed shape, when a third
    /// feature is live. Only shown while closed.
    static func islandFrame(notch: CGRect, live: LiveLayout) -> CGRect? {
        guard live.island != nil else { return nil }
        let body = metrics(for: .closed, notch: notch, live: live).bodyFrame
        return CGRect(
            x: body.maxX + earRadius + islandGap,
            y: notch.minY + (notch.height - islandSize.height) / 2,
            width: islandSize.width,
            height: islandSize.height
        )
    }

    /// The left and right shoulders of the closed shape (panel coordinates), when live.
    static func shoulderFrames(notch: CGRect, live: LiveLayout) -> (left: CGRect, right: CGRect)? {
        guard live.shoulders != .empty else { return nil }
        let left = CGRect(x: notch.minX - shoulderWidth, y: notch.minY, width: shoulderWidth, height: notch.height)
        let right = CGRect(x: notch.maxX, y: notch.minY, width: shoulderWidth, height: notch.height)
        return (left, right)
    }

    /// The live slot under the point (panel coordinates) while closed, if any.
    static func liveSlot(at point: CGPoint, notch: CGRect, live: LiveLayout) -> LiveSlot? {
        if let island = islandFrame(notch: notch, live: live), island.contains(point) { return .island }
        guard let frames = shoulderFrames(notch: notch, live: live) else { return nil }
        if frames.left.contains(point) { return .left }
        if frames.right.contains(point) { return .right }
        return nil
    }

    static func pillFrame(under body: CGRect, width: CGFloat) -> CGRect {
        CGRect(x: body.midX - width / 2, y: body.maxY + pillGap, width: width, height: pillHeight)
    }

    /// The lowest point anything reaches: the largest body overshooting on the open spring, the
    /// gap and the pill. Must stay inside the panel.
    static func largestExtent(openSpring: SpringSpec, notchHeight: CGFloat) -> CGFloat {
        let travel = openMaxSize.height - notchHeight
        return openMaxSize.height + travel * openSpring.overshoot + pillGap + pillHeight
    }

    /// What the point (panel coordinates) is over. The gap between body and pill is nothing.
    static func regions(
        at point: CGPoint,
        state: ShellMachine.State,
        notch: CGRect,
        live: LiveLayout = .empty,
        pillWidth: CGFloat,
        openSize: CGSize = ShellLook.openSize,
        extra: [CGRect] = []
    ) -> Set<HoverRegion> {
        let metrics = metrics(for: state, notch: notch, live: live, openSize: openSize)
        let body = metrics.bodyFrame
        switch state {
        case .closed:
            if let island = islandFrame(notch: notch, live: live), island.contains(point) { return [.liveItem] }
            guard body.contains(point) else { return [] }
            return notch.contains(point) ? [.trigger] : [.liveItem]
        case .peek, .level:
            return drawnShape(metrics).contains(point) ? [.trigger] : []
        case .open:
            let pill = pillFrame(under: body, width: pillWidth)
            let capsule = Path(roundedRect: pill, cornerRadius: pill.height / 2)
            let inExtra = extra.contains { $0.contains(point) }
            return drawnShape(metrics).contains(point) || capsule.contains(point) || inExtra ? [.keepOpen] : []
        }
    }

    /// The shape as drawn, ears and rounded corners included, so the clear corners of its
    /// bounding box hold nothing open.
    private static func drawnShape(_ metrics: ShapeMetrics) -> Path {
        NotchShape(bottomRadius: metrics.bottomRadius, earRadius: metrics.earRadius)
            .path(in: metrics.bodyFrame.insetBy(dx: -metrics.earRadius, dy: 0))
    }

    private static func centred(on notch: CGRect, size: CGSize) -> CGRect {
        CGRect(x: notch.midX - size.width / 2, y: notch.minY, width: size.width, height: size.height)
    }
}

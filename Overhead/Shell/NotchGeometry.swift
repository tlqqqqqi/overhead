import AppKit
import CoreGraphics

/// The screen values the notch is computed from, copied out of `NSScreen` so the rules can be
/// tested with synthetic screens. All rects are in global AppKit coordinates (origin bottom-left
/// of the main screen, y up), as `NSScreen` reports them.
struct ScreenSnapshot: Equatable {
    var frame: CGRect
    var safeAreaTop: CGFloat
    var auxiliaryTopLeft: CGRect?
    var auxiliaryTopRight: CGRect?
}

extension ScreenSnapshot {
    init(_ screen: NSScreen) {
        self.init(
            frame: screen.frame,
            safeAreaTop: screen.safeAreaInsets.top,
            auxiliaryTopLeft: screen.auxiliaryTopLeftArea,
            auxiliaryTopRight: screen.auxiliaryTopRightArea
        )
    }
}

/// Where the camera notch is, and conversion from global AppKit points to the panel's
/// SwiftUI coordinates (origin top-left, y down).
enum NotchGeometry {
    /// Edges closer than this are treated as equal; NSScreen values are whole or half points.
    private static let tolerance: CGFloat = 0.01

    /// The notch: the gap between the two unobscured top areas, as tall as the top safe inset.
    /// Nil when the screen has no notch or reports values that do not describe one.
    static func notchRect(on screen: ScreenSnapshot) -> CGRect? {
        guard screen.safeAreaTop > 0,
              let left = screen.auxiliaryTopLeft,
              let right = screen.auxiliaryTopRight
        else { return nil }

        let frame = screen.frame
        let top = frame.maxY
        guard close(left.minX, frame.minX),
              close(right.maxX, frame.maxX),
              close(left.maxY, top),
              close(right.maxY, top),
              right.minX - left.maxX > tolerance
        else { return nil }

        return CGRect(
            x: left.maxX,
            y: top - screen.safeAreaTop,
            width: right.minX - left.maxX,
            height: screen.safeAreaTop
        )
    }

    /// The first screen that has a notch, with its notch. Only the built-in display has one.
    static func notchScreen(in screens: [ScreenSnapshot]) -> (screen: ScreenSnapshot, notch: CGRect)? {
        for screen in screens {
            if let notch = notchRect(on: screen) {
                return (screen, notch)
            }
        }
        return nil
    }

    /// The fixed panel: the full screen width, `height` points down from the top edge.
    static func panelFrame(on screen: ScreenSnapshot, height: CGFloat) -> CGRect {
        CGRect(
            x: screen.frame.minX,
            y: screen.frame.maxY - height,
            width: screen.frame.width,
            height: height
        )
    }

    /// A global AppKit point in the panel's local SwiftUI coordinates.
    static func local(_ point: CGPoint, in panel: CGRect) -> CGPoint {
        CGPoint(x: point.x - panel.minX, y: panel.maxY - point.y)
    }

    /// A global AppKit rect in the panel's local SwiftUI coordinates.
    static func local(_ rect: CGRect, in panel: CGRect) -> CGRect {
        let topLeft = local(CGPoint(x: rect.minX, y: rect.maxY), in: panel)
        return CGRect(origin: topLeft, size: rect.size)
    }

    private static func close(_ a: CGFloat, _ b: CGFloat) -> Bool {
        abs(a - b) <= tolerance
    }
}

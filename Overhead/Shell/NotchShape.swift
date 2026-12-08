import SwiftUI

/// The black notch body: concave ears at the top that flow into the screen edge, straight sides,
/// and rounded bottom corners. Drawn in a rect that includes the ears on both sides.
struct NotchShape: Shape {
    var bottomRadius: CGFloat
    var earRadius: CGFloat

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(bottomRadius, earRadius) }
        set {
            bottomRadius = newValue.first
            earRadius = newValue.second
        }
    }

    func path(in rect: CGRect) -> Path {
        let ear = min(earRadius, rect.width / 4, rect.height / 2)
        let bodyLeft = rect.minX + ear
        let bodyRight = rect.maxX - ear
        let radius = min(bottomRadius, (bodyRight - bodyLeft) / 2, rect.height - ear)

        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        // Left ear: from the screen edge, curving down into the body's side.
        path.addQuadCurve(
            to: CGPoint(x: bodyLeft, y: rect.minY + ear),
            control: CGPoint(x: bodyLeft, y: rect.minY)
        )
        path.addLine(to: CGPoint(x: bodyLeft, y: rect.maxY - radius))
        path.addQuadCurve(
            to: CGPoint(x: bodyLeft + radius, y: rect.maxY),
            control: CGPoint(x: bodyLeft, y: rect.maxY)
        )
        path.addLine(to: CGPoint(x: bodyRight - radius, y: rect.maxY))
        path.addQuadCurve(
            to: CGPoint(x: bodyRight, y: rect.maxY - radius),
            control: CGPoint(x: bodyRight, y: rect.maxY)
        )
        path.addLine(to: CGPoint(x: bodyRight, y: rect.minY + ear))
        // Right ear.
        path.addQuadCurve(
            to: CGPoint(x: rect.maxX, y: rect.minY),
            control: CGPoint(x: bodyRight, y: rect.minY)
        )
        path.closeSubpath()
        return path
    }
}

import CoreGraphics
import Foundation
import Testing
@testable import Overhead

/// Synthetic pointer traces for the shake detector: timed samples in global AppKit points.
enum ShakeTrace {
    typealias Sample = (time: TimeInterval, location: CGPoint)

    /// Straight lines between timed waypoints, sampled every `step` seconds.
    static func path(_ waypoints: [(t: Double, x: Double, y: Double)], step: Double = 1.0 / 60) -> [Sample] {
        guard let first = waypoints.first, let last = waypoints.last else { return [] }
        var samples: [Sample] = []
        var t = first.t
        while t <= last.t + 1e-9 {
            let next = waypoints.firstIndex { $0.t >= t - 1e-9 } ?? waypoints.count - 1
            let b = waypoints[next]
            let a = next == 0 ? b : waypoints[next - 1]
            let f = b.t == a.t ? 1 : (t - a.t) / (b.t - a.t)
            samples.append((t, CGPoint(x: a.x + (b.x - a.x) * f, y: a.y + (b.y - a.y) * f)))
            t += step
        }
        return samples
    }

    /// A parametric motion sampled every `step` seconds for `duration`, with an optional
    /// per-sample time jitter (as a fraction of the step) to mimic uneven polling.
    static func motion(
        duration: Double, step: Double = 1.0 / 60, timeJitter: Double = 0,
        _ position: (Double) -> CGPoint
    ) -> [Sample] {
        var samples: [Sample] = []
        var i = 0
        while Double(i) * step <= duration {
            let wobble = timeJitter * step * sin(Double(i) * 2.3)
            let t = Double(i) * step + wobble
            samples.append((t, position(t)))
            i += 1
        }
        return samples
    }

    /// Feeds every sample and returns the indices where the detector fired.
    static func fires(_ samples: [Sample], into detector: inout ShakeDetector) -> [Int] {
        samples.indices.filter { detector.feed(time: samples[$0].time, location: samples[$0].location) }
    }

    static func fires(_ samples: [Sample]) -> [Int] {
        var detector = ShakeDetector()
        return fires(samples, into: &detector)
    }

    /// Sparse samples: x positions at given times, y fixed.
    static func xs(_ points: [(Double, Double)]) -> [Sample] {
        points.map { ($0.0, CGPoint(x: $0.1, y: 400)) }
    }
}

/// The shake rule: 3 reversals of at least 30 pt each, mostly sideways, inside 0.7 s.
struct ShakeDetectorTests {
    private let deliberate = ShakeTrace.path([
        (0, 500, 400), (0.1, 580, 402), (0.2, 500, 398), (0.3, 580, 401),
        (0.4, 500, 400), (0.5, 580, 399), (0.6, 500, 400),
    ])

    @Test func aThreeReversalShakeFiresOnce() {
        let fires = ShakeTrace.fires(deliberate)
        #expect(fires.count == 1)
        // The third reversal is confirmed 30 pt after the third turn, about 0.34 s in.
        let at = deliberate[fires[0]].time
        #expect(at > 0.3 && at < 0.4)
    }

    @Test func twoReversalsAreNotAShake() {
        let samples = ShakeTrace.path([(0, 500, 400), (0.1, 580, 400), (0.2, 500, 400), (0.3, 580, 400)])
        #expect(ShakeTrace.fires(samples).isEmpty)
    }

    @Test func legsOf29PointsDoNotCountAndLegsOf31Do() {
        func shake(_ amplitude: Double) -> [ShakeTrace.Sample] {
            ShakeTrace.xs([(0, 0), (0.1, amplitude), (0.2, 0), (0.3, amplitude), (0.4, 0)])
        }
        #expect(ShakeTrace.fires(shake(29)).isEmpty)
        #expect(ShakeTrace.fires(shake(31)) == [4])
    }

    @Test func theShakeMustFitIn0_7Seconds() {
        func shake(endingAt end: Double) -> [ShakeTrace.Sample] {
            ShakeTrace.xs([(0, 0), (0.1, 60), (0.2, 0), (0.3, 60), (0.4, 60), (0.5, 60), (0.6, 60), (end, 0)])
        }
        #expect(ShakeTrace.fires(shake(endingAt: 0.69)) == [7])
        #expect(ShakeTrace.fires(shake(endingAt: 0.71)).isEmpty)
    }

    @Test func aSampleGapOver0_15SecondsRestartsTheSequence() {
        func shake(gapUntil resume: Double) -> [ShakeTrace.Sample] {
            ShakeTrace.xs([(0, 0), (0.1, 60), (0.2, 0), (0.3, 60), (resume, 60), (resume + 0.04, 0)])
        }
        #expect(ShakeTrace.fires(shake(gapUntil: 0.44)) == [5])
        #expect(ShakeTrace.fires(shake(gapUntil: 0.46)).isEmpty)
    }

    @Test func aMostlyVerticalLegDoesNotCount() {
        // Same x reversals, but each leg also climbs or falls 60 pt.
        let samples = ShakeTrace.xs([(0, 0), (0.1, 60), (0.2, 0), (0.3, 60), (0.4, 0)]).enumerated().map {
            ($0.element.time, CGPoint(x: $0.element.location.x, y: $0.offset.isMultiple(of: 2) ? 400 : 460))
        }
        #expect(ShakeTrace.fires(samples).isEmpty)
    }

    @Test func itFiresAgainOnlyAfterAReset() {
        var detector = ShakeDetector()
        let long = deliberate + deliberate.map { ($0.time + 0.6 + 1.0 / 60, $0.location) }
        #expect(ShakeTrace.fires(long, into: &detector).count == 1)
        #expect(detector.hasFired)

        detector.reset()
        #expect(!detector.hasFired)
        let later = deliberate.map { ($0.time + 5, $0.location) }
        #expect(ShakeTrace.fires(later, into: &detector).count == 1)
    }

    @Test func timeRunningBackwardsRestarts() {
        let samples = ShakeTrace.xs([(1.0, 0), (1.1, 60), (1.2, 0), (0.3, 60), (0.4, 0)])
        #expect(ShakeTrace.fires(samples).isEmpty)
    }

    // MARK: Replayed traces

    @Test func aDeliberateTrackpadShakeFires() {
        // Smooth 3.5 Hz sway of 50 pt, slight drift down, polls landing unevenly.
        let samples = ShakeTrace.motion(duration: 0.8, timeJitter: 0.3) { t in
            CGPoint(x: 700 + 50 * sin(2 * .pi * 3.5 * t), y: 300 - 20 * t)
        }
        #expect(ShakeTrace.fires(samples).count == 1)
    }

    @Test func aDeliberateMouseShakeFires() {
        // Faster 5 Hz wrist shake of 70 pt on an arc, with a few points of sensor noise.
        let samples = ShakeTrace.motion(duration: 0.7) { t in
            let phase = sin(2 * .pi * 5 * t)
            return CGPoint(x: 900 + 70 * phase + 3 * sin(t * 97), y: 500 + 10 * phase * phase + 2 * cos(t * 61))
        }
        #expect(ShakeTrace.fires(samples).count == 1)
    }

    @Test func overshootingATargetOnceDoesNotFire() {
        let samples = ShakeTrace.path([(0, 100, 300), (0.4, 420, 310), (0.5, 380, 308), (0.9, 380, 308)])
        #expect(ShakeTrace.fires(samples).isEmpty)
    }

    @Test func overshootingAndCorrectingTwiceDoesNotFire() {
        let samples = ShakeTrace.path([
            (0, 100, 300), (0.3, 420, 300), (0.45, 370, 300), (0.6, 405, 300), (1.0, 405, 300),
        ])
        #expect(ShakeTrace.fires(samples).isEmpty)
    }

    @Test func diagonalLoopsDoNotFire() {
        // An ellipse tilted 45 degrees, 3 laps a second: x reverses fast, but every leg climbs
        // or falls as far as it goes sideways.
        let samples = ShakeTrace.motion(duration: 1.5) { t in
            let a = 80.0, b = 30.0, th = 2 * .pi * 3 * t
            let u = a * cos(th), v = b * sin(th)
            return CGPoint(x: 600 + (u - v) / 2.squareRoot(), y: 400 + (u + v) / 2.squareRoot())
        }
        #expect(ShakeTrace.fires(samples).isEmpty)
    }

    @Test func circlesDoNotFire() {
        let samples = ShakeTrace.motion(duration: 1.5) { t in
            let th = 2 * .pi * 3 * t
            return CGPoint(x: 600 + 60 * cos(th), y: 400 + 60 * sin(th))
        }
        #expect(ShakeTrace.fires(samples).isEmpty)
    }

    @Test func aSlowSwayDoesNotFire() {
        let samples = ShakeTrace.motion(duration: 4) { t in CGPoint(x: 600 + 100 * sin(2 * .pi * 0.5 * t), y: 400) }
        #expect(ShakeTrace.fires(samples).isEmpty)
    }

    @Test func aVerticalShakeDoesNotFire() {
        let samples = ShakeTrace.motion(duration: 1.0) { t in
            CGPoint(x: 600 + 5 * sin(t * 40), y: 400 + 60 * sin(2 * .pi * 5 * t))
        }
        #expect(ShakeTrace.fires(samples).isEmpty)
    }

    @Test func shortJitterDoesNotFire() {
        let samples = ShakeTrace.motion(duration: 1.5) { t in CGPoint(x: 600 + 10 * sin(2 * .pi * 8 * t), y: 400) }
        #expect(ShakeTrace.fires(samples).isEmpty)
    }

    @Test func aPauseInsideTheShakeBreaksItAndShakingOnFires() {
        let halves = ShakeTrace.path([
            (0, 500, 400), (0.1, 580, 400), (0.2, 500, 400), (0.7, 500, 400), (0.8, 580, 400), (0.9, 500, 400),
        ])
        #expect(ShakeTrace.fires(halves).isEmpty)

        let shakingOn = ShakeTrace.path([
            (0, 500, 400), (0.1, 580, 400), (0.2, 500, 400), (0.7, 500, 400), (0.8, 580, 400), (0.9, 500, 400),
            (1.0, 580, 400), (1.1, 500, 400), (1.2, 580, 400),
        ])
        let fires = ShakeTrace.fires(shakingOn)
        #expect(fires.count == 1)
        #expect(shakingOn[fires[0]].time > 1.1)
    }
}

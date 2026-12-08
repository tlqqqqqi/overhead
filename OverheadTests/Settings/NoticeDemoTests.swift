import CoreGraphics
import Testing
@testable import Overhead

/// The Settings notice demo's loop: the black shape grows before the content shows and
/// the content leaves before the shape shrinks, as in the real shell.
struct NoticeDemoTests {
    private func walk(_ motion: MotionPreset) -> [(from: NoticeDemoView.Phase, step: NoticeDemoView.Step)] {
        let steps = NoticeDemoView.loop(motion: motion)
        var phase = NoticeDemoView.Phase.shown
        var walked: [(NoticeDemoView.Phase, NoticeDemoView.Step)] = []
        // Twice round, so the wrap from the last step to the first is checked too.
        for step in steps + steps {
            walked.append((phase, step))
            phase = step.phase
        }
        return walked
    }

    @Test(arguments: MotionPreset.all)
    func contentNeverShowsWhileTheShapeIsClosed(motion: MotionPreset) {
        for (_, step) in walk(motion) {
            #expect(!(step.phase.contentShown && !step.phase.shapeOpen), "\(step)")
        }
    }

    @Test(arguments: MotionPreset.all)
    func eachStepChangesOneThing(motion: MotionPreset) {
        for (from, step) in walk(motion) {
            let shapeMoves = from.shapeOpen != step.phase.shapeOpen
            let contentMoves = from.contentShown != step.phase.contentShown
            #expect(shapeMoves != contentMoves, "\(from) -> \(step)")
        }
    }

    @Test(arguments: MotionPreset.all)
    func contentWaitsForTheShapeToGrowAndLeavesBeforeItShrinks(motion: MotionPreset) {
        let walked = walk(motion)
        for (index, entry) in walked.enumerated() where index > 0 {
            let previous = walked[index - 1].step
            if entry.step.phase.contentShown && !entry.from.contentShown {
                // The shape opened in the step before, and held long enough to settle.
                #expect(!previous.phase.contentShown && previous.phase.shapeOpen)
                #expect(previous.hold >= motion.shapeChange.response)
            }
            if !entry.step.phase.shapeOpen && entry.from.shapeOpen {
                #expect(!previous.phase.contentShown)
                #expect(previous.hold >= NoticeDemoView.contentOutDuration)
            }
        }
    }

    @Test func theDemoIsAboutOneAndAHalfTimesItsOldSize() {
        // Before: 0.42 of a 396 x 76 canvas.
        let old = CGSize(width: 396 * 0.42, height: 76 * 0.42)
        #expect(abs(NoticeDemoView.size.width / old.width - 1.5) < 0.05)
        #expect(abs(NoticeDemoView.size.height / old.height - 1.5) < 0.05)
    }
}

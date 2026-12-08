import CoreGraphics
import Testing
@testable import Overhead

/// The polling watcher's decision, driven tick by tick with fake button, pointer and drag
/// pasteboard values.
struct DragDetectorTests {
    /// A 13-inch MacBook Air: a 179 x 32 pt notch at the top centre of a 1470 x 956 pt screen.
    private static let notch = CGRect(x: 645.5, y: 924, width: 179, height: 32)
    private static let zone = DragDetector.zone(around: notch)
    private let nearNotch = CGPoint(x: 735, y: 900)
    private let farAway = CGPoint(x: 200, y: 300)

    /// A fake world the detector samples: what the watcher reads from `NSEvent` and the drag
    /// pasteboard, plus counters for the costly reads.
    private final class World {
        var buttonDown = false
        var location = CGPoint(x: 200, y: 300)
        var dragCount = 5
        var carriesFiles = true
        var zone: CGRect? = DragDetectorTests.zone
        private(set) var zoneReads = 0
        private(set) var typeReads = 0
        var detector = DragDetector()

        @discardableResult
        func tick() -> DragSignal? {
            detector.tick(
                DragSample(buttonDown: buttonDown, location: location, dragCount: dragCount),
                zone: { self.zoneReads += 1; return self.zone },
                carriesFiles: { self.typeReads += 1; return self.carriesFiles }
            )
        }

        /// Press, then the drag session begins (Finder writes the drag pasteboard).
        func pressAndStartDragging(at point: CGPoint) {
            buttonDown = true
            location = farAway
            tick()
            dragCount += 1
            location = point
        }

        private var farAway: CGPoint { CGPoint(x: 200, y: 300) }
    }

    @Test func theZoneReachesBelowAndBesideTheNotch() {
        let notch = Self.notch, zone = Self.zone
        #expect(zone.contains(CGPoint(x: notch.midX, y: notch.minY - 100)))
        #expect(zone.contains(CGPoint(x: notch.minX - 100, y: notch.midY)))
        #expect(zone.contains(CGPoint(x: notch.maxX + 100, y: notch.midY)))
        #expect(!zone.contains(CGPoint(x: notch.midX, y: notch.minY - 200)))
        #expect(!zone.contains(CGPoint(x: notch.minX - 300, y: notch.midY)))
    }

    @Test func nothingHappensWhileTheButtonIsUp() {
        let world = World()
        world.location = nearNotch
        world.dragCount += 1
        #expect(world.tick() == nil)
        #expect(world.tick() == nil)
        #expect(world.typeReads == 0)
        #expect(world.zoneReads == 0)
    }

    @Test func aFileDragReachingTheNotchStartsOnce() {
        let world = World()
        world.pressAndStartDragging(at: farAway)
        #expect(world.tick() == nil)
        world.location = nearNotch
        #expect(world.tick() == .started)
        #expect(world.tick() == nil)
        #expect(world.detector.isActive)
    }

    @Test func theZoneIsReadOncePerPress() {
        let world = World()
        world.pressAndStartDragging(at: farAway)
        world.tick()
        world.tick()
        #expect(world.zoneReads == 1)
    }

    @Test func aPressDirectlyAtTheNotchStillNeedsADragSession() {
        let world = World()
        world.buttonDown = true
        world.location = nearNotch
        #expect(world.tick() == nil)
        #expect(world.tick() == nil)
        world.dragCount += 1
        #expect(world.tick() == .started)
    }

    @Test func aTextSelectionDragIsIgnoredWithoutReadingThePasteboardTypes() {
        let world = World()
        world.buttonDown = true
        world.tick()
        world.location = nearNotch
        #expect(world.tick() == nil)
        #expect(world.typeReads == 0)
    }

    @Test func theTypesAreReadOnlyNearTheNotch() {
        let world = World()
        world.pressAndStartDragging(at: farAway)
        world.tick()
        #expect(world.typeReads == 0)
        world.location = nearNotch
        world.tick()
        #expect(world.typeReads == 1)
    }

    @Test func aDragCarryingNeitherFilesNorLinksIsIgnored() {
        let world = World()
        world.carriesFiles = false
        world.pressAndStartDragging(at: nearNotch)
        #expect(world.tick() == nil)
        #expect(!world.detector.isActive)
    }

    @Test func releasingTheButtonEndsTheDrag() {
        let world = World()
        world.pressAndStartDragging(at: nearNotch)
        world.tick()
        world.buttonDown = false
        #expect(world.tick() == .ended)
        #expect(!world.detector.isActive)
        #expect(world.tick() == nil)
    }

    @Test func leavingTheZoneKeepsTheDragUntilTheRelease() {
        let world = World()
        world.pressAndStartDragging(at: nearNotch)
        world.tick()
        world.location = farAway
        #expect(world.tick() == nil)
        #expect(world.detector.isActive)
    }

    @Test func aReleaseOutsideAStartedDragSaysNothing() {
        let world = World()
        world.pressAndStartDragging(at: farAway)
        world.tick()
        world.buttonDown = false
        #expect(world.tick() == nil)
    }

    @Test func aNewPressStartsOverFromTheNewCount() {
        let world = World()
        world.pressAndStartDragging(at: nearNotch)
        world.tick()
        world.buttonDown = false
        world.tick()
        // Pressed again near the notch: the count from the old drag is the new baseline.
        world.buttonDown = true
        #expect(world.tick() == nil)
        #expect(world.tick() == nil)
        world.dragCount += 1
        #expect(world.tick() == .started)
    }

    @Test func withoutANotchNothingStarts() {
        let world = World()
        world.zone = nil
        world.pressAndStartDragging(at: nearNotch)
        #expect(world.tick() == nil)
    }

    @Test func stoppingEndsAnActiveDragOnly() {
        var idle = DragDetector()
        #expect(idle.reset() == nil)
        let world = World()
        world.pressAndStartDragging(at: nearNotch)
        world.tick()
        #expect(world.detector.reset() == .ended)
        #expect(!world.detector.isActive)
    }

    @Test func aDragThatBeginsBetweenTwoTicksStillCounts() {
        let world = World()
        world.tick()
        // Within one 0.12 s tick: pressed, moved, Finder began the drag session.
        world.buttonDown = true
        world.dragCount += 1
        world.location = nearNotch
        #expect(world.tick() == .started)
    }

    @Test func aDragThatBeginsBetweenTwoTicksFarAwayCountsLaterNearTheNotch() {
        let world = World()
        world.tick()
        world.buttonDown = true
        world.dragCount += 1
        #expect(world.tick() == nil)
        world.location = nearNotch
        #expect(world.tick() == .started)
    }
}

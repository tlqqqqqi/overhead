import CoreGraphics
import Testing
@testable import Overhead

/// The Home tile: the caption and the figure on top, no
/// symbol and no hairline, then the graph over the larger part of the tile at its full width.
struct HomeTileLayoutTests {
    @Test func theGraphTakesTheLargerPartOfTheTileAndItsFullWidth() {
        let layout = HomeTileLayout(size: CGSize(width: 76, height: 110))
        #expect(layout.graph.minX == 0)
        #expect(layout.graph.width == 76)
        #expect(layout.graph.maxY == 110)
        #expect(layout.graph.height > 110 / 2)
    }

    @Test func theCaptionAndFigureSitAboveTheGraph() {
        let layout = HomeTileLayout(size: CGSize(width: 76, height: 110))
        #expect(layout.caption.minY == 0)
        #expect(layout.caption.maxY <= layout.figure.minY)
        #expect(layout.figure.maxY <= layout.graph.minY)
    }

    @Test func aShortTileKeepsItsTextReadableAndGivesTheGraphTheRest() {
        let layout = HomeTileLayout(size: CGSize(width: 76, height: 40))
        #expect(layout.figure.height == HomeTileLayout.figureHeight)
        #expect(layout.caption.height == HomeTileLayout.captionHeight)
        #expect(layout.graph.height >= 0)
        #expect(layout.graph.maxY == 40)
    }
}

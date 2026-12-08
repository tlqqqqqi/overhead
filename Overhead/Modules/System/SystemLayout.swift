import SwiftUI

// Space in the System tab as arithmetic, so tests cover it: the body the shell gives the
// section, the overview grid, a tile's text and graph, the detail columns, and where the
// tile-to-detail zoom starts. The views only place what these return.

/// The section's size and the content area the shell leaves inside it.
enum SystemBody {
    /// The module's section size (docs/modules.md, Sizes): camera strip included.
    static let section = CGSize(width: 640, height: 320)

    /// The shell's open layout (NotchRootView): the body is the section plus the 14 pt ears on
    /// each side, content inset by ear + 16 pt per side, the camera strip plus 8 pt on top and
    /// 12 pt at the bottom. Mirrored here (not read from the shell) for the renders and tests.
    static let earRadius: CGFloat = 14
    static let sideInset: CGFloat = earRadius + 16
    static let topGap: CGFloat = 8
    static let bottomInset: CGFloat = 12

    static func content(section: CGSize, cameraStrip: CGFloat = 32) -> CGSize {
        CGSize(
            width: section.width + 2 * earRadius - 2 * sideInset,
            height: section.height - cameraStrip - topGap - bottomInset
        )
    }
}

/// The overview: rows of at most four tiles, the first rows taking any extra tile, each row
/// spanning the full width, the rows sharing the height. Seven tiles are four over three, so
/// no cell is left empty.
enum TileGridLayout {
    static func frames(count: Int, in size: CGSize, spacing: CGFloat, maxColumns: Int = 4) -> [CGRect] {
        guard count > 0, maxColumns > 0 else { return [] }
        let rows = (count + maxColumns - 1) / maxColumns
        let base = count / rows
        let extra = count % rows
        let rowHeight = (size.height - spacing * CGFloat(rows - 1)) / CGFloat(rows)
        var frames: [CGRect] = []
        for row in 0..<rows {
            let columns = base + (row < extra ? 1 : 0)
            let width = (size.width - spacing * CGFloat(columns - 1)) / CGFloat(columns)
            let y = CGFloat(row) * (rowHeight + spacing)
            for column in 0..<columns {
                frames.append(CGRect(x: CGFloat(column) * (width + spacing), y: y, width: width, height: rowHeight))
            }
        }
        return frames
    }
}

/// An overview tile: the caption and value on one line, one secondary line, then the graph
/// from edge to edge down to the tile's bottom (the card's rounded clip shapes it).
struct MetricTileLayout: Equatable {
    static let padding: CGFloat = 10
    static let headerHeight: CGFloat = 28
    static let secondaryHeight: CGFloat = 15
    static let gap: CGFloat = 4

    let header: CGRect
    let secondary: CGRect
    let graph: CGRect

    init(size: CGSize) {
        let inner = max(size.width - 2 * Self.padding, 0)
        header = CGRect(x: Self.padding, y: Self.padding - 2, width: inner, height: Self.headerHeight)
        secondary = CGRect(x: Self.padding, y: header.maxY, width: inner, height: Self.secondaryHeight)
        let top = secondary.maxY + Self.gap
        graph = CGRect(x: 0, y: top, width: max(size.width, 0), height: max(size.height - top, 0))
    }
}

/// A detail page: the header row (back, title, range), then the body, split in two columns.
struct DetailLayout: Equatable {
    static let headerHeight: CGFloat = 28
    static let gap: CGFloat = 8
    static let columnGap: CGFloat = 12

    let header: CGRect
    let body: CGRect

    init(size: CGSize) {
        header = CGRect(x: 0, y: 0, width: size.width, height: Self.headerHeight)
        let top = Self.headerHeight + Self.gap
        body = CGRect(x: 0, y: top, width: size.width, height: max(size.height - top, 0))
    }

    func columns(leadingShare: CGFloat) -> (leading: CGRect, trailing: CGRect) {
        let available = max(body.width - Self.columnGap, 0)
        let leadingWidth = (available * min(max(leadingShare, 0), 1)).rounded()
        let leading = CGRect(x: body.minX, y: body.minY, width: leadingWidth, height: body.height)
        let trailing = CGRect(x: leading.maxX + Self.columnGap, y: body.minY, width: available - leadingWidth, height: body.height)
        return (leading, trailing)
    }
}

/// Where the detail grows from: its tile's centre, as a share of the body.
enum ZoomAnchor {
    static func point(of frame: CGRect?, in size: CGSize) -> UnitPoint {
        guard let frame, size.width > 0, size.height > 0 else { return .center }
        return UnitPoint(x: frame.midX / size.width, y: frame.midY / size.height)
    }
}

/// How history fills a detail page's bar graph: from the left over the whole width. Fewer
/// samples than the window holds get at least `minimumBars` slots (so two bars do not turn
/// into slabs); a full window slides as points arrive. The Home and overview line graphs are
/// anchored to the right instead, one slot per sample (GraphGeometry).
enum HistoryWindow {
    static let minimumBars = 24

    static func slots(available: Int, capacity: Int, minimum: Int) -> Int {
        let capacity = max(capacity, 1)
        return min(capacity, max(available, minimum, 1))
    }

    static func slides(available: Int, capacity: Int) -> Bool {
        available >= capacity
    }
}

/// The average and the peak of the range a detail shows, gaps left out.
struct HistorySummary: Equatable {
    let average: Double
    let peak: Double

    init?(_ values: [Double?]) {
        let recorded = values.compactMap { $0 }
        guard let peak = recorded.max() else { return nil }
        self.peak = peak
        average = recorded.reduce(0, +) / Double(recorded.count)
    }
}

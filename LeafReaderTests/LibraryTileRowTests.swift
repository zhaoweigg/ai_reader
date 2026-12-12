import XCTest
@testable import LeafReader

/// The Library shortcut row always shows that it scrolls: when the tiles overflow, a tile is cut
/// by the screen edge by at least `peek`, never a gap or a sliver at the edge.
final class LibraryTileRowTests: XCTestCase {
    private func stretch(_ widths: [CGFloat], visible: CGFloat = 402) -> (index: Int, extra: CGFloat)? {
        LibraryTileRow.stretch(widths, visible: visible, leading: 24, spacing: 12, peek: 32)
    }

    func testTilesThatFitAreLeftAlone() {
        XCTAssertNil(stretch([196, 157.67]))                  // Reading places and Series at default text
        XCTAssertNil(stretch([]))
        XCTAssertNil(stretch([196, 157.67], visible: 0))      // before the row is measured
    }

    func testAGapAtTheEdgeGrowsTheLastWholeTilePastTheEdge() {
        // Measured on the 402 pt iPhone: Series ends at 389.67, the next tile starts at 401.67.
        let grow = stretch([196, 157.67, 176, 178])
        XCTAssertEqual(grow?.index, 1)
        XCTAssertEqual(grow?.extra ?? 0, 44.33, accuracy: 0.01)   // Series now ends 32 pt past the edge
    }

    func testASliverOfTheNextTileAlsoGrowsTheLastWholeTile() {
        // The third tile would start at 392: a 10 pt sliver.
        let grow = stretch([196, 148, 176])
        XCTAssertEqual(grow?.index, 1)
        XCTAssertEqual(grow?.extra ?? 0, 402 + 32 - 380, accuracy: 0.01)
    }

    func testAClearPeekOrAClearlyCutTileNeedsNothing() {
        XCTAssertNil(stretch([196, 100, 176]))                // the third starts at 344: 58 pt peek
        XCTAssertNil(stretch([520, 330]))                     // largest text: the first is cut by 142 pt
    }

    func testALastTileBarelyCutRunsFurtherPastTheEdge() {
        let grow = stretch([196, 170])                        // ends exactly at the edge: 24 + 196 + 12 + 170
        XCTAssertNil(grow)
        let cut = stretch([196, 180])                         // ends at 412, 10 pt past the edge
        XCTAssertEqual(cut?.index, 1)
        XCTAssertEqual(cut?.extra ?? 0, 22, accuracy: 0.01)
    }
}

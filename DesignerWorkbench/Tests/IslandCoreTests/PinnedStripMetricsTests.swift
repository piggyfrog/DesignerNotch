import XCTest

@testable import IslandCore

final class PinnedStripMetricsTests: XCTestCase {
  func testFourInitialPositionsGrowThroughTwelveThenBecomeScrollable() {
    for count in [0, 1, 2, 3, 4] {
      XCTAssertEqual(PinnedStripMetrics.slots(for: count), 4)
      XCTAssertEqual(PinnedStripMetrics.preferredWidth(imageCount: count), 252)
    }
    XCTAssertEqual(PinnedStripMetrics.preferredWidth(imageCount: 5), 312)
    XCTAssertEqual(PinnedStripMetrics.preferredWidth(imageCount: 12), 732)
    for count in [13, 24, Int.max] {
      XCTAssertEqual(PinnedStripMetrics.preferredWidth(imageCount: count), 732)
    }
    XCTAssertEqual(
      PinnedStripMetrics.slots(for: 13), 13, "The thirteenth record must remain available to scroll"
    )
    XCTAssertGreaterThan(PinnedStripMetrics.rowWidth(slots: 13), 732 - 2 * PinnedStripMetrics.inset)
  }

  func testIntrinsicStripHasEqualInsetsOnAllFourSides() {
    for count in [0, 4, 5, 12] {
      let width = PinnedStripMetrics.preferredWidth(imageCount: count)
      let row = PinnedStripMetrics.rowWidth(slots: PinnedStripMetrics.slots(for: count))
      let leading = PinnedStripMetrics.sideInset(imageCount: count, viewportWidth: width)
      let trailing = width - leading - row
      let vertical = (PinnedStripMetrics.height - PinnedStripMetrics.thumbnail) / 2
      XCTAssertEqual(leading, 12)
      XCTAssertEqual(trailing, leading)
      XCTAssertEqual(vertical, leading)
    }
  }

  func testRowsCenterInWiderWorkbenchButKeepSafeInsetsWhileScrolling() {
    let viewport: CGFloat = 548
    for count in [0, 4, 5] {
      let leading = PinnedStripMetrics.sideInset(imageCount: count, viewportWidth: viewport)
      let row = PinnedStripMetrics.rowWidth(slots: PinnedStripMetrics.slots(for: count))
      XCTAssertEqual(leading + row / 2, viewport / 2)
      XCTAssertEqual(viewport - leading - row, leading)
    }
    for count in [4, 12, 13] {
      XCTAssertEqual(PinnedStripMetrics.sideInset(imageCount: count, viewportWidth: 120), 12)
    }
    XCTAssertEqual(PinnedStripMetrics.sideInset(imageCount: 13, viewportWidth: 732), 12)
  }
}

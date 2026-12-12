import XCTest

@testable import WorkbenchKit

final class ShelfGalleryLayoutTests: XCTestCase {
  func testAdaptiveColumnsPreserveSpacingAndUseTheAvailableWidth() {
    let ratios: [CGFloat?] = [1, 1, 1, 1, 1]
    for (width, count) in [(130.0, 1), (313.0, 1), (314.0, 2), (476.0, 3), (900.0, 4)] {
      let plan = ShelfGalleryLayout.plan(width: width, aspectRatios: ratios)
      XCTAssertEqual(plan.columns.count, count)
      XCTAssertEqual(
        plan.columnWidth * CGFloat(count) + CGFloat(count - 1) * 10,
        width, accuracy: 0.0001)
      XCTAssertTrue(plan.placements.allSatisfy { $0.frame.minX >= 0 && $0.frame.maxX <= width })
    }
    let empty = ShelfGalleryLayout.plan(width: 476, aspectRatios: [])
    XCTAssertEqual(empty.columns.count, 3, "Filtering does not resize the column grid")
    XCTAssertTrue(empty.placements.isEmpty)
    XCTAssertEqual(empty.height, 0)
  }

  func testMasonryPlacesEachNextItemAtTheShortestColumnWithStableLeftTies() {
    let plan = ShelfGalleryLayout.plan(width: 314, aspectRatios: [1, 2, 0.5, nil, 1.5])
    XCTAssertEqual(plan.placements.map(\.index), [0, 1, 2, 3, 4])
    XCTAssertEqual(plan.placements.map(\.column), [0, 1, 1, 0, 0])
    XCTAssertEqual(plan.columns.map { $0.map(\.index) }, [[0, 3, 4], [1, 2]])
    XCTAssertEqual(plan.placements.map(\.frame.minY), [0, 0, 86, 162, 262])
    for entry in plan.placements {
      XCTAssertEqual(entry.frame.height, entry.mediaHeight + (entry.index == 3 ? 38 : 0), accuracy: 0.0001)
    }
    XCTAssertEqual(plan.height, 390)
  }

  func testOrdinaryImageRatiosAreExactAndExtremeMediaFramesStayUsable() {
    let plan = ShelfGalleryLayout.plan(
      width: 200,
      aspectRatios: [16.0 / 9, 0.5, 0.01, 100, CGFloat.nan, nil])
    let previews = plan.placements.map(\.mediaHeight)
    XCTAssertEqual(previews[0], 112.5, accuracy: 0.0001)
    XCTAssertEqual(previews[1], 400, accuracy: 0.0001)
    XCTAssertEqual(previews[2], 200 / 0.45, accuracy: 0.0001)
    XCTAssertEqual(previews[3], 200 / 2.75, accuracy: 0.0001)
    XCTAssertEqual(previews[4], 200)
    XCTAssertEqual(previews[5], 52)
  }
}

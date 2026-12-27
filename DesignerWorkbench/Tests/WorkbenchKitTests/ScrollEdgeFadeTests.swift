import SwiftUI
import XCTest

@testable import WorkbenchKit

final class ScrollEdgeFadeTests: XCTestCase {
  func testMaskOnlySoftensEdgesWithHiddenContent() {
    func mask(_ offset: CGFloat, overflow: CGFloat = 80) -> ScrollEdgeFade {
      ScrollEdgeFade(overflow: overflow, distance: offset)
    }
    XCTAssertEqual(mask(0).start, 0)
    XCTAssertEqual(mask(0).end, 1)
    XCTAssertEqual(mask(2.5).start, 0.5)
    XCTAssertEqual(mask(40).start, mask(40).end)
    XCTAssertEqual(mask(80).end, 0)
    XCTAssertEqual(mask(80).start, 1)
    XCTAssertEqual(mask(0, overflow: 0).end, 0)
    XCTAssertEqual(mask(35, overflow: 0).start, 0)
    XCTAssertLessThan(mask(0, overflow: 1).end, 0.25)
    for width: CGFloat in [0, 4, 24, 90, 252, 712] {
      let span = ScrollEdgeFade.span(width: width, reach: 14)
      XCTAssertLessThanOrEqual(span, 0.12)
      XCTAssertLessThanOrEqual(span * width, 14.001)
      XCTAssertLessThanOrEqual(ScrollEdgeFade.span(width: width, reach: 8), span)
    }
  }

  func testStripUsesVisibleContentBoundsAndIgnoresBounceAtBothEnds() {
    func edges(_ x: CGFloat, width: CGFloat = 432) -> ScrollEdgeFade {
      ScrollEdgeFade(length: width, viewport: 252, offset: -x)
    }
    XCTAssertEqual(edges(0).start, 0)
    XCTAssertEqual(edges(0).end, 1)
    XCTAssertEqual(edges(16), edges(0))
    XCTAssertEqual(edges(-30).start, 1)
    XCTAssertEqual(edges(-30), edges(-69))
    XCTAssertEqual(edges(-180).start, 1)
    XCTAssertEqual(edges(-180).end, 0)
    XCTAssertEqual(edges(-192), edges(-180))
    for width: CGFloat in [0, 200, 252, 252.5] {
      XCTAssertEqual(edges(-4, width: width), ScrollEdgeFade(overflow: 0, distance: 0))
    }
  }

  func testPinIndicatorShowsHiddenContentEvenWhenBothEdgesAlignWithGaps() throws {
    // Ten thumbnails, with exactly six visible. At each stop the fades
    // cover empty gutters, so the thumb must distinguish all three.
    func thumb(_ offset: CGFloat) throws -> PinStripThumb {
      try XCTUnwrap(PinStripThumb(length: 612, viewport: 372, offset: offset))
    }
    let start = try thumb(0), middle = try thumb(120), end = try thumb(240)
    XCTAssertEqual(start.x, 0)
    XCTAssertEqual(middle.x, (middle.track - middle.width) / 2, accuracy: 0.5)
    XCTAssertEqual(end.x + end.width, end.track)
    XCTAssertEqual(try thumb(-80), start)
    XCTAssertEqual(try thumb(320), end)
    XCTAssertEqual(try thumb(0.1), start)
    XCTAssertGreaterThan(middle.x, start.x)
    XCTAssertLessThan(middle.x, end.x)
  }

  func testPinIndicatorClearsWhenEverythingFitsAndStaysLegibleAtExtremeLengths() throws {
    for length: CGFloat in [0, 252, 732, 732.5, .infinity] {
      XCTAssertNil(PinStripThumb(length: length, viewport: 732, offset: 120))
    }
    XCTAssertNil(PinStripThumb(length: 792, viewport: 0, offset: 0))
    let oneExtra = try XCTUnwrap(PinStripThumb(length: 792, viewport: 732, offset: 60))
    let many = try XCTUnwrap(PinStripThumb(length: 60_012, viewport: 732, offset: 59_280))
    XCTAssertGreaterThanOrEqual(oneExtra.track - oneExtra.width, 10)
    XCTAssertLessThan(many.width, oneExtra.width)
    XCTAssertGreaterThanOrEqual(many.width, 10)
    XCTAssertEqual(many.x + many.width, many.track)
  }

  func testGalleryOnlyFadesClippedEdgesAndClearsAfterResizeOrFiltering() {
    let start = ScrollEdgeFade(length: 2194, viewport: 420, offset: 0)
    let middle = ScrollEdgeFade(length: 2194, viewport: 420, offset: 88)
    let bottom = ScrollEdgeFade(length: 2194, viewport: 420, offset: 1774)
    XCTAssertEqual(start.start, 0)
    XCTAssertEqual(start.end, 1)
    XCTAssertEqual(middle.start, 1)
    XCTAssertEqual(middle.end, 1)
    XCTAssertEqual(bottom.start, 1)
    XCTAssertEqual(bottom.end, 0)
    XCTAssertEqual(ScrollEdgeFade(length: 2194, viewport: 420, offset: 1790), bottom)
    for size: CGFloat in [0, 105, 420.5] {
      XCTAssertEqual(ScrollEdgeFade(length: size, viewport: 420, offset: 88),
        ScrollEdgeFade(overflow: 0, distance: 0))
    }
  }
}

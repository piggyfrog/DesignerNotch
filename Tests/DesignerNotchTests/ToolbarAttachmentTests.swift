import SwiftUI
import XCTest

@testable import DesignerNotch

final class ToolbarAttachmentTests: XCTestCase {
  func testScreenAndPanelAttachmentsFlareOutInsteadOfClippingConvexCorners() {
    let rect = CGRect(x: 0, y: 0, width: 200, height: 32)
    let joined = ToolbarAttachmentShape(inset: 6, bottomFlare: 6).path(in: rect)
    XCTAssertTrue(joined.contains(CGPoint(x: 3, y: 0.25)))
    XCTAssertFalse(joined.contains(CGPoint(x: 3, y: 16)))
    XCTAssertTrue(joined.contains(CGPoint(x: 7, y: 16)))
    XCTAssertTrue(joined.contains(CGPoint(x: 3, y: 31.75)))
    XCTAssertTrue(joined.contains(CGPoint(x: 197, y: 0.25)))
    XCTAssertTrue(joined.contains(CGPoint(x: 197, y: 31.75)))
    let straight = ToolbarAttachmentShape(inset: 6, bottomFlare: 0).path(in: rect)
    XCTAssertFalse(straight.contains(CGPoint(x: 3, y: 31.75)))
    XCTAssertTrue(straight.contains(CGPoint(x: 7, y: 31.75)))
  }
  func testDecorativeCanvasPreservesControlPositionsAndMinimumWidthPolicy() {
    for safe: CGFloat in [0, 32, 38] {
      var layout = NotchLayout(
        screen: CGRect(x: -1512, y: 100, width: 1512, height: 982),
        visible: CGRect(x: -1512, y: 190, width: 1512, height: 859),
        safeTop: safe, hardwareWidth: safe > 0 ? 185 : 0)
      layout.showsRecentColor = true
      let logical = layout.toolbarContainerFrame
      let canvas = layout.toolbarWindowFrame
      XCTAssertEqual(canvas.minX + layout.toolbarFlareInset, logical.minX)
      XCTAssertEqual(canvas.maxX - layout.toolbarFlareInset, logical.maxX)
      XCTAssertEqual(canvas.height, logical.height)
      XCTAssertGreaterThanOrEqual(canvas.minX, layout.screen.minX)
      XCTAssertLessThanOrEqual(canvas.maxX, layout.screen.maxX)
      let minimum = layout.frame(presentation: .pinnedStrip, pinnedCount: 1)
      XCTAssertGreaterThanOrEqual(minimum.width, logical.width)
      if safe == 32 {
        XCTAssertEqual(layout.toolbarBottomFlare(presentation: .pinnedStrip, pinnedCount: 1), 0)
      } else if safe == 38 {
        XCTAssertEqual(layout.toolbarBottomFlare(presentation: .pinnedStrip, pinnedCount: 1), 0)
      }
      XCTAssertEqual(layout.toolbarBottomFlare(presentation: .expanded), 6)
      XCTAssertFalse(layout.toolbarContainsControl(at: CGPoint(x: canvas.minX + 1, y: canvas.midY)))
    }
  }
  func testStandaloneHoverToolbarRoundsLowerCornersInward() {
    let rect = CGRect(x: 0, y: 0, width: 200, height: 32)
    let hover = ToolbarAttachmentShape(inset: 6, bottomFlare: 0, bottomCornerRadius: 6).path(
      in: rect)
    XCTAssertTrue(
      hover.contains(CGPoint(x: 3, y: 0.25)), "Screen attachment retains its upper flare")
    XCTAssertTrue(hover.contains(CGPoint(x: 7, y: 16)))
    XCTAssertFalse(
      hover.contains(CGPoint(x: 7, y: 31.75)), "Left lower corner rounds into the toolbar")
    XCTAssertFalse(
      hover.contains(CGPoint(x: 193, y: 31.75)), "Right lower corner rounds symmetrically")
    XCTAssertTrue(hover.contains(CGPoint(x: 13, y: 31.75)))
    XCTAssertTrue(hover.contains(CGPoint(x: 187, y: 31.75)))
    let connected = ToolbarAttachmentShape(inset: 6, bottomFlare: 6).path(in: rect)
    XCTAssertTrue(
      connected.contains(CGPoint(x: 3, y: 31.75)), "Joined panel retains outward concave attachment"
    )
    XCTAssertTrue(connected.contains(CGPoint(x: 197, y: 31.75)))
    XCTAssertEqual(hover.boundingRect, rect)
  }
  func testCurvesStayWithinSmallAndOffsetCanvasBounds() {
    for rect in [
      CGRect(x: -100, y: 42, width: 200, height: 32),
      CGRect(x: 0, y: 0, width: 8, height: 4),
    ] {
      let path = ToolbarAttachmentShape(inset: 6, bottomFlare: 12).path(in: rect)
      XCTAssertEqual(path.boundingRect, rect)
      XCTAssertFalse(path.isEmpty)
    }
  }
}

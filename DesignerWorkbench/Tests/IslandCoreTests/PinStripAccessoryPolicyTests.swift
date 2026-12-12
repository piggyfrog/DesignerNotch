import CoreGraphics
import XCTest

@testable import IslandCore

final class PinStripAccessoryPolicyTests: XCTestCase {
  func testSingleWellPriorityAndDragCancellationRestoresPendingClipboardAction() {
    for pending in [false, true] {
      for offered in [false, true] {
        XCTAssertEqual(
          PinStripAccessoryPolicy.mode(
            dragIntent: .reference,
            hasPendingClipboard: pending, pasteOffered: offered, stripVisible: true), .dragTrash)
        XCTAssertEqual(
          PinStripAccessoryPolicy.mode(
            dragIntent: .exportCopy,
            hasPendingClipboard: pending, pasteOffered: offered, stripVisible: true), .hidden)
        XCTAssertEqual(
          PinStripAccessoryPolicy.mode(
            dragIntent: nil,
            hasPendingClipboard: pending, pasteOffered: offered, stripVisible: true),
          pending ? .clipboardCancel : offered ? .paste : .hidden)
        XCTAssertEqual(
          PinStripAccessoryPolicy.mode(
            dragIntent: .reference,
            hasPendingClipboard: pending, pasteOffered: offered, stripVisible: false), .hidden)
      }
    }
  }

  func testQuickRemoveRejectsAnExpiredReplacedOrCommittingIntent() {
    let start = Date(timeIntervalSince1970: 1_000)
    let displayed = ClipboardPinIntent(
      id: UUID(), clipboardID: UUID(), deadline: start.addingTimeInterval(6), phase: .pending)
    var committing = displayed
    committing.phase = .committing
    let replacement = ClipboardPinIntent(
      id: UUID(), clipboardID: UUID(), deadline: start.addingTimeInterval(8), phase: .pending)

    XCTAssertTrue(PinStripAccessoryPolicy.canCancelPending(
      displayed.id, latestIntent: displayed, at: start.addingTimeInterval(5.9)))
    XCTAssertFalse(PinStripAccessoryPolicy.canCancelPending(
      displayed.id, latestIntent: displayed, at: displayed.deadline))
    XCTAssertFalse(PinStripAccessoryPolicy.canCancelPending(
      displayed.id, latestIntent: replacement, at: start.addingTimeInterval(2)))
    XCTAssertFalse(PinStripAccessoryPolicy.canCancelPending(
      displayed.id, latestIntent: committing, at: start.addingTimeInterval(2)))
  }

  func testOutsideRightWellDoesNotChangeOrOverlapStripAtTwoScreenResolutions() throws {
    for (width, height): (CGFloat, CGFloat) in [(1512, 982), (1728, 1117)] {
      for origin: CGFloat in [0, -1728] {
        let screen = CGRect(x: origin, y: 0, width: width, height: height)
        for count in [4, 12, 13] {
          let stripWidth = PinnedStripMetrics.preferredWidth(imageCount: count)
          let strip = CGRect(
            x: screen.midX - stripWidth / 2, y: height - 32 - 72,
            width: stripWidth, height: 72)
          let before = strip
          let well = try XCTUnwrap(PinStripAccessoryPolicy.frame(strip: strip, screen: screen))
          XCTAssertEqual(strip, before)
          XCTAssertEqual(well.minX - strip.maxX, 10)
          XCTAssertEqual(well.midY, strip.midY)
          XCTAssertFalse(well.intersects(strip))
          XCTAssertTrue(screen.contains(well))
          XCTAssertEqual(well.size, CGSize(width: 56, height: 56))
        }
      }
    }
    let small = CGRect(x: 0, y: 0, width: 320, height: 568)
    let wideStrip = CGRect(x: 12, y: 400, width: 296, height: 72)
    XCTAssertNil(
      PinStripAccessoryPolicy.frame(strip: wideStrip, screen: small),
      "Do not overlap thumbnails when there is no exterior room")
  }

  func testWellAvoidsExistingRightActionCapsuleWithoutMovingIt() throws {
    for (width, height): (CGFloat, CGFloat) in [(1512, 982), (1728, 1117)] {
      for count in [4, 12] {
        let screen = CGRect(x: 0, y: 0, width: width, height: height)
        let stripWidth = PinnedStripMetrics.preferredWidth(imageCount: count)
        let strip = CGRect(
          x: screen.midX - stripWidth / 2, y: height - 104,
          width: stripWidth, height: 72)
        let capsule = CGRect(x: strip.maxX + 8, y: strip.midY - 18, width: 68, height: 36)
        let well = try XCTUnwrap(
          PinStripAccessoryPolicy.frame(
            strip: strip, screen: screen,
            avoiding: [capsule]))
        XCTAssertEqual(well.minX - capsule.maxX, 10)
        XCTAssertFalse(well.intersects(capsule))
        XCTAssertFalse(well.intersects(strip))
        XCTAssertTrue(screen.contains(well))
        XCTAssertEqual(capsule.minX - strip.maxX, 8)
      }
    }
  }

  func testVisibleCircleAndNativeHitRegionUseTheSameBoundary() {
    let bounds = CGRect(x: 0, y: 0, width: 56, height: 56)
    XCTAssertTrue(PinStripAccessoryPolicy.contains(CGPoint(x: 28, y: 28), in: bounds))
    XCTAssertTrue(PinStripAccessoryPolicy.contains(CGPoint(x: 1, y: 28), in: bounds))
    XCTAssertFalse(PinStripAccessoryPolicy.contains(CGPoint(x: 0, y: 28), in: bounds))
    XCTAssertFalse(PinStripAccessoryPolicy.contains(CGPoint(x: 1, y: 1), in: bounds))
    XCTAssertFalse(PinStripAccessoryPolicy.contains(CGPoint(x: 55, y: 55), in: bounds))
    XCTAssertFalse(
      PinStripAccessoryPolicy.contains(CGPoint(x: CGFloat.infinity, y: 28), in: bounds))
  }
}

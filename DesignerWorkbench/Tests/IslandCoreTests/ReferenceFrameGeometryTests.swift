import CoreGraphics
import XCTest

@testable import IslandCore

final class ReferenceFrameGeometryTests: XCTestCase {
  private let areas = [CGRect(x: 0, y: 30, width: 900, height: 530)]
  private let image = CGSize(width: 600, height: 400)
  private let start = CGRect(x: 100, y: 120, width: 308, height: 208)
  func testExplicitPlacementFollowsThePointerAcrossASeamWithOffsetDisplays() {
    let main = CGRect(x: 0, y: 0, width: 1920, height: 1080)
    let left = CGRect(x: -500, y: 300, width: 500, height: 320)
    for screens in [[main, left], [left, main]] {
      let atEdge = ReferenceFrameGeometry.placed(start, at: CGPoint(x: -1, y: 301), imageSize: image, in: screens)
      XCTAssertTrue(left.insetBy(dx: 12, dy: 12).contains(atEdge))
      XCTAssertEqual(atEdge.size, start.size)
      let centered = ReferenceFrameGeometry.placed(atEdge, at: CGPoint(x: 800, y: 450), imageSize: image, in: screens)
      XCTAssertEqual(centered.midX, 800)
      XCTAssertEqual(centered.midY, 450)
      XCTAssertEqual(centered.size, start.size)
      let large = CGRect(x: 80, y: 80, width: 908, height: 608)
      let fitted = ReferenceFrameGeometry.placed(large, at: CGPoint(x: -2, y: 315), imageSize: image, in: screens)
      XCTAssertTrue(left.insetBy(dx: 12, dy: 12).contains(fitted))
      XCTAssertEqual((fitted.width - 8) / (fitted.height - 8), 1.5, accuracy: 0.000001)
    }
  }

  func testImageAndBorderChooseDifferentGestures() {
    let bounds = CGRect(x: 0, y: 0, width: 308, height: 208)
    XCTAssertEqual(ReferenceFrameGeometry.hit(CGPoint(x: 100, y: 100), in: bounds), .move)
    XCTAssertEqual(ReferenceFrameGeometry.hit(CGPoint(x: 3, y: 100), in: bounds), .resize(.left))
    XCTAssertEqual(ReferenceFrameGeometry.hit(CGPoint(x: 100, y: 205), in: bounds), .resize(.top))
    XCTAssertEqual(
      ReferenceFrameGeometry.hit(CGPoint(x: 3, y: 3), in: bounds), .resize([.left, .bottom]))
    XCTAssertNil(ReferenceFrameGeometry.hit(CGPoint(x: -1, y: 100), in: bounds))
  }
  func testCloseUsesVisibleCircleAndStaysAwayFromResizeBorder() {
    let bounds = CGRect(x: 0, y: 0, width: 308, height: 208)
    let badge = ReferenceFrameGeometry.badgeRect(in: bounds)
    let center = CGPoint(x: badge.midX, y: badge.midY)
    XCTAssertTrue(ReferenceFrameGeometry.closeContains(center, in: bounds, visible: true))
    XCTAssertFalse(ReferenceFrameGeometry.closeContains(center, in: bounds, visible: false))
    XCTAssertFalse(ReferenceFrameGeometry.closeContains(badge.origin, in: bounds, visible: true))
    XCTAssertLessThan(badge.maxX, bounds.maxX - ReferenceFrameGeometry.edgeHitWidth)
    XCTAssertLessThan(badge.maxY, bounds.maxY - ReferenceFrameGeometry.edgeHitWidth)
  }
  func testCornerResizeKeepsImageProportionsAndOppositeAnchor() {
    let larger = ReferenceFrameGeometry.resized(
      start, edges: [.right, .top], delta: CGPoint(x: 120, y: 50), imageSize: image, to: areas)
    XCTAssertEqual(larger.minX, start.minX, accuracy: 0.000001)
    XCTAssertEqual(larger.minY, start.minY, accuracy: 0.000001)
    XCTAssertEqual((larger.width - 8) / (larger.height - 8), 1.5, accuracy: 0.000001)
    let opposite = ReferenceFrameGeometry.resized(
      start, edges: [.left, .bottom], delta: CGPoint(x: -80, y: -10), imageSize: image, to: areas)
    XCTAssertEqual(opposite.maxX, start.maxX, accuracy: 0.000001)
    XCTAssertEqual(opposite.maxY, start.maxY, accuracy: 0.000001)
    XCTAssertEqual((opposite.width - 8) / (opposite.height - 8), 1.5, accuracy: 0.000001)
  }
  func testScreenLimitsPreserveAspectAndRecoverNegativeMonitorOrigin() {
    let larger = ReferenceFrameGeometry.resized(
      start, edges: [.right, .top], delta: CGPoint(x: 10000, y: 10000), imageSize: image, to: areas)
    XCTAssertTrue(areas[0].insetBy(dx: 12, dy: 12).contains(larger))
    XCTAssertEqual((larger.width - 8) / (larger.height - 8), 1.5, accuracy: 0.000001)
    let offscreen = CGRect(x: -1800, y: 700, width: 608, height: 408)
    let recovered = ReferenceFrameGeometry.fitted(offscreen, imageSize: image, to: areas)
    XCTAssertTrue(areas[0].insetBy(dx: 12, dy: 12).contains(recovered))
    XCTAssertEqual((recovered.width - 8) / (recovered.height - 8), 1.5, accuracy: 0.000001)
    let left = CGRect(x: -1920, y: 24, width: 1920, height: 1024)
    XCTAssertTrue(
      left.insetBy(dx: 12, dy: 12).contains(
        ReferenceFrameGeometry.fitted(offscreen, imageSize: image, to: [left])))
  }
  func testPinAppearsOnlyAfterMovementAndAlwaysClearsOnFinishOrCancel() {
    var move = ReferenceFrameGesture(frame: start, pointer: .zero, mode: .move, imageSize: image)
    XCTAssertFalse(move.showsPin)
    XCTAssertNil(move.update(pointer: CGPoint(x: 2, y: 1), areas: areas))
    XCTAssertFalse(move.showsPin)
    XCTAssertNotNil(move.update(pointer: CGPoint(x: 20, y: 12), areas: areas))
    XCTAssertTrue(move.showsPin)
    _ = move.finish(cancelled: false, areas: areas)
    XCTAssertFalse(move.showsPin)
    XCTAssertFalse(move.active)
    XCTAssertNil(move.update(pointer: CGPoint(x: 40, y: 10), areas: areas))
    var cancelled = ReferenceFrameGesture(
      frame: start, pointer: .zero, mode: .move, imageSize: image)
    _ = cancelled.update(pointer: CGPoint(x: 50, y: 10), areas: areas)
    XCTAssertTrue(cancelled.showsPin)
    XCTAssertEqual(cancelled.finish(cancelled: true, areas: areas), start)
    XCTAssertFalse(cancelled.showsPin)
    var resize = ReferenceFrameGesture(
      frame: start, pointer: .zero, mode: .resize(.right), imageSize: image)
    _ = resize.update(pointer: CGPoint(x: 50, y: 10), areas: areas)
    XCTAssertTrue(resize.moved)
    XCTAssertFalse(resize.showsPin)
    _ = resize.finish(cancelled: false, areas: areas)
    XCTAssertFalse(resize.showsPin)
  }
  func testSmallRoundedContoursKeepBorderInsetAndIgnoreInvisibleCorners() {
    let bounds = CGRect(x: 0, y: 0, width: 64, height: 64)
    let outer = ReferenceFrameGeometry.outerPath(in: bounds)
    let inner = ReferenceFrameGeometry.innerPath(in: bounds)
    XCTAssertEqual(outer.boundingBoxOfPath, bounds)
    XCTAssertEqual(inner.boundingBoxOfPath, bounds.insetBy(dx: 4, dy: 4))
    XCTAssertFalse(outer.contains(CGPoint(x: 0.5, y: 0.5)))
    XCTAssertNil(ReferenceFrameGeometry.hit(CGPoint(x: 0.5, y: 0.5), in: bounds))
    XCTAssertEqual(
      ReferenceFrameGeometry.hit(CGPoint(x: 3, y: 3), in: bounds), .resize([.left, .bottom]))
    let badge = ReferenceFrameGeometry.badgeRect(in: bounds)
    XCTAssertTrue(outer.contains(CGPoint(x: badge.midX, y: badge.midY)))
  }
  func testRoundedImageClipCannotFillTheOuterCornerOrBlackBorder() throws {
    let bounds = CGRect(x: 0, y: 0, width: 64, height: 64)
    let context = try XCTUnwrap(
      CGContext(
        data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 256,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
          | CGBitmapInfo.byteOrder32Big.rawValue))
    context.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
    context.addPath(ReferenceFrameGeometry.outerPath(in: bounds))
    context.addPath(ReferenceFrameGeometry.innerPath(in: bounds))
    context.fillPath(using: .evenOdd)
    context.saveGState()
    context.addPath(ReferenceFrameGeometry.innerPath(in: bounds))
    context.clip()
    context.setFillColor(CGColor(red: 0, green: 0, blue: 1, alpha: 1))
    context.fill(bounds)
    context.restoreGState()
    let bytes = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
    func pixel(_ x: Int, _ y: Int) -> [UInt8] {
      Array(UnsafeBufferPointer(start: bytes + (y * 64 + x) * 4, count: 4))
    }
    XCTAssertEqual(pixel(0, 0)[3], 0)
    XCTAssertEqual(pixel(2, 32), [0, 0, 0, 255])
    XCTAssertEqual(pixel(4, 4), [0, 0, 0, 255])
    let center = pixel(32, 32)
    // Generic RGB can be color-managed into the device space; clipping, not profile conversion, is under test.
    XCTAssertEqual(center[3], 255)
    XCTAssertGreaterThan(center[2], 200)
    XCTAssertLessThan(center[0], 80)
    XCTAssertLessThan(center[1], 80)
  }

}

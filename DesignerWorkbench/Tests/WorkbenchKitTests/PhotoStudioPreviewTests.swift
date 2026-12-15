import CoreGraphics
import XCTest

@testable import WorkbenchKit

final class PhotoStudioPreviewTests: XCTestCase {
  func testCropHandlesDoNotOverlapOrBlockTheCenterOfSmallSelections() {
    for width: CGFloat in [0.5, 4, 11, 21, 26, 52, 540] {
      for height: CGFloat in [0.25, 3, 12, 22, 25, 52, 308] {
        let box = CGRect(x: 18, y: 9, width: width, height: height)
        let center = CGPoint(x: box.midX, y: box.midY)
        for corner in PhotoCrop.Corner.allCases {
          let handle = corner.handle(in: box)
          XCTAssertTrue(handle.hit.contains(corner.point(in: box)))
          XCTAssertTrue(handle.hit.contains(handle.mark))
          XCTAssertFalse(handle.hit.contains(center))
          XCTAssertLessThanOrEqual(handle.hit.width, 26)
          XCTAssertLessThanOrEqual(handle.hit.height, 26)
          if width >= 52 && height >= 52 {
            XCTAssertEqual(handle.hit.size, CGSize(width: 26, height: 26))
            XCTAssertEqual(handle.mark.size, CGSize(width: 11, height: 11))
          }
          for other in PhotoCrop.Corner.allCases where corner != other {
            XCTAssertFalse(handle.hit.intersects(other.handle(in: box).hit))
          }
        }
      }
    }
  }

  func testNewEditsShowEffectsAndCroppingOnlyTemporarilyChangesZoom() {
    var display = PhotoStudioDisplay()
    display.zoom = .quadruple
    display.comparison = .original
    display.showChanges()
    XCTAssertEqual(display.comparison, .edited)
    display.comparison = .split
    display.showChanges()
    XCTAssertEqual(display.comparison, .split)
    display.panel = .crop
    XCTAssertEqual(display.comparison, .edited)
    XCTAssertEqual(display.zoom, .fit)
    display.zoom = .double
    XCTAssertEqual(display.zoom.factor, 1)
    display.comparison = .original
    display.showChanges()
    XCTAssertEqual(display.comparison, .edited)
    display.panel = .adjust
    XCTAssertEqual(display.zoom, .quadruple)
  }

  func testReadoutsHaveNeutralZeroAndSwatchHoverOnlyIncludesChanges() {
    let zero = PhotoAdjustmentValue.snapped(-0.01, step: 0.05, range: -3...3)
    XCTAssertEqual(zero.sign, .plus)
    XCTAssertEqual(PhotoAdjustmentValue.label(-0.0, precision: 2, unit: " EV"),
      PhotoAdjustmentValue.label(0.0, precision: 2, unit: " EV"))
    XCTAssertEqual(PhotoAdjustmentValue.snapped(-0.08, step: 0.05, range: -3...3), -0.1)
    XCTAssertEqual(PhotoAdjustmentValue.snapped(100, step: 0.1, range: -15...15), 15)
    XCTAssertEqual(PhotoAdjustmentValue.swatchHelp(.blue, adjustment: nil), "蓝色")
    let edit = PhotoColorAdjustment(hue: -12, luminance: 8)
    let summary = PhotoAdjustmentValue.swatchHelp(.blue, adjustment: edit)
    XCTAssertTrue(summary.contains("蓝色 · 色相"))
    XCTAssertTrue(summary.contains("明亮度 +8"))
    XCTAssertFalse(summary.contains("饱和度"))
  }

  func testHistogramIgnoresTransparentPixelsAndReportsTonalExtremes() throws {
    let context = try XCTUnwrap(CGContext(data: nil, width: 4, height: 1, bitsPerComponent: 8,
      bytesPerRow: 16, space: CGColorSpaceCreateDeviceRGB(),
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.setFillColor(CGColor(gray: 0, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: 1, height: 1))
    context.setFillColor(CGColor(gray: 1, alpha: 1))
    context.fill(CGRect(x: 1, y: 0, width: 1, height: 1))
    context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
    context.fill(CGRect(x: 2, y: 0, width: 1, height: 1))

    let histogram = try XCTUnwrap(PhotoStudioHistogram.measure(try XCTUnwrap(context.makeImage())))
    XCTAssertEqual(histogram.red.reduce(0, +), 128 * 96)
    XCTAssertEqual(histogram.red[63], 128 * 64)
    XCTAssertEqual(histogram.green[63], 128 * 32)
    XCTAssertEqual(histogram.blackPercent, 1.0 / 3, accuracy: 0.01)
    XCTAssertEqual(histogram.whitePercent, 1.0 / 3, accuracy: 0.01)
    let highlights = try XCTUnwrap(histogram.readout(at: 63))
    XCTAssertEqual(highlights.levels, 252...255)
    XCTAssertEqual(highlights.red, 2.0 / 3, accuracy: 0.001)
    XCTAssertEqual(highlights.green, 1.0 / 3, accuracy: 0.001)
    XCTAssertEqual(highlights.blue, highlights.green)
    XCTAssertEqual(histogram.readout(at: 0)?.levels, 0...3)
    XCTAssertNil(histogram.readout(at: -1))
    XCTAssertNil(histogram.readout(at: 64))
    context.clear(CGRect(x: 0, y: 0, width: 4, height: 1))
    XCTAssertNil(PhotoStudioHistogram.measure(try XCTUnwrap(context.makeImage())))
  }

  func testHistogramHoverUsesTheNearestDrawnBinAndRejectsInvalidGeometry() {
    for width: CGFloat in [0.25, 63, 233.5, 266] {
      for bin in 0..<64 {
        let x = PhotoStudioHistogram.position(of: bin, width: width)
        XCTAssertEqual(PhotoStudioHistogram.bin(at: x, width: width), bin)
      }
      XCTAssertNil(PhotoStudioHistogram.bin(at: -0.01, width: width))
      XCTAssertNil(PhotoStudioHistogram.bin(at: width + 0.01, width: width))
    }
    XCTAssertEqual(PhotoStudioHistogram.bin(at: 0.49, width: 63), 0)
    XCTAssertEqual(PhotoStudioHistogram.bin(at: 0.51, width: 63), 1)
    XCTAssertNil(PhotoStudioHistogram.bin(at: .nan, width: 266))
    XCTAssertNil(PhotoStudioHistogram.bin(at: 0, width: 0))
    XCTAssertNil(PhotoStudioHistogram.bin(at: 0, width: .infinity))
  }

  func testEnteringCropRejectsPreviouslyCroppedEffectsUntilTheFullRenderIsReady() {
    var display = PhotoStudioDisplay()
    var edits = PhotoStudioEdits()
    edits.crop = CGRect(x: 0.1, y: 0.1, width: 0.5, height: 0.75)
    XCTAssertTrue(display.showsEffect(edits))
    display.comparison = .split
    XCTAssertTrue(display.showsEffect(edits))
    display.panel = .crop
    XCTAssertFalse(display.showsEffect(edits))
    XCTAssertTrue(display.showsEffect(edits.withoutCrop))
    display.comparison = .original
    XCTAssertFalse(display.showsEffect(edits.withoutCrop))
  }

  func testRotatingAndMirroringKeepTheSelectedRegionInImageCoordinates() {
    let crop = CGRect(x: 0.125, y: 0.25, width: 0.375, height: 0.5)
    let turned = PhotoCrop.rotated(crop, clockwise: true)
    XCTAssertEqual(turned, CGRect(x: 0.25, y: 0.125, width: 0.5, height: 0.375))
    XCTAssertEqual(PhotoCrop.rotated(turned, clockwise: false), crop)
    XCTAssertEqual(PhotoCrop.flipped(crop, horizontal: true),
      CGRect(x: 0.5, y: 0.25, width: 0.375, height: 0.5))
    XCTAssertEqual(PhotoCrop.flipped(crop, horizontal: false), crop)
    XCTAssertEqual(PhotoCropPreset.wide.rotated, .vertical)
  }
}

import CoreGraphics
import XCTest

@testable import WorkbenchKit

final class PhotoStudioPreviewTests: XCTestCase {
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

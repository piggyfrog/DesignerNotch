import Foundation
import ImageIO
import UniformTypeIdentifiers
import XCTest

enum TestRaster {
  static func writePNG(to file: URL, variant: Int = 0) throws {
    let context = try XCTUnwrap(
      CGContext(
        data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    let red = 0.5 + CGFloat(variant % 100) / 200
    context.setFillColor(CGColor(red: red, green: 0.2, blue: 0.8, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
    let image = try XCTUnwrap(context.makeImage())
    let destination = try XCTUnwrap(
      CGImageDestinationCreateWithURL(file as CFURL, UTType.png.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(destination, image, nil)
    XCTAssertTrue(CGImageDestinationFinalize(destination))
  }
}

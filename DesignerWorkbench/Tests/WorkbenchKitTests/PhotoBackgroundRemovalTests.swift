import CoreImage
import XCTest

@testable import WorkbenchKit

final class PhotoBackgroundRemovalTests: XCTestCase {
  func testMaskPreservesForegroundAlphaAndClearsBackground() throws {
    let bounds = CGRect(x: 0, y: 0, width: 4, height: 2)
    let subject = CIImage(color: CIColor(red: 0.85, green: 0.3, blue: 0.25, alpha: 0.5))
      .cropped(to: bounds)
    let keepLeft = CIImage(color: .white)
      .cropped(to: CGRect(x: 0, y: 0, width: 2, height: 2))
      .composited(over: CIImage(color: .black).cropped(to: bounds))
    let cutout = try PhotoForegroundMask.apply(keepLeft, to: subject)
    XCTAssertEqual(cutout.extent, bounds)

    var bytes = [UInt8](repeating: 255, count: 32)
    let context = CIContext(options: [.useSoftwareRenderer: true])
    bytes.withUnsafeMutableBytes { buffer in
      if let address = buffer.baseAddress {
        context.render(cutout, toBitmap: address, rowBytes: 16, bounds: bounds, format: .RGBA8,
          colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
      }
    }
    XCTAssertEqual(Double(bytes[3]), 128, accuracy: 1)
    XCTAssertEqual(bytes[15], 0)
    XCTAssertEqual(bytes[31], 0)
  }

  func testMaskMustMatchOrientedSourceBounds() {
    let source = CIImage(color: .white).cropped(to: CGRect(x: 0, y: 0, width: 40, height: 20))
    let mask = CIImage(color: .white).cropped(to: CGRect(x: 0, y: 0, width: 20, height: 40))
    XCTAssertThrowsError(try PhotoForegroundMask.apply(mask, to: source))
  }
}

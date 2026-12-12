import AppKit
import XCTest

@testable import WorkbenchKit

final class WorkbenchSymbolTests: XCTestCase {
  @MainActor func testSystemSymbolsResolveAtAppControlSizes() throws {
    for symbol in WorkbenchSymbol.allCases {
      for size: CGFloat in [10, 14, 24] {
        let image = try XCTUnwrap(symbol.nativeImage(size: size), symbol.rawValue)
        XCTAssertGreaterThan(image.size.width, 0, symbol.rawValue)
        XCTAssertGreaterThan(image.size.height, 0, symbol.rawValue)
      }
    }
  }

  @MainActor func testReferenceBadgesDrawWhiteSymbolsInTheNativeContext() throws {
    for symbol in [WorkbenchSymbol.pin, .close] {
      let context = try XCTUnwrap(CGContext(data: nil, width: 40, height: 40,
        bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue))
      context.scaleBy(x: 2, y: 2)
      let badge = CGRect(x: 0, y: 0, width: 20, height: 20)
      context.clear(badge)
      ReferenceBadgeDrawing.draw(symbol, in: badge, context: context)
      let pixels = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
      let lightPixels = (5..<35).reduce(0) { total, y in
        total + (5..<35).filter { x in
          let offset = y * context.bytesPerRow + x * 4
          return pixels[offset] > 150 && pixels[offset + 1] > 150 && pixels[offset + 2] > 150
        }.count
      }
      XCTAssertGreaterThan(lightPixels, 12, symbol.rawValue)
    }
  }
}

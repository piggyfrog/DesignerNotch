import CoreImage
import XCTest

@testable import WorkbenchKit

final class PhotoColorMixerTests: XCTestCase {
  private let space = CGColorSpace(name: CGColorSpace.sRGB)!
  private let bounds = CGRect(x: 0, y: 0, width: 1, height: 1)
  private let context = CIContext()

  func testHueAdjustmentMovesRedInTheExpectedDirection() {
    let source = patch([0.9, 0.2, 0.2, 1])
    let original = pixel(source)
    let adjusted = pixel(PhotoColorMixer.apply(to: source, adjustments: [.red: .init(hue: 100)]))

    XCTAssertGreaterThan(Int(adjusted[1]) - Int(original[1]), 60)
    XCTAssertEqual(Double(adjusted[0]), Double(original[0]), accuracy: 3)
    XCTAssertEqual(Double(adjusted[2]), Double(original[2]), accuracy: 3)
  }

  func testDesaturationPreservesNeutralAndUnselectedColorsAndKeepsAlpha() {
    let edits: [PhotoColorBand: PhotoColorAdjustment] = [.red: .init(saturation: -100)]
    let red = patch([0.8, 0.2, 0.2, 0.4])
    let blue = patch([0.2, 0.3, 0.8, 1])
    let neutral = patch([0.51, 0.51, 0.51, 0.7])
    let adjusted = pixel(PhotoColorMixer.apply(to: red, adjustments: edits))

    XCTAssertEqual(Double(adjusted[0]), Double(adjusted[1]), accuracy: 3)
    XCTAssertEqual(Double(adjusted[0]), Double(adjusted[2]), accuracy: 3)
    XCTAssertEqual(adjusted[3], pixel(red)[3])
    for source in [blue, neutral] {
      let actual = pixel(PhotoColorMixer.apply(to: source, adjustments: edits))
      for (channel, original) in zip(actual, pixel(source)) {
        XCTAssertEqual(Double(channel), Double(original), accuracy: 1)
      }
    }
  }

  func testLuminanceCanRaiseAndLowerTheSelectedBand() {
    let source = patch([0.55, 0.27, 0.27, 1])
    XCTAssertTrue(PhotoColorMixer.apply(to: source, adjustments: [.red: .init()]) === source)
    let original = pixel(source)
    let brighter = pixel(PhotoColorMixer.apply(to: source, adjustments: [.red: .init(luminance: 50)]))
    let darker = pixel(PhotoColorMixer.apply(to: source, adjustments: [.red: .init(luminance: -50)]))

    for channel in 0..<3 {
      XCTAssertGreaterThan(brighter[channel], original[channel])
      XCTAssertLessThan(darker[channel], original[channel])
    }
  }

  private func patch(_ rgba: [CGFloat]) -> CIImage {
    CIImage(color: CIColor(cgColor: CGColor(colorSpace: space, components: rgba)!)).cropped(to: bounds)
  }

  private func pixel(_ image: CIImage) -> [UInt8] {
    var rgba = [UInt8](repeating: 0, count: 4)
    rgba.withUnsafeMutableBytes { buffer in
      context.render(image, toBitmap: buffer.baseAddress!, rowBytes: 4, bounds: bounds,
        format: .RGBA8, colorSpace: space)
    }
    return rgba
  }
}
